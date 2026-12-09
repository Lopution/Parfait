//! Stall-detecting hedged image fetch (`IMG-16`).
//!
//! A whole-body image GET (non-original) that receives no response headers for
//! `2.5 s` or no body bytes for `2 s` marks its [`ImageFlight`] stalled via a
//! lazy monotonic timer (zero per-chunk timer churn). While a foreground
//! interest waits on the flight (immediately or once one joins) and the
//! worker-wide [`HedgeBudget`] (default `3`) has capacity, a single secondary
//! GET is dispatched to another route candidate (`ImageRouteTrack::avoid`),
//! holding the hedged body in memory up to `8 MiB`. The first complete body
//! wins and immediately aborts the losing leg; if both legs fail, the primary
//! leg's error is returned.

use std::collections::BTreeSet;
use std::error::Error;
use std::fmt;
use std::future::Future;
use std::pin::Pin;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::task::{Context, Poll};
use std::time::Duration;

use bytes::Bytes;
use futures_util::{Stream, StreamExt};
use tokio::sync::{oneshot, Notify};
use tokio_util::sync::{CancellationToken, WaitForCancellationFutureOwned};

use super::cache::{ImageCacheError, ImageStoreError};
use super::scheduler::{BoxFuture, ImageFlight};

/// Default stall thresholds and hedge bounds (`IMG-16`).
pub struct ImageStall;

impl ImageStall {
    /// Stall threshold before response headers arrive (`2.5 s`).
    pub const HEADERS_TIMEOUT: Duration = Duration::from_millis(2500);

    /// Stall threshold between consecutive response body chunks (`2 s`).
    pub const BODY_TIMEOUT: Duration = Duration::from_secs(2);

    /// Maximum concurrent hedges across one image worker (`3`).
    pub const MAX_HEDGES: usize = 3;

    /// Maximum body size buffered in memory by a hedge attempt (`8 MiB`).
    pub const MAX_HEDGE_BYTES: usize = 8 << 20;
}

/// Configurable stall and memory limits for [`HedgedImageFetch`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct HedgeConfig {
    pub headers_timeout: Duration,
    pub body_timeout: Duration,
    pub max_hedge_bytes: usize,
}

impl Default for HedgeConfig {
    fn default() -> Self {
        Self {
            headers_timeout: ImageStall::HEADERS_TIMEOUT,
            body_timeout: ImageStall::BODY_TIMEOUT,
            max_hedge_bytes: ImageStall::MAX_HEDGE_BYTES,
        }
    }
}

/// Tracks route candidates attempted by one image request and candidates a
/// hedged retry must avoid (`IMG-16`).
///
/// Mirrors leave `sent` empty; a primary request with empty `sent` is never
/// hedged because there is no candidate to steer away from.
#[derive(Debug, Clone, Default)]
pub struct ImageRouteTrack {
    avoid: BTreeSet<String>,
    sent: Arc<Mutex<Vec<String>>>,
}

impl ImageRouteTrack {
    pub fn new() -> Self {
        Self::default()
    }

    /// Creates a track that avoids every route candidate in `avoid`.
    pub fn avoiding(avoid: impl IntoIterator<Item = String>) -> Self {
        Self {
            avoid: avoid.into_iter().collect(),
            sent: Arc::new(Mutex::new(Vec::new())),
        }
    }

    /// Route candidates this attempt must not select.
    pub fn avoid(&self) -> &BTreeSet<String> {
        &self.avoid
    }

    /// Records a route candidate (or fallback tier name) attempted by this send.
    pub fn record_sent(&self, route: impl Into<String>) {
        let route = route.into();
        let mut sent = self.sent.lock().unwrap();
        if !sent.contains(&route) {
            sent.push(route);
        }
    }

    /// Snapshot of route candidates attempted so far, in order.
    pub fn sent(&self) -> Vec<String> {
        self.sent.lock().unwrap().clone()
    }

    /// Whether no route candidates have been recorded yet.
    pub fn is_sent_empty(&self) -> bool {
        self.sent.lock().unwrap().is_empty()
    }
}

/// Worker-wide concurrency budget bounding simultaneous hedged image GETs (`IMG-16`).
#[derive(Debug, Clone)]
pub struct HedgeBudget {
    inner: Arc<HedgeBudgetInner>,
}

#[derive(Debug)]
struct HedgeBudgetInner {
    limit: usize,
    in_use: AtomicUsize,
}

/// RAII permit acquired from [`HedgeBudget`]; releases its slot on drop.
#[derive(Debug)]
pub struct HedgePermit {
    inner: Arc<HedgeBudgetInner>,
}

impl Drop for HedgePermit {
    fn drop(&mut self) {
        let prev = self.inner.in_use.fetch_sub(1, Ordering::AcqRel);
        debug_assert!(prev > 0, "HedgeBudget released more than acquired");
    }
}

impl Default for HedgeBudget {
    fn default() -> Self {
        Self::new(ImageStall::MAX_HEDGES)
    }
}

impl HedgeBudget {
    pub fn new(limit: usize) -> Self {
        Self {
            inner: Arc::new(HedgeBudgetInner {
                limit,
                in_use: AtomicUsize::new(0),
            }),
        }
    }

    pub fn limit(&self) -> usize {
        self.inner.limit
    }

    pub fn in_use(&self) -> usize {
        self.inner.in_use.load(Ordering::Acquire)
    }

    /// Attempts to reserve one hedge slot; returns `None` when the budget is full.
    pub fn try_acquire(&self) -> Option<HedgePermit> {
        let mut current = self.inner.in_use.load(Ordering::Acquire);
        loop {
            if current >= self.inner.limit {
                return None;
            }
            match self.inner.in_use.compare_exchange_weak(
                current,
                current + 1,
                Ordering::AcqRel,
                Ordering::Acquire,
            ) {
                Ok(_) => {
                    return Some(HedgePermit {
                        inner: Arc::clone(&self.inner),
                    });
                }
                Err(observed) => current = observed,
            }
        }
    }
}

/// Boxed streaming body returned by an [`ImageAttemptBackend`].
pub type ImageBodyStream<E> = Pin<Box<dyn Stream<Item = Result<Bytes, E>> + Send>>;

/// Request descriptor handed to [`ImageAttemptBackend::send`] for one attempt.
#[derive(Clone)]
pub struct ImageAttemptRequest {
    /// Canonical image URL.
    pub url: String,
    /// Route track recording candidates sent and candidates to avoid.
    pub track: ImageRouteTrack,
    /// Cooperative cancel signal: fires when the flight cancels or this leg is
    /// superseded by the other leg winning.
    pub cancel: CancellationToken,
    /// `true` for the secondary hedged attempt, `false` for the primary attempt.
    pub is_hedge: bool,
    /// `true` when the primary attempt runs on the background lane
    /// (`flight.background() && !is_hedge`).
    pub background: bool,
}

impl fmt::Debug for ImageAttemptRequest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ImageAttemptRequest")
            .field("is_hedge", &self.is_hedge)
            .field("background", &self.background)
            .field("avoid_count", &self.track.avoid().len())
            .finish()
    }
}

/// Streaming HTTP response returned by one [`ImageAttemptBackend`] attempt.
pub struct ImageAttemptResponse<E> {
    pub status_code: u16,
    pub content_length: Option<u64>,
    pub route: Option<String>,
    pub body: ImageBodyStream<E>,
}

/// Transport/policy backend seam consumed by [`HedgedImageFetch`].
///
/// Designed so `Arc<ParfaitNetworkPolicy>` can implement this trait directly
/// in Stage 4B-3 without changing `hedge.rs`.
pub trait ImageAttemptBackend: Send + Sync {
    type Error: Send + Sync + 'static;

    fn send(
        &self,
        request: ImageAttemptRequest,
    ) -> BoxFuture<'_, Result<ImageAttemptResponse<Self::Error>, Self::Error>>;
}

impl<B: ImageAttemptBackend + ?Sized> ImageAttemptBackend for Arc<B> {
    type Error = B::Error;

    fn send(
        &self,
        request: ImageAttemptRequest,
    ) -> BoxFuture<'_, Result<ImageAttemptResponse<Self::Error>, Self::Error>> {
        (**self).send(request)
    }
}

/// Stream-level error passed into the body store when reading the primary leg.
#[derive(Debug)]
pub enum HedgeStreamError<E> {
    /// The other leg won first, so this stream was cut short.
    Superseded,
    /// The owning [`ImageFlight`] was cancelled.
    Cancelled,
    /// The underlying backend byte stream failed.
    Backend(E),
}

impl<E: fmt::Display> fmt::Display for HedgeStreamError<E> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Superseded => f.write_str("image attempt superseded by winning leg"),
            Self::Cancelled => f.write_str("image flight cancelled"),
            Self::Backend(err) => fmt::Display::fmt(err, f),
        }
    }
}

impl<E: Error + 'static> Error for HedgeStreamError<E> {
    fn source(&self) -> Option<&(dyn Error + 'static)> {
        match self {
            Self::Backend(err) => Some(err),
            Self::Superseded | Self::Cancelled => None,
        }
    }
}

/// Terminal error returned by [`HedgedImageFetch::run`].
#[derive(Debug)]
pub enum HedgedFetchError<E, SE = ImageCacheError> {
    /// Primary response returned a non-200 HTTP status code.
    HttpStatus { status_code: u16 },
    /// Owning flight was cancelled before a leg completed.
    Cancelled,
    /// Primary backend/transport failure (preserved even if the hedge also failed).
    Backend(E),
    /// Store/commit failure (e.g., `ImageCacheError::Incomplete` or disk I/O error).
    Store(SE),
}

impl<E: fmt::Display, SE: fmt::Display> fmt::Display for HedgedFetchError<E, SE> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::HttpStatus { status_code } => write!(f, "HTTP {status_code}"),
            Self::Cancelled => f.write_str("image fetch cancelled"),
            Self::Backend(err) => fmt::Display::fmt(err, f),
            Self::Store(err) => fmt::Display::fmt(err, f),
        }
    }
}

impl<E, SE> Error for HedgedFetchError<E, SE>
where
    E: Error + 'static,
    SE: Error + 'static,
{
    fn source(&self) -> Option<&(dyn Error + 'static)> {
        match self {
            Self::Backend(err) => Some(err),
            Self::Store(err) => Some(err),
            Self::HttpStatus { .. } | Self::Cancelled => None,
        }
    }
}

/// Which leg committed the winning image body.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HedgeWinner {
    Primary,
    Hedge,
}

/// Winner and route metadata emitted when [`HedgedImageFetch::run`] succeeds.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HedgeDiagnostics {
    pub winner: HedgeWinner,
    /// Whether the stall clock fired at least once during the fetch.
    pub stalled: bool,
    /// Whether a hedged secondary attempt was dispatched.
    pub hedge_launched: bool,
    /// Route candidates attempted by the primary leg.
    pub primary_routes: Vec<String>,
    /// Route candidates attempted by the hedged leg (empty if none launched).
    pub hedge_routes: Vec<String>,
    /// Winner route reported in response metadata, or last sent route on winning track.
    pub winner_route: Option<String>,
    /// Total bytes delivered by the winning leg.
    pub received_bytes: u64,
    /// Declared `Content-Length`, if known.
    pub total_bytes: Option<u64>,
}

/// Successful output of [`HedgedImageFetch::run`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HedgedFetchOutcome<T> {
    pub value: T,
    pub diagnostics: HedgeDiagnostics,
}

/// Monotonic byte progress callback `(received_bytes, total_bytes)`.
pub type ProgressCallback = Arc<dyn Fn(u64, Option<u64>) + Send + Sync>;

/// Store callback committing either the streaming primary body or the winning
/// in-memory hedge body.
pub type ImageStoreFn<T, E, SE> = Arc<
    dyn Fn(
            ImageBodyStream<HedgeStreamError<E>>,
            Option<u64>,
        ) -> BoxFuture<'static, Result<T, ImageStoreError<SE, HedgeStreamError<E>>>>
        + Send
        + Sync,
>;

/// Single whole-body hedged image GET orchestrator (`IMG-16`).
pub struct HedgedImageFetch<B, T, E, SE = ImageCacheError>
where
    B: ImageAttemptBackend<Error = E> + 'static,
    T: Send + 'static,
    E: Send + Sync + 'static,
    SE: Send + Sync + 'static,
{
    url: String,
    flight: ImageFlight,
    budget: HedgeBudget,
    config: HedgeConfig,
    backend: Arc<B>,
    store: ImageStoreFn<T, E, SE>,
    progress: Option<ProgressCallback>,
}

impl<B, T, E, SE> HedgedImageFetch<B, T, E, SE>
where
    B: ImageAttemptBackend<Error = E> + 'static,
    T: Send + 'static,
    E: Send + Sync + 'static,
    SE: Send + Sync + 'static,
{
    pub fn new(
        url: impl Into<String>,
        flight: ImageFlight,
        budget: HedgeBudget,
        backend: Arc<B>,
        store: ImageStoreFn<T, E, SE>,
    ) -> Self {
        Self {
            url: url.into(),
            flight,
            budget,
            config: HedgeConfig::default(),
            backend,
            store,
            progress: None,
        }
    }

    pub fn with_config(mut self, config: HedgeConfig) -> Self {
        self.config = config;
        self
    }

    pub fn with_progress(mut self, progress: ProgressCallback) -> Self {
        self.progress = Some(progress);
        self
    }

    /// Executes the hedged image fetch once and returns the stored value with
    /// winner diagnostics.
    pub async fn run(self) -> Result<HedgedFetchOutcome<T>, HedgedFetchError<E, SE>> {
        let (result_tx, result_rx) = oneshot::channel();
        let (primary_result_tx, primary_result_rx) = oneshot::channel();
        let primary_cancel = self.flight.cancel_token().child_token();

        let coord = Arc::new(HedgeCoord {
            url: self.url,
            flight: self.flight.clone(),
            budget: self.budget,
            config: self.config,
            backend: self.backend,
            store: self.store,
            progress: self.progress,
            primary_track: ImageRouteTrack::new(),
            primary_cancel: primary_cancel.clone(),
            timer_notify: Notify::new(),
            state: Mutex::new(CoordState {
                winner: None,
                finished: false,
                quiet_gap: self.config.headers_timeout,
                quiet_origin: tokio::time::Instant::now(),
                timer_armed: true,
                timer_generation: 0,
                stalled: false,
                ever_stalled: false,
                primary_received: 0,
                hedge_received: 0,
                max_received: 0,
                total_bytes: None,
                primary_route_hint: None,
                hedge_route_hint: None,
                primary_over: false,
                primary_failure: None,
                primary_result_rx: Some(primary_result_rx),
                hedge_launched: false,
                hedge_over: false,
                hedge_track: None,
                hedge_cancel: None,
                hedge_done_rx: None,
                result_tx: Some(result_tx),
            }),
        });

        let coord_for_seen = Arc::clone(&coord);
        coord.flight.set_on_seen(Some(Arc::new(move || {
            coord_for_seen.try_launch_hedge();
        })));

        let timer_handle = tokio::spawn(run_quiet_timer(Arc::clone(&coord)));
        let _primary_handle = tokio::spawn(run_primary(Arc::clone(&coord), primary_result_tx));

        let _cleanup = RunCleanupGuard {
            coord: Arc::clone(&coord),
            timer_handle,
        };

        match result_rx.await {
            Ok(outcome) => outcome,
            Err(_) => Err(HedgedFetchError::Cancelled),
        }
    }
}

struct RunCleanupGuard<B, T, E, SE>
where
    B: ImageAttemptBackend<Error = E> + 'static,
    T: Send + 'static,
    E: Send + Sync + 'static,
    SE: Send + Sync + 'static,
{
    coord: Arc<HedgeCoord<B, T, E, SE>>,
    timer_handle: tokio::task::JoinHandle<()>,
}

impl<B, T, E, SE> Drop for RunCleanupGuard<B, T, E, SE>
where
    B: ImageAttemptBackend<Error = E> + 'static,
    T: Send + 'static,
    E: Send + Sync + 'static,
    SE: Send + Sync + 'static,
{
    fn drop(&mut self) {
        self.coord.flight.set_on_seen(None);
        self.timer_handle.abort();
        let hedge_cancel = {
            let mut state = self.coord.state.lock().unwrap_or_else(|e| e.into_inner());
            state.finished = true;
            state.timer_armed = false;
            state.hedge_cancel.clone()
        };
        self.coord.primary_cancel.cancel();
        if let Some(cancel) = hedge_cancel {
            cancel.cancel();
        }
        self.coord.timer_notify.notify_one();
    }
}

struct HedgeCoord<B, T, E, SE>
where
    B: ImageAttemptBackend<Error = E> + 'static,
    T: Send + 'static,
    E: Send + Sync + 'static,
    SE: Send + Sync + 'static,
{
    url: String,
    flight: ImageFlight,
    budget: HedgeBudget,
    config: HedgeConfig,
    backend: Arc<B>,
    store: ImageStoreFn<T, E, SE>,
    progress: Option<ProgressCallback>,
    primary_track: ImageRouteTrack,
    primary_cancel: CancellationToken,
    timer_notify: Notify,
    state: Mutex<CoordState<T, E, SE>>,
}

type FetchResultSender<T, E, SE> =
    oneshot::Sender<Result<HedgedFetchOutcome<T>, HedgedFetchError<E, SE>>>;

struct CoordState<T, E, SE> {
    winner: Option<HedgeWinner>,
    finished: bool,
    quiet_gap: Duration,
    quiet_origin: tokio::time::Instant,
    timer_armed: bool,
    timer_generation: u64,
    stalled: bool,
    ever_stalled: bool,
    primary_received: u64,
    hedge_received: u64,
    max_received: u64,
    total_bytes: Option<u64>,
    primary_route_hint: Option<String>,
    hedge_route_hint: Option<String>,
    primary_over: bool,
    primary_failure: Option<HedgedFetchError<E, SE>>,
    primary_result_rx: Option<oneshot::Receiver<Option<T>>>,
    hedge_launched: bool,
    hedge_over: bool,
    hedge_track: Option<ImageRouteTrack>,
    hedge_cancel: Option<CancellationToken>,
    hedge_done_rx: Option<oneshot::Receiver<()>>,
    result_tx: Option<FetchResultSender<T, E, SE>>,
}

impl<B, T, E, SE> HedgeCoord<B, T, E, SE>
where
    B: ImageAttemptBackend<Error = E> + 'static,
    T: Send + 'static,
    E: Send + Sync + 'static,
    SE: Send + Sync + 'static,
{
    fn has_winner(&self) -> bool {
        let state = self.state.lock().unwrap();
        state.winner.is_some() || state.finished
    }

    fn on_primary_headers(&self, content_length: Option<u64>, route_hint: Option<String>) {
        let clear_stalled = {
            let mut state = self.state.lock().unwrap();
            if state.winner.is_some() || state.finished {
                return;
            }
            if state.total_bytes.is_none() {
                state.total_bytes = content_length;
            }
            if let Some(ref route) = route_hint {
                self.primary_track.record_sent(route.clone());
                state.primary_route_hint = route_hint;
            }
            state.quiet_gap = self.config.body_timeout;
            state.quiet_origin = tokio::time::Instant::now();
            state.timer_armed = true;
            state.timer_generation += 1;
            if state.stalled {
                state.stalled = false;
                true
            } else {
                false
            }
        };
        if clear_stalled {
            self.flight.set_stalled(false);
        }
        self.timer_notify.notify_one();
    }

    fn on_hedge_headers(&self, content_length: Option<u64>, route_hint: Option<String>) {
        let mut state = self.state.lock().unwrap();
        if state.total_bytes.is_none() {
            state.total_bytes = content_length;
        }
        if let Some(ref route) = route_hint {
            if let Some(ref track) = state.hedge_track {
                track.record_sent(route.clone());
            }
            state.hedge_route_hint = route_hint;
        }
    }

    fn on_chunk(&self, leg: HedgeWinner, len: u64) {
        let (clear_stalled, should_notify_timer, progress_report) = {
            let mut state = self.state.lock().unwrap();
            let leg_received = match leg {
                HedgeWinner::Primary => {
                    state.primary_received = state.primary_received.saturating_add(len);
                    state.primary_received
                }
                HedgeWinner::Hedge => {
                    state.hedge_received = state.hedge_received.saturating_add(len);
                    state.hedge_received
                }
            };
            state.quiet_origin = tokio::time::Instant::now();
            let clear_stalled = if state.stalled {
                state.stalled = false;
                true
            } else {
                false
            };
            let should_notify_timer =
                if !state.timer_armed && state.winner.is_none() && !state.finished {
                    state.timer_armed = true;
                    state.quiet_gap = self.config.body_timeout;
                    state.timer_generation += 1;
                    true
                } else {
                    false
                };
            let progress_report = if leg_received > state.max_received {
                state.max_received = leg_received;
                Some((state.max_received, state.total_bytes))
            } else {
                None
            };
            (clear_stalled, should_notify_timer, progress_report)
        };

        if clear_stalled {
            self.flight.set_stalled(false);
        }
        if should_notify_timer {
            self.timer_notify.notify_one();
        }
        if let Some((received, total)) = progress_report {
            if let Some(ref cb) = self.progress {
                cb(received, total);
            }
        }
    }

    fn try_launch_hedge(self: &Arc<Self>) {
        {
            let state = self.state.lock().unwrap();
            if !state.stalled || state.winner.is_some() || state.finished || state.hedge_launched {
                return;
            }
        }
        if self.flight.is_cancelled() || !self.flight.seen() || self.primary_track.is_sent_empty() {
            return;
        }
        let Some(permit) = self.budget.try_acquire() else {
            return;
        };

        let avoid = self.primary_track.sent();
        if avoid.is_empty() {
            drop(permit);
            return;
        }

        let hedge_track = ImageRouteTrack::avoiding(avoid);
        let hedge_cancel = self.flight.cancel_token().child_token();
        let (hedge_done_tx, hedge_done_rx) = oneshot::channel();

        let launched = {
            let mut state = self.state.lock().unwrap();
            if !state.stalled || state.winner.is_some() || state.finished || state.hedge_launched {
                false
            } else {
                state.hedge_launched = true;
                state.hedge_track = Some(hedge_track.clone());
                state.hedge_cancel = Some(hedge_cancel.clone());
                state.hedge_done_rx = Some(hedge_done_rx);
                true
            }
        };

        if !launched {
            drop(permit);
            return;
        }

        tokio::spawn(run_hedge(
            Arc::clone(self),
            hedge_track,
            hedge_cancel,
            permit,
            hedge_done_tx,
        ));
    }

    fn build_diagnostics(
        &self,
        state: &CoordState<T, E, SE>,
        winner: HedgeWinner,
    ) -> HedgeDiagnostics {
        let primary_routes = self.primary_track.sent();
        let hedge_routes = state
            .hedge_track
            .as_ref()
            .map(ImageRouteTrack::sent)
            .unwrap_or_default();
        let (winner_route, received_bytes) = match winner {
            HedgeWinner::Primary => (
                state
                    .primary_route_hint
                    .clone()
                    .or_else(|| primary_routes.last().cloned()),
                state.primary_received,
            ),
            HedgeWinner::Hedge => (
                state
                    .hedge_route_hint
                    .clone()
                    .or_else(|| hedge_routes.last().cloned()),
                state.hedge_received,
            ),
        };
        HedgeDiagnostics {
            winner,
            stalled: state.ever_stalled,
            hedge_launched: state.hedge_launched,
            primary_routes,
            hedge_routes,
            winner_route,
            received_bytes,
            total_bytes: state.total_bytes,
        }
    }

    fn complete_result(&self, res: Result<HedgedFetchOutcome<T>, HedgedFetchError<E, SE>>) {
        let tx = {
            let mut state = self.state.lock().unwrap();
            state.finished = true;
            state.timer_armed = false;
            state.result_tx.take()
        };
        self.timer_notify.notify_one();
        if let Some(tx) = tx {
            let _ = tx.send(res);
        }
    }

    fn on_primary_failed(&self, err: HedgedFetchError<E, SE>) {
        let fail_tx = {
            let mut state = self.state.lock().unwrap();
            state.primary_over = true;
            if state.primary_failure.is_none() {
                state.primary_failure = Some(err);
            }
            if state.winner.is_some()
                || state.finished
                || (state.hedge_launched && !state.hedge_over)
            {
                None
            } else {
                state.finished = true;
                state.timer_armed = false;
                state.result_tx.take().zip(state.primary_failure.take())
            }
        };
        if let Some((tx, primary_err)) = fail_tx {
            self.timer_notify.notify_one();
            let _ = tx.send(Err(primary_err));
        }
    }

    fn on_hedge_failed(&self) {
        let fail_tx = {
            let mut state = self.state.lock().unwrap();
            state.hedge_over = true;
            if state.winner.is_some() || state.finished || !state.primary_over {
                None
            } else {
                state.finished = true;
                state.timer_armed = false;
                state.result_tx.take().zip(state.primary_failure.take())
            }
        };
        if let Some((tx, primary_err)) = fail_tx {
            self.timer_notify.notify_one();
            let _ = tx.send(Err(primary_err));
        }
    }
}

struct PrimarySignalGuard<T> {
    tx: Option<oneshot::Sender<Option<T>>>,
}

impl<T> PrimarySignalGuard<T> {
    fn send(mut self, val: Option<T>) {
        if let Some(tx) = self.tx.take() {
            let _ = tx.send(val);
        }
    }
}

impl<T> Drop for PrimarySignalGuard<T> {
    fn drop(&mut self) {
        if let Some(tx) = self.tx.take() {
            let _ = tx.send(None);
        }
    }
}

struct HedgeDoneGuard {
    tx: Option<oneshot::Sender<()>>,
}

impl Drop for HedgeDoneGuard {
    fn drop(&mut self) {
        if let Some(tx) = self.tx.take() {
            let _ = tx.send(());
        }
    }
}

async fn run_quiet_timer<B, T, E, SE>(coord: Arc<HedgeCoord<B, T, E, SE>>)
where
    B: ImageAttemptBackend<Error = E> + 'static,
    T: Send + 'static,
    E: Send + Sync + 'static,
    SE: Send + Sync + 'static,
{
    loop {
        enum Action {
            Exit,
            WaitNotify,
            FireStall,
            SleepUntil {
                deadline: tokio::time::Instant,
                generation: u64,
            },
        }

        let action = {
            let mut state = coord.state.lock().unwrap();
            if state.winner.is_some() || state.finished {
                Action::Exit
            } else if !state.timer_armed {
                Action::WaitNotify
            } else {
                let now = tokio::time::Instant::now();
                let elapsed = now.saturating_duration_since(state.quiet_origin);
                if elapsed >= state.quiet_gap {
                    state.timer_armed = false;
                    state.stalled = true;
                    state.ever_stalled = true;
                    Action::FireStall
                } else {
                    Action::SleepUntil {
                        deadline: now + (state.quiet_gap - elapsed),
                        generation: state.timer_generation,
                    }
                }
            }
        };

        match action {
            Action::Exit => return,
            Action::WaitNotify => {
                coord.timer_notify.notified().await;
            }
            Action::FireStall => {
                coord.flight.set_stalled(true);
                coord.try_launch_hedge();
            }
            Action::SleepUntil {
                deadline,
                generation,
            } => {
                let notified = coord.timer_notify.notified();
                tokio::pin!(notified);
                notified.as_mut().enable();

                let stale = {
                    let state = coord.state.lock().unwrap();
                    state.winner.is_some()
                        || state.finished
                        || !state.timer_armed
                        || state.timer_generation != generation
                };
                if stale {
                    continue;
                }

                tokio::select! {
                    _ = tokio::time::sleep_until(deadline) => {}
                    _ = notified => {}
                }
            }
        }
    }
}

async fn run_primary<B, T, E, SE>(
    coord: Arc<HedgeCoord<B, T, E, SE>>,
    primary_result_tx: oneshot::Sender<Option<T>>,
) where
    B: ImageAttemptBackend<Error = E> + 'static,
    T: Send + 'static,
    E: Send + Sync + 'static,
    SE: Send + Sync + 'static,
{
    let result_guard = PrimarySignalGuard {
        tx: Some(primary_result_tx),
    };

    let req = ImageAttemptRequest {
        url: coord.url.clone(),
        track: coord.primary_track.clone(),
        cancel: coord.primary_cancel.clone(),
        is_hedge: false,
        background: coord.flight.background(),
    };

    let response = tokio::select! {
        biased;
        _ = coord.primary_cancel.cancelled() => {
            result_guard.send(None);
            coord.on_primary_failed(HedgedFetchError::Cancelled);
            return;
        }
        res = coord.backend.send(req) => match res {
            Ok(resp) => resp,
            Err(err) => {
                result_guard.send(None);
                coord.on_primary_failed(HedgedFetchError::Backend(err));
                return;
            }
        }
    };

    if coord.has_winner() {
        drop(response);
        result_guard.send(None);
        return;
    }

    if response.status_code != 200 {
        let status_code = response.status_code;
        let mut body = response.body;
        // Drain error response body (matching Dart's `await response.stream.drain()`),
        // stopping immediately if cancelled or superseded.
        loop {
            tokio::select! {
                biased;
                _ = coord.primary_cancel.cancelled() => break,
                next = body.next() => {
                    if next.is_none() {
                        break;
                    }
                }
            }
        }
        drop(body);
        result_guard.send(None);
        let err = if coord.flight.is_cancelled() {
            HedgedFetchError::Cancelled
        } else {
            HedgedFetchError::HttpStatus { status_code }
        };
        coord.on_primary_failed(err);
        return;
    }

    let length = response.content_length;
    coord.on_primary_headers(length, response.route);

    let coord_for_chunk = Arc::clone(&coord);
    let body: ImageBodyStream<HedgeStreamError<E>> = Box::pin(EndableBodyStream::new(
        response.body,
        coord.primary_cancel.clone(),
        coord.flight.cancel_token().clone(),
        Arc::new(move |n| coord_for_chunk.on_chunk(HedgeWinner::Primary, n)),
    ));

    match (coord.store)(body, length).await {
        Ok(value) => {
            let claim = {
                let mut state = coord.state.lock().unwrap();
                state.primary_over = true;
                if state.winner.is_none() && !state.finished {
                    state.winner = Some(HedgeWinner::Primary);
                    state.timer_armed = false;
                    let cancel = state.hedge_cancel.clone();
                    let done_rx = state.hedge_done_rx.take();
                    Some((cancel, done_rx))
                } else {
                    None
                }
            };

            if let Some((hedge_cancel, hedge_done_rx)) = claim {
                coord.timer_notify.notify_one();
                result_guard.send(None);
                if let Some(cancel) = hedge_cancel {
                    cancel.cancel();
                }
                if let Some(done_rx) = hedge_done_rx {
                    let _ = done_rx.await;
                }
                let diagnostics = {
                    let state = coord.state.lock().unwrap();
                    coord.build_diagnostics(&state, HedgeWinner::Primary)
                };
                coord.complete_result(Ok(HedgedFetchOutcome { value, diagnostics }));
            } else {
                // Hedge claimed victory right before we checked: hand our
                // already-stored value to the hedge so it avoids storing twice.
                result_guard.send(Some(value));
            }
        }
        Err(ImageStoreError::Stream(HedgeStreamError::Superseded)) => {
            result_guard.send(None);
            coord.on_primary_failed(HedgedFetchError::Cancelled);
        }
        Err(ImageStoreError::Stream(HedgeStreamError::Cancelled)) => {
            result_guard.send(None);
            coord.on_primary_failed(HedgedFetchError::Cancelled);
        }
        Err(ImageStoreError::Stream(HedgeStreamError::Backend(err))) => {
            result_guard.send(None);
            coord.on_primary_failed(HedgedFetchError::Backend(err));
        }
        Err(ImageStoreError::Store(err)) => {
            result_guard.send(None);
            coord.on_primary_failed(HedgedFetchError::Store(err));
        }
    }
}

async fn run_hedge<B, T, E, SE>(
    coord: Arc<HedgeCoord<B, T, E, SE>>,
    track: ImageRouteTrack,
    cancel: CancellationToken,
    permit: HedgePermit,
    done_tx: oneshot::Sender<()>,
) where
    B: ImageAttemptBackend<Error = E> + 'static,
    T: Send + 'static,
    E: Send + Sync + 'static,
    SE: Send + Sync + 'static,
{
    // Declaration order guarantees `permit` drops BEFORE `_done_guard` signals,
    // so `budget.in_use()` is already decremented when waiters unblock.
    let _done_guard = HedgeDoneGuard { tx: Some(done_tx) };
    let permit = permit;

    let req = ImageAttemptRequest {
        url: coord.url.clone(),
        track,
        cancel: cancel.clone(),
        is_hedge: true,
        background: false,
    };

    let response = tokio::select! {
        biased;
        _ = cancel.cancelled() => {
            drop(permit);
            coord.on_hedge_failed();
            return;
        }
        res = coord.backend.send(req) => match res {
            Ok(resp) => resp,
            Err(_) => {
                drop(permit);
                coord.on_hedge_failed();
                return;
            }
        }
    };

    if coord.has_winner() {
        drop(response);
        drop(permit);
        coord.on_hedge_failed();
        return;
    }

    let length = response.content_length;
    if response.status_code != 200 {
        drop(response);
        drop(permit);
        coord.on_hedge_failed();
        return;
    }
    if let Some(declared) = length {
        if declared > coord.config.max_hedge_bytes as u64 {
            drop(response);
            drop(permit);
            coord.on_hedge_failed();
            return;
        }
    }

    coord.on_hedge_headers(length, response.route);

    let mut body = response.body;
    let mut collected = Vec::new();
    loop {
        tokio::select! {
            biased;
            _ = cancel.cancelled() => {
                drop(body);
                drop(permit);
                coord.on_hedge_failed();
                return;
            }
            item = body.next() => match item {
                Some(Ok(chunk)) => {
                    if collected.len().saturating_add(chunk.len()) > coord.config.max_hedge_bytes {
                        drop(body);
                        drop(permit);
                        coord.on_hedge_failed();
                        return;
                    }
                    if !chunk.is_empty() {
                        collected.extend_from_slice(&chunk);
                        coord.on_chunk(HedgeWinner::Hedge, chunk.len() as u64);
                    }
                }
                Some(Err(_)) => {
                    drop(body);
                    drop(permit);
                    coord.on_hedge_failed();
                    return;
                }
                None => break,
            }
        }
    }
    drop(body);

    // Validate declared Content-Length before claiming victory so a truncated
    // (or oversized) hedge EOF fails silently instead of aborting a healthy primary.
    if let Some(declared) = length {
        if collected.len() as u64 != declared {
            drop(permit);
            coord.on_hedge_failed();
            return;
        }
    }

    let primary_rx = {
        let mut state = coord.state.lock().unwrap();
        state.hedge_over = true;
        if state.winner.is_none() && !state.finished {
            state.winner = Some(HedgeWinner::Hedge);
            state.timer_armed = false;
            Some(state.primary_result_rx.take())
        } else {
            None
        }
    };

    let Some(primary_rx) = primary_rx else {
        drop(permit);
        return;
    };

    coord.timer_notify.notify_one();
    // Abort primary immediately so its partial temp file is cleaned up.
    coord.primary_cancel.cancel();

    let primary_value = match primary_rx {
        Some(rx) => rx.await.ok().flatten(),
        None => None,
    };

    let primary_won_store = primary_value.is_some();
    let store_result = if let Some(value) = primary_value {
        Ok(value)
    } else {
        let expected_len = length.or(Some(collected.len() as u64));
        let bytes = Bytes::from(collected);
        let stream: ImageBodyStream<HedgeStreamError<E>> =
            Box::pin(futures_util::stream::once(async move { Ok(bytes) }));
        match (coord.store)(stream, expected_len).await {
            Ok(value) => Ok(value),
            Err(ImageStoreError::Store(err)) => Err(HedgedFetchError::Store(err)),
            Err(ImageStoreError::Stream(HedgeStreamError::Backend(err))) => {
                Err(HedgedFetchError::Backend(err))
            }
            Err(ImageStoreError::Stream(_)) => Err(HedgedFetchError::Cancelled),
        }
    };

    // Release hedge budget BEFORE publishing final outcome so callers observe
    // `budget.in_use() == 0` immediately upon `run().await` returning.
    drop(permit);

    match store_result {
        Ok(value) => {
            let winner = if primary_won_store {
                HedgeWinner::Primary
            } else {
                HedgeWinner::Hedge
            };
            let diagnostics = {
                let state = coord.state.lock().unwrap();
                coord.build_diagnostics(&state, winner)
            };
            coord.complete_result(Ok(HedgedFetchOutcome { value, diagnostics }));
        }
        Err(err) => {
            coord.complete_result(Err(err));
        }
    }
}

/// Forwarding stream that cancels/drops the underlying source stream as soon as
/// `cancel` fires, reporting chunk byte counts via `on_chunk`.
struct EndableBodyStream<E> {
    source: Option<ImageBodyStream<E>>,
    flight_cancel: CancellationToken,
    cancel_fut: Pin<Box<WaitForCancellationFutureOwned>>,
    on_chunk: Arc<dyn Fn(u64) + Send + Sync>,
    ended: bool,
}

impl<E> EndableBodyStream<E> {
    fn new(
        source: ImageBodyStream<E>,
        cancel: CancellationToken,
        flight_cancel: CancellationToken,
        on_chunk: Arc<dyn Fn(u64) + Send + Sync>,
    ) -> Self {
        Self {
            source: Some(source),
            flight_cancel,
            cancel_fut: Box::pin(cancel.cancelled_owned()),
            on_chunk,
            ended: false,
        }
    }
}

impl<E> Stream for EndableBodyStream<E> {
    type Item = Result<Bytes, HedgeStreamError<E>>;

    fn poll_next(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<Option<Self::Item>> {
        if self.ended {
            return Poll::Ready(None);
        }

        if self.cancel_fut.as_mut().poll(cx).is_ready() {
            self.ended = true;
            self.source = None;
            let err = if self.flight_cancel.is_cancelled() {
                HedgeStreamError::Cancelled
            } else {
                HedgeStreamError::Superseded
            };
            return Poll::Ready(Some(Err(err)));
        }

        let Some(source) = self.source.as_mut() else {
            self.ended = true;
            return Poll::Ready(None);
        };

        match source.as_mut().poll_next(cx) {
            Poll::Ready(Some(Ok(chunk))) => {
                if !chunk.is_empty() {
                    (self.on_chunk)(chunk.len() as u64);
                }
                Poll::Ready(Some(Ok(chunk)))
            }
            Poll::Ready(Some(Err(err))) => {
                self.ended = true;
                self.source = None;
                Poll::Ready(Some(Err(HedgeStreamError::Backend(err))))
            }
            Poll::Ready(None) => {
                self.ended = true;
                self.source = None;
                Poll::Ready(None)
            }
            Poll::Pending => Poll::Pending,
        }
    }
}
