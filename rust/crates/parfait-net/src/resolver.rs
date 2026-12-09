//! Flutter-free DoH (RFC 8484) + ECH HTTPS RR + System secure DNS resolvers
//! (`NET-02`, `NET-03`, `NET-13`, `NET-17`, `NET-19`).
//!
//! Built directly on [`ParfaitTransportClient`] (`hyper` + `rustls` WebPKI) and
//! `parfait-core::net::{dns,destination}` so the same resolver stack powers
//! Flutter FFI, `parfait-cli`, and headless Rust tests.

use std::collections::{BTreeSet, HashMap};
use std::fmt;
use std::future::Future;
use std::net::{IpAddr, Ipv4Addr};
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, AtomicU16, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use parfait_core::net::destination::is_public_network_ip;
use parfait_core::net::dns::{
    decode_response, ech_config_from_https_rdata, encode_query, ipv4_hints_from_https_rdata,
    DNS_TYPE_A, DNS_TYPE_HTTPS,
};
use tokio::sync::watch;
use tokio_util::sync::CancellationToken;

use crate::client::{
    HttpVersionMode, ParfaitClientConfig, ParfaitTransportClient, TransportRequest,
};
use crate::error::TransportError;
use crate::tls::TlsPresentation;

const MAX_ADDRESS_CACHE_ENTRIES: usize = 32;
const MAX_ECH_CACHE_ENTRIES: usize = 16;

/// Injectable wall-clock provider returning epoch milliseconds (supports virtual clocks in tests).
pub type Clock = Arc<dyn Fn() -> i64 + Send + Sync>;

/// Returns the default wall-clock millisecond provider.
pub fn system_clock() -> Clock {
    Arc::new(|| {
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0)
    })
}

/// Boxed future alias for async resolver trait methods.
pub type BoxFuture<'a, T> = Pin<Box<dyn Future<Output = T> + Send + 'a>>;

/// Monotonically increasing identity for socket and DNS pools (`NET-19`).
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct NetworkRevision {
    pub value: i64,
    pub network_identity: String,
}

impl Default for NetworkRevision {
    fn default() -> Self {
        Self::initial()
    }
}

impl NetworkRevision {
    pub fn initial() -> Self {
        Self {
            value: 0,
            network_identity: "initial".to_owned(),
        }
    }

    pub fn new(value: i64, network_identity: impl Into<String>) -> Self {
        Self {
            value,
            network_identity: network_identity.into(),
        }
    }

    pub fn is_initial(&self) -> bool {
        self.value == 0 && self.network_identity == "initial"
    }
}

impl fmt::Display for NetworkRevision {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}/{}", self.value, self.network_identity)
    }
}

/// DNS provenance recorded in routes and diagnostics (`NET-13`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum DnsSource {
    None,
    System,
    Doh,
}

impl DnsSource {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::None => "none",
            Self::System => "system",
            Self::Doh => "doh",
        }
    }
}

/// Validated public IP resolution answer bound to a [`NetworkRevision`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ResolvedHost {
    pub host: String,
    pub addresses: Vec<IpAddr>,
    pub dns_source: DnsSource,
    pub revision: NetworkRevision,
    pub ttl: Duration,
}

/// Validated ECH config list + clamped TTL + optional `ipv4hint` front addresses.
#[derive(Clone, PartialEq, Eq)]
pub struct EchConfigResult {
    pub ech_config: Vec<u8>,
    pub ttl: Duration,
    pub front_addresses: Vec<IpAddr>,
}

impl fmt::Debug for EchConfigResult {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("EchConfigResult")
            .field("ech_len", &self.ech_config.len())
            .field("ttl_ms", &self.ttl.as_millis())
            .field("front_count", &self.front_addresses.len())
            .finish()
    }
}

/// Structured, secret-free resolver error taxonomy (`NET-13`, `NET-17`).
#[derive(Clone, PartialEq, Eq)]
pub enum ResolverError {
    InvalidName,
    InvalidEndpoint,
    LocalNetworkBlocked(String),
    Cancelled,
    Timeout,
    Resolution(String),
    Disposed,
}

impl fmt::Debug for ResolverError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidName => f.write_str("InvalidName"),
            Self::InvalidEndpoint => f.write_str("InvalidEndpoint"),
            Self::LocalNetworkBlocked(host) => {
                f.debug_tuple("LocalNetworkBlocked").field(host).finish()
            }
            Self::Cancelled => f.write_str("Cancelled"),
            Self::Timeout => f.write_str("Timeout"),
            Self::Resolution(msg) => f.debug_tuple("Resolution").field(msg).finish(),
            Self::Disposed => f.write_str("Disposed"),
        }
    }
}

impl fmt::Display for ResolverError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidName => f.write_str("unsafe DNS name"),
            Self::InvalidEndpoint => f.write_str("invalid DoH endpoint"),
            Self::LocalNetworkBlocked(host) => {
                write!(f, "local network access blocked for {host}")
            }
            Self::Cancelled => f.write_str("resolution cancelled"),
            Self::Timeout => f.write_str("resolution timed out"),
            Self::Resolution(msg) => f.write_str(msg),
            Self::Disposed => f.write_str("resolver is disposed"),
        }
    }
}

impl std::error::Error for ResolverError {}

/// Default A/AAAA DoH endpoints (Cloudflare anycast + Google DNS).
pub fn default_doh_endpoints() -> Vec<String> {
    vec![
        "https://1dot1dot1dot1.cloudflare-dns.com/dns-query".to_owned(),
        "https://dns.google/dns-query".to_owned(),
    ]
}

/// Default HTTPS-RR ECH endpoints (AliDNS reachable inside the wall + Cloudflare fallback).
pub fn default_ech_doh_endpoints() -> Vec<String> {
    vec![
        "https://dns.alidns.com/dns-query".to_owned(),
        "https://1dot1dot1dot1.cloudflare-dns.com/dns-query".to_owned(),
    ]
}

/// Bootstrap-free static IP map for built-in DoH endpoint hostnames (`NET-03`).
pub fn default_doh_host_overrides() -> HashMap<String, Vec<IpAddr>> {
    let cf = vec![
        IpAddr::V4(Ipv4Addr::new(104, 16, 248, 249)),
        IpAddr::V4(Ipv4Addr::new(104, 16, 249, 249)),
    ];
    let mut map = HashMap::new();
    map.insert("1dot1dot1dot1.cloudflare-dns.com".to_owned(), cf.clone());
    map.insert("cloudflare-dns.com".to_owned(), cf);
    map.insert(
        "dns.google".to_owned(),
        vec![
            IpAddr::V4(Ipv4Addr::new(8, 8, 8, 8)),
            IpAddr::V4(Ipv4Addr::new(8, 8, 4, 4)),
        ],
    );
    map.insert(
        "dns.alidns.com".to_owned(),
        vec![
            IpAddr::V4(Ipv4Addr::new(223, 5, 5, 5)),
            IpAddr::V4(Ipv4Addr::new(223, 6, 6, 6)),
        ],
    );
    map
}

/// Validates a canonical lowercase ASCII DNS hostname (rejects IP literals, trailing dot, IDN).
pub fn validate_dns_name(host: &str) -> Result<(), ResolverError> {
    if host.is_empty()
        || host.ends_with('.')
        || !host.is_ascii()
        || host.bytes().any(|b| b.is_ascii_uppercase())
        || host.parse::<IpAddr>().is_ok()
    {
        return Err(ResolverError::InvalidName);
    }
    Ok(())
}

/// Whether `raw_host` names localhost, loopback (`127/8`, `::1`, `::ffff:127/104`),
/// or unspecified (`0/8`, `::`, `::ffff:0/104`) (`NET-17`).
pub fn is_loopback_or_localhost_host(raw_host: &str) -> bool {
    let trimmed = raw_host.trim().to_ascii_lowercase();
    let host = trimmed
        .strip_prefix('[')
        .and_then(|s| s.strip_suffix(']'))
        .unwrap_or(&trimmed);
    if host.is_empty() || host == "localhost" || host.ends_with(".localhost") {
        return true;
    }
    let Ok(ip) = host.parse::<IpAddr>() else {
        return false;
    };
    match ip {
        IpAddr::V4(v4) => {
            let first = v4.octets()[0];
            v4.is_loopback() || first == 127 || first == 0
        }
        IpAddr::V6(v6) => {
            if v6.is_loopback() || v6.is_unspecified() {
                return true;
            }
            if let Some(mapped) = v6.to_ipv4_mapped() {
                let first = mapped.octets()[0];
                return mapped.is_loopback() || first == 127 || first == 0;
            }
            false
        }
    }
}

fn is_valid_ascii_dns_host(host: &str) -> bool {
    if host.is_empty() || host.len() > 253 || host.starts_with('.') || host.ends_with('.') {
        return false;
    }
    let mut label_count = 0usize;
    for label in host.split('.') {
        label_count += 1;
        if label.is_empty() || label.len() > 63 {
            return false;
        }
        let bytes = label.as_bytes();
        let first = bytes[0];
        let last = bytes[bytes.len() - 1];
        if !(first.is_ascii_lowercase() || first.is_ascii_digit())
            || !(last.is_ascii_lowercase() || last.is_ascii_digit())
        {
            return false;
        }
        if !bytes
            .iter()
            .all(|&b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
        {
            return false;
        }
    }
    label_count >= 2
}

/// Validates a DoH endpoint URL per `NET-17`: `https://`, no control chars/userinfo/fragment,
/// non-loopback/localhost host, and valid ASCII DNS hostname or IP literal.
///
/// Returns `(trimmed_url, lowercase_host_without_brackets)`.
pub fn validate_doh_endpoint_url(raw: &str) -> Result<(String, String), ResolverError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.bytes().any(|b| b <= 0x20 || b == 0x7f) {
        return Err(ResolverError::InvalidEndpoint);
    }
    if trimmed.contains('#') {
        return Err(ResolverError::InvalidEndpoint);
    }
    let Some((scheme, rest)) = trimmed.split_once("://") else {
        return Err(ResolverError::InvalidEndpoint);
    };
    if !scheme.eq_ignore_ascii_case("https") {
        return Err(ResolverError::InvalidEndpoint);
    }
    let authority = rest.split(['/', '?']).next().unwrap_or("");
    if authority.is_empty() || authority.contains('@') {
        return Err(ResolverError::InvalidEndpoint);
    }

    let raw_host = if let Some(after_open) = authority.strip_prefix('[') {
        let Some((v6_host, after_close)) = after_open.split_once(']') else {
            return Err(ResolverError::InvalidEndpoint);
        };
        if !after_close.is_empty() {
            let Some(port_str) = after_close.strip_prefix(':') else {
                return Err(ResolverError::InvalidEndpoint);
            };
            if port_str.parse::<u16>().ok().filter(|&p| p > 0).is_none() {
                return Err(ResolverError::InvalidEndpoint);
            }
        }
        v6_host
    } else if let Some((h, port_str)) = authority.rsplit_once(':') {
        if h.contains(':') {
            return Err(ResolverError::InvalidEndpoint);
        }
        if port_str.parse::<u16>().ok().filter(|&p| p > 0).is_none() {
            return Err(ResolverError::InvalidEndpoint);
        }
        h
    } else {
        authority
    };

    if raw_host.is_empty() || !raw_host.is_ascii() {
        return Err(ResolverError::InvalidEndpoint);
    }
    let host = raw_host.to_ascii_lowercase();
    if is_loopback_or_localhost_host(&host) {
        return Err(ResolverError::InvalidEndpoint);
    }
    let is_ip = host.parse::<IpAddr>().is_ok();
    if !is_ip && !is_valid_ascii_dns_host(&host) {
        return Err(ResolverError::InvalidEndpoint);
    }
    Ok((trimmed.to_owned(), host))
}

/// Abstract wire transport for RFC 8484 DoH POSTs (default: [`ParfaitDohTransport`]).
pub trait DohWireTransport: Send + Sync {
    fn post_dns(
        &self,
        endpoint_url: String,
        payload: Vec<u8>,
        timeout: Duration,
        max_response_bytes: usize,
    ) -> BoxFuture<'_, Result<(u16, Vec<u8>), ResolverError>>;

    fn dispose(&self) {}
}

/// Production DoH transport backed by [`ParfaitTransportClient`] (zero `dart:io`).
pub struct ParfaitDohTransport {
    client: ParfaitTransportClient,
}

impl ParfaitDohTransport {
    pub fn new(
        host_overrides: HashMap<String, Vec<IpAddr>>,
        connect_timeout: Duration,
    ) -> Result<Self, ResolverError> {
        let client = ParfaitTransportClient::new(ParfaitClientConfig {
            http_version: HttpVersionMode::Negotiate,
            tls: TlsPresentation::RealSni,
            dns_overrides: host_overrides,
            connect_timeout: Some(connect_timeout),
            timeout: None,
        })
        .map_err(|e| ResolverError::Resolution(e.to_string()))?;
        Ok(Self { client })
    }

    #[cfg(feature = "test-roots")]
    pub fn new_with_extra_roots(
        host_overrides: HashMap<String, Vec<IpAddr>>,
        connect_timeout: Duration,
        extra_roots_der: &[Vec<u8>],
    ) -> Result<Self, ResolverError> {
        let client = ParfaitTransportClient::new_with_extra_roots(
            ParfaitClientConfig {
                http_version: HttpVersionMode::Negotiate,
                tls: TlsPresentation::RealSni,
                dns_overrides: host_overrides,
                connect_timeout: Some(connect_timeout),
                timeout: None,
            },
            extra_roots_der,
        )
        .map_err(|e| ResolverError::Resolution(e.to_string()))?;
        Ok(Self { client })
    }
}

impl DohWireTransport for ParfaitDohTransport {
    fn post_dns(
        &self,
        endpoint_url: String,
        payload: Vec<u8>,
        timeout: Duration,
        max_response_bytes: usize,
    ) -> BoxFuture<'_, Result<(u16, Vec<u8>), ResolverError>> {
        let client = self.client.clone();
        Box::pin(async move {
            let cancel = CancellationToken::new();
            let req = TransportRequest {
                method: "POST".to_owned(),
                url: endpoint_url,
                headers: vec![
                    (
                        "content-type".to_owned(),
                        "application/dns-message".to_owned(),
                    ),
                    ("accept".to_owned(), "application/dns-message".to_owned()),
                    ("accept-encoding".to_owned(), "identity".to_owned()),
                ],
                body: payload,
            };
            let work = async {
                let mut stream = client
                    .request_stream(req, Some(cancel.clone()))
                    .await
                    .map_err(map_transport_to_resolver_error)?;
                let status = stream.head.status_code;
                let mut body = Vec::new();
                while let Some(chunk) = stream
                    .next_chunk()
                    .await
                    .map_err(map_transport_to_resolver_error)?
                {
                    if body.len().saturating_add(chunk.len()) > max_response_bytes {
                        cancel.cancel();
                        return Err(ResolverError::Resolution(
                            "DoH response too large".to_owned(),
                        ));
                    }
                    body.extend_from_slice(&chunk);
                }
                Ok((status, body))
            };
            match tokio::time::timeout(timeout, work).await {
                Ok(res) => res,
                Err(_) => {
                    cancel.cancel();
                    Err(ResolverError::Timeout)
                }
            }
        })
    }

    fn dispose(&self) {
        self.client.dispose(true);
    }
}

fn map_transport_to_resolver_error(err: TransportError) -> ResolverError {
    match err {
        TransportError::Timeout(_) => ResolverError::Timeout,
        TransportError::Cancel => ResolverError::Cancelled,
        TransportError::ClientDisposed => ResolverError::Disposed,
        other => ResolverError::Resolution(other.to_string()),
    }
}

/// Common trait implemented by [`DohResolver`] and [`SystemSecureResolver`].
pub trait SecureResolver: Send + Sync {
    fn resolve(
        &self,
        host: String,
        revision: NetworkRevision,
        cancel: Option<CancellationToken>,
    ) -> BoxFuture<'_, Result<ResolvedHost, ResolverError>>;

    fn supports_ech(&self) -> bool {
        false
    }

    fn lookup_ech_config(
        &self,
        _front_host: String,
        _revision: NetworkRevision,
        _cancel: Option<CancellationToken>,
    ) -> BoxFuture<'_, Result<EchConfigResult, ResolverError>> {
        Box::pin(async {
            Err(ResolverError::Resolution(
                "resolver does not support ECH HTTPS RR".to_owned(),
            ))
        })
    }

    fn cached_ech_config(
        &self,
        _front_host: &str,
        _revision: &NetworkRevision,
    ) -> Option<EchConfigResult> {
        None
    }

    fn seed_ech_config(
        &self,
        _front_host: &str,
        _revision: &NetworkRevision,
        _result: EchConfigResult,
    ) {
    }

    fn rebind_initial_identity(&self, _identity: &str) {}

    fn dispose(&self) {}
}

/// System DNS resolver backed by `tokio::net::lookup_host`, filtered to public IPs (`NET-02`).
#[derive(Clone)]
pub struct SystemSecureResolver {
    pub lookup_timeout: Duration,
}

impl Default for SystemSecureResolver {
    fn default() -> Self {
        Self {
            lookup_timeout: Duration::from_secs(8),
        }
    }
}

impl SystemSecureResolver {
    pub fn new(lookup_timeout: Duration) -> Self {
        Self { lookup_timeout }
    }
}

impl SecureResolver for SystemSecureResolver {
    fn resolve(
        &self,
        host: String,
        revision: NetworkRevision,
        cancel: Option<CancellationToken>,
    ) -> BoxFuture<'_, Result<ResolvedHost, ResolverError>> {
        let timeout = self.lookup_timeout;
        Box::pin(async move {
            validate_dns_name(&host)?;
            let token = cancel.unwrap_or_default();
            if token.is_cancelled() {
                return Err(ResolverError::Cancelled);
            }
            let lookup_fut = tokio::time::timeout(timeout, tokio::net::lookup_host((&*host, 443)));
            let addrs = tokio::select! {
                biased;
                _ = token.cancelled() => return Err(ResolverError::Cancelled),
                res = lookup_fut => match res {
                    Ok(Ok(iter)) => iter,
                    Ok(Err(err)) => return Err(ResolverError::Resolution(format!("system DNS failed: {err}"))),
                    Err(_) => return Err(ResolverError::Timeout),
                },
            };
            let mut safe = Vec::new();
            for sock in addrs {
                let ip = sock.ip();
                if is_public_network_ip(ip) && !safe.contains(&ip) {
                    safe.push(ip);
                }
            }
            if safe.is_empty() {
                return Err(ResolverError::Resolution(
                    "no public DNS address".to_owned(),
                ));
            }
            Ok(ResolvedHost {
                host,
                addresses: safe,
                dns_source: DnsSource::System,
                revision,
                ttl: Duration::from_secs(30),
            })
        })
    }
}

/// Configuration for [`DohResolver`].
#[derive(Clone)]
pub struct DohResolverConfig {
    pub endpoint_urls: Vec<String>,
    pub ech_endpoint_urls: Vec<String>,
    pub host_overrides: HashMap<String, Vec<IpAddr>>,
    pub blocked_hosts: BTreeSet<String>,
    pub max_response_bytes: usize,
    pub min_ttl: Duration,
    pub max_ttl: Duration,
    pub request_timeout: Duration,
    pub max_addresses: usize,
    pub endpoint_failure_window: Duration,
}

impl Default for DohResolverConfig {
    fn default() -> Self {
        Self {
            endpoint_urls: default_doh_endpoints(),
            ech_endpoint_urls: default_ech_doh_endpoints(),
            host_overrides: default_doh_host_overrides(),
            blocked_hosts: BTreeSet::new(),
            max_response_bytes: 64 * 1024,
            min_ttl: Duration::from_secs(5),
            max_ttl: Duration::from_secs(600),
            request_timeout: Duration::from_secs(8),
            max_addresses: 8,
            endpoint_failure_window: Duration::from_secs(30),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
struct DnsCacheKey {
    host: String,
    revision: NetworkRevision,
}

impl DnsCacheKey {
    fn is_initial(&self) -> bool {
        self.revision.is_initial()
    }
}

#[derive(Clone)]
struct TimedCacheEntry<T> {
    result: T,
    created_at_ms: i64,
    ttl_ms: i64,
}

impl<T> TimedCacheEntry<T> {
    fn is_usable(&self, now_ms: i64) -> bool {
        now_ms >= self.created_at_ms && (now_ms - self.created_at_ms) < self.ttl_ms
    }
}

type FlightRx<T> = watch::Receiver<Option<Result<T, ResolverError>>>;

struct CacheSlot<T> {
    max_entries: usize,
    cache: HashMap<DnsCacheKey, TimedCacheEntry<T>>,
    inflight: HashMap<DnsCacheKey, FlightRx<T>>,
}

impl<T: Clone> CacheSlot<T> {
    fn new(max_entries: usize) -> Self {
        Self {
            max_entries,
            cache: HashMap::new(),
            inflight: HashMap::new(),
        }
    }

    fn get_fresh(&mut self, key: &DnsCacheKey, now_ms: i64) -> Option<T> {
        let usable = self.cache.get(key).is_some_and(|e| e.is_usable(now_ms));
        if !usable {
            self.cache.remove(key);
            return None;
        }
        self.cache.get(key).map(|e| e.result.clone())
    }

    fn remember(&mut self, key: DnsCacheKey, result: T, now_ms: i64, ttl: Duration) {
        let ttl_ms = ttl.as_millis().min(i64::MAX as u128) as i64;
        self.cache.insert(
            key,
            TimedCacheEntry {
                result,
                created_at_ms: now_ms,
                ttl_ms,
            },
        );
        self.cache.retain(|_, entry| entry.is_usable(now_ms));
        if self.cache.len() <= self.max_entries {
            return;
        }
        let mut by_age: Vec<(DnsCacheKey, i64)> = self
            .cache
            .iter()
            .map(|(k, v)| (k.clone(), v.created_at_ms))
            .collect();
        by_age.sort_by_key(|(_, created)| *created);
        let remove_count = self.cache.len().saturating_sub(self.max_entries);
        for (k, _) in by_age.into_iter().take(remove_count) {
            self.cache.remove(&k);
        }
    }

    fn rebind_initial(
        &mut self,
        rebound: &NetworkRevision,
        rebind_value: impl Fn(T, &NetworkRevision) -> T,
    ) {
        let cache_keys: Vec<DnsCacheKey> = self
            .cache
            .keys()
            .filter(|k| k.is_initial())
            .cloned()
            .collect();
        for old_key in cache_keys {
            if let Some(entry) = self.cache.remove(&old_key) {
                let new_key = DnsCacheKey {
                    host: old_key.host,
                    revision: rebound.clone(),
                };
                self.cache.insert(
                    new_key,
                    TimedCacheEntry {
                        result: rebind_value(entry.result, rebound),
                        created_at_ms: entry.created_at_ms,
                        ttl_ms: entry.ttl_ms,
                    },
                );
            }
        }
        let inflight_keys: Vec<DnsCacheKey> = self
            .inflight
            .keys()
            .filter(|k| k.is_initial())
            .cloned()
            .collect();
        for old_key in inflight_keys {
            if let Some(rx) = self.inflight.remove(&old_key) {
                let new_key = DnsCacheKey {
                    host: old_key.host,
                    revision: rebound.clone(),
                };
                self.inflight.insert(new_key, rx);
            }
        }
    }

    fn clear(&mut self) {
        self.cache.clear();
        self.inflight.clear();
    }
}

struct DohState {
    endpoint_cursor: usize,
    ech_endpoint_cursor: usize,
    endpoint_failed_at_ms: HashMap<String, i64>,
    rebound_initial_identity: Option<String>,
    address_slot: CacheSlot<ResolvedHost>,
    ech_slot: CacheSlot<EchConfigResult>,
}

impl DohState {
    fn effective_revision(&self, rev: &NetworkRevision) -> NetworkRevision {
        if let Some(ref identity) = self.rebound_initial_identity {
            if rev.is_initial() {
                return NetworkRevision::new(0, identity.clone());
            }
        }
        rev.clone()
    }

    fn is_endpoint_healthy(&self, endpoint: &str, now_ms: i64, window_ms: i64) -> bool {
        match self.endpoint_failed_at_ms.get(endpoint) {
            None => true,
            Some(&failed_at) => now_ms.saturating_sub(failed_at) >= window_ms,
        }
    }
}

/// RFC 8484 DoH + ECH HTTPS-RR resolver with TTL caching, in-flight coalescing,
/// endpoint circuit breaker, and `NET-19` initial-identity rebinding.
pub struct DohResolver {
    config: DohResolverConfig,
    transport: Arc<dyn DohWireTransport>,
    clock: Clock,
    state: Arc<Mutex<DohState>>,
    disposed: Arc<AtomicBool>,
    next_query_id: Arc<AtomicU16>,
}

impl DohResolver {
    pub fn new(config: DohResolverConfig) -> Result<Self, ResolverError> {
        let transport = Arc::new(ParfaitDohTransport::new(
            config.host_overrides.clone(),
            config.request_timeout,
        )?);
        Self::with_transport(config, transport, system_clock())
    }

    pub fn with_transport(
        mut config: DohResolverConfig,
        transport: Arc<dyn DohWireTransport>,
        clock: Clock,
    ) -> Result<Self, ResolverError> {
        if config.endpoint_urls.is_empty() {
            return Err(ResolverError::InvalidEndpoint);
        }
        if config.ech_endpoint_urls.is_empty() {
            config.ech_endpoint_urls = config.endpoint_urls.clone();
        }
        config.blocked_hosts = config
            .blocked_hosts
            .into_iter()
            .map(|h| h.to_ascii_lowercase())
            .collect();
        Ok(Self {
            config,
            transport,
            clock,
            state: Arc::new(Mutex::new(DohState {
                endpoint_cursor: 0,
                ech_endpoint_cursor: 0,
                endpoint_failed_at_ms: HashMap::new(),
                rebound_initial_identity: None,
                address_slot: CacheSlot::new(MAX_ADDRESS_CACHE_ENTRIES),
                ech_slot: CacheSlot::new(MAX_ECH_CACHE_ENTRIES),
            })),
            disposed: Arc::new(AtomicBool::new(false)),
            next_query_id: Arc::new(AtomicU16::new(0)),
        })
    }

    pub fn config(&self) -> &DohResolverConfig {
        &self.config
    }

    fn clamp_ttl(&self, ttl: Duration) -> Duration {
        ttl.clamp(self.config.min_ttl, self.config.max_ttl)
    }

    fn check_usable(&self) -> Result<(), ResolverError> {
        if self.disposed.load(Ordering::Acquire) {
            return Err(ResolverError::Disposed);
        }
        Ok(())
    }

    fn validate_endpoint(&self, endpoint: &str) -> Result<String, ResolverError> {
        let (normalized, host) = validate_doh_endpoint_url(endpoint)?;
        if self.config.blocked_hosts.contains(&host) {
            return Err(ResolverError::LocalNetworkBlocked(host));
        }
        Ok(normalized)
    }

    async fn send_doh_message(
        &self,
        endpoint: &str,
        name: &str,
        qtype: u16,
    ) -> Result<parfait_core::net::dns::DnsResponse, ResolverError> {
        let endpoint_url = self.validate_endpoint(endpoint)?;
        let id = self.next_query_id.fetch_add(1, Ordering::Relaxed);
        let payload = encode_query(id, name, qtype, true)
            .map_err(|e| ResolverError::Resolution(e.to_string()))?;

        let (status, body) = self
            .transport
            .post_dns(
                endpoint_url,
                payload,
                self.config.request_timeout,
                self.config.max_response_bytes,
            )
            .await?;

        if status != 200 {
            return Err(ResolverError::Resolution(format!(
                "DoH endpoint HTTP {status}"
            )));
        }
        if body.len() > self.config.max_response_bytes {
            return Err(ResolverError::Resolution(
                "DoH response too large".to_owned(),
            ));
        }
        let message =
            decode_response(&body).map_err(|e| ResolverError::Resolution(e.to_string()))?;
        if message.id != id {
            return Err(ResolverError::Resolution(
                "DoH response id mismatch".to_owned(),
            ));
        }
        if message.is_truncated {
            return Err(ResolverError::Resolution(
                "DoH response truncated".to_owned(),
            ));
        }
        if !message.is_ok() {
            return Err(ResolverError::Resolution(format!(
                "DoH rcode {}",
                message.rcode
            )));
        }
        Ok(message)
    }

    fn candidate_endpoints(&self, endpoints: &[String], cursor: usize) -> Vec<String> {
        let now_ms = (self.clock)();
        let window_ms = self
            .config
            .endpoint_failure_window
            .as_millis()
            .min(i64::MAX as u128) as i64;
        let state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        let mut candidates = Vec::with_capacity(endpoints.len());
        for i in 0..endpoints.len() {
            let ep = &endpoints[(cursor + i) % endpoints.len()];
            if state.is_endpoint_healthy(ep, now_ms, window_ms) {
                candidates.push(ep.clone());
            }
        }
        if candidates.is_empty() && !endpoints.is_empty() {
            candidates.push(endpoints[cursor % endpoints.len()].clone());
        }
        candidates
    }

    fn mark_endpoint_healthy(&self, endpoint: &str) {
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        state.endpoint_failed_at_ms.remove(endpoint);
    }

    fn mark_endpoint_failed(&self, endpoint: &str) {
        let now_ms = (self.clock)();
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        state
            .endpoint_failed_at_ms
            .insert(endpoint.to_owned(), now_ms);
    }

    async fn query_address_uncached(
        &self,
        host: &str,
        revision: &NetworkRevision,
    ) -> Result<ResolvedHost, ResolverError> {
        let cursor = self
            .state
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .endpoint_cursor;
        let candidates = self.candidate_endpoints(&self.config.endpoint_urls, cursor);
        let mut last_error: Option<ResolverError> = None;

        for endpoint in candidates {
            match self.query_address_single(&endpoint, host, revision).await {
                Ok(result) => {
                    self.mark_endpoint_healthy(&endpoint);
                    return Ok(result);
                }
                Err(err) => {
                    self.mark_endpoint_failed(&endpoint);
                    last_error = Some(err);
                }
            }
        }
        {
            let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
            state.endpoint_cursor = (cursor + 1) % self.config.endpoint_urls.len();
        }
        Err(last_error
            .unwrap_or_else(|| ResolverError::Resolution("all DoH endpoints failed".to_owned())))
    }

    async fn query_address_single(
        &self,
        endpoint: &str,
        host: &str,
        revision: &NetworkRevision,
    ) -> Result<ResolvedHost, ResolverError> {
        let message = self.send_doh_message(endpoint, host, DNS_TYPE_A).await?;
        let mut addresses = Vec::new();
        let mut min_ttl: Option<u32> = None;
        for answer in &message.answers {
            let Some(ip) = answer.address else {
                continue;
            };
            min_ttl = Some(min_ttl.map_or(answer.ttl, |cur| cur.min(answer.ttl)));
            if !is_public_network_ip(ip) {
                continue;
            }
            if addresses.len() < self.config.max_addresses {
                addresses.push(ip);
            }
        }
        if addresses.is_empty() {
            return Err(ResolverError::Resolution(
                "DoH returned no public address".to_owned(),
            ));
        }
        let ttl = self.clamp_ttl(Duration::from_secs(u64::from(min_ttl.unwrap_or(30))));
        Ok(ResolvedHost {
            host: host.to_owned(),
            addresses,
            dns_source: DnsSource::Doh,
            revision: revision.clone(),
            ttl,
        })
    }

    async fn query_ech_uncached(&self, front_host: &str) -> Result<EchConfigResult, ResolverError> {
        self.check_usable()?;
        let cursor = self
            .state
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .ech_endpoint_cursor;
        let candidates = self.candidate_endpoints(&self.config.ech_endpoint_urls, cursor);
        let mut last_error: Option<ResolverError> = None;

        for endpoint in candidates {
            match self.query_ech_single(&endpoint, front_host).await {
                Ok(result) => {
                    self.mark_endpoint_healthy(&endpoint);
                    return Ok(result);
                }
                Err(err) => {
                    self.mark_endpoint_failed(&endpoint);
                    last_error = Some(err);
                }
            }
        }
        {
            let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
            state.ech_endpoint_cursor = (cursor + 1) % self.config.ech_endpoint_urls.len();
        }
        Err(last_error
            .unwrap_or_else(|| ResolverError::Resolution("all DoH endpoints failed".to_owned())))
    }

    async fn query_ech_single(
        &self,
        endpoint: &str,
        front_host: &str,
    ) -> Result<EchConfigResult, ResolverError> {
        let message = self
            .send_doh_message(endpoint, front_host, DNS_TYPE_HTTPS)
            .await?;
        for answer in &message.answers {
            if answer.rtype != DNS_TYPE_HTTPS {
                continue;
            }
            let Some(ref rdata) = answer.rdata else {
                continue;
            };
            let Ok(Some(ech_config)) = ech_config_from_https_rdata(rdata) else {
                continue;
            };
            if ech_config.is_empty() {
                continue;
            }
            let front_addresses = ipv4_hints_from_https_rdata(rdata)
                .unwrap_or_default()
                .into_iter()
                .map(IpAddr::V4)
                .collect();
            return Ok(EchConfigResult {
                ech_config,
                ttl: self.clamp_ttl(Duration::from_secs(u64::from(answer.ttl))),
                front_addresses,
            });
        }
        Err(ResolverError::Resolution(
            "DoH response has no usable ech SvcParam".to_owned(),
        ))
    }

    fn clone_shared(&self) -> Self {
        Self {
            config: self.config.clone(),
            transport: Arc::clone(&self.transport),
            clock: Arc::clone(&self.clock),
            state: Arc::clone(&self.state),
            disposed: Arc::clone(&self.disposed),
            next_query_id: Arc::clone(&self.next_query_id),
        }
    }

    async fn await_flight<T: Clone>(
        mut rx: FlightRx<T>,
        cancel: Option<CancellationToken>,
    ) -> Result<T, ResolverError> {
        let token = cancel.unwrap_or_default();
        tokio::select! {
            biased;
            _ = token.cancelled() => Err(ResolverError::Cancelled),
            res = rx.wait_for(|v| v.is_some()) => match res {
                Ok(guard) => guard.clone().unwrap_or(Err(ResolverError::Disposed)),
                Err(_) => Err(ResolverError::Disposed),
            },
        }
    }
}

impl SecureResolver for DohResolver {
    fn resolve(
        &self,
        host: String,
        revision: NetworkRevision,
        cancel: Option<CancellationToken>,
    ) -> BoxFuture<'_, Result<ResolvedHost, ResolverError>> {
        Box::pin(async move {
            validate_dns_name(&host)?;
            self.check_usable()?;
            if cancel.as_ref().is_some_and(CancellationToken::is_cancelled) {
                return Err(ResolverError::Cancelled);
            }

            let now_ms = (self.clock)();
            let rx = {
                let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
                let eff_rev = state.effective_revision(&revision);
                let key = DnsCacheKey {
                    host: host.clone(),
                    revision: eff_rev,
                };
                if let Some(cached) = state.address_slot.get_fresh(&key, now_ms) {
                    return Ok(cached);
                }
                if let Some(existing) = state.address_slot.inflight.get(&key) {
                    existing.clone()
                } else {
                    let (tx, rx) = watch::channel(None);
                    state.address_slot.inflight.insert(key.clone(), rx.clone());
                    let resolver = self.clone_shared();
                    let key_for_task = key.clone();
                    tokio::spawn(async move {
                        let res = resolver
                            .query_address_uncached(&key_for_task.host, &key_for_task.revision)
                            .await;
                        let final_res = {
                            let mut state =
                                resolver.state.lock().unwrap_or_else(|e| e.into_inner());
                            let eff_rev = state.effective_revision(&key_for_task.revision);
                            let eff_key = DnsCacheKey {
                                host: key_for_task.host.clone(),
                                revision: eff_rev.clone(),
                            };
                            let rebound_res = res.map(|mut resolved| {
                                resolved.revision = eff_rev;
                                resolved
                            });
                            if let Ok(ref resolved) = rebound_res {
                                if !resolver.disposed.load(Ordering::Acquire) {
                                    let now = (resolver.clock)();
                                    state.address_slot.remember(
                                        eff_key.clone(),
                                        resolved.clone(),
                                        now,
                                        resolved.ttl,
                                    );
                                }
                            }
                            state.address_slot.inflight.remove(&key_for_task);
                            state.address_slot.inflight.remove(&eff_key);
                            rebound_res
                        };
                        let _ = tx.send(Some(final_res));
                    });
                    rx
                }
            };
            Self::await_flight(rx, cancel).await
        })
    }

    fn supports_ech(&self) -> bool {
        true
    }

    fn lookup_ech_config(
        &self,
        front_host: String,
        revision: NetworkRevision,
        cancel: Option<CancellationToken>,
    ) -> BoxFuture<'_, Result<EchConfigResult, ResolverError>> {
        Box::pin(async move {
            validate_dns_name(&front_host)?;
            self.check_usable()?;
            if cancel.as_ref().is_some_and(CancellationToken::is_cancelled) {
                return Err(ResolverError::Cancelled);
            }

            let now_ms = (self.clock)();
            let rx = {
                let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
                let eff_rev = state.effective_revision(&revision);
                let key = DnsCacheKey {
                    host: front_host.clone(),
                    revision: eff_rev,
                };
                if let Some(cached) = state.ech_slot.get_fresh(&key, now_ms) {
                    return Ok(cached);
                }
                if let Some(existing) = state.ech_slot.inflight.get(&key) {
                    existing.clone()
                } else {
                    let (tx, rx) = watch::channel(None);
                    state.ech_slot.inflight.insert(key.clone(), rx.clone());
                    let resolver = self.clone_shared();
                    let key_for_task = key.clone();
                    tokio::spawn(async move {
                        let res = resolver.query_ech_uncached(&key_for_task.host).await;
                        {
                            let mut state =
                                resolver.state.lock().unwrap_or_else(|e| e.into_inner());
                            let eff_rev = state.effective_revision(&key_for_task.revision);
                            let eff_key = DnsCacheKey {
                                host: key_for_task.host.clone(),
                                revision: eff_rev,
                            };
                            if let Ok(ref ech) = res {
                                if !resolver.disposed.load(Ordering::Acquire) {
                                    let now = (resolver.clock)();
                                    state.ech_slot.remember(
                                        eff_key.clone(),
                                        ech.clone(),
                                        now,
                                        ech.ttl,
                                    );
                                }
                            }
                            state.ech_slot.inflight.remove(&key_for_task);
                            state.ech_slot.inflight.remove(&eff_key);
                        }
                        let _ = tx.send(Some(res));
                    });
                    rx
                }
            };
            Self::await_flight(rx, cancel).await
        })
    }

    fn cached_ech_config(
        &self,
        front_host: &str,
        revision: &NetworkRevision,
    ) -> Option<EchConfigResult> {
        if self.disposed.load(Ordering::Acquire) {
            return None;
        }
        let now_ms = (self.clock)();
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        let key = DnsCacheKey {
            host: front_host.to_owned(),
            revision: state.effective_revision(revision),
        };
        state.ech_slot.get_fresh(&key, now_ms)
    }

    fn seed_ech_config(
        &self,
        front_host: &str,
        revision: &NetworkRevision,
        result: EchConfigResult,
    ) {
        if self.disposed.load(Ordering::Acquire) || result.ech_config.is_empty() {
            return;
        }
        let now_ms = (self.clock)();
        let ttl = result.ttl;
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        let key = DnsCacheKey {
            host: front_host.to_owned(),
            revision: state.effective_revision(revision),
        };
        state.ech_slot.remember(key, result, now_ms, ttl);
    }

    fn rebind_initial_identity(&self, identity: &str) {
        if self.disposed.load(Ordering::Acquire) || identity == "initial" {
            return;
        }
        let rebound = NetworkRevision::new(0, identity);
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        state.rebound_initial_identity = Some(identity.to_owned());
        state
            .address_slot
            .rebind_initial(&rebound, |mut resolved, rev| {
                resolved.revision = rev.clone();
                resolved
            });
        state.ech_slot.rebind_initial(&rebound, |ech, _| ech);
    }

    fn dispose(&self) {
        if self.disposed.swap(true, Ordering::AcqRel) {
            return;
        }
        {
            let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
            state.address_slot.clear();
            state.ech_slot.clear();
        }
        self.transport.dispose();
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::AtomicI64;
    use tokio::sync::Notify;

    use super::*;

    fn build_a_response(id: u16, host: &str, ip: [u8; 4], ttl: u32, rcode: u8) -> Vec<u8> {
        let mut out = Vec::new();
        out.extend_from_slice(&id.to_be_bytes());
        let flags = 0x8180u16 | u16::from(rcode & 0x0f);
        out.extend_from_slice(&flags.to_be_bytes());
        out.extend_from_slice(&1u16.to_be_bytes()); // qd
        out.extend_from_slice(&(if rcode == 0 { 1u16 } else { 0u16 }).to_be_bytes()); // an
        out.extend_from_slice(&0u16.to_be_bytes());
        out.extend_from_slice(&0u16.to_be_bytes());
        for label in host.split('.') {
            out.push(label.len() as u8);
            out.extend_from_slice(label.as_bytes());
        }
        out.push(0);
        out.extend_from_slice(&DNS_TYPE_A.to_be_bytes());
        out.extend_from_slice(&1u16.to_be_bytes());
        if rcode == 0 {
            out.extend_from_slice(&[0xc0, 0x0c]);
            out.extend_from_slice(&DNS_TYPE_A.to_be_bytes());
            out.extend_from_slice(&1u16.to_be_bytes());
            out.extend_from_slice(&ttl.to_be_bytes());
            out.extend_from_slice(&4u16.to_be_bytes());
            out.extend_from_slice(&ip);
        }
        out
    }

    fn build_https_ech_response(
        id: u16,
        host: &str,
        ech_bytes: &[u8],
        hint: [u8; 4],
        ttl: u32,
    ) -> Vec<u8> {
        let mut rdata = Vec::new();
        rdata.extend_from_slice(&1u16.to_be_bytes()); // priority
        rdata.push(0); // target "."
                       // key 4 ipv4hint
        rdata.extend_from_slice(&4u16.to_be_bytes());
        rdata.extend_from_slice(&4u16.to_be_bytes());
        rdata.extend_from_slice(&hint);
        // key 5 ech
        rdata.extend_from_slice(&5u16.to_be_bytes());
        rdata.extend_from_slice(&(ech_bytes.len() as u16).to_be_bytes());
        rdata.extend_from_slice(ech_bytes);

        let mut out = Vec::new();
        out.extend_from_slice(&id.to_be_bytes());
        out.extend_from_slice(&0x8180u16.to_be_bytes());
        out.extend_from_slice(&1u16.to_be_bytes());
        out.extend_from_slice(&1u16.to_be_bytes());
        out.extend_from_slice(&0u16.to_be_bytes());
        out.extend_from_slice(&0u16.to_be_bytes());
        for label in host.split('.') {
            out.push(label.len() as u8);
            out.extend_from_slice(label.as_bytes());
        }
        out.push(0);
        out.extend_from_slice(&DNS_TYPE_HTTPS.to_be_bytes());
        out.extend_from_slice(&1u16.to_be_bytes());
        out.extend_from_slice(&[0xc0, 0x0c]);
        out.extend_from_slice(&DNS_TYPE_HTTPS.to_be_bytes());
        out.extend_from_slice(&1u16.to_be_bytes());
        out.extend_from_slice(&ttl.to_be_bytes());
        out.extend_from_slice(&(rdata.len() as u16).to_be_bytes());
        out.extend_from_slice(&rdata);
        out
    }

    struct ScriptedDohTransport {
        calls: Mutex<Vec<String>>,
        gate: Option<Arc<Notify>>,
        fail_hosts: BTreeSet<String>,
        ttl: u32,
        ip: [u8; 4],
    }

    impl DohWireTransport for ScriptedDohTransport {
        fn post_dns(
            &self,
            endpoint_url: String,
            payload: Vec<u8>,
            _timeout: Duration,
            _max_response_bytes: usize,
        ) -> BoxFuture<'_, Result<(u16, Vec<u8>), ResolverError>> {
            Box::pin(async move {
                self.calls.lock().unwrap().push(endpoint_url.clone());
                if let Some(ref gate) = self.gate {
                    gate.notified().await;
                }
                if self.fail_hosts.iter().any(|h| endpoint_url.contains(h)) {
                    return Ok((503, Vec::new()));
                }
                let q = decode_response(&payload).unwrap();
                let question = q.question.unwrap();
                if question.qtype == DNS_TYPE_HTTPS {
                    Ok((
                        200,
                        build_https_ech_response(
                            q.id,
                            &question.name,
                            &[0x00, 0x04, 0xfe, 0x0d],
                            [104, 18, 10, 118],
                            self.ttl,
                        ),
                    ))
                } else {
                    Ok((
                        200,
                        build_a_response(q.id, &question.name, self.ip, self.ttl, 0),
                    ))
                }
            })
        }
    }

    #[tokio::test]
    async fn doh_coalesces_concurrent_lookups_and_isolates_cancellation() {
        let gate = Arc::new(Notify::new());
        let transport = Arc::new(ScriptedDohTransport {
            calls: Mutex::new(Vec::new()),
            gate: Some(Arc::clone(&gate)),
            fail_hosts: BTreeSet::new(),
            ttl: 60,
            ip: [1, 1, 1, 1],
        });
        let cfg = DohResolverConfig {
            endpoint_urls: vec!["https://1.1.1.1/dns-query".to_owned()],
            ech_endpoint_urls: vec!["https://1.1.1.1/dns-query".to_owned()],
            ..DohResolverConfig::default()
        };
        let resolver = DohResolver::with_transport(cfg, transport.clone(), system_clock()).unwrap();
        let rev = NetworkRevision::initial();

        let cancel_a = CancellationToken::new();
        let f_a = resolver.resolve(
            "app-api.pixiv.net".into(),
            rev.clone(),
            Some(cancel_a.clone()),
        );
        let f_b = resolver.resolve("app-api.pixiv.net".into(), rev.clone(), None);
        let f_c = resolver.resolve("app-api.pixiv.net".into(), rev.clone(), None);

        tokio::pin!(f_a);
        tokio::pin!(f_b);
        tokio::pin!(f_c);

        // Drive until flight is parked on gate.
        let (res_a, res_b, res_c) = tokio::join!(
            async {
                tokio::task::yield_now().await;
                cancel_a.cancel();
                f_a.await
            },
            async {
                tokio::time::sleep(Duration::from_millis(10)).await;
                gate.notify_waiters();
                f_b.await
            },
            f_c,
        );

        assert_eq!(res_a, Err(ResolverError::Cancelled));
        assert_eq!(
            res_b.unwrap().addresses,
            vec![IpAddr::V4(Ipv4Addr::new(1, 1, 1, 1))]
        );
        assert_eq!(
            res_c.unwrap().addresses,
            vec![IpAddr::V4(Ipv4Addr::new(1, 1, 1, 1))]
        );
        assert_eq!(transport.calls.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn doh_circuit_breaker_ttl_clamp_blocked_hosts_and_rebind_initial_identity() {
        let now = Arc::new(AtomicI64::new(1_000_000));
        let now_clone = Arc::clone(&now);
        let clock: Clock = Arc::new(move || now_clone.load(Ordering::Relaxed));

        let mut fail_hosts = BTreeSet::new();
        fail_hosts.insert("1.1.1.1".to_owned());
        let transport = Arc::new(ScriptedDohTransport {
            calls: Mutex::new(Vec::new()),
            gate: None,
            fail_hosts,
            ttl: 99_999,
            ip: [8, 8, 8, 8],
        });

        let mut blocked = BTreeSet::new();
        blocked.insert("192.168.1.2".to_owned());
        let cfg = DohResolverConfig {
            endpoint_urls: vec![
                "https://192.168.1.2/dns-query".to_owned(),
                "https://1.1.1.1/dns-query".to_owned(),
                "https://8.8.8.8/dns-query".to_owned(),
            ],
            ech_endpoint_urls: vec!["https://8.8.8.8/dns-query".to_owned()],
            blocked_hosts: blocked,
            ..DohResolverConfig::default()
        };
        let resolver = DohResolver::with_transport(cfg, transport.clone(), clock).unwrap();
        let initial = NetworkRevision::initial();

        // First call skips blocked 192.168.1.2 (zero wire call), fails 1.1.1.1, succeeds on 8.8.8.8.
        let r1 = resolver
            .resolve("app-api.pixiv.net".into(), initial.clone(), None)
            .await
            .unwrap();
        assert_eq!(r1.addresses, vec![IpAddr::V4(Ipv4Addr::new(8, 8, 8, 8))]);
        assert_eq!(r1.ttl, Duration::from_secs(600)); // clamped to max_ttl
        assert_eq!(
            *transport.calls.lock().unwrap(),
            vec![
                "https://1.1.1.1/dns-query".to_owned(),
                "https://8.8.8.8/dns-query".to_owned()
            ]
        );

        // Second host skips 1.1.1.1 while in failure window.
        let _ = resolver
            .resolve("i.pximg.net".into(), initial.clone(), None)
            .await
            .unwrap();
        assert_eq!(transport.calls.lock().unwrap().len(), 3);

        // ECH lookup + rebind_initial_identity preserves cache under new identity (NET-19).
        let ech = resolver
            .lookup_ech_config("cloudflare-ech.com".into(), initial, None)
            .await
            .unwrap();
        assert_eq!(ech.ech_config, vec![0x00, 0x04, 0xfe, 0x0d]);
        assert_eq!(
            ech.front_addresses,
            vec![IpAddr::V4(Ipv4Addr::new(104, 18, 10, 118))]
        );
        resolver.rebind_initial_identity("wifi:home");

        let rebound = NetworkRevision::new(0, "wifi:home");
        let cached_addr = resolver
            .resolve("app-api.pixiv.net".into(), rebound.clone(), None)
            .await
            .unwrap();
        assert_eq!(cached_addr.revision, rebound);
        // Callers still passing 0/initial after rebind MUST hit the rebound 0/wifi:home
        // cache with 0 extra wire queries (NET-19).
        let cached_via_initial = resolver
            .resolve("app-api.pixiv.net".into(), NetworkRevision::initial(), None)
            .await
            .unwrap();
        assert_eq!(cached_via_initial.revision, rebound);
        let ech_via_initial = resolver
            .lookup_ech_config(
                "cloudflare-ech.com".into(),
                NetworkRevision::initial(),
                None,
            )
            .await
            .unwrap();
        assert_eq!(ech_via_initial.ech_config, vec![0x00, 0x04, 0xfe, 0x0d]);
        assert!(resolver
            .cached_ech_config("cloudflare-ech.com", &NetworkRevision::initial())
            .is_some());
        assert!(resolver
            .cached_ech_config("cloudflare-ech.com", &rebound)
            .is_some());
        // Seeding with 0/initial after rebind lands under 0/wifi:home.
        resolver.seed_ech_config(
            "seed.example.com",
            &NetworkRevision::initial(),
            EchConfigResult {
                ech_config: vec![0xaa, 0xbb],
                ttl: Duration::from_secs(60),
                front_addresses: Vec::new(),
            },
        );
        assert_eq!(
            resolver
                .cached_ech_config("seed.example.com", &rebound)
                .unwrap()
                .ech_config,
            vec![0xaa, 0xbb]
        );
        assert_eq!(transport.calls.lock().unwrap().len(), 4);

        // Advance past max_ttl (and 30s endpoint_failure_window) -> retries 1.1.1.1
        // once after cooldown expiry, then fails over to 8.8.8.8 (+2 calls = 6).
        now.fetch_add(601_000, Ordering::Relaxed);
        let _ = resolver
            .resolve("app-api.pixiv.net".into(), rebound, None)
            .await
            .unwrap();
        assert_eq!(transport.calls.lock().unwrap().len(), 6);
    }

    #[test]
    fn validates_doh_endpoints_per_net_17() {
        for ok in [
            "https://1.1.1.1/dns-query",
            "https://dns.google/dns-query",
            "https://192.168.1.2:8443/dns-query",
            "https://[2606:4700:4700::1111]/dns-query",
        ] {
            assert!(validate_doh_endpoint_url(ok).is_ok(), "must accept {ok}");
        }
        for bad in [
            "",
            "http://1.1.1.1/dns-query",
            "https://user:pass@1.1.1.1/dns-query",
            "https://1.1.1.1/dns-query#frag",
            "https://127.0.0.1/dns-query",
            "https://[::1]/dns-query",
            "https://[::ffff:127.0.0.1]/dns-query",
            "https://localhost/dns-query",
            "https://sub.localhost/dns-query",
            "https://0.0.0.0/dns-query",
            "https://[::]/dns-query",
            "https://singlelabel/dns-query",
        ] {
            assert!(validate_doh_endpoint_url(bad).is_err(), "must reject {bad}");
        }
    }
}
