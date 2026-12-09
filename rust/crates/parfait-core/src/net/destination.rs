//! Destination allowlists (`NET-02`), IP classification (`NET-17`), and route
//! failure replay rules (`NET-06`).

use std::collections::BTreeSet;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

use super::identity::{ACCOUNTS_HOST, APP_API_HOST, DOWNLOAD_HOSTS, OAUTH_HOST, WEB_HOST};

/// A destination purpose is part of the allowlist decision (`NET-02`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum PixivDestinationPurpose {
    AppApi,
    OAuth,
    AccountsWeb,
    PixivWeb,
    Image,
}

/// High-level compatibility routing mode.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum NetworkMode {
    Automatic,
    CompatPrefer,
    DirectOnly,
}

/// Policy tier = DNS source x TLS presentation (`NET-03`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum NetworkRouteKind {
    Direct,
    Ech,
    DohRealSni,
    NoSni,
    BootstrapNoSni,
}

/// Classified transport/HTTP outcome used by the route ladder (`NET-06`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum NetworkFailureKind {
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

impl NetworkFailureKind {
    /// Whether this failure proves a request may advance to the next route tier (`NET-06`).
    ///
    /// Idempotent requests (`can_replay = true`) also advance on timeout;
    /// non-idempotent requests advance only when nothing reached the server.
    pub const fn is_fallback_eligible(self, can_replay: bool) -> bool {
        match self {
            Self::Dns | Self::Connect | Self::Reset | Self::TlsHandshake => true,
            Self::Timeout => can_replay,
            Self::CertificateMismatch
            | Self::Cancelled
            | Self::Http
            | Self::Auth
            | Self::RateLimit
            | Self::Parse
            | Self::Redirect
            | Self::Unknown => false,
        }
    }
}

/// Exact ASCII HTTPS allowlist for Pixiv origins and configured image mirrors (`NET-02`).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct PixivDestinationRegistry {
    extra_image_hosts: BTreeSet<String>,
}

impl PixivDestinationRegistry {
    pub fn new<I, S>(extra_image_hosts: I) -> Self
    where
        I: IntoIterator<Item = S>,
        S: AsRef<str>,
    {
        Self {
            extra_image_hosts: extra_image_hosts
                .into_iter()
                .map(|h| h.as_ref().to_ascii_lowercase())
                .collect(),
        }
    }

    /// Validates an HTTPS URL and returns its canonical ASCII host if permitted
    /// for `purpose` (`NET-02`).
    pub fn resolve_host(&self, url: &str, purpose: PixivDestinationPurpose) -> Option<String> {
        let host = canonical_https_host(url)?;
        if self.allows(&host, purpose) {
            Some(host)
        } else {
            None
        }
    }

    pub fn allows(&self, canonical_host: &str, purpose: PixivDestinationPurpose) -> bool {
        match purpose {
            PixivDestinationPurpose::AppApi => canonical_host == APP_API_HOST,
            PixivDestinationPurpose::OAuth => canonical_host == OAUTH_HOST,
            PixivDestinationPurpose::AccountsWeb => {
                canonical_host == APP_API_HOST || canonical_host == ACCOUNTS_HOST
            }
            PixivDestinationPurpose::PixivWeb => canonical_host == WEB_HOST,
            PixivDestinationPurpose::Image => {
                DOWNLOAD_HOSTS.contains(&canonical_host)
                    || self.extra_image_hosts.contains(canonical_host)
            }
        }
    }
}

/// Whether `host` on `purpose` is a third-party image mirror rather than a
/// built-in Pixiv image host.
pub fn is_image_mirror(purpose: PixivDestinationPurpose, canonical_host: &str) -> bool {
    purpose == PixivDestinationPurpose::Image && !DOWNLOAD_HOSTS.contains(&canonical_host)
}

/// Extracts a canonical lowercase ASCII HTTPS hostname per `NET-02`.
///
/// Rejects non-HTTPS schemes, empty hosts, userinfo, fragments, non-443 ports,
/// trailing dots, non-ASCII characters (IDN), and IPv4/IPv6 literals.
pub fn canonical_https_host(url: &str) -> Option<String> {
    if url.contains('#') {
        return None;
    }
    let (scheme, rest) = url.split_once("://")?;
    if !scheme.eq_ignore_ascii_case("https") {
        return None;
    }
    let authority = rest.split(['/', '?']).next()?;
    if authority.is_empty() || authority.contains('@') {
        return None;
    }
    // Reject bracketed IPv6 literals or bare IPv6 with multiple colons.
    if authority.starts_with('[') || authority.contains(']') {
        return None;
    }
    let host_part = match authority.split_once(':') {
        Some((host, port)) => {
            if port != "443" {
                return None;
            }
            host
        }
        None => authority,
    };
    if host_part.is_empty() || host_part.ends_with('.') || !host_part.is_ascii() {
        return None;
    }
    if host_part.bytes().any(|b| b.is_ascii_whitespace()) {
        return None;
    }
    let lower = host_part.to_ascii_lowercase();
    if lower.parse::<IpAddr>().is_ok() {
        return None;
    }
    Some(lower)
}

/// Parses raw 4-byte IPv4 or 16-byte IPv6 address bytes into [`IpAddr`].
pub fn ip_from_raw_bytes(raw: &[u8]) -> Option<IpAddr> {
    match raw.len() {
        4 => Some(IpAddr::V4(Ipv4Addr::new(raw[0], raw[1], raw[2], raw[3]))),
        16 => {
            let mut octets = [0u8; 16];
            octets.copy_from_slice(raw);
            Some(IpAddr::V6(Ipv6Addr::from(octets)))
        }
        _ => None,
    }
}

/// Whether Android 17 treats `ip` as a local-network address (`NET-17`).
///
/// Matches RFC 1918, link-local, CGNAT (`100.64/10`), multicast, broadcast,
/// and IPv6 link-local / ULA (`fc00::/7`) / multicast. Loopback returns false.
/// IPv4-mapped IPv6 (`::ffff:a.b.c.d`) is evaluated by its embedded IPv4 part.
pub fn is_local_network_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => is_local_network_v4(v4),
        IpAddr::V6(v6) => {
            if let Some(mapped) = v6.to_ipv4_mapped() {
                return is_local_network_v4(mapped);
            }
            if v6.is_loopback() {
                return false;
            }
            if v6.is_unicast_link_local() || v6.is_multicast() {
                return true;
            }
            (v6.octets()[0] & 0xfe) == 0xfc
        }
    }
}

fn is_local_network_v4(v4: Ipv4Addr) -> bool {
    if v4.is_loopback() {
        return false;
    }
    if v4.is_link_local() || v4.is_multicast() {
        return true;
    }
    let [a, b, c, d] = v4.octets();
    a == 10
        || (a == 172 && (16..=31).contains(&b))
        || (a == 192 && b == 168)
        || (a == 100 && (64..=127).contains(&b))
        || (a == 255 && b == 255 && c == 255 && d == 255)
}

/// Raw-byte entry point for [`is_local_network_ip`]. Returns `false` for invalid lengths.
pub fn is_local_network_raw(raw: &[u8]) -> bool {
    ip_from_raw_bytes(raw).is_some_and(is_local_network_ip)
}

/// Whether `ip` is a routable public internet address allowed as a resolved Pixiv
/// connection target (`NET-02`).
///
/// Rejects loopback, link-local, multicast, unspecified, RFC 1918, CGNAT,
/// documentation ranges, benchmarking ranges, IPv6 ULA (`fc00::/7`), and
/// IPv4-mapped IPv6 (`::ffff:0:0/96`).
pub fn is_public_network_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => {
            if v4.is_loopback() || v4.is_link_local() || v4.is_multicast() {
                return false;
            }
            let [a, b, c, _] = v4.octets();
            if a == 0
                || a == 10
                || a == 127
                || (a == 100 && (64..=127).contains(&b))
                || (a == 169 && b == 254)
                || (a == 172 && (16..=31).contains(&b))
                || (a == 192 && matches!(b, 0 | 2 | 168))
                || (a == 198 && matches!(b, 18 | 19 | 51))
                || (a == 203 && b == 0 && c == 113)
                || a >= 224
            {
                return false;
            }
            true
        }
        IpAddr::V6(v6) => {
            if v6.is_loopback() || v6.is_unicast_link_local() || v6.is_multicast() {
                return false;
            }
            let bytes = v6.octets();
            if bytes.iter().all(|&b| b == 0)
                || (bytes[0] & 0xfe) == 0xfc
                || (bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0d && bytes[3] == 0xb8)
                || v6.to_ipv4_mapped().is_some()
            {
                return false;
            }
            true
        }
    }
}

/// Raw-byte entry point for [`is_public_network_ip`]. Returns `false` for invalid lengths.
pub fn is_public_network_raw(raw: &[u8]) -> bool {
    ip_from_raw_bytes(raw).is_some_and(is_public_network_ip)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn local_network_matches_android_17_vectors() {
        let local = [
            "10.0.0.1",
            "172.16.0.1",
            "172.31.255.255",
            "192.168.1.2",
            "169.254.1.1",
            "100.64.0.1",
            "224.0.0.251",
            "255.255.255.255",
            "fe80::1",
            "fd00::1",
            "ff02::fb",
            "::ffff:192.168.1.2",
        ];
        for s in local {
            let ip: IpAddr = s.parse().unwrap();
            assert!(is_local_network_ip(ip), "expected local: {s}");
        }
        let elsewhere = [
            "127.0.0.1",
            "::1",
            "8.8.8.8",
            "172.32.0.1",
            "100.128.0.1",
            "2606:4700::1",
            "::ffff:8.8.8.8",
            "::ffff:127.0.0.1",
        ];
        for s in elsewhere {
            let ip: IpAddr = s.parse().unwrap();
            assert!(!is_local_network_ip(ip), "expected non-local: {s}");
        }
    }

    #[test]
    fn public_network_rejects_private_reserved_and_ipv4_mapped() {
        for pub_ip in [
            "1.1.1.1",
            "104.18.10.118",
            "210.140.139.129",
            "2606:4700::1",
        ] {
            let ip: IpAddr = pub_ip.parse().unwrap();
            assert!(is_public_network_ip(ip), "expected public: {pub_ip}");
        }
        for non_pub in [
            "0.0.0.1",
            "10.0.0.1",
            "127.0.0.1",
            "100.64.0.1",
            "169.254.1.1",
            "172.16.0.1",
            "192.0.2.1",
            "192.168.1.1",
            "198.18.0.1",
            "198.51.100.1",
            "203.0.113.1",
            "224.0.0.1",
            "::",
            "::1",
            "fe80::1",
            "fc00::1",
            "fd12::1",
            "ff02::1",
            "2001:db8::1",
            "::ffff:104.18.10.118",
        ] {
            let ip: IpAddr = non_pub.parse().unwrap();
            assert!(!is_public_network_ip(ip), "expected non-public: {non_pub}");
        }
    }

    #[test]
    fn destination_registry_enforces_exact_ascii_https_allowlist() {
        let reg = PixivDestinationRegistry::new(["i.pixiv.re"]);
        assert_eq!(
            reg.resolve_host(
                "https://APP-API.PIXIV.NET/v1/illust/detail",
                PixivDestinationPurpose::AppApi
            ),
            Some("app-api.pixiv.net".to_owned())
        );
        assert_eq!(
            reg.resolve_host(
                "https://app-api.pixiv.net:443/v1/illust/detail",
                PixivDestinationPurpose::AppApi
            ),
            Some("app-api.pixiv.net".to_owned())
        );
        assert_eq!(
            reg.resolve_host(
                "https://i.pixiv.re/img-master/a.jpg",
                PixivDestinationPurpose::Image
            ),
            Some("i.pixiv.re".to_owned())
        );
        assert!(is_image_mirror(
            PixivDestinationPurpose::Image,
            "i.pixiv.re"
        ));
        assert!(!is_image_mirror(
            PixivDestinationPurpose::Image,
            "i.pximg.net"
        ));
        // Mirror never gains API/OAuth trust.
        assert!(reg
            .resolve_host(
                "https://i.pixiv.re/auth/token",
                PixivDestinationPurpose::OAuth
            )
            .is_none());
        // Reject HTTP, userinfo, fragment, non-443 port, trailing dot, IP literal, IDN.
        for bad in [
            "http://app-api.pixiv.net/v1",
            "https://user@app-api.pixiv.net/v1",
            "https://app-api.pixiv.net/v1#frag",
            "https://app-api.pixiv.net:8443/v1",
            "https://app-api.pixiv.net./v1",
            "https://104.18.10.118/v1",
            "https://[2606:4700::1]/v1",
            "https://evil-app-api.pixiv.net/v1",
            "https://éxample.pixiv.net/v1",
        ] {
            assert!(
                reg.resolve_host(bad, PixivDestinationPurpose::AppApi)
                    .is_none(),
                "must reject {bad}"
            );
        }
    }

    #[test]
    fn failure_replay_rules_match_net_06() {
        for kind in [
            NetworkFailureKind::Dns,
            NetworkFailureKind::Connect,
            NetworkFailureKind::Reset,
            NetworkFailureKind::TlsHandshake,
        ] {
            assert!(kind.is_fallback_eligible(true));
            assert!(kind.is_fallback_eligible(false));
        }
        assert!(NetworkFailureKind::Timeout.is_fallback_eligible(true));
        assert!(!NetworkFailureKind::Timeout.is_fallback_eligible(false));

        for terminal in [
            NetworkFailureKind::CertificateMismatch,
            NetworkFailureKind::Cancelled,
            NetworkFailureKind::Http,
            NetworkFailureKind::Auth,
            NetworkFailureKind::RateLimit,
            NetworkFailureKind::Parse,
            NetworkFailureKind::Redirect,
            NetworkFailureKind::Unknown,
        ] {
            assert!(!terminal.is_fallback_eligible(true));
            assert!(!terminal.is_fallback_eligible(false));
        }
    }
}
