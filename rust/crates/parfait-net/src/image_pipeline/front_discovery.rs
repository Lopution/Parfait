//! Per-network Cloudflare front discovery and colo labeling (`NET-20`).
//!
//! Probes sampled addresses from [`CloudflarePrefixes`] one at a time while the
//! image worker is idle (no visible image waiting for a lane), verifying each
//! front with `cdn-cgi/trace` (3-letter IATA `colo=`) plus a real thumbnail GET
//! over ECH within a 10 s budget. Keeps up to 2 fronts that beat the current
//! Cloudflare hints by 20% (`< 0.8x`) or reach a new colo within `+20%`
//! (`<= 1.2x`), cools down failed fronts for 24 h, and drops fronts that stay
//! `>= 1.5x` worse than the best other candidate for 24 h.

use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::error::Error;
use std::fmt;
use std::net::IpAddr;
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use parfait_core::net::scores::{ImageRouteSample, ImageRouteScore};
use tokio::sync::watch;
use tokio_util::sync::CancellationToken;

use super::route_discovery::{
    ech_candidate, parse_ech_candidate, CloudflarePrefixes, ExtraFront, FrontColo, FrontProbe,
    FrontRng, ImageRouteDiscovery, OsFrontRng,
};
use super::scheduler::BoxFuture;

/// Injectable epoch-millisecond wall clock for deterministic discovery/refresh tests.
pub type EpochClock = Arc<dyn Fn() -> i64 + Send + Sync>;

/// Returns the default wall clock (`SystemTime::now()` in epoch milliseconds).
pub fn system_epoch_clock() -> EpochClock {
    Arc::new(|| {
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0)
    })
}

/// Callback reporting whether the image worker currently has no visible image
/// waiting for a lane (`scheduler.foreground_queued() == 0`).
pub type IdleCheckFn = Arc<dyn Fn() -> bool + Send + Sync>;

/// Callback supplying the current probe thumbnail URL (recent thumbnail or
/// [`FrontDiscovery::FALLBACK_IMAGE_URL`]).
pub type ProbeImageFn = Arc<dyn Fn() -> String + Send + Sync>;

/// Error raised by [`FrontDiscoveryBackend::probe_get`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FrontProbeError {
    /// No ECH route can be built (direct-only mode, missing ECH config, or
    /// non-public address).
    NoImageFront,
    /// Network/transport probe failure (refused, reset, timeout, TLS error).
    Failed(String),
}

impl fmt::Display for FrontProbeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NoImageFront => f.write_str("NoImageFront"),
            Self::Failed(msg) => write!(f, "front probe failed: {msg}"),
        }
    }
}

impl Error for FrontProbeError {}

/// Response returned by one single-front probe GET (`cdn-cgi/trace` or thumbnail).
#[derive(Debug, Clone)]
pub struct FrontProbeHttpResponse {
    pub status_code: u16,
    pub body: Vec<u8>,
    pub headers_elapsed: Duration,
    pub total_elapsed: Duration,
}

/// Policy and transport seam consumed by [`FrontDiscovery`] (`NET-20`).
///
/// Implemented directly by `ParfaitNetworkPolicy` during Stage 4B-3 cutover.
pub trait FrontDiscoveryBackend: Send + Sync {
    /// Active network identity on the owning policy.
    fn current_network_identity(&self) -> String;

    /// Current [`ImageRouteDiscovery`] state for the active network.
    fn image_route_discovery(&self) -> ImageRouteDiscovery;

    /// Current decayed [`ImageRouteScore`] snapshot keyed by candidate name.
    fn current_image_route_scores(&self) -> BTreeMap<String, ImageRouteScore>;

    /// Applies and persists an updated [`ImageRouteDiscovery`] for `network_identity`.
    fn update_image_route_discovery(&self, network_identity: &str, discovery: ImageRouteDiscovery);

    /// Public front IPs named by the active ECH config (up to `MAX_NAMED_FRONTS`),
    /// or `None` when no ECH config is available or in direct-only mode.
    fn image_fronts_named(&self) -> BoxFuture<'_, Option<Vec<IpAddr>>>;

    /// Sends one verified ECH GET to `url` through `front` alone, reading at most
    /// `max_bytes` and honouring `cancel`.
    fn probe_get(
        &self,
        front: IpAddr,
        url: String,
        max_bytes: usize,
        cancel: CancellationToken,
    ) -> BoxFuture<'_, Result<FrontProbeHttpResponse, FrontProbeError>>;
}

impl<B: FrontDiscoveryBackend + ?Sized> FrontDiscoveryBackend for Arc<B> {
    fn current_network_identity(&self) -> String {
        (**self).current_network_identity()
    }

    fn image_route_discovery(&self) -> ImageRouteDiscovery {
        (**self).image_route_discovery()
    }

    fn current_image_route_scores(&self) -> BTreeMap<String, ImageRouteScore> {
        (**self).current_image_route_scores()
    }

    fn update_image_route_discovery(&self, network_identity: &str, discovery: ImageRouteDiscovery) {
        (**self).update_image_route_discovery(network_identity, discovery)
    }

    fn image_fronts_named(&self) -> BoxFuture<'_, Option<Vec<IpAddr>>> {
        (**self).image_fronts_named()
    }

    fn probe_get(
        &self,
        front: IpAddr,
        url: String,
        max_bytes: usize,
        cancel: CancellationToken,
    ) -> BoxFuture<'_, Result<FrontProbeHttpResponse, FrontProbeError>> {
        (**self).probe_get(front, url, max_bytes, cancel)
    }
}

/// Coordinates per-network Cloudflare front discovery and colo labeling (`NET-20`).
pub struct FrontDiscovery<B: FrontDiscoveryBackend + ?Sized + 'static> {
    inner: Arc<FrontDiscoveryInner<B>>,
}

impl<B: FrontDiscoveryBackend + ?Sized + 'static> Clone for FrontDiscovery<B> {
    fn clone(&self) -> Self {
        Self {
            inner: Arc::clone(&self.inner),
        }
    }
}

struct FrontDiscoveryInner<B: FrontDiscoveryBackend + ?Sized + 'static> {
    backend: Arc<B>,
    idle: IdleCheckFn,
    image: ProbeImageFn,
    clock: EpochClock,
    state: Mutex<FrontDiscoveryState>,
    settled_tx: watch::Sender<bool>,
}

struct FrontDiscoveryState {
    identity: Option<String>,
    loads: u32,
    next_run_id: u64,
    run: Option<DiscoveryRun>,
    /// Cooldown after a `NoImageFront` abort before starting another run.
    rest_until_ms: Option<i64>,
    to_label: VecDeque<IpAddr>,
    label_tried: HashMap<IpAddr, i64>,
    busy: bool,
    closed: bool,
    active_cancel: Option<CancellationToken>,
    rng: Box<dyn FrontRng>,
}

struct DiscoveryRun {
    run_id: u64,
    identity: String,
    started_ms: i64,
    left: VecDeque<IpAddr>,
    passed: Vec<FrontProbe>,
    failed: Vec<IpAddr>,
}

/// Pure constants and static decision functions (`NET-20`), accessible without
/// specifying a concrete [`FrontDiscoveryBackend`] type parameter.
pub struct FrontDiscoveryRules;

impl FrontDiscoveryRules {
    /// Image samples on an unprobed network before starting the first run.
    pub const RUN_AFTER_LOADS: u32 = 20;

    /// Distinct Cloudflare addresses probed per discovery run.
    pub const PROBES: usize = 8;

    /// Maximum newly qualified fronts kept from a single run.
    pub const KEEP: usize = 2;

    /// Per-front probe budget covering both trace and thumbnail GETs.
    pub const PROBE_LIMIT: Duration = Duration::from_secs(10);

    /// Minimum interval between runs (6 h; doubled per fruitless run up to 48 h).
    pub const MIN_WAIT: Duration = Duration::from_secs(6 * 3600);

    /// Cap on exponential backoff doublings (`6h << 3 = 48h`).
    pub const MAX_WAIT_DOUBLINGS: u32 = 3;

    /// Cooldown before a rejected front may be sampled again (24 h).
    pub const REJECT_FOR: Duration = Duration::from_secs(24 * 3600);

    /// Validity interval for a front's colo label before re-reading (24 h).
    pub const LABEL_FOR: Duration = Duration::from_secs(24 * 3600);

    /// Continuous poor-cost duration after which a kept front is dropped (24 h).
    pub const DROP_AFTER: Duration = Duration::from_secs(24 * 3600);

    /// Cost ratio threshold defining a poor front relative to best other candidate.
    pub const WORSE_RATIO: f64 = 1.5;

    /// Failure-share threshold (with weight >= 2) triggering a new discovery run.
    pub const FAILING_SHARE: f64 = 0.3;

    /// Cost ratio threshold to beat existing Cloudflare fronts (`< 0.8x`).
    pub const BEAT_RATIO: f64 = 0.8;

    /// Cost ratio threshold to keep a front in an unused colo (`<= 1.2x`).
    pub const NEW_COLO_RATIO: f64 = 1.2;

    /// Maximum bytes read for `/cdn-cgi/trace`.
    pub const TRACE_MAX_BYTES: usize = 4 * 1024;

    /// Maximum bytes read for a thumbnail probe.
    pub const IMAGE_MAX_BYTES: usize = 256 * 1024;

    pub const IMAGE_HOST: &'static str = "i.pximg.net";
    pub const TRACE_URL: &'static str = "https://i.pximg.net/cdn-cgi/trace";
    pub const FALLBACK_IMAGE_URL: &'static str =
        "https://i.pximg.net/c/360x360_70/img-master/img/2016/04/29/03/33/27/56585648_p0_square1200.jpg";

    const MIN_WAIT_MS: i64 = (6 * 3600 * 1000) as i64;
    const REJECT_FOR_MS: i64 = (24 * 3600 * 1000) as i64;
    const LABEL_FOR_MS: i64 = (24 * 3600 * 1000) as i64;
    const DROP_AFTER_MS: i64 = (24 * 3600 * 1000) as i64;

    /// Whether a discovery run is due on a network with `state` after `loads` samples.
    pub fn due(
        state: &ImageRouteDiscovery,
        loads: u32,
        scores: &BTreeMap<String, ImageRouteScore>,
        now_ms: i64,
    ) -> bool {
        match state.last_run_at_ms {
            None => {
                if loads >= Self::RUN_AFTER_LOADS {
                    return true;
                }
            }
            Some(last_ms) => {
                let doublings = state.fruitless.min(Self::MAX_WAIT_DOUBLINGS);
                let wait_ms = Self::MIN_WAIT_MS << doublings;
                if now_ms - last_ms < wait_ms {
                    return false;
                }
            }
        }

        let mut cloudflare = Vec::new();
        let mut best_other: Option<f64> = None;
        for (key, score) in scores {
            if score.weight <= 0.0 {
                continue;
            }
            if key.starts_with("ech:") {
                cloudflare.push(score);
            } else {
                best_other = Some(best_other.map_or(score.cost, |cur| cur.min(score.cost)));
            }
        }
        if cloudflare.is_empty() {
            return false;
        }
        cloudflare.iter().all(|score| {
            best_other.is_some_and(|best| score.cost >= Self::WORSE_RATIO * best)
                || (score.weight >= 2.0 && score.failure_share > Self::FAILING_SHARE)
        })
    }

    /// Selects the extra fronts to keep after a discovery run: up to [`Self::KEEP`]
    /// qualified newly probed fronts join `current`, ranked by cost (ties keep
    /// `current` ahead of newly probed fronts), filling the slots left by `named`.
    pub fn choose_fronts(
        named: &[IpAddr],
        current: &[ExtraFront],
        probed: &[FrontProbe],
        scores: &BTreeMap<String, ImageRouteScore>,
        colos: &BTreeMap<IpAddr, FrontColo>,
        now_ms: i64,
    ) -> Vec<ExtraFront> {
        let room = ImageRouteDiscovery::MAX_FRONTS
            .saturating_sub(named.len().min(ImageRouteDiscovery::MAX_NAMED_FRONTS));
        let cost_of = |front: IpAddr| -> Option<f64> {
            let score = scores.get(&ech_candidate(front))?;
            (score.weight > 0.0).then_some(score.cost)
        };

        let mut in_use = Vec::with_capacity(ImageRouteDiscovery::MAX_FRONTS);
        for &front in named.iter().take(ImageRouteDiscovery::MAX_NAMED_FRONTS) {
            in_use.push(front);
        }
        for front in current.iter().take(room) {
            in_use.push(front.address);
        }

        let best = in_use
            .iter()
            .filter_map(|&front| cost_of(front))
            .reduce(f64::min);
        let used_colos: HashSet<&str> = in_use
            .iter()
            .filter_map(|front| colos.get(front).map(|c| c.colo.as_str()))
            .collect();

        let mut qualified: Vec<&FrontProbe> = probed
            .iter()
            .filter(|probe| match best {
                None => true,
                Some(best_cost) => {
                    probe.cost < Self::BEAT_RATIO * best_cost
                        || (!used_colos.contains(probe.colo.as_str())
                            && probe.cost <= Self::NEW_COLO_RATIO * best_cost)
                }
            })
            .collect();
        qualified.sort_by(|a, b| a.cost.total_cmp(&b.cost));

        let mut ranked: Vec<(ExtraFront, f64)> = Vec::with_capacity(current.len() + Self::KEEP);
        for front in current {
            ranked.push((
                front.clone(),
                cost_of(front.address).unwrap_or(f64::INFINITY),
            ));
        }
        for probe in qualified.into_iter().take(Self::KEEP) {
            ranked.push((ExtraFront::new(probe.address, now_ms), probe.cost));
        }

        // Rust's slice::sort_by is stable, so ties keep current fronts first.
        ranked.sort_by(|a, b| a.1.total_cmp(&b.1));
        ranked
            .into_iter()
            .take(room)
            .map(|(front, _)| front)
            .collect()
    }

    /// Updates each kept front's `worse_since_ms` timestamp and drops any front
    /// continuously `>= WORSE_RATIO` times worse than the best other candidate
    /// for at least [`Self::DROP_AFTER`]. Returns `None` when nothing changed.
    pub fn judge(
        fronts: &[ExtraFront],
        scores: &BTreeMap<String, ImageRouteScore>,
        now_ms: i64,
    ) -> Option<Vec<ExtraFront>> {
        let mut changed = false;
        let mut next = Vec::with_capacity(fronts.len());

        for front in fronts {
            let key = ech_candidate(front.address);
            let score = scores.get(&key);
            let best_other = scores
                .iter()
                .filter(|(other, s)| other.as_str() != key && s.weight > 0.0)
                .map(|(_, s)| s.cost)
                .reduce(f64::min);

            let (Some(score), Some(best_other)) = (score.filter(|s| s.weight > 0.0), best_other)
            else {
                next.push(front.clone());
                continue;
            };

            let worse = score.cost >= Self::WORSE_RATIO * best_other;
            let since = if worse {
                Some(front.worse_since_ms.unwrap_or(now_ms))
            } else {
                None
            };
            if since.is_some_and(|s| now_ms - s >= Self::DROP_AFTER_MS) {
                changed = true;
                continue;
            }
            if since != front.worse_since_ms {
                changed = true;
            }
            next.push(front.with_worse_since(since));
        }

        changed.then_some(next)
    }

    /// Extracts a 3-letter uppercase IATA colo code from a `/cdn-cgi/trace` body.
    pub fn parse_trace_colo(trace: &[u8]) -> Option<String> {
        let text = String::from_utf8_lossy(trace);
        for line in text.lines() {
            if let Some(raw) = line.strip_prefix("colo=") {
                let colo = raw.trim();
                if colo.len() == 3 && colo.bytes().all(|b| b.is_ascii_uppercase()) {
                    return Some(colo.to_owned());
                }
            }
        }
        None
    }

    /// Retains colo labels younger than `2 * LABEL_FOR` (48 h).
    fn prune_colos(colos: BTreeMap<IpAddr, FrontColo>, now_ms: i64) -> BTreeMap<IpAddr, FrontColo> {
        let max_age_ms = Self::LABEL_FOR_MS * 2;
        colos
            .into_iter()
            .filter(|(_, colo)| now_ms - colo.at_ms < max_age_ms)
            .collect()
    }
}

impl<B: FrontDiscoveryBackend + ?Sized + 'static> FrontDiscovery<B> {
    /// Creates a discovery coordinator with production OS RNG and system clock.
    pub fn new(backend: Arc<B>, idle: IdleCheckFn, image: ProbeImageFn) -> Self {
        Self::with_options(
            backend,
            idle,
            image,
            Box::new(OsFrontRng::new()),
            system_epoch_clock(),
        )
    }

    /// Creates a discovery coordinator with injectable RNG and epoch clock.
    pub fn with_options(
        backend: Arc<B>,
        idle: IdleCheckFn,
        image: ProbeImageFn,
        rng: Box<dyn FrontRng>,
        clock: EpochClock,
    ) -> Self {
        let (settled_tx, _) = watch::channel(true);
        Self {
            inner: Arc::new(FrontDiscoveryInner {
                backend,
                idle,
                image,
                clock,
                state: Mutex::new(FrontDiscoveryState {
                    identity: None,
                    loads: 0,
                    next_run_id: 0,
                    run: None,
                    rest_until_ms: None,
                    to_label: VecDeque::new(),
                    label_tried: HashMap::new(),
                    busy: false,
                    closed: false,
                    active_cancel: None,
                    rng,
                }),
                settled_tx,
            }),
        }
    }

    /// Completes once no probe step is currently in flight.
    pub async fn settled(&self) {
        let mut rx = self.inner.settled_tx.subscribe();
        let _ = rx.wait_for(|&idle| idle).await;
    }

    /// Records an image route sample: updates load counters, queues stale/missing
    /// colo labels, judges kept fronts for 24 h degradation, triggers a new run
    /// when due, and pumps queued work while idle.
    pub fn note_sample(&self, network_identity: &str, sample: &ImageRouteSample) {
        if network_identity != self.inner.backend.current_network_identity() {
            return;
        }

        let stale_cancel = {
            let mut state = self.inner.state.lock().unwrap();
            if state.closed {
                return;
            }
            if state.identity.as_deref() != Some(network_identity) {
                state.identity = Some(network_identity.to_owned());
                state.loads = 0;
                state.run = None;
                state.rest_until_ms = None;
                state.to_label.clear();
                state.label_tried.clear();
                state.active_cancel.take()
            } else {
                None
            }
        };
        if let Some(cancel) = stale_cancel {
            cancel.cancel();
        }

        let now_ms = (self.inner.clock)();
        let mut disc = self.inner.backend.image_route_discovery();
        let scores = self.inner.backend.current_image_route_scores();

        {
            let mut state = self.inner.state.lock().unwrap();
            if state.closed || state.identity.as_deref() != Some(network_identity) {
                return;
            }
            if disc.last_run_at_ms.is_none() {
                state.loads = state.loads.saturating_add(1);
            }
            if let Some(addr) = parse_ech_candidate(&sample.candidate) {
                let label_due = disc
                    .colos
                    .get(&addr)
                    .is_none_or(|c| now_ms - c.at_ms >= FrontDiscoveryRules::LABEL_FOR_MS);
                let tried_due = state
                    .label_tried
                    .get(&addr)
                    .is_none_or(|&t| now_ms - t >= FrontDiscoveryRules::LABEL_FOR_MS);
                if label_due && tried_due {
                    state.label_tried.insert(addr, now_ms);
                    state.to_label.push_back(addr);
                }
            }
        }

        if let Some(next_fronts) = FrontDiscoveryRules::judge(&disc.fronts, &scores, now_ms) {
            disc.fronts = next_fronts;
            self.inner
                .backend
                .update_image_route_discovery(network_identity, disc.clone());
        }

        {
            let mut state = self.inner.state.lock().unwrap();
            if state.closed || state.identity.as_deref() != Some(network_identity) {
                return;
            }
            let rest_elapsed = state.rest_until_ms.is_none_or(|rest| now_ms >= rest);
            if state.run.is_none()
                && rest_elapsed
                && FrontDiscoveryRules::due(&disc, state.loads, &scores, now_ms)
            {
                let mut exclude = HashSet::new();
                for front in &disc.fronts {
                    exclude.insert(front.address);
                }
                exclude.insert(ImageRouteDiscovery::SEED_FRONT);
                for (&addr, &rejected_at) in &disc.rejected {
                    if now_ms - rejected_at < FrontDiscoveryRules::REJECT_FOR_MS {
                        exclude.insert(addr);
                    }
                }
                let sampled = CloudflarePrefixes::sample(
                    &mut *state.rng,
                    FrontDiscoveryRules::PROBES,
                    &exclude,
                );
                state.next_run_id += 1;
                let run_id = state.next_run_id;
                state.run = Some(DiscoveryRun {
                    run_id,
                    identity: network_identity.to_owned(),
                    started_ms: now_ms,
                    left: VecDeque::from(sampled),
                    passed: Vec::new(),
                    failed: Vec::new(),
                });
            }
        }

        pump(&self.inner);
    }

    /// Resumes queued label or discovery probes if the worker is currently idle.
    pub fn pump_if_idle(&self) {
        pump(&self.inner);
    }

    /// Resets per-network discovery state and cancels any in-flight probe from an
    /// older network identity.
    pub fn reset_for_network(&self, network_identity: &str) {
        let cancel = {
            let mut state = self.inner.state.lock().unwrap_or_else(|e| e.into_inner());
            if state.closed || state.identity.as_deref() == Some(network_identity) {
                return;
            }
            state.identity = Some(network_identity.to_owned());
            state.loads = 0;
            state.run = None;
            state.rest_until_ms = None;
            state.to_label.clear();
            state.label_tried.clear();
            state.active_cancel.take()
        };
        if let Some(cancel) = cancel {
            cancel.cancel();
        }
    }

    /// Stops queued work and cancels any in-flight probe so it ends without effect.
    pub fn close(&self) {
        let cancel = {
            let mut state = self.inner.state.lock().unwrap_or_else(|e| e.into_inner());
            state.closed = true;
            state.run = None;
            state.to_label.clear();
            state.active_cancel.take()
        };
        if let Some(cancel) = cancel {
            cancel.cancel();
        }
    }
}

enum WorkItem {
    Label {
        identity: String,
        front: IpAddr,
    },
    Probe {
        run_id: u64,
        identity: String,
        front: IpAddr,
    },
}

fn pump<B: FrontDiscoveryBackend + ?Sized + 'static>(inner: &Arc<FrontDiscoveryInner<B>>) {
    if !(inner.idle)() {
        let state = inner.state.lock().unwrap();
        if !state.busy {
            let _ = inner.settled_tx.send_replace(true);
        }
        return;
    }

    // Never panic or pop queued work if invoked synchronously outside a Tokio
    // runtime; work stays queued until a runtime is active.
    let Ok(rt) = tokio::runtime::Handle::try_current() else {
        let state = inner.state.lock().unwrap();
        if !state.busy {
            let _ = inner.settled_tx.send_replace(true);
        }
        return;
    };

    let next_step = {
        let mut state = inner.state.lock().unwrap();
        if state.closed || state.busy {
            if !state.busy {
                let _ = inner.settled_tx.send_replace(true);
            }
            return;
        }

        let work = if let Some(front) = state.to_label.pop_front() {
            state
                .identity
                .clone()
                .map(|identity| WorkItem::Label { identity, front })
        } else if let Some(run) = state.run.as_mut() {
            run.left.pop_front().map(|front| WorkItem::Probe {
                run_id: run.run_id,
                identity: run.identity.clone(),
                front,
            })
        } else {
            None
        };

        let Some(work) = work else {
            let _ = inner.settled_tx.send_replace(true);
            return;
        };

        state.busy = true;
        let cancel = CancellationToken::new();
        state.active_cancel = Some(cancel.clone());
        let _ = inner.settled_tx.send_replace(false);
        (work, cancel)
    };

    let (work, cancel) = next_step;
    let inner_clone = Arc::clone(inner);
    rt.spawn(async move {
        let _guard = StepGuard {
            inner: Arc::clone(&inner_clone),
        };
        match work {
            WorkItem::Label { identity, front } => {
                run_label(&inner_clone, &identity, front, cancel).await;
            }
            WorkItem::Probe {
                run_id,
                identity,
                front,
            } => {
                run_probe_for(&inner_clone, run_id, &identity, front, cancel).await;
            }
        }
    });
}

struct StepGuard<B: FrontDiscoveryBackend + ?Sized + 'static> {
    inner: Arc<FrontDiscoveryInner<B>>,
}

impl<B: FrontDiscoveryBackend + ?Sized + 'static> Drop for StepGuard<B> {
    fn drop(&mut self) {
        {
            let mut state = self.inner.state.lock().unwrap_or_else(|e| e.into_inner());
            state.busy = false;
            state.active_cancel = None;
        }
        // Only spawn the next queued step if we are not unwinding from a panic.
        if !std::thread::panicking() {
            pump(&self.inner);
        } else {
            let _ = self.inner.settled_tx.send_replace(true);
        }
    }
}

fn is_current<B: FrontDiscoveryBackend + ?Sized + 'static>(
    inner: &FrontDiscoveryInner<B>,
    identity: &str,
) -> bool {
    let local_current = {
        let state = inner.state.lock().unwrap();
        !state.closed && state.identity.as_deref() == Some(identity)
    };
    local_current && inner.backend.current_network_identity() == identity
}

async fn run_label<B: FrontDiscoveryBackend + ?Sized + 'static>(
    inner: &FrontDiscoveryInner<B>,
    identity: &str,
    front: IpAddr,
    cancel: CancellationToken,
) {
    let colo = match probe_front(inner, front, false, cancel).await {
        Ok(Some((colo, _))) => colo,
        Ok(None) | Err(FrontProbeError::NoImageFront) | Err(FrontProbeError::Failed(_)) => return,
    };
    if !is_current(inner, identity) {
        return;
    }
    let now_ms = (inner.clock)();
    let mut disc = inner.backend.image_route_discovery();
    disc.colos.insert(front, FrontColo::new(colo, now_ms));
    disc.colos = FrontDiscoveryRules::prune_colos(disc.colos, now_ms);
    inner.backend.update_image_route_discovery(identity, disc);
}

async fn run_probe_for<B: FrontDiscoveryBackend + ?Sized + 'static>(
    inner: &FrontDiscoveryInner<B>,
    run_id: u64,
    identity: &str,
    front: IpAddr,
    cancel: CancellationToken,
) {
    match probe_front(inner, front, true, cancel.clone()).await {
        Err(FrontProbeError::NoImageFront) => {
            let now_ms = (inner.clock)();
            let mut state = inner.state.lock().unwrap();
            if state.run.as_ref().is_some_and(|r| r.run_id == run_id) {
                state.run = None;
                state.rest_until_ms = Some(now_ms + FrontDiscoveryRules::MIN_WAIT_MS);
            }
        }
        Ok(outcome) => {
            if !is_current(inner, identity) {
                return;
            }
            let finished = {
                let mut state = inner.state.lock().unwrap();
                let Some(run) = state.run.as_mut().filter(|r| r.run_id == run_id) else {
                    return;
                };
                match outcome {
                    Some((colo, Some(cost))) => {
                        run.passed.push(FrontProbe {
                            address: front,
                            colo,
                            cost,
                        });
                    }
                    _ => run.failed.push(front),
                }
                run.left.is_empty()
            };
            if finished {
                finish_run(inner, run_id, identity, &cancel).await;
            }
        }
        Err(FrontProbeError::Failed(_)) => {
            if !is_current(inner, identity) {
                return;
            }
            let finished = {
                let mut state = inner.state.lock().unwrap();
                let Some(run) = state.run.as_mut().filter(|r| r.run_id == run_id) else {
                    return;
                };
                run.failed.push(front);
                run.left.is_empty()
            };
            if finished {
                finish_run(inner, run_id, identity, &cancel).await;
            }
        }
    }
}

async fn finish_run<B: FrontDiscoveryBackend + ?Sized + 'static>(
    inner: &FrontDiscoveryInner<B>,
    run_id: u64,
    identity: &str,
    cancel: &CancellationToken,
) {
    let named = tokio::select! {
        biased;
        _ = cancel.cancelled() => return,
        named = inner.backend.image_fronts_named() => named.unwrap_or_default(),
    };
    if !is_current(inner, identity) {
        return;
    }
    let run = {
        let mut state = inner.state.lock().unwrap();
        if !state.run.as_ref().is_some_and(|r| r.run_id == run_id) {
            return;
        }
        state.run.take().expect("checked matching run")
    };

    let now_ms = (inner.clock)();
    let disc = inner.backend.image_route_discovery();
    let scores = inner.backend.current_image_route_scores();
    let fronts = FrontDiscoveryRules::choose_fronts(
        &named,
        &disc.fronts,
        &run.passed,
        &scores,
        &disc.colos,
        now_ms,
    );

    let passed_addrs: HashSet<IpAddr> = run.passed.iter().map(|p| p.address).collect();
    let added = fronts.iter().any(|f| passed_addrs.contains(&f.address));

    let mut rejected: BTreeMap<IpAddr, i64> = disc
        .rejected
        .into_iter()
        .filter(|&(_, at)| now_ms - at < FrontDiscoveryRules::REJECT_FOR_MS)
        .collect();
    for addr in run.failed {
        rejected.insert(addr, now_ms);
    }

    let mut colos = disc.colos;
    for probe in &run.passed {
        if fronts.iter().any(|f| f.address == probe.address) {
            colos.insert(probe.address, FrontColo::new(probe.colo.clone(), now_ms));
        }
    }
    let colos = FrontDiscoveryRules::prune_colos(colos, now_ms);

    let updated = ImageRouteDiscovery {
        fronts,
        rejected,
        last_run_at_ms: Some(run.started_ms),
        fruitless: if added {
            0
        } else {
            disc.fruitless.saturating_add(1)
        },
        colos,
    };
    inner
        .backend
        .update_image_route_discovery(&run.identity, updated);
}

struct CancelOnDrop(CancellationToken);

impl Drop for CancelOnDrop {
    fn drop(&mut self) {
        self.0.cancel();
    }
}

/// Probes `front`: trace for its IATA colo and (when `image == true`) one
/// thumbnail GET for its normalized cost, sharing a single 10 s timeout budget.
async fn probe_front<B: FrontDiscoveryBackend + ?Sized + 'static>(
    inner: &FrontDiscoveryInner<B>,
    front: IpAddr,
    image: bool,
    step_cancel: CancellationToken,
) -> Result<Option<(String, Option<f64>)>, FrontProbeError> {
    let probe_cancel = step_cancel.child_token();
    let _cancel_guard = CancelOnDrop(probe_cancel.clone());
    let deadline = tokio::time::Instant::now() + FrontDiscoveryRules::PROBE_LIMIT;

    let run = async {
        let trace = inner
            .backend
            .probe_get(
                front,
                FrontDiscoveryRules::TRACE_URL.to_owned(),
                FrontDiscoveryRules::TRACE_MAX_BYTES,
                probe_cancel.clone(),
            )
            .await?;
        if trace.status_code != 200 {
            return Ok(None);
        }
        let Some(colo) = FrontDiscoveryRules::parse_trace_colo(&trace.body) else {
            return Ok(None);
        };
        if !image {
            return Ok(Some((colo, None)));
        }

        let image_url = (inner.image)();
        let thumb = inner
            .backend
            .probe_get(
                front,
                image_url,
                FrontDiscoveryRules::IMAGE_MAX_BYTES,
                probe_cancel.clone(),
            )
            .await?;
        if thumb.status_code != 200 || thumb.body.is_empty() {
            return Ok(None);
        }
        let headers_us = thumb.headers_elapsed.as_micros().min(i64::MAX as u128) as i64;
        let total_us = thumb.total_elapsed.as_micros().min(i64::MAX as u128) as i64;
        let cost = ImageRouteSample::load(
            "",
            headers_us,
            total_us,
            thumb.body.len() as i64,
            (inner.clock)(),
        )
        .cost;
        Ok(Some((colo, Some(cost))))
    };

    tokio::select! {
        biased;
        _ = step_cancel.cancelled() => Ok(None),
        _ = tokio::time::sleep_until(deadline) => {
            probe_cancel.cancel();
            Ok(None)
        }
        res = run => match res {
            Ok(val) => Ok(val),
            Err(FrontProbeError::NoImageFront) => Err(FrontProbeError::NoImageFront),
            Err(FrontProbeError::Failed(_)) => Ok(None),
        }
    }
}
