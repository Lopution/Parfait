//! FRB FFI surface for `parfait-net::{resolver,policy}` (`NET-01`..`NET-21`).
//!
//! Uses plain structs + unit enums (zero Freezed codegen) and opaque Rust
//! handles for `NativeDohResolver`, `NativeNetworkPolicy`, and
//! `NativeContinuedFetchTracker`.

use std::collections::{BTreeSet, HashMap};
use std::fmt;
use std::net::IpAddr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use flutter_rust_bridge::frb;
use parfait_core::net::destination::{
    NetworkFailureKind, NetworkMode, NetworkRouteKind, PixivDestinationPurpose,
};
use parfait_core::net::scores::{ImageRouteSample, ImageRouteScore};
use parfait_net::policy::{
    fallback_tiers_for, image_candidate_key, is_pixiv_image, is_retry_eligible, route_kind_name,
    ChunkProgress, ContinuationResponseDecision, ContinuedFetchConfig, ContinuedFetchError,
    ContinuedFetchTracker, EofOutcome, ImageRoutePin, ImageRouteStanding, ImageRouteTrack,
    NetworkDiagnosticEvent, NetworkIpFamily, NetworkRoute, NextContinuationPlan,
    ParfaitNetworkPolicy, PolicyConfig, PolicyContinuedOutcome, PolicyError, PolicyHttpRequest,
    PolicySideEffect,
};
use parfait_net::resolver::{
    default_doh_endpoints, default_doh_host_overrides, default_ech_doh_endpoints, DnsSource,
    DohResolver, DohResolverConfig, EchConfigResult, NetworkRevision, ResolvedHost, ResolverError,
    SecureResolver, SystemSecureResolver,
};

use super::net::{ImageRouteSampleDto, ImageRouteScoreEntryDto};
use super::transport::{NativeCancelToken, TransportDnsOverrideDto, TransportHeaderDto};
use crate::frb_generated::StreamSink;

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

impl From<PixivDestinationPurpose> for PolicyDestinationPurposeDto {
    fn from(v: PixivDestinationPurpose) -> Self {
        match v {
            PixivDestinationPurpose::AppApi => Self::AppApi,
            PixivDestinationPurpose::OAuth => Self::OAuth,
            PixivDestinationPurpose::AccountsWeb => Self::AccountsWeb,
            PixivDestinationPurpose::PixivWeb => Self::PixivWeb,
            PixivDestinationPurpose::Image => Self::Image,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PolicyNetworkModeDto {
    Automatic,
    CompatPrefer,
    DirectOnly,
}

impl From<PolicyNetworkModeDto> for NetworkMode {
    fn from(v: PolicyNetworkModeDto) -> Self {
        match v {
            PolicyNetworkModeDto::Automatic => Self::Automatic,
            PolicyNetworkModeDto::CompatPrefer => Self::CompatPrefer,
            PolicyNetworkModeDto::DirectOnly => Self::DirectOnly,
        }
    }
}

impl From<NetworkMode> for PolicyNetworkModeDto {
    fn from(v: NetworkMode) -> Self {
        match v {
            NetworkMode::Automatic => Self::Automatic,
            NetworkMode::CompatPrefer => Self::CompatPrefer,
            NetworkMode::DirectOnly => Self::DirectOnly,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PolicyRouteKindDto {
    Direct,
    Ech,
    DohRealSni,
    NoSni,
    BootstrapNoSni,
}

impl From<PolicyRouteKindDto> for NetworkRouteKind {
    fn from(v: PolicyRouteKindDto) -> Self {
        match v {
            PolicyRouteKindDto::Direct => Self::Direct,
            PolicyRouteKindDto::Ech => Self::Ech,
            PolicyRouteKindDto::DohRealSni => Self::DohRealSni,
            PolicyRouteKindDto::NoSni => Self::NoSni,
            PolicyRouteKindDto::BootstrapNoSni => Self::BootstrapNoSni,
        }
    }
}

impl From<NetworkRouteKind> for PolicyRouteKindDto {
    fn from(v: NetworkRouteKind) -> Self {
        match v {
            NetworkRouteKind::Direct => Self::Direct,
            NetworkRouteKind::Ech => Self::Ech,
            NetworkRouteKind::DohRealSni => Self::DohRealSni,
            NetworkRouteKind::NoSni => Self::NoSni,
            NetworkRouteKind::BootstrapNoSni => Self::BootstrapNoSni,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PolicyDnsSourceDto {
    None,
    System,
    Doh,
}

impl From<PolicyDnsSourceDto> for DnsSource {
    fn from(v: PolicyDnsSourceDto) -> Self {
        match v {
            PolicyDnsSourceDto::None => Self::None,
            PolicyDnsSourceDto::System => Self::System,
            PolicyDnsSourceDto::Doh => Self::Doh,
        }
    }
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
pub enum PolicyIpFamilyDto {
    Ipv4,
    Ipv6,
    Unknown,
}

impl From<NetworkIpFamily> for PolicyIpFamilyDto {
    fn from(v: NetworkIpFamily) -> Self {
        match v {
            NetworkIpFamily::Ipv4 => Self::Ipv4,
            NetworkIpFamily::Ipv6 => Self::Ipv6,
            NetworkIpFamily::Unknown => Self::Unknown,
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

impl From<PolicyFailureKindDto> for NetworkFailureKind {
    fn from(v: PolicyFailureKindDto) -> Self {
        match v {
            PolicyFailureKindDto::Dns => Self::Dns,
            PolicyFailureKindDto::Connect => Self::Connect,
            PolicyFailureKindDto::Timeout => Self::Timeout,
            PolicyFailureKindDto::Reset => Self::Reset,
            PolicyFailureKindDto::TlsHandshake => Self::TlsHandshake,
            PolicyFailureKindDto::CertificateMismatch => Self::CertificateMismatch,
            PolicyFailureKindDto::Cancelled => Self::Cancelled,
            PolicyFailureKindDto::Http => Self::Http,
            PolicyFailureKindDto::Auth => Self::Auth,
            PolicyFailureKindDto::RateLimit => Self::RateLimit,
            PolicyFailureKindDto::Parse => Self::Parse,
            PolicyFailureKindDto::Redirect => Self::Redirect,
            PolicyFailureKindDto::Unknown => Self::Unknown,
        }
    }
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
    InvalidName,
    InvalidEndpoint,
    Cancelled,
    Timeout,
    Resolution,
    Mismatch,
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

impl fmt::Display for PolicyFfiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for PolicyFfiError {}

impl From<ResolverError> for PolicyFfiError {
    fn from(err: ResolverError) -> Self {
        let message = err.to_string();
        match err {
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
            ResolverError::Disposed => Self {
                kind: PolicyErrorKindDto::Disposed,
                failure_kind: None,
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
            PolicyError::InvalidRoute(_) => Self {
                kind: PolicyErrorKindDto::InvalidRoute,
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

impl From<ContinuedFetchError> for PolicyFfiError {
    fn from(err: ContinuedFetchError) -> Self {
        let message = err.to_string();
        match err {
            ContinuedFetchError::Mismatch(_) => Self {
                kind: PolicyErrorKindDto::Mismatch,
                failure_kind: None,
                status_code: None,
                host: None,
                message,
            },
            ContinuedFetchError::Cancelled => Self {
                kind: PolicyErrorKindDto::Cancelled,
                failure_kind: Some(PolicyFailureKindDto::Cancelled),
                status_code: None,
                host: None,
                message,
            },
            ContinuedFetchError::Transport(fk, _) => Self {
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
pub struct NetworkRevisionDto {
    pub value: i64,
    pub network_identity: String,
}

impl From<NetworkRevisionDto> for NetworkRevision {
    fn from(v: NetworkRevisionDto) -> Self {
        Self {
            value: v.value,
            network_identity: v.network_identity,
        }
    }
}

impl From<NetworkRevision> for NetworkRevisionDto {
    fn from(v: NetworkRevision) -> Self {
        Self {
            value: v.value,
            network_identity: v.network_identity,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ResolvedHostDto {
    pub host: String,
    pub addresses: Vec<String>,
    pub dns_source: PolicyDnsSourceDto,
    pub revision: NetworkRevisionDto,
    pub ttl_ms: i64,
}

impl From<ResolvedHost> for ResolvedHostDto {
    fn from(v: ResolvedHost) -> Self {
        Self {
            host: v.host,
            addresses: v.addresses.into_iter().map(|ip| ip.to_string()).collect(),
            dns_source: v.dns_source.into(),
            revision: v.revision.into(),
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

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DohResolverConfigDto {
    pub endpoint_urls: Vec<String>,
    pub ech_endpoint_urls: Vec<String>,
    pub host_overrides: Vec<TransportDnsOverrideDto>,
    pub blocked_hosts: Vec<String>,
    pub max_response_bytes: u32,
    pub min_ttl_ms: i64,
    pub max_ttl_ms: i64,
    pub request_timeout_ms: i64,
    pub max_addresses: u32,
    pub endpoint_failure_window_ms: i64,
}

#[derive(Clone, PartialEq, Eq)]
pub struct NetworkRouteDto {
    pub kind: PolicyRouteKindDto,
    pub revision: NetworkRevisionDto,
    pub address: Option<String>,
    pub dns_source: PolicyDnsSourceDto,
    pub ttl_ms: Option<i64>,
    pub ech_config: Option<Vec<u8>>,
}

impl fmt::Debug for NetworkRouteDto {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("NetworkRouteDto")
            .field("kind", &self.kind)
            .field("revision", &self.revision)
            .field("dns_source", &self.dns_source)
            .field("has_address", &self.address.is_some())
            .field("has_ech", &self.ech_config.is_some())
            .finish()
    }
}

impl TryFrom<NetworkRouteDto> for NetworkRoute {
    type Error = PolicyFfiError;

    fn try_from(v: NetworkRouteDto) -> Result<Self, Self::Error> {
        let address = match v.address {
            None => None,
            Some(ref s) if s.is_empty() => None,
            Some(s) => Some(s.parse::<IpAddr>().map_err(|_| PolicyFfiError {
                kind: PolicyErrorKindDto::InvalidRoute,
                failure_kind: None,
                status_code: None,
                host: None,
                message: "invalid route IP address".to_owned(),
            })?),
        };
        Ok(Self {
            kind: v.kind.into(),
            revision: v.revision.into(),
            address,
            dns_source: v.dns_source.into(),
            ttl_ms: v.ttl_ms,
            ech_config: v.ech_config,
        })
    }
}

impl From<NetworkRoute> for NetworkRouteDto {
    fn from(v: NetworkRoute) -> Self {
        Self {
            kind: v.kind.into(),
            revision: v.revision.into(),
            address: v.address.map(|ip| ip.to_string()),
            dns_source: v.dns_source.into(),
            ttl_ms: v.ttl_ms,
            ech_config: v.ech_config,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PolicyConfigDto {
    pub extra_image_hosts: Vec<String>,
    pub mode: PolicyNetworkModeDto,
    pub revision: NetworkRevisionDto,
    pub ech_front_host: String,
    pub bootstrap_no_sni_enabled: bool,
    pub local_network_blocked_hosts: Vec<String>,
    pub max_diagnostic_events: u32,
    pub image_headers_timeout_ms: i64,
    pub image_idle_timeout_ms: i64,
    pub image_headers_stall_ms: i64,
    pub image_body_stall_ms: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PolicyBindResultDto {
    pub revision: NetworkRevisionDto,
    pub did_rebind_in_place: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PolicyEffectiveRouteEntryDto {
    pub host: String,
    pub kind: PolicyRouteKindDto,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PolicyGroupKindEntryDto {
    pub group: String,
    pub kind: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PolicyFrontColoDto {
    pub address: String,
    pub colo: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct PolicyImageStandingDto {
    pub cloudflare: Option<u32>,
    pub colo: Option<String>,
    pub cost: f64,
    pub failure_share: f64,
    pub in_use: bool,
}

impl From<ImageRouteStanding> for PolicyImageStandingDto {
    fn from(v: ImageRouteStanding) -> Self {
        Self {
            cloudflare: v.cloudflare,
            colo: v.colo,
            cost: v.cost,
            failure_share: v.failure_share,
            in_use: v.in_use,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PolicyDiagnosticEventDto {
    pub host: String,
    pub purpose: PolicyDestinationPurposeDto,
    pub route: PolicyRouteKindDto,
    pub ip_family: PolicyIpFamilyDto,
    pub dns_source: PolicyDnsSourceDto,
    pub failure: PolicyFailureKindDto,
    pub latency_ms: i64,
    pub revision: NetworkRevisionDto,
    pub capability: String,
}

impl From<NetworkDiagnosticEvent> for PolicyDiagnosticEventDto {
    fn from(v: NetworkDiagnosticEvent) -> Self {
        Self {
            host: v.host,
            purpose: v.purpose.into(),
            route: v.route.into(),
            ip_family: v.ip_family.into(),
            dns_source: v.dns_source.into(),
            failure: v.failure.into(),
            latency_ms: v.latency_ms.min(i64::MAX as u64) as i64,
            revision: v.revision.into(),
            capability: v.capability,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PolicySideEffectKindDto {
    LearnedFastRoute,
    LearnedGroupKind,
    ImageSample,
    ImageRangeNote,
    ImageHostExhausted,
}

#[derive(Debug, Clone, PartialEq)]
pub struct PolicySideEffectDto {
    pub kind: PolicySideEffectKindDto,
    pub host: Option<String>,
    pub address: Option<String>,
    pub network_identity: Option<String>,
    pub group: Option<String>,
    pub route_kind: Option<String>,
    pub sample: Option<ImageRouteSampleDto>,
    pub candidate: Option<String>,
    pub served: Option<bool>,
}

impl From<PolicySideEffect> for PolicySideEffectDto {
    fn from(v: PolicySideEffect) -> Self {
        match v {
            PolicySideEffect::LearnedFastRoute { host, address } => Self {
                kind: PolicySideEffectKindDto::LearnedFastRoute,
                host: Some(host),
                address: Some(address.to_string()),
                network_identity: None,
                group: None,
                route_kind: None,
                sample: None,
                candidate: None,
                served: None,
            },
            PolicySideEffect::LearnedGroupKind {
                network_identity,
                group,
                kind,
            } => Self {
                kind: PolicySideEffectKindDto::LearnedGroupKind,
                host: None,
                address: None,
                network_identity: Some(network_identity),
                group: Some(group.as_str().to_owned()),
                route_kind: Some(route_kind_name(kind).to_owned()),
                sample: None,
                candidate: None,
                served: None,
            },
            PolicySideEffect::ImageSample {
                network_identity,
                sample,
            } => Self {
                kind: PolicySideEffectKindDto::ImageSample,
                host: None,
                address: None,
                network_identity: Some(network_identity),
                group: None,
                route_kind: None,
                sample: Some(ImageRouteSampleDto {
                    candidate: sample.candidate,
                    cost: sample.cost,
                    failed: sample.failed,
                    at_ms: sample.at_ms,
                }),
                candidate: None,
                served: None,
            },
            PolicySideEffect::ImageRangeNote {
                network_identity,
                candidate,
                served,
            } => Self {
                kind: PolicySideEffectKindDto::ImageRangeNote,
                host: None,
                address: None,
                network_identity: Some(network_identity),
                group: None,
                route_kind: None,
                sample: None,
                candidate: Some(candidate),
                served: Some(served),
            },
            PolicySideEffect::ImageHostExhausted { host } => Self {
                kind: PolicySideEffectKindDto::ImageHostExhausted,
                host: Some(host),
                address: None,
                network_identity: None,
                group: None,
                route_kind: None,
                sample: None,
                candidate: None,
                served: None,
            },
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PolicyRoutePinDto {
    pub resuming: bool,
    pub away: Option<String>,
    pub route: Option<String>,
}

#[derive(Clone, PartialEq, Eq)]
pub struct PolicyHttpRequestDto {
    pub purpose: PolicyDestinationPurposeDto,
    pub method: String,
    pub url: String,
    pub headers: Vec<TransportHeaderDto>,
    pub body: Vec<u8>,
    pub background: bool,
    pub pin: Option<PolicyRoutePinDto>,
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

#[derive(Clone, PartialEq)]
pub struct PolicyBufferedResponseDto {
    pub status_code: u16,
    pub headers: Vec<TransportHeaderDto>,
    pub body: Vec<u8>,
    pub route: NetworkRouteDto,
    pub side_effects: Vec<PolicySideEffectDto>,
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

#[derive(Clone, PartialEq)]
pub struct PolicyStreamEventDto {
    pub kind: PolicyStreamEventKindDto,
    pub status_code: Option<u16>,
    pub headers: Option<Vec<TransportHeaderDto>>,
    pub chunk: Option<Vec<u8>>,
    pub pinned_route: Option<String>,
    pub sent_candidates: Option<Vec<String>>,
    pub side_effects: Option<Vec<PolicySideEffectDto>>,
    pub error: Option<PolicyFfiError>,
}

impl fmt::Debug for PolicyStreamEventDto {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PolicyStreamEventDto")
            .field("kind", &self.kind)
            .field("status_code", &self.status_code)
            .field("chunk_len", &self.chunk.as_ref().map(Vec::len))
            .finish()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ContinuedChunkDecisionDto {
    Continue,
    Mismatch,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ContinuedChunkResultDto {
    pub decision: ContinuedChunkDecisionDto,
    pub message: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ContinuedResponseDecisionKindDto {
    Accept,
    RetryElsewhere,
    Mismatch,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ContinuedResponseDecisionDto {
    pub kind: ContinuedResponseDecisionKindDto,
    pub message: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ContinuedPlanDto {
    pub exhausted: bool,
    pub start_byte: i64,
    pub if_range: Option<String>,
    pub elsewhere: bool,
}

#[frb(opaque)]
pub struct NativeDohResolver {
    pub(crate) inner: Arc<DohResolver>,
}

#[frb(opaque)]
pub struct NativeNetworkPolicy {
    inner: Arc<ParfaitNetworkPolicy>,
}

#[frb(opaque)]
pub struct NativeContinuedFetchTracker {
    inner: Mutex<ContinuedFetchTracker>,
}

fn parse_overrides(
    list: Vec<TransportDnsOverrideDto>,
) -> Result<HashMap<String, Vec<IpAddr>>, PolicyFfiError> {
    let mut map = HashMap::with_capacity(list.len());
    for entry in list {
        let mut addrs = Vec::with_capacity(entry.addresses.len());
        for raw in entry.addresses {
            let ip = raw.parse::<IpAddr>().map_err(|_| PolicyFfiError {
                kind: PolicyErrorKindDto::InvalidEndpoint,
                failure_kind: Some(PolicyFailureKindDto::Dns),
                status_code: None,
                host: None,
                message: "invalid override IP address".to_owned(),
            })?;
            addrs.push(ip);
        }
        map.insert(entry.host, addrs);
    }
    Ok(map)
}

fn into_policy_request(req: PolicyHttpRequestDto) -> PolicyHttpRequest {
    let pin = req.pin.map(|p| ImageRoutePin {
        resuming: p.resuming,
        away: p.away,
        route: p.route,
    });
    let track = (!req.avoid_candidates.is_empty()).then(|| ImageRouteTrack {
        avoid: req.avoid_candidates.into_iter().collect(),
        sent: BTreeSet::new(),
    });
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

// ---------------------------------------------------------------------------
// Resolver FFI
// ---------------------------------------------------------------------------

#[frb(sync)]
pub fn policy_doh_resolver_new(
    config: DohResolverConfigDto,
) -> Result<NativeDohResolver, PolicyFfiError> {
    let host_overrides = if config.host_overrides.is_empty() {
        default_doh_host_overrides()
    } else {
        parse_overrides(config.host_overrides)?
    };
    let endpoint_urls = if config.endpoint_urls.is_empty() {
        default_doh_endpoints()
    } else {
        config.endpoint_urls
    };
    let ech_endpoint_urls = if config.ech_endpoint_urls.is_empty() {
        default_ech_doh_endpoints()
    } else {
        config.ech_endpoint_urls
    };
    let cfg = DohResolverConfig {
        endpoint_urls,
        ech_endpoint_urls,
        host_overrides,
        blocked_hosts: config.blocked_hosts.into_iter().collect(),
        max_response_bytes: config.max_response_bytes as usize,
        min_ttl: Duration::from_millis(config.min_ttl_ms.max(0) as u64),
        max_ttl: Duration::from_millis(config.max_ttl_ms.max(0) as u64),
        request_timeout: Duration::from_millis(config.request_timeout_ms.max(1) as u64),
        max_addresses: config.max_addresses.max(1) as usize,
        endpoint_failure_window: Duration::from_millis(
            config.endpoint_failure_window_ms.max(0) as u64
        ),
    };
    let resolver = DohResolver::new(cfg)?;
    Ok(NativeDohResolver {
        inner: Arc::new(resolver),
    })
}

pub async fn policy_doh_resolve(
    resolver: &NativeDohResolver,
    host: String,
    revision: NetworkRevisionDto,
    cancel_token: &NativeCancelToken,
) -> Result<ResolvedHostDto, PolicyFfiError> {
    let res = resolver
        .inner
        .resolve(host, revision.into(), Some(cancel_token.inner.clone()))
        .await?;
    Ok(res.into())
}

pub async fn policy_doh_lookup_ech(
    resolver: &NativeDohResolver,
    front_host: String,
    revision: NetworkRevisionDto,
    cancel_token: &NativeCancelToken,
) -> Result<EchConfigResultDto, PolicyFfiError> {
    let res = resolver
        .inner
        .lookup_ech_config(
            front_host,
            revision.into(),
            Some(cancel_token.inner.clone()),
        )
        .await?;
    Ok(res.into())
}

#[frb(sync)]
pub fn policy_doh_cached_ech(
    resolver: &NativeDohResolver,
    front_host: String,
    revision: NetworkRevisionDto,
) -> Option<EchConfigResultDto> {
    let rev: NetworkRevision = revision.into();
    resolver
        .inner
        .cached_ech_config(&front_host, &rev)
        .map(Into::into)
}

#[frb(sync)]
pub fn policy_doh_seed_ech(
    resolver: &NativeDohResolver,
    front_host: String,
    revision: NetworkRevisionDto,
    result: EchConfigResultDto,
) {
    let rev: NetworkRevision = revision.into();
    let front_addresses = result
        .front_addresses
        .into_iter()
        .filter_map(|s| s.parse::<IpAddr>().ok())
        .collect();
    resolver.inner.seed_ech_config(
        &front_host,
        &rev,
        EchConfigResult {
            ech_config: result.ech_config,
            ttl: Duration::from_millis(result.ttl_ms.max(0) as u64),
            front_addresses,
        },
    );
}

#[frb(sync)]
pub fn policy_doh_rebind_initial_identity(resolver: &NativeDohResolver, identity: String) {
    resolver.inner.rebind_initial_identity(&identity);
}

#[frb(sync)]
pub fn policy_doh_dispose(resolver: &NativeDohResolver) {
    resolver.inner.dispose();
}

pub async fn policy_system_resolve(
    host: String,
    revision: NetworkRevisionDto,
    timeout_ms: i64,
    cancel_token: &NativeCancelToken,
) -> Result<ResolvedHostDto, PolicyFfiError> {
    let resolver = SystemSecureResolver::new(Duration::from_millis(timeout_ms.max(1) as u64));
    let res = resolver
        .resolve(host, revision.into(), Some(cancel_token.inner.clone()))
        .await?;
    Ok(res.into())
}

// ---------------------------------------------------------------------------
// Policy FFI
// ---------------------------------------------------------------------------

fn make_policy_config(config: PolicyConfigDto) -> PolicyConfig {
    PolicyConfig {
        extra_image_hosts: config.extra_image_hosts.into_iter().collect(),
        mode: config.mode.into(),
        revision: config.revision.into(),
        ech_front_host: config.ech_front_host,
        bootstrap_no_sni_enabled: config.bootstrap_no_sni_enabled,
        local_network_blocked_hosts: config.local_network_blocked_hosts.into_iter().collect(),
        max_diagnostic_events: config.max_diagnostic_events.max(1) as usize,
        image_headers_timeout: Duration::from_millis(config.image_headers_timeout_ms.max(1) as u64),
        image_idle_timeout: Duration::from_millis(config.image_idle_timeout_ms.max(1) as u64),
        image_headers_stall: Duration::from_millis(config.image_headers_stall_ms.max(1) as u64),
        image_body_stall: Duration::from_millis(config.image_body_stall_ms.max(1) as u64),
    }
}

#[frb(sync)]
pub fn policy_new_with_doh(
    config: PolicyConfigDto,
    doh_resolver: &NativeDohResolver,
) -> NativeNetworkPolicy {
    let resolver: Arc<dyn SecureResolver> =
        Arc::clone(&doh_resolver.inner) as Arc<dyn SecureResolver>;
    NativeNetworkPolicy {
        inner: Arc::new(ParfaitNetworkPolicy::new(
            make_policy_config(config),
            resolver,
        )),
    }
}

#[frb(sync)]
pub fn policy_new_with_system(config: PolicyConfigDto) -> NativeNetworkPolicy {
    let resolver: Arc<dyn SecureResolver> = Arc::new(SystemSecureResolver::default());
    NativeNetworkPolicy {
        inner: Arc::new(ParfaitNetworkPolicy::new(
            make_policy_config(config),
            resolver,
        )),
    }
}

#[frb(sync)]
pub fn policy_mode(policy: &NativeNetworkPolicy) -> PolicyNetworkModeDto {
    policy.inner.mode().into()
}

#[frb(sync)]
pub fn policy_set_mode(policy: &NativeNetworkPolicy, mode: PolicyNetworkModeDto) {
    policy.inner.set_mode(mode.into());
}

#[frb(sync)]
pub fn policy_revision(policy: &NativeNetworkPolicy) -> NetworkRevisionDto {
    policy.inner.revision().into()
}

#[frb(sync)]
pub fn policy_bind_initial_identity(
    policy: &NativeNetworkPolicy,
    identity: String,
) -> PolicyBindResultDto {
    let (revision, did_rebind_in_place) = policy.inner.bind_initial_network_identity(&identity);
    PolicyBindResultDto {
        revision: revision.into(),
        did_rebind_in_place,
    }
}

#[frb(sync)]
pub fn policy_advance_revision(
    policy: &NativeNetworkPolicy,
    network_identity: Option<String>,
) -> NetworkRevisionDto {
    policy
        .inner
        .advance_network_revision(network_identity.as_deref())
        .into()
}

#[frb(sync)]
pub fn policy_dispose(policy: &NativeNetworkPolicy) {
    policy.inner.dispose();
}

#[frb(sync)]
pub fn policy_has_strict_memory(policy: &NativeNetworkPolicy, host: String, now_ms: i64) -> bool {
    policy.inner.has_strict_route_memory(&host, Some(now_ms))
}

#[frb(sync)]
pub fn policy_remembered_route_kind(
    policy: &NativeNetworkPolicy,
    host: String,
    now_ms: i64,
) -> Option<PolicyRouteKindDto> {
    policy
        .inner
        .remembered_route_kind(&host, Some(now_ms))
        .map(Into::into)
}

#[frb(sync)]
pub fn policy_remembered_route(
    policy: &NativeNetworkPolicy,
    host: String,
    now_ms: i64,
) -> Option<NetworkRouteDto> {
    policy
        .inner
        .remembered_route(&host, Some(now_ms))
        .map(Into::into)
}

#[frb(sync)]
pub fn policy_remembered_group_kind(
    policy: &NativeNetworkPolicy,
    purpose: PolicyDestinationPurposeDto,
    host: String,
    now_ms: i64,
) -> Option<PolicyRouteKindDto> {
    policy
        .inner
        .remembered_group_route_kind(purpose.into(), &host, Some(now_ms))
        .map(Into::into)
}

#[frb(sync)]
pub fn policy_effective_route_snapshot(
    policy: &NativeNetworkPolicy,
    now_ms: i64,
) -> Vec<PolicyEffectiveRouteEntryDto> {
    policy
        .inner
        .effective_route_snapshot(Some(now_ms))
        .into_iter()
        .map(|(host, kind)| PolicyEffectiveRouteEntryDto {
            host,
            kind: kind.into(),
        })
        .collect()
}

#[frb(sync)]
pub fn policy_seed_group_kinds(
    policy: &NativeNetworkPolicy,
    kinds: Vec<PolicyGroupKindEntryDto>,
    now_ms: i64,
) {
    let pairs: Vec<(String, String)> = kinds.into_iter().map(|e| (e.group, e.kind)).collect();
    policy
        .inner
        .seed_persisted_group_kinds(&pairs, Some(now_ms));
}

#[frb(sync)]
pub fn policy_remember_route(
    policy: &NativeNetworkPolicy,
    host: String,
    route: NetworkRouteDto,
    purpose: PolicyDestinationPurposeDto,
    now_ms: i64,
) -> Result<Option<PolicySideEffectDto>, PolicyFfiError> {
    let core_route: NetworkRoute = route.try_into()?;
    Ok(policy
        .inner
        .remember_route(&host, &core_route, purpose.into(), Some(now_ms))
        .map(Into::into))
}

#[frb(sync)]
pub fn policy_invalidate_route(
    policy: &NativeNetworkPolicy,
    host: String,
    route: NetworkRouteDto,
    purpose: PolicyDestinationPurposeDto,
) -> Result<(), PolicyFfiError> {
    let core_route: NetworkRoute = route.try_into()?;
    policy
        .inner
        .invalidate_route_memory(&host, &core_route, purpose.into());
    Ok(())
}

#[frb(sync)]
pub fn policy_invalidate_group_preference(
    policy: &NativeNetworkPolicy,
    purpose: PolicyDestinationPurposeDto,
    kind: PolicyRouteKindDto,
    host: String,
) {
    policy
        .inner
        .invalidate_group_preference(purpose.into(), kind.into(), &host);
}

#[frb(sync)]
pub fn policy_seed_fast_route(policy: &NativeNetworkPolicy, host: String, address: String) {
    if let Ok(ip) = address.parse::<IpAddr>() {
        policy.inner.seed_fast_route(&host, ip);
    }
}

#[frb(sync)]
pub fn policy_remember_proven_origins(policy: &NativeNetworkPolicy, addresses: Vec<String>) {
    let parsed: Vec<IpAddr> = addresses
        .into_iter()
        .filter_map(|s| s.parse::<IpAddr>().ok())
        .collect();
    policy.inner.remember_proven_origins(parsed);
}

#[frb(sync)]
pub fn policy_origin_route(
    policy: &NativeNetworkPolicy,
    host: String,
    preferred_first: Option<String>,
    now_ms: i64,
) -> NetworkRouteDto {
    let first = preferred_first.and_then(|s| s.parse::<IpAddr>().ok());
    policy
        .inner
        .origin_route_for(&host, first, Some(now_ms))
        .into()
}

#[frb(sync)]
pub fn policy_image_route_failed(
    policy: &NativeNetworkPolicy,
    host: String,
    route: NetworkRouteDto,
    now_ms: i64,
) -> Result<(), PolicyFfiError> {
    let core_route: NetworkRoute = route.try_into()?;
    policy
        .inner
        .image_route_failed(&host, &core_route, Some(now_ms));
    Ok(())
}

#[frb(sync)]
pub fn policy_image_route_loaded(
    policy: &NativeNetworkPolicy,
    host: String,
    route: NetworkRouteDto,
) -> Result<(), PolicyFfiError> {
    let core_route: NetworkRoute = route.try_into()?;
    policy.inner.image_route_loaded(&host, &core_route);
    Ok(())
}

#[frb(sync)]
pub fn policy_image_scores_order(
    policy: &NativeNetworkPolicy,
    candidates: Vec<String>,
    background: bool,
    now_ms: i64,
) -> Vec<String> {
    policy
        .inner
        .image_scores_order(&candidates, background, Some(now_ms))
}

#[frb(sync)]
pub fn policy_image_scores_record(
    policy: &NativeNetworkPolicy,
    network_identity: String,
    sample: ImageRouteSampleDto,
    now_ms: i64,
) {
    policy.inner.record_image_route_sample(
        &network_identity,
        ImageRouteSample {
            candidate: sample.candidate,
            cost: sample.cost,
            failed: sample.failed,
            at_ms: sample.at_ms,
        },
        Some(now_ms),
    );
}

#[frb(sync)]
pub fn policy_image_scores_release(policy: &NativeNetworkPolicy, candidate: String) {
    policy.inner.image_scores_release(&candidate);
}

#[frb(sync)]
pub fn policy_image_scores_note_ranges(
    policy: &NativeNetworkPolicy,
    network_identity: String,
    candidate: String,
    served: bool,
) {
    policy
        .inner
        .note_image_route_ranges(&network_identity, &candidate, served);
}

#[frb(sync)]
pub fn policy_image_scores_serves_ranges(policy: &NativeNetworkPolicy, candidate: String) -> bool {
    policy.inner.image_scores_serves_ranges(&candidate)
}

#[frb(sync)]
pub fn policy_image_scores_snapshot(
    policy: &NativeNetworkPolicy,
    now_ms: i64,
) -> Vec<ImageRouteScoreEntryDto> {
    policy
        .inner
        .current_image_route_scores(Some(now_ms))
        .into_iter()
        .map(|(candidate, s)| ImageRouteScoreEntryDto {
            candidate,
            cost: s.cost,
            weight: s.weight,
            failure_share: s.failure_share,
            at_ms: s.at_ms,
            serves_ranges: s.serves_ranges,
        })
        .collect()
}

#[frb(sync)]
pub fn policy_image_scores_seed(
    policy: &NativeNetworkPolicy,
    scores: Vec<ImageRouteScoreEntryDto>,
    now_ms: i64,
) {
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
    policy.inner.image_scores_seed(&entries, Some(now_ms));
}

#[frb(sync)]
pub fn policy_image_route_standings(
    policy: &NativeNetworkPolicy,
    now_ms: i64,
) -> Vec<PolicyImageStandingDto> {
    policy
        .inner
        .image_route_standings(Some(now_ms))
        .into_iter()
        .map(Into::into)
        .collect()
}

#[frb(sync)]
pub fn policy_set_image_candidate_keys(policy: &NativeNetworkPolicy, keys: Vec<String>) {
    policy
        .inner
        .set_image_candidate_keys(keys.into_iter().collect());
}

#[frb(sync)]
pub fn policy_update_discovery(
    policy: &NativeNetworkPolicy,
    network_identity: String,
    fronts: Vec<String>,
    colos: Vec<PolicyFrontColoDto>,
) {
    let parsed_fronts: Vec<IpAddr> = fronts
        .into_iter()
        .filter_map(|s| s.parse::<IpAddr>().ok())
        .collect();
    let colo_map: HashMap<String, String> =
        colos.into_iter().map(|c| (c.address, c.colo)).collect();
    policy
        .inner
        .update_discovery(&network_identity, parsed_fronts, colo_map);
}

#[frb(sync)]
pub fn policy_diagnostics_record(
    policy: &NativeNetworkPolicy,
    host: String,
    purpose: PolicyDestinationPurposeDto,
    route: NetworkRouteDto,
    failure: PolicyFailureKindDto,
    latency_ms: i64,
    capability: String,
) -> Result<(), PolicyFfiError> {
    let core_route: NetworkRoute = route.try_into()?;
    policy.inner.record_failure(
        &host,
        purpose.into(),
        &core_route,
        failure.into(),
        latency_ms.max(0) as u64,
        &capability,
    );
    Ok(())
}

#[frb(sync)]
pub fn policy_diagnostics_events(policy: &NativeNetworkPolicy) -> Vec<PolicyDiagnosticEventDto> {
    policy
        .inner
        .diagnostics_events()
        .into_iter()
        .map(Into::into)
        .collect()
}

#[frb(sync)]
pub fn policy_diagnostics_clear(policy: &NativeNetworkPolicy) {
    policy.inner.diagnostics_clear();
}

#[frb(sync)]
pub fn policy_drain_side_effects(policy: &NativeNetworkPolicy) -> Vec<PolicySideEffectDto> {
    policy
        .inner
        .drain_side_effects()
        .into_iter()
        .map(Into::into)
        .collect()
}

#[frb(sync)]
pub fn policy_fallback_tiers(
    purpose: PolicyDestinationPurposeDto,
    host: String,
) -> Vec<PolicyRouteKindDto> {
    fallback_tiers_for(purpose.into(), &host)
        .into_iter()
        .map(Into::into)
        .collect()
}

#[frb(sync)]
pub fn policy_is_retry_eligible(
    can_replay: bool,
    failure: PolicyFailureKindDto,
    route_kind: PolicyRouteKindDto,
) -> bool {
    is_retry_eligible(can_replay, failure.into(), route_kind.into())
}

#[frb(sync)]
pub fn policy_is_pixiv_image(purpose: PolicyDestinationPurposeDto, host: String) -> bool {
    is_pixiv_image(purpose.into(), &host)
}

#[frb(sync)]
pub fn policy_image_candidate_key(
    kind: PolicyRouteKindDto,
    address: Option<String>,
) -> Option<String> {
    let ip = address.and_then(|s| s.parse::<IpAddr>().ok());
    image_candidate_key(kind.into(), ip)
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
        route: outcome.route.into(),
        side_effects: outcome.side_effects.into_iter().map(Into::into).collect(),
    })
}

pub async fn policy_execute_stream(
    policy: &NativeNetworkPolicy,
    request: PolicyHttpRequestDto,
    cancel_token: &NativeCancelToken,
    sink: StreamSink<PolicyStreamEventDto>,
) {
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
            let side_effects: Vec<PolicySideEffectDto> = policy
                .inner
                .drain_side_effects()
                .into_iter()
                .map(Into::into)
                .collect();
            let _ = sink.add(PolicyStreamEventDto {
                kind: PolicyStreamEventKindDto::Error,
                status_code: None,
                headers: None,
                chunk: None,
                pinned_route: None,
                sent_candidates: None,
                side_effects: (!side_effects.is_empty()).then_some(side_effects),
                error: Some(err.into()),
            });
            return;
        }
    };

    let head_event = PolicyStreamEventDto {
        kind: PolicyStreamEventKindDto::Head,
        status_code: Some(outcome.stream.head.status_code),
        headers: Some(
            outcome
                .stream
                .head
                .headers
                .iter()
                .map(|(name, value)| TransportHeaderDto {
                    name: name.clone(),
                    value: value.clone(),
                })
                .collect(),
        ),
        chunk: None,
        pinned_route: outcome.pin.and_then(|p| p.route),
        sent_candidates: outcome.track.map(|t| t.sent.into_iter().collect()),
        side_effects: Some(outcome.side_effects.into_iter().map(Into::into).collect()),
        error: None,
    };
    if sink.add(head_event).is_err() {
        outcome.stream.cancel();
        return;
    }

    loop {
        match outcome.stream.next_chunk().await {
            Ok(Some(chunk)) => {
                if sink
                    .add(PolicyStreamEventDto {
                        kind: PolicyStreamEventKindDto::Chunk,
                        status_code: None,
                        headers: None,
                        chunk: Some(chunk),
                        pinned_route: None,
                        sent_candidates: None,
                        side_effects: None,
                        error: None,
                    })
                    .is_err()
                {
                    outcome.stream.cancel();
                    return;
                }
            }
            Ok(None) => {
                let side_effects: Vec<PolicySideEffectDto> = policy
                    .inner
                    .drain_side_effects()
                    .into_iter()
                    .map(Into::into)
                    .collect();
                let _ = sink.add(PolicyStreamEventDto {
                    kind: PolicyStreamEventKindDto::Done,
                    status_code: None,
                    headers: None,
                    chunk: None,
                    pinned_route: None,
                    sent_candidates: None,
                    side_effects: (!side_effects.is_empty()).then_some(side_effects),
                    error: None,
                });
                return;
            }
            Err(err) => {
                let side_effects: Vec<PolicySideEffectDto> = policy
                    .inner
                    .drain_side_effects()
                    .into_iter()
                    .map(Into::into)
                    .collect();
                let fk = parfait_net::policy::classify_transport_error(&err);
                let _ = sink.add(PolicyStreamEventDto {
                    kind: PolicyStreamEventKindDto::Error,
                    status_code: None,
                    headers: None,
                    chunk: None,
                    pinned_route: None,
                    sent_candidates: None,
                    side_effects: (!side_effects.is_empty()).then_some(side_effects),
                    error: Some(PolicyError::Transport(fk, err.to_string()).into()),
                });
                return;
            }
        }
    }
}

pub async fn policy_continued_fetch_stream(
    policy: &NativeNetworkPolicy,
    request: PolicyHttpRequestDto,
    stall_after_ms: i64,
    headers_stall_ms: i64,
    max_continuations: u32,
    cancel_token: &NativeCancelToken,
    sink: StreamSink<PolicyStreamEventDto>,
) {
    let cfg = ContinuedFetchConfig {
        stall_after: Duration::from_millis(stall_after_ms.max(1) as u64),
        headers_stall: Duration::from_millis(headers_stall_ms.max(1) as u64),
        max_continuations: max_continuations as usize,
    };
    let outcome = match policy
        .inner
        .execute_continued_fetch(
            into_policy_request(request),
            cfg,
            Some(cancel_token.inner.clone()),
        )
        .await
    {
        Ok(o) => o,
        Err(err) => {
            let _ = sink.add(PolicyStreamEventDto {
                kind: PolicyStreamEventKindDto::Error,
                status_code: None,
                headers: None,
                chunk: None,
                pinned_route: None,
                sent_candidates: None,
                side_effects: None,
                error: Some(err.into()),
            });
            return;
        }
    };

    match outcome {
        PolicyContinuedOutcome::Plain(mut plain) => {
            let head_event = PolicyStreamEventDto {
                kind: PolicyStreamEventKindDto::Head,
                status_code: Some(plain.stream.head.status_code),
                headers: Some(
                    plain
                        .stream
                        .head
                        .headers
                        .iter()
                        .map(|(name, value)| TransportHeaderDto {
                            name: name.clone(),
                            value: value.clone(),
                        })
                        .collect(),
                ),
                chunk: None,
                pinned_route: plain.pin.and_then(|p| p.route),
                sent_candidates: None,
                side_effects: Some(plain.side_effects.into_iter().map(Into::into).collect()),
                error: None,
            };
            if sink.add(head_event).is_err() {
                plain.stream.cancel();
                return;
            }
            loop {
                match plain.stream.next_chunk().await {
                    Ok(Some(chunk)) => {
                        if sink
                            .add(PolicyStreamEventDto {
                                kind: PolicyStreamEventKindDto::Chunk,
                                status_code: None,
                                headers: None,
                                chunk: Some(chunk),
                                pinned_route: None,
                                sent_candidates: None,
                                side_effects: None,
                                error: None,
                            })
                            .is_err()
                        {
                            plain.stream.cancel();
                            return;
                        }
                    }
                    Ok(None) => return,
                    Err(err) => {
                        let fk = parfait_net::policy::classify_transport_error(&err);
                        let _ = sink.add(PolicyStreamEventDto {
                            kind: PolicyStreamEventKindDto::Error,
                            status_code: None,
                            headers: None,
                            chunk: None,
                            pinned_route: None,
                            sent_candidates: None,
                            side_effects: None,
                            error: Some(PolicyError::Transport(fk, err.to_string()).into()),
                        });
                        return;
                    }
                }
            }
        }
        PolicyContinuedOutcome::Continued {
            head,
            mut stream,
            side_effects,
            ..
        } => {
            let head_event = PolicyStreamEventDto {
                kind: PolicyStreamEventKindDto::Head,
                status_code: Some(head.status_code),
                headers: Some(
                    head.headers
                        .into_iter()
                        .map(|(name, value)| TransportHeaderDto { name, value })
                        .collect(),
                ),
                chunk: None,
                pinned_route: None,
                sent_candidates: None,
                side_effects: Some(side_effects.into_iter().map(Into::into).collect()),
                error: None,
            };
            if sink.add(head_event).is_err() {
                return;
            }
            loop {
                match stream.next_chunk().await {
                    Ok(Some(chunk)) => {
                        if sink
                            .add(PolicyStreamEventDto {
                                kind: PolicyStreamEventKindDto::Chunk,
                                status_code: None,
                                headers: None,
                                chunk: Some(chunk),
                                pinned_route: None,
                                sent_candidates: None,
                                side_effects: None,
                                error: None,
                            })
                            .is_err()
                        {
                            return;
                        }
                    }
                    Ok(None) => return,
                    Err(err) => {
                        let _ = sink.add(PolicyStreamEventDto {
                            kind: PolicyStreamEventKindDto::Error,
                            status_code: None,
                            headers: None,
                            chunk: None,
                            pinned_route: None,
                            sent_candidates: None,
                            side_effects: None,
                            error: Some(err.into()),
                        });
                        return;
                    }
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// ContinuedFetch deterministic state tracker FFI
// ---------------------------------------------------------------------------

#[frb(sync)]
#[allow(clippy::too_many_arguments)]
pub fn policy_continued_tracker_new(
    status_code: u16,
    content_range: Option<String>,
    etag: Option<String>,
    stall_after_ms: i64,
    headers_stall_ms: i64,
    max_continuations: u32,
    now_ms: i64,
) -> Result<NativeContinuedFetchTracker, PolicyFfiError> {
    let cfg = ContinuedFetchConfig {
        stall_after: Duration::from_millis(stall_after_ms.max(1) as u64),
        headers_stall: Duration::from_millis(headers_stall_ms.max(1) as u64),
        max_continuations: max_continuations as usize,
    };
    let tracker = ContinuedFetchTracker::from_first_response(
        status_code,
        content_range.as_deref(),
        etag,
        cfg,
        now_ms,
    )?;
    Ok(NativeContinuedFetchTracker {
        inner: Mutex::new(tracker),
    })
}

#[frb(sync)]
pub fn policy_continued_tracker_mark_attached(tracker: &NativeContinuedFetchTracker, now_ms: i64) {
    tracker
        .inner
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .mark_body_attached(now_ms);
}

#[frb(sync)]
pub fn policy_continued_tracker_set_paused(
    tracker: &NativeContinuedFetchTracker,
    paused: bool,
    now_ms: i64,
) {
    tracker
        .inner
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .set_paused(paused, now_ms);
}

#[frb(sync)]
pub fn policy_continued_tracker_on_chunk(
    tracker: &NativeContinuedFetchTracker,
    len: i64,
    now_ms: i64,
) -> ContinuedChunkResultDto {
    let res = tracker
        .inner
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .on_chunk(len.max(0) as u64, now_ms);
    match res {
        ChunkProgress::Continue => ContinuedChunkResultDto {
            decision: ContinuedChunkDecisionDto::Continue,
            message: None,
        },
        ChunkProgress::Mismatch(msg) => ContinuedChunkResultDto {
            decision: ContinuedChunkDecisionDto::Mismatch,
            message: Some(msg),
        },
    }
}

#[frb(sync)]
pub fn policy_continued_tracker_on_eof(tracker: &NativeContinuedFetchTracker) -> bool {
    matches!(
        tracker
            .inner
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .on_eof(),
        EofOutcome::Complete
    )
}

#[frb(sync)]
pub fn policy_continued_tracker_is_stalled(
    tracker: &NativeContinuedFetchTracker,
    now_ms: i64,
) -> bool {
    tracker
        .inner
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .is_stalled(now_ms)
}

#[frb(sync)]
pub fn policy_continued_tracker_plan_continuation(
    tracker: &NativeContinuedFetchTracker,
    now_ms: i64,
) -> ContinuedPlanDto {
    match tracker
        .inner
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .plan_continuation(now_ms)
    {
        NextContinuationPlan::Open {
            start_byte,
            if_range,
            elsewhere,
        } => ContinuedPlanDto {
            exhausted: false,
            start_byte: start_byte.min(i64::MAX as u64) as i64,
            if_range,
            elsewhere,
        },
        NextContinuationPlan::Exhausted => ContinuedPlanDto {
            exhausted: true,
            start_byte: 0,
            if_range: None,
            elsewhere: false,
        },
    }
}

#[frb(sync)]
pub fn policy_continued_tracker_on_response(
    tracker: &NativeContinuedFetchTracker,
    status_code: u16,
    content_range: Option<String>,
) -> ContinuedResponseDecisionDto {
    match tracker
        .inner
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .on_continuation_response(status_code, content_range.as_deref())
    {
        ContinuationResponseDecision::Accept => ContinuedResponseDecisionDto {
            kind: ContinuedResponseDecisionKindDto::Accept,
            message: None,
        },
        ContinuationResponseDecision::RetryElsewhere(msg) => ContinuedResponseDecisionDto {
            kind: ContinuedResponseDecisionKindDto::RetryElsewhere,
            message: Some(msg),
        },
        ContinuationResponseDecision::Mismatch(msg) => ContinuedResponseDecisionDto {
            kind: ContinuedResponseDecisionKindDto::Mismatch,
            message: Some(msg),
        },
    }
}

#[frb(sync)]
pub fn policy_continued_tracker_close(tracker: &NativeContinuedFetchTracker) {
    tracker
        .inner
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .close();
}
