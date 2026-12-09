//! Per-account single-flight token refresh gate (`NET-08`).
//!
//! Concurrent callers for the same account share one refresh attempt; different
//! accounts refresh independently. A caller whose token was already updated by
//! a concurrent refresh gets [`RefreshOutcome::AlreadyRefreshed`] with zero
//! network work, and cancelling one waiter never cancels the shared refresh
//! for other waiters.

use std::collections::HashMap;
use std::fmt;
use std::future::Future;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use tokio::sync::watch;
use tokio_util::sync::CancellationToken;

/// Reason a shared refresh attempt failed (`NET-13` redacted).
#[derive(Clone, PartialEq, Eq)]
pub enum RefreshFailure {
    /// Credential itself was rejected or account removed — mark re-auth required.
    Terminal(String),
    /// Transient transport/server/rate-limit failure — keep account signed in.
    Transient {
        status_code: Option<u16>,
        message: String,
    },
}

impl fmt::Debug for RefreshFailure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Terminal(msg) => f.debug_tuple("Terminal").field(msg).finish(),
            Self::Transient {
                status_code,
                message,
            } => f
                .debug_struct("Transient")
                .field("status_code", status_code)
                .field("message", message)
                .finish(),
        }
    }
}

impl fmt::Display for RefreshFailure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Terminal(msg) => f.write_str(msg),
            Self::Transient {
                status_code: Some(code),
                message,
            } => write!(f, "transient refresh error (HTTP {code}): {message}"),
            Self::Transient {
                status_code: None,
                message,
            } => write!(f, "transient refresh error: {message}"),
        }
    }
}

/// Outcome of a single-flight token refresh.
/// `Debug` redacts tokens (`NET-13`).
#[derive(Clone, PartialEq, Eq)]
pub enum RefreshOutcome {
    /// The account's token was refreshed; carries the new access token.
    Refreshed(String),
    /// Another caller already refreshed the token; retry with the current token.
    AlreadyRefreshed(String),
    /// Refresh failed.
    Failed(RefreshFailure),
}

impl fmt::Debug for RefreshOutcome {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Refreshed(_) => f.write_str("Refreshed(<redacted>)"),
            Self::AlreadyRefreshed(_) => f.write_str("AlreadyRefreshed(<redacted>)"),
            Self::Failed(err) => f.debug_tuple("Failed").field(err).finish(),
        }
    }
}

/// Returned when a caller's cancellation token fires while awaiting a shared refresh.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RefreshCancelled;

impl fmt::Display for RefreshCancelled {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("token refresh wait cancelled")
    }
}

impl std::error::Error for RefreshCancelled {}

struct InFlightEntry {
    flight_id: u64,
    rx: watch::Receiver<Option<RefreshOutcome>>,
}

/// Coordinates per-account single-flight token refreshes.
#[derive(Default)]
pub struct TokenRefreshGate {
    in_flight: Arc<Mutex<HashMap<String, InFlightEntry>>>,
    next_flight_id: AtomicU64,
}

impl fmt::Debug for TokenRefreshGate {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let count = self
            .in_flight
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .len();
        f.debug_struct("TokenRefreshGate")
            .field("active_accounts", &count)
            .finish()
    }
}

impl TokenRefreshGate {
    pub fn new() -> Self {
        Self::default()
    }

    /// Whether any account currently has an in-flight refresh.
    pub fn is_refreshing(&self) -> bool {
        !self
            .in_flight
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .is_empty()
    }

    /// Resolves the refresh outcome for `account_id`.
    ///
    /// - If `current_token` differs from `stale_token`, returns
    ///   [`RefreshOutcome::AlreadyRefreshed`] immediately without running `perform`.
    /// - Otherwise joins an existing in-flight refresh for `account_id`, or
    ///   starts a new single-flight task running `perform`.
    /// - Cancelling `cancel` ends only this caller's wait (`Err(RefreshCancelled)`),
    ///   never aborting the shared refresh for other callers.
    pub async fn refresh<F, Fut>(
        &self,
        account_id: &str,
        stale_token: &str,
        current_token: Option<&str>,
        cancel: Option<CancellationToken>,
        perform: F,
    ) -> Result<RefreshOutcome, RefreshCancelled>
    where
        F: FnOnce() -> Fut + Send + 'static,
        Fut: Future<Output = RefreshOutcome> + Send + 'static,
    {
        if cancel.as_ref().is_some_and(CancellationToken::is_cancelled) {
            return Err(RefreshCancelled);
        }
        if let Some(current) = current_token {
            if current != stale_token {
                return Ok(RefreshOutcome::AlreadyRefreshed(current.to_owned()));
            }
        }

        let mut rx = {
            let mut map = self.in_flight.lock().unwrap_or_else(|e| e.into_inner());
            if let Some(existing) = map.get(account_id) {
                existing.rx.clone()
            } else {
                let flight_id = self.next_flight_id.fetch_add(1, Ordering::Relaxed) + 1;
                let (tx, rx) = watch::channel(None);
                map.insert(
                    account_id.to_owned(),
                    InFlightEntry {
                        flight_id,
                        rx: rx.clone(),
                    },
                );
                let map_ref = Arc::clone(&self.in_flight);
                let acct = account_id.to_owned();
                tokio::spawn(async move {
                    let outcome = perform().await;
                    {
                        let mut guard = map_ref.lock().unwrap_or_else(|e| e.into_inner());
                        if guard.get(&acct).is_some_and(|e| e.flight_id == flight_id) {
                            guard.remove(&acct);
                        }
                    }
                    let _ = tx.send(Some(outcome));
                });
                rx
            }
        };

        let token = cancel.unwrap_or_default();
        tokio::select! {
            biased;
            _ = token.cancelled() => Err(RefreshCancelled),
            res = rx.wait_for(|v| v.is_some()) => match res {
                Ok(guard) => Ok(guard.clone().unwrap_or_else(|| {
                    RefreshOutcome::Failed(RefreshFailure::Terminal(
                        "refresh gate closed unexpectedly".to_owned(),
                    ))
                })),
                Err(_) => Ok(RefreshOutcome::Failed(RefreshFailure::Terminal(
                    "refresh task dropped".to_owned(),
                ))),
            },
        }
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::AtomicUsize;
    use tokio::sync::Notify;

    use super::*;

    #[tokio::test]
    async fn twenty_concurrent_callers_share_one_refresh_and_isolate_cancellation() {
        let gate = Arc::new(TokenRefreshGate::new());
        let calls = Arc::new(AtomicUsize::new(0));
        let release = Arc::new(Notify::new());
        let started = Arc::new(Notify::new());

        let cancel_first = CancellationToken::new();
        let mut handles = Vec::new();
        for i in 0..20 {
            let gate = Arc::clone(&gate);
            let calls = Arc::clone(&calls);
            let release = Arc::clone(&release);
            let started = Arc::clone(&started);
            let cancel = if i == 1 {
                Some(cancel_first.clone())
            } else {
                None
            };
            handles.push(tokio::spawn(async move {
                gate.refresh(
                    "100",
                    "old-tok",
                    Some("old-tok"),
                    cancel,
                    move || async move {
                        calls.fetch_add(1, Ordering::SeqCst);
                        started.notify_one();
                        release.notified().await;
                        RefreshOutcome::Refreshed("new-tok".to_owned())
                    },
                )
                .await
            }));
        }

        started.notified().await;
        tokio::task::yield_now().await;
        assert!(gate.is_refreshing());
        cancel_first.cancel();
        tokio::task::yield_now().await;
        release.notify_one();

        let mut ok_count = 0;
        let mut cancelled_count = 0;
        for h in handles {
            match h.await.unwrap() {
                Ok(RefreshOutcome::Refreshed(tok)) => {
                    assert_eq!(tok, "new-tok");
                    ok_count += 1;
                }
                Err(RefreshCancelled) => cancelled_count += 1,
                other => panic!("unexpected outcome: {other:?}"),
            }
        }
        assert_eq!(calls.load(Ordering::SeqCst), 1);
        assert_eq!(cancelled_count, 1);
        assert_eq!(ok_count, 19);
        assert!(!gate.is_refreshing());
    }

    #[tokio::test]
    async fn already_refreshed_and_independent_accounts_and_redacted_debug() {
        let gate = Arc::new(TokenRefreshGate::new());
        let outcome = gate
            .refresh("100", "stale", Some("fresh-secret"), None, || async {
                panic!("must not call perform")
            })
            .await
            .unwrap();
        assert_eq!(
            outcome,
            RefreshOutcome::AlreadyRefreshed("fresh-secret".to_owned())
        );
        assert!(!format!("{outcome:?}").contains("fresh-secret"));

        let release = Arc::new(Notify::new());
        let r1 = Arc::clone(&release);
        let r2 = Arc::clone(&release);
        let g1 = Arc::clone(&gate);
        let g2 = Arc::clone(&gate);
        let h1 = tokio::spawn(async move {
            g1.refresh("100", "a", Some("a"), None, move || async move {
                r1.notified().await;
                RefreshOutcome::Refreshed("new-1".to_owned())
            })
            .await
        });
        let h2 = tokio::spawn(async move {
            g2.refresh("200", "b", Some("b"), None, move || async move {
                r2.notified().await;
                RefreshOutcome::Refreshed("new-2".to_owned())
            })
            .await
        });
        tokio::task::yield_now().await;
        release.notify_waiters();
        assert_eq!(
            h1.await.unwrap().unwrap(),
            RefreshOutcome::Refreshed("new-1".to_owned())
        );
        assert_eq!(
            h2.await.unwrap().unwrap(),
            RefreshOutcome::Refreshed("new-2".to_owned())
        );
    }
}
