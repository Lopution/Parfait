//! Pixiv OAuth PKCE session lifecycle and strict token exchange/refresh (`NET-08`).

use std::fmt;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::time::Duration;

use parfait_core::auth::oauth::{
    oauth_status_rejects_credential, parse_oauth_token_response, OAuthTokenResult,
};
use parfait_core::auth::pkce::{
    compute_challenge, generate_verifier_from_bytes, parse_pixiv_account_callback, PixivCallback,
    VERIFIER_LENGTH,
};
use parfait_core::net::destination::{
    NetworkFailureKind, PixivDestinationPurpose, PixivDestinationRegistry,
};
use tokio_util::sync::CancellationToken;

use crate::pixiv::{
    form_urlencode, pixiv_oauth_headers, system_now_ms, system_now_us, PixivHttpTransport,
    PixivRawRequest, PixivTransportError, PolicyPixivTransport, DEFAULT_LANGUAGE_TAG,
    PIXIV_CLIENT_ID, PIXIV_CLIENT_SECRET, PIXIV_OAUTH_REDIRECT_URI, PIXIV_OAUTH_TOKEN_ENDPOINT,
    PIXIV_WEB_LOGIN_ENDPOINT,
};
use crate::policy::ParfaitNetworkPolicy;

pub const DEFAULT_SESSION_TTL: Duration = Duration::from_secs(10 * 60);
pub const DEFAULT_EXCHANGE_TIMEOUT: Duration = Duration::from_secs(15);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OAuthErrorKind {
    Session,
    Http,
    Timeout,
    Network,
    Format,
    DestinationNotAllowed,
    LocalNetworkBlocked,
    Disposed,
}

/// Redacted OAuth failure (`NET-13`): never contains verifiers or tokens.
#[derive(Clone, PartialEq, Eq)]
pub struct OAuthError {
    pub kind: OAuthErrorKind,
    pub message: String,
    pub status_code: Option<u16>,
    pub failure_kind: Option<NetworkFailureKind>,
}

impl OAuthError {
    pub fn session(message: impl Into<String>) -> Self {
        Self {
            kind: OAuthErrorKind::Session,
            message: message.into(),
            status_code: None,
            failure_kind: None,
        }
    }

    pub fn http(message: impl Into<String>, status_code: u16) -> Self {
        Self {
            kind: OAuthErrorKind::Http,
            message: message.into(),
            status_code: Some(status_code),
            failure_kind: None,
        }
    }

    pub fn timeout(message: impl Into<String>) -> Self {
        Self {
            kind: OAuthErrorKind::Timeout,
            message: message.into(),
            status_code: None,
            failure_kind: Some(NetworkFailureKind::Timeout),
        }
    }

    pub fn network(message: impl Into<String>) -> Self {
        Self::network_with_kind(NetworkFailureKind::Connect, message)
    }

    pub fn network_with_kind(kind: NetworkFailureKind, message: impl Into<String>) -> Self {
        Self {
            kind: OAuthErrorKind::Network,
            message: message.into(),
            status_code: None,
            failure_kind: Some(kind),
        }
    }

    pub fn format(message: impl Into<String>) -> Self {
        Self {
            kind: OAuthErrorKind::Format,
            message: message.into(),
            status_code: None,
            failure_kind: None,
        }
    }

    pub fn local_network_blocked(host: impl Into<String>) -> Self {
        Self {
            kind: OAuthErrorKind::LocalNetworkBlocked,
            message: host.into(),
            status_code: None,
            failure_kind: None,
        }
    }

    pub fn disposed() -> Self {
        Self {
            kind: OAuthErrorKind::Disposed,
            message: "network policy is disposed".to_owned(),
            status_code: None,
            failure_kind: None,
        }
    }

    /// True iff the token endpoint refused the credential itself (4xx except 408/429).
    pub const fn rejects_credential(&self) -> bool {
        oauth_status_rejects_credential(self.status_code)
    }
}

impl fmt::Debug for OAuthError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("OAuthError")
            .field("kind", &self.kind)
            .field("status_code", &self.status_code)
            .field("failure_kind", &self.failure_kind)
            .field("message", &self.message)
            .finish()
    }
}

impl fmt::Display for OAuthError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self.status_code {
            Some(code) => write!(f, "OAuthError({}, status: {code})", self.message),
            None => write!(f, "OAuthError({})", self.message),
        }
    }
}

impl std::error::Error for OAuthError {}

/// Configuration for [`OAuthService`].
#[derive(Debug, Clone)]
pub struct OAuthServiceConfig {
    pub token_endpoint: Option<String>,
    pub authorize_endpoint: Option<String>,
    pub session_ttl: Duration,
    pub exchange_timeout: Duration,
    pub language_tag: String,
}

impl Default for OAuthServiceConfig {
    fn default() -> Self {
        Self {
            token_endpoint: None,
            authorize_endpoint: None,
            session_ttl: DEFAULT_SESSION_TTL,
            exchange_timeout: DEFAULT_EXCHANGE_TIMEOUT,
            language_tag: DEFAULT_LANGUAGE_TAG.to_owned(),
        }
    }
}

/// Output of [`OAuthService::begin_session`].
/// `Debug` redacts PKCE `state` and `authorize_url` query parameters (`NET-13`).
#[derive(Clone, PartialEq, Eq)]
pub struct OAuthBeginResult {
    pub authorize_url: String,
    pub session_id: String,
    pub state: String,
}

impl fmt::Debug for OAuthBeginResult {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let base_url = self
            .authorize_url
            .split('?')
            .next()
            .unwrap_or(&self.authorize_url);
        f.debug_struct("OAuthBeginResult")
            .field("authorize_base_url", &base_url)
            .field("session_id", &self.session_id)
            .field("state", &"<redacted>")
            .finish()
    }
}

/// Result of [`OAuthService::validate_redirect`].
/// `Debug` redacts authorization `code` and `state` (`NET-13`).
#[derive(Clone, PartialEq, Eq)]
pub enum RedirectDecision {
    Code { code: String, state: Option<String> },
    Other,
    Invalid(String),
}

impl fmt::Debug for RedirectDecision {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Code { state, .. } => f
                .debug_struct("Code")
                .field("code", &"<redacted>")
                .field("has_state", &state.is_some())
                .finish(),
            Self::Other => f.write_str("Other"),
            Self::Invalid(reason) => f.debug_tuple("Invalid").field(reason).finish(),
        }
    }
}

/// Signed HTTP POST material prepared by [`OAuthService`] for either native
/// execution or Dart fake-client test injection. `Debug` redacts body & headers.
#[derive(Clone)]
pub struct OAuthTokenRequest {
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub form_fields: Vec<(String, String)>,
    pub body: Vec<u8>,
}

impl fmt::Debug for OAuthTokenRequest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("OAuthTokenRequest")
            .field("url", &self.url)
            .field("header_count", &self.headers.len())
            .field("body_len", &self.body.len())
            .finish()
    }
}

struct PkceSessionState {
    id: String,
    verifier: Option<String>,
    state: String,
    created_at_us: i64,
    expires_at_us: i64,
    consumed: bool,
    callback_consumed: bool,
}

impl PkceSessionState {
    fn is_expired(&self, now_us: i64) -> bool {
        self.expires_at_us <= self.created_at_us || now_us > self.expires_at_us
    }

    fn clear_secrets(&mut self) {
        self.verifier = None;
    }
}

impl Drop for PkceSessionState {
    fn drop(&mut self) {
        self.clear_secrets();
    }
}

impl fmt::Debug for PkceSessionState {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PkceSessionState")
            .field("id", &self.id)
            .field("has_verifier", &self.verifier.is_some())
            .field("consumed", &self.consumed)
            .field("callback_consumed", &self.callback_consumed)
            .finish()
    }
}

#[derive(Default)]
struct OAuthMutableState {
    session: Option<PkceSessionState>,
    handoff_pending: bool,
}

/// Pixiv OAuth PKCE session manager + strict token exchange & refresh engine.
pub struct OAuthService {
    transport: Option<Arc<dyn PixivHttpTransport>>,
    token_endpoint: String,
    authorize_endpoint: String,
    session_ttl: Duration,
    exchange_timeout: Duration,
    language_tag: RwLock<String>,
    state: Mutex<OAuthMutableState>,
    session_counter: AtomicU64,
}

impl fmt::Debug for OAuthService {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("OAuthService")
            .field("token_endpoint", &self.token_endpoint)
            .field("has_transport", &self.transport.is_some())
            .field("has_live_session", &self.has_live_session())
            .finish()
    }
}

impl OAuthService {
    /// Creates an `OAuthService` wired to [`ParfaitNetworkPolicy`] for live OAuth traffic.
    pub fn with_policy(
        config: OAuthServiceConfig,
        policy: Arc<ParfaitNetworkPolicy>,
    ) -> Result<Self, OAuthError> {
        let transport: Arc<dyn PixivHttpTransport> = Arc::new(PolicyPixivTransport::new(
            policy,
            PixivDestinationPurpose::OAuth,
        ));
        Self::new(config, Some(transport))
    }

    /// Creates an `OAuthService` with an optional custom [`PixivHttpTransport`].
    /// Passing `None` runs session lifecycle + signing + response parsing without
    /// outbound sockets (for Dart fake-client seams or offline PKCE checks).
    pub fn new(
        config: OAuthServiceConfig,
        transport: Option<Arc<dyn PixivHttpTransport>>,
    ) -> Result<Self, OAuthError> {
        let registry = PixivDestinationRegistry::default();
        let token_endpoint = match config.token_endpoint {
            Some(custom) => custom,
            None => {
                registry
                    .resolve_host(PIXIV_OAUTH_TOKEN_ENDPOINT, PixivDestinationPurpose::OAuth)
                    .ok_or_else(|| OAuthError {
                        kind: OAuthErrorKind::DestinationNotAllowed,
                        message: "oauth token endpoint not allowlisted".to_owned(),
                        status_code: None,
                        failure_kind: None,
                    })?;
                PIXIV_OAUTH_TOKEN_ENDPOINT.to_owned()
            }
        };
        let authorize_endpoint = match config.authorize_endpoint {
            Some(custom) => custom,
            None => {
                registry
                    .resolve_host(
                        PIXIV_WEB_LOGIN_ENDPOINT,
                        PixivDestinationPurpose::AccountsWeb,
                    )
                    .ok_or_else(|| OAuthError {
                        kind: OAuthErrorKind::DestinationNotAllowed,
                        message: "oauth authorize endpoint not allowlisted".to_owned(),
                        status_code: None,
                        failure_kind: None,
                    })?;
                PIXIV_WEB_LOGIN_ENDPOINT.to_owned()
            }
        };
        Ok(Self {
            transport,
            token_endpoint,
            authorize_endpoint,
            session_ttl: config.session_ttl,
            exchange_timeout: config.exchange_timeout,
            language_tag: RwLock::new(config.language_tag),
            state: Mutex::new(OAuthMutableState::default()),
            session_counter: AtomicU64::new(0),
        })
    }

    pub fn token_endpoint(&self) -> &str {
        &self.token_endpoint
    }

    pub fn authorize_endpoint(&self) -> &str {
        &self.authorize_endpoint
    }

    pub fn exchange_timeout(&self) -> Duration {
        self.exchange_timeout
    }

    pub fn language_tag(&self) -> String {
        self.language_tag
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }

    /// Updates `Accept-Language` for subsequent token exchange/refresh requests
    /// without discarding any active PKCE session.
    pub fn set_language_tag(&self, language_tag: impl Into<String>) {
        *self.language_tag.write().unwrap_or_else(|e| e.into_inner()) = language_tag.into();
    }

    /// Clears any live PKCE verifier material on service disposal.
    pub fn dispose(&self) {
        self.discard_session(None, false);
    }

    /// Whether a live (non-expired, unconsumed) PKCE session exists.
    pub fn has_live_session(&self) -> bool {
        let now_us = system_now_us();
        let st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        st.session
            .as_ref()
            .is_some_and(|s| !s.consumed && !s.is_expired(now_us))
    }

    /// Creates the one-and-only PKCE session and authorize URL (`S256`).
    pub fn begin_session(&self) -> Result<OAuthBeginResult, OAuthError> {
        let mut verifier_bytes = [0u8; VERIFIER_LENGTH];
        let mut state_bytes = [0u8; VERIFIER_LENGTH];
        aws_lc_rs::rand::fill(&mut verifier_bytes)
            .map_err(|_| OAuthError::session("OS randomness unavailable"))?;
        aws_lc_rs::rand::fill(&mut state_bytes)
            .map_err(|_| OAuthError::session("OS randomness unavailable"))?;

        let verifier = generate_verifier_from_bytes(&verifier_bytes);
        let challenge = compute_challenge(&verifier);
        let state_val = generate_verifier_from_bytes(&state_bytes);
        let now_us = system_now_us();
        let ttl_us = self.session_ttl.as_micros().min(i64::MAX as u128) as i64;
        let seq = self.session_counter.fetch_add(1, Ordering::Relaxed);
        let id = format!("pkce-{now_us}-{seq}");

        {
            let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
            if let Some(mut old) = st.session.take() {
                old.clear_secrets();
            }
            st.handoff_pending = false;
            st.session = Some(PkceSessionState {
                id: id.clone(),
                verifier: Some(verifier),
                state: state_val.clone(),
                created_at_us: now_us,
                expires_at_us: now_us.saturating_add(ttl_us),
                consumed: false,
                callback_consumed: false,
            });
        }

        let authorize_url = build_authorize_url(&self.authorize_endpoint, &challenge, &state_val);
        Ok(OAuthBeginResult {
            authorize_url,
            session_id: id,
            state: state_val,
        })
    }

    /// Validates a `pixiv://account` redirect against the live PKCE session.
    pub fn validate_redirect(&self, raw_uri: &str) -> RedirectDecision {
        match parse_pixiv_account_callback(raw_uri) {
            PixivCallback::Other => RedirectDecision::Other,
            PixivCallback::Invalid { reason } => {
                self.discard_session(None, false);
                RedirectDecision::Invalid(reason)
            }
            PixivCallback::Code { code, state } => {
                let now_us = system_now_us();
                let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
                let Some(session) = st.session.as_mut() else {
                    st.handoff_pending = false;
                    return RedirectDecision::Invalid("no live session".to_owned());
                };
                if session.consumed || session.is_expired(now_us) {
                    session.clear_secrets();
                    st.session = None;
                    st.handoff_pending = false;
                    return RedirectDecision::Invalid("no live session".to_owned());
                }
                if session.callback_consumed {
                    session.clear_secrets();
                    st.session = None;
                    st.handoff_pending = false;
                    return RedirectDecision::Invalid("callback already consumed".to_owned());
                }
                if let Some(ref incoming) = state {
                    if incoming != &session.state {
                        session.clear_secrets();
                        st.session = None;
                        st.handoff_pending = false;
                        return RedirectDecision::Invalid("state mismatch".to_owned());
                    }
                }
                session.callback_consumed = true;
                st.handoff_pending = false;
                RedirectDecision::Code { code, state }
            }
        }
    }

    /// Marks the live PKCE session as handed off to `/login/callback`.
    pub fn mark_callback_handoff(&self) {
        let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        st.handoff_pending = st.session.is_some();
    }

    /// Clears any live session unless preserved for callback handoff or mismatched id.
    pub fn discard_session(&self, session_id: Option<&str>, for_dispose: bool) {
        let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        if for_dispose && st.handoff_pending {
            st.handoff_pending = false;
            return;
        }
        if let Some(expected_id) = session_id {
            if st.session.as_ref().map(|s| s.id.as_str()) != Some(expected_id) {
                return;
            }
        }
        st.handoff_pending = false;
        if let Some(mut old) = st.session.take() {
            old.clear_secrets();
        }
    }

    /// Atomically consumes and wipes the live PKCE verifier, returning the signed
    /// POST request payload for `authorization_code` exchange.
    pub fn consume_for_exchange(&self, code: &str) -> Result<OAuthTokenRequest, OAuthError> {
        let verifier = {
            let now_us = system_now_us();
            let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
            st.handoff_pending = false;
            let Some(mut session) = st.session.take() else {
                return Err(OAuthError::session("no live PKCE session"));
            };
            if session.consumed || session.is_expired(now_us) {
                session.clear_secrets();
                return Err(OAuthError::session("no live PKCE session"));
            }
            session.consumed = true;
            session
                .verifier
                .take()
                .ok_or_else(|| OAuthError::session("no live PKCE session"))?
        };
        let fields = vec![
            ("client_id".to_owned(), PIXIV_CLIENT_ID.to_owned()),
            ("client_secret".to_owned(), PIXIV_CLIENT_SECRET.to_owned()),
            ("code".to_owned(), code.to_owned()),
            ("code_verifier".to_owned(), verifier),
            ("grant_type".to_owned(), "authorization_code".to_owned()),
            ("include_policy".to_owned(), "true".to_owned()),
            (
                "redirect_uri".to_owned(),
                PIXIV_OAUTH_REDIRECT_URI.to_owned(),
            ),
        ];
        Ok(self.build_token_post(fields))
    }

    /// Builds the signed POST request payload for `refresh_token` grant.
    pub fn build_refresh_request(&self, refresh_token: &str) -> OAuthTokenRequest {
        let fields = vec![
            ("client_id".to_owned(), PIXIV_CLIENT_ID.to_owned()),
            ("client_secret".to_owned(), PIXIV_CLIENT_SECRET.to_owned()),
            ("include_policy".to_owned(), "true".to_owned()),
            ("grant_type".to_owned(), "refresh_token".to_owned()),
            ("refresh_token".to_owned(), refresh_token.to_owned()),
        ];
        self.build_token_post(fields)
    }

    fn build_token_post(&self, form_fields: Vec<(String, String)>) -> OAuthTokenRequest {
        let pairs: Vec<(&str, &str)> = form_fields
            .iter()
            .map(|(k, v)| (k.as_str(), v.as_str()))
            .collect();
        let body = form_urlencode(&pairs);
        let lang = self.language_tag();
        let mut headers = pixiv_oauth_headers(&lang, system_now_ms());
        headers.push((
            "content-type".to_owned(),
            "application/x-www-form-urlencoded; charset=utf-8".to_owned(),
        ));
        OAuthTokenRequest {
            url: self.token_endpoint.clone(),
            headers,
            form_fields,
            body,
        }
    }

    /// Parses and validates an OAuth token endpoint HTTP response.
    pub fn parse_token_http_response(
        status_code: u16,
        body: &[u8],
        is_refresh: bool,
    ) -> Result<OAuthTokenResult, OAuthError> {
        if status_code != 200 {
            let label = if is_refresh {
                "token refresh failed"
            } else {
                "token exchange failed"
            };
            return Err(OAuthError::http(label, status_code));
        }
        parse_oauth_token_response(body).map_err(|err| {
            let msg = if is_refresh && err.0.contains("not valid JSON") {
                "token refresh response is not valid JSON".to_owned()
            } else {
                err.0
            };
            OAuthError::format(msg)
        })
    }

    /// Atomically consumes the live PKCE session and exchanges `code` for tokens
    /// over the configured [`PixivHttpTransport`].
    pub async fn exchange_code(
        &self,
        code: &str,
        cancel: Option<CancellationToken>,
    ) -> Result<OAuthTokenResult, OAuthError> {
        let prepared = self.consume_for_exchange(code)?;
        self.execute_token_request(prepared, false, cancel).await
    }

    /// Refreshes a session via `grant_type=refresh_token` over the configured transport.
    pub async fn refresh_session(
        &self,
        refresh_token: &str,
        cancel: Option<CancellationToken>,
    ) -> Result<OAuthTokenResult, OAuthError> {
        let prepared = self.build_refresh_request(refresh_token);
        self.execute_token_request(prepared, true, cancel).await
    }

    async fn execute_token_request(
        &self,
        prepared: OAuthTokenRequest,
        is_refresh: bool,
        cancel: Option<CancellationToken>,
    ) -> Result<OAuthTokenResult, OAuthError> {
        let transport = self
            .transport
            .as_ref()
            .ok_or_else(|| OAuthError::network("no native OAuth transport attached"))?;
        let raw = transport
            .send(
                PixivRawRequest {
                    method: "POST".to_owned(),
                    url: prepared.url,
                    headers: prepared.headers,
                    body: prepared.body,
                },
                self.exchange_timeout,
                cancel,
            )
            .await
            .map_err(|err| map_transport_err(err, is_refresh))?;
        Self::parse_token_http_response(raw.status_code, &raw.body, is_refresh)
    }
}

fn map_transport_err(err: PixivTransportError, is_refresh: bool) -> OAuthError {
    let prefix = if is_refresh {
        "token refresh"
    } else {
        "token exchange"
    };
    match err {
        PixivTransportError::Timeout => OAuthError::timeout(format!("{prefix} timed out")),
        PixivTransportError::Cancelled => OAuthError::network_with_kind(
            NetworkFailureKind::Cancelled,
            format!("{prefix} cancelled"),
        ),
        PixivTransportError::DestinationNotAllowed(p) => OAuthError {
            kind: OAuthErrorKind::DestinationNotAllowed,
            message: format!("destination not allowed for {p:?}"),
            status_code: None,
            failure_kind: None,
        },
        PixivTransportError::LocalNetworkBlocked(host) => OAuthError::local_network_blocked(host),
        PixivTransportError::PolicyDisposed => OAuthError::disposed(),
        PixivTransportError::Redirect(_) => OAuthError::network_with_kind(
            NetworkFailureKind::Redirect,
            format!("{prefix} network error"),
        ),
        PixivTransportError::Network(kind, _) => {
            OAuthError::network_with_kind(kind, format!("{prefix} network error"))
        }
    }
}

fn build_authorize_url(base: &str, challenge: &str, state: &str) -> String {
    let sep = if base.contains('?') { '&' } else { '?' };
    let query = String::from_utf8(form_urlencode(&[
        ("code_challenge", challenge),
        ("code_challenge_method", "S256"),
        ("client", "pixiv-android"),
        ("state", state),
    ]))
    .unwrap_or_default();
    format!("{base}{sep}{query}")
}
