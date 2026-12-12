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

use crate::client::{
    HttpVersionMode, ParfaitClientConfig, ParfaitTransportClient, StreamingResponse,
    TransportRequest,
};
use crate::policy::continued_fetch::{
    ContinuationOpener, ContinuedFetchStream, OpenRangeFuture, OpenedRangeResponse,
};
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

/// Callback invoked after policy stream execution/completion so the pipeline can
/// flush `PolicyState.pipeline_image_samples` into `FrontDiscovery` / `OriginRefresh`
/// without draining `dart_side_effects` (`NET-12`).
pub type PipelineSampleFlusher = Arc<dyn Fn() + Send + Sync>;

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
    on_samples_ready: Option<PipelineSampleFlusher>,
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
            on_samples_ready: None,
        }
    }

    /// Installs a lock-decoupled pipeline sample flusher (`NET-12`) that drains
    /// `PolicyState.pipeline_image_samples` without draining `dart_side_effects`.
    pub fn with_sample_flusher(mut self, flusher: PipelineSampleFlusher) -> Self {
        self.on_samples_ready = Some(flusher);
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

    fn flush_samples_if_configured(&self) {
        if let Some(ref flusher) = self.on_samples_ready {
            flusher();
        }
    }

    /// Opens an `/img-original/` transfer using `ParfaitNetworkPolicy::execute_continued_fetch_keep_side_effects`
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

        let outcome = if self.on_samples_ready.is_some() {
            self.policy
                .execute_continued_fetch_keep_side_effects(req, self.continued_config, Some(cancel))
                .await?
        } else {
            self.policy
                .execute_continued_fetch(req, self.continued_config, Some(cancel))
                .await?
        };

        self.flush_samples_if_configured();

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
                let drain = DrainOnDrop {
                    policy: Arc::clone(&self.policy),
                    sink: Arc::clone(&self.on_side_effects),
                    on_samples_ready: self.on_samples_ready.clone(),
                };
                let body: ImageBodyStream<PolicyError> = Box::pin(stream::unfold(
                    (Some(cf_stream), drain),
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
                    self.on_samples_ready.clone(),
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

            // Pass a shared `Arc<Mutex<PolicyTrack>>` plus a live selection hook
            // into `policy.execute_stream_keep_side_effects_tracked(...)` so
            // `select_image_route` calls `ImageRouteScores::order()` ONCE (`NET-04`)
            // and publishes the actually selected candidate immediately before
            // dialing (supporting 2.5s headers-stall hedging without double `order()`).
            let shared_track = pixiv_img.then(|| {
                Arc::new(Mutex::new(PolicyTrack {
                    avoid: request.track.avoid().clone(),
                    sent: BTreeSet::new(),
                }))
            });
            let on_selected: Option<crate::policy::ImageCandidateSelectedCallback> = pixiv_img
                .then(|| {
                    let track_ref = request.track.clone();
                    Arc::new(move |cand: &str| {
                        track_ref.record_sent(cand.to_owned());
                    }) as crate::policy::ImageCandidateSelectedCallback
                });

            let req = PolicyHttpRequest {
                purpose: PixivDestinationPurpose::Image,
                method: "GET".to_owned(),
                url: target_url,
                headers: self.image_headers(),
                body: Vec::new(),
                background: request.background,
                pin: None,
                track: None,
            };

            let outcome = self
                .policy
                .execute_stream_keep_side_effects_tracked(
                    req,
                    shared_track,
                    on_selected,
                    Some(request.cancel.clone()),
                )
                .await?;

            if let Some(ref flusher) = self.on_samples_ready {
                flusher();
            } else {
                drain_into_sink(&self.policy, &self.on_side_effects);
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
                self.on_samples_ready.clone(),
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
    on_samples_ready: Option<PipelineSampleFlusher>,
}

impl DrainOnDrop {
    fn flush(&self) {
        if let Some(ref flusher) = self.on_samples_ready {
            flusher();
        } else {
            drain_into_sink(&self.policy, &self.sink);
        }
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
    on_samples_ready: Option<PipelineSampleFlusher>,
) -> ImageBodyStream<PolicyError>
where
    S: AsyncChunkStream + Send + 'static,
{
    // Field 0 (`opt_stream`) drops before field 1 (`drain`), so any Abandoned
    // side-effect recorded in `IdleGuardedStream::drop` is flushed immediately.
    Box::pin(stream::unfold(
        (
            Some(stream),
            DrainOnDrop {
                policy,
                sink,
                on_samples_ready,
            },
        ),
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
        ContinuedFetchError::Disposed => PolicyError::Disposed,
        ContinuedFetchError::LocalNetworkBlocked(host) => PolicyError::LocalNetworkBlocked(host),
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

/// Validates that `origin` is a plain-HTTP loopback origin (`http://127.0.0.1[:port]`,
/// `http://10.0.2.2[:port]` for Android AVD host loopback, `http://[::1][:port]`, or
/// `http://localhost[:port]`), returning the normalized origin without a trailing slash (`NET-02`).
pub fn validate_loopback_origin(raw: &str) -> Result<String, String> {
    let trimmed = raw.trim().trim_end_matches('/');
    let rest = trimmed
        .strip_prefix("http://")
        .ok_or_else(|| format!("dev_loopback_origin must use http:// loopback: {trimmed}"))?;
    if rest.contains('?') || rest.contains('#') || rest.contains('@') {
        return Err(format!("invalid dev_loopback_origin: {trimmed}"));
    }
    let authority = rest.split('/').next().unwrap_or("");
    let is_loopback = if let Some(after_bracket) = authority.strip_prefix("[::1]") {
        after_bracket.is_empty()
            || after_bracket
                .strip_prefix(':')
                .is_some_and(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()))
    } else {
        let (host, port) = match authority.split_once(':') {
            Some((h, p)) => (h, Some(p)),
            None => (authority, None),
        };
        let host_ok =
            host == "127.0.0.1" || host == "10.0.2.2" || host.eq_ignore_ascii_case("localhost");
        let port_ok = port.is_none_or(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()));
        host_ok && port_ok
    };
    if !is_loopback {
        return Err(format!(
            "dev_loopback_origin must target loopback (127.0.0.1/10.0.2.2/[::1]/localhost): {trimmed}"
        ));
    }
    Ok(trimmed.to_owned())
}

/// Loopback-only [`super::ImagePipelineTransport`] for `main_dev.dart` local gateway
/// mode and deterministic loopback tests (strictly restricted to loopback hosts).
pub struct LoopbackImageTransport {
    client: Arc<ParfaitTransportClient>,
    origin: String,
    hedge_origin: Option<String>,
    mirror: Arc<RwLock<ImageMirrorSpec>>,
    referer: String,
    continued_config: ContinuedFetchConfig,
}

impl LoopbackImageTransport {
    pub fn new(
        origin: &str,
        hedge_origin: Option<&str>,
        mirror: Arc<RwLock<ImageMirrorSpec>>,
        referer: impl Into<String>,
        continued_config: ContinuedFetchConfig,
    ) -> Result<Self, String> {
        let origin = validate_loopback_origin(origin)?;
        let hedge_origin = match hedge_origin {
            Some(h) if !h.trim().is_empty() => Some(validate_loopback_origin(h)?),
            _ => None,
        };
        let client = Arc::new(
            ParfaitTransportClient::new(ParfaitClientConfig {
                http_version: HttpVersionMode::Http1Only,
                connect_timeout: Some(Duration::from_secs(5)),
                timeout: None,
                ..ParfaitClientConfig::default()
            })
            .map_err(|e| e.to_string())?,
        );
        Ok(Self {
            client,
            origin,
            hedge_origin,
            mirror,
            referer: referer.into(),
            continued_config,
        })
    }

    fn build_wire_request(
        &self,
        canonical_url: &str,
        selected_origin: &str,
        background: bool,
        extra_headers: &[(String, String)],
    ) -> Result<TransportRequest, super::ImagePipelineError> {
        let rewritten = self
            .mirror
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .rewrite_url(canonical_url);
        let mut headers = vec![
            ("referer".to_owned(), self.referer.clone()),
            (
                "x-parfait-background".to_owned(),
                if background { "true" } else { "false" }.to_owned(),
            ),
        ];
        let wire_url = if let Some(rest) = rewritten.strip_prefix("http://") {
            let (authority, tail) = match rest.find(['/', '?', '#']) {
                Some(idx) => (&rest[..idx], &rest[idx..]),
                None => (rest, ""),
            };
            let _ = validate_loopback_origin(&format!("http://{authority}"))
                .map_err(super::ImagePipelineError::Transport)?;
            if selected_origin != self.origin {
                format!("{selected_origin}{tail}")
            } else {
                rewritten
            }
        } else if let Some((_, rest)) = rewritten.split_once("://") {
            let (authority, tail) = match rest.find(['/', '?', '#']) {
                Some(idx) => (&rest[..idx], &rest[idx..]),
                None => (rest, ""),
            };
            let target_host = authority
                .rsplit('@')
                .next()
                .unwrap_or(authority)
                .split(':')
                .next()
                .unwrap_or("")
                .to_ascii_lowercase();
            let normalized_tail = if tail.is_empty() || tail.starts_with('/') {
                tail.to_owned()
            } else {
                format!("/{tail}")
            };
            headers.push(("x-parfait-target-host".to_owned(), target_host.clone()));
            headers.push(("x-parfait-purpose".to_owned(), "image".to_owned()));
            format!("{selected_origin}/__pixiv__/{target_host}{normalized_tail}")
        } else {
            return Err(super::ImagePipelineError::Transport(format!(
                "invalid image URL: {canonical_url}"
            )));
        };

        headers.extend(extra_headers.iter().cloned());
        Ok(TransportRequest {
            method: "GET".to_owned(),
            url: wire_url,
            headers,
            body: Vec::new(),
        })
    }
}

impl Drop for LoopbackImageTransport {
    fn drop(&mut self) {
        self.client.dispose(true);
    }
}

struct LoopbackChunkStream {
    stream: StreamingResponse,
}

#[allow(clippy::manual_async_fn)]
impl AsyncChunkStream for LoopbackChunkStream {
    fn next_chunk(
        &mut self,
    ) -> std::pin::Pin<
        Box<
            dyn std::future::Future<Output = Result<Option<Vec<u8>>, crate::error::TransportError>>
                + Send
                + '_,
        >,
    > {
        Box::pin(async move { self.stream.next_chunk().await })
    }
}

struct LoopbackRangeOpener {
    client: Arc<ParfaitTransportClient>,
    base_request: TransportRequest,
}

impl ContinuationOpener<LoopbackChunkStream> for LoopbackRangeOpener {
    fn open(
        &self,
        start_byte: u64,
        if_range: Option<String>,
        _elsewhere: bool,
        cancel: CancellationToken,
    ) -> OpenRangeFuture<'_, LoopbackChunkStream> {
        Box::pin(async move {
            let mut headers = self.base_request.headers.clone();
            headers.retain(|(k, _)| {
                !k.eq_ignore_ascii_case("range") && !k.eq_ignore_ascii_case("if-range")
            });
            headers.push(("range".to_owned(), format!("bytes={start_byte}-")));
            if let Some(ir) = if_range {
                headers.push(("if-range".to_owned(), ir));
            }
            let abort_token = cancel.child_token();
            let next = self
                .client
                .request_stream(
                    TransportRequest {
                        method: "GET".to_owned(),
                        url: self.base_request.url.clone(),
                        headers,
                        body: Vec::new(),
                    },
                    Some(abort_token.clone()),
                )
                .await
                .map_err(|e| match e {
                    crate::error::TransportError::ClientDisposed => ContinuedFetchError::Disposed,
                    other => ContinuedFetchError::Transport(
                        classify_transport_error(&other),
                        other.to_string(),
                    ),
                })?;
            let status_code = next.head.status_code;
            let content_range = find_header(&next.head.headers, "content-range");
            let etag = find_header(&next.head.headers, "etag");
            Ok(OpenedRangeResponse {
                status_code,
                content_range,
                etag,
                stream: LoopbackChunkStream { stream: next },
                abort_token,
            })
        })
    }
}

impl super::ImagePipelineTransport for LoopbackImageTransport {
    fn send_attempt(
        &self,
        request: ImageAttemptRequest,
    ) -> BoxFuture<
        '_,
        Result<ImageAttemptResponse<super::ImagePipelineError>, super::ImagePipelineError>,
    > {
        Box::pin(async move {
            let (selected_origin, route_label) = match &self.hedge_origin {
                Some(hedge_origin) if !request.track.avoid().is_empty() => {
                    (hedge_origin.as_str(), Some("other".to_owned()))
                }
                Some(_) => (self.origin.as_str(), Some("first".to_owned())),
                None => (self.origin.as_str(), None),
            };
            if let Some(ref label) = route_label {
                request.track.record_sent(label.clone());
            }

            let wire_req =
                self.build_wire_request(&request.url, selected_origin, request.background, &[])?;
            let stream = self
                .client
                .request_stream(wire_req, Some(request.cancel.clone()))
                .await
                .map_err(|e| super::ImagePipelineError::Transport(e.to_string()))?;

            let status_code = stream.head.status_code;
            let content_length = parse_content_length(&stream.head.headers);
            let body: ImageBodyStream<super::ImagePipelineError> =
                Box::pin(stream::unfold(stream, |mut s| async move {
                    match s.next_chunk().await {
                        Ok(Some(chunk)) => Some((Ok(Bytes::from(chunk)), s)),
                        Ok(None) => None,
                        Err(err) => Some((
                            Err(super::ImagePipelineError::Transport(err.to_string())),
                            s,
                        )),
                    }
                }));
            Ok(ImageAttemptResponse {
                status_code,
                content_length,
                route: route_label,
                body,
            })
        })
    }

    fn open_original(
        &self,
        canonical_url: String,
        background: bool,
        cancel: CancellationToken,
    ) -> BoxFuture<'_, Result<super::OpenedOriginalStream, super::ImagePipelineError>> {
        Box::pin(async move {
            let wire_req = self.build_wire_request(
                &canonical_url,
                &self.origin,
                background,
                &[("range".to_owned(), "bytes=0-".to_owned())],
            )?;
            let first = self
                .client
                .request_stream(wire_req.clone(), Some(cancel.clone()))
                .await
                .map_err(|e| super::ImagePipelineError::Transport(e.to_string()))?;

            let status_code = first.head.status_code;
            let content_range = find_header(&first.head.headers, "content-range");
            let etag = find_header(&first.head.headers, "etag");

            if status_code == 206 {
                if let Some(range) = content_range.as_deref().and_then(parse_content_range) {
                    if range.start == 0 {
                        if let Some(total) = range.total {
                            let first_resp = OpenedRangeResponse {
                                status_code: 206,
                                content_range,
                                etag,
                                stream: LoopbackChunkStream { stream: first },
                                abort_token: cancel.child_token(),
                            };
                            let opener = LoopbackRangeOpener {
                                client: Arc::clone(&self.client),
                                base_request: wire_req,
                            };
                            let cf = ContinuedFetchStream::new(
                                first_resp,
                                opener,
                                self.continued_config,
                                cancel,
                            )
                            .map_err(|e| super::ImagePipelineError::Transport(e.to_string()))?;
                            let body: ImageBodyStream<super::ImagePipelineError> =
                                Box::pin(stream::unfold(cf, |mut s| async move {
                                    match s.next_chunk().await {
                                        Ok(Some(chunk)) => Some((Ok(Bytes::from(chunk)), s)),
                                        Ok(None) => None,
                                        Err(ContinuedFetchError::Cancelled) => {
                                            Some((Err(super::ImagePipelineError::Dropped), s))
                                        }
                                        Err(ContinuedFetchError::Disposed) => Some((
                                            Err(super::ImagePipelineError::Policy(
                                                PolicyError::Disposed,
                                            )),
                                            s,
                                        )),
                                        Err(ContinuedFetchError::LocalNetworkBlocked(host)) => {
                                            Some((
                                                Err(super::ImagePipelineError::Policy(
                                                    PolicyError::LocalNetworkBlocked(host),
                                                )),
                                                s,
                                            ))
                                        }
                                        Err(err) => Some((
                                            Err(super::ImagePipelineError::Transport(
                                                err.to_string(),
                                            )),
                                            s,
                                        )),
                                    }
                                }));
                            return Ok(super::OpenedOriginalStream {
                                status_code: 200,
                                total_bytes: Some(total),
                                route: Some("loopback".to_owned()),
                                body,
                            });
                        }
                    }
                }
            }

            let content_length = parse_content_length(&first.head.headers);
            let body: ImageBodyStream<super::ImagePipelineError> =
                Box::pin(stream::unfold(first, |mut s| async move {
                    match s.next_chunk().await {
                        Ok(Some(chunk)) => Some((Ok(Bytes::from(chunk)), s)),
                        Ok(None) => None,
                        Err(err) => Some((
                            Err(super::ImagePipelineError::Transport(err.to_string())),
                            s,
                        )),
                    }
                }));
            Ok(super::OpenedOriginalStream {
                status_code,
                total_bytes: content_length,
                route: Some("loopback".to_owned()),
                body,
            })
        })
    }
}

/// No-op [`FrontDiscoveryBackend`] used in loopback gateway mode where live DoH/ECH
/// probing is disabled.
pub struct NoopFrontDiscoveryBackend {
    policy: Arc<ParfaitNetworkPolicy>,
}

impl NoopFrontDiscoveryBackend {
    pub fn new(policy: Arc<ParfaitNetworkPolicy>) -> Self {
        Self { policy }
    }
}

impl FrontDiscoveryBackend for NoopFrontDiscoveryBackend {
    fn current_network_identity(&self) -> String {
        self.policy.revision().network_identity
    }

    fn image_route_discovery(&self) -> ImageRouteDiscovery {
        ImageRouteDiscovery::initial()
    }

    fn current_image_route_scores(&self) -> BTreeMap<String, ImageRouteScore> {
        self.policy.current_image_route_scores(None)
    }

    fn update_image_route_discovery(&self, _id: &str, _discovery: ImageRouteDiscovery) {}

    fn image_fronts_named(&self) -> BoxFuture<'_, Option<Vec<IpAddr>>> {
        Box::pin(async { None })
    }

    fn probe_get(
        &self,
        _front: IpAddr,
        _url: String,
        _max_bytes: usize,
        _cancel: CancellationToken,
    ) -> BoxFuture<'_, Result<FrontProbeHttpResponse, FrontProbeError>> {
        Box::pin(async { Err(FrontProbeError::NoImageFront) })
    }
}

/// No-op [`OriginRefreshBackend`] used in loopback gateway mode.
pub struct NoopOriginRefreshBackend;

impl OriginRefreshBackend for NoopOriginRefreshBackend {
    fn bootstrap_no_sni_enabled(&self) -> bool {
        false
    }

    fn proven_origins(&self) -> BoxFuture<'_, Option<ProvenOrigins>> {
        Box::pin(async { None })
    }

    fn remember_proven_origins(&self, _origins: ProvenOrigins) {}

    fn resolve_image_origins(&self) -> BoxFuture<'_, Result<Option<Vec<IpAddr>>, String>> {
        Box::pin(async { Ok(None) })
    }

    fn probe_origin_image(
        &self,
        _origin_ip: IpAddr,
        _url: String,
        _cancel: CancellationToken,
    ) -> BoxFuture<'_, bool> {
        Box::pin(async { false })
    }
}

#[cfg(test)]
mod loopback_origin_tests {
    use super::validate_loopback_origin;

    #[test]
    fn accepts_loopback_and_android_avd_host_alias() {
        let port = 41234;
        assert_eq!(
            validate_loopback_origin(&format!("http://127.0.0.1:{port}/")).unwrap(),
            format!("http://127.0.0.1:{port}")
        );
        assert_eq!(
            validate_loopback_origin(&format!("http://10.0.2.2:{port}/")).unwrap(),
            format!("http://10.0.2.2:{port}")
        );
        assert_eq!(
            validate_loopback_origin("http://10.0.2.2").unwrap(),
            "http://10.0.2.2"
        );
        assert_eq!(
            validate_loopback_origin(&format!("http://[::1]:{port}")).unwrap(),
            format!("http://[::1]:{port}")
        );
        assert_eq!(
            validate_loopback_origin(&format!("http://LOCALHOST:{port}")).unwrap(),
            format!("http://LOCALHOST:{port}")
        );
    }

    #[test]
    fn rejects_non_loopback_and_malformed_origins() {
        for bad in [
            "https://10.0.2.2:8080",
            "http://10.0.2.3:8080",
            "http://192.168.1.1:8080",
            "http://example.com",
            "http://127.0.0.1:abc",
            "http://user@10.0.2.2:8080",
            "http://10.0.2.2:8080?x=1",
        ] {
            assert!(
                validate_loopback_origin(bad).is_err(),
                "expected rejection for {bad}"
            );
        }
    }
}
