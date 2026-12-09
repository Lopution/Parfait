//! Two-lane image fetch scheduler with permit gating, URL coalescing, priority
//! promotion, cancel-grace retention, and stall/original abort (`IMG-06`, `IMG-07`).

use std::collections::{HashMap, VecDeque};
use std::error::Error;
use std::fmt;
use std::future::Future;
use std::pin::Pin;
use std::sync::{Arc, Mutex};
use std::task::{Context, Poll};
use std::time::Duration;

use tokio::sync::oneshot;
use tokio::task::JoinHandle;
use tokio_util::sync::CancellationToken;

/// Boxed `Send` future used for scheduler/backend trait and closure seams.
pub type BoxFuture<'a, T> = Pin<Box<dyn Future<Output = T> + Send + 'a>>;

/// Callback executed once an image fetch holds a lane permit.
pub type FetchExecuteFn<T, E> =
    Arc<dyn Fn(String, ImageFlight) -> BoxFuture<'static, Result<T, E>> + Send + Sync>;

/// Predicate deciding whether a streaming transfer aborts when its last
/// interest leaves (e.g., `/img-original/` full-size originals, `IMG-06`).
pub type AbortableFn = Arc<dyn Fn(&str) -> bool + Send + Sync>;

/// Error completing a queued image fetch whose turn came after all callers left
/// (or a caller that cancelled its own interest).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ImageFetchDropped {
    pub url: String,
}

impl ImageFetchDropped {
    pub fn new(url: impl Into<String>) -> Self {
        Self { url: url.into() }
    }
}

impl fmt::Display for ImageFetchDropped {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "ImageFetchDropped: {}", self.url)
    }
}

impl Error for ImageFetchDropped {}

/// Outcome error for one submitted request on [`ImageFetchScheduler`].
#[derive(Debug)]
pub enum ImageFetchError<E> {
    /// Request was cancelled by the caller or dropped from the queue before streaming.
    Dropped { url: String },
    /// Scheduler was shut down/disposed before this request completed.
    Disposed,
    /// The underlying admitted transfer failed.
    Failed(Arc<E>),
}

impl<E> Clone for ImageFetchError<E> {
    fn clone(&self) -> Self {
        match self {
            Self::Dropped { url } => Self::Dropped { url: url.clone() },
            Self::Disposed => Self::Disposed,
            Self::Failed(err) => Self::Failed(Arc::clone(err)),
        }
    }
}

impl<E: fmt::Display> fmt::Display for ImageFetchError<E> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Dropped { url } => write!(f, "ImageFetchDropped: {url}"),
            Self::Disposed => f.write_str("image fetch scheduler disposed"),
            Self::Failed(err) => fmt::Display::fmt(err, f),
        }
    }
}

impl<E: Error + Send + Sync + 'static> Error for ImageFetchError<E> {
    fn source(&self) -> Option<&(dyn Error + 'static)> {
        match self {
            Self::Failed(err) => Some(err.as_ref()),
            Self::Dropped { .. } | Self::Disposed => None,
        }
    }
}

/// Priority lane an image fetch is submitted on (`IMG-07`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ImageFetchPriority {
    /// Visible on screen or explicitly user-requested.
    Foreground,
    /// Speculative warm-up / prefetch.
    Background,
}

/// Which lane gate owns an admitted permit.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LaneKind {
    Foreground,
    Background,
}

/// One pending admission on a [`LanePermitGate`].
///
/// The waiter resolves with the owning [`LaneKind`] so a promoted waiter
/// releases its permit back to the foreground gate rather than the background
/// gate it originally queued on.
pub struct LaneWaiter {
    url: String,
    tx: oneshot::Sender<Result<LaneKind, ImageFetchDropped>>,
}

impl LaneWaiter {
    /// Creates a waiter paired with its permit receiver.
    pub fn new(
        url: impl Into<String>,
    ) -> (Self, oneshot::Receiver<Result<LaneKind, ImageFetchDropped>>) {
        let (tx, rx) = oneshot::channel();
        (
            Self {
                url: url.into(),
                tx,
            },
            rx,
        )
    }

    /// URL associated with this waiter.
    pub fn url(&self) -> &str {
        &self.url
    }
}

/// Bounded FIFO permit gate for a single image-fetch lane (`IMG-07`).
///
/// Permits are held for the entire body transfer. Releasing a permit admits the
/// next queued waiter whose `wants` predicate still holds; unwanted waiters are
/// completed with [`ImageFetchDropped`] without touching the network.
pub struct LanePermitGate {
    lane: LaneKind,
    slots: usize,
    in_flight: usize,
    waiters: VecDeque<LaneWaiter>,
}

impl LanePermitGate {
    pub fn new(lane: LaneKind, slots: usize) -> Self {
        Self {
            lane,
            slots,
            in_flight: 0,
            waiters: VecDeque::new(),
        }
    }

    pub fn lane(&self) -> LaneKind {
        self.lane
    }

    pub fn slots(&self) -> usize {
        self.slots
    }

    /// Permits currently held by streaming transfers.
    pub fn in_flight(&self) -> usize {
        self.in_flight
    }

    /// Waiters currently queued behind the lane's slot cap.
    pub fn queued(&self) -> usize {
        self.waiters.len()
    }

    /// Acquires a slot immediately or queues a new waiter for `url`.
    pub fn acquire(
        &mut self,
        url: impl Into<String>,
    ) -> oneshot::Receiver<Result<LaneKind, ImageFetchDropped>> {
        let (waiter, rx) = LaneWaiter::new(url);
        self.admit(waiter);
        rx
    }

    /// Grants `waiter` a slot immediately if under capacity, or appends it to
    /// this lane's FIFO wait queue.
    pub fn admit(&mut self, waiter: LaneWaiter) {
        if self.in_flight < self.slots {
            if waiter.tx.send(Ok(self.lane)).is_ok() {
                self.in_flight += 1;
            }
        } else {
            self.waiters.push_back(waiter);
        }
    }

    /// Removes and returns the first queued waiter matching `url`, if any.
    pub fn take(&mut self, url: &str) -> Option<LaneWaiter> {
        let pos = self.waiters.iter().position(|w| w.url == url)?;
        self.waiters.remove(pos)
    }

    /// Fails a removed waiter with [`ImageFetchDropped`] so its awaiting task
    /// unwinds without holding a permit.
    pub fn drop_waiter(waiter: LaneWaiter) {
        let _ = waiter.tx.send(Err(ImageFetchDropped::new(waiter.url)));
    }

    /// Releases one permit, admitting the next queued waiter unconditionally.
    pub fn release(&mut self) {
        self.release_with(|_| true);
    }

    /// Releases one permit, passing it directly to the first queued waiter for
    /// which `wants(url)` returns `true` and dropping skipped unwanted waiters.
    /// Returns the URLs of all waiters dropped during this release.
    pub fn release_with<F>(&mut self, mut wants: F) -> Vec<String>
    where
        F: FnMut(&str) -> bool,
    {
        let mut dropped = Vec::new();
        while let Some(next) = self.waiters.pop_front() {
            if wants(&next.url) {
                let url = next.url.clone();
                if next.tx.send(Ok(self.lane)).is_ok() {
                    // Slot transferred directly without dipping in_flight.
                    return dropped;
                }
                // Receiver already dropped; keep looking for a live waiter.
                dropped.push(url);
                continue;
            }
            dropped.push(next.url.clone());
            Self::drop_waiter(next);
        }
        debug_assert!(self.in_flight > 0, "LanePermitGate released without holder");
        self.in_flight = self.in_flight.saturating_sub(1);
        dropped
    }

    /// Drops every queued waiter (used on scheduler disposal).
    pub fn drain_all(&mut self) {
        while let Some(waiter) = self.waiters.pop_front() {
            Self::drop_waiter(waiter);
        }
    }
}

/// Configuration for [`ImageFetchScheduler`].
#[derive(Clone)]
pub struct SchedulerConfig {
    pub foreground_slots: usize,
    pub background_slots: usize,
    pub cancel_grace: Duration,
    pub abortable: AbortableFn,
}

impl Default for SchedulerConfig {
    fn default() -> Self {
        Self {
            foreground_slots: DEFAULT_FOREGROUND_SLOTS,
            background_slots: DEFAULT_BACKGROUND_SLOTS,
            cancel_grace: DEFAULT_CANCEL_GRACE,
            abortable: Arc::new(|_| false),
        }
    }
}

/// Default concurrent foreground image transfers (`IMG-07`).
pub const DEFAULT_FOREGROUND_SLOTS: usize = 8;

/// Default concurrent background prefetch transfers (`IMG-07`).
pub const DEFAULT_BACKGROUND_SLOTS: usize = 2;

/// Default grace window retaining a cancelled queued fetch's queue position (`IMG-06`).
pub const DEFAULT_CANCEL_GRACE: Duration = Duration::from_millis(500);

/// Future handle returned by [`ImageFetchScheduler::submit`].
///
/// Dropping this handle does *not* cancel the submitted interest; call
/// [`ImageFetchScheduler::cancel`] explicitly to release demand (matching Dart's
/// `ImageFetchScheduler.submit` / `cancel` contract).
pub struct ImageFetchHandle<T, E> {
    rx: oneshot::Receiver<Result<T, ImageFetchError<E>>>,
}

impl<T, E> Future for ImageFetchHandle<T, E> {
    type Output = Result<T, ImageFetchError<E>>;

    fn poll(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<Self::Output> {
        match Pin::new(&mut self.rx).poll(cx) {
            Poll::Ready(Ok(res)) => Poll::Ready(res),
            Poll::Ready(Err(_)) => Poll::Ready(Err(ImageFetchError::Disposed)),
            Poll::Pending => Poll::Pending,
        }
    }
}

/// Two-lane image fetch scheduler with URL coalescing, lane promotion, cancel
/// grace, and cooperative cancellation (`IMG-06`, `IMG-07`).
pub struct ImageFetchScheduler<T, E> {
    inner: Arc<SchedulerInner<T, E>>,
}

impl<T, E> Clone for ImageFetchScheduler<T, E> {
    fn clone(&self) -> Self {
        Self {
            inner: Arc::clone(&self.inner),
        }
    }
}

struct SchedulerInner<T, E> {
    execute: FetchExecuteFn<T, E>,
    abortable: AbortableFn,
    cancel_grace: Duration,
    state: Mutex<SchedulerState<T, E>>,
}

struct SchedulerState<T, E> {
    foreground: LanePermitGate,
    background: LanePermitGate,
    fetches: HashMap<String, FetchEntry<T, E>>,
    interests: HashMap<u64, (String, u64)>,
    live_tokens: HashMap<u64, CancellationToken>,
    next_flight_id: u64,
    disposed: bool,
}

type InterestSender<T, E> = oneshot::Sender<Result<T, ImageFetchError<E>>>;

struct Interest<T, E> {
    tx: InterestSender<T, E>,
    priority: ImageFetchPriority,
}

type OnSeenSlot = Arc<Mutex<Option<Arc<dyn Fn() + Send + Sync>>>>;

struct FetchEntry<T, E> {
    url: String,
    flight_id: u64,
    interests: HashMap<u64, Interest<T, E>>,
    drop_timer: Option<JoinHandle<()>>,
    streaming: bool,
    foreground: bool,
    stalled: bool,
    cancel_token: CancellationToken,
    on_seen: OnSeenSlot,
}

impl<T, E> ImageFetchScheduler<T, E>
where
    T: Clone + Send + Sync + 'static,
    E: Send + Sync + 'static,
{
    /// Creates a scheduler with default lane caps (`8` foreground, `2`
    /// background, `500 ms` cancel grace).
    pub fn new(execute: FetchExecuteFn<T, E>) -> Self {
        Self::with_config(SchedulerConfig::default(), execute)
    }

    /// Creates a scheduler with custom lane caps, grace window, and `abortable` predicate.
    pub fn with_config(config: SchedulerConfig, execute: FetchExecuteFn<T, E>) -> Self {
        Self {
            inner: Arc::new(SchedulerInner {
                execute,
                abortable: config.abortable,
                cancel_grace: config.cancel_grace,
                state: Mutex::new(SchedulerState {
                    foreground: LanePermitGate::new(LaneKind::Foreground, config.foreground_slots),
                    background: LanePermitGate::new(LaneKind::Background, config.background_slots),
                    fetches: HashMap::new(),
                    interests: HashMap::new(),
                    live_tokens: HashMap::new(),
                    next_flight_id: 1,
                    disposed: false,
                }),
            }),
        }
    }

    /// Streaming transfers currently holding permits across both lanes.
    pub fn in_flight(&self) -> usize {
        let state = self.inner.state.lock().unwrap();
        state.foreground.in_flight() + state.background.in_flight()
    }

    /// Requests queued behind both lane limits.
    pub fn queued(&self) -> usize {
        let state = self.inner.state.lock().unwrap();
        state.foreground.queued() + state.background.queued()
    }

    /// Visible requests waiting for a foreground permit.
    pub fn foreground_queued(&self) -> usize {
        self.inner.state.lock().unwrap().foreground.queued()
    }

    /// Streaming transfers currently holding foreground permits.
    pub fn foreground_in_flight(&self) -> usize {
        self.inner.state.lock().unwrap().foreground.in_flight()
    }

    /// Streaming transfers currently holding background permits.
    pub fn background_in_flight(&self) -> usize {
        self.inner.state.lock().unwrap().background.in_flight()
    }

    /// Requests queued behind the background lane limit.
    pub fn background_queued(&self) -> usize {
        self.inner.state.lock().unwrap().background.queued()
    }

    /// Submits `request_id` for `url` on `priority`.
    ///
    /// Registration, coalescing, promotion, and lane admission happen
    /// synchronously before returning the [`ImageFetchHandle`] future.
    pub fn submit(
        &self,
        request_id: u64,
        url: impl Into<String>,
        priority: ImageFetchPriority,
    ) -> ImageFetchHandle<T, E> {
        let url = url.into();
        let (tx, rx) = oneshot::channel();
        let mut on_seen_to_fire: Option<OnSeenSlot> = None;

        {
            let mut state = self.inner.state.lock().unwrap();
            if state.disposed {
                let _ = tx.send(Err(ImageFetchError::Disposed));
                return ImageFetchHandle { rx };
            }

            if state.fetches.contains_key(&url) {
                let mut should_promote = false;
                let flight_id;
                {
                    let fetch = state.fetches.get_mut(&url).expect("checked present");
                    if let Some(timer) = fetch.drop_timer.take() {
                        timer.abort();
                    }
                    flight_id = fetch.flight_id;
                    fetch
                        .interests
                        .insert(request_id, Interest { tx, priority });
                    if priority == ImageFetchPriority::Foreground {
                        if !fetch.streaming && !fetch.foreground {
                            should_promote = true;
                        }
                        on_seen_to_fire = Some(Arc::clone(&fetch.on_seen));
                    }
                }
                state.interests.insert(request_id, (url.clone(), flight_id));
                if should_promote {
                    promote_locked(&mut state, &url);
                }
            } else {
                let flight_id = state.next_flight_id;
                state.next_flight_id += 1;
                let foreground = priority == ImageFetchPriority::Foreground;
                let cancel_token = CancellationToken::new();
                let on_seen: OnSeenSlot = Arc::new(Mutex::new(None));
                let permit_rx = if foreground {
                    state.foreground.acquire(url.clone())
                } else {
                    state.background.acquire(url.clone())
                };

                let mut interests = HashMap::new();
                interests.insert(request_id, Interest { tx, priority });

                state.fetches.insert(
                    url.clone(),
                    FetchEntry {
                        url: url.clone(),
                        flight_id,
                        interests,
                        drop_timer: None,
                        streaming: false,
                        foreground,
                        stalled: false,
                        cancel_token: cancel_token.clone(),
                        on_seen: Arc::clone(&on_seen),
                    },
                );
                state.interests.insert(request_id, (url.clone(), flight_id));
                state.live_tokens.insert(flight_id, cancel_token.clone());

                let inner = Arc::clone(&self.inner);
                tokio::spawn(run_fetch(
                    inner,
                    url,
                    flight_id,
                    cancel_token,
                    on_seen,
                    permit_rx,
                ));
            }
        }

        if let Some(slot) = on_seen_to_fire {
            let cb = slot.lock().unwrap().clone();
            if let Some(cb) = cb {
                cb();
            }
        }

        ImageFetchHandle { rx }
    }

    /// Drops `request_id`'s interest immediately (completing its handle with
    /// [`ImageFetchError::Dropped`]).
    ///
    /// A queued fetch with zero remaining interests arms the cancel-grace timer;
    /// a streaming fetch runs to completion unless it is `abortable` or stalled.
    pub fn cancel(&self, request_id: u64) {
        let mut dropped_sender: Option<(InterestSender<T, E>, String)> = None;
        let mut token_to_cancel: Option<CancellationToken> = None;

        {
            let mut state = self.inner.state.lock().unwrap();
            let Some((url, flight_id)) = state.interests.remove(&request_id) else {
                return;
            };

            let mut stop_now = false;
            let mut arm_grace = false;
            if let Some(fetch) = state.fetches.get_mut(&url) {
                if fetch.flight_id == flight_id {
                    if let Some(interest) = fetch.interests.remove(&request_id) {
                        dropped_sender = Some((interest.tx, fetch.url.clone()));
                    }
                    if fetch.interests.is_empty() {
                        if !fetch.streaming {
                            arm_grace = fetch.drop_timer.is_none();
                        } else if (self.inner.abortable)(&fetch.url) || fetch.stalled {
                            stop_now = true;
                        }
                    }
                }
            }

            if stop_now {
                token_to_cancel = stop_locked(&mut state, &url, flight_id);
            } else if arm_grace {
                if let Ok(rt) = tokio::runtime::Handle::try_current() {
                    let inner = Arc::clone(&self.inner);
                    let deadline = tokio::time::Instant::now() + self.inner.cancel_grace;
                    let url_for_timer = url.clone();
                    let handle = rt.spawn(async move {
                        tokio::time::sleep_until(deadline).await;
                        drop_queued_if_unwanted(&inner, &url_for_timer, flight_id);
                    });
                    if let Some(fetch) = state.fetches.get_mut(&url) {
                        if fetch.flight_id == flight_id {
                            fetch.drop_timer = Some(handle);
                        } else {
                            handle.abort();
                        }
                    } else {
                        handle.abort();
                    }
                } else {
                    token_to_cancel = stop_locked(&mut state, &url, flight_id);
                }
            }
        }

        if let Some((tx, url)) = dropped_sender {
            let _ = tx.send(Err(ImageFetchError::Dropped { url }));
        }
        if let Some(token) = token_to_cancel {
            token.cancel();
        }
    }

    /// Promotes a queued background fetch for `url` onto the foreground lane.
    /// No-op if `url` is absent, already foreground, or already streaming.
    pub fn promote_url(&self, url: &str) {
        let mut state = self.inner.state.lock().unwrap();
        promote_locked(&mut state, url);
    }

    /// Cleanly shuts down the scheduler: cancels all active flights, drops all
    /// queued waiters, and fails pending and future submissions with
    /// [`ImageFetchError::Disposed`].
    pub fn dispose(&self) {
        let (senders, tokens) = {
            let mut state = self.inner.state.lock().unwrap_or_else(|e| e.into_inner());
            if state.disposed {
                return;
            }
            state.disposed = true;
            state.foreground.drain_all();
            state.background.drain_all();
            state.interests.clear();

            let mut senders = Vec::new();
            for (_, mut fetch) in state.fetches.drain() {
                if let Some(timer) = fetch.drop_timer.take() {
                    timer.abort();
                }
                for (_, interest) in fetch.interests.drain() {
                    senders.push(interest.tx);
                }
            }
            let tokens: Vec<CancellationToken> =
                state.live_tokens.drain().map(|(_, t)| t).collect();
            (senders, tokens)
        };

        for tx in senders {
            let _ = tx.send(Err(ImageFetchError::Disposed));
        }
        for token in tokens {
            token.cancel();
        }
    }
}

fn promote_locked<T, E>(state: &mut SchedulerState<T, E>, url: &str) {
    let can_promote = state
        .fetches
        .get(url)
        .is_some_and(|fetch| !fetch.streaming && !fetch.foreground);
    if !can_promote {
        return;
    }
    let Some(waiter) = state.background.take(url) else {
        return;
    };
    if let Some(fetch) = state.fetches.get_mut(url) {
        fetch.foreground = true;
    }
    state.foreground.admit(waiter);
}

fn stop_locked<T, E>(
    state: &mut SchedulerState<T, E>,
    url: &str,
    flight_id: u64,
) -> Option<CancellationToken> {
    let matches = state
        .fetches
        .get(url)
        .is_some_and(|fetch| fetch.flight_id == flight_id);
    if !matches {
        return None;
    }
    let mut fetch = state.fetches.remove(url)?;
    if let Some(timer) = fetch.drop_timer.take() {
        timer.abort();
    }
    Some(fetch.cancel_token)
}

fn drop_queued_if_unwanted<T, E>(inner: &SchedulerInner<T, E>, url: &str, flight_id: u64) {
    let mut state = inner.state.lock().unwrap();
    let gate_is_foreground = match state.fetches.get_mut(url) {
        Some(fetch) if fetch.flight_id == flight_id => {
            fetch.drop_timer = None;
            if fetch.streaming || !fetch.interests.is_empty() {
                return;
            }
            fetch.foreground
        }
        _ => return,
    };

    let waiter = if gate_is_foreground {
        state.foreground.take(url)
    } else {
        state.background.take(url)
    };
    if let Some(waiter) = waiter {
        // Detach the FetchEntry under the same lock so an immediate re-submit
        // starts a fresh flight instead of coalescing onto the dropped waiter.
        let _ = detach_fetch_locked(&mut state, url, flight_id);
        LanePermitGate::drop_waiter(waiter);
    }
}

fn wants_locked<T, E>(fetches: &HashMap<String, FetchEntry<T, E>>, url: &str) -> bool {
    let Some(fetch) = fetches.get(url) else {
        return false;
    };
    !fetch.interests.is_empty() || fetch.streaming
}

struct PermitGuard<T, E> {
    inner: Arc<SchedulerInner<T, E>>,
    url: String,
    flight_id: u64,
    lane: Option<LaneKind>,
}

impl<T, E> PermitGuard<T, E> {
    fn disarm(&mut self) {
        self.lane = None;
    }
}

impl<T, E> Drop for PermitGuard<T, E> {
    fn drop(&mut self) {
        let Some(lane) = self.lane.take() else {
            return;
        };
        let senders = {
            let mut state = self.inner.state.lock().unwrap_or_else(|e| e.into_inner());
            let senders = detach_fetch_locked(&mut state, &self.url, self.flight_id);
            release_lane_locked(&mut state, lane);
            senders
        };
        for tx in senders {
            let _ = tx.send(Err(ImageFetchError::Disposed));
        }
    }
}

fn detach_fetch_locked<T, E>(
    state: &mut SchedulerState<T, E>,
    url: &str,
    flight_id: u64,
) -> Vec<oneshot::Sender<Result<T, ImageFetchError<E>>>> {
    state.live_tokens.remove(&flight_id);
    let matches = state
        .fetches
        .get(url)
        .is_some_and(|fetch| fetch.flight_id == flight_id);
    if !matches {
        return Vec::new();
    }
    let Some(mut fetch) = state.fetches.remove(url) else {
        return Vec::new();
    };
    if let Some(timer) = fetch.drop_timer.take() {
        timer.abort();
    }
    let mut senders = Vec::with_capacity(fetch.interests.len());
    for (req_id, interest) in fetch.interests.drain() {
        state.interests.remove(&req_id);
        senders.push(interest.tx);
    }
    senders
}

fn release_lane_locked<T, E>(state: &mut SchedulerState<T, E>, lane: LaneKind) {
    let SchedulerState {
        foreground,
        background,
        fetches,
        live_tokens,
        ..
    } = state;
    let dropped_urls = match lane {
        LaneKind::Foreground => foreground.release_with(|u| wants_locked(fetches, u)),
        LaneKind::Background => background.release_with(|u| wants_locked(fetches, u)),
    };
    // Detach dropped unwanted entries under the same lock so an immediate
    // re-submit for the same URL cannot coalesce onto a zombie FetchEntry.
    for dropped_url in dropped_urls {
        let is_unwanted_queued = fetches
            .get(&dropped_url)
            .is_some_and(|f| !f.streaming && f.interests.is_empty());
        if is_unwanted_queued {
            if let Some(mut fetch) = fetches.remove(&dropped_url) {
                if let Some(timer) = fetch.drop_timer.take() {
                    timer.abort();
                }
                live_tokens.remove(&fetch.flight_id);
            }
        }
    }
}

async fn run_fetch<T, E>(
    inner: Arc<SchedulerInner<T, E>>,
    url: String,
    flight_id: u64,
    cancel_token: CancellationToken,
    on_seen: OnSeenSlot,
    permit_rx: oneshot::Receiver<Result<LaneKind, ImageFetchDropped>>,
) where
    T: Clone + Send + Sync + 'static,
    E: Send + Sync + 'static,
{
    let lane = match permit_rx.await {
        Ok(Ok(lane)) => lane,
        Ok(Err(_dropped)) => {
            let senders = {
                let mut state = inner.state.lock().unwrap();
                detach_fetch_locked(&mut state, &url, flight_id)
            };
            for tx in senders {
                let _ = tx.send(Err(ImageFetchError::Dropped { url: url.clone() }));
            }
            return;
        }
        Err(_) => {
            let senders = {
                let mut state = inner.state.lock().unwrap();
                detach_fetch_locked(&mut state, &url, flight_id)
            };
            for tx in senders {
                let _ = tx.send(Err(ImageFetchError::Disposed));
            }
            return;
        }
    };

    let mut guard = PermitGuard {
        inner: Arc::clone(&inner),
        url: url.clone(),
        flight_id,
        lane: Some(lane),
    };

    // Transition fetch to streaming under lock; handle disposal or immediate
    // abortable/stalled cancellation before invoking `execute`.
    let should_skip_execute = {
        let mut state = inner.state.lock().unwrap();
        if state.disposed {
            true
        } else if let Some(fetch) = state.fetches.get_mut(&url) {
            if fetch.flight_id == flight_id {
                fetch.streaming = true;
                if let Some(timer) = fetch.drop_timer.take() {
                    timer.abort();
                }
                if fetch.interests.is_empty() && ((inner.abortable)(&url) || fetch.stalled) {
                    if let Some(token) = stop_locked(&mut state, &url, flight_id) {
                        token.cancel();
                    }
                    true
                } else {
                    false
                }
            } else {
                true
            }
        } else {
            true
        }
    };

    if should_skip_execute {
        guard.disarm();
        let senders = {
            let mut state = inner.state.lock().unwrap();
            let senders = detach_fetch_locked(&mut state, &url, flight_id);
            release_lane_locked(&mut state, lane);
            senders
        };
        for tx in senders {
            let _ = tx.send(Err(ImageFetchError::Disposed));
        }
        return;
    }

    let seen_inner = Arc::clone(&inner);
    let seen_url = url.clone();
    let stalled_inner = Arc::clone(&inner);
    let stalled_url = url.clone();

    let flight = ImageFlight {
        inner: Arc::new(ImageFlightInner {
            background: lane == LaneKind::Background,
            cancel_token,
            on_seen,
            seen_fn: Arc::new(move || {
                let state = seen_inner.state.lock().unwrap();
                state
                    .fetches
                    .get(&seen_url)
                    .filter(|f| f.flight_id == flight_id)
                    .is_some_and(|f| {
                        f.interests
                            .values()
                            .any(|i| i.priority == ImageFetchPriority::Foreground)
                    })
            }),
            stalled_fn: Arc::new(move |stalled| {
                let token_to_cancel = {
                    let mut state = stalled_inner.state.lock().unwrap();
                    let stop_now = match state.fetches.get_mut(&stalled_url) {
                        Some(fetch) if fetch.flight_id == flight_id => {
                            fetch.stalled = stalled;
                            stalled && fetch.interests.is_empty()
                        }
                        _ => false,
                    };
                    if stop_now {
                        stop_locked(&mut state, &stalled_url, flight_id)
                    } else {
                        None
                    }
                };
                if let Some(token) = token_to_cancel {
                    token.cancel();
                }
            }),
        }),
    };

    let outcome = (inner.execute)(url.clone(), flight).await;

    guard.disarm();
    let senders = {
        let mut state = inner.state.lock().unwrap();
        let senders = detach_fetch_locked(&mut state, &url, flight_id);
        release_lane_locked(&mut state, lane);
        senders
    };

    match outcome {
        Ok(value) => {
            for tx in senders {
                let _ = tx.send(Ok(value.clone()));
            }
        }
        Err(err) => {
            let shared = Arc::new(err);
            for tx in senders {
                let _ = tx.send(Err(ImageFetchError::Failed(Arc::clone(&shared))));
            }
        }
    }
}

/// An admitted fetch's view of its live flight on [`ImageFetchScheduler`].
///
/// Exposes lane identity, live foreground demand (`seen`), stall reporting
/// (`set_stalled`), foreground-join notification (`set_on_seen`), and
/// cooperative cancellation (`cancel_token`).
#[derive(Clone)]
pub struct ImageFlight {
    inner: Arc<ImageFlightInner>,
}

struct ImageFlightInner {
    background: bool,
    cancel_token: CancellationToken,
    on_seen: OnSeenSlot,
    seen_fn: Arc<dyn Fn() -> bool + Send + Sync>,
    stalled_fn: Arc<dyn Fn(bool) + Send + Sync>,
}

impl ImageFlight {
    /// Creates a standalone flight handle (useful for unit tests or direct
    /// [`crate::image_pipeline::HedgedImageFetch`] invocations without a scheduler).
    pub fn standalone(background: bool, seen: bool) -> Self {
        let cancel_token = CancellationToken::new();
        Self {
            inner: Arc::new(ImageFlightInner {
                background,
                cancel_token,
                on_seen: Arc::new(Mutex::new(None)),
                seen_fn: Arc::new(move || seen),
                stalled_fn: Arc::new(|_| {}),
            }),
        }
    }

    /// Whether this flight was admitted on the background lane (prefetch).
    pub fn background(&self) -> bool {
        self.inner.background
    }

    /// Whether at least one foreground request currently waits on this flight.
    pub fn seen(&self) -> bool {
        (self.inner.seen_fn)()
    }

    /// Registers or clears the callback fired whenever a foreground request
    /// joins this streaming flight.
    pub fn set_on_seen(&self, callback: Option<Arc<dyn Fn() + Send + Sync>>) {
        *self.inner.on_seen.lock().unwrap_or_else(|e| e.into_inner()) = callback;
    }

    /// Reports whether the transfer is currently stalled (`IMG-16`).
    ///
    /// A stalled flight with zero remaining interests stops immediately.
    pub fn set_stalled(&self, stalled: bool) {
        (self.inner.stalled_fn)(stalled);
    }

    /// Whether the flight has been cancelled because nobody wants it (or
    /// because the scheduler was disposed).
    pub fn is_cancelled(&self) -> bool {
        self.inner.cancel_token.is_cancelled()
    }

    /// Cooperative cancellation token for this flight.
    pub fn cancel_token(&self) -> &CancellationToken {
        &self.inner.cancel_token
    }

    /// Future resolving when the flight is cancelled.
    pub async fn cancelled(&self) {
        self.inner.cancel_token.cancelled().await;
    }
}
