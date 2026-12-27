//! Policy state machine: revision & initial-identity rebinding (`NET-19`),
//! per-host/group route memory, Pixiv image route scoring (`NET-04`), origin
//! book/health (`NET-21`), pooled `ParfaitTransportClient` LRU cache (`NET-05`,
//! `NET-07`), and secret-free diagnostics (`NET-13`).

use std::collections::{BTreeMap, BTreeSet, HashMap, VecDeque};
use std::fmt;
use std::net::{IpAddr, Ipv4Addr};
use std::time::Duration;

use parfait_core::net::destination::{
    is_image_mirror, is_public_network_ip, NetworkFailureKind, NetworkMode, NetworkRouteKind,
    PixivDestinationPurpose, PixivDestinationRegistry,
};
use parfait_core::net::identity::DOWNLOAD_HOSTS;
use parfait_core::net::scores::{ImageRouteSample, ImageRouteScore, ImageRouteScores};

use crate::client::{HttpVersionMode, ParfaitClientConfig, ParfaitTransportClient};
use crate::error::TransportError;
use crate::policy::diagnostics::{NetworkDiagnosticEvent, NetworkDiagnostics, NetworkIpFamily};
use crate::resolver::{DnsSource, NetworkRevision, ResolverError};
use crate::tls::TlsPresentation;

pub const DEFAULT_ROUTE_MEMORY_TTL_MS: i64 = 10 * 60 * 1000;
pub const MAX_ROUTE_MEMORY_ENTRIES: usize = 32;
pub const MAX_POOLED_CLIENTS: usize = 32;
pub const ORIGIN_CANDIDATE_KEY: &str = "origin";
pub const ORIGIN_SKIP_AFTER: u32 = 3;
pub const ORIGIN_SKIP_FOR_MS: i64 = 24 * 60 * 60 * 1000;
pub const MAX_IMAGE_FRONTS: usize = 4;
pub const MAX_NAMED_IMAGE_FRONTS: usize = 3;
/// Bounded cap on `PolicyState.dart_side_effects` (drained by Dart persistence).
pub const MAX_DART_SIDE_EFFECTS: usize = 1024;
/// Bounded cap on `PolicyState.pipeline_image_samples` (drained exclusively by
/// `ParfaitImagePipeline` for `FrontDiscovery` / `OriginRefresh` after releasing
/// `PolicyState`'s mutex).
pub const MAX_PIPELINE_IMAGE_SAMPLES: usize = 1024;

pub const DIRECT_CONNECT_TIMEOUT: Duration = Duration::from_secs(3);
pub const FALLBACK_CONNECT_TIMEOUT: Duration = Duration::from_secs(4);
pub const MIRROR_DIRECT_CONNECT_TIMEOUT: Duration = Duration::from_secs(8);
pub const DIRECT_REQUEST_TIMEOUT: Duration = Duration::from_secs(5);
pub const FALLBACK_REQUEST_TIMEOUT: Duration = Duration::from_secs(7);

pub const IMAGE_HEADERS_STALL: Duration = Duration::from_millis(2500);
pub const IMAGE_BODY_STALL: Duration = Duration::from_secs(2);
pub const IMAGE_DEFAULT_HEADERS_TIMEOUT: Duration = Duration::from_secs(15);
pub const IMAGE_DEFAULT_IDLE_TIMEOUT: Duration = Duration::from_secs(15);

pub const DEFAULT_BOOTSTRAP_ORIGIN: IpAddr = IpAddr::V4(Ipv4Addr::new(210, 140, 139, 133));
pub const SEED_CLOUDFLARE_FRONT: IpAddr = IpAddr::V4(Ipv4Addr::new(162, 159, 152, 4));

pub const BUILT_IN_ORIGIN_ADDRESSES: [IpAddr; 10] = [
    IpAddr::V4(Ipv4Addr::new(210, 140, 139, 129)),
    IpAddr::V4(Ipv4Addr::new(210, 140, 139, 130)),
    IpAddr::V4(Ipv4Addr::new(210, 140, 139, 131)),
    IpAddr::V4(Ipv4Addr::new(210, 140, 139, 132)),
    IpAddr::V4(Ipv4Addr::new(210, 140, 139, 133)),
    IpAddr::V4(Ipv4Addr::new(210, 140, 139, 134)),
    IpAddr::V4(Ipv4Addr::new(210, 140, 139, 135)),
    IpAddr::V4(Ipv4Addr::new(210, 140, 139, 136)),
    IpAddr::V4(Ipv4Addr::new(210, 140, 139, 137)),
    IpAddr::V4(Ipv4Addr::new(210, 140, 139, 138)),
];

/// Route group sharing route-kind preference (never raw addresses, `NET-03`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum RouteGroup {
    Cloudflare,
    Image,
    ImageMirror,
}

impl RouteGroup {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Cloudflare => "cloudflare",
            Self::Image => "image",
            Self::ImageMirror => "imageMirror",
        }
    }

    pub fn from_str_name(raw: &str) -> Option<Self> {
        match raw {
            "cloudflare" => Some(Self::Cloudflare),
            "image" => Some(Self::Image),
            "imageMirror" => Some(Self::ImageMirror),
            _ => None,
        }
    }
}

pub fn route_group_for(purpose: PixivDestinationPurpose, host: &str) -> RouteGroup {
    match purpose {
        PixivDestinationPurpose::Image => {
            if DOWNLOAD_HOSTS.contains(&host) {
                RouteGroup::Image
            } else {
                RouteGroup::ImageMirror
            }
        }
        PixivDestinationPurpose::AppApi
        | PixivDestinationPurpose::OAuth
        | PixivDestinationPurpose::AccountsWeb
        | PixivDestinationPurpose::PixivWeb => RouteGroup::Cloudflare,
    }
}

pub fn is_pixiv_image(purpose: PixivDestinationPurpose, host: &str) -> bool {
    route_group_for(purpose, host) == RouteGroup::Image
}

pub fn route_kind_name(kind: NetworkRouteKind) -> &'static str {
    match kind {
        NetworkRouteKind::Direct => "direct",
        NetworkRouteKind::Ech => "ech",
        NetworkRouteKind::DohRealSni => "dohRealSni",
        NetworkRouteKind::NoSni => "noSni",
        NetworkRouteKind::BootstrapNoSni => "bootstrapNoSni",
    }
}

pub fn route_kind_from_name(raw: &str) -> Option<NetworkRouteKind> {
    match raw {
        "direct" => Some(NetworkRouteKind::Direct),
        "ech" => Some(NetworkRouteKind::Ech),
        "dohRealSni" => Some(NetworkRouteKind::DohRealSni),
        "noSni" => Some(NetworkRouteKind::NoSni),
        "bootstrapNoSni" => Some(NetworkRouteKind::BootstrapNoSni),
        _ => None,
    }
}

pub fn purpose_name(purpose: PixivDestinationPurpose) -> &'static str {
    match purpose {
        PixivDestinationPurpose::AppApi => "appApi",
        PixivDestinationPurpose::OAuth => "oauth",
        PixivDestinationPurpose::AccountsWeb => "accountsWeb",
        PixivDestinationPurpose::PixivWeb => "pixivWeb",
        PixivDestinationPurpose::Image => "image",
    }
}

/// Ordered fallback tiers after any group preference (`NET-03`).
pub fn fallback_tiers_for(purpose: PixivDestinationPurpose, host: &str) -> Vec<NetworkRouteKind> {
    if is_image_mirror(purpose, host) {
        vec![
            NetworkRouteKind::Direct,
            NetworkRouteKind::NoSni,
            NetworkRouteKind::DohRealSni,
        ]
    } else {
        vec![NetworkRouteKind::Ech, NetworkRouteKind::DohRealSni]
    }
}

/// Whether `kind` may become a shared/persisted preference for `group` (`NET-03`).
pub const fn is_group_preference(group: RouteGroup, kind: NetworkRouteKind) -> bool {
    if matches!(group, RouteGroup::Image) {
        return false;
    }
    matches!(
        kind,
        NetworkRouteKind::Ech | NetworkRouteKind::DohRealSni | NetworkRouteKind::NoSni
    )
}

/// Whether `failure` on `route_kind` justifies advancing the ladder (`NET-06`, `NET-07`).
pub const fn is_retry_eligible(
    can_replay: bool,
    failure: NetworkFailureKind,
    route_kind: NetworkRouteKind,
) -> bool {
    if matches!(failure, NetworkFailureKind::CertificateMismatch)
        && matches!(route_kind, NetworkRouteKind::NoSni)
    {
        return true;
    }
    failure.is_fallback_eligible(can_replay)
}

/// Classifies a native [`TransportError`] into [`NetworkFailureKind`] (`NET-07`).
pub fn classify_transport_error(err: &TransportError) -> NetworkFailureKind {
    match err {
        TransportError::InvalidCertificate(_) => NetworkFailureKind::CertificateMismatch,
        TransportError::Timeout(_) => NetworkFailureKind::Timeout,
        TransportError::Cancel => NetworkFailureKind::Cancelled,
        TransportError::Connection(msg) => classify_connection_message(msg),
        TransportError::Protocol(_) | TransportError::ClientDisposed | TransportError::Other(_) => {
            NetworkFailureKind::Unknown
        }
    }
}

/// Classifies a [`ResolverError`] into [`NetworkFailureKind`].
pub fn classify_resolver_error(err: &ResolverError) -> NetworkFailureKind {
    match err {
        ResolverError::Cancelled => NetworkFailureKind::Cancelled,
        ResolverError::Timeout => NetworkFailureKind::Timeout,
        ResolverError::InvalidName
        | ResolverError::InvalidEndpoint
        | ResolverError::LocalNetworkBlocked(_)
        | ResolverError::Resolution(_)
        | ResolverError::Disposed => NetworkFailureKind::Dns,
    }
}

fn classify_connection_message(raw: &str) -> NetworkFailureKind {
    let text = raw.to_ascii_lowercase();
    if text.contains("timed out") || text.contains("timeout") {
        return NetworkFailureKind::Timeout;
    }
    if text.contains("failed host lookup")
        || text.contains("getaddrinfo")
        || text.contains("name or service")
        || text.contains("temporary failure in name resolution")
        || text.contains("lookup")
        || text.contains("dns")
    {
        return NetworkFailureKind::Dns;
    }
    if text.contains("reset")
        || text.contains("broken pipe")
        || text.contains("connection closed")
        || text.contains("closed")
        || text.contains("eof")
    {
        return NetworkFailureKind::Reset;
    }
    if text.contains("handshake") {
        return NetworkFailureKind::TlsHandshake;
    }
    NetworkFailureKind::Connect
}

/// Candidate key for Pixiv image hosts (`origin` or `ech:<front>`).
pub fn image_candidate_key(kind: NetworkRouteKind, address: Option<IpAddr>) -> Option<String> {
    match (kind, address) {
        (NetworkRouteKind::BootstrapNoSni, _) => Some(ORIGIN_CANDIDATE_KEY.to_owned()),
        (NetworkRouteKind::Ech, Some(ip)) => Some(format!("ech:{ip}")),
        _ => None,
    }
}

/// One resolved route tier + revision + optional ECH config (`NET-01`, `NET-03`).
#[derive(Clone, PartialEq, Eq)]
pub struct NetworkRoute {
    pub kind: NetworkRouteKind,
    pub revision: NetworkRevision,
    pub address: Option<IpAddr>,
    pub dns_source: DnsSource,
    pub ttl_ms: Option<i64>,
    pub ech_config: Option<Vec<u8>>,
}

impl fmt::Debug for NetworkRoute {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("NetworkRoute")
            .field("kind", &self.kind)
            .field("revision", &self.revision)
            .field("ip_family", &self.ip_family())
            .field("dns_source", &self.dns_source)
            .field("has_ech", &self.ech_config.is_some())
            .finish()
    }
}

impl NetworkRoute {
    pub fn direct(revision: NetworkRevision) -> Self {
        Self {
            kind: NetworkRouteKind::Direct,
            revision,
            address: None,
            dns_source: DnsSource::None,
            ttl_ms: None,
            ech_config: None,
        }
    }

    pub fn doh_real_sni(
        revision: NetworkRevision,
        address: IpAddr,
        dns_source: DnsSource,
        ttl_ms: Option<i64>,
    ) -> Self {
        Self {
            kind: NetworkRouteKind::DohRealSni,
            revision,
            address: Some(address),
            dns_source,
            ttl_ms,
            ech_config: None,
        }
    }

    pub fn ech(
        revision: NetworkRevision,
        address: IpAddr,
        ech_config: Vec<u8>,
        dns_source: DnsSource,
        ttl_ms: Option<i64>,
    ) -> Self {
        Self {
            kind: NetworkRouteKind::Ech,
            revision,
            address: Some(address),
            dns_source,
            ttl_ms,
            ech_config: Some(ech_config),
        }
    }

    pub fn no_sni(
        revision: NetworkRevision,
        address: IpAddr,
        dns_source: DnsSource,
        ttl_ms: Option<i64>,
    ) -> Self {
        Self {
            kind: NetworkRouteKind::NoSni,
            revision,
            address: Some(address),
            dns_source,
            ttl_ms,
            ech_config: None,
        }
    }

    pub fn bootstrap_no_sni(
        revision: NetworkRevision,
        address: IpAddr,
        dns_source: DnsSource,
        ttl_ms: Option<i64>,
    ) -> Self {
        Self {
            kind: NetworkRouteKind::BootstrapNoSni,
            revision,
            address: Some(address),
            dns_source,
            ttl_ms,
            ech_config: None,
        }
    }

    pub fn with_revision(&self, revision: NetworkRevision) -> Self {
        Self {
            revision,
            ..self.clone()
        }
    }

    pub fn ip_family(&self) -> NetworkIpFamily {
        NetworkIpFamily::from_ip(self.address)
    }

    /// Canonical pool identity key matching Dart's `NetworkRoute.key`.
    pub fn key(&self) -> String {
        let addr_str = self.address.map(|ip| ip.to_string()).unwrap_or_default();
        let ech_str = match self.ech_config.as_deref() {
            None => "-".to_owned(),
            Some(bytes) => {
                let mut hex = String::with_capacity(bytes.len() * 2);
                for &b in bytes {
                    use std::fmt::Write;
                    let _ = write!(hex, "{b:02x}");
                }
                hex
            }
        };
        format!(
            "{}|{}|{}|{}|{}|{}|{}",
            self.revision.value,
            self.revision.network_identity,
            route_kind_name(self.kind),
            self.ip_family().as_str(),
            self.dns_source.as_str(),
            addr_str,
            ech_str
        )
    }

    pub fn image_candidate(&self) -> Option<String> {
        image_candidate_key(self.kind, self.address)
    }
}

/// Builds a [`ParfaitClientConfig`] matching `RhttpClientFactory.settingsFor` (`NET-05`, `NET-07`).
pub fn transport_config_for(
    route: &NetworkRoute,
    destination_host: &str,
    purpose: PixivDestinationPurpose,
) -> Result<ParfaitClientConfig, PolicyError> {
    let tls = match route.kind {
        NetworkRouteKind::Ech => {
            let ech = route
                .ech_config
                .clone()
                .filter(|b| !b.is_empty())
                .ok_or_else(|| PolicyError::InvalidRoute("ECH route without ech_config".into()))?;
            TlsPresentation::Ech(ech)
        }
        NetworkRouteKind::NoSni | NetworkRouteKind::BootstrapNoSni => TlsPresentation::NoSni,
        NetworkRouteKind::Direct | NetworkRouteKind::DohRealSni => TlsPresentation::RealSni,
    };

    if route.kind != NetworkRouteKind::Direct && route.address.is_none() {
        return Err(PolicyError::InvalidRoute(
            "strict route must carry a connect address".into(),
        ));
    }
    if route.kind == NetworkRouteKind::Direct && route.address.is_some() {
        return Err(PolicyError::InvalidRoute(
            "direct route must not carry an address".into(),
        ));
    }

    let mut dns_overrides = HashMap::new();
    if let Some(ip) = route.address {
        dns_overrides.insert(destination_host.to_owned(), vec![ip]);
    }

    let is_streaming = purpose == PixivDestinationPurpose::Image;
    let is_direct = route.kind == NetworkRouteKind::Direct;
    let http_version = if is_streaming {
        HttpVersionMode::Http1Only
    } else {
        HttpVersionMode::Negotiate
    };
    let connect_timeout = if !is_direct {
        FALLBACK_CONNECT_TIMEOUT
    } else if is_image_mirror(purpose, destination_host) {
        MIRROR_DIRECT_CONNECT_TIMEOUT
    } else {
        DIRECT_CONNECT_TIMEOUT
    };
    let timeout = if is_streaming {
        None
    } else if is_direct {
        Some(DIRECT_REQUEST_TIMEOUT)
    } else {
        Some(FALLBACK_REQUEST_TIMEOUT)
    };

    Ok(ParfaitClientConfig {
        http_version,
        tls,
        dns_overrides,
        connect_timeout: Some(connect_timeout),
        timeout,
    })
}

/// Structured, secret-free policy error taxonomy (`NET-02`, `NET-06`, `NET-13`, `NET-15`, `NET-17`).
#[derive(Clone, PartialEq, Eq)]
pub enum PolicyError {
    Disposed,
    StaleRevision,
    DestinationNotAllowed(PixivDestinationPurpose),
    LocalNetworkBlocked(String),
    NoOtherImageRoute,
    NoImageFront,
    Redirect(u16),
    InvalidRoute(String),
    ContinuedFetchMismatch(String),
    Transport(NetworkFailureKind, String),
}

impl fmt::Debug for PolicyError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Disposed => f.write_str("Disposed"),
            Self::StaleRevision => f.write_str("StaleRevision"),
            Self::DestinationNotAllowed(p) => {
                f.debug_tuple("DestinationNotAllowed").field(p).finish()
            }
            Self::LocalNetworkBlocked(h) => f.debug_tuple("LocalNetworkBlocked").field(h).finish(),
            Self::NoOtherImageRoute => f.write_str("NoOtherImageRoute"),
            Self::NoImageFront => f.write_str("NoImageFront"),
            Self::Redirect(code) => f.debug_tuple("Redirect").field(code).finish(),
            Self::InvalidRoute(msg) => f.debug_tuple("InvalidRoute").field(msg).finish(),
            Self::ContinuedFetchMismatch(msg) => {
                f.debug_tuple("ContinuedFetchMismatch").field(msg).finish()
            }
            Self::Transport(kind, msg) => {
                f.debug_tuple("Transport").field(kind).field(msg).finish()
            }
        }
    }
}

impl fmt::Display for PolicyError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Disposed => f.write_str("network policy is disposed"),
            Self::StaleRevision => f.write_str("network route revision is stale"),
            Self::DestinationNotAllowed(p) => write!(f, "destination not allowed for {p:?}"),
            Self::LocalNetworkBlocked(h) => write!(f, "local network access blocked for {h}"),
            Self::NoOtherImageRoute => f.write_str("NoOtherImageRoute"),
            Self::NoImageFront => f.write_str("NoImageFront"),
            Self::Redirect(code) => write!(f, "NetworkRedirectException(HTTP {code})"),
            Self::InvalidRoute(msg) => f.write_str(msg),
            Self::ContinuedFetchMismatch(msg) => write!(f, "ContinuedFetchMismatch: {msg}"),
            Self::Transport(kind, msg) => write!(f, "NetworkFailure({kind:?}): {msg}"),
        }
    }
}

impl std::error::Error for PolicyError {}

impl PolicyError {
    pub fn failure_kind(&self) -> NetworkFailureKind {
        match self {
            Self::Redirect(_) => NetworkFailureKind::Redirect,
            Self::Transport(kind, _) => *kind,
            Self::LocalNetworkBlocked(_) => NetworkFailureKind::Connect,
            Self::Disposed
            | Self::StaleRevision
            | Self::DestinationNotAllowed(_)
            | Self::NoOtherImageRoute
            | Self::NoImageFront
            | Self::InvalidRoute(_)
            | Self::ContinuedFetchMismatch(_) => NetworkFailureKind::Unknown,
        }
    }
}

/// Persisted-memory side effects emitted by policy execution for the host's
/// single-writer preference layer (`NET-12`, `PREF-09`).
#[derive(Debug, Clone, PartialEq)]
pub enum PolicySideEffect {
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
}

/// Per-host remembered route (`NET-03`).
#[derive(Clone)]
pub struct HostRouteMemory {
    pub address: Option<IpAddr>,
    pub kind: NetworkRouteKind,
    pub dns_source: DnsSource,
    pub ttl_ms: i64,
    pub created_at_ms: i64,
    pub network_identity: String,
    pub ech_config: Option<Vec<u8>>,
}

impl HostRouteMemory {
    pub fn is_fresh(&self, now_ms: i64) -> bool {
        now_ms >= self.created_at_ms && (now_ms - self.created_at_ms) < self.ttl_ms
    }

    pub fn is_usable(&self, now_ms: i64, current_identity: &str) -> bool {
        self.network_identity == current_identity && self.is_fresh(now_ms)
    }

    pub fn route_for(&self, revision: &NetworkRevision) -> NetworkRoute {
        NetworkRoute {
            kind: self.kind,
            revision: revision.clone(),
            address: self.address,
            dns_source: self.dns_source,
            ttl_ms: Some(self.ttl_ms),
            ech_config: self.ech_config.clone(),
        }
    }

    /// Zero-allocation structural route equality matching
    /// `self.route_for(current_revision).key() == route.key()`.
    pub fn matches_route(&self, route: &NetworkRoute, current_revision: &NetworkRevision) -> bool {
        self.kind == route.kind
            && self.address == route.address
            && self.dns_source == route.dns_source
            && self.ech_config.as_deref() == route.ech_config.as_deref()
            && current_revision.value == route.revision.value
            && current_revision.network_identity == route.revision.network_identity
    }

    pub fn with_identity(&self, identity: &str) -> Self {
        Self {
            network_identity: identity.to_owned(),
            ..self.clone()
        }
    }
}

/// Per-group remembered route kind (`NET-03`).
#[derive(Clone)]
pub struct RouteGroupMemory {
    pub kind: NetworkRouteKind,
    pub ttl_ms: i64,
    pub created_at_ms: i64,
    pub network_identity: String,
}

impl RouteGroupMemory {
    pub fn is_usable(&self, now_ms: i64, current_identity: &str) -> bool {
        self.network_identity == current_identity
            && now_ms >= self.created_at_ms
            && (now_ms - self.created_at_ms) < self.ttl_ms
    }

    pub fn with_identity(&self, identity: &str) -> Self {
        Self {
            network_identity: identity.to_owned(),
            ..self.clone()
        }
    }
}

/// Failing proven origin address tracker (`NET-21`).
///
/// Built-in origin addresses never cool down; proven addresses failing 3 loads
/// in a row cool down for 24 h.
#[derive(Debug, Default, Clone)]
pub struct OriginHealth {
    failures: HashMap<IpAddr, u32>,
    skipped_at_ms: HashMap<IpAddr, i64>,
}

impl OriginHealth {
    pub fn failed(&mut self, ip: IpAddr, now_ms: i64) {
        if BUILT_IN_ORIGIN_ADDRESSES.contains(&ip) {
            return;
        }
        let count = self.failures.get(&ip).copied().unwrap_or(0) + 1;
        if count >= ORIGIN_SKIP_AFTER {
            self.failures.remove(&ip);
            self.skipped_at_ms.insert(ip, now_ms);
        } else {
            self.failures.insert(ip, count);
        }
    }

    pub fn served(&mut self, ip: IpAddr) {
        self.failures.remove(&ip);
    }

    pub fn skips(&self, ip: IpAddr, now_ms: i64) -> bool {
        self.skipped_at_ms
            .get(&ip)
            .is_some_and(|&since| now_ms.saturating_sub(since) < ORIGIN_SKIP_FOR_MS)
    }
}

/// Ordered origin address book rotating off failed addresses (`NET-04`, `NET-21`).
#[derive(Debug, Clone)]
pub struct OriginBook {
    addresses: Vec<IpAddr>,
    index: usize,
}

impl OriginBook {
    pub fn new(addresses: Vec<IpAddr>, health: &OriginHealth, now_ms: i64) -> Self {
        let mut book = Self {
            addresses,
            index: 0,
        };
        if let Some(ip) = book.current() {
            if health.skips(ip, now_ms) {
                book.move_on(health, now_ms);
            }
        }
        book
    }

    /// Returns the currently selected origin address, or `None` if the book is empty.
    pub fn current(&self) -> Option<IpAddr> {
        self.addresses.get(self.index).copied()
    }

    pub fn moved_off(&mut self, failed_ip: IpAddr, health: &OriginHealth, now_ms: i64) {
        if self.current() == Some(failed_ip) {
            self.move_on(health, now_ms);
        }
    }

    fn move_on(&mut self, health: &OriginHealth, now_ms: i64) {
        let len = self.addresses.len();
        if len == 0 {
            return;
        }
        for _ in 0..len {
            self.index = (self.index + 1) % len;
            if let Some(ip) = self.current() {
                if !health.skips(ip, now_ms) {
                    break;
                }
            }
        }
    }
}

/// Extra Cloudflare fronts & colo labels learned on the current network (`NET-20`).
#[derive(Debug, Clone)]
pub struct ImageRouteDiscoveryState {
    pub fronts: Vec<IpAddr>,
    pub colos: HashMap<String, String>,
}

impl Default for ImageRouteDiscoveryState {
    fn default() -> Self {
        Self {
            fronts: vec![SEED_CLOUDFLARE_FRONT],
            colos: HashMap::new(),
        }
    }
}

impl ImageRouteDiscoveryState {
    pub fn fronts_after(&self, named: &[IpAddr]) -> Vec<IpAddr> {
        let mut out = Vec::with_capacity(MAX_IMAGE_FRONTS);
        for &ip in named
            .iter()
            .filter(|ip| is_public_network_ip(**ip))
            .take(MAX_NAMED_IMAGE_FRONTS)
        {
            if !out.contains(&ip) {
                out.push(ip);
            }
        }
        for &ip in &self.fronts {
            if out.len() >= MAX_IMAGE_FRONTS {
                break;
            }
            if is_public_network_ip(ip) && !out.contains(&ip) {
                out.push(ip);
            }
        }
        out
    }
}

/// UI-safe standing for one Pixiv image route candidate (`NET-04`, `NET-13`).
#[derive(Debug, Clone, PartialEq)]
pub struct ImageRouteStanding {
    pub cloudflare: Option<u32>,
    pub colo: Option<String>,
    pub cost: f64,
    pub failure_share: f64,
    pub in_use: bool,
}

/// Configuration for constructing a [`PolicyState`] / [`ParfaitNetworkPolicy`].
#[derive(Clone)]
pub struct PolicyConfig {
    pub extra_image_hosts: BTreeSet<String>,
    pub mode: NetworkMode,
    pub revision: NetworkRevision,
    pub ech_front_host: String,
    pub bootstrap_no_sni_enabled: bool,
    pub local_network_blocked_hosts: BTreeSet<String>,
    pub max_diagnostic_events: usize,
    pub image_headers_timeout: Duration,
    pub image_idle_timeout: Duration,
    pub image_headers_stall: Duration,
    pub image_body_stall: Duration,
}

impl Default for PolicyConfig {
    fn default() -> Self {
        Self {
            extra_image_hosts: BTreeSet::new(),
            mode: NetworkMode::Automatic,
            revision: NetworkRevision::initial(),
            ech_front_host: "cloudflare-ech.com".to_owned(),
            bootstrap_no_sni_enabled: false,
            local_network_blocked_hosts: BTreeSet::new(),
            max_diagnostic_events: 64,
            image_headers_timeout: IMAGE_DEFAULT_HEADERS_TIMEOUT,
            image_idle_timeout: IMAGE_DEFAULT_IDLE_TIMEOUT,
            image_headers_stall: IMAGE_HEADERS_STALL,
            image_body_stall: IMAGE_BODY_STALL,
        }
    }
}

/// Typed identity key for pooled transport clients (avoids per-request ECH hex
/// formatting and heap string allocations).
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct ClientPoolKey {
    pub revision_value: i64,
    pub network_identity: String,
    pub kind: NetworkRouteKind,
    pub dns_source: DnsSource,
    pub address: Option<IpAddr>,
    pub ech_config: Option<Vec<u8>>,
    pub canonical_host: String,
    pub purpose: PixivDestinationPurpose,
}

impl ClientPoolKey {
    pub fn from_parts(
        revision: &NetworkRevision,
        route: &NetworkRoute,
        canonical_host: &str,
        purpose: PixivDestinationPurpose,
    ) -> Self {
        Self {
            revision_value: revision.value,
            network_identity: revision.network_identity.clone(),
            kind: route.kind,
            dns_source: route.dns_source,
            address: route.address,
            ech_config: route.ech_config.clone(),
            canonical_host: canonical_host.to_owned(),
            purpose,
        }
    }

    pub fn matches(
        &self,
        revision: &NetworkRevision,
        route: &NetworkRoute,
        canonical_host: &str,
        purpose: PixivDestinationPurpose,
    ) -> bool {
        self.revision_value == revision.value
            && self.network_identity == revision.network_identity
            && self.kind == route.kind
            && self.dns_source == route.dns_source
            && self.address == route.address
            && self.ech_config.as_deref() == route.ech_config.as_deref()
            && self.canonical_host == canonical_host
            && self.purpose == purpose
    }
}

/// Mutable state owned behind a `Mutex` inside [`ParfaitNetworkPolicy`].
pub struct PolicyState {
    pub registry: PixivDestinationRegistry,
    pub mode: NetworkMode,
    pub revision: NetworkRevision,
    pub pool_epoch: u64,
    pub rebound_from_initial: bool,
    pub ech_front_host: String,
    pub bootstrap_no_sni_enabled: bool,
    pub local_network_blocked_hosts: BTreeSet<String>,
    pub disposed: bool,
    pub image_headers_timeout: Duration,
    pub image_idle_timeout: Duration,
    pub image_headers_stall: Duration,
    pub image_body_stall: Duration,
    pub clients: Vec<(ClientPoolKey, ParfaitTransportClient)>,
    pub route_memory: HashMap<String, HostRouteMemory>,
    pub group_memory: HashMap<RouteGroup, RouteGroupMemory>,
    pub image_scores: ImageRouteScores,
    pub image_candidate_keys: BTreeSet<String>,
    pub discovery: ImageRouteDiscoveryState,
    pub origin_books: HashMap<String, OriginBook>,
    pub origin_health: HashMap<String, OriginHealth>,
    pub fast_route_seeds: HashMap<String, IpAddr>,
    pub proven_origins: Vec<IpAddr>,
    pub diagnostics: NetworkDiagnostics,
    /// Bounded side-effect queue drained by Dart persistence (`NET-12`, `PREF-09`).
    pub dart_side_effects: VecDeque<PolicySideEffect>,
    /// Separate bounded sample queue NEVER drained by Dart; drained exclusively
    /// by `ParfaitImagePipeline` and fed to `FrontDiscovery` / `OriginRefresh`
    /// AFTER releasing `PolicyState`'s mutex (prevents lock re-entry deadlock
    /// and cross-caller starvation).
    pub pipeline_image_samples: VecDeque<(String, ImageRouteSample)>,
    #[cfg(feature = "test-roots")]
    pub extra_roots_der: Vec<Vec<u8>>,
    #[cfg(feature = "test-roots")]
    pub test_tls_port_override: Option<u16>,
}

impl PolicyState {
    pub fn new(config: PolicyConfig) -> Self {
        Self {
            registry: PixivDestinationRegistry::new(config.extra_image_hosts),
            mode: config.mode,
            revision: config.revision,
            pool_epoch: 0,
            rebound_from_initial: false,
            ech_front_host: config.ech_front_host,
            bootstrap_no_sni_enabled: config.bootstrap_no_sni_enabled,
            local_network_blocked_hosts: config
                .local_network_blocked_hosts
                .into_iter()
                .map(|h| h.to_ascii_lowercase())
                .collect(),
            disposed: false,
            image_headers_timeout: config.image_headers_timeout,
            image_idle_timeout: config.image_idle_timeout,
            image_headers_stall: config.image_headers_stall,
            image_body_stall: config.image_body_stall,
            clients: Vec::new(),
            route_memory: HashMap::new(),
            group_memory: HashMap::new(),
            image_scores: ImageRouteScores::new(),
            image_candidate_keys: BTreeSet::new(),
            discovery: ImageRouteDiscoveryState::default(),
            origin_books: HashMap::new(),
            origin_health: HashMap::new(),
            fast_route_seeds: HashMap::new(),
            proven_origins: Vec::new(),
            diagnostics: NetworkDiagnostics::new(config.max_diagnostic_events),
            dart_side_effects: VecDeque::new(),
            pipeline_image_samples: VecDeque::new(),
            #[cfg(feature = "test-roots")]
            extra_roots_der: Vec::new(),
            #[cfg(feature = "test-roots")]
            test_tls_port_override: None,
        }
    }

    pub fn check_usable(&self) -> Result<(), PolicyError> {
        if self.disposed {
            return Err(PolicyError::Disposed);
        }
        Ok(())
    }

    pub fn revision_matches(&self, rev: &NetworkRevision) -> bool {
        rev.value == self.revision.value
            && (rev.network_identity == self.revision.network_identity
                || (self.rebound_from_initial && rev.is_initial()))
    }

    pub fn check_not_local_blocked(&self, host: &str) -> Result<(), PolicyError> {
        let lower = host.to_ascii_lowercase();
        if self.local_network_blocked_hosts.contains(&lower) {
            return Err(PolicyError::LocalNetworkBlocked(host.to_owned()));
        }
        Ok(())
    }

    pub fn set_mode(&mut self, mode: NetworkMode) {
        if self.mode == mode {
            return;
        }
        self.mode = mode;
        self.forget_routes();
    }

    /// Re-keys `0/initial` in place when the first real online network identity
    /// arrives (`NET-19`), preserving warm pools and route memory.
    ///
    /// Returns `(new_revision, did_rebind_in_place)`.
    pub fn bind_initial_network_identity(&mut self, identity: &str) -> (NetworkRevision, bool) {
        let can_rebind = self.revision.is_initial() && identity != "initial" && identity != "none";
        if !can_rebind {
            return (self.advance_network_revision(Some(identity)), false);
        }
        self.rebound_from_initial = true;
        self.revision = NetworkRevision::new(0, identity);

        for (key, _) in &mut self.clients {
            if key.revision_value == 0 && key.network_identity == "initial" {
                key.network_identity = identity.to_owned();
            }
        }
        for mem in self.route_memory.values_mut() {
            if mem.network_identity == "initial" {
                *mem = mem.with_identity(identity);
            }
        }
        for mem in self.group_memory.values_mut() {
            if mem.network_identity == "initial" {
                *mem = mem.with_identity(identity);
            }
        }
        (self.revision.clone(), true)
    }

    /// Advances the monotonic revision, drops pools and route memory, and resets
    /// per-network image scores/discovery when `network_identity` changes.
    pub fn advance_network_revision(&mut self, network_identity: Option<&str>) -> NetworkRevision {
        let identity = network_identity
            .map(str::to_owned)
            .unwrap_or_else(|| self.revision.network_identity.clone());
        self.rebound_from_initial = false;
        let new_network = identity != self.revision.network_identity;
        if new_network {
            self.image_scores = ImageRouteScores::new();
            self.discovery = ImageRouteDiscoveryState::default();
            self.image_candidate_keys.clear();
        }
        self.revision = NetworkRevision::new(self.revision.value + 1, identity);
        self.forget_routes();
        self.revision.clone()
    }

    pub fn forget_routes(&mut self) {
        self.forget_routes_inner(false);
    }

    fn forget_routes_inner(&mut self, cancel_running: bool) {
        self.pool_epoch = self.pool_epoch.wrapping_add(1);
        for (_, client) in self.clients.drain(..) {
            client.dispose(cancel_running);
        }
        self.route_memory.clear();
        self.group_memory.clear();
        self.origin_books.clear();
        self.origin_health.clear();
    }

    pub fn dispose(&mut self) {
        if self.disposed {
            return;
        }
        self.disposed = true;
        self.forget_routes_inner(true);
    }
}

/// Result of checking the pooled transport client cache under `PolicyState`.
pub(crate) enum ClientLookup {
    Hit(ParfaitTransportClient),
    Build {
        key: ClientPoolKey,
        cfg: ParfaitClientConfig,
        expected_revision: NetworkRevision,
        expected_pool_epoch: u64,
        #[cfg(feature = "test-roots")]
        extra_roots_der: Vec<Vec<u8>>,
    },
}

impl PolicyState {
    pub(crate) fn lookup_or_plan_client(
        &mut self,
        purpose: PixivDestinationPurpose,
        route: &NetworkRoute,
        canonical_host: &str,
    ) -> Result<ClientLookup, PolicyError> {
        self.check_usable()?;
        if !self.revision_matches(&route.revision) {
            return Err(PolicyError::StaleRevision);
        }
        if let Some(pos) = self
            .clients
            .iter()
            .position(|(k, _)| k.matches(&self.revision, route, canonical_host, purpose))
        {
            let entry = self.clients.remove(pos);
            let client = entry.1.clone();
            self.clients.push(entry);
            return Ok(ClientLookup::Hit(client));
        }

        let cfg = transport_config_for(route, canonical_host, purpose)?;
        let key = ClientPoolKey::from_parts(&self.revision, route, canonical_host, purpose);
        Ok(ClientLookup::Build {
            key,
            cfg,
            expected_revision: self.revision.clone(),
            expected_pool_epoch: self.pool_epoch,
            #[cfg(feature = "test-roots")]
            extra_roots_der: self.extra_roots_der.clone(),
        })
    }

    pub(crate) fn build_transport_client_unlocked(
        cfg: ParfaitClientConfig,
        #[cfg(feature = "test-roots")] extra_roots_der: &[Vec<u8>],
    ) -> Result<ParfaitTransportClient, PolicyError> {
        #[cfg(feature = "test-roots")]
        let res = if extra_roots_der.is_empty() {
            ParfaitTransportClient::new(cfg)
        } else {
            ParfaitTransportClient::new_with_extra_roots(cfg, extra_roots_der)
        };
        #[cfg(not(feature = "test-roots"))]
        let res = ParfaitTransportClient::new(cfg);
        res.map_err(|e| PolicyError::Transport(classify_transport_error(&e), e.to_string()))
    }

    pub(crate) fn install_built_client(
        &mut self,
        mut key: ClientPoolKey,
        expected_revision: NetworkRevision,
        expected_pool_epoch: u64,
        client: ParfaitTransportClient,
    ) -> Result<ParfaitTransportClient, PolicyError> {
        if self.disposed
            || self.pool_epoch != expected_pool_epoch
            || !self.revision_matches(&expected_revision)
        {
            client.dispose(self.disposed);
            self.check_usable()?;
            return Err(PolicyError::StaleRevision);
        }
        if expected_revision.is_initial()
            && self.rebound_from_initial
            && key.revision_value == 0
            && key.network_identity == "initial"
        {
            key.network_identity = self.revision.network_identity.clone();
        }
        if let Some(pos) = self.clients.iter().position(|(k, _)| k == &key) {
            let entry = self.clients.remove(pos);
            let existing = entry.1.clone();
            self.clients.push(entry);
            client.dispose(false);
            return Ok(existing);
        }
        self.clients.push((key, client.clone()));
        while self.clients.len() > MAX_POOLED_CLIENTS {
            let (_, evicted) = self.clients.remove(0);
            evicted.dispose(false);
        }
        Ok(client)
    }

    /// Returns a pooled [`ParfaitTransportClient`] for `(purpose, route, canonical_host)`.
    pub fn client_for(
        &mut self,
        purpose: PixivDestinationPurpose,
        route: &NetworkRoute,
        canonical_host: &str,
    ) -> Result<ParfaitTransportClient, PolicyError> {
        match self.lookup_or_plan_client(purpose, route, canonical_host)? {
            ClientLookup::Hit(client) => Ok(client),
            ClientLookup::Build {
                key,
                cfg,
                expected_revision,
                expected_pool_epoch,
                #[cfg(feature = "test-roots")]
                extra_roots_der,
            } => {
                let client = Self::build_transport_client_unlocked(
                    cfg,
                    #[cfg(feature = "test-roots")]
                    &extra_roots_der,
                )?;
                self.install_built_client(key, expected_revision, expected_pool_epoch, client)
            }
        }
    }

    pub fn has_strict_route_memory(&self, host: &str, now_ms: i64) -> bool {
        self.route_memory.get(host).is_some_and(|m| {
            m.is_usable(now_ms, &self.revision.network_identity)
                && m.kind != NetworkRouteKind::Direct
        })
    }

    pub fn remembered_route_kind(&self, host: &str, now_ms: i64) -> Option<NetworkRouteKind> {
        let mem = self.route_memory.get(host)?;
        if !mem.is_usable(now_ms, &self.revision.network_identity) {
            return None;
        }
        Some(mem.kind)
    }

    pub fn remembered_route(&mut self, host: &str, now_ms: i64) -> Option<NetworkRoute> {
        let usable = self
            .route_memory
            .get(host)
            .is_some_and(|m| m.is_usable(now_ms, &self.revision.network_identity));
        if !usable {
            self.route_memory.remove(host);
            return None;
        }
        self.route_memory
            .get(host)
            .map(|m| m.route_for(&self.revision))
    }

    pub fn effective_route_snapshot(&self, now_ms: i64) -> BTreeMap<String, NetworkRouteKind> {
        let mut out = BTreeMap::new();
        for (host, mem) in &self.route_memory {
            if mem.is_usable(now_ms, &self.revision.network_identity) {
                out.insert(host.clone(), mem.kind);
            }
        }
        out
    }

    pub fn remembered_group_route_kind(
        &mut self,
        purpose: PixivDestinationPurpose,
        host: &str,
        now_ms: i64,
    ) -> Option<NetworkRouteKind> {
        let group = route_group_for(purpose, host);
        let usable = self
            .group_memory
            .get(&group)
            .is_some_and(|m| m.is_usable(now_ms, &self.revision.network_identity));
        if !usable {
            self.group_memory.remove(&group);
            return None;
        }
        self.group_memory.get(&group).map(|m| m.kind)
    }

    pub fn seed_persisted_group_kinds(&mut self, kinds: &[(String, String)], now_ms: i64) {
        if self.disposed {
            return;
        }
        for (group_raw, kind_raw) in kinds {
            let Some(group) = RouteGroup::from_str_name(group_raw) else {
                continue;
            };
            if self.group_memory.contains_key(&group) {
                continue;
            }
            let Some(kind) = route_kind_from_name(kind_raw) else {
                continue;
            };
            if !is_group_preference(group, kind) {
                continue;
            }
            self.group_memory.insert(
                group,
                RouteGroupMemory {
                    kind,
                    ttl_ms: DEFAULT_ROUTE_MEMORY_TTL_MS,
                    created_at_ms: now_ms,
                    network_identity: self.revision.network_identity.clone(),
                },
            );
        }
    }

    pub fn remember_route(
        &mut self,
        host: &str,
        route: &NetworkRoute,
        purpose: PixivDestinationPurpose,
        now_ms: i64,
    ) -> Option<PolicySideEffect> {
        if route_group_for(purpose, host) == RouteGroup::Image {
            return None;
        }
        if route.kind != NetworkRouteKind::Direct && route.address.is_none() {
            return None;
        }
        let existing = self.route_memory.get(host);
        let keep_ech_created = route.kind == NetworkRouteKind::Ech
            && existing.is_some_and(|e| {
                e.kind == NetworkRouteKind::Ech && e.matches_route(route, &self.revision)
            });
        let created_at_ms = if keep_ech_created {
            existing.map(|e| e.created_at_ms).unwrap_or(now_ms)
        } else {
            now_ms
        };
        let ttl_ms = route.ttl_ms.unwrap_or(DEFAULT_ROUTE_MEMORY_TTL_MS);
        self.route_memory.insert(
            host.to_owned(),
            HostRouteMemory {
                address: route.address,
                kind: route.kind,
                dns_source: route.dns_source,
                ttl_ms,
                created_at_ms,
                network_identity: self.revision.network_identity.clone(),
                ech_config: route.ech_config.clone(),
            },
        );

        let group = route_group_for(purpose, host);
        let mut effect = None;
        if route.kind == NetworkRouteKind::Direct {
            self.group_memory.remove(&group);
        } else if is_group_preference(group, route.kind) {
            let current = self.group_memory.get(&group);
            let keep_group_created = route.kind == NetworkRouteKind::Ech
                && current.is_some_and(|c| {
                    c.kind == NetworkRouteKind::Ech
                        && c.network_identity == self.revision.network_identity
                });
            let group_created = if keep_group_created {
                current.map(|c| c.created_at_ms).unwrap_or(now_ms)
            } else {
                now_ms
            };
            self.group_memory.insert(
                group,
                RouteGroupMemory {
                    kind: route.kind,
                    ttl_ms,
                    created_at_ms: group_created,
                    network_identity: self.revision.network_identity.clone(),
                },
            );
            effect = Some(PolicySideEffect::LearnedGroupKind {
                network_identity: self.revision.network_identity.clone(),
                group,
                kind: route.kind,
            });
        }
        self.trim_route_memory();
        if let Some(ref eff) = effect {
            self.push_dart_side_effect(eff.clone());
        }
        effect
    }

    pub fn invalidate_route_memory(
        &mut self,
        host: &str,
        route: &NetworkRoute,
        purpose: PixivDestinationPurpose,
    ) {
        let should_remove_host = self.route_memory.get(host).is_some_and(|m| {
            m.network_identity == self.revision.network_identity
                && m.matches_route(route, &self.revision)
        });
        if should_remove_host {
            self.route_memory.remove(host);
        }
        let group = route_group_for(purpose, host);
        let should_remove_group = self.group_memory.get(&group).is_some_and(|m| {
            m.kind == route.kind && m.network_identity == self.revision.network_identity
        });
        if should_remove_group {
            self.group_memory.remove(&group);
        }
    }

    pub fn invalidate_group_preference(
        &mut self,
        purpose: PixivDestinationPurpose,
        kind: NetworkRouteKind,
        host: &str,
    ) {
        let group = route_group_for(purpose, host);
        if self
            .group_memory
            .get(&group)
            .is_some_and(|m| m.kind == kind)
        {
            self.group_memory.remove(&group);
        }
    }

    fn trim_route_memory(&mut self) {
        if self.route_memory.len() <= MAX_ROUTE_MEMORY_ENTRIES {
            return;
        }
        let mut by_age: Vec<(String, i64)> = self
            .route_memory
            .iter()
            .map(|(k, v)| (k.clone(), v.created_at_ms))
            .collect();
        by_age.sort_by_key(|(_, created)| *created);
        let excess = self.route_memory.len() - MAX_ROUTE_MEMORY_ENTRIES;
        for (host, _) in by_age.into_iter().take(excess) {
            self.route_memory.remove(&host);
        }
    }

    pub fn seed_fast_route(&mut self, host: &str, address: IpAddr) {
        if self.is_allowed_origin_ip(address) && DOWNLOAD_HOSTS.contains(&host) {
            self.fast_route_seeds.insert(host.to_owned(), address);
        }
    }

    pub(crate) fn is_allowed_origin_ip(&self, ip: IpAddr) -> bool {
        #[cfg(feature = "test-roots")]
        if self.test_tls_port_override.is_some() && ip.is_loopback() {
            return true;
        }
        is_public_network_ip(ip)
    }

    pub fn remember_proven_origins(&mut self, addresses: Vec<IpAddr>) {
        if self.disposed {
            return;
        }
        self.proven_origins = addresses
            .into_iter()
            .filter(|ip| self.is_allowed_origin_ip(*ip))
            .collect();
        self.origin_books.clear();
    }

    pub fn origin_route_for(
        &mut self,
        host: &str,
        preferred_first: Option<IpAddr>,
        now_ms: i64,
    ) -> NetworkRoute {
        if !self.origin_books.contains_key(host) {
            let first = preferred_first
                .or_else(|| self.fast_route_seeds.get(host).copied())
                .or_else(|| {
                    DOWNLOAD_HOSTS
                        .contains(&host)
                        .then_some(DEFAULT_BOOTSTRAP_ORIGIN)
                });
            let mut ordered = Vec::new();
            if let Some(ip) = first {
                if self.is_allowed_origin_ip(ip) {
                    ordered.push(ip);
                }
            }
            for &ip in &self.proven_origins {
                if self.is_allowed_origin_ip(ip) && !ordered.contains(&ip) {
                    ordered.push(ip);
                }
            }
            for ip in BUILT_IN_ORIGIN_ADDRESSES {
                if !ordered.contains(&ip) {
                    ordered.push(ip);
                }
            }
            let health = self.origin_health.entry(host.to_owned()).or_default();
            let book = OriginBook::new(ordered, health, now_ms);
            self.origin_books.insert(host.to_owned(), book);
        }
        let ip = self
            .origin_books
            .get(host)
            .and_then(OriginBook::current)
            .unwrap_or(DEFAULT_BOOTSTRAP_ORIGIN);
        NetworkRoute::bootstrap_no_sni(
            self.revision.clone(),
            ip,
            DnsSource::Doh,
            Some(DEFAULT_ROUTE_MEMORY_TTL_MS),
        )
    }

    pub fn current_candidate(&self, route: &NetworkRoute) -> Option<String> {
        if self.disposed || !self.revision_matches(&route.revision) {
            return None;
        }
        route.image_candidate()
    }

    pub fn record_image_route_sample(
        &mut self,
        network_identity: &str,
        sample: ImageRouteSample,
        now_ms: i64,
    ) {
        if !self.disposed && network_identity == self.revision.network_identity {
            self.image_scores.record(&sample, now_ms);
        }
        self.push_pipeline_image_sample(network_identity.to_owned(), sample.clone());
        self.push_dart_side_effect(PolicySideEffect::ImageSample {
            network_identity: network_identity.to_owned(),
            sample,
        });
    }

    pub fn note_image_route_ranges(
        &mut self,
        network_identity: &str,
        candidate: &str,
        served: bool,
    ) {
        if !self.disposed && network_identity == self.revision.network_identity {
            self.image_scores.note_ranges(candidate, served);
        }
        self.push_dart_side_effect(PolicySideEffect::ImageRangeNote {
            network_identity: network_identity.to_owned(),
            candidate: candidate.to_owned(),
            served,
        });
    }

    pub fn image_route_failed(&mut self, host: &str, route: &NetworkRoute, now_ms: i64) {
        if let Some(candidate) = self.current_candidate(route) {
            let identity = route.revision.network_identity.clone();
            let sample = ImageRouteSample::failure(candidate, now_ms);
            self.record_image_route_sample(&identity, sample, now_ms);
        }
        if route.kind == NetworkRouteKind::BootstrapNoSni {
            if let Some(ip) = route.address {
                let health = self.origin_health.entry(host.to_owned()).or_default();
                health.failed(ip, now_ms);
                if let Some(book) = self.origin_books.get_mut(host) {
                    book.moved_off(ip, health, now_ms);
                }
            }
        }
    }

    pub fn image_route_loaded(&mut self, host: &str, route: &NetworkRoute) {
        if route.kind == NetworkRouteKind::BootstrapNoSni {
            if let Some(ip) = route.address {
                if let Some(health) = self.origin_health.get_mut(host) {
                    health.served(ip);
                }
            }
        }
    }

    pub fn current_image_route_scores(&mut self, now_ms: i64) -> BTreeMap<String, ImageRouteScore> {
        let all = self.image_scores.snapshot(now_ms);
        if self.image_candidate_keys.is_empty() {
            return all;
        }
        all.into_iter()
            .filter(|(k, _)| self.image_candidate_keys.contains(k))
            .collect()
    }

    pub fn image_route_standings(&mut self, now_ms: i64) -> Vec<ImageRouteStanding> {
        let scores: BTreeMap<String, ImageRouteScore> = self
            .current_image_route_scores(now_ms)
            .into_iter()
            .filter(|(_, s)| s.weight > 0.0)
            .collect();
        let fronts: Vec<&String> = scores
            .keys()
            .filter(|k| k.as_str() != ORIGIN_CANDIDATE_KEY)
            .collect();
        let chosen = self.image_scores.chosen().map(str::to_owned);
        let mut standings: Vec<ImageRouteStanding> = scores
            .iter()
            .map(|(candidate, score)| {
                let cloudflare = if candidate == ORIGIN_CANDIDATE_KEY {
                    None
                } else {
                    fronts
                        .iter()
                        .position(|f| *f == candidate)
                        .map(|i| (i + 1) as u32)
                };
                let colo = candidate
                    .strip_prefix("ech:")
                    .and_then(|addr| self.discovery.colos.get(addr))
                    .cloned();
                ImageRouteStanding {
                    cloudflare,
                    colo,
                    cost: score.cost,
                    failure_share: score.failure_share,
                    in_use: chosen.as_deref() == Some(candidate.as_str()),
                }
            })
            .collect();
        standings.sort_by(|a, b| a.cost.total_cmp(&b.cost));
        standings
    }

    pub fn update_discovery(
        &mut self,
        network_identity: &str,
        fronts: Vec<IpAddr>,
        colos: HashMap<String, String>,
    ) {
        if !self.disposed && network_identity == self.revision.network_identity {
            self.discovery = ImageRouteDiscoveryState { fronts, colos };
        }
    }

    pub fn record_failure(
        &mut self,
        host: &str,
        purpose: PixivDestinationPurpose,
        route: &NetworkRoute,
        failure: NetworkFailureKind,
        latency_ms: u64,
        capability: &str,
    ) {
        self.diagnostics.record(NetworkDiagnosticEvent {
            host: host.to_owned(),
            purpose,
            route: route.kind,
            ip_family: route.ip_family(),
            dns_source: route.dns_source,
            failure,
            latency_ms,
            revision: route.revision.clone(),
            capability: capability.to_owned(),
        });
    }

    pub(crate) fn push_dart_side_effect(&mut self, effect: PolicySideEffect) {
        if self.dart_side_effects.len() >= MAX_DART_SIDE_EFFECTS {
            self.dart_side_effects.pop_front();
        }
        self.dart_side_effects.push_back(effect);
    }

    pub(crate) fn push_pipeline_image_sample(
        &mut self,
        network_identity: String,
        sample: ImageRouteSample,
    ) {
        if self.pipeline_image_samples.len() >= MAX_PIPELINE_IMAGE_SAMPLES {
            self.pipeline_image_samples.pop_front();
        }
        self.pipeline_image_samples
            .push_back((network_identity, sample));
    }

    pub fn drain_side_effects(&mut self) -> Vec<PolicySideEffect> {
        self.dart_side_effects.drain(..).collect()
    }

    pub fn drain_pipeline_image_samples(&mut self) -> Vec<(String, ImageRouteSample)> {
        self.pipeline_image_samples.drain(..).collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bind_initial_identity_rekeys_clients_and_memory_in_place() {
        let mut state = PolicyState::new(PolicyConfig::default());
        let initial = state.revision.clone();
        let route = NetworkRoute::direct(initial.clone());
        let client = state
            .client_for(PixivDestinationPurpose::AppApi, &route, "app-api.pixiv.net")
            .unwrap();
        state.remember_route(
            "app-api.pixiv.net",
            &NetworkRoute::doh_real_sni(
                initial,
                IpAddr::V4(Ipv4Addr::new(104, 18, 10, 118)),
                DnsSource::Doh,
                Some(60_000),
            ),
            PixivDestinationPurpose::AppApi,
            1_000,
        );

        let (rebound, did_rebind) = state.bind_initial_network_identity("wifi:abc");
        assert!(did_rebind);
        assert_eq!(rebound, NetworkRevision::new(0, "wifi:abc"));
        assert!(
            !client.is_disposed(),
            "warm pool must stay open on NET-19 rebind"
        );
        assert_eq!(state.clients.len(), 1);
        assert_eq!(state.clients[0].0.revision_value, 0);
        assert_eq!(state.clients[0].0.network_identity, "wifi:abc");
        assert!(state.has_strict_route_memory("app-api.pixiv.net", 2_000));
        assert_eq!(
            state.remembered_group_route_kind(
                PixivDestinationPurpose::AppApi,
                "app-api.pixiv.net",
                2_000
            ),
            Some(NetworkRouteKind::DohRealSni)
        );

        // Subsequent identity change advances revision and closes pool.
        let next = state.bind_initial_network_identity("mobile:46001").0;
        assert_eq!(next, NetworkRevision::new(1, "mobile:46001"));
        assert!(client.is_disposed());
        assert!(state.route_memory.is_empty());
    }

    #[test]
    fn retry_eligibility_allows_nosni_cert_mismatch_and_blocks_post_timeout() {
        assert!(is_retry_eligible(
            false,
            NetworkFailureKind::CertificateMismatch,
            NetworkRouteKind::NoSni
        ));
        assert!(!is_retry_eligible(
            true,
            NetworkFailureKind::CertificateMismatch,
            NetworkRouteKind::Direct
        ));
        assert!(!is_retry_eligible(
            true,
            NetworkFailureKind::CertificateMismatch,
            NetworkRouteKind::BootstrapNoSni
        ));
        assert!(is_retry_eligible(
            true,
            NetworkFailureKind::Timeout,
            NetworkRouteKind::Ech
        ));
        assert!(!is_retry_eligible(
            false,
            NetworkFailureKind::Timeout,
            NetworkRouteKind::Ech
        ));
    }

    #[test]
    fn origin_health_skips_failing_proven_address_but_never_builtin() {
        let mut health = OriginHealth::default();
        let proven = IpAddr::V4(Ipv4Addr::new(1, 2, 3, 4));
        let builtin = BUILT_IN_ORIGIN_ADDRESSES[0];
        let now = 10_000;

        for _ in 0..5 {
            health.failed(builtin, now);
        }
        assert!(!health.skips(builtin, now));

        health.failed(proven, now);
        health.failed(proven, now);
        assert!(!health.skips(proven, now));
        health.served(proven);
        health.failed(proven, now);
        assert!(!health.skips(proven, now));
        health.failed(proven, now);
        health.failed(proven, now);
        assert!(health.skips(proven, now));
        assert!(!health.skips(proven, now + ORIGIN_SKIP_FOR_MS));
    }

    #[test]
    fn install_built_client_rejects_pool_epoch_change_and_rekeys_initial_rebind() {
        let mut state = PolicyState::new(PolicyConfig::default());
        let initial = state.revision.clone();
        let route = NetworkRoute::direct(initial);

        // Plan a client build before mode switch / forget_routes.
        let ClientLookup::Build {
            key,
            cfg,
            expected_revision,
            expected_pool_epoch,
            #[cfg(feature = "test-roots")]
            extra_roots_der,
        } = state
            .lookup_or_plan_client(PixivDestinationPurpose::AppApi, &route, "app-api.pixiv.net")
            .unwrap()
        else {
            panic!("expected Build on cold cache");
        };
        let built = PolicyState::build_transport_client_unlocked(
            cfg,
            #[cfg(feature = "test-roots")]
            &extra_roots_der,
        )
        .unwrap();

        // Pool clear (e.g. set_mode/forget_routes) bumps pool_epoch while revision stays 0/initial.
        state.forget_routes();
        let Err(err) =
            state.install_built_client(key, expected_revision, expected_pool_epoch, built.clone())
        else {
            panic!("expected StaleRevision after pool_epoch bump");
        };
        assert!(matches!(err, PolicyError::StaleRevision));
        assert!(built.is_disposed());
        assert!(state.clients.is_empty());

        // Plan another client build on 0/initial, then rebind in place before install.
        let ClientLookup::Build {
            key,
            cfg,
            expected_revision,
            expected_pool_epoch,
            #[cfg(feature = "test-roots")]
            extra_roots_der,
        } = state
            .lookup_or_plan_client(PixivDestinationPurpose::AppApi, &route, "app-api.pixiv.net")
            .unwrap()
        else {
            panic!("expected Build after pool clear");
        };
        assert_eq!(key.revision_value, 0);
        assert_eq!(key.network_identity, "initial");
        let built2 = PolicyState::build_transport_client_unlocked(
            cfg,
            #[cfg(feature = "test-roots")]
            &extra_roots_der,
        )
        .unwrap();
        let (rebound, did_rebind) = state.bind_initial_network_identity("wifi:abc");
        assert!(did_rebind);
        let installed = state
            .install_built_client(key, expected_revision, expected_pool_epoch, built2)
            .unwrap();
        assert!(!installed.is_disposed());
        assert_eq!(state.clients.len(), 1);
        assert_eq!(state.clients[0].0.revision_value, 0);
        assert_eq!(state.clients[0].0.network_identity, "wifi:abc");
        // Subsequent lookup under rebound revision hits the exact same client.
        let rebound_route = NetworkRoute::direct(rebound);
        assert!(matches!(
            state
                .lookup_or_plan_client(
                    PixivDestinationPurpose::AppApi,
                    &rebound_route,
                    "app-api.pixiv.net"
                )
                .unwrap(),
            ClientLookup::Hit(_)
        ));
    }

    #[test]
    fn origin_book_handles_empty_addresses_without_panicking() {
        let health = OriginHealth::default();
        let mut empty = OriginBook::new(Vec::new(), &health, 1_000);
        assert_eq!(empty.current(), None);
        empty.moved_off(DEFAULT_BOOTSTRAP_ORIGIN, &health, 1_000);
        assert_eq!(empty.current(), None);

        let ip = IpAddr::V4(Ipv4Addr::new(210, 140, 139, 200));
        let single = OriginBook::new(vec![ip], &health, 1_000);
        assert_eq!(single.current(), Some(ip));
    }

    #[test]
    fn dual_side_effect_queues_are_independent_and_bounded() {
        let mut state = PolicyState::new(PolicyConfig::default());
        let overflow = MAX_DART_SIDE_EFFECTS + 25;
        for i in 0..overflow {
            state.record_image_route_sample(
                "initial",
                ImageRouteSample::load("origin", 10_000, 50_000, 64_000, i as i64),
                i as i64,
            );
        }
        assert_eq!(state.dart_side_effects.len(), MAX_DART_SIDE_EFFECTS);
        assert_eq!(
            state.pipeline_image_samples.len(),
            MAX_PIPELINE_IMAGE_SAMPLES
        );

        // Draining Dart persistence queue MUST NOT drain pipeline_image_samples.
        let dart_drained = state.drain_side_effects();
        assert_eq!(dart_drained.len(), MAX_DART_SIDE_EFFECTS);
        assert!(state.dart_side_effects.is_empty());
        assert_eq!(
            state.pipeline_image_samples.len(),
            MAX_PIPELINE_IMAGE_SAMPLES
        );
        // Oldest entries were evicted on overflow, retaining the newest `MAX_*` items.
        if let Some(PolicySideEffect::ImageSample { sample, .. }) = dart_drained.first() {
            assert_eq!(sample.at_ms, 25);
        } else {
            panic!("expected ImageSample");
        }

        // Pipeline queue independently delivers all retained samples.
        let pipe_drained = state.drain_pipeline_image_samples();
        assert_eq!(pipe_drained.len(), MAX_PIPELINE_IMAGE_SAMPLES);
        assert_eq!(pipe_drained.first().unwrap().1.at_ms, 25);
        assert!(state.pipeline_image_samples.is_empty());
    }

    #[tokio::test]
    async fn policy_state_dispose_cancels_running_requests_on_pooled_clients() {
        use tokio::net::TcpListener;

        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
        let port = listener.local_addr().unwrap().port();
        // Accept TCP and hold it open forever so request_bytes stays in flight.
        let accept_task = tokio::spawn(async move {
            let mut held = Vec::new();
            while let Ok((stream, _)) = listener.accept().await {
                held.push(stream);
            }
        });

        let mut state = PolicyState::new(PolicyConfig::default());
        let route = NetworkRoute::direct(state.revision.clone());
        let client = state
            .client_for(PixivDestinationPurpose::AppApi, &route, "127.0.0.1")
            .unwrap();

        let client_for_req = client.clone();
        let req_task = tokio::spawn(async move {
            client_for_req
                .request_bytes(
                    crate::client::TransportRequest {
                        method: "GET".to_owned(),
                        url: format!("http://127.0.0.1:{port}/hang"),
                        headers: Vec::new(),
                        body: Vec::new(),
                    },
                    None,
                )
                .await
        });

        tokio::time::sleep(Duration::from_millis(50)).await;
        // Disposing PolicyState must call `client.dispose(true)` so the in-flight
        // request cancels immediately instead of hanging until timeout.
        state.dispose();
        assert!(client.is_disposed());

        let err = tokio::time::timeout(Duration::from_secs(1), req_task)
            .await
            .expect("in-flight request must cancel promptly on PolicyState::dispose")
            .unwrap()
            .unwrap_err();
        assert_eq!(err, TransportError::Cancel);
        accept_task.abort();
    }
}
