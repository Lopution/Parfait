//! Pure-Rust [`ParfaitImagePipeline`] orchestrator combining [`DiskImageCache`],
//! [`ImageFetchScheduler`], [`HedgedImageFetch`], [`FrontDiscovery`], and
//! [`OriginRefresh`] over a single shared process-wide [`Arc<ParfaitNetworkPolicy>`].

use std::collections::{HashMap, HashSet};
use std::error::Error;
use std::fmt;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::time::Duration;

use futures_util::StreamExt;
use parfait_core::net::identity::DOWNLOAD_REFERER;
use tokio_util::sync::CancellationToken;

use crate::policy::{
    ContinuedFetchConfig, ImageRouteStanding, ParfaitNetworkPolicy, PolicyError, PolicySideEffect,
};
use crate::resolver::NetworkRevision;

use super::cache::{CacheClock, DiskImageCache, ImageCacheError, ImageStoreError};
use super::front_discovery::{
    system_epoch_clock, EpochClock, FrontDiscovery, FrontDiscoveryBackend, FrontDiscoveryRules,
};
use super::hedge::{
    HedgeBudget, HedgeConfig, HedgeDiagnostics, HedgedFetchError, HedgedImageFetch,
    ImageAttemptBackend, ImageAttemptRequest, ImageAttemptResponse, ImageBodyStream, ImageStall,
    ImageStoreFn, ProgressCallback,
};
use super::origin_refresh::{
    OriginRefresh, OriginRefreshBackend, ProvenOrigins, ProvenOriginsMemory,
};
use super::policy_adapters::{
    extract_host, ImageMirrorSpec, ImagePipelineSideEffect, PolicyFrontDiscoveryBackend,
    PolicyImageAttemptBackend, PolicyOriginRefreshBackend,
};
use super::route_discovery::{
    FrontRng, ImageRouteDiscovery, ImageRouteDiscoveryMemory, OsFrontRng,
};
use super::scheduler::{
    BoxFuture, ImageFetchError, ImageFetchPriority, ImageFetchScheduler, ImageFlight,
    SchedulerConfig, DEFAULT_BACKGROUND_SLOTS, DEFAULT_CANCEL_GRACE, DEFAULT_FOREGROUND_SLOTS,
};

const ORIGINAL_PATH_MARKER: &str = "/img-original/";
const THUMBNAIL_FRESH_MS: i64 = 60 * 60 * 1000;

/// Returns `true` when `url`'s path denotes a full-size Pixiv original
/// (`/img-original/`), which uses `ContinuedFetch` range resume and aborts when
/// unwanted (`IMG-06`, `NET-15`).
pub fn is_original_url(url: &str) -> bool {
    let without_frag = url.split_once('#').map_or(url, |(before, _)| before);
    let without_query = without_frag
        .split_once('?')
        .map_or(without_frag, |(before, _)| before);
    let path = if let Some((_, rest)) = without_query.split_once("://") {
        match rest.find('/') {
            Some(idx) => &rest[idx..],
            None => "",
        }
    } else {
        without_query
    };
    path.contains(ORIGINAL_PATH_MARKER)
}

/// Terminal error returned by [`ParfaitImagePipeline::fetch`].
#[derive(Clone)]
pub enum ImagePipelineError {
    /// Disk cache I/O or declared-length verification error.
    Cache(String),
    /// Remote server returned a non-200 HTTP status code.
    HttpStatus { status_code: u16 },
    /// Caller cancelled its fetch request before completion.
    Dropped,
    /// Pipeline was disposed before or during this request.
    Disposed,
    /// Shared [`ParfaitNetworkPolicy`] transport/allowlist/resolver error.
    Policy(PolicyError),
    /// Custom/test transport backend failure.
    Transport(String),
}

impl fmt::Debug for ImagePipelineError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Cache(msg) => f.debug_tuple("Cache").field(msg).finish(),
            Self::HttpStatus { status_code } => f
                .debug_struct("HttpStatus")
                .field("status_code", status_code)
                .finish(),
            Self::Dropped => f.write_str("Dropped"),
            Self::Disposed => f.write_str("Disposed"),
            Self::Policy(err) => f.debug_tuple("Policy").field(err).finish(),
            Self::Transport(msg) => f.debug_tuple("Transport").field(msg).finish(),
        }
    }
}

impl fmt::Display for ImagePipelineError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Cache(msg) => write!(f, "image cache error: {msg}"),
            Self::HttpStatus { status_code } => write!(f, "HTTP {status_code}"),
            Self::Dropped => f.write_str("image fetch dropped"),
            Self::Disposed => f.write_str("image pipeline disposed"),
            Self::Policy(err) => fmt::Display::fmt(err, f),
            Self::Transport(msg) => write!(f, "image transport error: {msg}"),
        }
    }
}

impl Error for ImagePipelineError {}

impl From<ImageCacheError> for ImagePipelineError {
    fn from(err: ImageCacheError) -> Self {
        Self::Cache(err.to_string())
    }
}

impl From<PolicyError> for ImagePipelineError {
    fn from(err: PolicyError) -> Self {
        Self::Policy(err)
    }
}

/// Opened stream for an `/img-original/` transfer (`ContinuedFetch` or plain 200).
pub struct OpenedOriginalStream {
    pub status_code: u16,
    pub total_bytes: Option<u64>,
    pub route: Option<String>,
    pub body: ImageBodyStream<ImagePipelineError>,
}

/// Transport seam executed by [`ParfaitImagePipeline`] for both whole-body
/// hedged image GETs and `/img-original/` range-continued GETs.
pub trait ImagePipelineTransport: Send + Sync {
    fn send_attempt(
        &self,
        request: ImageAttemptRequest,
    ) -> BoxFuture<'_, Result<ImageAttemptResponse<ImagePipelineError>, ImagePipelineError>>;

    fn open_original(
        &self,
        canonical_url: String,
        background: bool,
        cancel: CancellationToken,
    ) -> BoxFuture<'_, Result<OpenedOriginalStream, ImagePipelineError>>;
}

impl ImagePipelineTransport for PolicyImageAttemptBackend {
    fn send_attempt(
        &self,
        request: ImageAttemptRequest,
    ) -> BoxFuture<'_, Result<ImageAttemptResponse<ImagePipelineError>, ImagePipelineError>> {
        Box::pin(async move {
            let resp = <Self as ImageAttemptBackend>::send(self, request)
                .await
                .map_err(ImagePipelineError::Policy)?;
            let body: ImageBodyStream<ImagePipelineError> = Box::pin(
                resp.body
                    .map(|item| item.map_err(ImagePipelineError::Policy)),
            );
            Ok(ImageAttemptResponse {
                status_code: resp.status_code,
                content_length: resp.content_length,
                route: resp.route,
                body,
            })
        })
    }

    fn open_original(
        &self,
        canonical_url: String,
        background: bool,
        cancel: CancellationToken,
    ) -> BoxFuture<'_, Result<OpenedOriginalStream, ImagePipelineError>> {
        Box::pin(async move {
            let opened =
                PolicyImageAttemptBackend::open_original(self, &canonical_url, background, cancel)
                    .await
                    .map_err(ImagePipelineError::Policy)?;
            let body: ImageBodyStream<ImagePipelineError> = Box::pin(
                opened
                    .body
                    .map(|item| item.map_err(ImagePipelineError::Policy)),
            );
            Ok(OpenedOriginalStream {
                status_code: opened.status_code,
                total_bytes: opened.total_bytes,
                route: opened.route,
                body,
            })
        })
    }
}

/// Bridges `Arc<dyn ImagePipelineTransport>` into [`ImageAttemptBackend`] for [`HedgedImageFetch`].
struct TransportAttemptAdapter {
    transport: Arc<dyn ImagePipelineTransport>,
}

impl ImageAttemptBackend for TransportAttemptAdapter {
    type Error = ImagePipelineError;

    fn send(
        &self,
        request: ImageAttemptRequest,
    ) -> BoxFuture<'_, Result<ImageAttemptResponse<Self::Error>, Self::Error>> {
        self.transport.send_attempt(request)
    }
}

/// Configuration for [`ParfaitImagePipeline`].
pub struct ImagePipelineConfig {
    pub cache_dir: PathBuf,
    pub max_cache_bytes: u64,
    pub deferred_cache_scan: bool,
    pub foreground_slots: usize,
    pub background_slots: usize,
    pub cancel_grace: Duration,
    pub max_hedges: usize,
    pub hedge_config: HedgeConfig,
    pub continued_fetch_config: ContinuedFetchConfig,
    pub image_mirror: Option<String>,
    pub ech_front_host: String,
    pub bootstrap_no_sni_enabled: bool,
    pub referer: String,
    pub initial_discovery: Option<ImageRouteDiscovery>,
    pub initial_proven_origins: Option<ProvenOrigins>,
    pub clock: Option<EpochClock>,
    pub cache_clock: Option<CacheClock>,
    pub discovery_rng: Option<Box<dyn FrontRng>>,
    #[cfg(feature = "test-roots")]
    pub extra_roots_der: Vec<Vec<u8>>,
}

impl ImagePipelineConfig {
    pub fn new(cache_dir: impl Into<PathBuf>) -> Self {
        Self {
            cache_dir: cache_dir.into(),
            max_cache_bytes: DiskImageCache::DEFAULT_MAX_BYTES,
            deferred_cache_scan: true,
            foreground_slots: DEFAULT_FOREGROUND_SLOTS,
            background_slots: DEFAULT_BACKGROUND_SLOTS,
            cancel_grace: DEFAULT_CANCEL_GRACE,
            max_hedges: ImageStall::MAX_HEDGES,
            hedge_config: HedgeConfig::default(),
            continued_fetch_config: ContinuedFetchConfig::default(),
            image_mirror: None,
            ech_front_host: "cloudflare-ech.com".to_owned(),
            bootstrap_no_sni_enabled: false,
            referer: DOWNLOAD_REFERER.to_owned(),
            initial_discovery: None,
            initial_proven_origins: None,
            clock: None,
            cache_clock: None,
            discovery_rng: None,
            #[cfg(feature = "test-roots")]
            extra_roots_der: Vec::new(),
        }
    }
}

/// Caller request submitted to [`ParfaitImagePipeline::fetch`].
pub struct FetchImageRequest {
    pub canonical_url: String,
    pub priority: ImageFetchPriority,
    pub cancel: Option<CancellationToken>,
    pub on_progress: Option<ProgressCallback>,
}

impl FetchImageRequest {
    pub fn foreground(canonical_url: impl Into<String>) -> Self {
        Self {
            canonical_url: canonical_url.into(),
            priority: ImageFetchPriority::Foreground,
            cancel: None,
            on_progress: None,
        }
    }

    pub fn background(canonical_url: impl Into<String>) -> Self {
        Self {
            canonical_url: canonical_url.into(),
            priority: ImageFetchPriority::Background,
            cancel: None,
            on_progress: None,
        }
    }

    pub fn with_cancel(mut self, cancel: CancellationToken) -> Self {
        self.cancel = Some(cancel);
        self
    }

    pub fn with_progress(mut self, on_progress: ProgressCallback) -> Self {
        self.on_progress = Some(on_progress);
        self
    }
}

/// Completed image fetch result returned by [`ParfaitImagePipeline::fetch`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FetchImageOutcome {
    pub path: PathBuf,
    pub bytes: u64,
    pub from_cache: bool,
    pub route: Option<String>,
    pub hedge: Option<HedgeDiagnostics>,
}

/// Live snapshot of disk cache and scheduler statistics.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ImageCacheStats {
    pub entry_count: usize,
    pub total_bytes: u64,
    pub max_bytes: u64,
    pub scanning: bool,
    pub in_flight: usize,
    pub queued: usize,
    pub foreground_queued: usize,
    pub hedges_in_use: usize,
}

/// End-to-end pure-Rust image pipeline orchestrator sharing one process-wide
/// [`Arc<ParfaitNetworkPolicy>`].
#[derive(Clone)]
pub struct ParfaitImagePipeline {
    inner: Arc<PipelineInner>,
}

/// Pipeline-wide URL progress listener `(canonical_url, received_bytes, total_bytes)`.
pub type UrlProgressListener = Arc<dyn Fn(&str, u64, Option<u64>) + Send + Sync>;

type ProgressWatcherMap = HashMap<String, Vec<(u64, ProgressCallback)>>;

struct PipelineInner {
    policy: Arc<ParfaitNetworkPolicy>,
    cache: DiskImageCache,
    scheduler: ImageFetchScheduler<FetchImageOutcome, ImagePipelineError>,
    budget: HedgeBudget,
    mirror: Arc<RwLock<ImageMirrorSpec>>,
    bootstrap_no_sni_enabled: Arc<AtomicBool>,
    discovery_memory: ImageRouteDiscoveryMemory,
    origins_memory: ProvenOriginsMemory,
    front_discovery: FrontDiscovery<dyn FrontDiscoveryBackend>,
    origin_refresh: OriginRefresh<dyn OriginRefreshBackend>,
    front_slot: Arc<Mutex<Option<FrontDiscovery<dyn FrontDiscoveryBackend>>>>,
    origin_slot: Arc<Mutex<Option<OriginRefresh<dyn OriginRefreshBackend>>>>,
    side_effects: Arc<Mutex<Vec<ImagePipelineSideEffect>>>,
    progress_watchers: Arc<Mutex<ProgressWatcherMap>>,
    watched_urls: Arc<Mutex<HashSet<String>>>,
    global_progress_listener: Arc<Mutex<Option<UrlProgressListener>>>,
    per_req_watcher_count: Arc<AtomicUsize>,
    watched_url_count: Arc<AtomicUsize>,
    next_request_id: AtomicU64,
    network_epoch: Arc<AtomicU64>,
    last_synced_revision: Mutex<(i64, String)>,
    disposed: AtomicBool,
}

struct PipelineRuntimeHooks {
    policy: Arc<ParfaitNetworkPolicy>,
    cache: DiskImageCache,
    budget: HedgeBudget,
    hedge_config: HedgeConfig,
    transport: Arc<dyn ImagePipelineTransport>,
    attempt_adapter: Arc<TransportAttemptAdapter>,
    progress_watchers: Arc<Mutex<ProgressWatcherMap>>,
    watched_urls: Arc<Mutex<HashSet<String>>>,
    global_progress_listener: Arc<Mutex<Option<UrlProgressListener>>>,
    per_req_watcher_count: Arc<AtomicUsize>,
    watched_url_count: Arc<AtomicUsize>,
    last_thumbnail: Arc<Mutex<Option<(String, i64)>>>,
    clock: EpochClock,
    network_epoch: Arc<AtomicU64>,
    front_slot: Arc<Mutex<Option<FrontDiscovery<dyn FrontDiscoveryBackend>>>>,
    origin_slot: Arc<Mutex<Option<OriginRefresh<dyn OriginRefreshBackend>>>>,
}

impl ParfaitImagePipeline {
    /// Creates a production pipeline wired directly onto a shared process-wide
    /// [`Arc<ParfaitNetworkPolicy>`].
    pub fn new(
        policy: Arc<ParfaitNetworkPolicy>,
        config: ImagePipelineConfig,
    ) -> Result<Self, ImageCacheError> {
        let cache = open_cache_from_config(&config)?;
        Ok(Self::new_with_cache(policy, cache, config))
    }

    /// Creates a production pipeline over an existing shared [`DiskImageCache`]
    /// (`Arc<CacheInner>`), avoiding concurrent cold-start directory scans when
    /// rebuilding on a new policy (`IMG-12`).
    pub fn new_with_cache(
        policy: Arc<ParfaitNetworkPolicy>,
        cache: DiskImageCache,
        config: ImagePipelineConfig,
    ) -> Self {
        let mirror = Arc::new(RwLock::new(ImageMirrorSpec::from_optional(
            config.image_mirror.as_deref(),
        )));
        let bootstrap_flag = Arc::new(AtomicBool::new(config.bootstrap_no_sni_enabled));
        let discovery_memory = ImageRouteDiscoveryMemory::new();
        let origins_memory = ProvenOriginsMemory::new(config.initial_proven_origins.clone());
        let side_effects = Arc::new(Mutex::new(Vec::new()));

        let front_slot: Arc<Mutex<Option<FrontDiscovery<dyn FrontDiscoveryBackend>>>> =
            Arc::new(Mutex::new(None));
        let origin_slot: Arc<Mutex<Option<OriginRefresh<dyn OriginRefreshBackend>>>> =
            Arc::new(Mutex::new(None));

        let flusher_policy = Arc::clone(&policy);
        let flusher_front = Arc::clone(&front_slot);
        let flusher_origin = Arc::clone(&origin_slot);
        let sample_flusher = Arc::new(move || {
            flush_pipeline_image_samples(&flusher_policy, &flusher_front, &flusher_origin);
        });

        let transport: Arc<dyn ImagePipelineTransport> = Arc::new(
            PolicyImageAttemptBackend::new(
                Arc::clone(&policy),
                Arc::clone(&mirror),
                config.referer.clone(),
                config.continued_fetch_config,
                Arc::new(|_| {}),
            )
            .with_sample_flusher(sample_flusher),
        );

        let front_backend = PolicyFrontDiscoveryBackend::new(
            Arc::clone(&policy),
            discovery_memory.clone(),
            config.ech_front_host.clone(),
            config.referer.clone(),
            Arc::clone(&side_effects),
        );
        #[cfg(feature = "test-roots")]
        let front_backend = front_backend.with_extra_roots_der(config.extra_roots_der.clone());
        let front_backend: Arc<dyn FrontDiscoveryBackend> = Arc::new(front_backend);

        let origin_backend = PolicyOriginRefreshBackend::new(
            Arc::clone(&policy),
            Arc::clone(&bootstrap_flag),
            origins_memory.clone(),
            config.referer.clone(),
            Arc::clone(&side_effects),
        );
        #[cfg(feature = "test-roots")]
        let origin_backend = origin_backend.with_extra_roots_der(config.extra_roots_der.clone());
        let origin_backend: Arc<dyn OriginRefreshBackend> = Arc::new(origin_backend);

        Self::assemble_with_cache(
            policy,
            cache,
            config,
            mirror,
            bootstrap_flag,
            discovery_memory,
            origins_memory,
            side_effects,
            front_slot,
            origin_slot,
            transport,
            front_backend,
            origin_backend,
        )
    }

    /// Creates a pipeline with injected transport, front-discovery, and
    /// origin-refresh backends (for deterministic loopback integration tests or
    /// custom dev-loopback routing) while keeping the shared [`ParfaitNetworkPolicy`].
    ///
    /// Updates made by `front_backend` and `origin_backend` are automatically
    /// mirrored into the shared policy and emitted through
    /// [`Self::drain_side_effects`].
    pub fn with_backends(
        policy: Arc<ParfaitNetworkPolicy>,
        config: ImagePipelineConfig,
        mirror: Arc<RwLock<ImageMirrorSpec>>,
        transport: Arc<dyn ImagePipelineTransport>,
        front_backend: Arc<dyn FrontDiscoveryBackend>,
        origin_backend: Arc<dyn OriginRefreshBackend>,
    ) -> Result<Self, ImageCacheError> {
        let cache = open_cache_from_config(&config)?;
        Ok(Self::with_backends_and_cache(
            policy,
            cache,
            config,
            mirror,
            transport,
            front_backend,
            origin_backend,
        ))
    }

    /// Like [`Self::with_backends`], reusing an existing shared [`DiskImageCache`] (`IMG-12`).
    pub fn with_backends_and_cache(
        policy: Arc<ParfaitNetworkPolicy>,
        cache: DiskImageCache,
        config: ImagePipelineConfig,
        mirror: Arc<RwLock<ImageMirrorSpec>>,
        transport: Arc<dyn ImagePipelineTransport>,
        front_backend: Arc<dyn FrontDiscoveryBackend>,
        origin_backend: Arc<dyn OriginRefreshBackend>,
    ) -> Self {
        let bootstrap_flag = Arc::new(AtomicBool::new(config.bootstrap_no_sni_enabled));
        let discovery_memory = ImageRouteDiscoveryMemory::new();
        let origins_memory = ProvenOriginsMemory::new(config.initial_proven_origins.clone());
        let side_effects = Arc::new(Mutex::new(Vec::new()));
        let front_slot = Arc::new(Mutex::new(None));
        let origin_slot = Arc::new(Mutex::new(None));

        let wrapped_front: Arc<dyn FrontDiscoveryBackend> = Arc::new(RecordingFrontBackend {
            inner: front_backend,
            policy: Arc::clone(&policy),
            discovery_memory: discovery_memory.clone(),
            side_effects: Arc::clone(&side_effects),
        });
        let wrapped_origin: Arc<dyn OriginRefreshBackend> = Arc::new(RecordingOriginBackend {
            inner: origin_backend,
            policy: Arc::clone(&policy),
            origins_memory: origins_memory.clone(),
            side_effects: Arc::clone(&side_effects),
        });

        Self::assemble_with_cache(
            policy,
            cache,
            config,
            mirror,
            bootstrap_flag,
            discovery_memory,
            origins_memory,
            side_effects,
            front_slot,
            origin_slot,
            transport,
            wrapped_front,
            wrapped_origin,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn assemble_with_cache(
        policy: Arc<ParfaitNetworkPolicy>,
        cache: DiskImageCache,
        mut config: ImagePipelineConfig,
        mirror: Arc<RwLock<ImageMirrorSpec>>,
        bootstrap_no_sni_enabled: Arc<AtomicBool>,
        discovery_memory: ImageRouteDiscoveryMemory,
        origins_memory: ProvenOriginsMemory,
        side_effects: Arc<Mutex<Vec<ImagePipelineSideEffect>>>,
        front_slot: Arc<Mutex<Option<FrontDiscovery<dyn FrontDiscoveryBackend>>>>,
        origin_slot: Arc<Mutex<Option<OriginRefresh<dyn OriginRefreshBackend>>>>,
        transport: Arc<dyn ImagePipelineTransport>,
        front_backend: Arc<dyn FrontDiscoveryBackend>,
        origin_backend: Arc<dyn OriginRefreshBackend>,
    ) -> Self {
        // Sync initial persisted discovery & proven origins into the shared policy.
        let initial_rev = policy.revision();
        let active_identity = initial_rev.network_identity.clone();
        if let Some(initial_disc) = config.initial_discovery.take() {
            discovery_memory.reseed(&active_identity, Some(initial_disc.clone()));
            sync_discovery_to_policy(&policy, &active_identity, &initial_disc);
        }
        if let Some(ref initial_origins) = config.initial_proven_origins {
            policy.remember_proven_origins(initial_origins.addresses.clone());
        }

        let clock = config.clock.unwrap_or_else(system_epoch_clock);
        let budget = HedgeBudget::new(config.max_hedges);
        let last_thumbnail: Arc<Mutex<Option<(String, i64)>>> = Arc::new(Mutex::new(None));
        let progress_watchers: Arc<Mutex<ProgressWatcherMap>> =
            Arc::new(Mutex::new(HashMap::new()));
        let watched_urls: Arc<Mutex<HashSet<String>>> = Arc::new(Mutex::new(HashSet::new()));
        let global_progress_listener: Arc<Mutex<Option<UrlProgressListener>>> =
            Arc::new(Mutex::new(None));
        let per_req_watcher_count = Arc::new(AtomicUsize::new(0));
        let watched_url_count = Arc::new(AtomicUsize::new(0));
        let network_epoch = Arc::new(AtomicU64::new(0));

        let hooks = Arc::new(PipelineRuntimeHooks {
            policy: Arc::clone(&policy),
            cache: cache.clone(),
            budget: budget.clone(),
            hedge_config: config.hedge_config,
            transport: Arc::clone(&transport),
            attempt_adapter: Arc::new(TransportAttemptAdapter { transport }),
            progress_watchers: Arc::clone(&progress_watchers),
            watched_urls: Arc::clone(&watched_urls),
            global_progress_listener: Arc::clone(&global_progress_listener),
            per_req_watcher_count: Arc::clone(&per_req_watcher_count),
            watched_url_count: Arc::clone(&watched_url_count),
            last_thumbnail: Arc::clone(&last_thumbnail),
            clock: Arc::clone(&clock),
            network_epoch: Arc::clone(&network_epoch),
            front_slot: Arc::clone(&front_slot),
            origin_slot: Arc::clone(&origin_slot),
        });

        let hooks_for_exec = Arc::clone(&hooks);
        let scheduler = ImageFetchScheduler::with_config(
            SchedulerConfig {
                foreground_slots: config.foreground_slots,
                background_slots: config.background_slots,
                cancel_grace: config.cancel_grace,
                abortable: Arc::new(is_original_url),
            },
            Arc::new(move |url, flight| {
                let hooks = Arc::clone(&hooks_for_exec);
                Box::pin(async move { execute_scheduled_flight(&hooks, url, flight).await })
            }),
        );

        let sched_for_idle = scheduler.clone();
        let idle_fn: super::front_discovery::IdleCheckFn =
            Arc::new(move || sched_for_idle.foreground_queued() == 0);

        let thumb_for_probe = Arc::clone(&last_thumbnail);
        let clock_for_probe = Arc::clone(&clock);
        let probe_image_fn: super::front_discovery::ProbeImageFn = Arc::new(move || {
            let now_ms = (clock_for_probe)();
            let guard = thumb_for_probe.lock().unwrap_or_else(|e| e.into_inner());
            if let Some((ref url, at_ms)) = *guard {
                if now_ms.saturating_sub(at_ms) < THUMBNAIL_FRESH_MS {
                    return url.clone();
                }
            }
            FrontDiscoveryRules::FALLBACK_IMAGE_URL.to_owned()
        });

        let rng = config
            .discovery_rng
            .unwrap_or_else(|| Box::new(OsFrontRng::new()));
        let front_discovery = FrontDiscovery::with_options(
            front_backend,
            Arc::clone(&idle_fn),
            Arc::clone(&probe_image_fn),
            rng,
            Arc::clone(&clock),
        );
        let origin_refresh =
            OriginRefresh::with_clock(origin_backend, idle_fn, probe_image_fn, clock);

        *front_slot.lock().unwrap_or_else(|e| e.into_inner()) = Some(front_discovery.clone());
        *origin_slot.lock().unwrap_or_else(|e| e.into_inner()) = Some(origin_refresh.clone());

        Self {
            inner: Arc::new(PipelineInner {
                policy,
                cache,
                scheduler,
                budget,
                mirror,
                bootstrap_no_sni_enabled,
                discovery_memory,
                origins_memory,
                front_discovery,
                origin_refresh,
                front_slot,
                origin_slot,
                side_effects,
                progress_watchers,
                watched_urls,
                global_progress_listener,
                per_req_watcher_count,
                watched_url_count,
                next_request_id: AtomicU64::new(1),
                network_epoch,
                last_synced_revision: Mutex::new((initial_rev.value, active_identity)),
                disposed: AtomicBool::new(false),
            }),
        }
    }

    /// Returns a reference to the shared process-wide [`Arc<ParfaitNetworkPolicy>`].
    pub fn policy(&self) -> &Arc<ParfaitNetworkPolicy> {
        &self.inner.policy
    }

    /// Returns a reference to the pipeline's underlying [`DiskImageCache`].
    pub fn cache(&self) -> &DiskImageCache {
        &self.inner.cache
    }

    /// Enables or disables throttled progress reporting for `canonical_url` (`IMG-02`).
    pub fn set_url_watched(&self, canonical_url: &str, watching: bool) {
        let mut watched = self
            .inner
            .watched_urls
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if watching {
            watched.insert(canonical_url.to_owned());
        } else {
            watched.remove(canonical_url);
        }
        self.inner
            .watched_url_count
            .store(watched.len(), Ordering::Release);
    }

    /// Installs or clears the pipeline-wide listener receiving throttled progress
    /// updates for every URL enabled via [`Self::set_url_watched`].
    pub fn set_progress_listener(&self, listener: Option<UrlProgressListener>) {
        *self
            .inner
            .global_progress_listener
            .lock()
            .unwrap_or_else(|e| e.into_inner()) = listener;
    }

    /// Fetches `request.canonical_url` from disk cache or network.
    ///
    /// Disk hits answer immediately without consuming a scheduler lane permit
    /// (`IMG-02`). Cache misses coalesce by canonical URL in
    /// [`ImageFetchScheduler`], hedge stalled non-originals (`IMG-16`), and
    /// range-continue `/img-original/` downloads (`NET-15`).
    pub async fn fetch(
        &self,
        request: FetchImageRequest,
    ) -> Result<FetchImageOutcome, ImagePipelineError> {
        if self.inner.disposed.load(Ordering::Acquire) {
            return Err(ImagePipelineError::Disposed);
        }
        if request
            .cancel
            .as_ref()
            .is_some_and(CancellationToken::is_cancelled)
        {
            return Err(ImagePipelineError::Dropped);
        }

        // Fast disk hit: never queues behind busy network lanes (`IMG-02`),
        // and trusts indexed entries without spawning a blocking stat task.
        let cached = self
            .inner
            .cache
            .lookup_entry_trusted(&request.canonical_url, false)
            .await;
        if self.inner.disposed.load(Ordering::Acquire) {
            return Err(ImagePipelineError::Disposed);
        }
        if request
            .cancel
            .as_ref()
            .is_some_and(CancellationToken::is_cancelled)
        {
            return Err(ImagePipelineError::Dropped);
        }
        if let Some((path, bytes)) = cached {
            return Ok(FetchImageOutcome {
                path,
                bytes,
                from_cache: true,
                route: None,
                hedge: None,
            });
        }

        let req_id = self.inner.next_request_id.fetch_add(1, Ordering::Relaxed);
        let registered_progress = if let Some(cb) = request.on_progress {
            let mut watchers = self
                .inner
                .progress_watchers
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            watchers
                .entry(request.canonical_url.clone())
                .or_default()
                .push((req_id, cb));
            self.inner
                .per_req_watcher_count
                .fetch_add(1, Ordering::Release);
            true
        } else {
            false
        };

        let mut guard = FetchRequestGuard {
            inner: Arc::clone(&self.inner),
            req_id,
            url: request.canonical_url.clone(),
            has_progress: registered_progress,
            cancel_on_drop: true,
        };

        let handle = self
            .inner
            .scheduler
            .submit(req_id, request.canonical_url, request.priority);

        let result = match request.cancel {
            Some(ref token) => {
                tokio::select! {
                    biased;
                    () = token.cancelled() => {
                        self.inner.scheduler.cancel(req_id);
                        guard.cancel_on_drop = false;
                        return Err(ImagePipelineError::Dropped);
                    }
                    res = handle => res,
                }
            }
            None => handle.await,
        };
        guard.cancel_on_drop = false;

        match result {
            Ok(outcome) => Ok(outcome),
            Err(ImageFetchError::Dropped { .. }) => Err(ImagePipelineError::Dropped),
            Err(ImageFetchError::Disposed) => Err(ImagePipelineError::Disposed),
            Err(ImageFetchError::Failed(err)) => Err((*err).clone()),
        }
    }

    /// Promotes an already-queued or in-flight URL to foreground priority (`IMG-04`).
    pub fn promote_url(&self, canonical_url: &str) {
        self.inner.scheduler.promote_url(canonical_url);
    }

    /// Checks whether `canonical_url` is on disk without starting a network transfer.
    pub async fn peek_cached(&self, canonical_url: &str) -> Option<(PathBuf, u64)> {
        self.inner.cache.lookup_entry(canonical_url, false).await
    }

    /// Removes a single URL from the disk cache index and deletes its file.
    pub async fn evict_url(&self, canonical_url: &str) {
        self.inner.cache.remove(canonical_url).await;
    }

    /// Removes all committed entries from the disk cache while preserving
    /// active in-flight `.tmp` writers.
    pub async fn clear_cache(&self) -> Result<(), ImageCacheError> {
        self.inner.cache.clear().await
    }

    /// Awaits completion of the deferred cold-start disk scan (`IMG-12`).
    pub async fn wait_cache_ready(&self) {
        self.inner.cache.finish_scan().await;
    }

    /// Returns a point-in-time snapshot of disk cache and scheduler stats.
    pub fn cache_stats(&self) -> ImageCacheStats {
        ImageCacheStats {
            entry_count: self.inner.cache.entry_count(),
            total_bytes: self.inner.cache.total_bytes(),
            max_bytes: self.inner.cache.max_bytes(),
            scanning: self.inner.cache.is_scanning(),
            in_flight: self.inner.scheduler.in_flight(),
            queued: self.inner.scheduler.queued(),
            foreground_queued: self.inner.scheduler.foreground_queued(),
            hedges_in_use: self.inner.budget.in_use(),
        }
    }

    /// Updates the active image mirror specification (`i.pximg.net`, preset mirror,
    /// or custom `https://host[/path]`). Cache and scheduler keys always remain
    /// on canonical `i.pximg.net` / `s.pximg.net` URLs.
    pub fn set_image_mirror(&self, mirror_source: Option<&str>) -> ImageMirrorSpec {
        let next = ImageMirrorSpec::from_optional(mirror_source);
        *self.inner.mirror.write().unwrap_or_else(|e| e.into_inner()) = next.clone();
        next
    }

    /// Returns the currently active [`ImageMirrorSpec`].
    pub fn image_mirror(&self) -> ImageMirrorSpec {
        self.inner
            .mirror
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }

    /// Enables or disables bootstrap-no-SNI origin probing (`NET-21`).
    pub fn set_bootstrap_no_sni_enabled(&self, enabled: bool) {
        self.inner
            .bootstrap_no_sni_enabled
            .store(enabled, Ordering::Release);
    }

    /// Replaces the remembered per-network front discovery state for
    /// `network_identity` and syncs it into the shared policy when active.
    pub fn reseed_discovery(&self, network_identity: &str, discovery: Option<ImageRouteDiscovery>) {
        self.inner
            .discovery_memory
            .reseed(network_identity, discovery);
        if self.inner.policy.revision().network_identity == network_identity {
            let effective = self
                .inner
                .discovery_memory
                .discovery_or_initial(network_identity);
            sync_discovery_to_policy(&self.inner.policy, network_identity, &effective);
        }
    }

    /// Replaces remembered proven origin IPs and syncs them into the shared policy.
    pub fn reseed_proven_origins(&self, origins: Option<ProvenOrigins>) {
        self.inner.origins_memory.reseed(origins);
        let addrs = self
            .inner
            .origins_memory
            .current()
            .map(|p| p.addresses)
            .unwrap_or_default();
        self.inner.policy.remember_proven_origins(addrs);
    }

    /// Applies a network-identity transition onto the shared policy (`NET-19`)
    /// and resets per-network front-discovery state when the revision advances.
    ///
    /// When `bind_if_initial` is `true` and the shared policy is still on
    /// `0/initial` (with `new_identity != "none"`), this binds the identity in
    /// place without closing warm pools or bumping the retry epoch. Otherwise it
    /// advances the policy revision, bumps the in-flight retry epoch (`IMG-08`),
    /// resets `FrontDiscovery` for `new_identity`, and syncs remembered discovery
    /// for `new_identity` into the shared policy.
    pub fn on_network_changed(&self, new_identity: &str, bind_if_initial: bool) -> NetworkRevision {
        let prev = self.inner.policy.revision();
        let next = if bind_if_initial
            && prev.value == 0
            && prev.network_identity == "initial"
            && new_identity != "none"
        {
            let (bound, did_rebind) = self
                .inner
                .policy
                .bind_initial_network_identity(new_identity);
            if did_rebind {
                let disc = self
                    .inner
                    .discovery_memory
                    .discovery_or_initial(new_identity);
                sync_discovery_to_policy(&self.inner.policy, new_identity, &disc);
            }
            bound
        } else {
            self.inner
                .policy
                .advance_network_revision(Some(new_identity))
        };

        let (value_changed, identity_changed) = {
            let mut last = self
                .inner
                .last_synced_revision
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            let v_changed = next.value != prev.value || next.value != last.0;
            let id_changed = next.network_identity != last.1;
            *last = (next.value, next.network_identity.clone());
            (v_changed, id_changed)
        };
        if value_changed {
            self.inner.network_epoch.fetch_add(1, Ordering::AcqRel);
        }
        if value_changed || identity_changed {
            self.inner
                .front_discovery
                .reset_for_network(&next.network_identity);
            let disc = self
                .inner
                .discovery_memory
                .discovery_or_initial(&next.network_identity);
            sync_discovery_to_policy(&self.inner.policy, &next.network_identity, &disc);
        }

        next
    }

    /// Synchronizes front discovery and retry-epoch state after the shared
    /// [`ParfaitNetworkPolicy`] already updated its revision or bound its
    /// initial network identity (`NET-19`) externally.
    pub fn sync_network_revision(&self) -> NetworkRevision {
        let rev = self.inner.policy.revision();
        let (value_changed, identity_changed) = {
            let mut last = self
                .inner
                .last_synced_revision
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            let v_changed = rev.value != last.0;
            let id_changed = rev.network_identity != last.1;
            *last = (rev.value, rev.network_identity.clone());
            (v_changed, id_changed)
        };
        if value_changed {
            self.inner.network_epoch.fetch_add(1, Ordering::AcqRel);
        }
        if value_changed || identity_changed {
            self.inner
                .front_discovery
                .reset_for_network(&rev.network_identity);
        }
        let disc = self
            .inner
            .discovery_memory
            .discovery_or_initial(&rev.network_identity);
        sync_discovery_to_policy(&self.inner.policy, &rev.network_identity, &disc);
        rev
    }

    /// Nudges background idle work (`FrontDiscovery` `NET-20` and `OriginRefresh`
    /// `NET-21`) after flushing any pending pipeline image route samples (`NET-12`).
    pub fn on_idle(&self) {
        if self.inner.disposed.load(Ordering::Acquire) {
            return;
        }
        self.flush_pipeline_image_samples();
        self.inner.front_discovery.pump_if_idle();
        self.inner.origin_refresh.trigger_if_idle();
    }

    /// Returns ranked image route standings from the shared policy.
    pub fn image_route_standings(&self) -> Vec<ImageRouteStanding> {
        self.inner.policy.image_route_standings(None)
    }

    /// Drains all accumulated persistence side-effects (policy route samples,
    /// fast routes, group kinds, range notes, exhausted hosts, front discovery
    /// updates, and proven origin updates).
    pub fn drain_side_effects(&self) -> Vec<ImagePipelineSideEffect> {
        self.flush_pipeline_image_samples();
        self.flush_policy_side_effects();
        let mut guard = self
            .inner
            .side_effects
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        std::mem::take(&mut *guard)
    }

    /// Awaits completion of any currently running front-discovery probe task.
    pub async fn front_discovery_settled(&self) {
        self.inner.front_discovery.settled().await;
    }

    /// Awaits completion of any currently running origin-refresh probe task.
    pub async fn origin_refresh_settled(&self) {
        self.inner.origin_refresh.settled().await;
    }

    /// Disposes pipeline-owned resources (scheduler, front discovery, origin
    /// refresh, progress watchers).
    ///
    /// Explicitly does **NOT** dispose the shared process-wide
    /// [`Arc<ParfaitNetworkPolicy>`], which remains usable by other callers.
    pub fn dispose(&self) {
        self.inner.dispose_inner();
    }

    /// Whether [`Self::dispose`] has been called on this pipeline.
    pub fn is_disposed(&self) -> bool {
        self.inner.disposed.load(Ordering::Acquire)
    }

    fn flush_pipeline_image_samples(&self) {
        flush_pipeline_image_samples(
            &self.inner.policy,
            &self.inner.front_slot,
            &self.inner.origin_slot,
        );
    }

    fn flush_policy_side_effects(&self) {
        let effects = self.inner.policy.drain_side_effects();
        if !effects.is_empty() {
            ingest_policy_effects(&effects, &self.inner.side_effects);
        }
    }
}

impl PipelineInner {
    fn dispose_inner(&self) {
        if self.disposed.swap(true, Ordering::AcqRel) {
            return;
        }
        self.front_discovery.close();
        self.origin_refresh.close();
        *self.front_slot.lock().unwrap_or_else(|e| e.into_inner()) = None;
        *self.origin_slot.lock().unwrap_or_else(|e| e.into_inner()) = None;
        self.scheduler.dispose();
        {
            let mut watchers = self
                .progress_watchers
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            watchers.clear();
            self.per_req_watcher_count.store(0, Ordering::Release);
        }
        {
            let mut watched = self.watched_urls.lock().unwrap_or_else(|e| e.into_inner());
            watched.clear();
            self.watched_url_count.store(0, Ordering::Release);
        }
        *self
            .global_progress_listener
            .lock()
            .unwrap_or_else(|e| e.into_inner()) = None;
    }
}

impl Drop for PipelineInner {
    fn drop(&mut self) {
        self.dispose_inner();
    }
}

struct FetchRequestGuard {
    inner: Arc<PipelineInner>,
    req_id: u64,
    url: String,
    has_progress: bool,
    cancel_on_drop: bool,
}

impl Drop for FetchRequestGuard {
    fn drop(&mut self) {
        if self.has_progress {
            let mut watchers = self
                .inner
                .progress_watchers
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            if let Some(list) = watchers.get_mut(&self.url) {
                let before = list.len();
                list.retain(|(id, _)| *id != self.req_id);
                let removed = before - list.len();
                if removed > 0 {
                    self.inner
                        .per_req_watcher_count
                        .fetch_sub(removed, Ordering::Release);
                }
                if list.is_empty() {
                    watchers.remove(&self.url);
                }
            }
        }
        if self.cancel_on_drop {
            self.inner.scheduler.cancel(self.req_id);
        }
    }
}

async fn execute_scheduled_flight(
    hooks: &PipelineRuntimeHooks,
    url: String,
    flight: ImageFlight,
) -> Result<FetchImageOutcome, ImagePipelineError> {
    let start_epoch = hooks.network_epoch.load(Ordering::Acquire);
    let start_rev = hooks.policy.revision().value;

    match download_once(hooks, &url, &flight).await {
        Ok(outcome) => Ok(outcome),
        Err(err @ ImagePipelineError::HttpStatus { .. }) => Err(err),
        Err(err) => {
            let network_changed = hooks.network_epoch.load(Ordering::Acquire) != start_epoch
                || hooks.policy.revision().value != start_rev;
            if flight.is_cancelled() || !network_changed {
                return Err(err);
            }
            download_once(hooks, &url, &flight).await
        }
    }
}

async fn download_once(
    hooks: &PipelineRuntimeHooks,
    url: &str,
    flight: &ImageFlight,
) -> Result<FetchImageOutcome, ImagePipelineError> {
    // Only re-check disk cache while deferred scan is still populating the index;
    // when `!scanning`, `fetch()` already missed the in-memory index and the
    // scheduler coalesces concurrent callers for the same URL onto one flight.
    if hooks.cache.is_scanning() {
        if let Some((path, bytes)) = hooks.cache.lookup_entry_trusted(url, false).await {
            return Ok(FetchImageOutcome {
                path,
                bytes,
                from_cache: true,
                route: None,
                hedge: None,
            });
        }
    }

    let progress = make_progress_callback(hooks, url);

    if !is_original_url(url) {
        let cache = hooks.cache.clone();
        let store_url = url.to_owned();
        let last_thumbnail = Arc::clone(&hooks.last_thumbnail);
        let clock = Arc::clone(&hooks.clock);
        let store: ImageStoreFn<(PathBuf, u64), ImagePipelineError, ImageCacheError> =
            Arc::new(move |body, expected_length| {
                let cache = cache.clone();
                let store_url = store_url.clone();
                let last_thumbnail = Arc::clone(&last_thumbnail);
                let clock = Arc::clone(&clock);
                Box::pin(async move {
                    let (path, bytes) = cache.store(&store_url, body, expected_length).await?;
                    if extract_host(&store_url).as_deref() == Some(FrontDiscoveryRules::IMAGE_HOST)
                    {
                        let now_ms = (clock)();
                        *last_thumbnail.lock().unwrap_or_else(|e| e.into_inner()) =
                            Some((store_url, now_ms));
                    }
                    Ok((path, bytes))
                })
            });

        let result = HedgedImageFetch::new(
            url,
            flight.clone(),
            hooks.budget.clone(),
            Arc::clone(&hooks.attempt_adapter),
            store,
        )
        .with_config(hooks.hedge_config)
        .with_progress(progress)
        .run()
        .await;

        flush_hooks_policy_effects(hooks);

        return match result {
            Ok(outcome) => Ok(FetchImageOutcome {
                path: outcome.value.0,
                bytes: outcome.value.1,
                from_cache: false,
                route: outcome.diagnostics.winner_route.clone(),
                hedge: Some(outcome.diagnostics),
            }),
            Err(HedgedFetchError::HttpStatus { status_code }) => {
                Err(ImagePipelineError::HttpStatus { status_code })
            }
            Err(HedgedFetchError::Cancelled) => Err(ImagePipelineError::Dropped),
            Err(HedgedFetchError::Backend(err)) => Err(err),
            Err(HedgedFetchError::Store(err)) => Err(ImagePipelineError::Cache(err.to_string())),
        };
    }

    // `/img-original/`: range-continued transfer with immediate abort on cancellation.
    let cancel = flight.cancel_token();
    let opened = match hooks
        .transport
        .open_original(url.to_owned(), flight.background(), cancel.clone())
        .await
    {
        Ok(opened) => opened,
        Err(err) => {
            flush_hooks_policy_effects(hooks);
            return Err(if flight.is_cancelled() {
                ImagePipelineError::Dropped
            } else {
                err
            });
        }
    };

    if opened.status_code != 200 {
        let mut body = opened.body;
        loop {
            tokio::select! {
                biased;
                () = cancel.cancelled() => {
                    drop(body);
                    flush_hooks_policy_effects(hooks);
                    return Err(ImagePipelineError::Dropped);
                }
                item = body.next() => {
                    if item.is_none() {
                        break;
                    }
                }
            }
        }
        flush_hooks_policy_effects(hooks);
        return Err(ImagePipelineError::HttpStatus {
            status_code: opened.status_code,
        });
    }

    let total = opened.total_bytes;
    let route = opened.route;
    let cancel_for_stream = cancel.clone();
    let progress_stream = futures_util::stream::unfold(
        (opened.body, progress, cancel_for_stream, 0u64, false),
        |(mut body, progress, cancel, mut received, done)| async move {
            if done {
                return None;
            }
            tokio::select! {
                biased;
                () = cancel.cancelled() => {
                    Some((
                        Err(ImagePipelineError::Dropped),
                        (body, progress, cancel, received, true),
                    ))
                }
                item = body.next() => match item {
                    Some(Ok(chunk)) => {
                        received = received.saturating_add(chunk.len() as u64);
                        progress(received, total);
                        Some((Ok(chunk), (body, progress, cancel, received, false)))
                    }
                    Some(Err(err)) => {
                        Some((Err(err), (body, progress, cancel, received, true)))
                    }
                    None => None,
                }
            }
        },
    );

    let stored = hooks.cache.store(url, progress_stream, total).await;
    flush_hooks_policy_effects(hooks);

    match stored {
        Ok((path, bytes)) => Ok(FetchImageOutcome {
            path,
            bytes,
            from_cache: false,
            route,
            hedge: None,
        }),
        Err(ImageStoreError::Stream(err)) => Err(if flight.is_cancelled() {
            ImagePipelineError::Dropped
        } else {
            err
        }),
        Err(ImageStoreError::Store(err)) => Err(ImagePipelineError::Cache(err.to_string())),
    }
}

fn make_progress_callback(hooks: &PipelineRuntimeHooks, url: &str) -> ProgressCallback {
    let watchers = Arc::clone(&hooks.progress_watchers);
    let watched_urls = Arc::clone(&hooks.watched_urls);
    let global_listener = Arc::clone(&hooks.global_progress_listener);
    let per_req_count = Arc::clone(&hooks.per_req_watcher_count);
    let watched_count = Arc::clone(&hooks.watched_url_count);
    let clock = Arc::clone(&hooks.clock);
    let key = url.to_owned();
    let throttle = Mutex::new(super::policy_adapters::ImageProgressThrottle::default());

    Arc::new(move |received: u64, total: Option<u64>| {
        let has_per_req = per_req_count.load(Ordering::Acquire) > 0;
        let has_watched = watched_count.load(Ordering::Acquire) > 0;
        if !has_per_req && !has_watched {
            return;
        }
        let callbacks: Vec<ProgressCallback> = if has_per_req {
            let guard = watchers.lock().unwrap_or_else(|e| e.into_inner());
            guard
                .get(&key)
                .map(|entries| entries.iter().map(|(_, cb)| Arc::clone(cb)).collect())
                .unwrap_or_default()
        } else {
            Vec::new()
        };
        let global = if has_watched
            && watched_urls
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .contains(&key)
        {
            global_listener
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .clone()
        } else {
            None
        };
        if callbacks.is_empty() && global.is_none() {
            return;
        }
        let now_ms = (clock)();
        let should_fire = throttle
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .should_report(received, total, now_ms);
        if should_fire {
            for cb in callbacks {
                cb(received, total);
            }
            if let Some(listener) = global {
                listener(&key, received, total);
            }
        }
    })
}

fn open_cache_from_config(config: &ImagePipelineConfig) -> Result<DiskImageCache, ImageCacheError> {
    if config.deferred_cache_scan {
        let c = DiskImageCache::open_deferred_with_options(
            &config.cache_dir,
            config.max_cache_bytes,
            config.cache_clock.clone(),
        )?;
        if let Ok(rt) = tokio::runtime::Handle::try_current() {
            let scan_cache = c.clone();
            rt.spawn(async move {
                scan_cache.finish_scan().await;
            });
        }
        Ok(c)
    } else {
        DiskImageCache::open_with_options(
            &config.cache_dir,
            config.max_cache_bytes,
            config.cache_clock.clone(),
        )
    }
}

fn flush_hooks_policy_effects(hooks: &PipelineRuntimeHooks) {
    flush_pipeline_image_samples(&hooks.policy, &hooks.front_slot, &hooks.origin_slot);
}

/// Drains `PolicyState.pipeline_image_samples` (releasing `PolicyState`'s lock
/// first!) and feeds them into `FrontDiscovery::note_sample` / `OriginRefresh::note_sample`
/// without draining `dart_side_effects` (`NET-12`).
fn flush_pipeline_image_samples(
    policy: &ParfaitNetworkPolicy,
    front_slot: &Mutex<Option<FrontDiscovery<dyn FrontDiscoveryBackend>>>,
    origin_slot: &Mutex<Option<OriginRefresh<dyn OriginRefreshBackend>>>,
) {
    let samples = policy.drain_pipeline_image_samples();
    if samples.is_empty() {
        return;
    }
    let front = front_slot.lock().unwrap_or_else(|e| e.into_inner()).clone();
    let origin = origin_slot
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .clone();
    for (network_identity, sample) in &samples {
        if let Some(ref f) = front {
            f.note_sample(network_identity, sample);
        }
        if let Some(ref o) = origin {
            o.note_sample(network_identity, sample);
        }
    }
}

fn ingest_policy_effects(effects: &[PolicySideEffect], out: &Mutex<Vec<ImagePipelineSideEffect>>) {
    if effects.is_empty() {
        return;
    }
    let mut guard = out.lock().unwrap_or_else(|e| e.into_inner());
    for eff in effects {
        guard.push(ImagePipelineSideEffect::from(eff.clone()));
    }
}

fn sync_discovery_to_policy(
    policy: &ParfaitNetworkPolicy,
    network_identity: &str,
    discovery: &ImageRouteDiscovery,
) {
    let fronts = discovery.fronts.iter().map(|f| f.address).collect();
    let colos = discovery
        .colos
        .iter()
        .map(|(ip, c)| (ip.to_string(), c.colo.clone()))
        .collect();
    policy.update_discovery(network_identity, fronts, colos);
}

struct RecordingFrontBackend {
    inner: Arc<dyn FrontDiscoveryBackend>,
    policy: Arc<ParfaitNetworkPolicy>,
    discovery_memory: ImageRouteDiscoveryMemory,
    side_effects: Arc<Mutex<Vec<ImagePipelineSideEffect>>>,
}

impl FrontDiscoveryBackend for RecordingFrontBackend {
    fn current_network_identity(&self) -> String {
        self.inner.current_network_identity()
    }

    fn image_route_discovery(&self) -> ImageRouteDiscovery {
        self.inner.image_route_discovery()
    }

    fn current_image_route_scores(
        &self,
    ) -> std::collections::BTreeMap<String, parfait_core::net::scores::ImageRouteScore> {
        self.inner.current_image_route_scores()
    }

    fn update_image_route_discovery(&self, network_identity: &str, discovery: ImageRouteDiscovery) {
        self.inner
            .update_image_route_discovery(network_identity, discovery.clone());
        self.discovery_memory
            .record_discovery(network_identity, discovery.clone());
        sync_discovery_to_policy(&self.policy, network_identity, &discovery);
        self.side_effects
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .push(ImagePipelineSideEffect::RouteDiscoveryUpdated {
                network_identity: network_identity.to_owned(),
                discovery,
            });
    }

    fn image_fronts_named(&self) -> BoxFuture<'_, Option<Vec<std::net::IpAddr>>> {
        self.inner.image_fronts_named()
    }

    fn probe_get(
        &self,
        front: std::net::IpAddr,
        url: String,
        max_bytes: usize,
        cancel: CancellationToken,
    ) -> BoxFuture<
        '_,
        Result<
            super::front_discovery::FrontProbeHttpResponse,
            super::front_discovery::FrontProbeError,
        >,
    > {
        self.inner.probe_get(front, url, max_bytes, cancel)
    }
}

struct RecordingOriginBackend {
    inner: Arc<dyn OriginRefreshBackend>,
    policy: Arc<ParfaitNetworkPolicy>,
    origins_memory: ProvenOriginsMemory,
    side_effects: Arc<Mutex<Vec<ImagePipelineSideEffect>>>,
}

impl OriginRefreshBackend for RecordingOriginBackend {
    fn bootstrap_no_sni_enabled(&self) -> bool {
        self.inner.bootstrap_no_sni_enabled()
    }

    fn proven_origins(&self) -> BoxFuture<'_, Option<ProvenOrigins>> {
        self.inner.proven_origins()
    }

    fn remember_proven_origins(&self, origins: ProvenOrigins) {
        self.inner.remember_proven_origins(origins.clone());
        self.origins_memory.prove(origins.clone());
        self.policy
            .remember_proven_origins(origins.addresses.clone());
        self.side_effects
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .push(ImagePipelineSideEffect::ProvenOriginsUpdated { origins });
    }

    fn resolve_image_origins(
        &self,
    ) -> BoxFuture<'_, Result<Option<Vec<std::net::IpAddr>>, String>> {
        self.inner.resolve_image_origins()
    }

    fn probe_origin_image(
        &self,
        origin_ip: std::net::IpAddr,
        url: String,
        cancel: CancellationToken,
    ) -> BoxFuture<'_, bool> {
        self.inner.probe_origin_image(origin_ip, url, cancel)
    }
}
