//! Flutter Rust Bridge (`2.13.0`) FFI surface for `parfait-net::{resolver,policy}`.
//!
//! Keeps FRB codegen surface minimal (14 functions, 12 DTOs): lifecycle + async
//! binary/streaming/probe endpoints use typed FRB signatures, while low-frequency
//! control/state/memory/scoring/diagnostics ops multiplex through
//! `policy_control_sync` and `policy_doh_control_sync` over `serde_json`
//! (matching Stage 3's `storage_call_sync` pattern).

use std::collections::{BTreeSet, HashMap};
use std::fmt;
use std::net::IpAddr;
use std::sync::Arc;
use std::time::Duration;

use flutter_rust_bridge::frb;
use parfait_core::net::destination::{
    NetworkFailureKind, NetworkMode, NetworkRouteKind, PixivDestinationPurpose,
};
use parfait_core::net::scores::{ImageRouteSample, ImageRouteScore};
use parfait_net::policy::{
    fallback_tiers_for, image_candidate_key, is_pixiv_image, is_retry_eligible, route_kind_name,
    ContinuedFetchError, ImageRoutePin, ImageRouteTrack, NetworkDiagnosticEvent, NetworkIpFamily,
    NetworkRoute, ParfaitNetworkPolicy, PolicyConfig, PolicyContinuedOutcome, PolicyError,
    PolicyHttpRequest, PolicyProbeOutcome, PolicyProbeRequest, PolicySideEffect,
};
use parfait_net::resolver::{
    DnsSource, DohResolver, DohResolverConfig, EchConfigResult, NetworkRevision, ResolvedHost,
    ResolverError, SecureResolver, SystemSecureResolver,
};
use serde::{Deserialize, Serialize};

use crate::api::transport::{NativeCancelToken, TransportHeaderDto};
use crate::frb_generated::StreamSink;

#[frb(opaque)]
pub struct NativeDohResolver {
    inner: Arc<DohResolver>,
}

#[frb(opaque)]
pub struct NativeNetworkPolicy {
    pub(crate) inner: Arc<ParfaitNetworkPolicy>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PolicyDestinationPurposeDto {
    AppApi,
    OAuth,
    AccountsWeb,
    PixivWeb,
    Image,
}

impl From<PolicyDestinationPurposeDto> for PixivDestinationPurpose {
    fn from(v: PolicyDestinationPurposeDto) -> Self {
        match v {
            PolicyDestinationPurposeDto::AppApi => Self::AppApi,
            PolicyDestinationPurposeDto::OAuth => Self::OAuth,
            PolicyDestinationPurposeDto::AccountsWeb => Self::AccountsWeb,
            PolicyDestinationPurposeDto::PixivWeb => Self::PixivWeb,
            PolicyDestinationPurposeDto::Image => Self::Image,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PolicyDnsSourceDto {
    None,
    System,
    Doh,
}

impl From<DnsSource> for PolicyDnsSourceDto {
    fn from(v: DnsSource) -> Self {
        match v {
            DnsSource::None => Self::None,
            DnsSource::System => Self::System,
            DnsSource::Doh => Self::Doh,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PolicyFailureKindDto {
    Dns,
    Connect,
    Timeout,
    Reset,
    TlsHandshake,
    CertificateMismatch,
    Cancelled,
    Http,
    Auth,
    RateLimit,
    Parse,
    Redirect,
    Unknown,
}

impl From<NetworkFailureKind> for PolicyFailureKindDto {
    fn from(v: NetworkFailureKind) -> Self {
        match v {
            NetworkFailureKind::Dns => Self::Dns,
            NetworkFailureKind::Connect => Self::Connect,
            NetworkFailureKind::Timeout => Self::Timeout,
            NetworkFailureKind::Reset => Self::Reset,
            NetworkFailureKind::TlsHandshake => Self::TlsHandshake,
            NetworkFailureKind::CertificateMismatch => Self::CertificateMismatch,
            NetworkFailureKind::Cancelled => Self::Cancelled,
            NetworkFailureKind::Http => Self::Http,
            NetworkFailureKind::Auth => Self::Auth,
            NetworkFailureKind::RateLimit => Self::RateLimit,
            NetworkFailureKind::Parse => Self::Parse,
            NetworkFailureKind::Redirect => Self::Redirect,
            NetworkFailureKind::Unknown => Self::Unknown,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PolicyErrorKindDto {
    Disposed,
    StaleRevision,
    DestinationNotAllowed,
    LocalNetworkBlocked,
    NoOtherImageRoute,
    NoImageFront,
    Redirect,
    InvalidRoute,
    ContinuedFetchMismatch,
    InvalidName,
    InvalidEndpoint,
    Cancelled,
    Timeout,
    Resolution,
    Transport,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PolicyFfiError {
    pub kind: PolicyErrorKindDto,
    pub failure_kind: Option<PolicyFailureKindDto>,
    pub status_code: Option<u16>,
    pub host: Option<String>,
    pub message: String,
}

impl PolicyFfiError {
    fn invalid(message: impl Into<String>) -> Self {
        Self {
            kind: PolicyErrorKindDto::InvalidRoute,
            failure_kind: None,
            status_code: None,
            host: None,
            message: message.into(),
        }
    }
}

impl fmt::Display for PolicyFfiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{:?}: {}", self.kind, self.message)
    }
}

impl std::error::Error for PolicyFfiError {}

impl From<ResolverError> for PolicyFfiError {
    fn from(err: ResolverError) -> Self {
        let message = err.to_string();
        match err {
            ResolverError::Disposed => Self {
                kind: PolicyErrorKindDto::Disposed,
                failure_kind: None,
                status_code: None,
                host: None,
                message,
            },
            ResolverError::InvalidName => Self {
                kind: PolicyErrorKindDto::InvalidName,
                failure_kind: Some(PolicyFailureKindDto::Dns),
                status_code: None,
                host: None,
                message,
            },
            ResolverError::InvalidEndpoint => Self {
                kind: PolicyErrorKindDto::InvalidEndpoint,
                failure_kind: Some(PolicyFailureKindDto::Dns),
                status_code: None,
                host: None,
                message,
            },
            ResolverError::LocalNetworkBlocked(host) => Self {
                kind: PolicyErrorKindDto::LocalNetworkBlocked,
                failure_kind: Some(PolicyFailureKindDto::Connect),
                status_code: None,
                host: Some(host),
                message,
            },
            ResolverError::Cancelled => Self {
                kind: PolicyErrorKindDto::Cancelled,
                failure_kind: Some(PolicyFailureKindDto::Cancelled),
                status_code: None,
                host: None,
                message,
            },
            ResolverError::Timeout => Self {
                kind: PolicyErrorKindDto::Timeout,
                failure_kind: Some(PolicyFailureKindDto::Timeout),
                status_code: None,
                host: None,
                message,
            },
            ResolverError::Resolution(_) => Self {
                kind: PolicyErrorKindDto::Resolution,
                failure_kind: Some(PolicyFailureKindDto::Dns),
                status_code: None,
                host: None,
                message,
            },
        }
    }
}

impl From<PolicyError> for PolicyFfiError {
    fn from(err: PolicyError) -> Self {
        let message = err.to_string();
        match err {
            PolicyError::Disposed => Self {
                kind: PolicyErrorKindDto::Disposed,
                failure_kind: None,
                status_code: None,
                host: None,
                message,
            },
            PolicyError::StaleRevision => Self {
                kind: PolicyErrorKindDto::StaleRevision,
                failure_kind: None,
                status_code: None,
                host: None,
                message,
            },
            PolicyError::DestinationNotAllowed(_) => Self {
                kind: PolicyErrorKindDto::DestinationNotAllowed,
                failure_kind: None,
                status_code: None,
                host: None,
                message,
            },
            PolicyError::LocalNetworkBlocked(host) => Self {
                kind: PolicyErrorKindDto::LocalNetworkBlocked,
                failure_kind: Some(PolicyFailureKindDto::Connect),
                status_code: None,
                host: Some(host),
                message,
            },
            PolicyError::NoOtherImageRoute => Self {
                kind: PolicyErrorKindDto::NoOtherImageRoute,
                failure_kind: None,
                status_code: None,
                host: None,
                message,
            },
            PolicyError::NoImageFront => Self {
                kind: PolicyErrorKindDto::NoImageFront,
                failure_kind: None,
                status_code: None,
                host: None,
                message,
            },
            PolicyError::Redirect(code) => Self {
                kind: PolicyErrorKindDto::Redirect,
                failure_kind: Some(PolicyFailureKindDto::Redirect),
                status_code: Some(code),
                host: None,
                message,
            },
            PolicyError::InvalidRoute(_) => Self::invalid(message),
            PolicyError::ContinuedFetchMismatch(_) => Self {
                kind: PolicyErrorKindDto::ContinuedFetchMismatch,
                failure_kind: None,
                status_code: None,
                host: None,
                message,
            },
            PolicyError::Transport(fk, _) => Self {
                kind: PolicyErrorKindDto::Transport,
                failure_kind: Some(fk.into()),
                status_code: None,
                host: None,
                message,
            },
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ResolvedHostDto {
    pub host: String,
    pub addresses: Vec<String>,
    pub dns_source: PolicyDnsSourceDto,
    pub revision_value: i64,
    pub network_identity: String,
    pub ttl_ms: i64,
}

impl From<ResolvedHost> for ResolvedHostDto {
    fn from(v: ResolvedHost) -> Self {
        Self {
            host: v.host,
            addresses: v.addresses.into_iter().map(|ip| ip.to_string()).collect(),
            dns_source: v.dns_source.into(),
            revision_value: v.revision.value,
            network_identity: v.revision.network_identity,
            ttl_ms: v.ttl.as_millis().min(i64::MAX as u128) as i64,
        }
    }
}

#[derive(Clone, PartialEq, Eq)]
pub struct EchConfigResultDto {
    pub ech_config: Vec<u8>,
    pub ttl_ms: i64,
    pub front_addresses: Vec<String>,
}

impl fmt::Debug for EchConfigResultDto {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("EchConfigResultDto")
            .field("ech_len", &self.ech_config.len())
            .field("ttl_ms", &self.ttl_ms)
            .field("front_count", &self.front_addresses.len())
            .finish()
    }
}

impl From<EchConfigResult> for EchConfigResultDto {
    fn from(v: EchConfigResult) -> Self {
        Self {
            ech_config: v.ech_config,
            ttl_ms: v.ttl.as_millis().min(i64::MAX as u128) as i64,
            front_addresses: v
                .front_addresses
                .into_iter()
                .map(|ip| ip.to_string())
                .collect(),
        }
    }
}

#[derive(Clone, PartialEq, Eq)]
pub struct PolicyHttpRequestDto {
    pub purpose: PolicyDestinationPurposeDto,
    pub method: String,
    pub url: String,
    pub headers: Vec<TransportHeaderDto>,
    pub body: Vec<u8>,
    pub background: bool,
    pub pin_resuming: Option<bool>,
    pub pin_away: Option<String>,
    pub pin_route: Option<String>,
    pub avoid_candidates: Vec<String>,
}

impl fmt::Debug for PolicyHttpRequestDto {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PolicyHttpRequestDto")
            .field("purpose", &self.purpose)
            .field("method", &self.method)
            .field("header_count", &self.headers.len())
            .field("body_len", &self.body.len())
            .finish()
    }
}

#[derive(Clone, PartialEq, Eq)]
pub struct PolicyBufferedResponseDto {
    pub status_code: u16,
    pub headers: Vec<TransportHeaderDto>,
    pub body: Vec<u8>,
    pub side_effects_json: String,
}

impl fmt::Debug for PolicyBufferedResponseDto {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PolicyBufferedResponseDto")
            .field("status_code", &self.status_code)
            .field("header_count", &self.headers.len())
            .field("body_len", &self.body.len())
            .finish()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PolicyStreamEventKindDto {
    Head,
    Chunk,
    Done,
    Error,
}

#[derive(Clone, PartialEq, Eq)]
pub struct PolicyStreamEventDto {
    pub kind: PolicyStreamEventKindDto,
    pub status_code: Option<u16>,
    pub headers: Option<Vec<TransportHeaderDto>>,
    pub content_length: Option<u64>,
    pub resumed: Option<bool>,
    pub final_url: Option<String>,
    pub chunk: Option<Vec<u8>>,
    pub pinned_route: Option<String>,
    pub sent_candidates: Option<Vec<String>>,
    pub side_effects_json: Option<String>,
    pub error: Option<PolicyFfiError>,
}

impl fmt::Debug for PolicyStreamEventDto {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PolicyStreamEventDto")
            .field("kind", &self.kind)
            .field("status_code", &self.status_code)
            .field("content_length", &self.content_length)
            .field("resumed", &self.resumed)
            .field("chunk_len", &self.chunk.as_ref().map(Vec::len))
            .finish()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PolicyProbeResultDto {
    pub status_code: Option<u16>,
    pub elapsed_ms: u64,
    pub resolved_ip: Option<String>,
    pub dns_source: PolicyDnsSourceDto,
    pub ech_used: bool,
    pub failure_kind: Option<PolicyFailureKindDto>,
    pub error_message: Option<String>,
}

impl From<PolicyProbeOutcome> for PolicyProbeResultDto {
    fn from(v: PolicyProbeOutcome) -> Self {
        Self {
            status_code: v.status_code,
            elapsed_ms: v.elapsed_ms,
            resolved_ip: v.resolved_ip.map(|ip| ip.to_string()),
            dns_source: v.dns_source.into(),
            ech_used: v.ech_used,
            failure_kind: v.failure_kind.map(Into::into),
            error_message: v.error_message,
        }
    }
}

// ---------------------------------------------------------------------------
// Private JSON wire schemas (not exposed to FRB codegen)
// ---------------------------------------------------------------------------

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct DohConfigJson {
    endpoint_urls: Vec<String>,
    ech_endpoint_urls: Vec<String>,
    #[serde(default)]
    host_overrides: HashMap<String, Vec<String>>,
    #[serde(default)]
    blocked_hosts: Vec<String>,
    max_response_bytes: usize,
    min_ttl_ms: u64,
    max_ttl_ms: u64,
    request_timeout_ms: u64,
    max_addresses: usize,
    endpoint_failure_window_ms: u64,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PolicyConfigJson {
    #[serde(default)]
    extra_image_hosts: Vec<String>,
    mode: String,
    revision_value: i64,
    network_identity: String,
    ech_front_host: String,
    bootstrap_no_sni_enabled: bool,
    #[serde(default)]
    local_network_blocked_hosts: Vec<String>,
    max_diagnostic_events: usize,
    image_headers_timeout_ms: u64,
    image_idle_timeout_ms: u64,
    image_headers_stall_ms: u64,
    image_body_stall_ms: u64,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct EchJson {
    ech_config: Vec<u8>,
    ttl_ms: i64,
    front_addresses: Vec<String>,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
enum DohControlRequest {
    CachedEch {
        #[serde(rename = "frontHost")]
        front_host: String,
        #[serde(rename = "revisionValue")]
        revision_value: i64,
        #[serde(rename = "networkIdentity")]
        network_identity: String,
    },
    SeedEch {
        #[serde(rename = "frontHost")]
        front_host: String,
        #[serde(rename = "revisionValue")]
        revision_value: i64,
        #[serde(rename = "networkIdentity")]
        network_identity: String,
        #[serde(rename = "echConfig")]
        ech_config: Vec<u8>,
        #[serde(rename = "ttlMs")]
        ttl_ms: i64,
        #[serde(rename = "frontAddresses")]
        front_addresses: Vec<String>,
    },
    RebindInitialIdentity {
        identity: String,
    },
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct RouteJson {
    kind: String,
    revision_value: i64,
    network_identity: String,
    address: Option<String>,
    dns_source: String,
    ttl_ms: Option<i64>,
    ech_config: Option<Vec<u8>>,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SampleJson {
    candidate: String,
    cost: f64,
    failed: bool,
    #[serde(rename = "at")]
    at_ms: i64,
}

fn default_serves_ranges() -> bool {
    true
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct ScoreEntryJson {
    candidate: String,
    cost: f64,
    weight: f64,
    failure_share: f64,
    #[serde(rename = "at")]
    at_ms: i64,
    #[serde(default = "default_serves_ranges")]
    serves_ranges: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct StandingJson {
    cloudflare: Option<u32>,
    colo: Option<String>,
    cost: f64,
    failure_share: f64,
    in_use: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DiagnosticEventJson {
    host: String,
    purpose: String,
    route: String,
    ip_family: String,
    dns_source: String,
    failure: String,
    latency_ms: i64,
    revision_value: i64,
    network_identity: String,
    capability: String,
}

#[derive(Serialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
enum SideEffectJson {
    LearnedFastRoute {
        host: String,
        address: String,
    },
    LearnedGroupKind {
        #[serde(rename = "networkIdentity")]
        network_identity: String,
        group: String,
        #[serde(rename = "routeKind")]
        route_kind: String,
    },
    ImageSample {
        #[serde(rename = "networkIdentity")]
        network_identity: String,
        sample: SampleJson,
    },
    ImageRangeNote {
        #[serde(rename = "networkIdentity")]
        network_identity: String,
        candidate: String,
        served: bool,
    },
    ImageHostExhausted {
        host: String,
    },
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
enum PolicyControlRequest {
    SetMode {
        mode: String,
    },
    BindInitialIdentity {
        identity: String,
    },
    AdvanceRevision {
        #[serde(rename = "networkIdentity")]
        network_identity: Option<String>,
    },
    HasStrictMemory {
        host: String,
        #[serde(rename = "nowMs")]
        now_ms: i64,
    },
    RememberedRouteKind {
        host: String,
        #[serde(rename = "nowMs")]
        now_ms: i64,
    },
    RememberedRoute {
        host: String,
        #[serde(rename = "nowMs")]
        now_ms: i64,
    },
    RememberedGroupKind {
        purpose: String,
        host: String,
        #[serde(rename = "nowMs")]
        now_ms: i64,
    },
    EffectiveRouteSnapshot {
        #[serde(rename = "nowMs")]
        now_ms: i64,
    },
    SeedGroupKinds {
        kinds: HashMap<String, String>,
        #[serde(rename = "nowMs")]
        now_ms: i64,
    },
    RememberRoute {
        host: String,
        route: RouteJson,
        purpose: String,
        #[serde(rename = "nowMs")]
        now_ms: i64,
    },
    InvalidateRoute {
        host: String,
        route: RouteJson,
        purpose: String,
    },
    InvalidateGroupPreference {
        purpose: String,
        kind: String,
        host: String,
    },
    SeedFastRoute {
        host: String,
        address: String,
    },
    RememberProvenOrigins {
        addresses: Vec<String>,
    },
    OriginRoute {
        host: String,
        #[serde(rename = "preferredFirst")]
        preferred_first: Option<String>,
        #[serde(rename = "nowMs")]
        now_ms: i64,
    },
    ImageRouteFailed {
        host: String,
        route: RouteJson,
        #[serde(rename = "nowMs")]
        now_ms: i64,
    },
    ImageRouteLoaded {
        host: String,
        route: RouteJson,
    },
    ImageScoresOrder {
        candidates: Vec<String>,
        background: bool,
        #[serde(rename = "nowMs")]
        now_ms: i64,
    },
    ImageScoresRecord {
        #[serde(rename = "networkIdentity")]
        network_identity: String,
        sample: SampleJson,
        #[serde(rename = "nowMs")]
        now_ms: i64,
    },
    ImageScoresRelease {
        candidate: String,
    },
    ImageScoresNoteRanges {
        #[serde(rename = "networkIdentity")]
        network_identity: String,
        candidate: String,
        served: bool,
    },
    ImageScoresServesRanges {
        candidate: String,
    },
    ImageScoresSnapshot {
        #[serde(rename = "nowMs")]
        now_ms: i64,
    },
    ImageScoresSeed {
        scores: Vec<ScoreEntryJson>,
        #[serde(rename = "nowMs")]
        now_ms: i64,
    },
    ImageRouteStandings {
        #[serde(rename = "nowMs")]
        now_ms: i64,
    },
    SetImageCandidateKeys {
        keys: Vec<String>,
    },
    UpdateDiscovery {
        #[serde(rename = "networkIdentity")]
        network_identity: String,
        fronts: Vec<String>,
        colos: HashMap<String, String>,
    },
    DiagnosticsRecord {
        host: String,
        purpose: String,
        route: RouteJson,
        failure: String,
        #[serde(rename = "latencyMs")]
        latency_ms: i64,
        capability: String,
    },
    DiagnosticsEvents,
    DiagnosticsClear,
    DrainSideEffects,
    FallbackTiers {
        purpose: String,
        host: String,
    },
    IsRetryEligible {
        #[serde(rename = "canReplay")]
        can_replay: bool,
        failure: String,
        #[serde(rename = "routeKind")]
        route_kind: String,
    },
    IsPixivImage {
        purpose: String,
        host: String,
    },
    ImageCandidateKey {
        kind: String,
        address: Option<String>,
    },
}

fn parse_mode(raw: &str) -> Result<NetworkMode, PolicyFfiError> {
    match raw {
        "automatic" => Ok(NetworkMode::Automatic),
        "compatPrefer" => Ok(NetworkMode::CompatPrefer),
        "directOnly" => Ok(NetworkMode::DirectOnly),
        _ => Err(PolicyFfiError::invalid(format!("unknown mode {raw}"))),
    }
}

fn parse_purpose(raw: &str) -> Result<PixivDestinationPurpose, PolicyFfiError> {
    match raw {
        "appApi" => Ok(PixivDestinationPurpose::AppApi),
        "oauth" => Ok(PixivDestinationPurpose::OAuth),
        "accountsWeb" => Ok(PixivDestinationPurpose::AccountsWeb),
        "pixivWeb" => Ok(PixivDestinationPurpose::PixivWeb),
        "image" => Ok(PixivDestinationPurpose::Image),
        _ => Err(PolicyFfiError::invalid(format!("unknown purpose {raw}"))),
    }
}

fn purpose_name(v: PixivDestinationPurpose) -> &'static str {
    match v {
        PixivDestinationPurpose::AppApi => "appApi",
        PixivDestinationPurpose::OAuth => "oauth",
        PixivDestinationPurpose::AccountsWeb => "accountsWeb",
        PixivDestinationPurpose::PixivWeb => "pixivWeb",
        PixivDestinationPurpose::Image => "image",
    }
}

fn parse_route_kind(raw: &str) -> Result<NetworkRouteKind, PolicyFfiError> {
    match raw {
        "direct" => Ok(NetworkRouteKind::Direct),
        "ech" => Ok(NetworkRouteKind::Ech),
        "dohRealSni" => Ok(NetworkRouteKind::DohRealSni),
        "noSni" => Ok(NetworkRouteKind::NoSni),
        "bootstrapNoSni" => Ok(NetworkRouteKind::BootstrapNoSni),
        _ => Err(PolicyFfiError::invalid(format!("unknown route kind {raw}"))),
    }
}

fn parse_dns_source(raw: &str) -> Result<DnsSource, PolicyFfiError> {
    match raw {
        "none" => Ok(DnsSource::None),
        "system" => Ok(DnsSource::System),
        "doh" => Ok(DnsSource::Doh),
        _ => Err(PolicyFfiError::invalid(format!("unknown dns source {raw}"))),
    }
}

fn dns_source_name(v: DnsSource) -> &'static str {
    match v {
        DnsSource::None => "none",
        DnsSource::System => "system",
        DnsSource::Doh => "doh",
    }
}

fn parse_failure_kind(raw: &str) -> Result<NetworkFailureKind, PolicyFfiError> {
    match raw {
        "dns" => Ok(NetworkFailureKind::Dns),
        "connect" => Ok(NetworkFailureKind::Connect),
        "timeout" => Ok(NetworkFailureKind::Timeout),
        "reset" => Ok(NetworkFailureKind::Reset),
        "tlsHandshake" => Ok(NetworkFailureKind::TlsHandshake),
        "certificateMismatch" => Ok(NetworkFailureKind::CertificateMismatch),
        "cancelled" => Ok(NetworkFailureKind::Cancelled),
        "http" => Ok(NetworkFailureKind::Http),
        "auth" => Ok(NetworkFailureKind::Auth),
        "rateLimit" => Ok(NetworkFailureKind::RateLimit),
        "parse" => Ok(NetworkFailureKind::Parse),
        "redirect" => Ok(NetworkFailureKind::Redirect),
        "unknown" => Ok(NetworkFailureKind::Unknown),
        _ => Err(PolicyFfiError::invalid(format!("unknown failure {raw}"))),
    }
}

fn failure_kind_name(v: NetworkFailureKind) -> &'static str {
    match v {
        NetworkFailureKind::Dns => "dns",
        NetworkFailureKind::Connect => "connect",
        NetworkFailureKind::Timeout => "timeout",
        NetworkFailureKind::Reset => "reset",
        NetworkFailureKind::TlsHandshake => "tlsHandshake",
        NetworkFailureKind::CertificateMismatch => "certificateMismatch",
        NetworkFailureKind::Cancelled => "cancelled",
        NetworkFailureKind::Http => "http",
        NetworkFailureKind::Auth => "auth",
        NetworkFailureKind::RateLimit => "rateLimit",
        NetworkFailureKind::Parse => "parse",
        NetworkFailureKind::Redirect => "redirect",
        NetworkFailureKind::Unknown => "unknown",
    }
}

fn ip_family_name(v: NetworkIpFamily) -> &'static str {
    match v {
        NetworkIpFamily::Ipv4 => "ipv4",
        NetworkIpFamily::Ipv6 => "ipv6",
        NetworkIpFamily::Unknown => "unknown",
    }
}

fn route_from_json(r: RouteJson) -> Result<NetworkRoute, PolicyFfiError> {
    let address = match r.address {
        None => None,
        Some(ref s) if s.is_empty() => None,
        Some(s) => Some(
            s.parse::<IpAddr>()
                .map_err(|_| PolicyFfiError::invalid("invalid route IP address"))?,
        ),
    };
    Ok(NetworkRoute {
        kind: parse_route_kind(&r.kind)?,
        revision: NetworkRevision::new(r.revision_value, r.network_identity),
        address,
        dns_source: parse_dns_source(&r.dns_source)?,
        ttl_ms: r.ttl_ms,
        ech_config: r.ech_config,
    })
}

fn route_to_json(r: NetworkRoute) -> RouteJson {
    RouteJson {
        kind: route_kind_name(r.kind).to_owned(),
        revision_value: r.revision.value,
        network_identity: r.revision.network_identity,
        address: r.address.map(|ip| ip.to_string()),
        dns_source: dns_source_name(r.dns_source).to_owned(),
        ttl_ms: r.ttl_ms,
        ech_config: r.ech_config,
    }
}

fn side_effects_to_json(effects: Vec<PolicySideEffect>) -> Vec<SideEffectJson> {
    effects
        .into_iter()
        .map(|v| match v {
            PolicySideEffect::LearnedFastRoute { host, address } => {
                SideEffectJson::LearnedFastRoute {
                    host,
                    address: address.to_string(),
                }
            }
            PolicySideEffect::LearnedGroupKind {
                network_identity,
                group,
                kind,
            } => SideEffectJson::LearnedGroupKind {
                network_identity,
                group: group.as_str().to_owned(),
                route_kind: route_kind_name(kind).to_owned(),
            },
            PolicySideEffect::ImageSample {
                network_identity,
                sample,
            } => SideEffectJson::ImageSample {
                network_identity,
                sample: SampleJson {
                    candidate: sample.candidate,
                    cost: sample.cost,
                    failed: sample.failed,
                    at_ms: sample.at_ms,
                },
            },
            PolicySideEffect::ImageRangeNote {
                network_identity,
                candidate,
                served,
            } => SideEffectJson::ImageRangeNote {
                network_identity,
                candidate,
                served,
            },
            PolicySideEffect::ImageHostExhausted { host } => {
                SideEffectJson::ImageHostExhausted { host }
            }
        })
        .collect()
}

fn encode_side_effects(effects: Vec<PolicySideEffect>) -> String {
    serde_json::to_string(&side_effects_to_json(effects)).unwrap_or_else(|_| "[]".to_owned())
}

fn encode_json<T: Serialize>(v: &T) -> Result<String, PolicyFfiError> {
    serde_json::to_string(v).map_err(|e| PolicyFfiError::invalid(e.to_string()))
}

fn parse_policy_config(config_json: &str) -> Result<PolicyConfig, PolicyFfiError> {
    let c: PolicyConfigJson =
        serde_json::from_str(config_json).map_err(|e| PolicyFfiError::invalid(e.to_string()))?;
    Ok(PolicyConfig {
        extra_image_hosts: c
            .extra_image_hosts
            .into_iter()
            .map(|h| h.to_ascii_lowercase())
            .collect(),
        mode: parse_mode(&c.mode)?,
        revision: NetworkRevision::new(c.revision_value, c.network_identity),
        ech_front_host: c.ech_front_host,
        bootstrap_no_sni_enabled: c.bootstrap_no_sni_enabled,
        local_network_blocked_hosts: c
            .local_network_blocked_hosts
            .into_iter()
            .map(|h| h.to_ascii_lowercase())
            .collect(),
        max_diagnostic_events: c.max_diagnostic_events.max(1),
        image_headers_timeout: Duration::from_millis(c.image_headers_timeout_ms.max(1)),
        image_idle_timeout: Duration::from_millis(c.image_idle_timeout_ms.max(1)),
        image_headers_stall: Duration::from_millis(c.image_headers_stall_ms.max(1)),
        image_body_stall: Duration::from_millis(c.image_body_stall_ms.max(1)),
    })
}

fn into_policy_request(req: PolicyHttpRequestDto) -> PolicyHttpRequest {
    let pin = if req.pin_resuming.is_some() || req.pin_away.is_some() || req.pin_route.is_some() {
        Some(ImageRoutePin {
            resuming: req.pin_resuming.unwrap_or(false),
            away: req.pin_away,
            route: req.pin_route,
        })
    } else {
        None
    };
    let track = if req.avoid_candidates.is_empty() {
        None
    } else {
        Some(ImageRouteTrack {
            avoid: req.avoid_candidates.into_iter().collect(),
            sent: Default::default(),
        })
    };
    PolicyHttpRequest {
        purpose: req.purpose.into(),
        method: req.method,
        url: req.url,
        headers: req.headers.into_iter().map(|h| (h.name, h.value)).collect(),
        body: req.body,
        background: req.background,
        pin,
        track,
    }
}

fn diagnostic_to_json(v: NetworkDiagnosticEvent) -> DiagnosticEventJson {
    DiagnosticEventJson {
        host: v.host,
        purpose: purpose_name(v.purpose).to_owned(),
        route: route_kind_name(v.route).to_owned(),
        ip_family: ip_family_name(v.ip_family).to_owned(),
        dns_source: dns_source_name(v.dns_source).to_owned(),
        failure: failure_kind_name(v.failure).to_owned(),
        latency_ms: v.latency_ms.min(i64::MAX as u64) as i64,
        revision_value: v.revision.value,
        network_identity: v.revision.network_identity,
        capability: v.capability,
    }
}

// ---------------------------------------------------------------------------
// Public FRB API (14 functions total)
// ---------------------------------------------------------------------------

#[frb(sync)]
pub fn policy_doh_resolver_new(config_json: String) -> Result<NativeDohResolver, PolicyFfiError> {
    let c: DohConfigJson =
        serde_json::from_str(&config_json).map_err(|e| PolicyFfiError::invalid(e.to_string()))?;
    let mut overrides = HashMap::new();
    for (host, addrs) in c.host_overrides {
        let mut parsed = Vec::with_capacity(addrs.len());
        for raw in addrs {
            let ip = raw
                .parse::<IpAddr>()
                .map_err(|_| PolicyFfiError::invalid(format!("invalid override IP {raw}")))?;
            parsed.push(ip);
        }
        if !parsed.is_empty() {
            overrides.insert(host.to_ascii_lowercase(), parsed);
        }
    }
    let blocked: BTreeSet<String> = c
        .blocked_hosts
        .into_iter()
        .map(|h| h.to_ascii_lowercase())
        .collect();
    let cfg = DohResolverConfig {
        endpoint_urls: c.endpoint_urls,
        ech_endpoint_urls: c.ech_endpoint_urls,
        host_overrides: overrides,
        blocked_hosts: blocked,
        max_response_bytes: c.max_response_bytes,
        min_ttl: Duration::from_millis(c.min_ttl_ms),
        max_ttl: Duration::from_millis(c.max_ttl_ms),
        request_timeout: Duration::from_millis(c.request_timeout_ms.max(1)),
        max_addresses: c.max_addresses.max(1),
        endpoint_failure_window: Duration::from_millis(c.endpoint_failure_window_ms),
    };
    let inner = Arc::new(DohResolver::new(cfg)?);
    Ok(NativeDohResolver { inner })
}

pub async fn policy_doh_resolve(
    resolver: &NativeDohResolver,
    host: String,
    revision_value: i64,
    network_identity: String,
    cancel_token: &NativeCancelToken,
) -> Result<ResolvedHostDto, PolicyFfiError> {
    let resolved = resolver
        .inner
        .resolve(
            host,
            NetworkRevision::new(revision_value, network_identity),
            Some(cancel_token.inner.clone()),
        )
        .await?;
    Ok(resolved.into())
}

pub async fn policy_doh_lookup_ech(
    resolver: &NativeDohResolver,
    front_host: String,
    revision_value: i64,
    network_identity: String,
    cancel_token: &NativeCancelToken,
) -> Result<EchConfigResultDto, PolicyFfiError> {
    let ech = resolver
        .inner
        .lookup_ech_config(
            front_host,
            NetworkRevision::new(revision_value, network_identity),
            Some(cancel_token.inner.clone()),
        )
        .await?;
    Ok(ech.into())
}

#[frb(sync)]
pub fn policy_doh_control_sync(
    resolver: &NativeDohResolver,
    request_json: String,
) -> Result<String, PolicyFfiError> {
    let req: DohControlRequest =
        serde_json::from_str(&request_json).map_err(|e| PolicyFfiError::invalid(e.to_string()))?;
    match req {
        DohControlRequest::CachedEch {
            front_host,
            revision_value,
            network_identity,
        } => {
            let rev = NetworkRevision::new(revision_value, network_identity);
            let out = resolver
                .inner
                .cached_ech_config(&front_host, &rev)
                .map(|v| EchJson {
                    ech_config: v.ech_config,
                    ttl_ms: v.ttl.as_millis().min(i64::MAX as u128) as i64,
                    front_addresses: v
                        .front_addresses
                        .into_iter()
                        .map(|ip| ip.to_string())
                        .collect(),
                });
            encode_json(&out)
        }
        DohControlRequest::SeedEch {
            front_host,
            revision_value,
            network_identity,
            ech_config,
            ttl_ms,
            front_addresses,
        } => {
            let rev = NetworkRevision::new(revision_value, network_identity);
            let parsed: Vec<IpAddr> = front_addresses
                .into_iter()
                .filter_map(|s| s.parse::<IpAddr>().ok())
                .collect();
            resolver.inner.seed_ech_config(
                &front_host,
                &rev,
                EchConfigResult {
                    ech_config,
                    ttl: Duration::from_millis(ttl_ms.max(0) as u64),
                    front_addresses: parsed,
                },
            );
            Ok("null".to_owned())
        }
        DohControlRequest::RebindInitialIdentity { identity } => {
            resolver.inner.rebind_initial_identity(&identity);
            Ok("null".to_owned())
        }
    }
}

#[frb(sync)]
pub fn policy_doh_dispose(resolver: &NativeDohResolver) {
    resolver.inner.dispose();
}

pub async fn policy_system_resolve(
    host: String,
    revision_value: i64,
    network_identity: String,
    timeout_ms: i64,
    cancel_token: &NativeCancelToken,
) -> Result<ResolvedHostDto, PolicyFfiError> {
    let resolver = SystemSecureResolver::new(Duration::from_millis(timeout_ms.max(1) as u64));
    let resolved = resolver
        .resolve(
            host,
            NetworkRevision::new(revision_value, network_identity),
            Some(cancel_token.inner.clone()),
        )
        .await?;
    Ok(resolved.into())
}

#[frb(sync)]
pub fn policy_new_with_doh(
    config_json: String,
    doh_resolver: &NativeDohResolver,
) -> Result<NativeNetworkPolicy, PolicyFfiError> {
    let cfg = parse_policy_config(&config_json)?;
    let resolver: Arc<dyn SecureResolver> =
        Arc::clone(&doh_resolver.inner) as Arc<dyn SecureResolver>;
    Ok(NativeNetworkPolicy {
        inner: Arc::new(ParfaitNetworkPolicy::new(cfg, resolver)),
    })
}

#[frb(sync)]
pub fn policy_new_with_system(config_json: String) -> Result<NativeNetworkPolicy, PolicyFfiError> {
    let cfg = parse_policy_config(&config_json)?;
    let resolver: Arc<dyn SecureResolver> = Arc::new(SystemSecureResolver::default());
    Ok(NativeNetworkPolicy {
        inner: Arc::new(ParfaitNetworkPolicy::new(cfg, resolver)),
    })
}

#[frb(sync)]
pub fn policy_control_sync(
    policy: &NativeNetworkPolicy,
    request_json: String,
) -> Result<String, PolicyFfiError> {
    let req: PolicyControlRequest =
        serde_json::from_str(&request_json).map_err(|e| PolicyFfiError::invalid(e.to_string()))?;
    let inner = &policy.inner;
    match req {
        PolicyControlRequest::SetMode { mode } => {
            inner.set_mode(parse_mode(&mode)?);
            Ok("null".to_owned())
        }
        PolicyControlRequest::BindInitialIdentity { identity } => {
            let (rev, did_rebind_in_place) = inner.bind_initial_network_identity(&identity);
            encode_json(&serde_json::json!({
                "revisionValue": rev.value,
                "networkIdentity": rev.network_identity,
                "didRebindInPlace": did_rebind_in_place,
            }))
        }
        PolicyControlRequest::AdvanceRevision { network_identity } => {
            let rev = inner.advance_network_revision(network_identity.as_deref());
            encode_json(&serde_json::json!({
                "revisionValue": rev.value,
                "networkIdentity": rev.network_identity,
            }))
        }
        PolicyControlRequest::HasStrictMemory { host, now_ms } => {
            encode_json(&inner.has_strict_route_memory(&host, Some(now_ms)))
        }
        PolicyControlRequest::RememberedRouteKind { host, now_ms } => {
            let out = inner
                .remembered_route_kind(&host, Some(now_ms))
                .map(route_kind_name);
            encode_json(&out)
        }
        PolicyControlRequest::RememberedRoute { host, now_ms } => {
            let out = inner
                .remembered_route(&host, Some(now_ms))
                .map(route_to_json);
            encode_json(&out)
        }
        PolicyControlRequest::RememberedGroupKind {
            purpose,
            host,
            now_ms,
        } => {
            let out = inner
                .remembered_group_route_kind(parse_purpose(&purpose)?, &host, Some(now_ms))
                .map(route_kind_name);
            encode_json(&out)
        }
        PolicyControlRequest::EffectiveRouteSnapshot { now_ms } => {
            let snap: HashMap<String, &str> = inner
                .effective_route_snapshot(Some(now_ms))
                .into_iter()
                .map(|(h, k)| (h, route_kind_name(k)))
                .collect();
            encode_json(&snap)
        }
        PolicyControlRequest::SeedGroupKinds { kinds, now_ms } => {
            let pairs: Vec<(String, String)> = kinds.into_iter().collect();
            inner.seed_persisted_group_kinds(&pairs, Some(now_ms));
            Ok("null".to_owned())
        }
        PolicyControlRequest::RememberRoute {
            host,
            route,
            purpose,
            now_ms,
        } => {
            let core_route = route_from_json(route)?;
            let _ =
                inner.remember_route(&host, &core_route, parse_purpose(&purpose)?, Some(now_ms));
            Ok(encode_side_effects(inner.drain_side_effects()))
        }
        PolicyControlRequest::InvalidateRoute {
            host,
            route,
            purpose,
        } => {
            let core_route = route_from_json(route)?;
            inner.invalidate_route_memory(&host, &core_route, parse_purpose(&purpose)?);
            Ok("null".to_owned())
        }
        PolicyControlRequest::InvalidateGroupPreference {
            purpose,
            kind,
            host,
        } => {
            inner.invalidate_group_preference(
                parse_purpose(&purpose)?,
                parse_route_kind(&kind)?,
                &host,
            );
            Ok("null".to_owned())
        }
        PolicyControlRequest::SeedFastRoute { host, address } => {
            if let Ok(ip) = address.parse::<IpAddr>() {
                inner.seed_fast_route(&host, ip);
            }
            Ok("null".to_owned())
        }
        PolicyControlRequest::RememberProvenOrigins { addresses } => {
            let parsed: Vec<IpAddr> = addresses
                .into_iter()
                .filter_map(|s| s.parse::<IpAddr>().ok())
                .collect();
            inner.remember_proven_origins(parsed);
            Ok("null".to_owned())
        }
        PolicyControlRequest::OriginRoute {
            host,
            preferred_first,
            now_ms,
        } => {
            let first = preferred_first.and_then(|s| s.parse::<IpAddr>().ok());
            encode_json(&route_to_json(inner.origin_route_for(
                &host,
                first,
                Some(now_ms),
            )))
        }
        PolicyControlRequest::ImageRouteFailed {
            host,
            route,
            now_ms,
        } => {
            let core_route = route_from_json(route)?;
            inner.image_route_failed(&host, &core_route, Some(now_ms));
            Ok(encode_side_effects(inner.drain_side_effects()))
        }
        PolicyControlRequest::ImageRouteLoaded { host, route } => {
            let core_route = route_from_json(route)?;
            inner.image_route_loaded(&host, &core_route);
            Ok("null".to_owned())
        }
        PolicyControlRequest::ImageScoresOrder {
            candidates,
            background,
            now_ms,
        } => encode_json(&inner.image_scores_order(&candidates, background, Some(now_ms))),
        PolicyControlRequest::ImageScoresRecord {
            network_identity,
            sample,
            now_ms,
        } => {
            inner.record_image_route_sample(
                &network_identity,
                ImageRouteSample {
                    candidate: sample.candidate,
                    cost: sample.cost,
                    failed: sample.failed,
                    at_ms: sample.at_ms,
                },
                Some(now_ms),
            );
            Ok(encode_side_effects(inner.drain_side_effects()))
        }
        PolicyControlRequest::ImageScoresRelease { candidate } => {
            inner.image_scores_release(&candidate);
            Ok("null".to_owned())
        }
        PolicyControlRequest::ImageScoresNoteRanges {
            network_identity,
            candidate,
            served,
        } => {
            inner.note_image_route_ranges(&network_identity, &candidate, served);
            Ok(encode_side_effects(inner.drain_side_effects()))
        }
        PolicyControlRequest::ImageScoresServesRanges { candidate } => {
            encode_json(&inner.image_scores_serves_ranges(&candidate))
        }
        PolicyControlRequest::ImageScoresSnapshot { now_ms } => {
            let entries: Vec<ScoreEntryJson> = inner
                .current_image_route_scores(Some(now_ms))
                .into_iter()
                .map(|(candidate, s)| ScoreEntryJson {
                    candidate,
                    cost: s.cost,
                    weight: s.weight,
                    failure_share: s.failure_share,
                    at_ms: s.at_ms,
                    serves_ranges: s.serves_ranges,
                })
                .collect();
            encode_json(&entries)
        }
        PolicyControlRequest::ImageScoresSeed { scores, now_ms } => {
            let entries: Vec<(String, ImageRouteScore)> = scores
                .into_iter()
                .map(|s| {
                    (
                        s.candidate,
                        ImageRouteScore {
                            cost: s.cost,
                            weight: s.weight,
                            failure_share: s.failure_share,
                            at_ms: s.at_ms,
                            serves_ranges: s.serves_ranges,
                        },
                    )
                })
                .collect();
            inner.image_scores_seed(&entries, Some(now_ms));
            Ok("null".to_owned())
        }
        PolicyControlRequest::ImageRouteStandings { now_ms } => {
            let standings: Vec<StandingJson> = inner
                .image_route_standings(Some(now_ms))
                .into_iter()
                .map(|s| StandingJson {
                    cloudflare: s.cloudflare,
                    colo: s.colo,
                    cost: s.cost,
                    failure_share: s.failure_share,
                    in_use: s.in_use,
                })
                .collect();
            encode_json(&standings)
        }
        PolicyControlRequest::SetImageCandidateKeys { keys } => {
            inner.set_image_candidate_keys(keys.into_iter().collect());
            Ok("null".to_owned())
        }
        PolicyControlRequest::UpdateDiscovery {
            network_identity,
            fronts,
            colos,
        } => {
            let parsed: Vec<IpAddr> = fronts
                .into_iter()
                .filter_map(|s| s.parse::<IpAddr>().ok())
                .collect();
            inner.update_discovery(&network_identity, parsed, colos);
            Ok("null".to_owned())
        }
        PolicyControlRequest::DiagnosticsRecord {
            host,
            purpose,
            route,
            failure,
            latency_ms,
            capability,
        } => {
            let core_route = route_from_json(route)?;
            inner.record_failure(
                &host,
                parse_purpose(&purpose)?,
                &core_route,
                parse_failure_kind(&failure)?,
                latency_ms.max(0) as u64,
                &capability,
            );
            Ok("null".to_owned())
        }
        PolicyControlRequest::DiagnosticsEvents => {
            let events: Vec<DiagnosticEventJson> = inner
                .diagnostics_events()
                .into_iter()
                .map(diagnostic_to_json)
                .collect();
            encode_json(&events)
        }
        PolicyControlRequest::DiagnosticsClear => {
            inner.diagnostics_clear();
            Ok("null".to_owned())
        }
        PolicyControlRequest::DrainSideEffects => {
            Ok(encode_side_effects(inner.drain_side_effects()))
        }
        PolicyControlRequest::FallbackTiers { purpose, host } => {
            let tiers: Vec<&str> = fallback_tiers_for(parse_purpose(&purpose)?, &host)
                .into_iter()
                .map(route_kind_name)
                .collect();
            encode_json(&tiers)
        }
        PolicyControlRequest::IsRetryEligible {
            can_replay,
            failure,
            route_kind,
        } => encode_json(&is_retry_eligible(
            can_replay,
            parse_failure_kind(&failure)?,
            parse_route_kind(&route_kind)?,
        )),
        PolicyControlRequest::IsPixivImage { purpose, host } => {
            encode_json(&is_pixiv_image(parse_purpose(&purpose)?, &host))
        }
        PolicyControlRequest::ImageCandidateKey { kind, address } => {
            let ip = address.and_then(|s| s.parse::<IpAddr>().ok());
            encode_json(&image_candidate_key(parse_route_kind(&kind)?, ip))
        }
    }
}

#[frb(sync)]
pub fn policy_dispose(policy: &NativeNetworkPolicy) {
    policy.inner.dispose();
}

pub async fn policy_execute_buffered(
    policy: &NativeNetworkPolicy,
    request: PolicyHttpRequestDto,
    cancel_token: &NativeCancelToken,
) -> Result<PolicyBufferedResponseDto, PolicyFfiError> {
    let outcome = policy
        .inner
        .execute_buffered(
            into_policy_request(request),
            Some(cancel_token.inner.clone()),
        )
        .await?;
    Ok(PolicyBufferedResponseDto {
        status_code: outcome.response.status_code,
        headers: outcome
            .response
            .headers
            .into_iter()
            .map(|(name, value)| TransportHeaderDto { name, value })
            .collect(),
        body: outcome.response.body,
        side_effects_json: encode_side_effects(outcome.side_effects),
    })
}

fn parse_content_length_header(headers: &[(String, String)]) -> Option<u64> {
    headers
        .iter()
        .find(|(k, _)| k.eq_ignore_ascii_case("content-length"))
        .and_then(|(_, v)| v.trim().parse::<u64>().ok())
}

fn headers_to_dtos(headers: &[(String, String)]) -> Vec<TransportHeaderDto> {
    headers
        .iter()
        .map(|(name, value)| TransportHeaderDto {
            name: name.clone(),
            value: value.clone(),
        })
        .collect()
}

fn stream_chunk_event(chunk: Vec<u8>) -> PolicyStreamEventDto {
    PolicyStreamEventDto {
        kind: PolicyStreamEventKindDto::Chunk,
        status_code: None,
        headers: None,
        content_length: None,
        resumed: None,
        final_url: None,
        chunk: Some(chunk),
        pinned_route: None,
        sent_candidates: None,
        side_effects_json: None,
        error: None,
    }
}

fn stream_done_event(side_effects: Vec<PolicySideEffect>) -> PolicyStreamEventDto {
    PolicyStreamEventDto {
        kind: PolicyStreamEventKindDto::Done,
        status_code: None,
        headers: None,
        content_length: None,
        resumed: None,
        final_url: None,
        chunk: None,
        pinned_route: None,
        sent_candidates: None,
        side_effects_json: (!side_effects.is_empty()).then(|| encode_side_effects(side_effects)),
        error: None,
    }
}

fn stream_error_event(
    error: PolicyFfiError,
    side_effects: Vec<PolicySideEffect>,
) -> PolicyStreamEventDto {
    PolicyStreamEventDto {
        kind: PolicyStreamEventKindDto::Error,
        status_code: None,
        headers: None,
        content_length: None,
        resumed: None,
        final_url: None,
        chunk: None,
        pinned_route: None,
        sent_candidates: None,
        side_effects_json: (!side_effects.is_empty()).then(|| encode_side_effects(side_effects)),
        error: Some(error),
    }
}

fn map_continued_fetch_error(err: ContinuedFetchError) -> PolicyError {
    match err {
        ContinuedFetchError::Mismatch(msg) => PolicyError::ContinuedFetchMismatch(msg),
        ContinuedFetchError::Cancelled => {
            PolicyError::Transport(NetworkFailureKind::Cancelled, "cancelled".to_owned())
        }
        ContinuedFetchError::Disposed => PolicyError::Disposed,
        ContinuedFetchError::LocalNetworkBlocked(host) => PolicyError::LocalNetworkBlocked(host),
        ContinuedFetchError::Transport(fk, msg) => PolicyError::Transport(fk, msg),
    }
}

pub async fn policy_execute_stream(
    policy: &NativeNetworkPolicy,
    request: PolicyHttpRequestDto,
    cancel_token: &NativeCancelToken,
    sink: StreamSink<PolicyStreamEventDto>,
) {
    let final_url = request.url.clone();
    let mut outcome = match policy
        .inner
        .execute_stream(
            into_policy_request(request),
            Some(cancel_token.inner.clone()),
        )
        .await
    {
        Ok(o) => o,
        Err(err) => {
            let drained = policy.inner.drain_side_effects();
            let _ = sink.add(stream_error_event(err.into(), drained));
            return;
        }
    };

    let head_event = PolicyStreamEventDto {
        kind: PolicyStreamEventKindDto::Head,
        status_code: Some(outcome.stream.head.status_code),
        headers: Some(headers_to_dtos(&outcome.stream.head.headers)),
        content_length: parse_content_length_header(&outcome.stream.head.headers),
        resumed: Some(false),
        final_url: Some(final_url),
        chunk: None,
        pinned_route: outcome.pin.and_then(|p| p.route),
        sent_candidates: outcome.track.map(|t| t.sent.into_iter().collect()),
        side_effects_json: (!outcome.side_effects.is_empty())
            .then(|| encode_side_effects(outcome.side_effects)),
        error: None,
    };
    if sink.add(head_event).is_err() {
        outcome.stream.cancel();
        return;
    }

    loop {
        match outcome.stream.next_chunk().await {
            Ok(Some(chunk)) => {
                if sink.add(stream_chunk_event(chunk)).is_err() {
                    outcome.stream.cancel();
                    return;
                }
            }
            Ok(None) => {
                let drained = policy.inner.drain_side_effects();
                let _ = sink.add(stream_done_event(drained));
                return;
            }
            Err(err) => {
                let drained = policy.inner.drain_side_effects();
                let fk = parfait_net::policy::classify_transport_error(&err);
                let _ = sink.add(stream_error_event(
                    PolicyError::Transport(fk, err.to_string()).into(),
                    drained,
                ));
                return;
            }
        }
    }
}

/// Executes a resumable, range-continued streaming transfer over `policy`.
///
/// Emits a `Head` event upfront with `status_code`, `headers`, `content_length`
/// (`total_bytes` from `Content-Range` on a matched 206, or `Content-Length` on
/// a plain response), `resumed` (`true` iff `resume_offset > 0` and the server
/// returned a matching 206), `pinned_route` (candidate key or route kind), and
/// `final_url`, followed by `Chunk` events and a terminal `Done` or `Error` event.
pub async fn policy_execute_continued_fetch(
    policy: &NativeNetworkPolicy,
    request: PolicyHttpRequestDto,
    resume_offset: u64,
    idle_timeout_ms: Option<u64>,
    cancel_token: &NativeCancelToken,
    sink: StreamSink<PolicyStreamEventDto>,
) {
    let final_url = request.url.clone();
    let cfg = policy.inner.default_continued_fetch_config();
    let idle_override = idle_timeout_ms.map(|ms| Duration::from_millis(ms.max(1)));
    let outcome = match policy
        .inner
        .execute_continued_fetch_from(
            into_policy_request(request),
            resume_offset,
            cfg,
            idle_override,
            Some(cancel_token.inner.clone()),
        )
        .await
    {
        Ok(o) => o,
        Err(err) => {
            let drained = policy.inner.drain_side_effects();
            let _ = sink.add(stream_error_event(err.into(), drained));
            return;
        }
    };

    match outcome {
        PolicyContinuedOutcome::Plain(mut plain) => {
            let pinned_route = plain
                .pin
                .and_then(|p| p.route)
                .or_else(|| image_candidate_key(plain.route.kind, plain.route.address))
                .or_else(|| Some(route_kind_name(plain.route.kind).to_owned()));
            let head_event = PolicyStreamEventDto {
                kind: PolicyStreamEventKindDto::Head,
                status_code: Some(plain.stream.head.status_code),
                headers: Some(headers_to_dtos(&plain.stream.head.headers)),
                content_length: parse_content_length_header(&plain.stream.head.headers),
                resumed: Some(false),
                final_url: Some(final_url),
                chunk: None,
                pinned_route,
                sent_candidates: plain.track.map(|t| t.sent.into_iter().collect()),
                side_effects_json: (!plain.side_effects.is_empty())
                    .then(|| encode_side_effects(plain.side_effects)),
                error: None,
            };
            if sink.add(head_event).is_err() {
                plain.stream.cancel();
                return;
            }
            loop {
                match plain.stream.next_chunk().await {
                    Ok(Some(chunk)) => {
                        if sink.add(stream_chunk_event(chunk)).is_err() {
                            plain.stream.cancel();
                            return;
                        }
                    }
                    Ok(None) => {
                        let drained = policy.inner.drain_side_effects();
                        let _ = sink.add(stream_done_event(drained));
                        return;
                    }
                    Err(err) => {
                        let drained = policy.inner.drain_side_effects();
                        let fk = parfait_net::policy::classify_transport_error(&err);
                        let _ = sink.add(stream_error_event(
                            PolicyError::Transport(fk, err.to_string()).into(),
                            drained,
                        ));
                        return;
                    }
                }
            }
        }
        PolicyContinuedOutcome::Continued {
            head,
            mut stream,
            route,
            side_effects,
        } => {
            let total_bytes = stream.tracker().total_bytes();
            let pinned_route = image_candidate_key(route.kind, route.address)
                .or_else(|| Some(route_kind_name(route.kind).to_owned()));
            let head_event = PolicyStreamEventDto {
                kind: PolicyStreamEventKindDto::Head,
                status_code: Some(head.status_code),
                headers: Some(headers_to_dtos(&head.headers)),
                content_length: Some(total_bytes),
                resumed: Some(resume_offset > 0),
                final_url: Some(final_url),
                chunk: None,
                pinned_route,
                sent_candidates: None,
                side_effects_json: (!side_effects.is_empty())
                    .then(|| encode_side_effects(side_effects)),
                error: None,
            };
            if sink.add(head_event).is_err() {
                drop(stream);
                return;
            }
            loop {
                match stream.next_chunk().await {
                    Ok(Some(chunk)) => {
                        if sink.add(stream_chunk_event(chunk)).is_err() {
                            drop(stream);
                            return;
                        }
                    }
                    Ok(None) => {
                        drop(stream);
                        let drained = policy.inner.drain_side_effects();
                        let _ = sink.add(stream_done_event(drained));
                        return;
                    }
                    Err(err) => {
                        drop(stream);
                        let drained = policy.inner.drain_side_effects();
                        let mapped = map_continued_fetch_error(err);
                        let _ = sink.add(stream_error_event(mapped.into(), drained));
                        return;
                    }
                }
            }
        }
    }
}

/// Executes an isolated single-route diagnostic probe (`direct`, `ech`, `noSni`,
/// or `dohRealSni`) without ladder fallback and without mutating `PolicyState`.
#[allow(clippy::too_many_arguments)]
pub async fn policy_probe_route(
    policy: &NativeNetworkPolicy,
    purpose: PolicyDestinationPurposeDto,
    route_kind: String,
    url: String,
    headers: Vec<TransportHeaderDto>,
    timeout_ms: u64,
    address: Option<String>,
    ech_config: Option<Vec<u8>>,
    cancel_token: &NativeCancelToken,
) -> Result<PolicyProbeResultDto, PolicyFfiError> {
    let parsed_kind = parse_route_kind(&route_kind)?;
    let parsed_address = match address {
        None => None,
        Some(ref s) if s.is_empty() => None,
        Some(s) => Some(
            s.parse::<IpAddr>()
                .map_err(|_| PolicyFfiError::invalid("invalid probe IP address"))?,
        ),
    };
    let outcome = policy
        .inner
        .probe_route(
            PolicyProbeRequest {
                purpose: purpose.into(),
                route_kind: parsed_kind,
                url,
                headers: headers.into_iter().map(|h| (h.name, h.value)).collect(),
                timeout: Duration::from_millis(timeout_ms.max(1)),
                address: parsed_address,
                ech_config,
            },
            Some(cancel_token.inner.clone()),
        )
        .await?;
    Ok(outcome.into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn continued_fetch_mismatch_maps_to_distinct_ffi_error_kind() {
        let ffi_err: PolicyFfiError =
            PolicyError::ContinuedFetchMismatch("asked bytes=512-, got bytes 0-1023/1024".into())
                .into();
        assert_eq!(ffi_err.kind, PolicyErrorKindDto::ContinuedFetchMismatch);
        assert_eq!(ffi_err.failure_kind, None);
        assert!(ffi_err.message.contains("asked bytes=512-"));

        let mapped = map_continued_fetch_error(ContinuedFetchError::Mismatch("shifted".into()));
        let ffi_mapped: PolicyFfiError = mapped.into();
        assert_eq!(ffi_mapped.kind, PolicyErrorKindDto::ContinuedFetchMismatch);
    }

    #[test]
    fn probe_outcome_and_content_length_convert_cleanly() {
        let outcome = PolicyProbeOutcome {
            status_code: Some(421),
            elapsed_ms: 42,
            resolved_ip: Some("210.140.139.133".parse().unwrap()),
            dns_source: DnsSource::Doh,
            ech_used: false,
            failure_kind: None,
            error_message: None,
        };
        let dto: PolicyProbeResultDto = outcome.into();
        assert_eq!(dto.status_code, Some(421));
        assert_eq!(dto.elapsed_ms, 42);
        assert_eq!(dto.resolved_ip.as_deref(), Some("210.140.139.133"));
        assert_eq!(dto.dns_source, PolicyDnsSourceDto::Doh);
        assert!(!dto.ech_used);
        assert_eq!(dto.failure_kind, None);

        let headers = vec![
            ("Content-Type".to_owned(), "application/zip".to_owned()),
            ("Content-Length".to_owned(), " 1048576 ".to_owned()),
        ];
        assert_eq!(parse_content_length_header(&headers), Some(1_048_576));
    }
}
