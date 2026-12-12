//! Continued HTTP byte-range fetching (`NET-15`, `NET-16`) built on
//! `parfait-core::net::range::parse_content_range`.
//!
//! Splits cleanly into:
//! - [`ContinuedFetchTracker`]: pure deterministic state machine shared across
//!   both native Rust streaming and Dart's `ContinuedFetch` fake-time adapter.
//! - [`ContinuedFetchStream`]: full async Rust single-connection continuation
//!   stream with stall detection, `If-Range` ETag validation, overshoot checks,
//!   and immediate abort on cancellation.

use std::fmt;
use std::future::Future;
use std::pin::Pin;
use std::time::Duration;

use parfait_core::net::destination::NetworkFailureKind;
use parfait_core::net::range::{parse_content_range, ContentRange};
use tokio_util::sync::CancellationToken;

use crate::policy::idle_guard::AsyncChunkStream;
use crate::policy::state::{IMAGE_BODY_STALL, IMAGE_HEADERS_STALL};

pub const DEFAULT_MAX_CONTINUATIONS: usize = 4;

/// Configuration for [`ContinuedFetchTracker`] and [`ContinuedFetchStream`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ContinuedFetchConfig {
    pub stall_after: Duration,
    pub headers_stall: Duration,
    pub max_continuations: usize,
}

impl Default for ContinuedFetchConfig {
    fn default() -> Self {
        Self {
            stall_after: IMAGE_BODY_STALL,
            headers_stall: IMAGE_HEADERS_STALL,
            max_continuations: DEFAULT_MAX_CONTINUATIONS,
        }
    }
}

/// Terminal error returned by [`ContinuedFetchStream`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ContinuedFetchError {
    /// Continuation returned wrong range, wrong total, 200 to `If-Range`, or overshot length (`NET-15`).
    Mismatch(String),
    /// Transfer cancelled cooperatively (`NET-16`).
    Cancelled,
    /// Owning network policy was disposed mid-transfer (`NET-12`).
    Disposed,
    /// Destination resolved or matched a blocked local-network host (`NET-17`).
    LocalNetworkBlocked(String),
    /// Underlying transport/socket failure after continuations were exhausted (`NET-16`).
    Transport(NetworkFailureKind, String),
}

impl fmt::Display for ContinuedFetchError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Mismatch(msg) => write!(f, "ContinuedFetchMismatch: {msg}"),
            Self::Cancelled => f.write_str("ContinuedFetchCancelled"),
            Self::Disposed => f.write_str("ContinuedFetchDisposed"),
            Self::LocalNetworkBlocked(host) => {
                write!(f, "local network access blocked for {host}")
            }
            Self::Transport(kind, msg) => write!(f, "NetworkFailure({kind:?}): {msg}"),
        }
    }
}

impl std::error::Error for ContinuedFetchError {}

/// Decision returned by [`ContinuedFetchTracker::on_continuation_response`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ContinuationResponseDecision {
    /// Valid matching 206; attach and stream bytes.
    Accept,
    /// Route returned 200 without `If-Range` (ignored `Range`); mark `away_next` and retry elsewhere.
    RetryElsewhere(String),
    /// Terminal mismatch (`NET-15`): abort transfer without appending or retrying.
    Mismatch(String),
}

/// Next continuation step returned by [`ContinuedFetchTracker::plan_continuation`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum NextContinuationPlan {
    /// Open a new connection starting at `start_byte`, sending `if_range` if present.
    Open {
        start_byte: u64,
        if_range: Option<String>,
        elsewhere: bool,
    },
    /// Continuation budget exhausted: fail transfer.
    Exhausted,
}

/// Result of feeding a chunk length into [`ContinuedFetchTracker::on_chunk`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ChunkProgress {
    Continue,
    Mismatch(String),
}

/// Result of EOF on the active connection in [`ContinuedFetchTracker::on_eof`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EofOutcome {
    Complete,
    Truncated,
}

/// Pure deterministic state machine for `NET-15`/`NET-16` range continuations.
#[derive(Debug, Clone)]
pub struct ContinuedFetchTracker {
    config: ContinuedFetchConfig,
    from: u64,
    length: u64,
    etag: Option<String>,
    received: u64,
    current_conn_received: u64,
    continuations: usize,
    away_next: bool,
    paused: bool,
    closed: bool,
    last_activity_ms: i64,
    has_body_attached: bool,
}

impl ContinuedFetchTracker {
    /// Initializes a tracker from the first response's status, `Content-Range`, and optional `ETag`.
    pub fn from_first_response(
        status_code: u16,
        content_range: Option<&str>,
        etag: Option<String>,
        config: ContinuedFetchConfig,
        now_ms: i64,
    ) -> Result<Self, ContinuedFetchError> {
        let range = content_range.and_then(parse_content_range);
        let Some(ContentRange {
            start,
            total: Some(total),
            ..
        }) = range
        else {
            return Err(ContinuedFetchError::Mismatch("not a sized 206".to_owned()));
        };
        if status_code != 206 || total < start {
            return Err(ContinuedFetchError::Mismatch("not a sized 206".to_owned()));
        }
        Ok(Self {
            config,
            from: start,
            length: total - start,
            etag,
            received: 0,
            current_conn_received: 0,
            continuations: 0,
            away_next: false,
            paused: false,
            closed: false,
            last_activity_ms: now_ms,
            has_body_attached: false,
        })
    }

    pub fn from_byte(&self) -> u64 {
        self.from
    }

    pub fn expected_length(&self) -> u64 {
        self.length
    }

    pub fn total_bytes(&self) -> u64 {
        self.from + self.length
    }

    pub fn received(&self) -> u64 {
        self.received
    }

    pub fn continuations(&self) -> usize {
        self.continuations
    }

    pub fn is_closed(&self) -> bool {
        self.closed
    }

    pub fn etag(&self) -> Option<&str> {
        self.etag.as_deref()
    }

    pub fn mark_body_attached(&mut self, now_ms: i64) {
        self.has_body_attached = true;
        self.last_activity_ms = now_ms;
    }

    pub fn set_paused(&mut self, paused: bool, now_ms: i64) {
        self.paused = paused;
        if !paused {
            self.last_activity_ms = now_ms;
        }
    }

    pub fn close(&mut self) {
        self.closed = true;
    }

    /// Validates and accounts for one received chunk of `len` bytes.
    pub fn on_chunk(&mut self, len: u64, now_ms: i64) -> ChunkProgress {
        if self.received.saturating_add(len) > self.length {
            self.closed = true;
            return ChunkProgress::Mismatch(format!(
                "sent more than the {} bytes from {}",
                self.length, self.from
            ));
        }
        self.received += len;
        self.current_conn_received += len;
        self.last_activity_ms = now_ms;
        ChunkProgress::Continue
    }

    /// Evaluates clean EOF on the current connection.
    pub fn on_eof(&mut self) -> EofOutcome {
        if self.received == self.length {
            self.closed = true;
            EofOutcome::Complete
        } else {
            EofOutcome::Truncated
        }
    }

    /// Checks whether the active connection has exceeded its headers or body stall budget.
    pub fn is_stalled(&self, now_ms: i64) -> bool {
        if self.closed || self.paused || self.continuations >= self.config.max_continuations {
            return false;
        }
        let limit_ms = if self.has_body_attached {
            self.config.stall_after.as_millis() as i64
        } else {
            self.config.headers_stall.as_millis() as i64
        };
        now_ms.saturating_sub(self.last_activity_ms) >= limit_ms
    }

    /// Advances state to open the next continuation connection, or reports `Exhausted`.
    pub fn plan_continuation(&mut self, now_ms: i64) -> NextContinuationPlan {
        if self.closed || self.continuations >= self.config.max_continuations {
            return NextContinuationPlan::Exhausted;
        }
        let elsewhere =
            self.away_next || (self.continuations > 0 && self.current_conn_received == 0);
        self.away_next = false;
        self.continuations += 1;
        self.current_conn_received = 0;
        self.has_body_attached = false;
        self.last_activity_ms = now_ms;
        NextContinuationPlan::Open {
            start_byte: self.from + self.received,
            if_range: self.etag.clone(),
            elsewhere,
        }
    }

    /// Validates a continuation response's status and `Content-Range` (`NET-15`).
    pub fn on_continuation_response(
        &mut self,
        status_code: u16,
        content_range: Option<&str>,
    ) -> ContinuationResponseDecision {
        let start = self.from + self.received;
        if status_code == 200 && self.etag.is_none() {
            self.away_next = true;
            return ContinuationResponseDecision::RetryElsewhere(format!(
                "asked bytes={start}-, got the whole file"
            ));
        }
        let range = content_range.and_then(parse_content_range);
        let matches = status_code == 206
            && range.is_some_and(|r| r.start == start && r.total == Some(self.total_bytes()));
        if !matches {
            self.closed = true;
            return ContinuationResponseDecision::Mismatch(format!(
                "asked bytes={start}-/{}, got {status_code} {}",
                self.total_bytes(),
                content_range.unwrap_or("null")
            ));
        }
        ContinuationResponseDecision::Accept
    }
}

/// One opened ranged response consumed by [`ContinuedFetchStream`].
pub struct OpenedRangeResponse<S: AsyncChunkStream> {
    pub status_code: u16,
    pub content_range: Option<String>,
    pub etag: Option<String>,
    pub stream: S,
    pub abort_token: CancellationToken,
}

/// Boxed future yielding one opened ranged response.
pub type OpenRangeFuture<'a, S> =
    Pin<Box<dyn Future<Output = Result<OpenedRangeResponse<S>, ContinuedFetchError>> + Send + 'a>>;

/// Async opener for continuation requests (`NET-15`).
pub trait ContinuationOpener<S: AsyncChunkStream>: Send + Sync {
    fn open(
        &self,
        start_byte: u64,
        if_range: Option<String>,
        elsewhere: bool,
        cancel: CancellationToken,
    ) -> OpenRangeFuture<'_, S>;
}

/// Async single-connection range continuation stream (`NET-15`, `NET-16`).
pub struct ContinuedFetchStream<S: AsyncChunkStream, O: ContinuationOpener<S>> {
    tracker: ContinuedFetchTracker,
    opener: O,
    caller_cancel: CancellationToken,
    live_stream: Option<S>,
    live_abort: Option<CancellationToken>,
}

impl<S: AsyncChunkStream, O: ContinuationOpener<S>> ContinuedFetchStream<S, O> {
    pub fn new(
        first: OpenedRangeResponse<S>,
        opener: O,
        config: ContinuedFetchConfig,
        caller_cancel: CancellationToken,
    ) -> Result<Self, ContinuedFetchError> {
        let mut tracker = ContinuedFetchTracker::from_first_response(
            first.status_code,
            first.content_range.as_deref(),
            first.etag.clone(),
            config,
            0,
        )?;
        tracker.mark_body_attached(0);
        Ok(Self {
            tracker,
            opener,
            caller_cancel,
            live_stream: Some(first.stream),
            live_abort: Some(first.abort_token),
        })
    }

    pub fn tracker(&self) -> &ContinuedFetchTracker {
        &self.tracker
    }

    fn abort_live(&mut self) {
        if let Some(tok) = self.live_abort.take() {
            tok.cancel();
        }
        self.live_stream = None;
    }

    /// Pulls the next verified contiguous chunk, seamlessly continuing across stalls/drops.
    pub async fn next_chunk(&mut self) -> Result<Option<Vec<u8>>, ContinuedFetchError> {
        loop {
            if self.tracker.is_closed() {
                return Ok(None);
            }
            if self.caller_cancel.is_cancelled() {
                self.tracker.close();
                self.abort_live();
                return Err(ContinuedFetchError::Cancelled);
            }

            let Some(stream) = self.live_stream.as_mut() else {
                return Ok(None);
            };
            let can_continue = self.tracker.continuations() < self.tracker.config.max_continuations;
            let read_res = if can_continue {
                tokio::select! {
                    biased;
                    _ = self.caller_cancel.cancelled() => {
                        self.tracker.close();
                        self.abort_live();
                        return Err(ContinuedFetchError::Cancelled);
                    }
                    res = tokio::time::timeout(self.tracker.config.stall_after, stream.next_chunk()) => {
                        match res {
                            Ok(inner) => inner,
                            Err(_) => Err(crate::error::TransportError::Timeout("stalled".to_owned())),
                        }
                    }
                }
            } else {
                tokio::select! {
                    biased;
                    _ = self.caller_cancel.cancelled() => {
                        self.tracker.close();
                        self.abort_live();
                        return Err(ContinuedFetchError::Cancelled);
                    }
                    res = stream.next_chunk() => res,
                }
            };

            match read_res {
                Ok(Some(chunk)) => {
                    if chunk.is_empty() {
                        continue;
                    }
                    match self.tracker.on_chunk(chunk.len() as u64, 0) {
                        ChunkProgress::Continue => return Ok(Some(chunk)),
                        ChunkProgress::Mismatch(msg) => {
                            self.abort_live();
                            return Err(ContinuedFetchError::Mismatch(msg));
                        }
                    }
                }
                Ok(None) => match self.tracker.on_eof() {
                    EofOutcome::Complete => {
                        self.abort_live();
                        return Ok(None);
                    }
                    EofOutcome::Truncated => {
                        self.continue_after(ContinuedFetchError::Transport(
                            NetworkFailureKind::Reset,
                            "truncated range stream".to_owned(),
                        ))
                        .await?;
                    }
                },
                Err(crate::error::TransportError::ClientDisposed) => {
                    self.tracker.close();
                    self.abort_live();
                    return Err(ContinuedFetchError::Disposed);
                }
                Err(err) => {
                    let kind = crate::policy::state::classify_transport_error(&err);
                    self.continue_after(ContinuedFetchError::Transport(kind, err.to_string()))
                        .await?;
                }
            }
        }
    }

    async fn continue_after(
        &mut self,
        mut last_error: ContinuedFetchError,
    ) -> Result<(), ContinuedFetchError> {
        loop {
            self.abort_live();
            let NextContinuationPlan::Open {
                start_byte,
                if_range,
                elsewhere,
            } = self.tracker.plan_continuation(0)
            else {
                self.tracker.close();
                return Err(last_error);
            };

            let conn_cancel = CancellationToken::new();
            let open_res = tokio::select! {
                biased;
                _ = self.caller_cancel.cancelled() => {
                    conn_cancel.cancel();
                    self.tracker.close();
                    return Err(ContinuedFetchError::Cancelled);
                }
                res = tokio::time::timeout(
                    self.tracker.config.headers_stall,
                    self.opener.open(start_byte, if_range, elsewhere, conn_cancel.clone()),
                ) => match res {
                    Ok(inner) => inner,
                    Err(_) => {
                        conn_cancel.cancel();
                        Err(ContinuedFetchError::Transport(
                            NetworkFailureKind::Timeout,
                            "continuation headers stalled".to_owned(),
                        ))
                    }
                }
            };

            match open_res {
                Ok(resp) => match self
                    .tracker
                    .on_continuation_response(resp.status_code, resp.content_range.as_deref())
                {
                    ContinuationResponseDecision::Accept => {
                        self.tracker.mark_body_attached(0);
                        self.live_stream = Some(resp.stream);
                        self.live_abort = Some(resp.abort_token);
                        return Ok(());
                    }
                    ContinuationResponseDecision::RetryElsewhere(msg) => {
                        resp.abort_token.cancel();
                        last_error = ContinuedFetchError::Mismatch(msg);
                    }
                    ContinuationResponseDecision::Mismatch(msg) => {
                        resp.abort_token.cancel();
                        return Err(ContinuedFetchError::Mismatch(msg));
                    }
                },
                Err(ContinuedFetchError::Cancelled) => {
                    self.tracker.close();
                    return Err(ContinuedFetchError::Cancelled);
                }
                Err(ContinuedFetchError::Disposed) => {
                    self.tracker.close();
                    return Err(ContinuedFetchError::Disposed);
                }
                Err(ContinuedFetchError::LocalNetworkBlocked(host)) => {
                    self.tracker.close();
                    return Err(ContinuedFetchError::LocalNetworkBlocked(host));
                }
                Err(ContinuedFetchError::Mismatch(msg)) => {
                    self.tracker.close();
                    return Err(ContinuedFetchError::Mismatch(msg));
                }
                Err(err) => {
                    last_error = err;
                }
            }
        }
    }
}

impl<S: AsyncChunkStream, O: ContinuationOpener<S>> Drop for ContinuedFetchStream<S, O> {
    fn drop(&mut self) {
        self.tracker.close();
        self.abort_live();
    }
}

#[cfg(test)]
mod tests {
    use std::sync::{Arc, Mutex};

    use tokio::sync::mpsc;

    use super::*;
    use crate::error::TransportError;

    struct VecStream {
        rx: mpsc::UnboundedReceiver<Result<Vec<u8>, TransportError>>,
    }

    impl AsyncChunkStream for VecStream {
        fn next_chunk(
            &mut self,
        ) -> Pin<Box<dyn Future<Output = Result<Option<Vec<u8>>, TransportError>> + Send + '_>>
        {
            Box::pin(async move {
                match self.rx.recv().await {
                    Some(Ok(b)) => Ok(Some(b)),
                    Some(Err(e)) => Err(e),
                    None => Ok(None),
                }
            })
        }
    }

    #[derive(Clone)]
    struct RecordedReq {
        start: u64,
        if_range: Option<String>,
        elsewhere: bool,
    }

    struct MockOpener {
        data: Vec<u8>,
        etag: Option<String>,
        reqs: Arc<Mutex<Vec<RecordedReq>>>,
        mode: Arc<Mutex<Vec<u16>>>, // status per continuation
    }

    impl ContinuationOpener<VecStream> for MockOpener {
        fn open(
            &self,
            start_byte: u64,
            if_range: Option<String>,
            elsewhere: bool,
            cancel: CancellationToken,
        ) -> Pin<
            Box<
                dyn Future<Output = Result<OpenedRangeResponse<VecStream>, ContinuedFetchError>>
                    + Send
                    + '_,
            >,
        > {
            let status = {
                let mut m = self.mode.lock().unwrap();
                if m.is_empty() {
                    206
                } else {
                    m.remove(0)
                }
            };
            self.reqs.lock().unwrap().push(RecordedReq {
                start: start_byte,
                if_range,
                elsewhere,
            });
            let (tx, rx) = mpsc::unbounded_channel();
            let slice = self.data[start_byte as usize..].to_vec();
            let _ = tx.send(Ok(slice));
            drop(tx);
            let total = self.data.len();
            Box::pin(async move {
                Ok(OpenedRangeResponse {
                    status_code: status,
                    content_range: (status == 206)
                        .then(|| format!("bytes {start_byte}-{}/{total}", total - 1)),
                    etag: self.etag.clone(),
                    stream: VecStream { rx },
                    abort_token: cancel,
                })
            })
        }
    }

    #[tokio::test]
    async fn continued_fetch_resumes_with_if_range_and_rejects_validator_mismatch() {
        let data: Vec<u8> = (0..100u8).collect();
        let (tx, rx) = mpsc::unbounded_channel();
        tx.send(Ok(data[..40].to_vec())).unwrap();
        tx.send(Err(TransportError::Connection("reset".into())))
            .unwrap();

        let reqs = Arc::new(Mutex::new(Vec::new()));
        let opener = MockOpener {
            data: data.clone(),
            etag: Some("\"v1\"".to_owned()),
            reqs: Arc::clone(&reqs),
            mode: Arc::new(Mutex::new(vec![206])),
        };
        let first = OpenedRangeResponse {
            status_code: 206,
            content_range: Some("bytes 0-99/100".to_owned()),
            etag: Some("\"v1\"".to_owned()),
            stream: VecStream { rx },
            abort_token: CancellationToken::new(),
        };
        let mut cf = ContinuedFetchStream::new(
            first,
            opener,
            ContinuedFetchConfig::default(),
            CancellationToken::new(),
        )
        .unwrap();

        let mut got = Vec::new();
        while let Some(chunk) = cf.next_chunk().await.unwrap() {
            got.extend_from_slice(&chunk);
        }
        assert_eq!(got, data);
        {
            let recorded = reqs.lock().unwrap();
            assert_eq!(recorded.len(), 1);
            assert_eq!(recorded[0].start, 40);
            assert_eq!(recorded[0].if_range.as_deref(), Some("\"v1\""));
            assert!(!recorded[0].elsewhere);
        }

        // Now verify 200 to If-Range fails terminally with Mismatch without retry.
        let (tx2, rx2) = mpsc::unbounded_channel();
        tx2.send(Ok(data[..30].to_vec())).unwrap();
        tx2.send(Err(TransportError::Connection("reset".into())))
            .unwrap();
        let reqs2 = Arc::new(Mutex::new(Vec::new()));
        let opener2 = MockOpener {
            data: data.clone(),
            etag: Some("\"v1\"".to_owned()),
            reqs: Arc::clone(&reqs2),
            mode: Arc::new(Mutex::new(vec![200])),
        };
        let first2 = OpenedRangeResponse {
            status_code: 206,
            content_range: Some("bytes 0-99/100".to_owned()),
            etag: Some("\"v1\"".to_owned()),
            stream: VecStream { rx: rx2 },
            abort_token: CancellationToken::new(),
        };
        let mut cf2 = ContinuedFetchStream::new(
            first2,
            opener2,
            ContinuedFetchConfig::default(),
            CancellationToken::new(),
        )
        .unwrap();
        assert_eq!(cf2.next_chunk().await.unwrap().unwrap().len(), 30);
        let err = cf2.next_chunk().await.unwrap_err();
        assert!(matches!(err, ContinuedFetchError::Mismatch(_)));
        assert_eq!(reqs2.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn continued_fetch_200_without_etag_retries_elsewhere() {
        let data: Vec<u8> = (0..80u8).collect();
        let (tx, rx) = mpsc::unbounded_channel();
        tx.send(Ok(data[..20].to_vec())).unwrap();
        drop(tx); // truncated EOF

        let reqs = Arc::new(Mutex::new(Vec::new()));
        let opener = MockOpener {
            data: data.clone(),
            etag: None,
            reqs: Arc::clone(&reqs),
            mode: Arc::new(Mutex::new(vec![200, 206])),
        };
        let first = OpenedRangeResponse {
            status_code: 206,
            content_range: Some("bytes 0-79/80".to_owned()),
            etag: None,
            stream: VecStream { rx },
            abort_token: CancellationToken::new(),
        };
        let mut cf = ContinuedFetchStream::new(
            first,
            opener,
            ContinuedFetchConfig::default(),
            CancellationToken::new(),
        )
        .unwrap();

        let mut got = Vec::new();
        while let Some(chunk) = cf.next_chunk().await.unwrap() {
            got.extend_from_slice(&chunk);
        }
        assert_eq!(got, data);
        let recorded = reqs.lock().unwrap();
        assert_eq!(recorded.len(), 2);
        assert!(!recorded[0].elsewhere);
        assert!(recorded[1].elsewhere);
    }

    #[tokio::test]
    async fn continued_fetch_disposed_is_terminal_without_retrying() {
        struct DisposedOpener {
            calls: Arc<std::sync::atomic::AtomicUsize>,
        }

        impl ContinuationOpener<VecStream> for DisposedOpener {
            fn open(
                &self,
                _start_byte: u64,
                _if_range: Option<String>,
                _elsewhere: bool,
                _cancel: CancellationToken,
            ) -> OpenRangeFuture<'_, VecStream> {
                self.calls.fetch_add(1, std::sync::atomic::Ordering::AcqRel);
                Box::pin(async { Err(ContinuedFetchError::Disposed) })
            }
        }

        let (tx, rx) = mpsc::unbounded_channel();
        tx.send(Ok(vec![1, 2, 3, 4])).unwrap();
        drop(tx); // truncated EOF triggers continuation

        let calls = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let first = OpenedRangeResponse {
            status_code: 206,
            content_range: Some("bytes 0-7/8".to_owned()),
            etag: None,
            stream: VecStream { rx },
            abort_token: CancellationToken::new(),
        };
        let mut cf = ContinuedFetchStream::new(
            first,
            DisposedOpener {
                calls: Arc::clone(&calls),
            },
            ContinuedFetchConfig {
                max_continuations: 4,
                ..ContinuedFetchConfig::default()
            },
            CancellationToken::new(),
        )
        .unwrap();

        assert_eq!(cf.next_chunk().await.unwrap(), Some(vec![1, 2, 3, 4]));
        assert_eq!(cf.next_chunk().await, Err(ContinuedFetchError::Disposed));
        assert_eq!(calls.load(std::sync::atomic::Ordering::Acquire), 1);
        assert!(cf.tracker().is_closed());
    }
}
