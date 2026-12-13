//! Isolated single-route diagnostic probing (`ParfaitNetworkPolicy::probe_route`).
//!
//! Executes strictly the single requested route (`direct`, `ech`, `noSni`, or
//! `dohRealSni`) over an ephemeral [`crate::client::ParfaitTransportClient`]
//! with ZERO ladder fallback and ZERO mutation to [`crate::policy::PolicyState`]
//! (route memory, group preferences, image scores, origin health, diagnostics,
//! side-effect queues, and pooled clients all remain untouched).

use std::collections::HashMap;
use std::fmt;
use std::net::IpAddr;
use std::time::{Duration, Instant};

use parfait_core::net::destination::{
    is_public_network_ip, NetworkFailureKind, NetworkRouteKind, PixivDestinationPurpose,
};
use tokio_util::sync::CancellationToken;

use crate::client::{
    HttpVersionMode, ParfaitClientConfig, ParfaitTransportClient, TransportRequest,
};
#[cfg(feature = "test-roots")]
use crate::policy::ladder::rewrite_https_loopback_port;
use crate::policy::ladder::ParfaitNetworkPolicy;
use crate::policy::state::{
    classify_resolver_error, classify_transport_error, PolicyError, PolicyState,
};
use crate::resolver::{DnsSource, NetworkRevision, ResolverError};
use crate::tls::TlsPresentation;

/// Request descriptor for an isolated single-route diagnostic probe.
#[derive(Clone)]
pub struct PolicyProbeRequest {
    pub purpose: PixivDestinationPurpose,
    pub route_kind: NetworkRouteKind,
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub timeout: Duration,
    /// Optional explicit connect IP (e.g. from an earlier DoH/ECH lookup step).
    /// When `None` on strict routes, `probe_route` resolves via the policy's
    /// resolver without mutating `PolicyState`.
    pub address: Option<IpAddr>,
    /// Optional explicit ECH config bytes for `NetworkRouteKind::Ech`.
    /// When `None`, `probe_route` queries the policy's resolver for ECH config.
    pub ech_config: Option<Vec<u8>>,
}

impl fmt::Debug for PolicyProbeRequest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PolicyProbeRequest")
            .field("purpose", &self.purpose)
            .field("route_kind", &self.route_kind)
            .field("header_count", &self.headers.len())
            .field("timeout_ms", &self.timeout.as_millis())
            .field("has_address", &self.address.is_some())
            .field("ech_len", &self.ech_config.as_ref().map(Vec::len))
            .finish()
    }
}

/// Structured measurement returned by [`ParfaitNetworkPolicy::probe_route`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PolicyProbeOutcome {
    pub status_code: Option<u16>,
    pub elapsed_ms: u64,
    pub resolved_ip: Option<IpAddr>,
    pub dns_source: DnsSource,
    pub ech_used: bool,
    pub failure_kind: Option<NetworkFailureKind>,
    pub error_message: Option<String>,
}

struct EphemeralClientGuard(Option<ParfaitTransportClient>);

impl EphemeralClientGuard {
    fn new(client: ParfaitTransportClient) -> Self {
        Self(Some(client))
    }

    fn client(&self) -> &ParfaitTransportClient {
        self.0.as_ref().expect("client guard live")
    }
}

impl Drop for EphemeralClientGuard {
    fn drop(&mut self) {
        if let Some(client) = self.0.take() {
            client.dispose(true);
        }
    }
}

struct ReadOnlyProbeContext {
    canonical_host: String,
    wire_url: String,
    revision: NetworkRevision,
    ech_front_host: String,
    allow_loopback: bool,
    #[cfg(feature = "test-roots")]
    extra_roots_der: Vec<Vec<u8>>,
}

impl ReadOnlyProbeContext {
    fn is_allowed_ip(&self, ip: IpAddr) -> bool {
        is_public_network_ip(ip) || (self.allow_loopback && ip.is_loopback())
    }
}

impl ParfaitNetworkPolicy {
    /// Executes a single isolated diagnostic probe on `req.route_kind` without
    /// ladder fallback and without mutating `PolicyState`.
    ///
    /// Contract / security violations (`Disposed`, `DestinationNotAllowed`,
    /// `LocalNetworkBlocked`, `InvalidRoute`) return `Err(PolicyError)`; all
    /// network, DNS, ECH, TLS, timeout, and cancellation outcomes return
    /// `Ok(PolicyProbeOutcome)` with timing and diagnostic metadata.
    pub async fn probe_route(
        &self,
        req: PolicyProbeRequest,
        cancel: Option<CancellationToken>,
    ) -> Result<PolicyProbeOutcome, PolicyError> {
        let ctx = {
            let st = self.lock_state();
            st.check_usable()?;
            let canonical_host = st
                .registry
                .resolve_host(&req.url, req.purpose)
                .ok_or(PolicyError::DestinationNotAllowed(req.purpose))?;
            st.check_not_local_blocked(&canonical_host)?;
            #[cfg(feature = "test-roots")]
            let (allow_loopback, wire_url, extra_roots_der) = (
                st.test_tls_port_override.is_some(),
                match st.test_tls_port_override {
                    Some(port) => rewrite_https_loopback_port(&req.url, port),
                    None => req.url.clone(),
                },
                st.extra_roots_der.clone(),
            );
            #[cfg(not(feature = "test-roots"))]
            let (allow_loopback, wire_url) = (false, req.url.clone());

            ReadOnlyProbeContext {
                canonical_host,
                wire_url,
                revision: st.revision.clone(),
                ech_front_host: st.ech_front_host.clone(),
                allow_loopback,
                #[cfg(feature = "test-roots")]
                extra_roots_der,
            }
        };

        validate_probe_request(&req, &ctx)?;

        let started = Instant::now();
        let total_timeout = req.timeout.max(Duration::from_millis(1));
        let deadline = started + total_timeout;
        let probe_cancel = cancel
            .as_ref()
            .map(CancellationToken::child_token)
            .unwrap_or_default();

        if probe_cancel.is_cancelled() {
            return Ok(PolicyProbeOutcome {
                status_code: None,
                elapsed_ms: 0,
                resolved_ip: req.address,
                dns_source: DnsSource::None,
                ech_used: false,
                failure_kind: Some(NetworkFailureKind::Cancelled),
                error_message: Some("cancelled".to_owned()),
            });
        }

        let mut resolved_ip: Option<IpAddr> = None;
        let mut dns_source = DnsSource::None;
        let mut ech_used = false;

        let tls = match req.route_kind {
            NetworkRouteKind::Direct => {
                dns_source = DnsSource::System;
                TlsPresentation::RealSni
            }
            NetworkRouteKind::Ech => {
                let ech_bytes = match req.ech_config {
                    Some(bytes) => {
                        if let Some(ip) = req.address {
                            resolved_ip = Some(ip);
                        } else {
                            let Some(remaining) = remaining_budget(deadline) else {
                                return Ok(probe_timeout(started, resolved_ip, dns_source, false));
                            };
                            match self
                                .resolve_probe_ech_front(&ctx, remaining, &probe_cancel)
                                .await
                            {
                                Ok((ip, src)) => {
                                    resolved_ip = Some(ip);
                                    dns_source = src;
                                }
                                Err(outcome) => return Ok(outcome.finish(started)),
                            }
                        }
                        bytes
                    }
                    None => {
                        let Some(remaining) = remaining_budget(deadline) else {
                            return Ok(probe_timeout(started, resolved_ip, dns_source, false));
                        };
                        match self
                            .lookup_probe_ech(&ctx, req.address, remaining, &probe_cancel)
                            .await
                        {
                            Ok((bytes, ip, src)) => {
                                resolved_ip = Some(ip);
                                dns_source = src;
                                bytes
                            }
                            Err(outcome) => return Ok(outcome.finish(started)),
                        }
                    }
                };
                ech_used = true;
                TlsPresentation::Ech(ech_bytes)
            }
            NetworkRouteKind::NoSni
            | NetworkRouteKind::DohRealSni
            | NetworkRouteKind::BootstrapNoSni => {
                if let Some(ip) = req.address {
                    resolved_ip = Some(ip);
                } else {
                    let Some(remaining) = remaining_budget(deadline) else {
                        return Ok(probe_timeout(started, resolved_ip, dns_source, false));
                    };
                    match self
                        .resolve_probe_host(&ctx, remaining, &probe_cancel)
                        .await
                    {
                        Ok((ip, src)) => {
                            resolved_ip = Some(ip);
                            dns_source = src;
                        }
                        Err(outcome) => return Ok(outcome.finish(started)),
                    }
                }
                if req.route_kind == NetworkRouteKind::DohRealSni {
                    TlsPresentation::RealSni
                } else {
                    TlsPresentation::NoSni
                }
            }
        };

        let Some(remaining) = remaining_budget(deadline) else {
            return Ok(probe_timeout(started, resolved_ip, dns_source, ech_used));
        };

        let mut dns_overrides = HashMap::new();
        if let Some(ip) = resolved_ip {
            dns_overrides.insert(ctx.canonical_host.clone(), vec![ip]);
        }
        let http_version = if req.purpose == PixivDestinationPurpose::Image {
            HttpVersionMode::Http1Only
        } else {
            HttpVersionMode::Negotiate
        };
        let client_cfg = ParfaitClientConfig {
            http_version,
            tls,
            dns_overrides,
            connect_timeout: Some(remaining),
            timeout: Some(remaining),
        };
        let client = match PolicyState::build_transport_client_unlocked(
            client_cfg,
            #[cfg(feature = "test-roots")]
            &ctx.extra_roots_der,
        ) {
            Ok(c) => EphemeralClientGuard::new(c),
            Err(err) => {
                return Ok(PolicyProbeOutcome {
                    status_code: None,
                    elapsed_ms: elapsed_ms(started),
                    resolved_ip,
                    dns_source,
                    ech_used,
                    failure_kind: Some(err.failure_kind()),
                    error_message: Some(err.to_string()),
                });
            }
        };

        let send_fut = client.client().request_stream(
            TransportRequest {
                method: "GET".to_owned(),
                url: ctx.wire_url,
                headers: req.headers,
                body: Vec::new(),
            },
            Some(probe_cancel.clone()),
        );

        let result = tokio::select! {
            biased;
            _ = probe_cancel.cancelled() => {
                return Ok(PolicyProbeOutcome {
                    status_code: None,
                    elapsed_ms: elapsed_ms(started),
                    resolved_ip,
                    dns_source,
                    ech_used,
                    failure_kind: Some(NetworkFailureKind::Cancelled),
                    error_message: Some("cancelled".to_owned()),
                });
            }
            timed = tokio::time::timeout(remaining, send_fut) => timed,
        };

        match result {
            Ok(Ok(stream)) => {
                let status_code = stream.head.status_code;
                drop(stream);
                Ok(PolicyProbeOutcome {
                    status_code: Some(status_code),
                    elapsed_ms: elapsed_ms(started),
                    resolved_ip,
                    dns_source,
                    ech_used,
                    failure_kind: None,
                    error_message: None,
                })
            }
            Ok(Err(err)) => {
                let fk = classify_transport_error(&err);
                Ok(PolicyProbeOutcome {
                    status_code: None,
                    elapsed_ms: elapsed_ms(started),
                    resolved_ip,
                    dns_source,
                    ech_used,
                    failure_kind: Some(fk),
                    error_message: Some(err.to_string()),
                })
            }
            Err(_) => {
                probe_cancel.cancel();
                Ok(probe_timeout(started, resolved_ip, dns_source, ech_used))
            }
        }
    }

    async fn resolve_probe_host(
        &self,
        ctx: &ReadOnlyProbeContext,
        budget: Duration,
        cancel: &CancellationToken,
    ) -> Result<(IpAddr, DnsSource), ProbeFailure> {
        let fut = self.resolver().resolve(
            ctx.canonical_host.clone(),
            ctx.revision.clone(),
            Some(cancel.clone()),
        );
        let resolved = await_with_budget(fut, budget, cancel)
            .await
            .map_err(|f| f.with_source(DnsSource::None))?;
        if resolved.host != ctx.canonical_host {
            return Err(ProbeFailure::new(
                NetworkFailureKind::Dns,
                "mismatched DNS result",
                resolved.dns_source,
            ));
        }
        let ip = resolved
            .addresses
            .into_iter()
            .find(|ip| ctx.is_allowed_ip(*ip))
            .ok_or_else(|| {
                ProbeFailure::new(
                    NetworkFailureKind::Dns,
                    "no public DNS address",
                    resolved.dns_source,
                )
            })?;
        Ok((ip, resolved.dns_source))
    }

    async fn lookup_probe_ech(
        &self,
        ctx: &ReadOnlyProbeContext,
        explicit_address: Option<IpAddr>,
        budget: Duration,
        cancel: &CancellationToken,
    ) -> Result<(Vec<u8>, IpAddr, DnsSource), ProbeFailure> {
        if !self.resolver().supports_ech() {
            return Err(ProbeFailure::new(
                NetworkFailureKind::Dns,
                "ECH config lookup unsupported by resolver",
                DnsSource::None,
            ));
        }
        let started = Instant::now();
        let fut = self.resolver().lookup_ech_config(
            ctx.ech_front_host.clone(),
            ctx.revision.clone(),
            Some(cancel.clone()),
        );
        let ech = await_with_budget(fut, budget, cancel)
            .await
            .map_err(|f| f.with_source(DnsSource::Doh))?;
        if ech.ech_config.is_empty() {
            return Err(ProbeFailure::new(
                NetworkFailureKind::Dns,
                "ECH config list is empty",
                DnsSource::Doh,
            ));
        }
        if let Some(ip) = explicit_address {
            return Ok((ech.ech_config, ip, DnsSource::Doh));
        }
        if let Some(front) = ech
            .front_addresses
            .into_iter()
            .find(|ip| ctx.is_allowed_ip(*ip))
        {
            return Ok((ech.ech_config, front, DnsSource::Doh));
        }
        let Some(rem) = budget.checked_sub(started.elapsed()) else {
            return Err(ProbeFailure::new(
                NetworkFailureKind::Timeout,
                "probe timed out",
                DnsSource::Doh,
            ));
        };
        let (front, src) = self.resolve_front_for_probe(ctx, rem, cancel).await?;
        Ok((ech.ech_config, front, src))
    }

    async fn resolve_probe_ech_front(
        &self,
        ctx: &ReadOnlyProbeContext,
        budget: Duration,
        cancel: &CancellationToken,
    ) -> Result<(IpAddr, DnsSource), ProbeFailure> {
        if !self.resolver().supports_ech() {
            return Err(ProbeFailure::new(
                NetworkFailureKind::Dns,
                "ECH front lookup unsupported by resolver",
                DnsSource::None,
            ));
        }
        let started = Instant::now();
        let fut = self.resolver().lookup_ech_config(
            ctx.ech_front_host.clone(),
            ctx.revision.clone(),
            Some(cancel.clone()),
        );
        match await_with_budget(fut, budget, cancel).await {
            Ok(ech) => {
                if let Some(front) = ech
                    .front_addresses
                    .into_iter()
                    .find(|ip| ctx.is_allowed_ip(*ip))
                {
                    return Ok((front, DnsSource::Doh));
                }
            }
            Err(err)
                if matches!(
                    err.kind,
                    NetworkFailureKind::Cancelled | NetworkFailureKind::Timeout
                ) =>
            {
                return Err(err.with_source(DnsSource::Doh));
            }
            Err(_) => {}
        }
        let Some(rem) = budget.checked_sub(started.elapsed()) else {
            return Err(ProbeFailure::new(
                NetworkFailureKind::Timeout,
                "probe timed out",
                DnsSource::Doh,
            ));
        };
        self.resolve_front_for_probe(ctx, rem, cancel).await
    }

    async fn resolve_front_for_probe(
        &self,
        ctx: &ReadOnlyProbeContext,
        budget: Duration,
        cancel: &CancellationToken,
    ) -> Result<(IpAddr, DnsSource), ProbeFailure> {
        let fut = self.resolver().resolve(
            ctx.ech_front_host.clone(),
            ctx.revision.clone(),
            Some(cancel.clone()),
        );
        let resolved = await_with_budget(fut, budget, cancel)
            .await
            .map_err(|f| f.with_source(DnsSource::Doh))?;
        let front = resolved
            .addresses
            .into_iter()
            .find(|ip| ctx.is_allowed_ip(*ip))
            .ok_or_else(|| {
                ProbeFailure::new(
                    NetworkFailureKind::Dns,
                    "no public ECH front address",
                    resolved.dns_source,
                )
            })?;
        Ok((front, resolved.dns_source))
    }
}

struct ProbeFailure {
    kind: NetworkFailureKind,
    message: String,
    dns_source: DnsSource,
}

impl ProbeFailure {
    fn new(kind: NetworkFailureKind, message: impl Into<String>, dns_source: DnsSource) -> Self {
        Self {
            kind,
            message: message.into(),
            dns_source,
        }
    }

    fn with_source(mut self, dns_source: DnsSource) -> Self {
        self.dns_source = dns_source;
        self
    }

    fn finish(self, started: Instant) -> PolicyProbeOutcome {
        PolicyProbeOutcome {
            status_code: None,
            elapsed_ms: elapsed_ms(started),
            resolved_ip: None,
            dns_source: self.dns_source,
            ech_used: false,
            failure_kind: Some(self.kind),
            error_message: Some(self.message),
        }
    }
}

async fn await_with_budget<T, Fut>(
    fut: Fut,
    budget: Duration,
    cancel: &CancellationToken,
) -> Result<T, ProbeFailure>
where
    Fut: std::future::Future<Output = Result<T, ResolverError>>,
{
    tokio::select! {
        biased;
        _ = cancel.cancelled() => Err(ProbeFailure::new(
            NetworkFailureKind::Cancelled,
            "cancelled",
            DnsSource::None,
        )),
        res = tokio::time::timeout(budget, fut) => match res {
            Ok(Ok(v)) => Ok(v),
            Ok(Err(err)) => Err(ProbeFailure::new(
                classify_resolver_error(&err),
                err.to_string(),
                DnsSource::None,
            )),
            Err(_) => {
                cancel.cancel();
                Err(ProbeFailure::new(
                    NetworkFailureKind::Timeout,
                    "probe timed out",
                    DnsSource::None,
                ))
            }
        }
    }
}

fn validate_probe_request(
    req: &PolicyProbeRequest,
    ctx: &ReadOnlyProbeContext,
) -> Result<(), PolicyError> {
    match req.route_kind {
        NetworkRouteKind::Direct => {
            if req.address.is_some() {
                return Err(PolicyError::InvalidRoute(
                    "direct probe must not carry an override address".to_owned(),
                ));
            }
            if req.ech_config.is_some() {
                return Err(PolicyError::InvalidRoute(
                    "direct probe must not carry ech_config".to_owned(),
                ));
            }
        }
        NetworkRouteKind::Ech => {
            if req.ech_config.as_ref().is_some_and(Vec::is_empty) {
                return Err(PolicyError::InvalidRoute(
                    "ECH probe ech_config must not be empty".to_owned(),
                ));
            }
            if let Some(ip) = req.address {
                if !ctx.is_allowed_ip(ip) {
                    return Err(PolicyError::InvalidRoute(
                        "probe address must be a public IP".to_owned(),
                    ));
                }
            }
        }
        NetworkRouteKind::NoSni | NetworkRouteKind::DohRealSni => {
            if req.ech_config.is_some() {
                return Err(PolicyError::InvalidRoute(
                    "non-ECH probe must not carry ech_config".to_owned(),
                ));
            }
            if let Some(ip) = req.address {
                if !ctx.is_allowed_ip(ip) {
                    return Err(PolicyError::InvalidRoute(
                        "probe address must be a public IP".to_owned(),
                    ));
                }
            }
        }
        NetworkRouteKind::BootstrapNoSni => {
            if req.ech_config.is_some() {
                return Err(PolicyError::InvalidRoute(
                    "non-ECH probe must not carry ech_config".to_owned(),
                ));
            }
            let ip = req.address.ok_or_else(|| {
                PolicyError::InvalidRoute("bootstrapNoSni probe requires an address".to_owned())
            })?;
            if !ctx.is_allowed_ip(ip) {
                return Err(PolicyError::InvalidRoute(
                    "probe address must be a public IP".to_owned(),
                ));
            }
        }
    }
    Ok(())
}

fn remaining_budget(deadline: Instant) -> Option<Duration> {
    deadline.checked_duration_since(Instant::now())
}

fn elapsed_ms(started: Instant) -> u64 {
    started.elapsed().as_millis().min(u64::MAX as u128) as u64
}

fn probe_timeout(
    started: Instant,
    resolved_ip: Option<IpAddr>,
    dns_source: DnsSource,
    ech_used: bool,
) -> PolicyProbeOutcome {
    PolicyProbeOutcome {
        status_code: None,
        elapsed_ms: elapsed_ms(started),
        resolved_ip,
        dns_source,
        ech_used,
        failure_kind: Some(NetworkFailureKind::Timeout),
        error_message: Some("probe timed out".to_owned()),
    }
}
