//! Pure-Rust image pipeline (Stage 4B-3):
//!
//! - [`cache::DiskImageCache`]: `parfait_images_v2`-compatible content-addressed
//!   LRU disk cache with buffered atomic temp-file writes and deferred cold-start scan.
//! - [`scheduler::LanePermitGate`] & [`scheduler::ImageFetchScheduler`]: two-lane
//!   bounded concurrency scheduler with URL coalescing, foreground promotion,
//!   cancel-grace retention, and stall/abortable cancellation.
//! - [`hedge::HedgedImageFetch`]: stall-detecting hedged image GET with clean
//!   [`hedge::ImageAttemptBackend`] abstraction backed by `ParfaitNetworkPolicy`.
//! - [`route_discovery::ImageRouteDiscovery`] & [`front_discovery::FrontDiscovery`]:
//!   per-network Cloudflare front sampling, probing, colo labeling, and degradation
//!   eviction (`NET-20`).
//! - [`origin_refresh::OriginRefresh`]: daily idle DoH-backed Pixiv origin IP
//!   verification with pause/resume (`NET-21`).
//! - [`policy_adapters`] & [`orchestrator::ParfaitImagePipeline`]: end-to-end
//!   orchestrator sharing one process-wide `Arc<ParfaitNetworkPolicy>` with
//!   mirror URL rewriting, `/img-original/` `ContinuedFetch` range resume,
//!   progress throttling, and persistence side-effect emission.

pub mod cache;
pub mod front_discovery;
pub mod hedge;
pub mod orchestrator;
pub mod origin_refresh;
pub mod policy_adapters;
pub mod route_discovery;
pub mod scheduler;

pub use cache::{CacheClock, DiskImageCache, ImageCacheError, ImageStoreError};
pub use front_discovery::{
    system_epoch_clock, EpochClock, FrontDiscovery, FrontDiscoveryBackend, FrontDiscoveryRules,
    FrontProbeError, FrontProbeHttpResponse, IdleCheckFn, ProbeImageFn,
};
pub use hedge::{
    HedgeBudget, HedgeConfig, HedgeDiagnostics, HedgePermit, HedgeStreamError, HedgeWinner,
    HedgedFetchError, HedgedFetchOutcome, HedgedImageFetch, ImageAttemptBackend,
    ImageAttemptRequest, ImageAttemptResponse, ImageBodyStream, ImageRouteTrack, ImageStall,
    ImageStoreFn, ProgressCallback,
};
pub use orchestrator::{
    is_original_url, FetchImageOutcome, FetchImageRequest, ImageCacheStats, ImagePipelineConfig,
    ImagePipelineError, ImagePipelineTransport, OpenedOriginalStream, ParfaitImagePipeline,
    UrlProgressListener,
};
pub use origin_refresh::{
    OriginRefresh, OriginRefreshBackend, OriginRefreshRules, ProvenOrigins, ProvenOriginsMemory,
    BUILTIN_ORIGIN_ADDRESSES, BUILTIN_ORIGIN_BOOTSTRAP,
};
pub use policy_adapters::{
    validate_loopback_origin, ImageMirrorSpec, ImagePipelineSideEffect, ImageProgressThrottle,
    LoopbackImageTransport, NoopFrontDiscoveryBackend, NoopOriginRefreshBackend,
    PipelineSampleFlusher, PolicyFrontDiscoveryBackend, PolicyImageAttemptBackend,
    PolicyOriginRefreshBackend, PolicyOriginalResponse, PolicySideEffectSink,
};
pub use route_discovery::{
    ech_candidate, parse_ech_candidate, CloudflarePrefixes, ExtraFront, FrontColo, FrontProbe,
    FrontRng, ImageRouteDiscovery, ImageRouteDiscoveryMemory, OsFrontRng, SeededFrontRng,
};
pub use scheduler::{
    AbortableFn, BoxFuture, FetchExecuteFn, ImageFetchDropped, ImageFetchError, ImageFetchHandle,
    ImageFetchPriority, ImageFetchScheduler, ImageFlight, LaneKind, LanePermitGate, LaneWaiter,
    SchedulerConfig, DEFAULT_BACKGROUND_SLOTS, DEFAULT_CANCEL_GRACE, DEFAULT_FOREGROUND_SLOTS,
};
