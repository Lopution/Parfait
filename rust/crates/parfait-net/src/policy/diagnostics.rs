//! Secret-free bounded route diagnostics ring buffer (`NET-13`).
//!
//! Carries only canonical host, purpose, route kind, IP family, DNS source,
//! failure kind, latency, revision, and capability — never URLs, query strings,
//! cookies, tokens, response bodies, or raw IP addresses.

use std::fmt;
use std::net::IpAddr;

use parfait_core::net::destination::{
    NetworkFailureKind, NetworkRouteKind, PixivDestinationPurpose,
};

use crate::resolver::{DnsSource, NetworkRevision};

/// Coarse IP family recorded in diagnostics (never full IP addresses, `NET-13`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum NetworkIpFamily {
    Ipv4,
    Ipv6,
    Unknown,
}

impl NetworkIpFamily {
    pub fn from_ip(ip: Option<IpAddr>) -> Self {
        match ip {
            Some(IpAddr::V4(_)) => Self::Ipv4,
            Some(IpAddr::V6(_)) => Self::Ipv6,
            None => Self::Unknown,
        }
    }

    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Ipv4 => "ipv4",
            Self::Ipv6 => "ipv6",
            Self::Unknown => "unknown",
        }
    }
}

/// One secret-free diagnostic record (`NET-13`).
#[derive(Clone, PartialEq, Eq)]
pub struct NetworkDiagnosticEvent {
    pub host: String,
    pub purpose: PixivDestinationPurpose,
    pub route: NetworkRouteKind,
    pub ip_family: NetworkIpFamily,
    pub dns_source: DnsSource,
    pub failure: NetworkFailureKind,
    pub latency_ms: u64,
    pub revision: NetworkRevision,
    pub capability: String,
}

impl fmt::Debug for NetworkDiagnosticEvent {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("NetworkDiagnosticEvent")
            .field("host", &self.host)
            .field("purpose", &self.purpose)
            .field("route", &self.route)
            .field("ip_family", &self.ip_family)
            .field("dns_source", &self.dns_source)
            .field("failure", &self.failure)
            .field("latency_ms", &self.latency_ms)
            .field("revision_value", &self.revision.value)
            .field("network_identity", &self.revision.network_identity)
            .field("capability", &self.capability)
            .finish()
    }
}

/// Bounded ring buffer of [`NetworkDiagnosticEvent`] entries.
#[derive(Debug, Clone)]
pub struct NetworkDiagnostics {
    max_events: usize,
    events: Vec<NetworkDiagnosticEvent>,
}

impl Default for NetworkDiagnostics {
    fn default() -> Self {
        Self::new(64)
    }
}

impl NetworkDiagnostics {
    pub fn new(max_events: usize) -> Self {
        Self {
            max_events: max_events.max(1),
            events: Vec::new(),
        }
    }

    pub fn record(&mut self, event: NetworkDiagnosticEvent) {
        self.events.push(event);
        if self.events.len() > self.max_events {
            let excess = self.events.len() - self.max_events;
            self.events.drain(0..excess);
        }
    }

    pub fn events(&self) -> &[NetworkDiagnosticEvent] {
        &self.events
    }

    pub fn clear(&mut self) {
        self.events.clear();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn diagnostics_ring_caps_events_and_debug_carries_no_secrets_or_ips() {
        let mut diag = NetworkDiagnostics::new(2);
        for i in 0..4 {
            diag.record(NetworkDiagnosticEvent {
                host: format!("host-{i}.pixiv.net"),
                purpose: PixivDestinationPurpose::AppApi,
                route: NetworkRouteKind::Ech,
                ip_family: NetworkIpFamily::Ipv4,
                dns_source: DnsSource::Doh,
                failure: NetworkFailureKind::Connect,
                latency_ms: 42,
                revision: NetworkRevision::new(i, "wifi:test"),
                capability: "baseline".to_owned(),
            });
        }
        assert_eq!(diag.events().len(), 2);
        assert_eq!(diag.events()[0].host, "host-2.pixiv.net");
        assert_eq!(diag.events()[1].host, "host-3.pixiv.net");

        let rendered = format!("{:?}", diag.events()[0]);
        assert!(rendered.contains("host-2.pixiv.net"));
        assert!(rendered.contains("Ipv4"));
        assert!(!rendered.contains("104."));
        assert!(!rendered.contains("Bearer"));
    }
}
