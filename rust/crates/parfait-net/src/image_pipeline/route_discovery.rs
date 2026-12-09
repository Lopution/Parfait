//! Cloudflare front prefix pool, per-network front discovery state, and
//! non-clobbering discovery memory (`NET-20`).

use std::collections::{BTreeMap, HashMap, HashSet};
use std::net::{IpAddr, Ipv4Addr};
use std::sync::{Arc, Mutex};

/// Random number generator seam for deterministic Cloudflare front sampling.
pub trait FrontRng: Send {
    /// Returns a uniformly distributed integer in `0..bound`.
    ///
    /// Panics if `bound == 0`.
    fn next_u32(&mut self, bound: u32) -> u32;
}

/// Deterministic `SplitMix64` RNG for reproducible tests.
#[derive(Debug, Clone)]
pub struct SeededFrontRng {
    state: u64,
}

impl SeededFrontRng {
    pub const fn new(seed: u64) -> Self {
        Self { state: seed }
    }

    fn next_u64(&mut self) -> u64 {
        self.state = self.state.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = self.state;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^ (z >> 31)
    }
}

impl FrontRng for SeededFrontRng {
    fn next_u32(&mut self, bound: u32) -> u32 {
        assert!(bound > 0, "FrontRng bound must be > 0");
        let bound64 = u64::from(bound);
        let limit = u64::MAX - (u64::MAX % bound64);
        loop {
            let v = self.next_u64();
            if v < limit {
                return (v % bound64) as u32;
            }
        }
    }
}

/// Production RNG seeded from `aws_lc_rs::rand::fill`.
#[derive(Debug)]
pub struct OsFrontRng {
    inner: SeededFrontRng,
}

impl Default for OsFrontRng {
    fn default() -> Self {
        Self::new()
    }
}

impl OsFrontRng {
    pub fn new() -> Self {
        let mut seed_bytes = [0u8; 8];
        if aws_lc_rs::rand::fill(&mut seed_bytes).is_err() {
            // Fallback to pointer + clock entropy if CSPRNG fill ever fails.
            let nanos = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_nanos() as u64)
                .unwrap_or(0x517c_c1b7_2722_0a95);
            seed_bytes = nanos.to_le_bytes();
        }
        Self {
            inner: SeededFrontRng::new(u64::from_le_bytes(seed_bytes)),
        }
    }
}

impl FrontRng for OsFrontRng {
    fn next_u32(&mut self, bound: u32) -> u32 {
        self.inner.next_u32(bound)
    }
}

/// Cloudflare's IPv4 prefixes (`https://www.cloudflare.com/ips-v4`, 2026-11-03).
pub struct CloudflarePrefixes;

const fn ipv4_u32(a: u8, b: u8, c: u8, d: u8) -> u32 {
    u32::from_be_bytes([a, b, c, d])
}

const fn prefix_entry(a: u8, b: u8, c: u8, d: u8, bits: u32) -> (u32, u32) {
    (ipv4_u32(a, b, c, d), 1u32 << (32 - bits))
}

impl CloudflarePrefixes {
    /// Canonical list of all 15 Cloudflare IPv4 CIDRs.
    pub const ALL_CIDRS: &'static [&'static str] = &[
        "173.245.48.0/20",
        "103.21.244.0/22",
        "103.22.200.0/22",
        "103.31.4.0/22",
        "141.101.64.0/18",
        "108.162.192.0/18",
        "190.93.240.0/20",
        "188.114.96.0/20",
        "197.234.240.0/22",
        "198.41.128.0/17",
        "162.158.0.0/15",
        "104.16.0.0/13",
        "104.24.0.0/14",
        "172.64.0.0/13",
        "131.0.72.0/22",
    ];

    /// Precomputed `(base_u32, size)` pairs matching [`Self::ALL_CIDRS`].
    pub const RANGES: [(u32, u32); 15] = [
        prefix_entry(173, 245, 48, 0, 20),
        prefix_entry(103, 21, 244, 0, 22),
        prefix_entry(103, 22, 200, 0, 22),
        prefix_entry(103, 31, 4, 0, 22),
        prefix_entry(141, 101, 64, 0, 18),
        prefix_entry(108, 162, 192, 0, 18),
        prefix_entry(190, 93, 240, 0, 20),
        prefix_entry(188, 114, 96, 0, 20),
        prefix_entry(197, 234, 240, 0, 22),
        prefix_entry(198, 41, 128, 0, 17),
        prefix_entry(162, 158, 0, 0, 15),
        prefix_entry(104, 16, 0, 0, 13),
        prefix_entry(104, 24, 0, 0, 14),
        prefix_entry(172, 64, 0, 0, 13),
        prefix_entry(131, 0, 72, 0, 22),
    ];

    /// Total IPv4 address span across [`Self::RANGES`].
    pub const TOTAL_ADDRESSES: u32 = {
        let mut sum = 0u32;
        let mut i = 0;
        while i < Self::RANGES.len() {
            sum += Self::RANGES[i].1;
            i += 1;
        }
        sum
    };

    /// Returns the index in [`Self::ALL_CIDRS`] if `addr` is a valid host address
    /// (excluding network and broadcast addresses) inside one of Cloudflare's prefixes.
    pub fn prefix_index(addr: IpAddr) -> Option<usize> {
        let IpAddr::V4(v4) = addr else {
            return None;
        };
        let value = u32::from(v4);
        Self::RANGES
            .iter()
            .position(|&(base, size)| value > base && value < base + size - 1)
    }

    /// Samples `count` distinct host addresses (never network or broadcast),
    /// weighting prefixes proportionally to their size and skipping `exclude`.
    pub fn sample(rng: &mut dyn FrontRng, count: usize, exclude: &HashSet<IpAddr>) -> Vec<IpAddr> {
        let mut picked = Vec::with_capacity(count);
        let mut seen = HashSet::with_capacity(count);
        // Generous upper bound prevents spinning forever if `exclude` covers the pool.
        let max_attempts = count.saturating_mul(64).max(256);
        let mut attempts = 0;

        while picked.len() < count && attempts < max_attempts {
            attempts += 1;
            let mut pick = rng.next_u32(Self::TOTAL_ADDRESSES);
            for &(base, size) in &Self::RANGES {
                if pick >= size {
                    pick -= size;
                    continue;
                }
                let host_offset = 1 + rng.next_u32(size - 2);
                let addr = IpAddr::V4(Ipv4Addr::from(base + host_offset));
                if !exclude.contains(&addr) && seen.insert(addr) {
                    picked.push(addr);
                }
                break;
            }
        }
        picked
    }
}

/// A Cloudflare front beyond those named by the ECH config (seed or kept by discovery).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ExtraFront {
    pub address: IpAddr,
    /// Epoch milliseconds when kept (`0` for the built-in seed front).
    pub at_ms: i64,
    /// Epoch milliseconds since this front continuously cost >= `WORSE_RATIO`
    /// times the best other candidate, or `None`.
    pub worse_since_ms: Option<i64>,
}

impl ExtraFront {
    pub const fn new(address: IpAddr, at_ms: i64) -> Self {
        Self {
            address,
            at_ms,
            worse_since_ms: None,
        }
    }

    pub const fn with_worse_since(&self, worse_since_ms: Option<i64>) -> Self {
        Self {
            address: self.address,
            at_ms: self.at_ms,
            worse_since_ms,
        }
    }
}

/// Cloudflare IATA colo label observed for one front on a specific network.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FrontColo {
    /// 3-letter uppercase IATA code (e.g., `"HKG"`).
    pub colo: String,
    /// Epoch milliseconds when this label was read.
    pub at_ms: i64,
}

impl FrontColo {
    pub fn new(colo: impl Into<String>, at_ms: i64) -> Self {
        Self {
            colo: colo.into(),
            at_ms,
        }
    }
}

/// A Cloudflare address that successfully passed trace + thumbnail probing.
#[derive(Debug, Clone, PartialEq)]
pub struct FrontProbe {
    pub address: IpAddr,
    pub colo: String,
    /// Normalized seconds per 100 KiB (`ImageRouteSample::load`).
    pub cost: f64,
}

/// Per-network Cloudflare front discovery state (`NET-20`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ImageRouteDiscovery {
    /// Best-first extra fronts; the ladder consumes as many as fit under [`Self::MAX_FRONTS`].
    pub fronts: Vec<ExtraFront>,
    /// Rejected front addresses mapped to the rejection timestamp (epoch ms).
    pub rejected: BTreeMap<IpAddr, i64>,
    /// Start timestamp (epoch ms) of the last completed discovery run, if any.
    pub last_run_at_ms: Option<i64>,
    /// Consecutive runs that kept no newly probed front (drives exponential backoff).
    pub fruitless: u32,
    /// Observed colo labels keyed by front IP (including ECH-named fronts).
    pub colos: BTreeMap<IpAddr, FrontColo>,
}

impl ImageRouteDiscovery {
    /// Built-in seed front (`162.159.152.4`) used before any run completes.
    pub const SEED_FRONT: IpAddr = IpAddr::V4(Ipv4Addr::new(162, 159, 152, 4));

    /// Maximum total `ech:` candidates per image host (named + discovered).
    pub const MAX_FRONTS: usize = 4;

    /// Maximum fronts taken from the ECH config before filling with [`Self::fronts`].
    pub const MAX_NAMED_FRONTS: usize = 3;

    /// Initial state for an unprobed network: the seed front alone.
    pub fn initial() -> Self {
        Self {
            fronts: vec![ExtraFront::new(Self::SEED_FRONT, 0)],
            rejected: BTreeMap::new(),
            last_run_at_ms: None,
            fruitless: 0,
            colos: BTreeMap::new(),
        }
    }

    /// Combines up to [`Self::MAX_NAMED_FRONTS`] ECH-named fronts with discovered
    /// [`Self::fronts`], deduplicated and capped at [`Self::MAX_FRONTS`].
    pub fn fronts_after(&self, named: &[IpAddr]) -> Vec<IpAddr> {
        let mut all = Vec::with_capacity(Self::MAX_FRONTS);
        let mut seen = HashSet::with_capacity(Self::MAX_FRONTS);

        for &front in named.iter().take(Self::MAX_NAMED_FRONTS) {
            if seen.insert(front) {
                all.push(front);
            }
        }
        for front in &self.fronts {
            if all.len() >= Self::MAX_FRONTS {
                break;
            }
            if seen.insert(front.address) {
                all.push(front.address);
            }
        }
        all
    }
}

impl Default for ImageRouteDiscovery {
    fn default() -> Self {
        Self::initial()
    }
}

/// Candidate key for an ECH image route through `front` (`"ech:<ip>"`).
pub fn ech_candidate(front: IpAddr) -> String {
    format!("ech:{front}")
}

/// Parses an `"ech:<ip>"` candidate key back into its front [`IpAddr`].
pub fn parse_ech_candidate(candidate: &str) -> Option<IpAddr> {
    candidate.strip_prefix("ech:")?.parse::<IpAddr>().ok()
}

/// Per-network in-memory discovery coordinator mirroring worker-side route memory:
/// a stale config `reseed` never overwrites a discovery produced locally on the
/// same network identity before the main isolate heard of it.
#[derive(Clone, Default)]
pub struct ImageRouteDiscoveryMemory {
    inner: Arc<Mutex<DiscoveryMemoryState>>,
}

#[derive(Default)]
struct DiscoveryMemoryState {
    discoveries: HashMap<String, ImageRouteDiscovery>,
    discovered_here: HashSet<String>,
}

impl ImageRouteDiscoveryMemory {
    pub fn new() -> Self {
        Self::default()
    }

    /// Applies a seeded discovery state for `network_identity` unless this worker
    /// already recorded a newer discovery for that identity locally.
    pub fn reseed(&self, network_identity: &str, discovery: Option<ImageRouteDiscovery>) {
        let Some(discovery) = discovery else {
            return;
        };
        let mut state = self.inner.lock().unwrap();
        if !state.discovered_here.contains(network_identity) {
            state
                .discoveries
                .insert(network_identity.to_owned(), discovery);
        }
    }

    /// Records a locally discovered state for `network_identity`, marking it
    /// authoritative over any stale config push for that identity.
    pub fn record_discovery(&self, network_identity: &str, discovery: ImageRouteDiscovery) {
        let mut state = self.inner.lock().unwrap();
        state
            .discoveries
            .insert(network_identity.to_owned(), discovery);
        state.discovered_here.insert(network_identity.to_owned());
    }

    /// Returns the stored discovery state for `network_identity`, if any.
    pub fn discovery_for(&self, network_identity: &str) -> Option<ImageRouteDiscovery> {
        self.inner
            .lock()
            .unwrap()
            .discoveries
            .get(network_identity)
            .cloned()
    }

    /// Returns the stored discovery state for `network_identity` or [`ImageRouteDiscovery::initial`].
    pub fn discovery_or_initial(&self, network_identity: &str) -> ImageRouteDiscovery {
        self.discovery_for(network_identity)
            .unwrap_or_else(ImageRouteDiscovery::initial)
    }
}
