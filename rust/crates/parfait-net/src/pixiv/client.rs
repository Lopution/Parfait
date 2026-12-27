//! Strict, cancellable Pixiv App API HTTP client core (`NET-09`, `NET-10`, `NET-13`).

use std::collections::HashMap;
use std::fmt;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::time::Duration;

use parfait_core::net::destination::{NetworkFailureKind, PixivDestinationPurpose};
use parfait_core::net::rate_limit::{parse_retry_after_ms, RateLimitCooldowns};
use serde_json::Value;
use tokio::sync::oneshot;
use tokio_util::sync::CancellationToken;

use crate::pixiv::{
    pixiv_api_headers, system_now_ms, PixivHttpTransport, PixivRawRequest, PixivRawResponse,
    PixivTransportError, PolicyPixivTransport, DEFAULT_LANGUAGE_TAG,
};
use crate::policy::ParfaitNetworkPolicy;

pub const DEFAULT_REQUEST_TIMEOUT: Duration = Duration::from_secs(20);

/// Classified API error (`NET-13` redacted — never carries tokens or headers).
#[derive(Clone, PartialEq, Eq)]
pub enum PixivApiError {
    Network(NetworkFailureKind, String),
    Timeout,
    Cancelled,
    DestinationNotAllowed(PixivDestinationPurpose),
    LocalNetworkBlocked(String),
    PolicyDisposed,
    Http {
        status_code: u16,
        detail: Option<String>,
    },
    Unauthorized(String),
    RateLimited {
        retry_after_ms: Option<i64>,
    },
    Parse(String),
}

impl fmt::Debug for PixivApiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Network(kind, _) => f
                .debug_tuple("Network")
                .field(kind)
                .field(&"<redacted>")
                .finish(),
            Self::Timeout => f.write_str("Timeout"),
            Self::Cancelled => f.write_str("Cancelled"),
            Self::DestinationNotAllowed(p) => {
                f.debug_tuple("DestinationNotAllowed").field(p).finish()
            }
            Self::LocalNetworkBlocked(host) => {
                f.debug_tuple("LocalNetworkBlocked").field(host).finish()
            }
            Self::PolicyDisposed => f.write_str("PolicyDisposed"),
            Self::Http {
                status_code,
                detail,
            } => f
                .debug_struct("Http")
                .field("status_code", status_code)
                .field("detail", detail)
                .finish(),
            Self::Unauthorized(msg) => f.debug_tuple("Unauthorized").field(msg).finish(),
            Self::RateLimited { retry_after_ms } => f
                .debug_struct("RateLimited")
                .field("retry_after_ms", retry_after_ms)
                .finish(),
            Self::Parse(msg) => f.debug_tuple("Parse").field(msg).finish(),
        }
    }
}

impl fmt::Display for PixivApiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Network(_, _) => f.write_str("network error"),
            Self::Timeout => f.write_str("timeout"),
            Self::Cancelled => f.write_str("cancelled"),
            Self::DestinationNotAllowed(p) => write!(f, "destination not allowed for {p:?}"),
            Self::LocalNetworkBlocked(host) => write!(f, "local network access blocked for {host}"),
            Self::PolicyDisposed => f.write_str("network policy is disposed"),
            Self::Http {
                status_code,
                detail: Some(d),
            } => write!(f, "http {status_code}: {d}"),
            Self::Http {
                status_code,
                detail: None,
            } => write!(f, "http {status_code}"),
            Self::Unauthorized(msg) => write!(f, "unauthorized: {msg}"),
            Self::RateLimited {
                retry_after_ms: Some(ms),
            } => write!(f, "rate limited, retry after {}s", ms / 1000),
            Self::RateLimited {
                retry_after_ms: None,
            } => f.write_str("rate limited"),
            Self::Parse(msg) => write!(f, "response parse error: {msg}"),
        }
    }
}

impl std::error::Error for PixivApiError {}

/// Configuration for [`PixivClientCore`].
#[derive(Debug, Clone)]
pub struct PixivHttpClientConfig {
    pub language_tag: String,
    pub request_timeout: Duration,
}

impl Default for PixivHttpClientConfig {
    fn default() -> Self {
        Self {
            language_tag: DEFAULT_LANGUAGE_TAG.to_owned(),
            request_timeout: DEFAULT_REQUEST_TIMEOUT,
        }
    }
}

#[derive(Clone, PartialEq, Eq, Hash)]
struct GetFlightKey {
    url: String,
    access_token: String,
    accept_language: String,
}

type GetFlightResult = Result<PixivRawResponse, PixivApiError>;

struct GetFlightEntry {
    flight_id: u64,
    waiters: Vec<(u64, oneshot::Sender<GetFlightResult>)>,
    flight_cancel: CancellationToken,
}

struct FlightWaiterGuard {
    flights: Arc<Mutex<HashMap<GetFlightKey, GetFlightEntry>>>,
    key: GetFlightKey,
    flight_id: u64,
    waiter_id: u64,
}

impl Drop for FlightWaiterGuard {
    fn drop(&mut self) {
        let mut guard = self.flights.lock().unwrap_or_else(|e| e.into_inner());
        let should_cancel = match guard.get_mut(&self.key) {
            Some(entry) if entry.flight_id == self.flight_id => {
                if let Some(pos) = entry
                    .waiters
                    .iter()
                    .position(|(id, _)| *id == self.waiter_id)
                {
                    entry.waiters.swap_remove(pos);
                }
                entry.waiters.is_empty()
            }
            _ => false,
        };
        if should_cancel {
            if let Some(entry) = guard.remove(&self.key) {
                entry.flight_cancel.cancel();
            }
        }
    }
}

/// Shared Pixiv App API execution core backing Dart's `PixivHttpClient` FFI
/// bridge: owns per-account 429 cooldowns (`NET-09`), GET in-flight coalescing
/// keyed by `(url, token, accept_language)` with per-waiter cancellation and
/// timeout isolation (`NET-10`), centralized `X-Client-Time`/`X-Client-Hash`
/// headers, and optional policy transport.
pub struct PixivClientCore {
    transport: Option<Arc<dyn PixivHttpTransport>>,
    language_tag: RwLock<String>,
    request_timeout: Duration,
    cooldowns: Mutex<RateLimitCooldowns>,
    get_flights: Arc<Mutex<HashMap<GetFlightKey, GetFlightEntry>>>,
    next_flight_id: AtomicU64,
    next_waiter_id: AtomicU64,
    disposed: AtomicBool,
    dispose_cancel: CancellationToken,
    clock: Arc<dyn Fn() -> i64 + Send + Sync>,
}

impl fmt::Debug for PixivClientCore {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let lang = self
            .language_tag
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .clone();
        f.debug_struct("PixivClientCore")
            .field("language_tag", &lang)
            .field("request_timeout", &self.request_timeout)
            .field("has_transport", &self.transport.is_some())
            .field("disposed", &self.disposed.load(Ordering::Relaxed))
            .finish()
    }
}

impl PixivClientCore {
    pub fn with_policy(config: PixivHttpClientConfig, policy: Arc<ParfaitNetworkPolicy>) -> Self {
        let transport: Arc<dyn PixivHttpTransport> = Arc::new(PolicyPixivTransport::new(
            policy,
            PixivDestinationPurpose::AppApi,
        ));
        Self::new(config, Some(transport), Arc::new(system_now_ms))
    }

    pub fn new(
        config: PixivHttpClientConfig,
        transport: Option<Arc<dyn PixivHttpTransport>>,
        clock: Arc<dyn Fn() -> i64 + Send + Sync>,
    ) -> Self {
        Self {
            transport,
            language_tag: RwLock::new(config.language_tag),
            request_timeout: config.request_timeout,
            cooldowns: Mutex::new(RateLimitCooldowns::new()),
            get_flights: Arc::new(Mutex::new(HashMap::new())),
            next_flight_id: AtomicU64::new(1),
            next_waiter_id: AtomicU64::new(1),
            disposed: AtomicBool::new(false),
            dispose_cancel: CancellationToken::new(),
            clock,
        }
    }

    /// Logically disposes this client core without requiring synchronous FFI
    /// handle teardown: cancels all in-flight coalesced GET flights immediately
    /// and causes subsequent requests to fail cleanly with [`PixivApiError::Cancelled`].
    pub fn dispose(&self) {
        let mut flights = self.get_flights.lock().unwrap_or_else(|e| e.into_inner());
        if self.disposed.swap(true, Ordering::AcqRel) {
            return;
        }
        self.dispose_cancel.cancel();
        for (_, entry) in flights.drain() {
            entry.flight_cancel.cancel();
        }
    }

    pub fn is_disposed(&self) -> bool {
        self.disposed.load(Ordering::Acquire)
    }

    pub fn language_tag(&self) -> String {
        self.language_tag
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }

    /// Updates the default `Accept-Language` tag in place without tearing down
    /// cooldowns or in-flight state.
    pub fn set_language_tag(&self, language_tag: impl Into<String>) {
        *self.language_tag.write().unwrap_or_else(|e| e.into_inner()) = language_tag.into();
    }

    pub fn request_timeout(&self) -> Duration {
        self.request_timeout
    }

    /// Checks whether GET reads for `account_id` are currently cooling down (`NET-09`).
    pub fn check_read_cooldown(&self, account_id: &str, now_ms: Option<i64>) -> Option<i64> {
        let now = now_ms.unwrap_or_else(|| (self.clock)());
        self.cooldowns
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .remaining_read_cooldown_ms(account_id, now)
    }

    /// Records a 429 response for `account_id` with optional `Retry-After` header.
    pub fn record_429(
        &self,
        account_id: &str,
        retry_after_header: Option<&str>,
        now_ms: Option<i64>,
    ) -> Option<i64> {
        let retry_ms = retry_after_header.and_then(parse_retry_after_ms);
        let now = now_ms.unwrap_or_else(|| (self.clock)());
        self.cooldowns
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .record_429(account_id, retry_ms, now);
        retry_ms
    }

    /// Clears the 429 read cooldown for `account_id`, or all accounts when `None`.
    pub fn clear_429_cooldown(&self, account_id: Option<&str>) {
        let mut cooldowns = self.cooldowns.lock().unwrap_or_else(|e| e.into_inner());
        match account_id {
            Some(id) => cooldowns.clear_account(id),
            None => cooldowns.clear_all(),
        }
    }

    /// Builds centralized API headers for this client's locale (or optional
    /// per-request `accept_language` override) and `access_token`.
    pub fn api_headers(
        &self,
        access_token: Option<&str>,
        accept_language: Option<&str>,
        now_ms: Option<i64>,
    ) -> Vec<(String, String)> {
        let fallback_lang;
        let lang = match accept_language {
            Some(explicit) => explicit,
            None => {
                fallback_lang = self.language_tag();
                &fallback_lang
            }
        };
        pixiv_api_headers(lang, access_token, now_ms.unwrap_or_else(|| (self.clock)()))
    }

    /// Issues one raw HTTP call with GET in-flight coalescing keyed by
    /// `(url, access_token, accept_language)` using this client's configured
    /// `request_timeout`.
    ///
    /// Cancelling or timing out one caller only affects that waiter; the
    /// underlying HTTP flight cancels only once every active waiter has
    /// cancelled, timed out, or dropped.
    #[allow(clippy::too_many_arguments)]
    pub async fn issue(
        &self,
        url: &str,
        method: &str,
        body: Vec<u8>,
        content_type: Option<&str>,
        access_token: &str,
        accept_language: Option<&str>,
        cancel: Option<CancellationToken>,
    ) -> Result<PixivRawResponse, PixivApiError> {
        self.issue_with_timeout(
            url,
            method,
            body,
            content_type,
            access_token,
            accept_language,
            self.request_timeout,
            cancel,
        )
        .await
    }

    /// Issues one raw HTTP call with an explicit per-waiter `timeout`.
    ///
    /// For coalesced GET requests, each waiter tracks its own deadline and
    /// `cancel` token independently while sharing a leader flight whose
    /// transport lifetime is decoupled from any individual waiter's shorter
    /// timeout. Dropping or cancelling the last waiter cancels the leader
    /// flight immediately so no background task leaks.
    #[allow(clippy::too_many_arguments)]
    pub async fn issue_with_timeout(
        &self,
        url: &str,
        method: &str,
        body: Vec<u8>,
        content_type: Option<&str>,
        access_token: &str,
        accept_language: Option<&str>,
        timeout: Duration,
        cancel: Option<CancellationToken>,
    ) -> Result<PixivRawResponse, PixivApiError> {
        if self.disposed.load(Ordering::Acquire)
            || cancel.as_ref().is_some_and(CancellationToken::is_cancelled)
        {
            return Err(PixivApiError::Cancelled);
        }
        if method != "GET" {
            return self
                .issue_once(
                    url,
                    method,
                    body,
                    content_type,
                    access_token,
                    accept_language,
                    timeout,
                    cancel,
                )
                .await;
        }

        let effective_lang = accept_language
            .map(str::to_owned)
            .unwrap_or_else(|| self.language_tag());
        let key = GetFlightKey {
            url: url.to_owned(),
            access_token: access_token.to_owned(),
            accept_language: effective_lang.clone(),
        };
        let waiter_id = self.next_waiter_id.fetch_add(1, Ordering::Relaxed);
        let (tx, rx) = oneshot::channel();
        let flight_id = {
            let mut flights = self.get_flights.lock().unwrap_or_else(|e| e.into_inner());
            if self.disposed.load(Ordering::Acquire) {
                return Err(PixivApiError::Cancelled);
            }
            if let Some(existing) = flights
                .get_mut(&key)
                .filter(|e| !e.waiters.is_empty() && !e.flight_cancel.is_cancelled())
            {
                existing.waiters.push((waiter_id, tx));
                existing.flight_id
            } else {
                let flight_id = self.next_flight_id.fetch_add(1, Ordering::Relaxed);
                let flight_cancel = CancellationToken::new();
                flights.insert(
                    key.clone(),
                    GetFlightEntry {
                        flight_id,
                        waiters: vec![(waiter_id, tx)],
                        flight_cancel: flight_cancel.clone(),
                    },
                );
                let transport = self.transport.clone();
                let headers = self.api_headers(Some(access_token), Some(&effective_lang), None);
                let url_owned = url.to_owned();
                let flights_ref = Arc::clone(&self.get_flights);
                let key_owned = key.clone();
                tokio::spawn(async move {
                    // Decouple leader timeout from any single waiter's deadline;
                    // each waiter owns its own timer, and dropping the last
                    // active waiter cancels `flight_cancel` immediately.
                    let res = execute_raw(
                        transport.as_ref(),
                        PixivRawRequest {
                            method: "GET".to_owned(),
                            url: url_owned,
                            headers,
                            body: Vec::new(),
                        },
                        None,
                        Some(flight_cancel),
                    )
                    .await;
                    let mut waiters = {
                        let mut guard = flights_ref.lock().unwrap_or_else(|e| e.into_inner());
                        if guard
                            .get(&key_owned)
                            .is_some_and(|e| e.flight_id == flight_id)
                        {
                            guard
                                .remove(&key_owned)
                                .map(|e| e.waiters)
                                .unwrap_or_default()
                        } else {
                            Vec::new()
                        }
                    };
                    // Move the response body into the sole/last waiter with zero clone.
                    if let Some((_, last_tx)) = waiters.pop() {
                        for (_, waiter_tx) in waiters {
                            let _ = waiter_tx.send(res.clone());
                        }
                        let _ = last_tx.send(res);
                    }
                });
                flight_id
            }
        };

        let _waiter_guard = FlightWaiterGuard {
            flights: Arc::clone(&self.get_flights),
            key,
            flight_id,
            waiter_id,
        };

        let wait_fut = async {
            match rx.await {
                Ok(res) => res,
                Err(_) => Err(PixivApiError::Network(
                    NetworkFailureKind::Reset,
                    "coalesced GET dropped".to_owned(),
                )),
            }
        };
        let deadline = tokio::time::sleep(timeout);
        tokio::pin!(deadline);

        if let Some(token) = cancel {
            tokio::select! {
                biased;
                _ = self.dispose_cancel.cancelled() => Err(PixivApiError::Cancelled),
                _ = token.cancelled() => Err(PixivApiError::Cancelled),
                res = wait_fut => res,
                _ = &mut deadline => Err(PixivApiError::Timeout),
            }
        } else {
            tokio::select! {
                biased;
                _ = self.dispose_cancel.cancelled() => Err(PixivApiError::Cancelled),
                res = wait_fut => res,
                _ = &mut deadline => Err(PixivApiError::Timeout),
            }
        }
    }

    #[allow(clippy::too_many_arguments)]
    async fn issue_once(
        &self,
        url: &str,
        method: &str,
        body: Vec<u8>,
        content_type: Option<&str>,
        access_token: &str,
        accept_language: Option<&str>,
        timeout: Duration,
        cancel: Option<CancellationToken>,
    ) -> Result<PixivRawResponse, PixivApiError> {
        let mut headers = self.api_headers(Some(access_token), accept_language, None);
        if let Some(ct) = content_type {
            headers.push(("content-type".to_owned(), ct.to_owned()));
        }
        let req_cancel = self.dispose_cancel.child_token();
        let fut = execute_raw(
            self.transport.as_ref(),
            PixivRawRequest {
                method: method.to_owned(),
                url: url.to_owned(),
                headers,
                body,
            },
            Some(timeout),
            Some(req_cancel.clone()),
        );
        let deadline = tokio::time::sleep(timeout);
        tokio::pin!(deadline);

        if let Some(token) = cancel {
            tokio::select! {
                biased;
                _ = self.dispose_cancel.cancelled() => {
                    req_cancel.cancel();
                    Err(PixivApiError::Cancelled)
                }
                _ = token.cancelled() => {
                    req_cancel.cancel();
                    Err(PixivApiError::Cancelled)
                }
                res = fut => res,
                _ = &mut deadline => {
                    req_cancel.cancel();
                    Err(PixivApiError::Timeout)
                }
            }
        } else {
            tokio::select! {
                biased;
                _ = self.dispose_cancel.cancelled() => {
                    req_cancel.cancel();
                    Err(PixivApiError::Cancelled)
                }
                res = fut => res,
                _ = &mut deadline => {
                    req_cancel.cancel();
                    Err(PixivApiError::Timeout)
                }
            }
        }
    }
}

async fn execute_raw(
    transport: Option<&Arc<dyn PixivHttpTransport>>,
    req: PixivRawRequest,
    timeout: Option<Duration>,
    cancel: Option<CancellationToken>,
) -> Result<PixivRawResponse, PixivApiError> {
    if cancel.as_ref().is_some_and(CancellationToken::is_cancelled) {
        return Err(PixivApiError::Cancelled);
    }
    let transport = transport.ok_or_else(|| {
        PixivApiError::Network(
            NetworkFailureKind::Connect,
            "no native Pixiv transport attached".to_owned(),
        )
    })?;
    transport
        .send(req, timeout, cancel)
        .await
        .map_err(map_api_transport_err)
}

fn map_api_transport_err(err: PixivTransportError) -> PixivApiError {
    match err {
        PixivTransportError::Timeout => PixivApiError::Timeout,
        PixivTransportError::Cancelled => PixivApiError::Cancelled,
        PixivTransportError::DestinationNotAllowed(p) => PixivApiError::DestinationNotAllowed(p),
        PixivTransportError::LocalNetworkBlocked(host) => PixivApiError::LocalNetworkBlocked(host),
        PixivTransportError::PolicyDisposed => PixivApiError::PolicyDisposed,
        PixivTransportError::Redirect(code) => PixivApiError::Http {
            status_code: code,
            detail: None,
        },
        PixivTransportError::Network(kind, msg) => PixivApiError::Network(kind, msg),
    }
}

/// Validation failure returned by [`validate_post_response_json`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PixivPostValidationError {
    Http {
        status_code: u16,
        detail: Option<String>,
    },
    Parse(String),
}

/// Checks an App API write response (`ensurePostSuccess` parity):
/// requires 2xx, and when the body is non-empty JSON object rejects
/// `is_success == false` or a present `error` field.
pub fn validate_post_response_json(
    status_code: u16,
    body: &[u8],
) -> Result<(), PixivPostValidationError> {
    if !(200..300).contains(&status_code) {
        return Err(PixivPostValidationError::Http {
            status_code,
            detail: None,
        });
    }
    if body.is_empty() {
        return Ok(());
    }
    let decoded: Value =
        serde_json::from_slice(body).map_err(|e| PixivPostValidationError::Parse(e.to_string()))?;
    let Some(obj) = decoded.as_object() else {
        return Ok(());
    };
    if obj.get("is_success").and_then(Value::as_bool) == Some(false) {
        let msg = obj.get("message").and_then(|v| match v {
            Value::Null => None,
            Value::String(s) => Some(s.clone()),
            other => Some(other.to_string()),
        });
        return Err(PixivPostValidationError::Http {
            status_code,
            detail: msg,
        });
    }
    if let Some(err) = obj.get("error") {
        if !err.is_null() {
            let detail = match err {
                Value::String(s) => s.clone(),
                other => other.to_string(),
            };
            return Err(PixivPostValidationError::Http {
                status_code,
                detail: Some(detail),
            });
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::future::Future;
    use std::pin::Pin;
    use std::sync::atomic::AtomicUsize;

    use tokio::sync::Notify;

    use super::*;

    struct PointerTransport {
        body_ptr: Arc<AtomicUsize>,
        calls: Arc<AtomicUsize>,
        release: Arc<Notify>,
    }

    impl PixivHttpTransport for PointerTransport {
        fn send(
            &self,
            _req: PixivRawRequest,
            _timeout: Option<Duration>,
            cancel: Option<CancellationToken>,
        ) -> Pin<Box<dyn Future<Output = Result<PixivRawResponse, PixivTransportError>> + Send + '_>>
        {
            self.calls.fetch_add(1, Ordering::AcqRel);
            Box::pin(async move {
                let release = self.release.notified();
                tokio::pin!(release);
                if let Some(tok) = cancel {
                    tokio::select! {
                        () = tok.cancelled() => return Err(PixivTransportError::Cancelled),
                        () = &mut release => {}
                    }
                } else {
                    release.await;
                }
                let body = vec![42u8; 4096];
                self.body_ptr
                    .store(body.as_ptr() as usize, Ordering::Release);
                Ok(PixivRawResponse {
                    status_code: 200,
                    headers: Vec::new(),
                    body,
                })
            })
        }
    }

    #[tokio::test]
    async fn single_waiter_moves_body_without_cloning_and_multi_waiter_isolates_cancel() {
        let body_ptr = Arc::new(AtomicUsize::new(0));
        let calls = Arc::new(AtomicUsize::new(0));
        let release = Arc::new(Notify::new());
        let transport = Arc::new(PointerTransport {
            body_ptr: Arc::clone(&body_ptr),
            calls: Arc::clone(&calls),
            release: Arc::clone(&release),
        });
        let core = Arc::new(PixivClientCore::new(
            PixivHttpClientConfig::default(),
            Some(transport),
            Arc::new(system_now_ms),
        ));

        // 1. Sole waiter receives the exact heap allocation with zero clone.
        let c1 = Arc::clone(&core);
        let r1 = Arc::clone(&release);
        let task = tokio::spawn(async move {
            c1.issue(
                "https://app-api.pixiv.net/v1/illust/recommended",
                "GET",
                Vec::new(),
                None,
                "tok",
                Some("en"),
                None,
            )
            .await
            .unwrap()
        });
        tokio::task::yield_now().await;
        r1.notify_waiters();
        let resp = task.await.unwrap();
        assert_eq!(
            resp.body.as_ptr() as usize,
            body_ptr.load(Ordering::Acquire)
        );
        assert_eq!(calls.load(Ordering::Acquire), 1);

        // 2. Multi-waiter coalesces to 1 transport call; cancelling one waiter keeps the other alive.
        let tok_cancel = CancellationToken::new();
        let c2 = Arc::clone(&core);
        let c3 = Arc::clone(&core);
        let t_cancel = tok_cancel.clone();
        let w1 = tokio::spawn(async move {
            c2.issue(
                "https://app-api.pixiv.net/v1/user/illusts",
                "GET",
                Vec::new(),
                None,
                "tok",
                Some("en"),
                Some(t_cancel),
            )
            .await
        });
        tokio::task::yield_now().await;
        let w2 = tokio::spawn(async move {
            c3.issue(
                "https://app-api.pixiv.net/v1/user/illusts",
                "GET",
                Vec::new(),
                None,
                "tok",
                Some("en"),
                None,
            )
            .await
        });
        tokio::task::yield_now().await;
        tok_cancel.cancel();
        assert_eq!(w1.await.unwrap(), Err(PixivApiError::Cancelled));
        release.notify_waiters();
        let resp2 = w2.await.unwrap().unwrap();
        assert_eq!(resp2.body.len(), 4096);
        assert_eq!(calls.load(Ordering::Acquire), 2);
    }
}
