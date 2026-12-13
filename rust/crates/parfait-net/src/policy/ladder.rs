//! Process-wide [`ParfaitNetworkPolicy`] and route ladder (`NET-01`..`NET-21`).
//!
//! Coordinates DNS/ECH resolution, pooled `ParfaitTransportClient` execution,
//! cold mirror 2-leg racing with replacement (`NET-03`), `NET-06` replay rules,
//! `NET-04` Pixiv image candidate scoring, `NET-13` diagnostics, `NET-18`
//! streaming idle guard, and `NET-15`/`NET-16` continued byte-range fetching.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::future::Future;
use std::net::IpAddr;
use std::pin::Pin;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use futures_util::stream::{FuturesUnordered, StreamExt};
use parfait_core::net::destination::{
    is_public_network_ip, NetworkFailureKind, NetworkMode, NetworkRouteKind,
    PixivDestinationPurpose,
};
use parfait_core::net::identity::DOWNLOAD_HOSTS;
use parfait_core::net::scores::{ImageRouteSample, ImageRouteScore};
use tokio_util::sync::CancellationToken;

use crate::client::{BufferedResponse, StreamingResponse, TransportRequest};
use crate::policy::continued_fetch::{
    ContinuationOpener, ContinuedFetchConfig, ContinuedFetchError, ContinuedFetchStream,
    OpenedRangeResponse,
};
use crate::policy::diagnostics::NetworkDiagnosticEvent;
use crate::policy::idle_guard::{guard_headers, BodyOutcome, IdleGuardConfig, IdleGuardedStream};
use crate::policy::state::{
    classify_resolver_error, classify_transport_error, fallback_tiers_for, image_candidate_key,
    is_pixiv_image, is_retry_eligible, route_kind_name, ClientLookup, ImageRouteStanding,
    NetworkRoute, PolicyConfig, PolicyError, PolicySideEffect, PolicyState,
    DEFAULT_ROUTE_MEMORY_TTL_MS,
};
use crate::resolver::{
    system_clock, Clock, DnsSource, EchConfigResult, NetworkRevision, ResolvedHost, ResolverError,
    SecureResolver,
};

/// Pins ranged transfers of a Pixiv image to one route (`NET-15`).
#[derive(Debug, Clone, Default)]
pub struct ImageRoutePin {
    pub resuming: bool,
    pub away: Option<String>,
    pub route: Option<String>,
}

impl ImageRoutePin {
    pub fn away_from(pin: &Self) -> Self {
        Self {
            resuming: false,
            away: pin.route.clone(),
            route: None,
        }
    }
}

/// Tracks candidates already sent on a hedged image GET (`NET-04`).
#[derive(Debug, Clone, Default)]
pub struct ImageRouteTrack {
    pub avoid: BTreeSet<String>,
    pub sent: BTreeSet<String>,
}

/// Callback invoked immediately when `select_image_route` picks a candidate,
/// before dialing, so headers-stall hedging knows which candidate is in flight
/// without calling `ImageRouteScores::order()` a second time (`NET-04`).
pub type ImageCandidateSelectedCallback = Arc<dyn Fn(&str) + Send + Sync>;

/// Request descriptor executed through [`ParfaitNetworkPolicy`].
#[derive(Clone)]
pub struct PolicyHttpRequest {
    pub purpose: PixivDestinationPurpose,
    pub method: String,
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
    pub background: bool,
    pub pin: Option<ImageRoutePin>,
    pub track: Option<ImageRouteTrack>,
}

impl PolicyHttpRequest {
    pub fn can_replay(&self) -> bool {
        self.method.eq_ignore_ascii_case("GET") || self.method.eq_ignore_ascii_case("HEAD")
    }
}

/// Completed buffered response + winning route + side effects.
pub struct PolicyBufferedOutcome {
    pub response: BufferedResponse,
    pub route: NetworkRoute,
    pub side_effects: Vec<PolicySideEffect>,
}

/// Live streaming response + winning route + updated pin/track + side effects.
pub struct PolicyStreamOutcome {
    pub stream: IdleGuardedStream<StreamingResponse>,
    pub route: NetworkRoute,
    pub pin: Option<ImageRoutePin>,
    pub track: Option<ImageRouteTrack>,
    pub side_effects: Vec<PolicySideEffect>,
}

/// Outcome of an initial `execute_continued_fetch`: either a plain response or a
/// sized 206 wrapped in [`ContinuedFetchStream`].
pub enum PolicyContinuedOutcome {
    Plain(PolicyStreamOutcome),
    Continued {
        head: crate::client::StreamResponseHead,
        stream:
            ContinuedFetchStream<IdleGuardedStream<StreamingResponse>, PolicyContinuationOpener>,
        route: NetworkRoute,
        side_effects: Vec<PolicySideEffect>,
    },
}

/// Shared, thread-safe network policy owner usable from Flutter FFI, `parfait-cli`,
/// and headless Rust tests (`NET-01`..`NET-21`).
pub struct ParfaitNetworkPolicy {
    state: Arc<Mutex<PolicyState>>,
    resolver: Arc<dyn SecureResolver>,
    clock: Clock,
}

impl ParfaitNetworkPolicy {
    pub fn new(config: PolicyConfig, resolver: Arc<dyn SecureResolver>) -> Self {
        Self::with_clock(config, resolver, system_clock())
    }

    pub fn with_clock(
        config: PolicyConfig,
        resolver: Arc<dyn SecureResolver>,
        clock: Clock,
    ) -> Self {
        Self {
            state: Arc::new(Mutex::new(PolicyState::new(config))),
            resolver,
            clock,
        }
    }

    #[cfg(feature = "test-roots")]
    pub fn set_extra_roots_der(&self, roots: Vec<Vec<u8>>) {
        let mut st = self.lock_state();
        st.extra_roots_der = roots;
        st.forget_routes();
    }

    #[cfg(feature = "test-roots")]
    pub fn set_test_tls_loopback(&self, port: Option<u16>, roots: Vec<Vec<u8>>) {
        let mut st = self.lock_state();
        st.test_tls_port_override = port;
        st.extra_roots_der = roots;
        st.forget_routes();
    }

    pub fn resolver(&self) -> &Arc<dyn SecureResolver> {
        &self.resolver
    }

    pub(crate) fn lock_state(&self) -> std::sync::MutexGuard<'_, PolicyState> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn pooled_client_count(&self) -> usize {
        self.lock_state().clients.len()
    }

    pub fn default_continued_fetch_config(&self) -> ContinuedFetchConfig {
        let st = self.lock_state();
        ContinuedFetchConfig {
            stall_after: st.image_body_stall,
            headers_stall: st.image_headers_stall,
            max_continuations: crate::policy::continued_fetch::DEFAULT_MAX_CONTINUATIONS,
        }
    }

    /// Completes a [`ClientLookup`] by constructing any uncached
    /// [`crate::client::ParfaitTransportClient`] **outside** `self.state` so
    /// TLS / `WEBPKI_ROOTS` initialization never blocks concurrent policy reads
    /// or sync FFI calls.
    fn finish_client_lookup(
        &self,
        lookup: ClientLookup,
    ) -> Result<crate::client::ParfaitTransportClient, PolicyError> {
        match lookup {
            ClientLookup::Hit(client) => Ok(client),
            ClientLookup::Build {
                key,
                cfg,
                expected_revision,
                expected_pool_epoch,
                #[cfg(feature = "test-roots")]
                extra_roots_der,
            } => {
                let client = PolicyState::build_transport_client_unlocked(
                    cfg,
                    #[cfg(feature = "test-roots")]
                    &extra_roots_der,
                )?;
                self.lock_state().install_built_client(
                    key,
                    expected_revision,
                    expected_pool_epoch,
                    client,
                )
            }
        }
    }

    pub fn mode(&self) -> NetworkMode {
        self.lock_state().mode
    }

    pub fn set_mode(&self, mode: NetworkMode) {
        self.lock_state().set_mode(mode);
    }

    pub fn revision(&self) -> NetworkRevision {
        self.lock_state().revision.clone()
    }

    /// Re-keys `0/initial` pools, route memory, and DoH/ECH caches in place (`NET-19`).
    pub fn bind_initial_network_identity(&self, identity: &str) -> (NetworkRevision, bool) {
        let (rev, did_rebind) = self.lock_state().bind_initial_network_identity(identity);
        if did_rebind {
            self.resolver.rebind_initial_identity(identity);
        }
        (rev, did_rebind)
    }

    pub fn advance_network_revision(&self, network_identity: Option<&str>) -> NetworkRevision {
        self.lock_state().advance_network_revision(network_identity)
    }

    pub fn dispose(&self) {
        self.lock_state().dispose();
        self.resolver.dispose();
    }

    pub fn has_strict_route_memory(&self, host: &str, now_ms: Option<i64>) -> bool {
        let now = now_ms.unwrap_or_else(|| (self.clock)());
        self.lock_state().has_strict_route_memory(host, now)
    }

    pub fn remembered_route_kind(
        &self,
        host: &str,
        now_ms: Option<i64>,
    ) -> Option<NetworkRouteKind> {
        let now = now_ms.unwrap_or_else(|| (self.clock)());
        self.lock_state().remembered_route_kind(host, now)
    }

    pub fn remembered_route(&self, host: &str, now_ms: Option<i64>) -> Option<NetworkRoute> {
        let now = now_ms.unwrap_or_else(|| (self.clock)());
        self.lock_state().remembered_route(host, now)
    }

    pub fn effective_route_snapshot(
        &self,
        now_ms: Option<i64>,
    ) -> BTreeMap<String, NetworkRouteKind> {
        let now = now_ms.unwrap_or_else(|| (self.clock)());
        self.lock_state().effective_route_snapshot(now)
    }

    pub fn remembered_group_route_kind(
        &self,
        purpose: PixivDestinationPurpose,
        host: &str,
        now_ms: Option<i64>,
    ) -> Option<NetworkRouteKind> {
        let now = now_ms.unwrap_or_else(|| (self.clock)());
        self.lock_state()
            .remembered_group_route_kind(purpose, host, now)
    }

    pub fn seed_persisted_group_kinds(&self, kinds: &[(String, String)], now_ms: Option<i64>) {
        let now = now_ms.unwrap_or_else(|| (self.clock)());
        self.lock_state().seed_persisted_group_kinds(kinds, now);
    }

    pub fn remember_route(
        &self,
        host: &str,
        route: &NetworkRoute,
        purpose: PixivDestinationPurpose,
        now_ms: Option<i64>,
    ) -> Option<PolicySideEffect> {
        let now = now_ms.unwrap_or_else(|| (self.clock)());
        self.lock_state().remember_route(host, route, purpose, now)
    }

    pub fn invalidate_route_memory(
        &self,
        host: &str,
        route: &NetworkRoute,
        purpose: PixivDestinationPurpose,
    ) {
        self.lock_state()
            .invalidate_route_memory(host, route, purpose);
    }

    pub fn invalidate_group_preference(
        &self,
        purpose: PixivDestinationPurpose,
        kind: NetworkRouteKind,
        host: &str,
    ) {
        self.lock_state()
            .invalidate_group_preference(purpose, kind, host);
    }

    pub fn seed_fast_route(&self, host: &str, address: IpAddr) {
        self.lock_state().seed_fast_route(host, address);
    }

    pub fn remember_proven_origins(&self, addresses: Vec<IpAddr>) {
        self.lock_state().remember_proven_origins(addresses);
    }

    pub fn origin_route_for(
        &self,
        host: &str,
        preferred_first: Option<IpAddr>,
        now_ms: Option<i64>,
    ) -> NetworkRoute {
        let now = now_ms.unwrap_or_else(|| (self.clock)());
        self.lock_state()
            .origin_route_for(host, preferred_first, now)
    }

    pub fn image_route_failed(&self, host: &str, route: &NetworkRoute, now_ms: Option<i64>) {
        let now = now_ms.unwrap_or_else(|| (self.clock)());
        self.lock_state().image_route_failed(host, route, now);
    }

    pub fn image_route_loaded(&self, host: &str, route: &NetworkRoute) {
        self.lock_state().image_route_loaded(host, route);
    }

    pub fn record_image_route_sample(
        &self,
        network_identity: &str,
        sample: ImageRouteSample,
        now_ms: Option<i64>,
    ) {
        let now = now_ms.unwrap_or_else(|| (self.clock)());
        self.lock_state()
            .record_image_route_sample(network_identity, sample, now);
    }

    pub fn note_image_route_ranges(&self, network_identity: &str, candidate: &str, served: bool) {
        self.lock_state()
            .note_image_route_ranges(network_identity, candidate, served);
    }

    pub fn image_scores_order(
        &self,
        candidates: &[String],
        background: bool,
        now_ms: Option<i64>,
    ) -> Vec<String> {
        let now = now_ms.unwrap_or_else(|| (self.clock)());
        self.lock_state()
            .image_scores
            .order(candidates, background, now)
    }

    pub fn image_scores_release(&self, candidate: &str) {
        self.lock_state().image_scores.release(candidate);
    }

    pub fn image_scores_serves_ranges(&self, candidate: &str) -> bool {
        self.lock_state().image_scores.serves_ranges(candidate)
    }

    pub fn image_scores_seed(&self, scores: &[(String, ImageRouteScore)], now_ms: Option<i64>) {
        let now = now_ms.unwrap_or_else(|| (self.clock)());
        self.lock_state().image_scores.seed(scores, now);
    }

    pub fn current_image_route_scores(
        &self,
        now_ms: Option<i64>,
    ) -> BTreeMap<String, ImageRouteScore> {
        let now = now_ms.unwrap_or_else(|| (self.clock)());
        self.lock_state().current_image_route_scores(now)
    }

    pub fn image_route_standings(&self, now_ms: Option<i64>) -> Vec<ImageRouteStanding> {
        let now = now_ms.unwrap_or_else(|| (self.clock)());
        self.lock_state().image_route_standings(now)
    }

    pub fn set_image_candidate_keys(&self, keys: BTreeSet<String>) {
        self.lock_state().image_candidate_keys = keys;
    }

    pub fn update_discovery(
        &self,
        network_identity: &str,
        fronts: Vec<IpAddr>,
        colos: HashMap<String, String>,
    ) {
        self.lock_state()
            .update_discovery(network_identity, fronts, colos);
    }

    pub fn cached_ech_config(&self) -> Option<EchConfigResult> {
        let (front_host, rev) = {
            let st = self.lock_state();
            (st.ech_front_host.clone(), st.revision.clone())
        };
        self.resolver.cached_ech_config(&front_host, &rev)
    }

    pub fn seed_ech_config(&self, front_host: &str, result: EchConfigResult) {
        let rev = self.revision();
        self.resolver.seed_ech_config(front_host, &rev, result);
    }

    pub fn record_failure(
        &self,
        host: &str,
        purpose: PixivDestinationPurpose,
        route: &NetworkRoute,
        failure: NetworkFailureKind,
        latency_ms: u64,
        capability: &str,
    ) {
        self.lock_state()
            .record_failure(host, purpose, route, failure, latency_ms, capability);
    }

    pub fn diagnostics_events(&self) -> Vec<NetworkDiagnosticEvent> {
        self.lock_state().diagnostics.events().to_vec()
    }

    pub fn diagnostics_clear(&self) {
        self.lock_state().diagnostics.clear();
    }

    pub fn drain_side_effects(&self) -> Vec<PolicySideEffect> {
        self.lock_state().drain_side_effects()
    }

    /// Drains the pipeline-private bounded image sample queue without touching
    /// `dart_side_effects` (`NET-12`). Always releases `PolicyState`'s mutex
    /// before returning so callers can safely invoke `FrontDiscovery::note_sample`
    /// and `OriginRefresh::note_sample` without lock re-entry deadlock.
    pub fn drain_pipeline_image_samples(&self) -> Vec<(String, ImageRouteSample)> {
        self.lock_state().drain_pipeline_image_samples()
    }

    /// Resolves `canonical_host` through the configured resolver, validating
    /// revision consistency and public IP constraints (`NET-02`).
    pub async fn resolve_host(
        &self,
        canonical_host: &str,
        cancel: Option<CancellationToken>,
    ) -> Result<ResolvedHost, PolicyError> {
        let rev = {
            let st = self.lock_state();
            st.check_usable()?;
            if st.mode == NetworkMode::DirectOnly {
                return Err(PolicyError::Transport(
                    NetworkFailureKind::Connect,
                    "directOnly mode disables resolver".to_owned(),
                ));
            }
            st.revision.clone()
        };
        let resolved = self
            .resolver
            .resolve(canonical_host.to_owned(), rev, cancel)
            .await
            .map_err(map_resolver_error)?;
        let matches = {
            let st = self.lock_state();
            st.revision_matches(&resolved.revision)
        };
        if !matches || resolved.host != canonical_host {
            return Err(PolicyError::Transport(
                NetworkFailureKind::Dns,
                "stale or mismatched DNS result".to_owned(),
            ));
        }
        #[cfg(feature = "test-roots")]
        let allow_loopback = self.lock_state().test_tls_port_override.is_some();
        #[cfg(not(feature = "test-roots"))]
        let allow_loopback = false;
        let safe: Vec<IpAddr> = resolved
            .addresses
            .into_iter()
            .filter(|ip| is_public_network_ip(*ip) || (allow_loopback && ip.is_loopback()))
            .collect();
        if safe.is_empty() {
            return Err(PolicyError::Transport(
                NetworkFailureKind::Dns,
                "no public DNS address".to_owned(),
            ));
        }
        Ok(ResolvedHost {
            addresses: safe,
            ..resolved
        })
    }

    async fn lookup_ech_config(
        &self,
        cancel: Option<CancellationToken>,
    ) -> Result<Option<EchConfigResult>, PolicyError> {
        if !self.resolver.supports_ech() {
            return Ok(None);
        }
        let (front_host, rev) = {
            let st = self.lock_state();
            (st.ech_front_host.clone(), st.revision.clone())
        };
        match self
            .resolver
            .lookup_ech_config(front_host, rev, cancel.clone())
            .await
        {
            Ok(res) => Ok(Some(res)),
            Err(ResolverError::Cancelled) => Err(PolicyError::Transport(
                NetworkFailureKind::Cancelled,
                "cancelled".to_owned(),
            )),
            Err(_) => {
                if cancel.as_ref().is_some_and(CancellationToken::is_cancelled) {
                    return Err(PolicyError::Transport(
                        NetworkFailureKind::Cancelled,
                        "cancelled".to_owned(),
                    ));
                }
                Ok(None)
            }
        }
    }

    async fn resolve_front_host(
        &self,
        cancel: Option<CancellationToken>,
    ) -> Result<Option<IpAddr>, PolicyError> {
        if !self.resolver.supports_ech() {
            return Ok(None);
        }
        let (front_host, rev) = {
            let st = self.lock_state();
            (st.ech_front_host.clone(), st.revision.clone())
        };
        match self
            .resolver
            .resolve(front_host.clone(), rev, cancel.clone())
            .await
        {
            Ok(resolved) => {
                let valid = {
                    let st = self.lock_state();
                    resolved.host == front_host && st.revision_matches(&resolved.revision)
                };
                if !valid {
                    return Ok(None);
                }
                Ok(resolved
                    .addresses
                    .into_iter()
                    .find(|ip| is_public_network_ip(*ip)))
            }
            Err(ResolverError::Cancelled) => Err(PolicyError::Transport(
                NetworkFailureKind::Cancelled,
                "cancelled".to_owned(),
            )),
            Err(_) => Ok(None),
        }
    }

    async fn route_for_tier(
        &self,
        kind: NetworkRouteKind,
        canonical_host: &str,
        memo: &mut HostResolveMemo,
        cancel: Option<CancellationToken>,
    ) -> Result<Option<NetworkRoute>, PolicyError> {
        let rev = self.revision();
        match kind {
            NetworkRouteKind::Direct => Ok(Some(NetworkRoute::direct(rev))),
            NetworkRouteKind::Ech => {
                let Some(ech) = self.lookup_ech_config(cancel.clone()).await? else {
                    return Ok(None);
                };
                if ech.ech_config.is_empty() {
                    return Ok(None);
                }
                let front = match ech
                    .front_addresses
                    .iter()
                    .copied()
                    .find(|ip| is_public_network_ip(*ip))
                {
                    Some(ip) => ip,
                    None => match self.resolve_front_host(cancel).await? {
                        Some(ip) => ip,
                        None => return Ok(None),
                    },
                };
                let ttl_ms = ech.ttl.as_millis().min(i64::MAX as u128) as i64;
                Ok(Some(NetworkRoute::ech(
                    rev,
                    front,
                    ech.ech_config,
                    DnsSource::Doh,
                    Some(ttl_ms),
                )))
            }
            NetworkRouteKind::DohRealSni => {
                let resolved = memo.resolve(self, canonical_host, cancel).await?;
                let ttl_ms = resolved.ttl.as_millis().min(i64::MAX as u128) as i64;
                Ok(Some(NetworkRoute::doh_real_sni(
                    rev,
                    resolved.addresses[0],
                    resolved.dns_source,
                    Some(ttl_ms),
                )))
            }
            NetworkRouteKind::NoSni => {
                let resolved = memo.resolve(self, canonical_host, cancel).await?;
                let ttl_ms = resolved.ttl.as_millis().min(i64::MAX as u128) as i64;
                Ok(Some(NetworkRoute::no_sni(
                    rev,
                    resolved.addresses[0],
                    resolved.dns_source,
                    Some(ttl_ms),
                )))
            }
            NetworkRouteKind::BootstrapNoSni => Err(PolicyError::InvalidRoute(
                "bootstrapNoSni is not a fallback tier".to_owned(),
            )),
        }
    }

    async fn image_candidates(
        &self,
        canonical_host: &str,
        cancel: Option<CancellationToken>,
    ) -> Result<Vec<(String, NetworkRoute)>, PolicyError> {
        let mut candidates: Vec<(String, NetworkRoute)> = Vec::new();
        if let Some(ech) = self.lookup_ech_config(cancel).await? {
            if !ech.ech_config.is_empty() {
                let (rev, fronts) = {
                    let st = self.lock_state();
                    (
                        st.revision.clone(),
                        st.discovery.fronts_after(&ech.front_addresses),
                    )
                };
                let ttl_ms = ech.ttl.as_millis().min(i64::MAX as u128) as i64;
                for front in fronts {
                    let key = format!("ech:{front}");
                    let route = NetworkRoute::ech(
                        rev.clone(),
                        front,
                        ech.ech_config.clone(),
                        DnsSource::Doh,
                        Some(ttl_ms),
                    );
                    candidates.push((key, route));
                }
            }
        }
        let now = (self.clock)();
        let origin = {
            let mut st = self.lock_state();
            if st.bootstrap_no_sni_enabled {
                Some(st.origin_route_for(canonical_host, None, now))
            } else {
                None
            }
        };
        if let Some(route) = origin {
            if let Some(key) = route.image_candidate() {
                candidates.push((key, route));
            }
        }
        let key_set: BTreeSet<String> = candidates.iter().map(|(k, _)| k.clone()).collect();
        self.lock_state().image_candidate_keys = key_set;
        Ok(candidates)
    }

    #[allow(clippy::too_many_arguments)]
    async fn select_image_route(
        &self,
        canonical_host: &str,
        attempted_keys: &mut BTreeSet<String>,
        attempted_kinds: &mut HashSet<NetworkRouteKind>,
        memo: &mut HostResolveMemo,
        explore: bool,
        pin: Option<&ImageRoutePin>,
        track: Option<&Arc<Mutex<ImageRouteTrack>>>,
        on_candidate_selected: Option<&(dyn Fn(&str) + Send + Sync)>,
        cancel: Option<CancellationToken>,
    ) -> Result<NetworkRoute, PolicyError> {
        let pinned = pin.and_then(|p| p.route.as_deref());
        let away = if pinned.is_none() {
            pin.and_then(|p| p.away.as_deref())
        } else {
            None
        };
        let resuming = pin.is_some_and(|p| p.resuming && pinned.is_none());
        let avoid: BTreeSet<String> = track
            .map(|t| t.lock().unwrap_or_else(|e| e.into_inner()).avoid.clone())
            .unwrap_or_default();

        let candidates = self
            .image_candidates(canonical_host, cancel.clone())
            .await?;
        let candidate_map: HashMap<String, NetworkRoute> = candidates.iter().cloned().collect();
        let candidate_keys: Vec<String> = candidates.iter().map(|(k, _)| k.clone()).collect();
        let now = (self.clock)();

        let mut order: Vec<String> = if let Some(p) = pinned {
            if candidate_map.contains_key(p) {
                vec![p.to_owned()]
            } else {
                Vec::new()
            }
        } else {
            self.lock_state()
                .image_scores
                .order(&candidate_keys, explore, now)
        };

        if resuming {
            let st = self.lock_state();
            let mut ranged = Vec::new();
            let mut unranged = Vec::new();
            for c in order {
                if st.image_scores.serves_ranges(&c) {
                    ranged.push(c);
                } else {
                    unranged.push(c);
                }
            }
            ranged.extend(unranged);
            order = ranged;
        }
        if let Some(away_key) = away {
            let st = self.lock_state();
            let mut filtered: Vec<String> = order
                .into_iter()
                .filter(|c| c.as_str() != away_key && st.image_scores.serves_ranges(c))
                .collect();
            if candidate_map.contains_key(away_key) {
                filtered.push(away_key.to_owned());
            }
            order = filtered;
        }

        for candidate in order {
            if avoid.contains(&candidate) {
                continue;
            }
            if attempted_keys.insert(format!("candidate:{candidate}")) {
                if let Some(t) = track {
                    t.lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .sent
                        .insert(candidate.clone());
                }
                if let Some(cb) = on_candidate_selected {
                    cb(&candidate);
                }
                return Ok(candidate_map[&candidate].clone());
            }
        }
        if !avoid.is_empty() {
            return Err(PolicyError::NoOtherImageRoute);
        }

        let only = pinned.or(away);
        let mut last_err: Option<PolicyError> = None;
        for kind in [NetworkRouteKind::DohRealSni, NetworkRouteKind::Direct] {
            let kname = route_kind_name(kind);
            if only.is_some_and(|o| o != kname) {
                continue;
            }
            if !attempted_kinds.insert(kind) {
                continue;
            }
            match self
                .route_for_tier(kind, canonical_host, memo, cancel.clone())
                .await
            {
                Ok(Some(route)) => {
                    if attempted_keys.insert(route.key()) {
                        if let Some(t) = track {
                            t.lock()
                                .unwrap_or_else(|e| e.into_inner())
                                .sent
                                .insert(kname.to_owned());
                        }
                        if let Some(cb) = on_candidate_selected {
                            cb(kname);
                        }
                        return Ok(route);
                    }
                }
                Ok(None) => {}
                Err(err) => {
                    if is_cancelled_err(&err, cancel.as_ref()) {
                        return Err(err);
                    }
                    last_err = Some(err);
                }
            }
        }
        Err(last_err.unwrap_or_else(|| {
            PolicyError::Transport(
                NetworkFailureKind::Connect,
                "no image route available".into(),
            )
        }))
    }

    #[allow(clippy::too_many_arguments)]
    async fn select_route(
        &self,
        purpose: PixivDestinationPurpose,
        canonical_host: &str,
        attempted_keys: &mut BTreeSet<String>,
        attempted_kinds: &mut HashSet<NetworkRouteKind>,
        memo: &mut HostResolveMemo,
        use_memory: bool,
        remember: bool,
        explore: bool,
        pin: Option<&ImageRoutePin>,
        track: Option<&Arc<Mutex<ImageRouteTrack>>>,
        on_candidate_selected: Option<&(dyn Fn(&str) + Send + Sync)>,
        cancel: Option<CancellationToken>,
    ) -> Result<NetworkRoute, PolicyError> {
        let now = (self.clock)();
        let (mode, rev) = {
            let st = self.lock_state();
            st.check_usable()?;
            (st.mode, st.revision.clone())
        };

        if mode == NetworkMode::DirectOnly {
            if track.is_some_and(|t| !t.lock().unwrap_or_else(|e| e.into_inner()).avoid.is_empty())
            {
                return Err(PolicyError::NoOtherImageRoute);
            }
            let direct = NetworkRoute::direct(rev);
            attempted_kinds.insert(direct.kind);
            attempted_keys.insert(direct.key());
            self.lock_state()
                .remember_route(canonical_host, &direct, purpose, now);
            return Ok(direct);
        }

        if is_pixiv_image(purpose, canonical_host) {
            return self
                .select_image_route(
                    canonical_host,
                    attempted_keys,
                    attempted_kinds,
                    memo,
                    explore,
                    pin,
                    track,
                    on_candidate_selected,
                    cancel,
                )
                .await;
        }

        if use_memory {
            let remembered = self.lock_state().remembered_route(canonical_host, now);
            if let Some(route) = remembered {
                if !attempted_kinds.contains(&route.kind) && attempted_keys.insert(route.key()) {
                    attempted_kinds.insert(route.kind);
                    return Ok(route);
                }
            }
        }

        let preferred_kind =
            self.lock_state()
                .remembered_group_route_kind(purpose, canonical_host, now);
        let fallback = fallback_tiers_for(purpose, canonical_host);
        let mut kinds = Vec::with_capacity(fallback.len() + 2);
        if let Some(pk) = preferred_kind {
            kinds.push(pk);
        }
        kinds.extend(fallback.iter().copied());
        if !fallback.contains(&NetworkRouteKind::Direct) {
            kinds.push(NetworkRouteKind::Direct);
        }

        let mut last_err: Option<PolicyError> = None;
        for kind in kinds {
            if attempted_kinds.contains(&kind) {
                continue;
            }
            let route = match self
                .route_for_tier(kind, canonical_host, memo, cancel.clone())
                .await
            {
                Ok(Some(r)) => r,
                Ok(None) => {
                    if preferred_kind == Some(kind) {
                        self.lock_state().invalidate_group_preference(
                            purpose,
                            kind,
                            canonical_host,
                        );
                    }
                    continue;
                }
                Err(err) => {
                    if is_cancelled_err(&err, cancel.as_ref()) {
                        return Err(err);
                    }
                    if preferred_kind == Some(kind) {
                        self.lock_state().invalidate_group_preference(
                            purpose,
                            kind,
                            canonical_host,
                        );
                    }
                    last_err = Some(err);
                    continue;
                }
            };
            if !attempted_keys.insert(route.key()) {
                attempted_kinds.insert(kind);
                continue;
            }
            attempted_kinds.insert(kind);
            if cancel.as_ref().is_some_and(CancellationToken::is_cancelled) {
                return Err(PolicyError::Transport(
                    NetworkFailureKind::Cancelled,
                    "cancelled".to_owned(),
                ));
            }
            if remember {
                self.lock_state()
                    .remember_route(canonical_host, &route, purpose, (self.clock)());
            }
            return Ok(route);
        }

        Err(last_err.unwrap_or_else(|| {
            PolicyError::Transport(NetworkFailureKind::Connect, "all route tiers failed".into())
        }))
    }

    /// Executes one logical request across the route ladder (`NET-01`..`NET-07`, `NET-13`, `NET-17`).
    #[allow(clippy::too_many_arguments)]
    pub async fn run_ladder<T, F, Fut, D>(
        &self,
        purpose: PixivDestinationPurpose,
        url: &str,
        can_replay: bool,
        race_when_cold: bool,
        background: bool,
        pin: Option<&mut ImageRoutePin>,
        track: Option<&mut ImageRouteTrack>,
        cancel: Option<CancellationToken>,
        attempt: F,
        on_discard: D,
    ) -> Result<(T, NetworkRoute), PolicyError>
    where
        T: Send + 'static,
        F: Fn(NetworkRoute, String) -> Fut + Send + Sync,
        Fut: Future<Output = Result<T, PolicyError>> + Send,
        D: Fn(T) + Send + Sync,
    {
        let shared = track.as_ref().map(|t| Arc::new(Mutex::new((**t).clone())));
        let res = self
            .run_ladder_shared(
                purpose,
                url,
                can_replay,
                race_when_cold,
                background,
                pin,
                shared.as_ref(),
                None,
                cancel,
                attempt,
                on_discard,
            )
            .await;
        if let (Some(out), Some(shared_track)) = (track, shared) {
            *out = shared_track
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .clone();
        }
        res
    }

    #[allow(clippy::too_many_arguments)]
    async fn run_ladder_shared<T, F, Fut, D>(
        &self,
        purpose: PixivDestinationPurpose,
        url: &str,
        can_replay: bool,
        race_when_cold: bool,
        background: bool,
        mut pin: Option<&mut ImageRoutePin>,
        track: Option<&Arc<Mutex<ImageRouteTrack>>>,
        on_candidate_selected: Option<&(dyn Fn(&str) + Send + Sync)>,
        cancel: Option<CancellationToken>,
        attempt: F,
        on_discard: D,
    ) -> Result<(T, NetworkRoute), PolicyError>
    where
        T: Send + 'static,
        F: Fn(NetworkRoute, String) -> Fut + Send + Sync,
        Fut: Future<Output = Result<T, PolicyError>> + Send,
        D: Fn(T) + Send + Sync,
    {
        let canonical_host = {
            let st = self.lock_state();
            st.check_usable()?;
            let host = st
                .registry
                .resolve_host(url, purpose)
                .ok_or(PolicyError::DestinationNotAllowed(purpose))?;
            st.check_not_local_blocked(&host)?;
            host
        };

        let pixiv_img = is_pixiv_image(purpose, &canonical_host);
        let pinned = pixiv_img && pin.as_ref().and_then(|p| p.route.as_ref()).is_some();
        let mut attempted_keys = BTreeSet::new();
        let mut attempted_kinds = HashSet::new();
        let mut memo = HostResolveMemo::default();
        let mut use_memory = true;
        let mut explore = background;

        let res: Result<(T, NetworkRoute), PolicyError> = async {
            if can_replay && race_when_cold && !pixiv_img {
                if let Some(won) = self
                    .race_cold_tiers(
                        purpose,
                        &canonical_host,
                        url,
                        &mut attempted_keys,
                        &mut attempted_kinds,
                        &mut memo,
                        cancel.clone(),
                        &attempt,
                        &on_discard,
                    )
                    .await?
                {
                    return Ok(won);
                }
                use_memory = false;
            }

            let mut stale_retries = 0u8;
            loop {
                let route = self
                    .select_route(
                        purpose,
                        &canonical_host,
                        &mut attempted_keys,
                        &mut attempted_kinds,
                        &mut memo,
                        use_memory,
                        true,
                        explore,
                        if pixiv_img { pin.as_deref() } else { None },
                        if pixiv_img { track } else { None },
                        if pixiv_img {
                            on_candidate_selected
                        } else {
                            None
                        },
                        cancel.clone(),
                    )
                    .await?;
                use_memory = false;
                explore = false;

                if cancel.as_ref().is_some_and(CancellationToken::is_cancelled) {
                    return Err(PolicyError::Transport(
                        NetworkFailureKind::Cancelled,
                        "cancelled".to_owned(),
                    ));
                }

                let started = Instant::now();
                match attempt(route.clone(), url.to_owned()).await {
                    Ok(value) => {
                        let now = (self.clock)();
                        {
                            let mut st = self.lock_state();
                            st.remember_route(&canonical_host, &route, purpose, now);
                            if route.kind == NetworkRouteKind::BootstrapNoSni {
                                if let Some(ip) = route.address {
                                    st.push_dart_side_effect(PolicySideEffect::LearnedFastRoute {
                                        host: canonical_host.clone(),
                                        address: ip,
                                    });
                                }
                            }
                        }
                        if pixiv_img && !pinned {
                            if let Some(ref mut p) = pin {
                                p.route = Some(
                                    image_candidate_key(route.kind, route.address)
                                        .unwrap_or_else(|| route_kind_name(route.kind).to_owned()),
                                );
                            }
                        }
                        return Ok((value, route));
                    }
                    Err(PolicyError::StaleRevision)
                        if stale_retries < 2
                            && !cancel.as_ref().is_some_and(CancellationToken::is_cancelled) =>
                    {
                        stale_retries += 1;
                        attempted_keys.clear();
                        attempted_kinds.clear();
                        memo = HostResolveMemo::default();
                        use_memory = true;
                        continue;
                    }
                    Err(err) => {
                        let elapsed_ms = started.elapsed().as_millis() as u64;
                        let failure = err.failure_kind();
                        let eligible = is_retry_eligible(can_replay, failure, route.kind);
                        let is_direct_only = {
                            let mut st = self.lock_state();
                            st.record_failure(
                                &canonical_host,
                                purpose,
                                &route,
                                failure,
                                elapsed_ms,
                                "baseline",
                            );
                            if eligible {
                                st.invalidate_route_memory(&canonical_host, &route, purpose);
                                if pixiv_img {
                                    st.image_route_failed(&canonical_host, &route, (self.clock)());
                                }
                            }
                            st.mode == NetworkMode::DirectOnly
                        };
                        if is_direct_only
                            || cancel.as_ref().is_some_and(CancellationToken::is_cancelled)
                            || !eligible
                            || pinned
                        {
                            return Err(err);
                        }
                    }
                }
            }
        }
        .await;

        if res.is_err()
            && purpose == PixivDestinationPurpose::Image
            && !DOWNLOAD_HOSTS.contains(&canonical_host.as_str())
        {
            self.lock_state()
                .push_dart_side_effect(PolicySideEffect::ImageHostExhausted {
                    host: canonical_host,
                });
        }
        res
    }

    #[allow(clippy::too_many_arguments)]
    async fn race_cold_tiers<T, F, Fut, D>(
        &self,
        purpose: PixivDestinationPurpose,
        canonical_host: &str,
        url: &str,
        attempted_keys: &mut BTreeSet<String>,
        attempted_kinds: &mut HashSet<NetworkRouteKind>,
        memo: &mut HostResolveMemo,
        cancel: Option<CancellationToken>,
        attempt: &F,
        on_discard: &D,
    ) -> Result<Option<(T, NetworkRoute)>, PolicyError>
    where
        T: Send + 'static,
        F: Fn(NetworkRoute, String) -> Fut + Send + Sync,
        Fut: Future<Output = Result<T, PolicyError>> + Send,
        D: Fn(T) + Send + Sync,
    {
        let now = (self.clock)();
        let is_warm_or_direct_only = {
            let mut st = self.lock_state();
            st.mode == NetworkMode::DirectOnly
                || st.remembered_route(canonical_host, now).is_some()
                || st
                    .remembered_group_route_kind(purpose, canonical_host, now)
                    .is_some()
        };
        if is_warm_or_direct_only {
            return Ok(None);
        }

        let route_a = self
            .select_route(
                purpose,
                canonical_host,
                attempted_keys,
                attempted_kinds,
                memo,
                false,
                false,
                false,
                None,
                None,
                None,
                cancel.clone(),
            )
            .await?;

        let mut initial_in_flight: FuturesUnordered<
            Pin<Box<dyn Future<Output = RaceOutcome<T>> + Send + '_>>,
        > = FuturesUnordered::new();
        let mut replacement_in_flight: FuturesUnordered<
            Pin<Box<dyn Future<Output = RaceOutcome<T>> + Send + '_>>,
        > = FuturesUnordered::new();
        initial_in_flight.push(Box::pin(race_send(
            route_a,
            url.to_owned(),
            attempt,
            cancel.clone(),
        )));
        let mut started_initial = 1usize;

        // Drive leg B and any replacement tier selection concurrently with live legs
        // so a slow DoH lookup never stalls an already-running leg from winning.
        let select_cancel = cancel
            .as_ref()
            .map(CancellationToken::child_token)
            .unwrap_or_default();
        let mut select_state = Some(RaceSelectState {
            attempted_keys: std::mem::take(attempted_keys),
            attempted_kinds: std::mem::take(attempted_kinds),
            memo: std::mem::take(memo),
        });
        type SelectFuture<'a> = Pin<
            Box<
                dyn Future<Output = (RaceSelectState, Result<NetworkRoute, PolicyError>)>
                    + Send
                    + 'a,
            >,
        >;
        let mut pending_select: Option<SelectFuture<'_>> = None;

        let mut failures: Vec<(NetworkRoute, PolicyError, u64)> = Vec::new();
        let mut tiers_left = true;
        let mut winner: Option<(T, NetworkRoute)> = None;

        loop {
            let active_legs = initial_in_flight.len() + replacement_in_flight.len();
            if tiers_left && pending_select.is_none() && active_legs < 2 {
                if let Some(mut st) = select_state.take() {
                    let sel_cancel = select_cancel.clone();
                    pending_select = Some(Box::pin(async move {
                        let res = self
                            .select_route(
                                purpose,
                                canonical_host,
                                &mut st.attempted_keys,
                                &mut st.attempted_kinds,
                                &mut st.memo,
                                false,
                                false,
                                false,
                                None,
                                None,
                                None,
                                Some(sel_cancel),
                            )
                            .await;
                        (st, res)
                    }));
                }
            }
            if initial_in_flight.is_empty()
                && replacement_in_flight.is_empty()
                && pending_select.is_none()
            {
                break;
            }
            tokio::select! {
                Some(outcome) = initial_in_flight.next(), if !initial_in_flight.is_empty() => {
                    match outcome {
                        RaceOutcome::Success { route, value } => {
                            if winner.is_none() {
                                select_cancel.cancel();
                                drop(pending_select.take());
                                winner = Some((value, route));
                                // Stop waiting on losers immediately (NET-05 / NET-18).
                                break;
                            } else {
                                on_discard(value);
                            }
                        }
                        RaceOutcome::Failure {
                            route,
                            error,
                            latency_ms,
                        } => {
                            let eligible = is_retry_eligible(true, error.failure_kind(), route.kind);
                            failures.push((route, error, latency_ms));
                            if !eligible {
                                tiers_left = false;
                                select_cancel.cancel();
                                drop(pending_select.take());
                                // Drop replacement legs immediately on terminal failure (NET-06/07).
                                replacement_in_flight.clear();
                            }
                        }
                    }
                }
                Some(outcome) = replacement_in_flight.next(), if !replacement_in_flight.is_empty() => {
                    match outcome {
                        RaceOutcome::Success { route, value } => {
                            if winner.is_none() {
                                select_cancel.cancel();
                                drop(pending_select.take());
                                winner = Some((value, route));
                                break;
                            } else {
                                on_discard(value);
                            }
                        }
                        RaceOutcome::Failure {
                            route,
                            error,
                            latency_ms,
                        } => {
                            let eligible = is_retry_eligible(true, error.failure_kind(), route.kind);
                            failures.push((route, error, latency_ms));
                            if !eligible {
                                tiers_left = false;
                                select_cancel.cancel();
                                drop(pending_select.take());
                                replacement_in_flight.clear();
                            }
                        }
                    }
                }
                Some((st, sel_res)) = async {
                    match pending_select.as_mut() {
                        Some(fut) => Some(fut.await),
                        None => None,
                    }
                }, if pending_select.is_some() => {
                    pending_select = None;
                    select_state = Some(st);
                    match sel_res {
                        Ok(next_route) if tiers_left => {
                            let leg = Box::pin(race_send(
                                next_route,
                                url.to_owned(),
                                attempt,
                                cancel.clone(),
                            ));
                            if started_initial < 2 {
                                started_initial += 1;
                                initial_in_flight.push(leg);
                            } else {
                                replacement_in_flight.push(leg);
                            }
                        }
                        _ => {
                            tiers_left = false;
                        }
                    }
                }
            }
        }

        if let Some(st) = select_state {
            *attempted_keys = st.attempted_keys;
            *attempted_kinds = st.attempted_kinds;
            *memo = st.memo;
        }

        if let Some((value, route)) = winner {
            if cancel.as_ref().is_some_and(CancellationToken::is_cancelled) {
                on_discard(value);
                return Err(PolicyError::Transport(
                    NetworkFailureKind::Cancelled,
                    "cancelled".to_owned(),
                ));
            }
            self.lock_state()
                .remember_route(canonical_host, &route, purpose, (self.clock)());
            return Ok(Some((value, route)));
        }

        // All raced legs failed: record failures and propagate terminal or last real error.
        let mut saw_stale = false;
        let mut terminal_err: Option<PolicyError> = None;
        let mut last_err: Option<PolicyError> = None;
        {
            let mut st = self.lock_state();
            for (route, err, latency_ms) in failures {
                if matches!(err, PolicyError::StaleRevision) {
                    saw_stale = true;
                    continue;
                }
                let failure = err.failure_kind();
                st.record_failure(
                    canonical_host,
                    purpose,
                    &route,
                    failure,
                    latency_ms,
                    "baseline",
                );
                st.invalidate_route_memory(canonical_host, &route, purpose);
                if terminal_err.is_none() && !is_retry_eligible(true, failure, route.kind) {
                    terminal_err = Some(err);
                } else {
                    last_err = Some(err);
                }
            }
        }
        if saw_stale && terminal_err.is_none() {
            attempted_keys.clear();
            attempted_kinds.clear();
            *memo = HostResolveMemo::default();
            return Ok(None);
        }
        if let Some(err) = terminal_err {
            return Err(err);
        }
        if !tiers_left {
            if let Some(err) = last_err {
                return Err(err);
            }
        }
        Ok(None)
    }

    /// Executes a non-streaming (API/OAuth/web) HTTP request end-to-end in Rust (`NET-05`)
    /// and drains accumulated [`PolicyState`] side effects into the outcome.
    pub async fn execute_buffered(
        &self,
        req: PolicyHttpRequest,
        cancel: Option<CancellationToken>,
    ) -> Result<PolicyBufferedOutcome, PolicyError> {
        let (response, route) = self.execute_buffered_keep_side_effects(req, cancel).await?;
        let side_effects = self.drain_side_effects();
        Ok(PolicyBufferedOutcome {
            response,
            route,
            side_effects,
        })
    }

    /// Executes a buffered request like [`Self::execute_buffered`] without draining
    /// `PolicyState.side_effects`, so shared owners (e.g. `PolicyPixivTransport`)
    /// preserve learned routes for the host's normal drain cycle (`NET-03`).
    pub async fn execute_buffered_keep_side_effects(
        &self,
        req: PolicyHttpRequest,
        cancel: Option<CancellationToken>,
    ) -> Result<(BufferedResponse, NetworkRoute), PolicyError> {
        let can_replay = req.can_replay();
        let purpose = req.purpose;
        let method = req.method.clone();
        let headers = req.headers.clone();
        let body = req.body.clone();
        let url = req.url.clone();

        self.run_ladder(
            purpose,
            &url,
            can_replay,
            false,
            req.background,
            None,
            None,
            cancel.clone(),
            |route, target_url| {
                let method = method.clone();
                let headers = headers.clone();
                let body = body.clone();
                let cancel = cancel.clone();
                async move {
                    let (canonical_host, lookup, wire_url) = {
                        let mut st = self.lock_state();
                        let canonical_host = st
                            .registry
                            .resolve_host(&target_url, purpose)
                            .ok_or(PolicyError::DestinationNotAllowed(purpose))?;
                        let lookup = st.lookup_or_plan_client(purpose, &route, &canonical_host)?;
                        #[cfg(feature = "test-roots")]
                        let wire_url = match st.test_tls_port_override {
                            Some(port) => rewrite_https_loopback_port(&target_url, port),
                            None => target_url,
                        };
                        #[cfg(not(feature = "test-roots"))]
                        let wire_url = target_url;
                        (canonical_host, lookup, wire_url)
                    };
                    let client = self.finish_client_lookup(lookup)?;
                    let _ = canonical_host;
                    let resp = client
                        .request_bytes(
                            TransportRequest {
                                method,
                                url: wire_url,
                                headers,
                                body,
                            },
                            cancel,
                        )
                        .await
                        .map_err(|e| {
                            PolicyError::Transport(classify_transport_error(&e), e.to_string())
                        })?;
                    if (300..400).contains(&resp.status_code) {
                        return Err(PolicyError::Redirect(resp.status_code));
                    }
                    Ok(resp)
                }
            },
            |_| {},
        )
        .await
    }

    /// Executes a streaming (image/download) HTTP request end-to-end in Rust with
    /// [`IdleGuardedStream`], cold mirror 2-leg racing, and candidate scoring (`NET-04`, `NET-05`, `NET-18`).
    pub async fn execute_stream(
        &self,
        req: PolicyHttpRequest,
        cancel: Option<CancellationToken>,
    ) -> Result<PolicyStreamOutcome, PolicyError> {
        self.execute_stream_inner(req, None, None, None, cancel, true)
            .await
    }

    /// Executes a streaming request like [`Self::execute_stream`] using a caller-owned
    /// shared `Arc<Mutex<ImageRouteTrack>>` (so `select_image_route` publishes the
    /// selected candidate immediately before dialing for headers-stall hedging without
    /// a second `order()` call, `NET-04`) and WITHOUT draining `dart_side_effects`
    /// (`NET-12`).
    pub async fn execute_stream_keep_side_effects_tracked(
        &self,
        req: PolicyHttpRequest,
        shared_track: Option<Arc<Mutex<ImageRouteTrack>>>,
        on_candidate_selected: Option<ImageCandidateSelectedCallback>,
        cancel: Option<CancellationToken>,
    ) -> Result<PolicyStreamOutcome, PolicyError> {
        self.execute_stream_inner(
            req,
            shared_track,
            on_candidate_selected,
            None,
            cancel,
            false,
        )
        .await
    }

    async fn execute_stream_inner(
        &self,
        req: PolicyHttpRequest,
        shared_track: Option<Arc<Mutex<ImageRouteTrack>>>,
        on_candidate_selected: Option<ImageCandidateSelectedCallback>,
        idle_timeout_override: Option<Duration>,
        cancel: Option<CancellationToken>,
        drain_effects: bool,
    ) -> Result<PolicyStreamOutcome, PolicyError> {
        let can_replay = req.can_replay();
        let purpose = req.purpose;
        let race_when_cold = purpose == PixivDestinationPurpose::Image && can_replay;
        let method = req.method.clone();
        let headers = req.headers.clone();
        let body = req.body.clone();
        let url = req.url.clone();
        let has_range_header = headers.iter().any(|(k, _)| k.eq_ignore_ascii_case("range"));
        let mut pin = req.pin;
        let track_arc = shared_track.or_else(|| req.track.map(|t| Arc::new(Mutex::new(t))));
        let on_selected_ref = on_candidate_selected.as_deref();

        let (stream, route) = self
            .run_ladder_shared(
                purpose,
                &url,
                can_replay,
                race_when_cold,
                req.background,
                pin.as_mut(),
                track_arc.as_ref(),
                on_selected_ref,
                cancel.clone(),
                |route, target_url| {
                    let method = method.clone();
                    let headers = headers.clone();
                    let body = body.clone();
                    let cancel = cancel.clone();
                    async move {
                        let (canonical_host, guard_cfg, observe_image, lookup, wire_url) = {
                            let mut st = self.lock_state();
                            let host = st
                                .registry
                                .resolve_host(&target_url, purpose)
                                .ok_or(PolicyError::DestinationNotAllowed(purpose))?;
                            let cfg = IdleGuardConfig {
                                headers_timeout: st.image_headers_timeout,
                                idle_timeout: idle_timeout_override
                                    .unwrap_or(st.image_idle_timeout),
                                headers_stall: st.image_headers_stall,
                                body_stall: st.image_body_stall,
                            };
                            let lookup = st.lookup_or_plan_client(purpose, &route, &host)?;
                            #[cfg(feature = "test-roots")]
                            let wire_url = match st.test_tls_port_override {
                                Some(port) => rewrite_https_loopback_port(&target_url, port),
                                None => target_url,
                            };
                            #[cfg(not(feature = "test-roots"))]
                            let wire_url = target_url;
                            let observe = is_pixiv_image(purpose, &host);
                            (host, cfg, observe, lookup, wire_url)
                        };
                        let client = self.finish_client_lookup(lookup)?;
                        let caller_cancel = cancel.unwrap_or_default();
                        let abort_token = CancellationToken::new();
                        let started_at = Instant::now();

                        let open_fut = client.request_stream(
                            TransportRequest {
                                method,
                                url: wire_url,
                                headers,
                                body,
                            },
                            Some(abort_token.clone()),
                        );

                        let (raw_stream, headers_elapsed) = guard_headers(
                            open_fut,
                            guard_cfg,
                            &caller_cancel,
                            &abort_token,
                            || {
                                if observe_image {
                                    self.lock_state().image_route_failed(
                                        &canonical_host,
                                        &route,
                                        (self.clock)(),
                                    );
                                }
                            },
                        )
                        .await
                        .map_err(|e| {
                            PolicyError::Transport(classify_transport_error(&e), e.to_string())
                        })?;

                        let status = raw_stream.head.status_code;
                        if (300..400).contains(&status) {
                            abort_token.cancel();
                            return Err(PolicyError::Redirect(status));
                        }

                        let on_end = if observe_image {
                            let needs_body_observer = {
                                let mut st = self.lock_state();
                                if has_range_header && (status == 200 || status == 206) {
                                    if let Some(cand) = st.current_candidate(&route) {
                                        st.note_image_route_ranges(
                                            &route.revision.network_identity,
                                            &cand,
                                            status == 206,
                                        );
                                    }
                                }
                                if status >= 500 {
                                    st.image_route_failed(&canonical_host, &route, (self.clock)());
                                    false
                                } else if !(200..300).contains(&status) {
                                    if let Some(cand) = st.current_candidate(&route) {
                                        st.image_scores.release(&cand);
                                    }
                                    false
                                } else {
                                    true
                                }
                            };
                            if needs_body_observer {
                                let state_ref = Arc::clone(&self.state);
                                let clock_ref = Arc::clone(&self.clock);
                                let route_for_cb = route.clone();
                                let host_for_cb = canonical_host.clone();
                                Some(Box::new(move |outcome: BodyOutcome| {
                                    let now_ms = (clock_ref)();
                                    let mut st =
                                        state_ref.lock().unwrap_or_else(|e| e.into_inner());
                                    match outcome {
                                        BodyOutcome::Loaded {
                                            headers_us,
                                            total_us,
                                            bytes,
                                        } => {
                                            if let Some(cand) = st.current_candidate(&route_for_cb)
                                            {
                                                let sample = ImageRouteSample::load(
                                                    cand, headers_us, total_us, bytes, now_ms,
                                                );
                                                let id =
                                                    route_for_cb.revision.network_identity.clone();
                                                st.record_image_route_sample(&id, sample, now_ms);
                                            }
                                            st.image_route_loaded(&host_for_cb, &route_for_cb);
                                        }
                                        BodyOutcome::Failed => {
                                            st.image_route_failed(
                                                &host_for_cb,
                                                &route_for_cb,
                                                now_ms,
                                            );
                                        }
                                        BodyOutcome::Abandoned => {
                                            if let Some(cand) = st.current_candidate(&route_for_cb)
                                            {
                                                st.image_scores.release(&cand);
                                            }
                                        }
                                    }
                                })
                                    as crate::policy::idle_guard::BodyOutcomeCallback)
                            } else {
                                None
                            }
                        } else {
                            None
                        };

                        let head = raw_stream.head.clone();
                        Ok(IdleGuardedStream::new(
                            head,
                            raw_stream,
                            guard_cfg,
                            caller_cancel,
                            abort_token,
                            started_at,
                            headers_elapsed,
                            on_end,
                        ))
                    }
                },
                |mut losing_stream: IdleGuardedStream<StreamingResponse>| {
                    losing_stream.cancel();
                },
            )
            .await?;

        let track = track_arc.map(|arc| arc.lock().unwrap_or_else(|e| e.into_inner()).clone());
        let side_effects = if drain_effects {
            self.drain_side_effects()
        } else {
            Vec::new()
        };
        Ok(PolicyStreamOutcome {
            stream,
            route,
            pin,
            track,
            side_effects,
        })
    }

    /// Opens an image/download transfer starting from byte 0 with automatic
    /// `NET-15`/`NET-16` range continuation when the initial response is a sized 206.
    pub async fn execute_continued_fetch(
        self: &Arc<Self>,
        req: PolicyHttpRequest,
        config: ContinuedFetchConfig,
        cancel: Option<CancellationToken>,
    ) -> Result<PolicyContinuedOutcome, PolicyError> {
        self.execute_continued_fetch_inner(req, 0, config, None, cancel, true)
            .await
    }

    /// Opens an image/download transfer starting at `resume_offset` (`0` for fresh
    /// transfers, `> 0` for resumed transfers) with automatic `NET-15`/`NET-16`
    /// range continuation, `Content-Range` start/total validation, and optional
    /// per-chunk idle timeout override.
    pub async fn execute_continued_fetch_from(
        self: &Arc<Self>,
        req: PolicyHttpRequest,
        resume_offset: u64,
        config: ContinuedFetchConfig,
        idle_timeout_override: Option<Duration>,
        cancel: Option<CancellationToken>,
    ) -> Result<PolicyContinuedOutcome, PolicyError> {
        self.execute_continued_fetch_inner(
            req,
            resume_offset,
            config,
            idle_timeout_override,
            cancel,
            true,
        )
        .await
    }

    /// Opens a continued transfer without draining `dart_side_effects` (`NET-15`).
    pub async fn execute_continued_fetch_keep_side_effects(
        self: &Arc<Self>,
        req: PolicyHttpRequest,
        config: ContinuedFetchConfig,
        cancel: Option<CancellationToken>,
    ) -> Result<PolicyContinuedOutcome, PolicyError> {
        self.execute_continued_fetch_inner(req, 0, config, None, cancel, false)
            .await
    }

    async fn execute_continued_fetch_inner(
        self: &Arc<Self>,
        mut req: PolicyHttpRequest,
        resume_offset: u64,
        config: ContinuedFetchConfig,
        idle_timeout_override: Option<Duration>,
        cancel: Option<CancellationToken>,
        drain_effects: bool,
    ) -> Result<PolicyContinuedOutcome, PolicyError> {
        if resume_offset > 0 {
            req.headers
                .retain(|(k, _)| !k.eq_ignore_ascii_case("range"));
            req.headers
                .push(("range".to_owned(), format!("bytes={resume_offset}-")));
        } else {
            let has_range = req
                .headers
                .iter()
                .any(|(k, _)| k.eq_ignore_ascii_case("range"));
            if !has_range {
                req.headers
                    .push(("range".to_owned(), "bytes=0-".to_owned()));
            }
        }
        let base_headers: Vec<(String, String)> = req
            .headers
            .iter()
            .filter(|(k, _)| {
                !k.eq_ignore_ascii_case("range") && !k.eq_ignore_ascii_case("if-range")
            })
            .cloned()
            .collect();
        let mut pin = req.pin.clone().unwrap_or_default();
        if resume_offset > 0 {
            pin.resuming = true;
        }
        req.pin = Some(pin);

        let caller_cancel = cancel.unwrap_or_default();
        let outcome = self
            .execute_stream_inner(
                req.clone(),
                None,
                None,
                idle_timeout_override,
                Some(caller_cancel.clone()),
                drain_effects,
            )
            .await?;
        let status = outcome.stream.head.status_code;
        let content_range = find_header(&outcome.stream.head.headers, "content-range");
        let etag = find_header(&outcome.stream.head.headers, "etag");

        if status != 206 {
            return Ok(PolicyContinuedOutcome::Plain(outcome));
        }

        let parsed = content_range
            .as_deref()
            .and_then(parfait_core::net::range::parse_content_range);
        let valid_resume = parsed
            .as_ref()
            .is_some_and(|r| r.total.is_some() && r.start == resume_offset);
        if !valid_resume {
            let mut stream = outcome.stream;
            stream.cancel();
            return Err(PolicyError::ContinuedFetchMismatch(format!(
                "asked bytes={resume_offset}-, got {}",
                content_range.as_deref().unwrap_or("null")
            )));
        }

        let head = outcome.stream.head.clone();
        let active_pin = outcome.pin.clone().unwrap_or_default();
        let first = OpenedRangeResponse {
            status_code: status,
            content_range,
            etag,
            stream: outcome.stream,
            abort_token: CancellationToken::new(),
        };
        let opener = PolicyContinuationOpener {
            policy: Arc::clone(self),
            purpose: req.purpose,
            url: req.url,
            base_headers,
            idle_timeout_override,
            pin: std::sync::Mutex::new(active_pin),
        };
        let stream = ContinuedFetchStream::new(first, opener, config, caller_cancel).map_err(
            |e| match e {
                ContinuedFetchError::Mismatch(msg) => PolicyError::ContinuedFetchMismatch(msg),
                ContinuedFetchError::Cancelled => {
                    PolicyError::Transport(NetworkFailureKind::Cancelled, "cancelled".to_owned())
                }
                ContinuedFetchError::Disposed => PolicyError::Disposed,
                ContinuedFetchError::LocalNetworkBlocked(host) => {
                    PolicyError::LocalNetworkBlocked(host)
                }
                ContinuedFetchError::Transport(fk, msg) => PolicyError::Transport(fk, msg),
            },
        )?;
        Ok(PolicyContinuedOutcome::Continued {
            head,
            stream,
            route: outcome.route,
            side_effects: outcome.side_effects,
        })
    }
}

struct RaceSelectState {
    attempted_keys: BTreeSet<String>,
    attempted_kinds: HashSet<NetworkRouteKind>,
    memo: HostResolveMemo,
}

/// [`ContinuationOpener`] backed by [`ParfaitNetworkPolicy::execute_stream`].
pub struct PolicyContinuationOpener {
    policy: Arc<ParfaitNetworkPolicy>,
    purpose: PixivDestinationPurpose,
    url: String,
    base_headers: Vec<(String, String)>,
    idle_timeout_override: Option<Duration>,
    pin: std::sync::Mutex<ImageRoutePin>,
}

impl PolicyContinuationOpener {
    fn next_pin(&self, elsewhere: bool) -> ImageRoutePin {
        let current = self.pin.lock().unwrap_or_else(|e| e.into_inner()).clone();
        if elsewhere {
            ImageRoutePin::away_from(&current)
        } else {
            current
        }
    }

    fn adopt_pin(&self, updated: Option<ImageRoutePin>) {
        if let Some(pin) = updated {
            if pin.route.is_some() {
                *self.pin.lock().unwrap_or_else(|e| e.into_inner()) = pin;
            }
        }
    }
}

impl ContinuationOpener<IdleGuardedStream<StreamingResponse>> for PolicyContinuationOpener {
    fn open(
        &self,
        start_byte: u64,
        if_range: Option<String>,
        elsewhere: bool,
        cancel: CancellationToken,
    ) -> Pin<
        Box<
            dyn Future<
                    Output = Result<
                        OpenedRangeResponse<IdleGuardedStream<StreamingResponse>>,
                        ContinuedFetchError,
                    >,
                > + Send
                + '_,
        >,
    > {
        let mut headers = self.base_headers.clone();
        headers.push(("range".to_owned(), format!("bytes={start_byte}-")));
        if let Some(etag) = if_range {
            headers.push(("if-range".to_owned(), etag));
        }
        let pin = self.next_pin(elsewhere);
        let req = PolicyHttpRequest {
            purpose: self.purpose,
            method: "GET".to_owned(),
            url: self.url.clone(),
            headers,
            body: Vec::new(),
            background: false,
            pin: Some(pin),
            track: None,
        };
        Box::pin(async move {
            // Do NOT drain `dart_side_effects` during continuation hops (`NET-15`):
            // preserves NET-15 range-ignoring notes & concurrently queued effects.
            let outcome = self
                .policy
                .execute_stream_inner(
                    req,
                    None,
                    None,
                    self.idle_timeout_override,
                    Some(cancel.clone()),
                    false,
                )
                .await
                .map_err(|err| match err {
                    PolicyError::Disposed => ContinuedFetchError::Disposed,
                    PolicyError::LocalNetworkBlocked(host) => {
                        ContinuedFetchError::LocalNetworkBlocked(host)
                    }
                    other if other.failure_kind() == NetworkFailureKind::Cancelled => {
                        ContinuedFetchError::Cancelled
                    }
                    other => {
                        ContinuedFetchError::Transport(other.failure_kind(), other.to_string())
                    }
                })?;
            self.adopt_pin(outcome.pin);
            let status_code = outcome.stream.head.status_code;
            let content_range = find_header(&outcome.stream.head.headers, "content-range");
            let etag = find_header(&outcome.stream.head.headers, "etag");
            Ok(OpenedRangeResponse {
                status_code,
                content_range,
                etag,
                stream: outcome.stream,
                abort_token: cancel,
            })
        })
    }
}

fn find_header(headers: &[(String, String)], name: &str) -> Option<String> {
    headers
        .iter()
        .find(|(k, _)| k.eq_ignore_ascii_case(name))
        .map(|(_, v)| v.clone())
}

#[derive(Default)]
struct HostResolveMemo {
    revision_value: Option<i64>,
    result: Option<Result<ResolvedHost, PolicyError>>,
}

impl HostResolveMemo {
    async fn resolve(
        &mut self,
        policy: &ParfaitNetworkPolicy,
        host: &str,
        cancel: Option<CancellationToken>,
    ) -> Result<ResolvedHost, PolicyError> {
        let rev_value = policy.revision().value;
        if self.revision_value != Some(rev_value) {
            self.revision_value = Some(rev_value);
            self.result = Some(policy.resolve_host(host, cancel).await);
        }
        self.result.clone().unwrap_or_else(|| {
            Err(PolicyError::Transport(
                NetworkFailureKind::Dns,
                "no resolve".into(),
            ))
        })
    }
}

enum RaceOutcome<T> {
    Success {
        route: NetworkRoute,
        value: T,
    },
    Failure {
        route: NetworkRoute,
        error: PolicyError,
        latency_ms: u64,
    },
}

async fn race_send<T, F, Fut>(
    route: NetworkRoute,
    url: String,
    attempt: &F,
    cancel: Option<CancellationToken>,
) -> RaceOutcome<T>
where
    F: Fn(NetworkRoute, String) -> Fut + Send + Sync,
    Fut: Future<Output = Result<T, PolicyError>> + Send,
{
    let started = Instant::now();
    if cancel.as_ref().is_some_and(CancellationToken::is_cancelled) {
        return RaceOutcome::Failure {
            route,
            error: PolicyError::Transport(NetworkFailureKind::Cancelled, "cancelled".to_owned()),
            latency_ms: 0,
        };
    }
    match attempt(route.clone(), url).await {
        Ok(value) => RaceOutcome::Success { route, value },
        Err(error) => RaceOutcome::Failure {
            route,
            error,
            latency_ms: started.elapsed().as_millis() as u64,
        },
    }
}

fn map_resolver_error(err: ResolverError) -> PolicyError {
    match err {
        ResolverError::LocalNetworkBlocked(host) => PolicyError::LocalNetworkBlocked(host),
        other => PolicyError::Transport(classify_resolver_error(&other), other.to_string()),
    }
}

fn is_cancelled_err(err: &PolicyError, cancel: Option<&CancellationToken>) -> bool {
    cancel.is_some_and(CancellationToken::is_cancelled)
        || err.failure_kind() == NetworkFailureKind::Cancelled
}

/// Default TTL constant re-export for FFI & callers.
pub const ROUTE_MEMORY_TTL_MS: i64 = DEFAULT_ROUTE_MEMORY_TTL_MS;

#[cfg(feature = "test-roots")]
pub(crate) fn rewrite_https_loopback_port(url: &str, port: u16) -> String {
    let Some((scheme, rest)) = url.split_once("://") else {
        return url.to_owned();
    };
    let split_idx = rest.find(['/', '?']).unwrap_or(rest.len());
    let (authority, suffix) = rest.split_at(split_idx);
    let host = authority.split(':').next().unwrap_or(authority);
    format!("{scheme}://{host}:{port}{suffix}")
}

#[cfg(test)]
mod tests {
    use std::net::Ipv4Addr;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::time::Duration;

    use super::*;
    use crate::resolver::BoxFuture;

    struct StaticEchResolver {
        addr: IpAddr,
        front: IpAddr,
        calls: AtomicUsize,
    }

    impl SecureResolver for StaticEchResolver {
        fn resolve(
            &self,
            host: String,
            revision: NetworkRevision,
            _cancel: Option<CancellationToken>,
        ) -> BoxFuture<'_, Result<ResolvedHost, ResolverError>> {
            self.calls.fetch_add(1, Ordering::Relaxed);
            let addr = self.addr;
            Box::pin(async move {
                Ok(ResolvedHost {
                    host,
                    addresses: vec![addr],
                    dns_source: DnsSource::Doh,
                    revision,
                    ttl: Duration::from_secs(60),
                })
            })
        }

        fn supports_ech(&self) -> bool {
            true
        }

        fn lookup_ech_config(
            &self,
            _front_host: String,
            _revision: NetworkRevision,
            _cancel: Option<CancellationToken>,
        ) -> BoxFuture<'_, Result<EchConfigResult, ResolverError>> {
            let front = self.front;
            Box::pin(async move {
                Ok(EchConfigResult {
                    ech_config: vec![0x00, 0x04, 0xfe, 0x0d],
                    ttl: Duration::from_secs(60),
                    front_addresses: vec![front],
                })
            })
        }
    }

    #[tokio::test]
    async fn ladder_enforces_net_06_non_idempotent_timeout_guard() {
        let resolver = Arc::new(StaticEchResolver {
            addr: IpAddr::V4(Ipv4Addr::new(104, 18, 10, 118)),
            front: IpAddr::V4(Ipv4Addr::new(104, 18, 11, 118)),
            calls: AtomicUsize::new(0),
        });
        let policy = ParfaitNetworkPolicy::new(PolicyConfig::default(), resolver);
        let tried = Arc::new(Mutex::new(Vec::new()));
        let tried_ref = Arc::clone(&tried);

        // Non-idempotent POST timing out on ECH MUST NOT replay on dohRealSni or direct.
        let err = policy
            .run_ladder::<(), _, _, _>(
                PixivDestinationPurpose::AppApi,
                "https://app-api.pixiv.net/v1/illust/bookmark/add",
                false,
                false,
                false,
                None,
                None,
                None,
                move |route, _| {
                    tried_ref.lock().unwrap().push(route.kind);
                    async {
                        Err(PolicyError::Transport(
                            NetworkFailureKind::Timeout,
                            "timed out after send".to_owned(),
                        ))
                    }
                },
                |_| {},
            )
            .await
            .unwrap_err();
        assert_eq!(err.failure_kind(), NetworkFailureKind::Timeout);
        assert_eq!(*tried.lock().unwrap(), vec![NetworkRouteKind::Ech]);
        assert_eq!(policy.diagnostics_events().len(), 1);
    }

    #[tokio::test]
    async fn ladder_advances_unsent_post_and_races_cold_mirror_with_replacement() {
        let resolver = Arc::new(StaticEchResolver {
            addr: IpAddr::V4(Ipv4Addr::new(104, 18, 10, 118)),
            front: IpAddr::V4(Ipv4Addr::new(104, 18, 11, 118)),
            calls: AtomicUsize::new(0),
        });
        let mut cfg = PolicyConfig::default();
        cfg.extra_image_hosts.insert("i.pixiv.re".to_owned());
        let policy = ParfaitNetworkPolicy::new(cfg, resolver);

        // Cold mirror races direct + noSni; direct stalls, noSni fails with cert mismatch
        // (retry-eligible on noSni!), replacement leg dohRealSni wins immediately!
        let tried = Arc::new(Mutex::new(Vec::new()));
        let tried_ref = Arc::clone(&tried);
        let (val, winner) = policy
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pixiv.re/img-original/1.jpg",
                true,
                true,
                false,
                None,
                None,
                None,
                move |route, _| {
                    tried_ref.lock().unwrap().push(route.kind);
                    async move {
                        match route.kind {
                            NetworkRouteKind::Direct => {
                                tokio::time::sleep(Duration::from_secs(5)).await;
                                Ok("direct")
                            }
                            NetworkRouteKind::NoSni => Err(PolicyError::Transport(
                                NetworkFailureKind::CertificateMismatch,
                                "default vhost mismatch".into(),
                            )),
                            NetworkRouteKind::DohRealSni => Ok("doh"),
                            _ => unreachable!(),
                        }
                    }
                },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(val, "doh");
        assert_eq!(winner.kind, NetworkRouteKind::DohRealSni);
        assert!(policy.has_strict_route_memory("i.pixiv.re", None));
    }

    struct SlowDohResolver {
        delay: Duration,
    }

    impl SecureResolver for SlowDohResolver {
        fn resolve(
            &self,
            host: String,
            revision: NetworkRevision,
            cancel: Option<CancellationToken>,
        ) -> BoxFuture<'_, Result<ResolvedHost, ResolverError>> {
            let delay = self.delay;
            Box::pin(async move {
                let token = cancel.unwrap_or_default();
                tokio::select! {
                    _ = token.cancelled() => Err(ResolverError::Cancelled),
                    _ = tokio::time::sleep(delay) => Ok(ResolvedHost {
                        host,
                        addresses: vec![IpAddr::V4(Ipv4Addr::new(104, 18, 10, 118))],
                        dns_source: DnsSource::Doh,
                        revision,
                        ttl: Duration::from_secs(60),
                    }),
                }
            })
        }
    }

    #[tokio::test]
    async fn race_cold_tiers_does_not_block_live_leg_on_slow_doh_and_preserves_error() {
        let mut cfg = PolicyConfig::default();
        cfg.extra_image_hosts.insert("i.pixiv.re".to_owned());
        let slow_policy = ParfaitNetworkPolicy::new(
            cfg.clone(),
            Arc::new(SlowDohResolver {
                delay: Duration::from_secs(10),
            }),
        );

        // Leg A (direct) wins in 10ms even though selecting leg B (noSni) needs a 10s DoH resolve.
        let started = tokio::time::Instant::now();
        let (val, winner) = slow_policy
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pixiv.re/img-original/fast.jpg",
                true,
                true,
                false,
                None,
                None,
                None,
                |route, _| async move {
                    assert_eq!(route.kind, NetworkRouteKind::Direct);
                    tokio::time::sleep(Duration::from_millis(10)).await;
                    Ok("direct-fast")
                },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(val, "direct-fast");
        assert_eq!(winner.kind, NetworkRouteKind::Direct);
        assert!(
            started.elapsed() < Duration::from_secs(1),
            "live leg must not wait for slow DoH replacement selection"
        );

        // When every raced tier fails with retry-eligible errors (Timeout), the real
        // Timeout error kind is preserved instead of replaced by generic Connect.
        let fast_policy = ParfaitNetworkPolicy::new(
            cfg,
            Arc::new(StaticEchResolver {
                addr: IpAddr::V4(Ipv4Addr::new(104, 18, 10, 118)),
                front: IpAddr::V4(Ipv4Addr::new(104, 18, 11, 118)),
                calls: AtomicUsize::new(0),
            }),
        );
        let err = fast_policy
            .run_ladder::<(), _, _, _>(
                PixivDestinationPurpose::Image,
                "https://i.pixiv.re/img-original/timeout.jpg",
                true,
                true,
                false,
                None,
                None,
                None,
                |_, _| async {
                    Err(PolicyError::Transport(
                        NetworkFailureKind::Timeout,
                        "leg timed out".to_owned(),
                    ))
                },
                |_| {},
            )
            .await
            .unwrap_err();
        assert_eq!(err.failure_kind(), NetworkFailureKind::Timeout);
    }

    #[test]
    fn continuation_opener_updates_pinned_route_after_elsewhere_move() {
        let policy = ParfaitNetworkPolicy::new(
            PolicyConfig::default(),
            Arc::new(StaticEchResolver {
                addr: IpAddr::V4(Ipv4Addr::new(104, 18, 10, 118)),
                front: IpAddr::V4(Ipv4Addr::new(104, 18, 11, 118)),
                calls: AtomicUsize::new(0),
            }),
        );
        let opener = PolicyContinuationOpener {
            policy: Arc::new(policy),
            purpose: PixivDestinationPurpose::Image,
            url: "https://i.pximg.net/img-original/1.jpg".to_owned(),
            base_headers: Vec::new(),
            idle_timeout_override: None,
            pin: std::sync::Mutex::new(ImageRoutePin {
                resuming: false,
                away: None,
                route: Some("ech:104.18.10.118".to_owned()),
            }),
        };

        // Hop 1 with elsewhere=true steers away from broken route A.
        let hop1 = opener.next_pin(true);
        assert_eq!(hop1.away.as_deref(), Some("ech:104.18.10.118"));
        assert_eq!(hop1.route, None);

        // Hop 1 succeeds on route B ("origin") and adopts the updated pin.
        opener.adopt_pin(Some(ImageRoutePin {
            resuming: false,
            away: Some("ech:104.18.10.118".to_owned()),
            route: Some("origin".to_owned()),
        }));

        // Hop 2 with elsewhere=false stays pinned on route B ("origin"), NOT reverting to A.
        let hop2 = opener.next_pin(false);
        assert_eq!(hop2.route.as_deref(), Some("origin"));
    }
}
