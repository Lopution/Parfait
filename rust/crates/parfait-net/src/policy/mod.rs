//! Native network policy, route ladder, diagnostics, idle guard, and continued
//! byte-range fetch (`NET-01`..`NET-21`).

pub mod continued_fetch;
pub mod diagnostics;
pub mod idle_guard;
pub mod ladder;
pub mod probe;
pub mod state;

pub use continued_fetch::{
    ChunkProgress, ContinuationOpener, ContinuationResponseDecision, ContinuedFetchConfig,
    ContinuedFetchError, ContinuedFetchStream, ContinuedFetchTracker, EofOutcome,
    NextContinuationPlan, OpenedRangeResponse, DEFAULT_MAX_CONTINUATIONS,
};
pub use diagnostics::{NetworkDiagnosticEvent, NetworkDiagnostics, NetworkIpFamily};
pub use idle_guard::{
    guard_headers, AsyncChunkStream, BodyOutcome, BodyOutcomeCallback, IdleGuardConfig,
    IdleGuardedStream,
};
pub use ladder::{
    ImageCandidateSelectedCallback, ImageRoutePin, ImageRouteTrack, ParfaitNetworkPolicy,
    PolicyBufferedOutcome, PolicyContinuationOpener, PolicyContinuedOutcome, PolicyHttpRequest,
    PolicyStreamOutcome, ROUTE_MEMORY_TTL_MS,
};
pub use probe::{PolicyProbeOutcome, PolicyProbeRequest};
pub use state::{
    classify_resolver_error, classify_transport_error, fallback_tiers_for, image_candidate_key,
    is_group_preference, is_pixiv_image, is_retry_eligible, purpose_name, route_group_for,
    route_kind_from_name, route_kind_name, transport_config_for, HostRouteMemory,
    ImageRouteDiscoveryState, ImageRouteStanding, NetworkRoute, OriginBook, OriginHealth,
    PolicyConfig, PolicyError, PolicySideEffect, PolicyState, RouteGroup, RouteGroupMemory,
    BUILT_IN_ORIGIN_ADDRESSES, DEFAULT_BOOTSTRAP_ORIGIN, SEED_CLOUDFLARE_FRONT,
};
