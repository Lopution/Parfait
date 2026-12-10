//! Encrypted-DNS Pixiv image origin refresh (`NET-21`).
//!
//! At most once per day while the image worker is idle, queries `i.pximg.net`
//! via DoH (never system DNS), proves each new public IP beyond the built-in ten
//! and already-proven set with a verified empty-SNI image GET (10 s timeout),
//! keeps up to 10 proven addresses, and drops addresses DNS no longer lists.
//! Visible image demand pauses probing mid-run and resumes later without
//! re-querying DNS; failed DoH lookups count as the day's ask.

use std::collections::{HashSet, VecDeque};
use std::net::{IpAddr, Ipv4Addr};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use parfait_core::net::destination::is_public_network_ip;
use parfait_core::net::scores::ImageRouteSample;
use tokio::sync::watch;
use tokio_util::sync::CancellationToken;

use super::front_discovery::{system_epoch_clock, EpochClock, IdleCheckFn, ProbeImageFn};
use super::scheduler::BoxFuture;

/// Built-in bootstrap origin IP for Pixiv image hosts (`PixivFastRouteStore.bootstrap`).
pub const BUILTIN_ORIGIN_BOOTSTRAP: IpAddr = IpAddr::V4(Ipv4Addr::new(210, 140, 139, 133));

/// Built-in ten Pixiv image origin addresses (`210.140.139.129..=138`, `NET-21`).
pub const BUILTIN_ORIGIN_ADDRESSES: [IpAddr; 10] = [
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

/// Pixiv image origin addresses beyond [`BUILTIN_ORIGIN_ADDRESSES`] that DoH
/// named and an empty-SNI image GET proved, together with the last DNS ask time.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProvenOrigins {
    pub addresses: Vec<IpAddr>,
    pub refreshed_at_ms: i64,
}

impl ProvenOrigins {
    pub fn new(addresses: Vec<IpAddr>, refreshed_at_ms: i64) -> Self {
        Self {
            addresses,
            refreshed_at_ms,
        }
    }

    /// Constructs [`ProvenOrigins`] retaining only deduplicated public IPs (`NET-02`).
    pub fn filter_public(
        addresses: impl IntoIterator<Item = IpAddr>,
        refreshed_at_ms: i64,
    ) -> Self {
        let mut seen = HashSet::new();
        let filtered = addresses
            .into_iter()
            .filter(|&ip| is_public_network_ip(ip) && seen.insert(ip))
            .collect();
        Self {
            addresses: filtered,
            refreshed_at_ms,
        }
    }
}

/// Worker-side non-clobbering origin memory: a stale config push sent before the
/// main isolate heard of a refresh does not undo locally proven origins.
#[derive(Clone, Default)]
pub struct ProvenOriginsMemory {
    inner: Arc<Mutex<ProvenOriginsMemoryState>>,
}

#[derive(Default)]
struct ProvenOriginsMemoryState {
    origins: Option<ProvenOrigins>,
    proven_here: bool,
}

impl ProvenOriginsMemory {
    pub fn new(initial: Option<ProvenOrigins>) -> Self {
        Self {
            inner: Arc::new(Mutex::new(ProvenOriginsMemoryState {
                origins: initial,
                proven_here: false,
            })),
        }
    }

    /// Applies seeded proven origins from config unless this worker already
    /// refreshed origins locally.
    pub fn reseed(&self, next: Option<ProvenOrigins>) {
        let mut state = self.inner.lock().unwrap();
        if !state.proven_here {
            state.origins = next;
        }
    }

    /// Records newly proven origins locally, taking precedence over stale configs.
    pub fn prove(&self, origins: ProvenOrigins) {
        let mut state = self.inner.lock().unwrap();
        state.origins = Some(origins);
        state.proven_here = true;
    }

    /// Returns the currently known proven origins, if any.
    pub fn current(&self) -> Option<ProvenOrigins> {
        self.inner.lock().unwrap().origins.clone()
    }
}

/// Constants for [`OriginRefresh`] (`NET-21`), accessible without generic parameters.
pub struct OriginRefreshRules;

impl OriginRefreshRules {
    /// Minimum interval between DoH origin queries (24 h).
    pub const EVERY: Duration = Duration::from_secs(24 * 3600);

    /// Maximum number of proven origin addresses retained alongside the built-in ten.
    pub const MAX_ADDRESSES: usize = 10;

    /// Per-address empty-SNI image probe timeout (10 s).
    pub const PROBE_LIMIT: Duration = Duration::from_secs(10);

    const EVERY_MS: i64 = (24 * 3600 * 1000) as i64;
}

/// Policy, DoH resolver, and empty-SNI probe seam consumed by [`OriginRefresh`] (`NET-21`).
///
/// Implemented directly by `ParfaitNetworkPolicy` during Stage 4B-3 cutover.
pub trait OriginRefreshBackend: Send + Sync {
    /// Whether the `bootstrapNoSni` origin route candidate is currently enabled.
    fn bootstrap_no_sni_enabled(&self) -> bool;

    /// Previously persisted/known [`ProvenOrigins`], if any.
    fn proven_origins(&self) -> BoxFuture<'_, Option<ProvenOrigins>>;

    /// Applies and persists refreshed [`ProvenOrigins`].
    fn remember_proven_origins(&self, origins: ProvenOrigins);

    /// Resolves `i.pximg.net` via encrypted DNS (DoH only; never system DNS).
    ///
    /// - `Ok(Some(addrs))`: DoH returned addresses.
    /// - `Ok(None)`: DoH is off or direct-only mode is active.
    /// - `Err(msg)`: DoH lookup failed (counts as the day's ask).
    fn resolve_image_origins(&self) -> BoxFuture<'_, Result<Option<Vec<IpAddr>>, String>>;

    /// Probes `origin_ip` with a verified empty-SNI GET to `url` (honouring
    /// `cancel`), returning `true` iff status is 200 and body is non-empty.
    fn probe_origin_image(
        &self,
        origin_ip: IpAddr,
        url: String,
        cancel: CancellationToken,
    ) -> BoxFuture<'_, bool>;
}

impl<B: OriginRefreshBackend + ?Sized> OriginRefreshBackend for Arc<B> {
    fn bootstrap_no_sni_enabled(&self) -> bool {
        (**self).bootstrap_no_sni_enabled()
    }

    fn proven_origins(&self) -> BoxFuture<'_, Option<ProvenOrigins>> {
        (**self).proven_origins()
    }

    fn remember_proven_origins(&self, origins: ProvenOrigins) {
        (**self).remember_proven_origins(origins)
    }

    fn resolve_image_origins(&self) -> BoxFuture<'_, Result<Option<Vec<IpAddr>>, String>> {
        (**self).resolve_image_origins()
    }

    fn probe_origin_image(
        &self,
        origin_ip: IpAddr,
        url: String,
        cancel: CancellationToken,
    ) -> BoxFuture<'_, bool> {
        (**self).probe_origin_image(origin_ip, url, cancel)
    }
}

/// Daily idle DoH-backed origin IP refresher (`NET-21`).
pub struct OriginRefresh<B: OriginRefreshBackend + ?Sized + 'static> {
    inner: Arc<OriginRefreshInner<B>>,
}

impl<B: OriginRefreshBackend + ?Sized + 'static> Clone for OriginRefresh<B> {
    fn clone(&self) -> Self {
        Self {
            inner: Arc::clone(&self.inner),
        }
    }
}

struct OriginRefreshInner<B: OriginRefreshBackend + ?Sized + 'static> {
    backend: Arc<B>,
    idle: IdleCheckFn,
    image: ProbeImageFn,
    clock: EpochClock,
    state: Mutex<OriginRefreshState>,
    settled_tx: watch::Sender<bool>,
}

struct OriginRefreshState {
    next_ask_ms: Option<i64>,
    pending: Option<ProbingRun>,
    running: bool,
    closed: bool,
    active_cancel: Option<CancellationToken>,
}

struct ProbingRun {
    asked_at_ms: i64,
    before_ms: i64,
    kept: Vec<IpAddr>,
    rest: VecDeque<IpAddr>,
}

impl<B: OriginRefreshBackend + ?Sized + 'static> OriginRefresh<B> {
    /// Creates an origin refresher with the system wall clock.
    pub fn new(backend: Arc<B>, idle: IdleCheckFn, image: ProbeImageFn) -> Self {
        Self::with_clock(backend, idle, image, system_epoch_clock())
    }

    /// Creates an origin refresher with an injectable epoch clock for deterministic tests.
    pub fn with_clock(
        backend: Arc<B>,
        idle: IdleCheckFn,
        image: ProbeImageFn,
        clock: EpochClock,
    ) -> Self {
        let (settled_tx, _) = watch::channel(true);
        Self {
            inner: Arc::new(OriginRefreshInner {
                backend,
                idle,
                image,
                clock,
                state: Mutex::new(OriginRefreshState {
                    next_ask_ms: None,
                    pending: None,
                    running: false,
                    closed: false,
                    active_cancel: None,
                }),
                settled_tx,
            }),
        }
    }

    /// Completes once no refresh/probe run is currently active.
    pub async fn settled(&self) {
        let mut rx = self.inner.settled_tx.subscribe();
        let _ = rx.wait_for(|&idle| idle).await;
    }

    /// Called for each recorded image route sample; starts or resumes a refresh
    /// when due and the worker is idle.
    pub fn note_sample(&self, _network_identity: &str, _sample: &ImageRouteSample) {
        self.trigger_if_idle();
    }

    /// Starts or resumes an origin refresh if enabled, due, and idle.
    pub fn trigger_if_idle(&self) {
        if !self.inner.backend.bootstrap_no_sni_enabled() || !(self.inner.idle)() {
            return;
        }
        let Ok(rt) = tokio::runtime::Handle::try_current() else {
            return;
        };
        let now_ms = (self.inner.clock)();
        let cancel = {
            let mut state = self.inner.state.lock().unwrap();
            if state.closed || state.running || state.next_ask_ms.is_some_and(|next| now_ms < next)
            {
                return;
            }
            state.running = true;
            let cancel = CancellationToken::new();
            state.active_cancel = Some(cancel.clone());
            let _ = self.inner.settled_tx.send_replace(false);
            cancel
        };

        let inner = Arc::clone(&self.inner);
        rt.spawn(async move {
            let _guard = RefreshGuard {
                inner: Arc::clone(&inner),
            };
            run_refresh(&inner, cancel).await;
        });
    }

    /// Stops queued/paused work and cancels any in-flight origin probe.
    pub fn close(&self) {
        let cancel = {
            let mut state = self.inner.state.lock().unwrap_or_else(|e| e.into_inner());
            state.closed = true;
            state.pending = None;
            state.active_cancel.take()
        };
        if let Some(cancel) = cancel {
            cancel.cancel();
        }
    }
}

struct RefreshGuard<B: OriginRefreshBackend + ?Sized + 'static> {
    inner: Arc<OriginRefreshInner<B>>,
}

impl<B: OriginRefreshBackend + ?Sized + 'static> Drop for RefreshGuard<B> {
    fn drop(&mut self) {
        {
            let mut state = self.inner.state.lock().unwrap_or_else(|e| e.into_inner());
            state.running = false;
            state.active_cancel = None;
        }
        let _ = self.inner.settled_tx.send_replace(true);
    }
}

struct CancelOnDrop(CancellationToken);

impl Drop for CancelOnDrop {
    fn drop(&mut self) {
        self.0.cancel();
    }
}

fn is_closed<B: OriginRefreshBackend + ?Sized + 'static>(inner: &OriginRefreshInner<B>) -> bool {
    inner.state.lock().unwrap().closed
}

async fn run_refresh<B: OriginRefreshBackend + ?Sized + 'static>(
    inner: &OriginRefreshInner<B>,
    cancel: CancellationToken,
) {
    let pending = inner.state.lock().unwrap().pending.take();
    if let Some(run) = pending {
        probe_run(inner, run, cancel).await;
        return;
    }

    let known = tokio::select! {
        biased;
        _ = cancel.cancelled() => return,
        known = inner.backend.proven_origins() => known,
    };
    if is_closed(inner) {
        return;
    }

    let now_ms = (inner.clock)();
    if let Some(ref existing) = known {
        if now_ms - existing.refreshed_at_ms < OriginRefreshRules::EVERY_MS {
            inner.state.lock().unwrap().next_ask_ms =
                Some(existing.refreshed_at_ms + OriginRefreshRules::EVERY_MS);
            return;
        }
    }

    inner.state.lock().unwrap().next_ask_ms = Some(now_ms + OriginRefreshRules::EVERY_MS);

    let resolved = tokio::select! {
        biased;
        _ = cancel.cancelled() => return,
        res = inner.backend.resolve_image_origins() => res,
    };

    let named = match resolved {
        Ok(Some(addrs)) => addrs,
        Ok(None) => return,
        Err(_) => {
            if !is_closed(inner) {
                let preserved = known.map(|k| k.addresses).unwrap_or_default();
                inner
                    .backend
                    .remember_proven_origins(ProvenOrigins::new(preserved, now_ms));
            }
            return;
        }
    };
    if is_closed(inner) {
        return;
    }

    // Keep only public IPs returned by DoH.
    let named: Vec<IpAddr> = named
        .into_iter()
        .filter(|&ip| is_public_network_ip(ip))
        .collect();
    let built_in: HashSet<IpAddr> = BUILTIN_ORIGIN_ADDRESSES.into_iter().collect();
    let named_set: HashSet<IpAddr> = named.iter().copied().collect();

    let (before_ms, existing_addrs) = match known {
        Some(k) => (k.refreshed_at_ms, k.addresses),
        None => (0, Vec::new()),
    };

    // Drop previously proven addresses that DoH no longer names.
    let kept: Vec<IpAddr> = existing_addrs
        .into_iter()
        .filter(|addr| named_set.contains(addr))
        .collect();

    let mut seen: HashSet<IpAddr> = built_in;
    for &addr in &kept {
        seen.insert(addr);
    }
    let rest: VecDeque<IpAddr> = named
        .into_iter()
        .filter(|&addr| seen.insert(addr))
        .collect();

    probe_run(
        inner,
        ProbingRun {
            asked_at_ms: now_ms,
            before_ms,
            kept,
            rest,
        },
        cancel,
    )
    .await;
}

async fn probe_run<B: OriginRefreshBackend + ?Sized + 'static>(
    inner: &OriginRefreshInner<B>,
    mut run: ProbingRun,
    cancel: CancellationToken,
) {
    while !run.rest.is_empty() && run.kept.len() < OriginRefreshRules::MAX_ADDRESSES {
        if is_closed(inner) || cancel.is_cancelled() {
            return;
        }
        if !(inner.idle)() {
            let kept_so_far = run.kept.clone();
            let before_ms = run.before_ms;
            {
                let mut state = inner.state.lock().unwrap();
                if state.closed {
                    return;
                }
                state.pending = Some(run);
                state.next_ask_ms = None;
            }
            // Persist what is already proven without advancing refreshed_at_ms so
            // the remaining probes resume on the next idle sample.
            inner
                .backend
                .remember_proven_origins(ProvenOrigins::new(kept_so_far, before_ms));
            return;
        }

        let addr = run.rest.pop_front().expect("checked non-empty");
        if probe_single_origin(inner, addr, &cancel).await {
            run.kept.push(addr);
        }
    }

    if is_closed(inner) || cancel.is_cancelled() {
        return;
    }

    inner.state.lock().unwrap().next_ask_ms = Some(run.asked_at_ms + OriginRefreshRules::EVERY_MS);
    inner
        .backend
        .remember_proven_origins(ProvenOrigins::new(run.kept, run.asked_at_ms));
}

async fn probe_single_origin<B: OriginRefreshBackend + ?Sized + 'static>(
    inner: &OriginRefreshInner<B>,
    addr: IpAddr,
    cancel: &CancellationToken,
) -> bool {
    let probe_cancel = cancel.child_token();
    let _guard = CancelOnDrop(probe_cancel.clone());
    let deadline = tokio::time::Instant::now() + OriginRefreshRules::PROBE_LIMIT;
    let url = (inner.image)();

    tokio::select! {
        biased;
        _ = cancel.cancelled() => false,
        _ = tokio::time::sleep_until(deadline) => {
            probe_cancel.cancel();
            false
        }
        ok = inner.backend.probe_origin_image(addr, url, probe_cancel.clone()) => ok,
    }
}
