//! Streaming response headers + per-chunk idle guard (`NET-04`, `NET-05`, `NET-18`).
//!
//! Enforces headers and per-chunk idle timeouts without setting a total request
//! timeout on streaming image/download bodies, immediately aborts the underlying
//! transport on timeout or reader cancel, and reports body outcomes (`Loaded`,
//! `Failed`, `Abandoned`) once for candidate scoring.

use std::future::Future;
use std::pin::Pin;
use std::time::{Duration, Instant};

use tokio_util::sync::CancellationToken;

use crate::client::{StreamResponseHead, StreamingResponse};
use crate::error::TransportError;
use crate::policy::state::{
    IMAGE_BODY_STALL, IMAGE_DEFAULT_HEADERS_TIMEOUT, IMAGE_DEFAULT_IDLE_TIMEOUT,
    IMAGE_HEADERS_STALL,
};

/// Guard budgets applied to streaming image/download routes (`NET-04`, `NET-05`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct IdleGuardConfig {
    pub headers_timeout: Duration,
    pub idle_timeout: Duration,
    pub headers_stall: Duration,
    pub body_stall: Duration,
}

impl Default for IdleGuardConfig {
    fn default() -> Self {
        Self {
            headers_timeout: IMAGE_DEFAULT_HEADERS_TIMEOUT,
            idle_timeout: IMAGE_DEFAULT_IDLE_TIMEOUT,
            headers_stall: IMAGE_HEADERS_STALL,
            body_stall: IMAGE_BODY_STALL,
        }
    }
}

/// Terminal verdict reported once per guarded streaming response (`NET-04`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BodyOutcome {
    Loaded {
        headers_us: i64,
        total_us: i64,
        bytes: i64,
    },
    Failed,
    Abandoned,
}

/// Callback invoked once when a guarded stream finishes, stalls, fails, or is dropped.
pub type BodyOutcomeCallback = Box<dyn FnOnce(BodyOutcome) + Send>;

/// Boxed future yielding the next decoded response chunk.
pub type ChunkFuture<'a> =
    Pin<Box<dyn Future<Output = Result<Option<Vec<u8>>, TransportError>> + Send + 'a>>;

/// Chunk source abstraction allowing [`IdleGuardedStream`] to wrap both live
/// [`StreamingResponse`] and deterministic test streams.
pub trait AsyncChunkStream: Send {
    fn next_chunk(&mut self) -> ChunkFuture<'_>;
}

impl AsyncChunkStream for StreamingResponse {
    fn next_chunk(&mut self) -> ChunkFuture<'_> {
        Box::pin(StreamingResponse::next_chunk(self))
    }
}

/// Races opening response headers against `headers_timeout` and `cancel`.
///
/// On timeout, cancels `abort_token` immediately so the underlying socket is
/// released (`NET-05`). On caller cancellation after `headers_stall`, invokes
/// `on_stalled_abort` (`NET-04`).
pub async fn guard_headers<T, Fut>(
    open: Fut,
    config: IdleGuardConfig,
    caller_cancel: &CancellationToken,
    abort_token: &CancellationToken,
    on_stalled_abort: impl FnOnce(),
) -> Result<(T, Duration), TransportError>
where
    Fut: Future<Output = Result<T, TransportError>>,
{
    let started = Instant::now();
    tokio::select! {
        biased;
        _ = caller_cancel.cancelled() => {
            abort_token.cancel();
            if started.elapsed() >= config.headers_stall {
                on_stalled_abort();
            }
            Err(TransportError::Cancel)
        }
        res = tokio::time::timeout(config.headers_timeout, open) => match res {
            Ok(Ok(val)) => Ok((val, started.elapsed())),
            Ok(Err(err)) => {
                if caller_cancel.is_cancelled() && started.elapsed() >= config.headers_stall {
                    on_stalled_abort();
                }
                Err(err)
            }
            Err(_) => {
                abort_token.cancel();
                Err(TransportError::Timeout("response headers timed out".to_owned()))
            }
        }
    }
}

/// Per-chunk idle-guarded response body (`NET-05`, `NET-18`).
pub struct IdleGuardedStream<S: AsyncChunkStream = StreamingResponse> {
    pub head: StreamResponseHead,
    source: S,
    config: IdleGuardConfig,
    caller_cancel: CancellationToken,
    abort_token: CancellationToken,
    started_at: Instant,
    headers_elapsed: Duration,
    last_activity: Instant,
    bytes: i64,
    on_end: Option<BodyOutcomeCallback>,
    closed: bool,
}

impl<S: AsyncChunkStream> IdleGuardedStream<S> {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        head: StreamResponseHead,
        source: S,
        config: IdleGuardConfig,
        caller_cancel: CancellationToken,
        abort_token: CancellationToken,
        started_at: Instant,
        headers_elapsed: Duration,
        on_end: Option<BodyOutcomeCallback>,
    ) -> Self {
        Self {
            head,
            source,
            config,
            caller_cancel,
            abort_token,
            started_at,
            headers_elapsed,
            last_activity: Instant::now(),
            bytes: 0,
            on_end,
            closed: false,
        }
    }

    /// Cancels the stream immediately without waiting on the peer (`NET-18`).
    pub fn cancel(&mut self) {
        if self.closed {
            return;
        }
        self.closed = true;
        self.abort_token.cancel();
        let outcome = if self.last_activity.elapsed() >= self.config.body_stall {
            BodyOutcome::Failed
        } else {
            BodyOutcome::Abandoned
        };
        self.finish_with(outcome);
    }

    /// Reads the next chunk while enforcing the per-chunk `idle_timeout` (`NET-05`).
    pub async fn next_chunk(&mut self) -> Result<Option<Vec<u8>>, TransportError> {
        if self.closed {
            return Ok(None);
        }
        if self.caller_cancel.is_cancelled() {
            self.cancel();
            return Err(TransportError::Cancel);
        }

        let idle_timeout = self.config.idle_timeout;
        let step = tokio::select! {
            biased;
            _ = self.caller_cancel.cancelled() => {
                self.cancel();
                return Err(TransportError::Cancel);
            }
            res = tokio::time::timeout(idle_timeout, self.source.next_chunk()) => res,
        };

        match step {
            Ok(Ok(Some(chunk))) => {
                self.last_activity = Instant::now();
                self.bytes = self.bytes.saturating_add(chunk.len() as i64);
                Ok(Some(chunk))
            }
            Ok(Ok(None)) => {
                self.closed = true;
                self.finish_with(BodyOutcome::Loaded {
                    headers_us: self.headers_elapsed.as_micros().min(i64::MAX as u128) as i64,
                    total_us: self.started_at.elapsed().as_micros().min(i64::MAX as u128) as i64,
                    bytes: self.bytes,
                });
                Ok(None)
            }
            Ok(Err(err)) => {
                self.closed = true;
                self.abort_token.cancel();
                self.finish_with(BodyOutcome::Failed);
                Err(err)
            }
            Err(_) => {
                self.closed = true;
                self.abort_token.cancel();
                self.finish_with(BodyOutcome::Failed);
                Err(TransportError::Timeout("response stream idle".to_owned()))
            }
        }
    }

    fn finish_with(&mut self, outcome: BodyOutcome) {
        if let Some(cb) = self.on_end.take() {
            cb(outcome);
        }
    }
}

impl<S: AsyncChunkStream> AsyncChunkStream for IdleGuardedStream<S> {
    fn next_chunk(&mut self) -> ChunkFuture<'_> {
        Box::pin(IdleGuardedStream::next_chunk(self))
    }
}

impl<S: AsyncChunkStream> crate::client::ChunkSource for IdleGuardedStream<S> {
    type Error = TransportError;

    fn next_raw_chunk(&mut self) -> ChunkFuture<'_> {
        Box::pin(IdleGuardedStream::next_chunk(self))
    }

    fn is_cancel_error(&self, err: &Self::Error) -> bool {
        matches!(err, TransportError::Cancel)
    }
}

impl<S: AsyncChunkStream> Drop for IdleGuardedStream<S> {
    fn drop(&mut self) {
        if !self.closed {
            self.cancel();
        }
    }
}

#[cfg(test)]
mod tests {
    use std::sync::{Arc, Mutex};

    use tokio::sync::mpsc;

    use super::*;
    use crate::client::HttpProtocolVersion;

    struct ChannelStream {
        rx: mpsc::UnboundedReceiver<Result<Vec<u8>, TransportError>>,
    }

    impl AsyncChunkStream for ChannelStream {
        fn next_chunk(
            &mut self,
        ) -> Pin<Box<dyn Future<Output = Result<Option<Vec<u8>>, TransportError>> + Send + '_>>
        {
            Box::pin(async move {
                match self.rx.recv().await {
                    Some(Ok(bytes)) => Ok(Some(bytes)),
                    Some(Err(err)) => Err(err),
                    None => Ok(None),
                }
            })
        }
    }

    fn dummy_head() -> StreamResponseHead {
        StreamResponseHead {
            status_code: 200,
            version: HttpProtocolVersion::Http11,
            headers: Vec::new(),
        }
    }

    #[tokio::test]
    async fn idle_guard_times_out_stalled_body_and_aborts_token() {
        let (tx, rx) = mpsc::unbounded_channel();
        tx.send(Ok(vec![1, 2, 3])).unwrap();
        let abort = CancellationToken::new();
        let outcome = Arc::new(Mutex::new(None));
        let outcome_ref = Arc::clone(&outcome);
        let cfg = IdleGuardConfig {
            headers_timeout: Duration::from_millis(50),
            idle_timeout: Duration::from_millis(40),
            headers_stall: Duration::from_millis(20),
            body_stall: Duration::from_millis(20),
        };
        let mut stream = IdleGuardedStream::new(
            dummy_head(),
            ChannelStream { rx },
            cfg,
            CancellationToken::new(),
            abort.clone(),
            Instant::now(),
            Duration::from_millis(5),
            Some(Box::new(move |o| *outcome_ref.lock().unwrap() = Some(o))),
        );

        assert_eq!(stream.next_chunk().await.unwrap(), Some(vec![1, 2, 3]));
        let err = stream.next_chunk().await.unwrap_err();
        assert!(matches!(err, TransportError::Timeout(_)));
        assert!(abort.is_cancelled());
        assert_eq!(*outcome.lock().unwrap(), Some(BodyOutcome::Failed));
        // Late error after cancel/timeout is dropped cleanly (NET-18).
        let _ = tx.send(Err(TransportError::Connection("late reset".into())));
        assert_eq!(stream.next_chunk().await.unwrap(), None);
    }

    #[tokio::test]
    async fn idle_guard_cancel_resolves_immediately_and_marks_abandoned_before_stall() {
        let (_tx, rx) = mpsc::unbounded_channel();
        let abort = CancellationToken::new();
        let outcome = Arc::new(Mutex::new(None));
        let outcome_ref = Arc::clone(&outcome);
        let cfg = IdleGuardConfig {
            headers_timeout: Duration::from_secs(5),
            idle_timeout: Duration::from_secs(5),
            headers_stall: Duration::from_secs(2),
            body_stall: Duration::from_secs(2),
        };
        let mut stream = IdleGuardedStream::new(
            dummy_head(),
            ChannelStream { rx },
            cfg,
            CancellationToken::new(),
            abort.clone(),
            Instant::now(),
            Duration::from_millis(1),
            Some(Box::new(move |o| *outcome_ref.lock().unwrap() = Some(o))),
        );

        stream.cancel();
        assert!(abort.is_cancelled());
        assert_eq!(*outcome.lock().unwrap(), Some(BodyOutcome::Abandoned));
        // Late error after cancel is dropped cleanly and next_chunk returns Ok(None).
        let _ = _tx.send(Err(TransportError::Connection("late error".into())));
        assert_eq!(stream.next_chunk().await.unwrap(), None);
    }

    #[tokio::test]
    async fn guard_headers_times_out_and_aborts_and_tracks_headers_stall_threshold() {
        // 1. Headers timeout aborts the underlying request token immediately.
        let abort = CancellationToken::new();
        let stalled_cb = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let stalled_ref = Arc::clone(&stalled_cb);
        let cfg = IdleGuardConfig {
            headers_timeout: Duration::from_millis(40),
            idle_timeout: Duration::from_secs(5),
            headers_stall: Duration::from_millis(20),
            body_stall: Duration::from_secs(2),
        };
        let err = guard_headers(
            std::future::pending::<Result<(), TransportError>>(),
            cfg,
            &CancellationToken::new(),
            &abort,
            move || stalled_ref.store(true, std::sync::atomic::Ordering::Release),
        )
        .await
        .unwrap_err();
        assert!(matches!(err, TransportError::Timeout(_)));
        assert!(abort.is_cancelled());

        // 2. Caller cancel BEFORE headers_stall does NOT trigger on_stalled_abort.
        let caller_fast = CancellationToken::new();
        let abort_fast = CancellationToken::new();
        let fast_flag = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let fast_ref = Arc::clone(&fast_flag);
        caller_fast.cancel();
        let err_fast = guard_headers(
            std::future::pending::<Result<(), TransportError>>(),
            IdleGuardConfig {
                headers_timeout: Duration::from_secs(5),
                idle_timeout: Duration::from_secs(5),
                headers_stall: Duration::from_millis(50),
                body_stall: Duration::from_secs(2),
            },
            &caller_fast,
            &abort_fast,
            move || fast_ref.store(true, std::sync::atomic::Ordering::Release),
        )
        .await
        .unwrap_err();
        assert_eq!(err_fast, TransportError::Cancel);
        assert!(abort_fast.is_cancelled());
        assert!(!fast_flag.load(std::sync::atomic::Ordering::Acquire));

        // 3. Caller cancel AFTER headers_stall triggers on_stalled_abort.
        let caller_slow = CancellationToken::new();
        let caller_slow_bg = caller_slow.clone();
        let abort_slow = CancellationToken::new();
        let slow_flag = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let slow_ref = Arc::clone(&slow_flag);
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(60)).await;
            caller_slow_bg.cancel();
        });
        let err_slow = guard_headers(
            std::future::pending::<Result<(), TransportError>>(),
            IdleGuardConfig {
                headers_timeout: Duration::from_secs(5),
                idle_timeout: Duration::from_secs(5),
                headers_stall: Duration::from_millis(30),
                body_stall: Duration::from_secs(2),
            },
            &caller_slow,
            &abort_slow,
            move || slow_ref.store(true, std::sync::atomic::Ordering::Release),
        )
        .await
        .unwrap_err();
        assert_eq!(err_slow, TransportError::Cancel);
        assert!(abort_slow.is_cancelled());
        assert!(slow_flag.load(std::sync::atomic::Ordering::Acquire));
    }

    #[tokio::test]
    async fn idle_guard_cancel_after_body_stall_reports_failed() {
        let (_tx, rx) = mpsc::unbounded_channel();
        let abort = CancellationToken::new();
        let outcome = Arc::new(Mutex::new(None));
        let outcome_ref = Arc::clone(&outcome);
        let cfg = IdleGuardConfig {
            headers_timeout: Duration::from_secs(5),
            idle_timeout: Duration::from_secs(5),
            headers_stall: Duration::from_secs(2),
            body_stall: Duration::from_millis(20),
        };
        let mut stream = IdleGuardedStream::new(
            dummy_head(),
            ChannelStream { rx },
            cfg,
            CancellationToken::new(),
            abort.clone(),
            Instant::now(),
            Duration::from_millis(1),
            Some(Box::new(move |o| *outcome_ref.lock().unwrap() = Some(o))),
        );
        tokio::time::sleep(Duration::from_millis(35)).await;
        stream.cancel();
        assert!(abort.is_cancelled());
        assert_eq!(*outcome.lock().unwrap(), Some(BodyOutcome::Failed));
    }
}
