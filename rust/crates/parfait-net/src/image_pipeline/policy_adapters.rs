//! Concrete adapters bridging [`crate::policy::ParfaitNetworkPolicy`] onto
//! `image_pipeline` (`ImageAttemptBackend`, `FrontDiscoveryBackend`,
//! `OriginRefreshBackend`), plus `ImageMirrorSpec`, `ImageProgressThrottle`, and
//! `ImagePipelineSideEffect`.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::net::IpAddr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::time::{Duration, Instant};

use bytes::Bytes;
use futures_util::stream;
use parfait_core::net::destination::{
    is_public_network_ip, NetworkFailureKind, NetworkMode, NetworkRouteKind,
    PixivDestinationPurpose,
};
use parfait_core::net::identity::{DOWNLOAD_HOSTS, DOWNLOAD_REFERER};
use parfait_core::net::range::parse_content_range;
use parfait_core::net::scores::{ImageRouteSample, ImageRouteScore};
use tokio_util::sync::CancellationToken;

use crate::client::{ParfaitTransportClient, TransportRequest};
use crate::policy::{
    classify_transport_error, is_pixiv_image, route_kind_name, transport_config_for,
    AsyncChunkStream, ContinuedFetchConfig, ContinuedFetchError, ImageRouteTrack as PolicyTrack,
    NetworkRoute, ParfaitNetworkPolicy, PolicyContinuedOutcome, PolicyError, PolicyHttpRequest,
    PolicySideEffect, RouteGroup,
};
use crate::resolver::DnsSource;

use super::front_discovery::{
    FrontDiscoveryBackend, FrontDiscoveryRules, FrontProbeError, FrontProbeHttpResponse,
};
use super::hedge::{
    ImageAttemptBackend, ImageAttemptRequest, ImageAttemptResponse, ImageBodyStream,
};
use super::origin_refresh::{OriginRefreshBackend, ProvenOrigins, ProvenOriginsMemory};
use super::route_discovery::{ImageRouteDiscovery, ImageRouteDiscoveryMemory};
use super::scheduler::BoxFuture;

/// Image mirror selection and pximg URL rewriter (`lib/core/settings/image_mirror.dart`).
///
/// Cache and scheduler keys ALWAYS stay on the canonical `i.pximg.net` /
/// `s.pximg.net` URL; only the outbound wire request is rewritten.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub enum ImageMirrorSpec {
    #[default]
    Direct,
    Preset {
        i_host: String,
        s_host: String,
    },
    CustomPrefix {
        host: String,
        path_prefix: String,
    },
}

impl ImageMirrorSpec {
    /// Parses a persisted `imageSource` string (`i.pximg.net`, preset mirror host,
    /// or custom `https://host[/path]`). Unparseable/unsafe input degrades to [`Self::Direct`].
    pub fn from_source(raw: &str) -> Self {
        let trimmed = raw.trim();
        if trimmed.is_empty() || trimmed == "i.pximg.net" || trimmed == "auto" {
            return Self::Direct;
        }
        match trimmed {
            "i.pixiv.cat" => Self::Preset {
                i_host: "i.pixiv.cat".to_owned(),
                s_host: "s.pixiv.cat".to_owned(),
            },
            "i.pixiv.re" => Self::Preset {
                i_host: "i.pixiv.re".to_owned(),
                s_host: "s.pixiv.re".to_owned(),
            },
            "i.pixiv.nl" => Self::Preset {
                i_host: "i.pixiv.nl".to_owned(),
                s_host: "s.pixiv.nl".to_owned(),
            },
            other => Self::parse_custom_prefix(other).unwrap_or(Self::Direct),
        }
    }

    pub fn from_optional(raw: Option<&str>) -> Self {
        raw.map(Self::from_source).unwrap_or(Self::Direct)
    }

    /// Extra image-purpose allowlist hosts required by this mirror selection.
    pub fn extra_hosts(&self) -> BTreeSet<String> {
        let mut out = BTreeSet::new();
        match self {
            Self::Direct => {}
            Self::Preset { i_host, s_host } => {
                out.insert(i_host.clone());
                out.insert(s_host.clone());
            }
            Self::CustomPrefix { host, .. } => {
                out.insert(host.clone());
            }
        }
        out
    }

    /// Rewrites `canonical_url` when its host is `i.pximg.net` or `s.pximg.net`;
    /// leaves direct mode, non-pximg URLs, and unparseable inputs untouched.
    pub fn rewrite_url(&self, canonical_url: &str) -> String {
        if matches!(self, Self::Direct) {
            return canonical_url.to_owned();
        }
        let Some((scheme, rest)) = canonical_url.split_once("://") else {
            return canonical_url.to_owned();
        };
        let (authority, tail) = match rest.find(['/', '?', '#']) {
            Some(idx) => (&rest[..idx], &rest[idx..]),
            None => (rest, ""),
        };
        if authority.contains('@') {
            return canonical_url.to_owned();
        }
        let (host_part, port_part) = match authority.split_once(':') {
            Some((h, p)) => (h, Some(p)),
            None => (authority, None),
        };
        let lower_host = host_part.to_ascii_lowercase();
        if !DOWNLOAD_HOSTS.contains(&lower_host.as_str()) {
            return canonical_url.to_owned();
        }

        match self {
            Self::Direct => canonical_url.to_owned(),
            Self::Preset { i_host, s_host } => {
                let target_host = if lower_host == "i.pximg.net" {
                    i_host
                } else {
                    s_host
                };
                match port_part {
                    Some(port) => format!("{scheme}://{target_host}:{port}{tail}"),
                    None => format!("{scheme}://{target_host}{tail}"),
                }
            }
            Self::CustomPrefix { host, path_prefix } => {
                let (path_only, query_frag) = match tail.find(['?', '#']) {
                    Some(idx) => (&tail[..idx], &tail[idx..]),
                    None => (tail, ""),
                };
                let joined_path = join_paths(path_prefix, path_only);
                format!("https://{host}{joined_path}{query_frag}")
            }
        }
    }

    fn parse_custom_prefix(raw: &str) -> Option<Self> {
        let trimmed = raw.trim();
        if trimmed.is_empty() || trimmed.bytes().any(|b| b.is_ascii_whitespace()) {
            return None;
        }
        let candidate = if trimmed.contains("://") {
            trimmed.to_owned()
        } else {
            format!("https://{trimmed}")
        };
        let (scheme, rest) = candidate.split_once("://")?;
        if !scheme.eq_ignore_ascii_case("https") {
            return None;
        }
        if rest.contains('?') || rest.contains('#') {
            return None;
        }
        let (authority, raw_path) = match rest.find('/') {
            Some(idx) => (&rest[..idx], &rest[idx..]),
            None => (rest, ""),
        };
        if authority.is_empty() || authority.contains('@') {
            return None;
        }
        let host = match authority.split_once(':') {
            Some((h, port)) => {
                if port != "443" {
                    return None;
                }
                h
            }
            None => authority,
        };
        let lower = host.to_ascii_lowercase();
        if lower.is_empty()
            || lower.ends_with('.')
            || lower.contains("..")
            || lower.parse::<IpAddr>().is_ok()
            || !lower.bytes().all(|b| b.is_ascii() && b > 0x20)
        {
            return None;
        }
        let path_prefix = raw_path.trim_end_matches('/').to_owned();
        Some(Self::CustomPrefix {
            host: lower,
            path_prefix,
        })
    }
}

fn join_paths(prefix: &str, suffix: &str) -> String {
    if prefix.is_empty() || prefix == "/" {
        return suffix.to_owned();
    }
    if suffix.is_empty() || suffix == "/" {
        return prefix.to_owned();
    }
    match (prefix.ends_with('/'), suffix.starts_with('/')) {
        (true, true) => format!("{prefix}{}", &suffix[1..]),
        (false, false) => format!("{prefix}/{suffix}"),
        _ => format!("{prefix}{suffix}"),
    }
}

/// Persistence side-effect event emitted by [`super::ParfaitImagePipeline`] for
/// the host's single-writer preference layer (`NET-12`, `PREF-09`).
#[derive(Debug, Clone, PartialEq)]
pub enum ImagePipelineSideEffect {
    LearnedFastRoute {
        host: String,
        address: IpAddr,
    },
    LearnedGroupKind {
        network_identity: String,
        group: RouteGroup,
        kind: NetworkRouteKind,
    },
    ImageSample {
        network_identity: String,
        sample: ImageRouteSample,
    },
    ImageRangeNote {
        network_identity: String,
        candidate: String,
        served: bool,
    },
    ImageHostExhausted {
        host: String,
    },
    RouteDiscoveryUpdated {
        network_identity: String,
        discovery: ImageRouteDiscovery,
    },
    ProvenOriginsUpdated {
        origins: ProvenOrigins,
    },
}

impl From<PolicySideEffect> for ImagePipelineSideEffect {
    fn from(effect: PolicySideEffect) -> Self {
        match effect {
            PolicySideEffect::LearnedFastRoute { host, address } => {
                Self::LearnedFastRoute { host, address }
            }
            PolicySideEffect::LearnedGroupKind {
                network_identity,
                group,
                kind,
            } => Self::LearnedGroupKind {
                network_identity,
                group,
                kind,
            },
            PolicySideEffect::ImageSample {
                network_identity,
                sample,
            } => Self::ImageSample {
                network_identity,
                sample,
            },
            PolicySideEffect::ImageRangeNote {
                network_identity,
                candidate,
                served,
            } => Self::ImageRangeNote {
                network_identity,
                candidate,
                served,
            },
            PolicySideEffect::ImageHostExhausted { host } => Self::ImageHostExhausted { host },
        }
    }
}

/// Throttles per-transfer byte progress updates: first bytes immediately, then
/// each further tenth of a known total at most once every `interval` (`100 ms`).
/// Without a known total, only the first report fires (`ImageProgressThrottle`).
#[derive(Debug, Clone)]
pub struct ImageProgressThrottle {
    interval_ms: i64,
    last_at_ms: Option<i64>,
    last_step: u64,
}

impl ImageProgressThrottle {
    pub const DEFAULT_INTERVAL: Duration = Duration::from_millis(100);
    pub const STEPS: u64 = 10;

    pub fn new(interval: Duration) -> Self {
        Self {
            interval_ms: interval.as_millis().min(i64::MAX as u128) as i64,
            last_at_ms: None,
            last_step: 0,
        }
    }

    pub fn should_report(&mut self, received: u64, total: Option<u64>, now_ms: i64) -> bool {
        let step = match total {
            Some(t) if t > 0 => received.saturating_mul(Self::STEPS) / t,
            _ => 0,
        };
        if let Some(last_at) = self.last_at_ms {
            if step <= self.last_step || now_ms.saturating_sub(last_at) < self.interval_ms {
                return false;
            }
        }
        self.last_at_ms = Some(now_ms);
        self.last_step = step;
        true
    }
}

impl Default for ImageProgressThrottle {
    fn default() -> Self {
        Self::new(Self::DEFAULT_INTERVAL)
    }
}

/// Callback invoked whenever policy execution emits [`PolicySideEffect`]s.
pub type PolicySideEffectSink = Arc<dyn Fn(Vec<PolicySideEffect>) + Send + Sync>;

/// Response returned when opening an `/img-original/` range-continued transfer.
pub struct PolicyOriginalResponse {
    pub status_code: u16,
    pub total_bytes: Option<u64>,
    pub route: Option<String>,
    pub body: ImageBodyStream<PolicyError>,
}

/// Concrete [`ImageAttemptBackend`] and `/img-original/` [`ContinuedFetchStream`]
/// adapter built directly over a shared [`Arc<ParfaitNetworkPolicy>`].
#[derive(Clone)]
pub struct PolicyImageAttemptBackend {
    policy: Arc<ParfaitNetworkPolicy>,
    mirror: Arc<RwLock<ImageMirrorSpec>>,
    referer: String,
    continued_config: ContinuedFetchConfig,
    on_side_effects: PolicySideEffectSink,
    discovery_memory: Option<ImageRouteDiscoveryMemory>,
    bootstrap_no_sni_enabled: Option<Arc<AtomicBool>>,
}

impl PolicyImageAttemptBackend {
    pub fn new(
        policy: Arc<ParfaitNetworkPolicy>,
        mirror: Arc<RwLock<ImageMirrorSpec>>,
        referer: impl Into<String>,
        continued_config: ContinuedFetchConfig,
        on_side_effects: PolicySideEffectSink,
    ) -> Self {
        Self {
            policy,
            mirror,
            referer: referer.into(),
            continued_config,
            on_side_effects,
            discovery_memory: None,
            bootstrap_no_sni_enabled: None,
        }
    }

    /// Attaches discovery memory and the bootstrap-origin flag so primary
    /// attempts can pre-seed `ImageRouteTrack::sent` with the policy's top
    /// candidate before `execute_stream` returns headers (enabling 2.5s
    /// headers-stall hedging while `PolicyHttpRequest::track` is passed by value).
    pub fn with_route_hint_sources(
        mut self,
        discovery_memory: ImageRouteDiscoveryMemory,
        bootstrap_no_sni_enabled: Arc<AtomicBool>,
    ) -> Self {
        self.discovery_memory = Some(discovery_memory);
        self.bootstrap_no_sni_enabled = Some(bootstrap_no_sni_enabled);
        self
    }

    /// Creates a minimal standalone backend with direct routing and default
    /// `DOWNLOAD_REFERER` (useful when wiring [`super::HedgedImageFetch`] directly).
    pub fn direct(policy: Arc<ParfaitNetworkPolicy>) -> Self {
        Self::new(
            policy,
            Arc::new(RwLock::new(ImageMirrorSpec::Direct)),
            DOWNLOAD_REFERER,
            ContinuedFetchConfig::default(),
            Arc::new(|_| {}),
        )
    }

    fn rewrite_url(&self, canonical_url: &str) -> String {
        self.mirror
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .rewrite_url(canonical_url)
    }

    fn image_headers(&self) -> Vec<(String, String)> {
        vec![("referer".to_owned(), self.referer.clone())]
    }

    fn predict_first_image_candidate(&self, background: bool) -> Option<String> {
        if self.policy.mode() == NetworkMode::DirectOnly {
            return None;
        }
        let mut candidates: Vec<String> = Vec::new();
        if let Some(ech) = self.policy.cached_ech_config() {
            if !ech.ech_config.is_empty() {
                let id = self.policy.revision().network_identity;
                let fronts = match &self.discovery_memory {
                    Some(mem) => mem
                        .discovery_or_initial(&id)
                        .fronts_after(&ech.front_addresses),
                    None => ImageRouteDiscovery::initial().fronts_after(&ech.front_addresses),
                };
                for front in fronts {
                    candidates.push(format!("ech:{front}"));
                }
            }
        }
        if self
            .bootstrap_no_sni_enabled
            .as_ref()
            .is_some_and(|flag| flag.load(Ordering::Acquire))
        {
            candidates.push("origin".to_owned());
        }
        if candidates.is_empty() {
            return None;
        }
        self.policy
            .image_scores_order(&candidates, background, None)
            .into_iter()
            .next()
    }

    /// Opens an `/img-original/` transfer using `ParfaitNetworkPolicy::execute_continued_fetch`
    /// (`NET-15`, `NET-16`), falling back cleanly to a plain 200 stream when the
    /// server ignores `Range`.
    pub async fn open_original(
        &self,
        canonical_url: &str,
        background: bool,
        cancel: CancellationToken,
    ) -> Result<PolicyOriginalResponse, PolicyError> {
        let target_url = self.rewrite_url(canonical_url);
        let req = PolicyHttpRequest {
            purpose: PixivDestinationPurpose::Image,
            method: "GET".to_owned(),
            url: target_url,
            headers: self.image_headers(),
            body: Vec::new(),
            background,
            pin: None,
            track: None,
        };

        let outcome = self
            .policy
            .execute_continued_fetch(req, self.continued_config, Some(cancel))
            .await?;

        match outcome {
            PolicyContinuedOutcome::Continued {
                head,
                stream: cf_stream,
                route,
                side_effects,
            } => {
                if !side_effects.is_empty() {
                    (self.on_side_effects)(side_effects);
                }
                let total_bytes = find_header(&head.headers, "content-range")
                    .and_then(|raw| parse_content_range(&raw))
                    .and_then(|r| r.total);
                let route_label = route_label(&route);
                let policy = Arc::clone(&self.policy);
                let sink = Arc::clone(&self.on_side_effects);
                let body: ImageBodyStream<PolicyError> = Box::pin(stream::unfold(
                    (Some(cf_stream), DrainOnDrop { policy, sink }),
                    |(mut opt_stream, drain)| async move {
                        let cf = opt_stream.as_mut()?;
                        match cf.next_chunk().await {
                            Ok(Some(chunk)) => Some((Ok(Bytes::from(chunk)), (opt_stream, drain))),
                            Ok(None) => {
                                drop(opt_stream);
                                drain.flush();
                                None
                            }
                            Err(err) => {
                                opt_stream = None;
                                drain.flush();
                                Some((Err(map_continued_error(err)), (opt_stream, drain)))
                            }
                        }
                    },
                ));
                Ok(PolicyOriginalResponse {
                    status_code: 200,
                    total_bytes,
                    route: Some(route_label),
                    body,
                })
            }
            PolicyContinuedOutcome::Plain(plain) => {
                if !plain.side_effects.is_empty() {
                    (self.on_side_effects)(plain.side_effects);
                }
                let status_code = plain.stream.head.status_code;
                let total_bytes = parse_content_length(&plain.stream.head.headers);
                let route_label = route_label(&plain.route);
                let body = wrap_guarded_stream(
                    plain.stream,
                    Arc::clone(&self.policy),
                    Arc::clone(&self.on_side_effects),
                );
                Ok(PolicyOriginalResponse {
                    status_code,
                    total_bytes,
                    route: Some(route_label),
                    body,
                })
            }
        }
    }
}

impl ImageAttemptBackend for PolicyImageAttemptBackend {
    type Error = PolicyError;

    fn send(
        &self,
        request: ImageAttemptRequest,
    ) -> BoxFuture<'_, Result<ImageAttemptResponse<Self::Error>, Self::Error>> {
        Box::pin(async move {
            let target_url = self.rewrite_url(&request.url);
            let target_host = extract_host(&target_url).unwrap_or_default();
            let pixiv_img = is_pixiv_image(PixivDestinationPurpose::Image, &target_host);

            let policy_track = if pixiv_img {
                if request.track.avoid().is_empty() {
                    if let Some(predicted) = self.predict_first_image_candidate(request.background)
                    {
                        request.track.record_sent(predicted);
                    }
                }
                Some(PolicyTrack {
                    avoid: request.track.avoid().clone(),
                    sent: BTreeSet::new(),
                })
            } else {
                None
            };

            let req = PolicyHttpRequest {
                purpose: PixivDestinationPurpose::Image,
                method: "GET".to_owned(),
                url: target_url,
                headers: self.image_headers(),
                body: Vec::new(),
                background: request.background,
                pin: None,
                track: policy_track,
            };

            let outcome = self
                .policy
                .execute_stream(req, Some(request.cancel.clone()))
                .await?;

            if !outcome.side_effects.is_empty() {
                (self.on_side_effects)(outcome.side_effects);
            }

            if pixiv_img {
                if let Some(ref track) = outcome.track {
                    for cand in &track.sent {
                        request.track.record_sent(cand.clone());
                    }
                }
                if let Some(cand) = outcome.route.image_candidate() {
                    request.track.record_sent(cand);
                }
            }

            let status_code = outcome.stream.head.status_code;
            let content_length = parse_content_length(&outcome.stream.head.headers);
            let route = if pixiv_img {
                outcome
                    .route
                    .image_candidate()
                    .or_else(|| Some(route_kind_name(outcome.route.kind).to_owned()))
            } else {
                None
            };

            let body = wrap_guarded_stream(
                outcome.stream,
                Arc::clone(&self.policy),
                Arc::clone(&self.on_side_effects),
            );

            Ok(ImageAttemptResponse {
                status_code,
                content_length,
                route,
                body,
            })
        })
    }
}

/// Concrete [`FrontDiscoveryBackend`] wired onto a shared [`Arc<ParfaitNetworkPolicy>`].
pub struct PolicyFrontDiscoveryBackend {
    policy: Arc<ParfaitNetworkPolicy>,
    discovery_memory: ImageRouteDiscoveryMemory,
    ech_front_host: String,
    referer: String,
    side_effects: Arc<Mutex<Vec<ImagePipelineSideEffect>>>,
    #[cfg(feature = "test-roots")]
    extra_roots_der: Vec<Vec<u8>>,
}

impl PolicyFrontDiscoveryBackend {
    pub fn new(
        policy: Arc<ParfaitNetworkPolicy>,
        discovery_memory: ImageRouteDiscoveryMemory,
        ech_front_host: impl Into<String>,
        referer: impl Into<String>,
        side_effects: Arc<Mutex<Vec<ImagePipelineSideEffect>>>,
    ) -> Self {
        Self {
            policy,
            discovery_memory,
            ech_front_host: ech_front_host.into(),
            referer: referer.into(),
            side_effects,
            #[cfg(feature = "test-roots")]
            extra_roots_der: Vec::new(),
        }
    }

    #[cfg(feature = "test-roots")]
    pub fn with_extra_roots_der(mut self, roots: Vec<Vec<u8>>) -> Self {
        self.extra_roots_der = roots;
        self
    }

    async fn resolve_ech_config(&self) -> Option<crate::resolver::EchConfigResult> {
        if let Some(cached) = self.policy.cached_ech_config() {
            if !cached.ech_config.is_empty() {
                return Some(cached);
            }
        }
        if !self.policy.resolver().supports_ech() {
            return None;
        }
        let rev = self.policy.revision();
        self.policy
            .resolver()
            .lookup_ech_config(self.ech_front_host.clone(), rev, None)
            .await
            .ok()
            .filter(|e| !e.ech_config.is_empty())
    }
}

impl FrontDiscoveryBackend for PolicyFrontDiscoveryBackend {
    fn current_network_identity(&self) -> String {
        self.policy.revision().network_identity
    }

    fn image_route_discovery(&self) -> ImageRouteDiscovery {
        let id = self.current_network_identity();
        self.discovery_memory.discovery_or_initial(&id)
    }

    fn current_image_route_scores(&self) -> BTreeMap<String, ImageRouteScore> {
        self.policy.current_image_route_scores(None)
    }

    fn update_image_route_discovery(&self, network_identity: &str, discovery: ImageRouteDiscovery) {
        self.discovery_memory
            .record_discovery(network_identity, discovery.clone());

        let fronts: Vec<IpAddr> = discovery.fronts.iter().map(|f| f.address).collect();
        let colos: HashMap<String, String> = discovery
            .colos
            .iter()
            .map(|(ip, c)| (ip.to_string(), c.colo.clone()))
            .collect();
        self.policy
            .update_discovery(network_identity, fronts, colos);

        self.side_effects
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .push(ImagePipelineSideEffect::RouteDiscoveryUpdated {
                network_identity: network_identity.to_owned(),
                discovery,
            });
    }

    fn image_fronts_named(&self) -> BoxFuture<'_, Option<Vec<IpAddr>>> {
        Box::pin(async move {
            if self.policy.mode() == NetworkMode::DirectOnly {
                return None;
            }
            let ech = self.resolve_ech_config().await?;
            let public: Vec<IpAddr> = ech
                .front_addresses
                .into_iter()
                .filter(|ip| is_public_network_ip(*ip))
                .take(ImageRouteDiscovery::MAX_NAMED_FRONTS)
                .collect();
            Some(public)
        })
    }

    fn probe_get(
        &self,
        front: IpAddr,
        url: String,
        max_bytes: usize,
        cancel: CancellationToken,
    ) -> BoxFuture<'_, Result<FrontProbeHttpResponse, FrontProbeError>> {
        Box::pin(async move {
            if self.policy.mode() == NetworkMode::DirectOnly || !is_public_network_ip(front) {
                return Err(FrontProbeError::NoImageFront);
            }
            let Some(ech) = self.resolve_ech_config().await else {
                return Err(FrontProbeError::NoImageFront);
            };
            let rev = self.policy.revision();
            let ttl_ms = ech.ttl.as_millis().min(i64::MAX as u128) as i64;
            let route = NetworkRoute::ech(rev, front, ech.ech_config, DnsSource::Doh, Some(ttl_ms));
            let client = build_probe_client(
                &route,
                FrontDiscoveryRules::IMAGE_HOST,
                #[cfg(feature = "test-roots")]
                &self.extra_roots_der,
            )
            .map_err(|e| FrontProbeError::Failed(e.to_string()))?;

            let _dispose = DisposeClientOnDrop(Arc::clone(&client));
            let started = Instant::now();
            let mut stream = client
                .request_stream(
                    TransportRequest {
                        method: "GET".to_owned(),
                        url,
                        headers: vec![("referer".to_owned(), self.referer.clone())],
                        body: Vec::new(),
                    },
                    Some(cancel.clone()),
                )
                .await
                .map_err(|e| FrontProbeError::Failed(e.to_string()))?;

            let headers_elapsed = started.elapsed();
            let status_code = stream.head.status_code;
            let mut body = Vec::new();
            while let Some(chunk) = stream
                .next_chunk()
                .await
                .map_err(|e| FrontProbeError::Failed(e.to_string()))?
            {
                body.extend_from_slice(&chunk);
                if body.len() >= max_bytes {
                    body.truncate(max_bytes);
                    break;
                }
            }
            Ok(FrontProbeHttpResponse {
                status_code,
                body,
                headers_elapsed,
                total_elapsed: started.elapsed(),
            })
        })
    }
}

/// Concrete [`OriginRefreshBackend`] wired onto a shared [`Arc<ParfaitNetworkPolicy>`].
pub struct PolicyOriginRefreshBackend {
    policy: Arc<ParfaitNetworkPolicy>,
    bootstrap_no_sni_enabled: Arc<AtomicBool>,
    origins_memory: ProvenOriginsMemory,
    referer: String,
    side_effects: Arc<Mutex<Vec<ImagePipelineSideEffect>>>,
    #[cfg(feature = "test-roots")]
    extra_roots_der: Vec<Vec<u8>>,
}

impl PolicyOriginRefreshBackend {
    pub fn new(
        policy: Arc<ParfaitNetworkPolicy>,
        bootstrap_no_sni_enabled: Arc<AtomicBool>,
        origins_memory: ProvenOriginsMemory,
        referer: impl Into<String>,
        side_effects: Arc<Mutex<Vec<ImagePipelineSideEffect>>>,
    ) -> Self {
        Self {
            policy,
            bootstrap_no_sni_enabled,
            origins_memory,
            referer: referer.into(),
            side_effects,
            #[cfg(feature = "test-roots")]
            extra_roots_der: Vec::new(),
        }
    }

    #[cfg(feature = "test-roots")]
    pub fn with_extra_roots_der(mut self, roots: Vec<Vec<u8>>) -> Self {
        self.extra_roots_der = roots;
        self
    }
}

impl OriginRefreshBackend for PolicyOriginRefreshBackend {
    fn bootstrap_no_sni_enabled(&self) -> bool {
        self.bootstrap_no_sni_enabled.load(Ordering::Acquire)
    }

    fn proven_origins(&self) -> BoxFuture<'_, Option<ProvenOrigins>> {
        let current = self.origins_memory.current();
        Box::pin(async move { current })
    }

    fn remember_proven_origins(&self, origins: ProvenOrigins) {
        self.origins_memory.prove(origins.clone());
        self.policy
            .remember_proven_origins(origins.addresses.clone());
        self.side_effects
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .push(ImagePipelineSideEffect::ProvenOriginsUpdated { origins });
    }

    fn resolve_image_origins(&self) -> BoxFuture<'_, Result<Option<Vec<IpAddr>>, String>> {
        Box::pin(async move {
            if self.policy.mode() == NetworkMode::DirectOnly {
                return Ok(None);
            }
            let resolved = self
                .policy
                .resolve_host(FrontDiscoveryRules::IMAGE_HOST, None)
                .await
                .map_err(|e| e.to_string())?;
            if resolved.dns_source != DnsSource::Doh {
                return Ok(None);
            }
            Ok(Some(resolved.addresses))
        })
    }

    fn probe_origin_image(
        &self,
        origin_ip: IpAddr,
        url: String,
        cancel: CancellationToken,
    ) -> BoxFuture<'_, bool> {
        Box::pin(async move {
            if !self.bootstrap_no_sni_enabled()
                || self.policy.mode() == NetworkMode::DirectOnly
                || !is_public_network_ip(origin_ip)
            {
                return false;
            }
            let rev = self.policy.revision();
            let route = NetworkRoute::bootstrap_no_sni(rev, origin_ip, DnsSource::Doh, None);
            let Ok(client) = build_probe_client(
                &route,
                FrontDiscoveryRules::IMAGE_HOST,
                #[cfg(feature = "test-roots")]
                &self.extra_roots_der,
            ) else {
                return false;
            };
            let _dispose = DisposeClientOnDrop(Arc::clone(&client));
            let Ok(mut stream) = client
                .request_stream(
                    TransportRequest {
                        method: "GET".to_owned(),
                        url,
                        headers: vec![("referer".to_owned(), self.referer.clone())],
                        body: Vec::new(),
                    },
                    Some(cancel),
                )
                .await
            else {
                return false;
            };
            if stream.head.status_code != 200 {
                return false;
            }
            let mut total_bytes = 0usize;
            loop {
                match stream.next_chunk().await {
                    Ok(Some(chunk)) => total_bytes = total_bytes.saturating_add(chunk.len()),
                    Ok(None) => break,
                    Err(_) => return false,
                }
            }
            total_bytes > 0
        })
    }
}

struct DisposeClientOnDrop(Arc<ParfaitTransportClient>);

impl Drop for DisposeClientOnDrop {
    fn drop(&mut self) {
        self.0.dispose(true);
    }
}

fn build_probe_client(
    route: &NetworkRoute,
    canonical_host: &str,
    #[cfg(feature = "test-roots")] extra_roots_der: &[Vec<u8>],
) -> Result<Arc<ParfaitTransportClient>, PolicyError> {
    let cfg = transport_config_for(route, canonical_host, PixivDestinationPurpose::Image)?;
    #[cfg(feature = "test-roots")]
    if !extra_roots_der.is_empty() {
        return ParfaitTransportClient::new_with_extra_roots(cfg, extra_roots_der)
            .map(Arc::new)
            .map_err(|e| PolicyError::Transport(classify_transport_error(&e), e.to_string()));
    }
    ParfaitTransportClient::new(cfg)
        .map(Arc::new)
        .map_err(|e| PolicyError::Transport(classify_transport_error(&e), e.to_string()))
}

struct DrainOnDrop {
    policy: Arc<ParfaitNetworkPolicy>,
    sink: PolicySideEffectSink,
}

impl DrainOnDrop {
    fn flush(&self) {
        drain_into_sink(&self.policy, &self.sink);
    }
}

impl Drop for DrainOnDrop {
    fn drop(&mut self) {
        self.flush();
    }
}

fn wrap_guarded_stream<S>(
    stream: S,
    policy: Arc<ParfaitNetworkPolicy>,
    sink: PolicySideEffectSink,
) -> ImageBodyStream<PolicyError>
where
    S: AsyncChunkStream + Send + 'static,
{
    // Field 0 (`opt_stream`) drops before field 1 (`drain`), so any Abandoned
    // side-effect recorded in `IdleGuardedStream::drop` is flushed immediately.
    Box::pin(stream::unfold(
        (Some(stream), DrainOnDrop { policy, sink }),
        |(mut opt_stream, drain)| async move {
            let s = opt_stream.as_mut()?;
            match s.next_chunk().await {
                Ok(Some(chunk)) => Some((Ok(Bytes::from(chunk)), (opt_stream, drain))),
                Ok(None) => {
                    drop(opt_stream);
                    drain.flush();
                    None
                }
                Err(err) => {
                    opt_stream = None;
                    drain.flush();
                    let mapped =
                        PolicyError::Transport(classify_transport_error(&err), err.to_string());
                    Some((Err(mapped), (opt_stream, drain)))
                }
            }
        },
    ))
}

fn drain_into_sink(policy: &ParfaitNetworkPolicy, sink: &PolicySideEffectSink) {
    let effects = policy.drain_side_effects();
    if !effects.is_empty() {
        sink(effects);
    }
}

fn map_continued_error(err: ContinuedFetchError) -> PolicyError {
    match err {
        ContinuedFetchError::Cancelled => {
            PolicyError::Transport(NetworkFailureKind::Cancelled, "cancelled".to_owned())
        }
        ContinuedFetchError::Transport(kind, msg) => PolicyError::Transport(kind, msg),
        ContinuedFetchError::Mismatch(msg) => {
            PolicyError::Transport(NetworkFailureKind::Unknown, msg)
        }
    }
}

fn route_label(route: &NetworkRoute) -> String {
    route
        .image_candidate()
        .unwrap_or_else(|| route_kind_name(route.kind).to_owned())
}

pub(crate) fn find_header(headers: &[(String, String)], name: &str) -> Option<String> {
    headers
        .iter()
        .find(|(k, _)| k.eq_ignore_ascii_case(name))
        .map(|(_, v)| v.clone())
}

pub(crate) fn parse_content_length(headers: &[(String, String)]) -> Option<u64> {
    find_header(headers, "content-length")?
        .trim()
        .parse::<u64>()
        .ok()
}

pub(crate) fn extract_host(url: &str) -> Option<String> {
    let rest = url.split_once("://")?.1;
    let authority = rest.split(['/', '?', '#']).next()?;
    let host_port = authority.rsplit('@').next()?;
    let host = host_port.split(':').next()?;
    if host.is_empty() {
        None
    } else {
        Some(host.to_ascii_lowercase())
    }
}
