//! Comprehensive behavioral parity tests for pure-Rust Cloudflare front discovery
//! (`NET-20`), route discovery state, and encrypted-DNS origin refresh (`NET-21`).
//!
//! Mirrors every discovery and origin-refresh scenario from `test/route_discovery_test.dart`
//! plus concurrency, timeout, backoff, and cancellation invariants.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::net::{IpAddr, Ipv4Addr};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use parfait_core::net::scores::{ImageRouteSample, ImageRouteScore, ImageRouteScores};
use parfait_net::image_pipeline::{
    ech_candidate, BoxFuture, CloudflarePrefixes, EpochClock, ExtraFront, FrontColo,
    FrontDiscovery, FrontDiscoveryBackend, FrontDiscoveryRules, FrontProbe, FrontProbeError,
    FrontProbeHttpResponse, ImageRouteDiscovery, ImageRouteDiscoveryMemory, OriginRefresh,
    OriginRefreshBackend, OriginRefreshRules, ProvenOrigins, ProvenOriginsMemory, SeededFrontRng,
    BUILTIN_ORIGIN_ADDRESSES, BUILTIN_ORIGIN_BOOTSTRAP,
};
use parfait_net::CancellationToken;

const HOUR_MS: i64 = 3_600 * 1_000;
const DAY_MS: i64 = 24 * HOUR_MS;
const BASE_EPOCH_MS: i64 = 1_793_793_600_000; // 2026-11-04T12:00:00Z
const THUMBNAIL_URL: &str = "https://i.pximg.net/c/250x250/img-master/a.jpg";

fn ip(a: u8, b: u8, c: u8, d: u8) -> IpAddr {
    IpAddr::V4(Ipv4Addr::new(a, b, c, d))
}

fn score(cost: f64, weight: f64, failure_share: f64) -> ImageRouteScore {
    ImageRouteScore {
        cost,
        weight,
        failure_share,
        at_ms: BASE_EPOCH_MS,
        serves_ranges: true,
    }
}

/// Virtual epoch clock coupled to Tokio's paused `Instant` clock so
/// `tokio::time::advance(...)` advances both epoch timestamps and probe timers together.
fn tokio_epoch_clock(base_ms: i64) -> EpochClock {
    let origin = tokio::time::Instant::now();
    Arc::new(move || base_ms + origin.elapsed().as_millis() as i64)
}

async fn flush_tasks() {
    for _ in 0..16 {
        tokio::task::yield_now().await;
    }
}

async fn advance_and_flush(dur: Duration) {
    flush_tasks().await;
    tokio::time::advance(dur).await;
    flush_tasks().await;
}

// ---------------------------------------------------------------------------
// 1. CloudflarePrefixes & ImageRouteDiscovery
// ---------------------------------------------------------------------------

#[test]
fn cloudflare_prefixes_sample_spreads_proportionally_excludes_network_broadcast_and_exclusions() {
    let seed = ImageRouteDiscovery::SEED_FRONT;
    let exclude = HashSet::from([seed]);

    let mut rng1 = SeededFrontRng::new(1);
    let eight = CloudflarePrefixes::sample(&mut rng1, 8, &exclude);
    let unique: HashSet<IpAddr> = eight.iter().copied().collect();
    assert_eq!(unique.len(), 8);
    assert!(!unique.contains(&seed));
    assert!(eight
        .iter()
        .all(|&addr| CloudflarePrefixes::prefix_index(addr).is_some()));

    let mut rng2 = SeededFrontRng::new(2);
    let many = CloudflarePrefixes::sample(&mut rng2, 3000, &HashSet::new());
    assert_eq!(many.len(), 3000);
    assert!(many
        .iter()
        .all(|&addr| CloudflarePrefixes::prefix_index(addr).is_some()));

    // The two /13 prefixes (indices 11 and 13) account for ~69% of Cloudflare's IPv4 space.
    let in_thirteens = many
        .iter()
        .filter(|&&addr| matches!(CloudflarePrefixes::prefix_index(addr), Some(11 | 13)))
        .count();
    let ratio = in_thirteens as f64 / many.len() as f64;
    assert!(
        (0.64..=0.74).contains(&ratio),
        "expected ~0.69 share in /13 prefixes, got {ratio:.3}"
    );

    // Excluding a sampled IP guarantees it is not picked again on the same RNG seed.
    let first = CloudflarePrefixes::sample(&mut SeededFrontRng::new(1), 8, &HashSet::new())[0];
    let without_first =
        CloudflarePrefixes::sample(&mut SeededFrontRng::new(1), 8, &HashSet::from([first]));
    assert!(!without_first.contains(&first));

    // Network and broadcast addresses are rejected by prefix_index.
    assert_eq!(CloudflarePrefixes::prefix_index(ip(104, 16, 0, 0)), None);
    assert_eq!(
        CloudflarePrefixes::prefix_index(ip(104, 23, 255, 255)),
        None
    );
    assert_eq!(
        CloudflarePrefixes::prefix_index(ip(104, 16, 0, 1)),
        Some(11)
    );
}

#[test]
fn image_route_discovery_fronts_after_caps_named_and_total_and_deduplicates() {
    let a = ip(104, 18, 10, 1);
    let b = ip(104, 18, 10, 2);
    let c = ip(104, 18, 10, 3);
    let d = ip(104, 18, 10, 4);
    let extra1 = ip(162, 159, 152, 4);
    let extra2 = ip(172, 64, 1, 2);

    let disc = ImageRouteDiscovery {
        fronts: vec![ExtraFront::new(extra1, 0), ExtraFront::new(extra2, 10)],
        ..ImageRouteDiscovery::initial()
    };

    // Named fronts capped at MAX_NAMED_FRONTS (3), leaving 1 slot for extra fronts (total 4).
    assert_eq!(disc.fronts_after(&[a, b, c, d]), vec![a, b, c, extra1]);

    // With 2 named fronts, both extra fronts fit (total 4).
    assert_eq!(disc.fronts_after(&[a, b]), vec![a, b, extra1, extra2]);

    // Duplicate across named and extra is deduplicated cleanly.
    assert_eq!(disc.fronts_after(&[a, extra1]), vec![a, extra1, extra2]);
}

#[test]
fn image_route_discovery_memory_preserves_local_discovery_over_stale_config_reseed() {
    let mem = ImageRouteDiscoveryMemory::new();
    let kept = ip(104, 16, 1, 2);
    let local = ImageRouteDiscovery {
        fronts: vec![ExtraFront::new(kept, BASE_EPOCH_MS)],
        ..ImageRouteDiscovery::initial()
    };

    mem.reseed("unicom", None);
    mem.record_discovery("unicom", local);
    // Stale config push for "unicom" must NOT overwrite local discovery.
    mem.reseed("unicom", Some(ImageRouteDiscovery::initial()));
    // Another network with no local discovery accepts the seeded state.
    mem.reseed("cafe", Some(ImageRouteDiscovery::initial()));

    assert_eq!(
        mem.discovery_for("unicom")
            .unwrap()
            .fronts
            .iter()
            .map(|f| f.address)
            .collect::<Vec<_>>(),
        vec![kept]
    );
    assert_eq!(
        mem.discovery_for("cafe").unwrap(),
        ImageRouteDiscovery::initial()
    );
}

// ---------------------------------------------------------------------------
// 2. FrontDiscoveryRules pure decision parity
// ---------------------------------------------------------------------------

#[test]
fn front_discovery_due_matches_every_threshold_and_backoff_rule() {
    let at = BASE_EPOCH_MS;
    let ran = ImageRouteDiscovery {
        last_run_at_ms: Some(at - 6 * HOUR_MS),
        ..ImageRouteDiscovery::initial()
    };

    let mut scores_15 = BTreeMap::new();
    scores_15.insert("ech:1.1.1.1".to_owned(), score(3.0, 3.0, 0.0));
    scores_15.insert("origin".to_owned(), score(2.0, 3.0, 0.0));

    let mut scores_14 = BTreeMap::new();
    scores_14.insert("ech:1.1.1.1".to_owned(), score(2.8, 3.0, 0.0));
    scores_14.insert("origin".to_owned(), score(2.0, 3.0, 0.0));

    let mut scores_mixed_fail = BTreeMap::new();
    scores_mixed_fail.insert("ech:1.1.1.1".to_owned(), score(3.0, 3.0, 0.0));
    scores_mixed_fail.insert("ech:1.1.1.2".to_owned(), score(1.0, 3.0, 0.4));
    scores_mixed_fail.insert("origin".to_owned(), score(2.0, 3.0, 0.0));

    let mut scores_low_weight_fail = BTreeMap::new();
    scores_low_weight_fail.insert("ech:1.1.1.1".to_owned(), score(3.0, 3.0, 0.0));
    scores_low_weight_fail.insert("ech:1.1.1.2".to_owned(), score(1.0, 1.5, 0.4));
    scores_low_weight_fail.insert("origin".to_owned(), score(2.0, 3.0, 0.0));

    let mut scores_cf_failing = BTreeMap::new();
    scores_cf_failing.insert("ech:1.1.1.1".to_owned(), score(12.0, 3.0, 1.0));

    let mut scores_origin_only = BTreeMap::new();
    scores_origin_only.insert("origin".to_owned(), score(2.0, 3.0, 0.0));

    // Exact 10 cases from `test/route_discovery_test.dart` group('a run is due').
    assert!(FrontDiscoveryRules::due(
        &ImageRouteDiscovery::initial(),
        20,
        &BTreeMap::new(),
        at
    ));
    assert!(!FrontDiscoveryRules::due(
        &ImageRouteDiscovery::initial(),
        19,
        &BTreeMap::new(),
        at
    ));
    assert!(FrontDiscoveryRules::due(&ran, 0, &scores_15, at));
    assert!(!FrontDiscoveryRules::due(&ran, 0, &scores_14, at));
    assert!(FrontDiscoveryRules::due(&ran, 0, &scores_mixed_fail, at));
    assert!(!FrontDiscoveryRules::due(
        &ran,
        0,
        &scores_low_weight_fail,
        at
    ));
    assert!(FrontDiscoveryRules::due(
        &ImageRouteDiscovery::initial(),
        3,
        &scores_cf_failing,
        at
    ));
    assert!(!FrontDiscoveryRules::due(
        &ImageRouteDiscovery {
            last_run_at_ms: Some(at - 5 * HOUR_MS),
            ..ran.clone()
        },
        0,
        &scores_15,
        at
    ));
    assert!(!FrontDiscoveryRules::due(
        &ImageRouteDiscovery {
            fruitless: 1,
            ..ran.clone()
        },
        0,
        &scores_15,
        at
    ));
    assert!(!FrontDiscoveryRules::due(&ran, 0, &scores_origin_only, at));

    // Exponential backoff caps at 48 hours (`6h << 3`) even when fruitless > 3.
    let ran_fruitless_10_47h = ImageRouteDiscovery {
        last_run_at_ms: Some(at - 47 * HOUR_MS),
        fruitless: 10,
        ..ImageRouteDiscovery::initial()
    };
    let ran_fruitless_10_48h = ImageRouteDiscovery {
        last_run_at_ms: Some(at - 48 * HOUR_MS),
        fruitless: 10,
        ..ImageRouteDiscovery::initial()
    };
    assert!(!FrontDiscoveryRules::due(
        &ran_fruitless_10_47h,
        0,
        &scores_15,
        at
    ));
    assert!(FrontDiscoveryRules::due(
        &ran_fruitless_10_48h,
        0,
        &scores_15,
        at
    ));
}

#[test]
fn front_discovery_judge_drops_worse_front_after_24h_and_resets_on_better_sample() {
    let seed = ImageRouteDiscovery::SEED_FRONT;
    let start = BASE_EPOCH_MS;
    let front = ExtraFront::new(seed, start - 3 * DAY_MS);

    let mut worse = BTreeMap::new();
    worse.insert(ech_candidate(seed), score(3.0, 3.0, 0.0));
    worse.insert("origin".to_owned(), score(2.0, 3.0, 0.0));

    let mut better = BTreeMap::new();
    better.insert(ech_candidate(seed), score(2.5, 3.0, 0.0));
    better.insert("origin".to_owned(), score(2.0, 3.0, 0.0));

    let fronts = FrontDiscoveryRules::judge(std::slice::from_ref(&front), &worse, start)
        .expect("marked worse");
    assert_eq!(fronts[0].worse_since_ms, Some(start));

    let later = start + 23 * HOUR_MS;
    assert!(FrontDiscoveryRules::judge(&fronts, &worse, later).is_none());

    let fronts = FrontDiscoveryRules::judge(&fronts, &better, later).expect("cleared worse");
    assert_eq!(fronts[0].worse_since_ms, None);

    let fronts = FrontDiscoveryRules::judge(&fronts, &worse, later).expect("re-marked worse");
    assert_eq!(fronts[0].worse_since_ms, Some(later));
    assert!(FrontDiscoveryRules::judge(&fronts, &worse, later + DAY_MS)
        .expect("dropped after 24h")
        .is_empty());

    // Without its own sample or without any other candidate, it stays unchanged.
    let mut origin_only = BTreeMap::new();
    origin_only.insert("origin".to_owned(), score(2.0, 3.0, 0.0));
    assert!(
        FrontDiscoveryRules::judge(std::slice::from_ref(&front), &origin_only, start).is_none()
    );

    let mut self_only = BTreeMap::new();
    self_only.insert(ech_candidate(seed), score(9.0, 3.0, 0.0));
    assert!(FrontDiscoveryRules::judge(&[front], &self_only, start).is_none());
}

#[test]
fn front_discovery_parse_trace_colo_validates_strict_three_letter_iata() {
    assert_eq!(
        FrontDiscoveryRules::parse_trace_colo(b"fl=1\ncolo=HKG\nloc=JP\n"),
        Some("HKG".to_owned())
    );
    assert_eq!(
        FrontDiscoveryRules::parse_trace_colo(b"colo=NRT\r\n"),
        Some("NRT".to_owned())
    );
    assert_eq!(FrontDiscoveryRules::parse_trace_colo(b"fl=1\n"), None);
    assert_eq!(FrontDiscoveryRules::parse_trace_colo(b"colo=hkg\n"), None);
    assert_eq!(FrontDiscoveryRules::parse_trace_colo(b"colo=HKGG\n"), None);
    assert_eq!(FrontDiscoveryRules::parse_trace_colo(b"colo=H1G\n"), None);
}

#[test]
fn front_discovery_choose_fronts_keeps_current_first_on_cost_tie() {
    let named = [ip(104, 18, 10, 1), ip(104, 18, 10, 2), ip(104, 18, 10, 3)];
    let cur_ip = ip(162, 159, 152, 4);
    let new_ip = ip(172, 64, 1, 2);
    let current = vec![ExtraFront::new(cur_ip, 0)];
    let mut scores = BTreeMap::new();
    scores.insert(ech_candidate(cur_ip), score(1.0, 3.0, 0.0));
    let mut colos = BTreeMap::new();
    colos.insert(cur_ip, FrontColo::new("HKG", BASE_EPOCH_MS));

    // New front in new colo with exact same cost 1.0 (<= 1.2x) ties with current;
    // room is 1 (4 - 3 named), so tie-breaker preserves current front.
    let probed = vec![FrontProbe {
        address: new_ip,
        colo: "NRT".to_owned(),
        cost: 1.0,
    }];
    let chosen = FrontDiscoveryRules::choose_fronts(
        &named,
        &current,
        &probed,
        &scores,
        &colos,
        BASE_EPOCH_MS,
    );
    assert_eq!(chosen.len(), 1);
    assert_eq!(chosen[0].address, cur_ip);
}

// ---------------------------------------------------------------------------
// 3. FrontDiscovery async integration tests (`NET-20`)
// ---------------------------------------------------------------------------

#[derive(Clone)]
struct MockFrontSpec {
    colo: Option<String>,
    status: u16,
    headers_after: Duration,
    refused: bool,
    no_image_front: bool,
}

impl MockFrontSpec {
    fn ok(colo: &str) -> Self {
        Self {
            colo: Some(colo.to_owned()),
            status: 200,
            headers_after: Duration::ZERO,
            refused: false,
            no_image_front: false,
        }
    }

    fn slow(colo: &str, secs: u64) -> Self {
        Self {
            headers_after: Duration::from_secs(secs),
            ..Self::ok(colo)
        }
    }

    fn status(colo: &str, status: u16) -> Self {
        Self {
            status,
            ..Self::ok(colo)
        }
    }

    fn refused() -> Self {
        Self {
            colo: None,
            status: 200,
            headers_after: Duration::ZERO,
            refused: true,
            no_image_front: false,
        }
    }

    fn colourless() -> Self {
        Self {
            colo: None,
            status: 200,
            headers_after: Duration::ZERO,
            refused: false,
            no_image_front: false,
        }
    }

    fn no_image_front() -> Self {
        Self {
            no_image_front: true,
            ..Self::refused()
        }
    }
}

struct MockFrontBackend {
    clock: EpochClock,
    named_fronts: Mutex<Option<Vec<IpAddr>>>,
    front_specs: Mutex<HashMap<IpAddr, MockFrontSpec>>,
    default_spec: Mutex<MockFrontSpec>,
    paths: Mutex<HashMap<IpAddr, Vec<String>>>,
    active_probes: AtomicUsize,
    max_concurrent_probes: AtomicUsize,
    identity: Mutex<String>,
    discovery_by_net: Mutex<HashMap<String, ImageRouteDiscovery>>,
    updates: Mutex<Vec<(String, ImageRouteDiscovery)>>,
    scores_by_net: Mutex<HashMap<String, ImageRouteScores>>,
}

impl MockFrontBackend {
    fn new(identity: &str, named: Vec<IpAddr>, clock: EpochClock) -> Self {
        let mut discovery_by_net = HashMap::new();
        discovery_by_net.insert(identity.to_owned(), ImageRouteDiscovery::initial());
        Self {
            clock,
            named_fronts: Mutex::new(Some(named)),
            front_specs: Mutex::new(HashMap::new()),
            default_spec: Mutex::new(MockFrontSpec::refused()),
            paths: Mutex::new(HashMap::new()),
            active_probes: AtomicUsize::new(0),
            max_concurrent_probes: AtomicUsize::new(0),
            identity: Mutex::new(identity.to_owned()),
            discovery_by_net: Mutex::new(discovery_by_net),
            updates: Mutex::new(Vec::new()),
            scores_by_net: Mutex::new(HashMap::new()),
        }
    }

    fn set_front(&self, addr: IpAddr, spec: MockFrontSpec) {
        self.front_specs.lock().unwrap().insert(addr, spec);
    }

    fn set_default_spec(&self, spec: MockFrontSpec) {
        *self.default_spec.lock().unwrap() = spec;
    }

    fn record_sample(&self, identity: &str, sample: &ImageRouteSample) {
        let now = (self.clock)();
        self.scores_by_net
            .lock()
            .unwrap()
            .entry(identity.to_owned())
            .or_default()
            .record(sample, now);
    }

    fn switch_network(&self, next_identity: &str) {
        *self.identity.lock().unwrap() = next_identity.to_owned();
        self.discovery_by_net
            .lock()
            .unwrap()
            .entry(next_identity.to_owned())
            .or_insert_with(ImageRouteDiscovery::initial);
    }

    fn paths_for(&self, addr: IpAddr) -> Vec<String> {
        self.paths
            .lock()
            .unwrap()
            .get(&addr)
            .cloned()
            .unwrap_or_default()
    }

    fn updates(&self) -> Vec<(String, ImageRouteDiscovery)> {
        self.updates.lock().unwrap().clone()
    }
}

impl FrontDiscoveryBackend for MockFrontBackend {
    fn current_network_identity(&self) -> String {
        self.identity.lock().unwrap().clone()
    }

    fn image_route_discovery(&self) -> ImageRouteDiscovery {
        let id = self.current_network_identity();
        self.discovery_by_net
            .lock()
            .unwrap()
            .get(&id)
            .cloned()
            .unwrap_or_else(ImageRouteDiscovery::initial)
    }

    fn current_image_route_scores(&self) -> BTreeMap<String, ImageRouteScore> {
        let id = self.current_network_identity();
        let now = (self.clock)();
        self.scores_by_net
            .lock()
            .unwrap()
            .entry(id)
            .or_default()
            .snapshot(now)
    }

    fn update_image_route_discovery(&self, network_identity: &str, discovery: ImageRouteDiscovery) {
        self.discovery_by_net
            .lock()
            .unwrap()
            .insert(network_identity.to_owned(), discovery.clone());
        self.updates
            .lock()
            .unwrap()
            .push((network_identity.to_owned(), discovery));
    }

    fn image_fronts_named(&self) -> BoxFuture<'_, Option<Vec<IpAddr>>> {
        let named = self.named_fronts.lock().unwrap().clone();
        Box::pin(async move { named })
    }

    fn probe_get(
        &self,
        front: IpAddr,
        url: String,
        _max_bytes: usize,
        cancel: CancellationToken,
    ) -> BoxFuture<'_, Result<FrontProbeHttpResponse, FrontProbeError>> {
        let spec = self
            .front_specs
            .lock()
            .unwrap()
            .get(&front)
            .cloned()
            .unwrap_or_else(|| self.default_spec.lock().unwrap().clone());
        let path = url
            .split_once("i.pximg.net")
            .map_or_else(|| url.clone(), |(_, p)| p.to_owned());
        self.paths
            .lock()
            .unwrap()
            .entry(front)
            .or_default()
            .push(path.clone());

        let cur = self.active_probes.fetch_add(1, Ordering::AcqRel) + 1;
        self.max_concurrent_probes.fetch_max(cur, Ordering::AcqRel);

        Box::pin(async move {
            struct ActiveGuard<'a>(&'a AtomicUsize);
            impl Drop for ActiveGuard<'_> {
                fn drop(&mut self) {
                    self.0.fetch_sub(1, Ordering::AcqRel);
                }
            }
            let _guard = ActiveGuard(&self.active_probes);

            if spec.no_image_front {
                return Err(FrontProbeError::NoImageFront);
            }
            if spec.refused {
                return Err(FrontProbeError::Failed("refused".to_owned()));
            }
            if path == "/cdn-cgi/trace" {
                let body = match spec.colo {
                    Some(colo) => format!("fl=1\ncolo={colo}\n").into_bytes(),
                    None => b"fl=1\n".to_vec(),
                };
                return Ok(FrontProbeHttpResponse {
                    status_code: 200,
                    body,
                    headers_elapsed: Duration::ZERO,
                    total_elapsed: Duration::ZERO,
                });
            }

            let start = tokio::time::Instant::now();
            tokio::select! {
                biased;
                _ = cancel.cancelled() => Err(FrontProbeError::Failed("aborted".to_owned())),
                _ = tokio::time::sleep(spec.headers_after) => {
                    let elapsed = start.elapsed();
                    Ok(FrontProbeHttpResponse {
                        status_code: spec.status,
                        body: vec![0u8; 20 * 1024],
                        headers_elapsed: elapsed,
                        total_elapsed: elapsed,
                    })
                }
            }
        })
    }
}

#[tokio::test(start_paused = true)]
async fn front_discovery_full_run_keeps_two_best_rejects_bad_and_relabels_after_one_day() {
    let clock = tokio_epoch_clock(BASE_EPOCH_MS);
    let lax1 = ip(104, 18, 10, 118);
    let lax2 = ip(104, 18, 11, 118);
    let seed = ImageRouteDiscovery::SEED_FRONT;

    let addresses = CloudflarePrefixes::sample(
        &mut SeededFrontRng::new(3),
        FrontDiscoveryRules::PROBES,
        &HashSet::from([seed]),
    );

    let backend = Arc::new(MockFrontBackend::new(
        "unicom",
        vec![lax1, lax2],
        Arc::clone(&clock),
    ));
    backend.set_front(lax1, MockFrontSpec::ok("LAX"));
    backend.set_front(lax2, MockFrontSpec::ok("LAX"));
    backend.set_front(seed, MockFrontSpec::ok("HKG"));
    // Beats the hints.
    backend.set_front(addresses[0], MockFrontSpec::ok("HKG"));
    // New colo (SJC), slightly slower than best hint (8s <= 1.2 * ~8.95s).
    backend.set_front(addresses[1], MockFrontSpec::slow("SJC", 8));
    // 403 -> rejected.
    backend.set_front(addresses[2], MockFrontSpec::status("HKG", 403));
    // Refused -> rejected.
    backend.set_front(addresses[3], MockFrontSpec::refused());
    // Already-used colo LAX, not < 0.8x best hint -> not kept, not rejected.
    backend.set_front(addresses[4], MockFrontSpec::slow("LAX", 8));
    // Trace missing colo -> rejected.
    backend.set_front(addresses[5], MockFrontSpec::colourless());
    // Already-used colo LAX, slower -> not kept, not rejected.
    backend.set_front(addresses[6], MockFrontSpec::slow("LAX", 9));
    // Exceeds 10s probe budget (11s) -> timed out & rejected.
    backend.set_front(addresses[7], MockFrontSpec::slow("NRT", 11));

    let idle = Arc::new(AtomicBool::new(false));
    let idle_flag = Arc::clone(&idle);
    let discovery = FrontDiscovery::with_options(
        Arc::clone(&backend),
        Arc::new(move || idle_flag.load(Ordering::Acquire)),
        Arc::new(|| THUMBNAIL_URL.to_owned()),
        Box::new(SeededFrontRng::new(3)),
        Arc::clone(&clock),
    );

    let record_and_note = |sample: ImageRouteSample| {
        backend.record_sample("unicom", &sample);
        discovery.note_sample("unicom", &sample);
    };

    // Initial successful load on lax1 (sets EWMA below 12.0), followed by failures.
    record_and_note(ImageRouteSample::load(
        ech_candidate(lax1),
        0,
        0,
        20 * 1024,
        clock(),
    ));
    for _ in 0..4 {
        record_and_note(ImageRouteSample::failure(ech_candidate(lax1), clock()));
    }
    for _ in 0..3 {
        record_and_note(ImageRouteSample::failure(ech_candidate(lax2), clock()));
    }
    for _ in 0..3 {
        record_and_note(ImageRouteSample::failure(ech_candidate(seed), clock()));
    }

    advance_and_flush(Duration::from_secs(60)).await;
    // Worker is NOT idle yet: zero probes dispatched.
    for &addr in &addresses {
        assert!(backend.paths_for(addr).is_empty());
    }

    // Worker becomes idle: next sample pumps labels and all 8 discovery probes sequentially.
    // Under `start_paused = true`, awaiting `settled()` auto-advances virtual time
    // step-by-step to each probe's exact completion/timeout instant.
    idle.store(true, Ordering::Release);
    record_and_note(ImageRouteSample::failure(ech_candidate(lax1), clock()));
    discovery.settled().await;

    // Concurrency cap strictly 1 probe at a time.
    assert_eq!(backend.max_concurrent_probes.load(Ordering::Acquire), 1);

    // Passing front saw trace followed by thumbnail GET.
    assert_eq!(
        backend.paths_for(addresses[0]),
        vec!["/cdn-cgi/trace", "/c/250x250/img-master/a.jpg"]
    );

    let (identity, state) = backend.updates().last().cloned().expect("discovery saved");
    assert_eq!(identity, "unicom");
    assert_eq!(
        state.fronts.iter().map(|f| f.address).collect::<Vec<_>>(),
        vec![addresses[0], addresses[1]]
    );
    let expected_rejected: HashSet<IpAddr> =
        [addresses[2], addresses[3], addresses[5], addresses[7]]
            .into_iter()
            .collect();
    let actual_rejected: HashSet<IpAddr> = state.rejected.keys().copied().collect();
    assert_eq!(actual_rejected, expected_rejected);
    assert!(state.last_run_at_ms.is_some());
    assert_eq!(state.fruitless, 0);

    let colo_map: HashMap<IpAddr, String> = state
        .colos
        .iter()
        .map(|(&k, v)| (k, v.colo.clone()))
        .collect();
    assert_eq!(
        colo_map,
        HashMap::from([
            (lax1, "LAX".to_owned()),
            (lax2, "LAX".to_owned()),
            (seed, "HKG".to_owned()),
            (addresses[0], "HKG".to_owned()),
            (addresses[1], "SJC".to_owned()),
        ])
    );

    // A day later, the next sample through lax1 triggers a fresh `/cdn-cgi/trace` label probe.
    advance_and_flush(Duration::from_secs(24 * 3600)).await;
    let traces_before = backend
        .paths_for(lax1)
        .iter()
        .filter(|p| p.as_str() == "/cdn-cgi/trace")
        .count();
    record_and_note(ImageRouteSample::failure(ech_candidate(lax1), clock()));
    discovery.settled().await;
    let traces_after = backend
        .paths_for(lax1)
        .iter()
        .filter(|p| p.as_str() == "/cdn-cgi/trace")
        .count();
    assert_eq!(traces_after, traces_before + 1);

    // Switching network isolates discovery state: telecom starts fresh with seed front.
    backend.switch_network("telecom");
    assert_eq!(
        backend
            .image_route_discovery()
            .fronts
            .iter()
            .map(|f| f.address)
            .collect::<Vec<_>>(),
        vec![seed]
    );
    discovery.close();
}

#[tokio::test(start_paused = true)]
async fn front_discovery_fruitless_run_increments_backoff_and_no_image_front_rests() {
    let clock = tokio_epoch_clock(BASE_EPOCH_MS);
    let lax1 = ip(104, 18, 10, 118);
    let backend = Arc::new(MockFrontBackend::new(
        "unicom",
        vec![lax1],
        Arc::clone(&clock),
    ));
    backend.set_front(lax1, MockFrontSpec::ok("LAX"));
    // Every sampled front refuses -> fruitless run!
    backend.set_default_spec(MockFrontSpec::refused());

    let discovery = FrontDiscovery::with_options(
        Arc::clone(&backend),
        Arc::new(|| true),
        Arc::new(|| THUMBNAIL_URL.to_owned()),
        Box::new(SeededFrontRng::new(7)),
        Arc::clone(&clock),
    );

    // Helper recording 2 failures on lax1 (weight >= 2.0 after 10-min EWMA decay).
    let fail_twice = || {
        for _ in 0..2 {
            let s = ImageRouteSample::failure(ech_candidate(lax1), clock());
            backend.record_sample("unicom", &s);
            discovery.note_sample("unicom", &s);
        }
    };

    // Trigger via 20 samples on a new network.
    for _ in 0..FrontDiscoveryRules::RUN_AFTER_LOADS {
        let s = ImageRouteSample::failure(ech_candidate(lax1), clock());
        backend.record_sample("unicom", &s);
        discovery.note_sample("unicom", &s);
    }
    discovery.settled().await;

    let state = backend.image_route_discovery();
    assert_eq!(state.fruitless, 1);
    assert_eq!(state.rejected.len(), FrontDiscoveryRules::PROBES);

    // 6 hours later: still inside 12h backoff (fruitless == 1) -> no new run.
    let updates_before = backend.updates().len();
    advance_and_flush(Duration::from_secs(6 * 3600)).await;
    fail_twice();
    discovery.settled().await;
    assert_eq!(backend.updates().len(), updates_before);

    // 6 more hours (12h total): run starts, hits NoImageFront -> rests for MIN_WAIT (6h)
    // without overwriting discovery state.
    backend.set_default_spec(MockFrontSpec::no_image_front());
    advance_and_flush(Duration::from_secs(6 * 3600)).await;
    fail_twice();
    discovery.settled().await;
    assert_eq!(backend.updates().len(), updates_before);

    // Another sample 1 hour later is still inside NoImageFront rest window (no extra probe).
    backend.set_default_spec(MockFrontSpec::ok("NRT"));
    advance_and_flush(Duration::from_secs(3600)).await;
    fail_twice();
    discovery.settled().await;
    assert_eq!(backend.updates().len(), updates_before);

    // 5 more hours (6h total since NoImageFront): rest ends and new run completes.
    advance_and_flush(Duration::from_secs(5 * 3600)).await;
    fail_twice();
    discovery.settled().await;
    assert!(backend.updates().len() > updates_before);
    assert_eq!(backend.image_route_discovery().fruitless, 0);
}

#[tokio::test(start_paused = true)]
async fn front_discovery_network_switch_aborts_old_run_without_polluting_new_network() {
    let clock = tokio_epoch_clock(BASE_EPOCH_MS);
    let backend = Arc::new(MockFrontBackend::new("unicom", vec![], Arc::clone(&clock)));
    // Slow 5s probes so we can switch networks mid-probe.
    backend.set_default_spec(MockFrontSpec::slow("HKG", 5));

    let discovery = FrontDiscovery::with_options(
        Arc::clone(&backend),
        Arc::new(|| true),
        Arc::new(|| THUMBNAIL_URL.to_owned()),
        Box::new(SeededFrontRng::new(9)),
        Arc::clone(&clock),
    );

    for _ in 0..FrontDiscoveryRules::RUN_AFTER_LOADS {
        let s = ImageRouteSample::failure("origin", clock());
        discovery.note_sample("unicom", &s);
    }
    advance_and_flush(Duration::from_secs(2)).await;

    // Network switches mid-run; old probe cancels cleanly and never writes to unicom or telecom.
    backend.switch_network("telecom");
    let s = ImageRouteSample::failure("origin", clock());
    discovery.note_sample("telecom", &s);
    advance_and_flush(Duration::from_secs(10)).await;
    discovery.settled().await;

    assert!(backend.updates().is_empty());
    assert_eq!(
        backend.image_route_discovery(),
        ImageRouteDiscovery::initial()
    );
}

// ---------------------------------------------------------------------------
// 4. OriginRefresh & ProvenOrigins parity tests (`NET-21`)
// ---------------------------------------------------------------------------

#[test]
fn proven_origins_filter_public_rejects_private_loopback_and_duplicates() {
    let pub1 = ip(210, 140, 139, 200);
    let pub2 = ip(210, 140, 139, 201);
    let filtered = ProvenOrigins::filter_public(
        [
            ip(127, 0, 0, 1),
            ip(10, 0, 0, 1),
            ip(192, 168, 1, 1),
            pub1,
            pub1,
            pub2,
        ],
        BASE_EPOCH_MS,
    );
    assert_eq!(filtered.addresses, vec![pub1, pub2]);
    assert_eq!(filtered.refreshed_at_ms, BASE_EPOCH_MS);
    assert_eq!(BUILTIN_ORIGIN_ADDRESSES.len(), 10);
    assert!(BUILTIN_ORIGIN_ADDRESSES.contains(&BUILTIN_ORIGIN_BOOTSTRAP));
}

#[test]
fn proven_origins_memory_preserves_local_refresh_over_stale_config_reseed() {
    let served = ip(210, 140, 139, 200);
    let mem = ProvenOriginsMemory::new(None);
    mem.reseed(None);
    mem.prove(ProvenOrigins::new(vec![served], BASE_EPOCH_MS));
    // Stale config arriving later must not undo locally proven origins.
    mem.reseed(Some(ProvenOrigins::new(vec![], BASE_EPOCH_MS - DAY_MS)));
    assert_eq!(mem.current().unwrap().addresses, vec![served]);
}

#[derive(Clone)]
enum MockOriginBehavior {
    Serve,
    Fail,
    Hang,
}

struct MockOriginBackend {
    bootstrap_enabled: AtomicBool,
    stored: Mutex<Option<ProvenOrigins>>,
    remembered_history: Mutex<Vec<ProvenOrigins>>,
    dns_result: Mutex<Result<Option<Vec<IpAddr>>, String>>,
    dns_calls: AtomicUsize,
    behaviors: Mutex<HashMap<IpAddr, MockOriginBehavior>>,
    probed: Mutex<Vec<IpAddr>>,
}

impl MockOriginBackend {
    fn new(dns_result: Result<Option<Vec<IpAddr>>, String>) -> Self {
        Self {
            bootstrap_enabled: AtomicBool::new(true),
            stored: Mutex::new(None),
            remembered_history: Mutex::new(Vec::new()),
            dns_result: Mutex::new(dns_result),
            dns_calls: AtomicUsize::new(0),
            behaviors: Mutex::new(HashMap::new()),
            probed: Mutex::new(Vec::new()),
        }
    }

    fn set_behavior(&self, addr: IpAddr, behavior: MockOriginBehavior) {
        self.behaviors.lock().unwrap().insert(addr, behavior);
    }

    fn set_stored(&self, origins: Option<ProvenOrigins>) {
        *self.stored.lock().unwrap() = origins;
    }

    fn stored(&self) -> Option<ProvenOrigins> {
        self.stored.lock().unwrap().clone()
    }

    fn probed(&self) -> Vec<IpAddr> {
        self.probed.lock().unwrap().clone()
    }

    fn dns_calls(&self) -> usize {
        self.dns_calls.load(Ordering::Acquire)
    }
}

impl OriginRefreshBackend for MockOriginBackend {
    fn bootstrap_no_sni_enabled(&self) -> bool {
        self.bootstrap_enabled.load(Ordering::Acquire)
    }

    fn proven_origins(&self) -> BoxFuture<'_, Option<ProvenOrigins>> {
        let current = self.stored.lock().unwrap().clone();
        Box::pin(async move { current })
    }

    fn remember_proven_origins(&self, origins: ProvenOrigins) {
        *self.stored.lock().unwrap() = Some(origins.clone());
        self.remembered_history.lock().unwrap().push(origins);
    }

    fn resolve_image_origins(&self) -> BoxFuture<'_, Result<Option<Vec<IpAddr>>, String>> {
        self.dns_calls.fetch_add(1, Ordering::AcqRel);
        let res = self.dns_result.lock().unwrap().clone();
        Box::pin(async move { res })
    }

    fn probe_origin_image(
        &self,
        origin_ip: IpAddr,
        _url: String,
        cancel: CancellationToken,
    ) -> BoxFuture<'_, bool> {
        self.probed.lock().unwrap().push(origin_ip);
        let behavior = self
            .behaviors
            .lock()
            .unwrap()
            .get(&origin_ip)
            .cloned()
            .unwrap_or(MockOriginBehavior::Fail);
        Box::pin(async move {
            match behavior {
                MockOriginBehavior::Serve => true,
                MockOriginBehavior::Fail => false,
                MockOriginBehavior::Hang => {
                    cancel.cancelled().await;
                    false
                }
            }
        })
    }
}

#[tokio::test(start_paused = true)]
async fn origin_refresh_keeps_serving_ignores_refused_403_and_builtin_and_asks_once_a_day() {
    let clock = tokio_epoch_clock(BASE_EPOCH_MS);
    let served = ip(210, 140, 139, 200);
    let refused = ip(210, 140, 139, 201);
    let forbidden = ip(210, 140, 139, 202);
    let built_in = BUILTIN_ORIGIN_ADDRESSES[0];
    let sample = ImageRouteSample::failure("origin", clock());

    let backend = Arc::new(MockOriginBackend::new(Ok(Some(vec![
        built_in, served, refused, forbidden,
    ]))));
    backend.set_behavior(served, MockOriginBehavior::Serve);
    backend.set_behavior(refused, MockOriginBehavior::Fail);
    backend.set_behavior(forbidden, MockOriginBehavior::Fail);

    let idle = Arc::new(AtomicBool::new(false));
    let idle_flag = Arc::clone(&idle);
    let refresh = OriginRefresh::with_clock(
        Arc::clone(&backend),
        Arc::new(move || idle_flag.load(Ordering::Acquire)),
        Arc::new(|| THUMBNAIL_URL.to_owned()),
        Arc::clone(&clock),
    );

    // Not idle: zero DNS queries.
    refresh.note_sample("unicom", &sample);
    refresh.settled().await;
    assert_eq!(backend.dns_calls(), 0);

    // Idle: duplicate samples coalesce to 1 DNS query; built-in IP skipped from probing.
    idle.store(true, Ordering::Release);
    refresh.note_sample("unicom", &sample);
    refresh.note_sample("unicom", &sample);
    refresh.settled().await;
    assert_eq!(backend.dns_calls(), 1);
    assert_eq!(backend.probed(), vec![served, refused, forbidden]);
    assert_eq!(backend.stored().unwrap().addresses, vec![served]);

    // A freshly instantiated OriginRefresh reading the same persisted store does not
    // query DNS again within 24 hours.
    let again = OriginRefresh::with_clock(
        Arc::clone(&backend),
        Arc::new(|| true),
        Arc::new(|| THUMBNAIL_URL.to_owned()),
        Arc::clone(&clock),
    );
    again.note_sample("unicom", &sample);
    again.settled().await;
    assert_eq!(backend.dns_calls(), 1);

    // 24 hours later: eligible to ask DNS once more.
    advance_and_flush(OriginRefreshRules::EVERY).await;
    again.note_sample("unicom", &sample);
    again.settled().await;
    assert_eq!(backend.dns_calls(), 2);
}

#[tokio::test(start_paused = true)]
async fn origin_refresh_pauses_when_visible_image_arrives_and_resumes_without_requerying_dns() {
    let clock = tokio_epoch_clock(BASE_EPOCH_MS);
    let served = ip(210, 140, 139, 200);
    let second = ip(210, 140, 139, 203);
    let sample = ImageRouteSample::failure("origin", clock());

    let backend = Arc::new(MockOriginBackend::new(Ok(Some(vec![served, second]))));
    backend.set_behavior(served, MockOriginBehavior::Serve);
    backend.set_behavior(second, MockOriginBehavior::Serve);

    let pause_after_first = Arc::new(AtomicBool::new(true));
    let backend_for_idle = Arc::clone(&backend);
    let pause_flag = Arc::clone(&pause_after_first);
    let refresh = OriginRefresh::with_clock(
        Arc::clone(&backend),
        Arc::new(move || {
            !(pause_flag.load(Ordering::Acquire) && backend_for_idle.probed().len() == 1)
        }),
        Arc::new(|| THUMBNAIL_URL.to_owned()),
        Arc::clone(&clock),
    );

    refresh.note_sample("unicom", &sample);
    refresh.settled().await;

    // Only the first address was probed; partial result saved with old timestamp (0).
    assert_eq!(backend.probed(), vec![served]);
    let partial = backend.stored().expect("partial origins saved");
    assert_eq!(partial.addresses, vec![served]);
    assert_eq!(partial.refreshed_at_ms, 0);
    assert_eq!(backend.dns_calls(), 1);

    // Visible image completes -> next idle sample probes `second` without calling DNS again.
    pause_after_first.store(false, Ordering::Release);
    refresh.note_sample("unicom", &sample);
    refresh.settled().await;

    assert_eq!(backend.probed(), vec![served, second]);
    assert_eq!(backend.dns_calls(), 1);
    let final_origins = backend.stored().expect("final origins saved");
    assert_eq!(final_origins.addresses, vec![served, second]);
    assert_eq!(final_origins.refreshed_at_ms, BASE_EPOCH_MS);
}

#[tokio::test(start_paused = true)]
async fn origin_refresh_doh_failure_counts_as_days_ask_and_preserves_known_origins() {
    let clock = tokio_epoch_clock(BASE_EPOCH_MS);
    let old_ip = ip(210, 140, 139, 210);
    let backend = Arc::new(MockOriginBackend::new(Err("doh blocked".to_owned())));
    backend.set_stored(Some(ProvenOrigins::new(
        vec![old_ip],
        BASE_EPOCH_MS - 2 * DAY_MS,
    )));

    let refresh = OriginRefresh::with_clock(
        Arc::clone(&backend),
        Arc::new(|| true),
        Arc::new(|| THUMBNAIL_URL.to_owned()),
        Arc::clone(&clock),
    );
    let sample = ImageRouteSample::failure("origin", clock());

    refresh.note_sample("unicom", &sample);
    refresh.settled().await;
    assert_eq!(backend.dns_calls(), 1);
    let saved = backend.stored().expect("saved with refreshed timestamp");
    assert_eq!(saved.addresses, vec![old_ip]);
    assert_eq!(saved.refreshed_at_ms, BASE_EPOCH_MS);

    // Subsequent sample within 24h does not hammer blocked DoH.
    refresh.note_sample("unicom", &sample);
    refresh.settled().await;
    assert_eq!(backend.dns_calls(), 1);
}

#[tokio::test(start_paused = true)]
async fn origin_refresh_drops_removed_dns_ips_caps_at_ten_and_times_out_stalled_probe_at_10s() {
    let clock = tokio_epoch_clock(BASE_EPOCH_MS);
    let stale_ip = ip(210, 140, 139, 199);
    let kept_old = ip(210, 140, 139, 200);
    let stalled = ip(210, 140, 139, 201);
    let extra: Vec<IpAddr> = (202u8..=214).map(|d| ip(210, 140, 139, d)).collect();

    let mut dns_addrs = vec![kept_old, stalled];
    dns_addrs.extend_from_slice(&extra);

    let backend = Arc::new(MockOriginBackend::new(Ok(Some(dns_addrs))));
    backend.set_stored(Some(ProvenOrigins::new(
        vec![stale_ip, kept_old],
        BASE_EPOCH_MS - 2 * DAY_MS,
    )));
    backend.set_behavior(stalled, MockOriginBehavior::Hang);
    for &addr in &extra {
        backend.set_behavior(addr, MockOriginBehavior::Serve);
    }

    let refresh = OriginRefresh::with_clock(
        Arc::clone(&backend),
        Arc::new(|| true),
        Arc::new(|| THUMBNAIL_URL.to_owned()),
        Arc::clone(&clock),
    );
    refresh.trigger_if_idle();

    // Advance past the 10s probe timeout for `stalled`.
    advance_and_flush(Duration::from_secs(11)).await;
    refresh.settled().await;

    let saved = backend.stored().expect("saved refreshed origins");
    assert_eq!(saved.addresses.len(), OriginRefreshRules::MAX_ADDRESSES);
    assert!(!saved.addresses.contains(&stale_ip));
    assert!(!saved.addresses.contains(&stalled));
    assert_eq!(saved.addresses[0], kept_old);
    // Already-proven `kept_old` was NOT re-probed; probing stopped once cap of 10 was reached.
    assert!(!backend.probed().contains(&kept_old));
    assert_eq!(backend.probed().len(), 10); // 1 stalled + 9 newly proven = 10 total kept
}

#[tokio::test(start_paused = true)]
async fn origin_refresh_skips_when_bootstrap_disabled_and_aborts_cleanly_on_close() {
    let clock = tokio_epoch_clock(BASE_EPOCH_MS);
    let hanging = ip(210, 140, 139, 220);
    let backend = Arc::new(MockOriginBackend::new(Ok(Some(vec![hanging]))));
    backend.set_behavior(hanging, MockOriginBehavior::Hang);
    backend.bootstrap_enabled.store(false, Ordering::Release);

    let refresh = OriginRefresh::with_clock(
        Arc::clone(&backend),
        Arc::new(|| true),
        Arc::new(|| THUMBNAIL_URL.to_owned()),
        Arc::clone(&clock),
    );

    refresh.trigger_if_idle();
    refresh.settled().await;
    assert_eq!(backend.dns_calls(), 0);

    // Enable and start refresh; close mid-probe -> aborts immediately without remembering.
    backend.bootstrap_enabled.store(true, Ordering::Release);
    refresh.trigger_if_idle();
    flush_tasks().await;
    assert_eq!(backend.dns_calls(), 1);
    assert_eq!(backend.probed(), vec![hanging]);

    refresh.close();
    refresh.settled().await;
    assert!(backend.stored().is_none());
}
