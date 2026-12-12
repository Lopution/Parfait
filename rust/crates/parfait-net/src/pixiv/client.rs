//! Strict, cancellable Pixiv App API HTTP client core (`NET-06`, `NET-08`, `NET-09`, `NET-13`).

use std::collections::HashMap;
use std::fmt;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::time::Duration;

use parfait_core::auth::oauth::is_auth_failure;
use parfait_core::net::destination::{
    NetworkFailureKind, PixivDestinationPurpose, PixivDestinationRegistry,
};
use parfait_core::net::rate_limit::{parse_retry_after_ms, RateLimitCooldowns};
use serde_json::Value;
use tokio::sync::watch;
use tokio_util::sync::CancellationToken;

use crate::pixiv::refresh_gate::{RefreshFailure, RefreshOutcome, TokenRefreshGate};
use crate::pixiv::{
    build_multipart_body, form_urlencode, pixiv_api_headers, sanitize_error_body_detail,
    system_now_ms, BoxFuture, PixivHttpTransport, PixivRawRequest, PixivRawResponse,
    PixivTransportError, PolicyPixivTransport, DEFAULT_LANGUAGE_TAG,
};
use crate::policy::ParfaitNetworkPolicy;

pub const DEFAULT_REQUEST_TIMEOUT: Duration = Duration::from_secs(20);
pub const MAX_AUTH_RETRIES: usize = 1;

/// One binary file part of a multipart/form-data POST.
#[derive(Clone)]
pub struct PixivMultipartPart {
    pub name: String,
    pub filename: String,
    pub content_type: String,
    pub bytes: Vec<u8>,
}

impl fmt::Debug for PixivMultipartPart {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PixivMultipartPart")
            .field("name", &self.name)
            .field("content_type", &self.content_type)
            .field("bytes_len", &self.bytes.len())
            .finish()
    }
}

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

/// Host credential/session callback boundary decoupled from secure storage.
pub trait PixivAuthSession: Send + Sync {
    fn usable_current_account_id(&self) -> BoxFuture<'_, Option<String>>;
    fn read_access_token(&self, account_id: String) -> BoxFuture<'_, Option<String>>;
    fn refresh_account(&self, account_id: String) -> BoxFuture<'_, RefreshOutcome>;
    fn mark_reauth_required(&self, account_id: String) -> BoxFuture<'_, ()>;
}

/// Configuration for [`PixivHttpClient`].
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
    waiters: usize,
    rx: watch::Receiver<Option<GetFlightResult>>,
    flight_cancel: CancellationToken,
}

struct FlightWaiterGuard {
    flights: Arc<Mutex<HashMap<GetFlightKey, GetFlightEntry>>>,
    key: GetFlightKey,
    flight_id: u64,
}

impl Drop for FlightWaiterGuard {
    fn drop(&mut self) {
        let mut guard = self.flights.lock().unwrap_or_else(|e| e.into_inner());
        let should_cancel = match guard.get_mut(&self.key) {
            Some(entry) if entry.flight_id == self.flight_id => {
                entry.waiters = entry.waiters.saturating_sub(1);
                entry.waiters == 0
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

/// Stateless/shared execution core backing both full-Rust [`PixivHttpClient`]
/// and Dart's `PixivHttpClient` FFI bridge: owns per-account 429 cooldowns
/// (`NET-09`), GET in-flight coalescing keyed by `(url, token, accept_language)`
/// with waiter cancellation isolation, centralized `X-Client-Time`/`X-Client-Hash`
/// headers, and optional policy transport.
pub struct PixivClientCore {
    transport: Option<Arc<dyn PixivHttpTransport>>,
    language_tag: RwLock<String>,
    request_timeout: Duration,
    cooldowns: Mutex<RateLimitCooldowns>,
    get_flights: Arc<Mutex<HashMap<GetFlightKey, GetFlightEntry>>>,
    next_flight_id: AtomicU64,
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
    /// `(url, access_token, accept_language)`. Cancelling one caller only
    /// cancels that waiter; the underlying HTTP flight cancels only if every
    /// waiter cancels or drops.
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
        let (flight_id, mut rx) = {
            let mut flights = self.get_flights.lock().unwrap_or_else(|e| e.into_inner());
            if self.disposed.load(Ordering::Acquire) {
                return Err(PixivApiError::Cancelled);
            }
            if let Some(existing) = flights
                .get_mut(&key)
                .filter(|e| e.waiters > 0 && !e.flight_cancel.is_cancelled())
            {
                existing.waiters += 1;
                (existing.flight_id, existing.rx.clone())
            } else {
                let flight_id = self.next_flight_id.fetch_add(1, Ordering::Relaxed);
                let (tx, rx) = watch::channel(None);
                let flight_cancel = CancellationToken::new();
                flights.insert(
                    key.clone(),
                    GetFlightEntry {
                        flight_id,
                        waiters: 1,
                        rx: rx.clone(),
                        flight_cancel: flight_cancel.clone(),
                    },
                );
                let transport = self.transport.clone();
                let headers = self.api_headers(Some(access_token), Some(&effective_lang), None);
                let timeout = self.request_timeout;
                let url_owned = url.to_owned();
                let flights_ref = Arc::clone(&self.get_flights);
                let key_owned = key.clone();
                tokio::spawn(async move {
                    let res = execute_raw(
                        transport.as_ref(),
                        PixivRawRequest {
                            method: "GET".to_owned(),
                            url: url_owned,
                            headers,
                            body: Vec::new(),
                        },
                        timeout,
                        Some(flight_cancel),
                    )
                    .await;
                    {
                        let mut guard = flights_ref.lock().unwrap_or_else(|e| e.into_inner());
                        if guard
                            .get(&key_owned)
                            .is_some_and(|e| e.flight_id == flight_id)
                        {
                            guard.remove(&key_owned);
                        }
                    }
                    let _ = tx.send(Some(res));
                });
                (flight_id, rx)
            }
        };

        let _waiter_guard = FlightWaiterGuard {
            flights: Arc::clone(&self.get_flights),
            key,
            flight_id,
        };

        let wait_fut = async {
            match rx.wait_for(|v| v.is_some()).await {
                Ok(guard) => guard.clone().unwrap_or(Err(PixivApiError::Network(
                    NetworkFailureKind::Reset,
                    "coalesced GET dropped".to_owned(),
                ))),
                Err(_) => Err(PixivApiError::Network(
                    NetworkFailureKind::Reset,
                    "coalesced GET dropped".to_owned(),
                )),
            }
        };

        if let Some(token) = cancel {
            tokio::select! {
                biased;
                _ = self.dispose_cancel.cancelled() => Err(PixivApiError::Cancelled),
                _ = token.cancelled() => Err(PixivApiError::Cancelled),
                res = wait_fut => res,
            }
        } else {
            tokio::select! {
                biased;
                _ = self.dispose_cancel.cancelled() => Err(PixivApiError::Cancelled),
                res = wait_fut => res,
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
        cancel: Option<CancellationToken>,
    ) -> Result<PixivRawResponse, PixivApiError> {
        let mut headers = self.api_headers(Some(access_token), accept_language, None);
        if let Some(ct) = content_type {
            headers.push(("content-type".to_owned(), ct.to_owned()));
        }
        execute_raw(
            self.transport.as_ref(),
            PixivRawRequest {
                method: method.to_owned(),
                url: url.to_owned(),
                headers,
                body,
            },
            self.request_timeout,
            cancel,
        )
        .await
    }
}

async fn execute_raw(
    transport: Option<&Arc<dyn PixivHttpTransport>>,
    req: PixivRawRequest,
    timeout: Duration,
    cancel: Option<CancellationToken>,
) -> Result<PixivRawResponse, PixivApiError> {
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

/// Full Flutter-free Pixiv App API client owning auth refresh, GET coalescing,
/// 429 cooldowns, and `allow_auth_replay` (`NET-06`, `NET-08`, `NET-09`, `NET-13`).
pub struct PixivHttpClient<S: PixivAuthSession> {
    core: PixivClientCore,
    auth_session: Arc<S>,
    refresh_gate: Arc<TokenRefreshGate>,
}

impl<S: PixivAuthSession + 'static> PixivHttpClient<S> {
    pub fn with_policy(
        config: PixivHttpClientConfig,
        policy: Arc<ParfaitNetworkPolicy>,
        auth_session: Arc<S>,
        refresh_gate: Arc<TokenRefreshGate>,
    ) -> Self {
        Self {
            core: PixivClientCore::with_policy(config, policy),
            auth_session,
            refresh_gate,
        }
    }

    pub fn new(
        config: PixivHttpClientConfig,
        transport: Arc<dyn PixivHttpTransport>,
        auth_session: Arc<S>,
        refresh_gate: Arc<TokenRefreshGate>,
        clock: Arc<dyn Fn() -> i64 + Send + Sync>,
    ) -> Self {
        Self {
            core: PixivClientCore::new(config, Some(transport), clock),
            auth_session,
            refresh_gate,
        }
    }

    pub fn core(&self) -> &PixivClientCore {
        &self.core
    }

    /// Reads an App API resource with a caller-supplied access token exactly once.
    /// Does not touch account store, refresh gate, or cooldown state.
    pub async fn get_with_credential(
        &self,
        url: &str,
        access_token: &str,
        cancel: Option<CancellationToken>,
    ) -> Result<PixivRawResponse, PixivApiError> {
        PixivDestinationRegistry::default()
            .resolve_host(url, PixivDestinationPurpose::AppApi)
            .ok_or(PixivApiError::DestinationNotAllowed(
                PixivDestinationPurpose::AppApi,
            ))?;
        let resp = self
            .core
            .issue(url, "GET", Vec::new(), None, access_token, None, cancel)
            .await?;
        if is_auth_failure(resp.status_code, &resp.body) {
            return Err(PixivApiError::Unauthorized(
                "supplied credential was rejected".to_owned(),
            ));
        }
        if resp.status_code == 429 {
            return Err(PixivApiError::RateLimited {
                retry_after_ms: resp.header("retry-after").and_then(parse_retry_after_ms),
            });
        }
        if !(200..300).contains(&resp.status_code) {
            return Err(PixivApiError::Http {
                status_code: resp.status_code,
                detail: sanitize_error_body_detail(&resp.body),
            });
        }
        Ok(resp)
    }

    pub async fn get(
        &self,
        url: &str,
        owner_account_id: Option<&str>,
        cancel: Option<CancellationToken>,
    ) -> Result<PixivRawResponse, PixivApiError> {
        self.send(url, "GET", Vec::new(), None, owner_account_id, true, cancel)
            .await
    }

    pub async fn post_form(
        &self,
        url: &str,
        fields: &[(&str, &str)],
        allow_auth_replay: bool,
        owner_account_id: Option<&str>,
        cancel: Option<CancellationToken>,
    ) -> Result<PixivRawResponse, PixivApiError> {
        let body = form_urlencode(fields);
        self.send(
            url,
            "POST",
            body,
            Some("application/x-www-form-urlencoded; charset=utf-8"),
            owner_account_id,
            allow_auth_replay,
            cancel,
        )
        .await
    }

    pub async fn post_multipart(
        &self,
        url: &str,
        fields: &[(String, String)],
        files: &[PixivMultipartPart],
        allow_auth_replay: bool,
        owner_account_id: Option<&str>,
        cancel: Option<CancellationToken>,
    ) -> Result<PixivRawResponse, PixivApiError> {
        let boundary = format!("----parfait{}", crate::pixiv::system_now_us());
        let body = build_multipart_body(&boundary, fields, files);
        let ct = format!("multipart/form-data; boundary={boundary}");
        self.send(
            url,
            "POST",
            body,
            Some(&ct),
            owner_account_id,
            allow_auth_replay,
            cancel,
        )
        .await
    }

    #[allow(clippy::too_many_arguments)]
    async fn send(
        &self,
        url: &str,
        method: &str,
        body: Vec<u8>,
        content_type: Option<&str>,
        owner_account_id: Option<&str>,
        allow_auth_replay: bool,
        cancel: Option<CancellationToken>,
    ) -> Result<PixivRawResponse, PixivApiError> {
        if cancel.as_ref().is_some_and(CancellationToken::is_cancelled) {
            return Err(PixivApiError::Cancelled);
        }
        let current_account = self.auth_session.usable_current_account_id().await;
        if let Some(owner) = owner_account_id {
            if current_account.as_deref() != Some(owner) {
                return Err(PixivApiError::Cancelled);
            }
        }
        let account_id = current_account
            .ok_or_else(|| PixivApiError::Unauthorized("no signed-in account".to_owned()))?;
        let mut used_token = self
            .auth_session
            .read_access_token(account_id.clone())
            .await
            .ok_or_else(|| PixivApiError::Unauthorized("no signed-in account".to_owned()))?;
        if cancel.as_ref().is_some_and(CancellationToken::is_cancelled) {
            return Err(PixivApiError::Cancelled);
        }
        if method == "GET" {
            if let Some(remaining_ms) = self.core.check_read_cooldown(&account_id, None) {
                return Err(PixivApiError::RateLimited {
                    retry_after_ms: Some(remaining_ms),
                });
            }
        }

        let mut response = self
            .core
            .issue(
                url,
                method,
                body.clone(),
                content_type,
                &used_token,
                None,
                cancel.clone(),
            )
            .await?;

        let mut retries = 0;
        while is_auth_failure(response.status_code, &response.body) && retries < MAX_AUTH_RETRIES {
            let stored = self
                .auth_session
                .read_access_token(account_id.clone())
                .await;
            let session_ref = Arc::clone(&self.auth_session);
            let acct_clone = account_id.clone();
            let outcome = self
                .refresh_gate
                .refresh(
                    &account_id,
                    &used_token,
                    stored.as_deref(),
                    cancel.clone(),
                    move || async move { session_ref.refresh_account(acct_clone).await },
                )
                .await
                .map_err(|_| PixivApiError::Cancelled)?;

            if cancel.as_ref().is_some_and(CancellationToken::is_cancelled) {
                return Err(PixivApiError::Cancelled);
            }
            match outcome {
                RefreshOutcome::AlreadyRefreshed(tok) | RefreshOutcome::Refreshed(tok) => {
                    used_token = tok;
                }
                RefreshOutcome::Failed(RefreshFailure::Terminal(_)) => {
                    self.auth_session
                        .mark_reauth_required(account_id.clone())
                        .await;
                    return Err(PixivApiError::Unauthorized(
                        "token refresh failed".to_owned(),
                    ));
                }
                RefreshOutcome::Failed(RefreshFailure::Transient {
                    status_code: Some(429),
                    ..
                }) => {
                    return Err(PixivApiError::RateLimited {
                        retry_after_ms: None,
                    });
                }
                RefreshOutcome::Failed(RefreshFailure::Transient {
                    status_code: Some(code),
                    message,
                }) => {
                    return Err(PixivApiError::Http {
                        status_code: code,
                        detail: Some(message),
                    });
                }
                RefreshOutcome::Failed(RefreshFailure::Transient {
                    status_code: None,
                    message,
                }) => {
                    return Err(PixivApiError::Network(NetworkFailureKind::Connect, message));
                }
            }
            retries += 1;
            if !allow_auth_replay {
                return Err(PixivApiError::Unauthorized(
                    "authentication refreshed; mutation replay suppressed".to_owned(),
                ));
            }
            response = self
                .core
                .issue(
                    url,
                    method,
                    body.clone(),
                    content_type,
                    &used_token,
                    None,
                    cancel.clone(),
                )
                .await?;
        }

        if response.status_code == 401 {
            return Err(PixivApiError::Unauthorized(
                "authentication failed after retry".to_owned(),
            ));
        }
        if is_auth_failure(response.status_code, &response.body) {
            return Err(PixivApiError::Unauthorized(
                "oauth invalid_grant after retry".to_owned(),
            ));
        }
        if response.status_code == 429 {
            let retry_after_ms =
                self.core
                    .record_429(&account_id, response.header("retry-after"), None);
            return Err(PixivApiError::RateLimited { retry_after_ms });
        }
        if !(200..300).contains(&response.status_code) {
            return Err(PixivApiError::Http {
                status_code: response.status_code,
                detail: sanitize_error_body_detail(&response.body),
            });
        }
        Ok(response)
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
