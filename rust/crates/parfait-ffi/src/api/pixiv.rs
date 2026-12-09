//! Slim Flutter Rust Bridge (`2.13.0`) FFI surface for `parfait-net::pixiv`.
//!
//! Keeps FRB codegen minimal (8 functions, 4 public DTOs, 2 opaque handles):
//! - OAuth lifecycle + PKCE + request signing + response parsing multiplex over
//!   `pixiv_oauth_control_sync`; live OAuth exchange/refresh runs natively via
//!   `pixiv_oauth_execute` over shared `NativeNetworkPolicy`.
//! - Pixiv App API cooldowns + signed headers multiplex over
//!   `pixiv_client_control_sync`; live API requests run natively via
//!   `pixiv_client_execute` with Rust GET coalescing keyed by
//!   `(url, access_token, accept_language)` and `NET-13` redacted `Debug`.

use std::fmt;
use std::sync::Arc;
use std::time::Duration;

use flutter_rust_bridge::frb;
use parfait_core::auth::oauth::OAuthTokenResult;
use parfait_net::pixiv::{
    sanitize_error_body_detail, system_now_ms, OAuthError, OAuthErrorKind, OAuthService,
    OAuthServiceConfig, OAuthTokenRequest, PixivApiError, PixivClientCore, PixivHttpClientConfig,
    RedirectDecision,
};
use serde::{Deserialize, Serialize};

use crate::api::policy::NativeNetworkPolicy;
use crate::api::transport::{NativeCancelToken, TransportHeaderDto};

#[frb(opaque)]
pub struct NativeOAuthService {
    inner: Arc<OAuthService>,
}

#[frb(opaque)]
pub struct NativePixivClient {
    inner: Arc<PixivClientCore>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PixivFfiErrorKindDto {
    Session,
    Http,
    Timeout,
    Network,
    Format,
    DestinationNotAllowed,
    LocalNetworkBlocked,
    Disposed,
    Cancelled,
    Unauthorized,
    RateLimited,
}

#[derive(Clone, PartialEq, Eq)]
pub struct PixivFfiError {
    pub kind: PixivFfiErrorKindDto,
    pub status_code: Option<u16>,
    pub retry_after_ms: Option<i64>,
    pub message: String,
}

impl fmt::Debug for PixivFfiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PixivFfiError")
            .field("kind", &self.kind)
            .field("status_code", &self.status_code)
            .field("retry_after_ms", &self.retry_after_ms)
            .field("message", &self.message)
            .finish()
    }
}

impl fmt::Display for PixivFfiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{:?}: {}", self.kind, self.message)
    }
}

impl std::error::Error for PixivFfiError {}

impl From<OAuthError> for PixivFfiError {
    fn from(err: OAuthError) -> Self {
        let kind = match err.kind {
            OAuthErrorKind::Session => PixivFfiErrorKindDto::Session,
            OAuthErrorKind::Http => PixivFfiErrorKindDto::Http,
            OAuthErrorKind::Timeout => PixivFfiErrorKindDto::Timeout,
            OAuthErrorKind::Network => PixivFfiErrorKindDto::Network,
            OAuthErrorKind::Format => PixivFfiErrorKindDto::Format,
            OAuthErrorKind::DestinationNotAllowed => PixivFfiErrorKindDto::DestinationNotAllowed,
            OAuthErrorKind::LocalNetworkBlocked => PixivFfiErrorKindDto::LocalNetworkBlocked,
            OAuthErrorKind::Disposed => PixivFfiErrorKindDto::Disposed,
        };
        Self {
            kind,
            status_code: err.status_code,
            retry_after_ms: None,
            message: err.message,
        }
    }
}

impl From<PixivApiError> for PixivFfiError {
    fn from(err: PixivApiError) -> Self {
        match err {
            PixivApiError::Network(_, _) => Self {
                kind: PixivFfiErrorKindDto::Network,
                status_code: None,
                retry_after_ms: None,
                message: "network error".to_owned(),
            },
            PixivApiError::Timeout => Self {
                kind: PixivFfiErrorKindDto::Timeout,
                status_code: None,
                retry_after_ms: None,
                message: "request timed out".to_owned(),
            },
            PixivApiError::Cancelled => Self {
                kind: PixivFfiErrorKindDto::Cancelled,
                status_code: None,
                retry_after_ms: None,
                message: "request cancelled".to_owned(),
            },
            PixivApiError::DestinationNotAllowed(_) => Self {
                kind: PixivFfiErrorKindDto::DestinationNotAllowed,
                status_code: None,
                retry_after_ms: None,
                message: "destination not allowed".to_owned(),
            },
            PixivApiError::LocalNetworkBlocked(host) => Self {
                kind: PixivFfiErrorKindDto::LocalNetworkBlocked,
                status_code: None,
                retry_after_ms: None,
                message: host,
            },
            PixivApiError::PolicyDisposed => Self {
                kind: PixivFfiErrorKindDto::Disposed,
                status_code: None,
                retry_after_ms: None,
                message: "network policy is disposed".to_owned(),
            },
            PixivApiError::Http {
                status_code,
                detail,
            } => Self {
                kind: PixivFfiErrorKindDto::Http,
                status_code: Some(status_code),
                retry_after_ms: None,
                message: detail.unwrap_or_else(|| format!("http {status_code}")),
            },
            PixivApiError::Unauthorized(msg) => Self {
                kind: PixivFfiErrorKindDto::Unauthorized,
                status_code: Some(401),
                retry_after_ms: None,
                message: msg,
            },
            PixivApiError::RateLimited { retry_after_ms } => Self {
                kind: PixivFfiErrorKindDto::RateLimited,
                status_code: Some(429),
                retry_after_ms,
                message: "rate limited".to_owned(),
            },
            PixivApiError::Parse(msg) => Self {
                kind: PixivFfiErrorKindDto::Format,
                status_code: None,
                retry_after_ms: None,
                message: msg,
            },
        }
    }
}

#[derive(Clone)]
pub struct PixivApiRequestDto {
    pub method: String,
    pub url: String,
    pub body: Vec<u8>,
    pub content_type: Option<String>,
    pub access_token: String,
    pub accept_language: Option<String>,
}

impl fmt::Debug for PixivApiRequestDto {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let base_url = self.url.split('?').next().unwrap_or(&self.url);
        f.debug_struct("PixivApiRequestDto")
            .field("method", &self.method)
            .field("base_url", &base_url)
            .field("body_len", &self.body.len())
            .field("access_token", &"<redacted>")
            .field("accept_language", &self.accept_language)
            .finish()
    }
}

#[derive(Clone)]
pub struct PixivApiResponseDto {
    pub status_code: u16,
    pub headers: Vec<TransportHeaderDto>,
    pub body: Vec<u8>,
}

impl fmt::Debug for PixivApiResponseDto {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PixivApiResponseDto")
            .field("status_code", &self.status_code)
            .field("header_count", &self.headers.len())
            .field("body_len", &self.body.len())
            .finish()
    }
}

// ---------------------------------------------------------------------------
// Private JSON schemas (hidden from FRB codegen)
// ---------------------------------------------------------------------------

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct OAuthConfigJson {
    #[serde(default)]
    token_endpoint: Option<String>,
    #[serde(default)]
    authorize_endpoint: Option<String>,
    #[serde(default)]
    session_ttl_ms: Option<u64>,
    #[serde(default)]
    exchange_timeout_ms: Option<u64>,
    #[serde(default)]
    language_tag: Option<String>,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
enum OAuthControlReq {
    HasLiveSession,
    BeginSession,
    ValidateRedirect {
        uri: String,
    },
    MarkCallbackHandoff,
    DiscardSession {
        #[serde(default, rename = "sessionId")]
        session_id: Option<String>,
        #[serde(default, rename = "forDispose")]
        for_dispose: bool,
    },
    ConsumeForExchange {
        code: String,
    },
    BuildRefreshRequest {
        #[serde(rename = "refreshToken")]
        refresh_token: String,
    },
    ParseTokenResponse {
        #[serde(rename = "statusCode")]
        status_code: u16,
        body: String,
        #[serde(default, rename = "isRefresh")]
        is_refresh: bool,
    },
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
enum OAuthExecuteReq {
    ExchangeCode {
        code: String,
    },
    RefreshSession {
        #[serde(rename = "refreshToken")]
        refresh_token: String,
    },
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct OAuthTokenRequestJson {
    url: String,
    headers: Vec<(String, String)>,
    form_fields: Vec<(String, String)>,
}

impl From<OAuthTokenRequest> for OAuthTokenRequestJson {
    fn from(req: OAuthTokenRequest) -> Self {
        Self {
            url: req.url,
            headers: req.headers,
            form_fields: req.form_fields,
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct OAuthTokenResultJson {
    account_id: String,
    access_token: String,
    refresh_token: String,
    user_id: i64,
    name: String,
    mail_address: Option<String>,
    profile_image_url: Option<String>,
    is_premium: bool,
}

impl From<OAuthTokenResult> for OAuthTokenResultJson {
    fn from(res: OAuthTokenResult) -> Self {
        Self {
            account_id: res.account_id,
            access_token: res.credential.access_token,
            refresh_token: res.credential.refresh_token,
            user_id: res.profile.user_id,
            name: res.profile.name,
            mail_address: res.profile.mail_address,
            profile_image_url: res.profile.profile_image_url,
            is_premium: res.profile.is_premium,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ClientConfigJson {
    #[serde(default)]
    language_tag: Option<String>,
    #[serde(default)]
    request_timeout_ms: Option<u64>,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
enum ClientControlReq {
    CheckReadCooldown {
        #[serde(rename = "accountId")]
        account_id: String,
        #[serde(default, rename = "nowMs")]
        now_ms: Option<i64>,
    },
    #[serde(rename = "record_429")]
    Record429 {
        #[serde(rename = "accountId")]
        account_id: String,
        #[serde(default, rename = "retryAfterHeader")]
        retry_after_header: Option<String>,
        #[serde(default, rename = "nowMs")]
        now_ms: Option<i64>,
    },
    ApiHeaders {
        #[serde(default, rename = "accessToken")]
        access_token: Option<String>,
        #[serde(default, rename = "acceptLanguage")]
        accept_language: Option<String>,
        #[serde(default, rename = "nowMs")]
        now_ms: Option<i64>,
    },
    SanitizeErrorBody {
        #[serde(rename = "bodyUtf8")]
        body_utf8: String,
    },
}

fn parse_oauth_config(config_json: &str) -> Result<OAuthServiceConfig, PixivFfiError> {
    let parsed: OAuthConfigJson = serde_json::from_str(config_json).map_err(|e| PixivFfiError {
        kind: PixivFfiErrorKindDto::Format,
        status_code: None,
        retry_after_ms: None,
        message: format!("invalid oauth config JSON: {e}"),
    })?;
    let mut cfg = OAuthServiceConfig {
        token_endpoint: parsed.token_endpoint,
        authorize_endpoint: parsed.authorize_endpoint,
        ..OAuthServiceConfig::default()
    };
    if let Some(ms) = parsed.session_ttl_ms {
        cfg.session_ttl = Duration::from_millis(ms);
    }
    if let Some(ms) = parsed.exchange_timeout_ms {
        cfg.exchange_timeout = Duration::from_millis(ms);
    }
    if let Some(lang) = parsed.language_tag {
        cfg.language_tag = lang;
    }
    Ok(cfg)
}

fn parse_client_config(config_json: &str) -> Result<PixivHttpClientConfig, PixivFfiError> {
    let parsed: ClientConfigJson =
        serde_json::from_str(config_json).map_err(|e| PixivFfiError {
            kind: PixivFfiErrorKindDto::Format,
            status_code: None,
            retry_after_ms: None,
            message: format!("invalid client config JSON: {e}"),
        })?;
    let mut cfg = PixivHttpClientConfig::default();
    if let Some(lang) = parsed.language_tag {
        cfg.language_tag = lang;
    }
    if let Some(ms) = parsed.request_timeout_ms {
        cfg.request_timeout = Duration::from_millis(ms);
    }
    Ok(cfg)
}

fn to_json_string<T: Serialize>(value: &T) -> Result<String, PixivFfiError> {
    serde_json::to_string(value).map_err(|e| PixivFfiError {
        kind: PixivFfiErrorKindDto::Format,
        status_code: None,
        retry_after_ms: None,
        message: format!("serialization failed: {e}"),
    })
}

// ---------------------------------------------------------------------------
// 8 Public FRB Endpoints
// ---------------------------------------------------------------------------

#[frb(sync)]
pub fn pixiv_oauth_new(config_json: String) -> Result<NativeOAuthService, PixivFfiError> {
    let cfg = parse_oauth_config(&config_json)?;
    let svc = OAuthService::new(cfg, None)?;
    Ok(NativeOAuthService {
        inner: Arc::new(svc),
    })
}

#[frb(sync)]
pub fn pixiv_oauth_new_with_policy(
    config_json: String,
    policy: &NativeNetworkPolicy,
) -> Result<NativeOAuthService, PixivFfiError> {
    let cfg = parse_oauth_config(&config_json)?;
    let svc = OAuthService::with_policy(cfg, Arc::clone(&policy.inner))?;
    Ok(NativeOAuthService {
        inner: Arc::new(svc),
    })
}

#[frb(sync)]
pub fn pixiv_oauth_control_sync(
    service: &NativeOAuthService,
    request_json: String,
) -> Result<String, PixivFfiError> {
    let req: OAuthControlReq = serde_json::from_str(&request_json).map_err(|e| PixivFfiError {
        kind: PixivFfiErrorKindDto::Format,
        status_code: None,
        retry_after_ms: None,
        message: format!("invalid oauth control JSON: {e}"),
    })?;
    match req {
        OAuthControlReq::HasLiveSession => {
            to_json_string(&serde_json::json!({ "live": service.inner.has_live_session() }))
        }
        OAuthControlReq::BeginSession => {
            let res = service.inner.begin_session()?;
            to_json_string(&serde_json::json!({
                "authorizeUrl": res.authorize_url,
                "sessionId": res.session_id,
                "state": res.state,
            }))
        }
        OAuthControlReq::ValidateRedirect { uri } => match service.inner.validate_redirect(&uri) {
            RedirectDecision::Code { code, state } => to_json_string(&serde_json::json!({
                "kind": "code",
                "code": code,
                "state": state,
            })),
            RedirectDecision::Other => to_json_string(&serde_json::json!({ "kind": "other" })),
            RedirectDecision::Invalid(reason) => to_json_string(&serde_json::json!({
                "kind": "invalid",
                "reason": reason,
            })),
        },
        OAuthControlReq::MarkCallbackHandoff => {
            service.inner.mark_callback_handoff();
            Ok(r#"{"ok":true}"#.to_owned())
        }
        OAuthControlReq::DiscardSession {
            session_id,
            for_dispose,
        } => {
            service
                .inner
                .discard_session(session_id.as_deref(), for_dispose);
            Ok(r#"{"ok":true}"#.to_owned())
        }
        OAuthControlReq::ConsumeForExchange { code } => {
            let prepared = service.inner.consume_for_exchange(&code)?;
            to_json_string(&OAuthTokenRequestJson::from(prepared))
        }
        OAuthControlReq::BuildRefreshRequest { refresh_token } => {
            let prepared = service.inner.build_refresh_request(&refresh_token);
            to_json_string(&OAuthTokenRequestJson::from(prepared))
        }
        OAuthControlReq::ParseTokenResponse {
            status_code,
            body,
            is_refresh,
        } => {
            let parsed =
                OAuthService::parse_token_http_response(status_code, body.as_bytes(), is_refresh)?;
            to_json_string(&OAuthTokenResultJson::from(parsed))
        }
    }
}

pub async fn pixiv_oauth_execute(
    service: &NativeOAuthService,
    request_json: String,
    cancel_token: &NativeCancelToken,
) -> Result<String, PixivFfiError> {
    let req: OAuthExecuteReq = serde_json::from_str(&request_json).map_err(|e| PixivFfiError {
        kind: PixivFfiErrorKindDto::Format,
        status_code: None,
        retry_after_ms: None,
        message: format!("invalid oauth execute JSON: {e}"),
    })?;
    let cancel = Some(cancel_token.inner.clone());
    let token = match req {
        OAuthExecuteReq::ExchangeCode { code } => {
            service.inner.exchange_code(&code, cancel).await?
        }
        OAuthExecuteReq::RefreshSession { refresh_token } => {
            service
                .inner
                .refresh_session(&refresh_token, cancel)
                .await?
        }
    };
    to_json_string(&OAuthTokenResultJson::from(token))
}

#[frb(sync)]
pub fn pixiv_client_new(config_json: String) -> Result<NativePixivClient, PixivFfiError> {
    let cfg = parse_client_config(&config_json)?;
    let core = PixivClientCore::new(cfg, None, Arc::new(system_now_ms));
    Ok(NativePixivClient {
        inner: Arc::new(core),
    })
}

#[frb(sync)]
pub fn pixiv_client_new_with_policy(
    config_json: String,
    policy: &NativeNetworkPolicy,
) -> Result<NativePixivClient, PixivFfiError> {
    let cfg = parse_client_config(&config_json)?;
    let core = PixivClientCore::with_policy(cfg, Arc::clone(&policy.inner));
    Ok(NativePixivClient {
        inner: Arc::new(core),
    })
}

#[frb(sync)]
pub fn pixiv_client_control_sync(
    client: &NativePixivClient,
    request_json: String,
) -> Result<String, PixivFfiError> {
    let req: ClientControlReq = serde_json::from_str(&request_json).map_err(|e| PixivFfiError {
        kind: PixivFfiErrorKindDto::Format,
        status_code: None,
        retry_after_ms: None,
        message: format!("invalid client control JSON: {e}"),
    })?;
    match req {
        ClientControlReq::CheckReadCooldown { account_id, now_ms } => {
            let remaining = client.inner.check_read_cooldown(&account_id, now_ms);
            to_json_string(&serde_json::json!({ "remainingMs": remaining }))
        }
        ClientControlReq::Record429 {
            account_id,
            retry_after_header,
            now_ms,
        } => {
            let retry_ms =
                client
                    .inner
                    .record_429(&account_id, retry_after_header.as_deref(), now_ms);
            to_json_string(&serde_json::json!({ "retryAfterMs": retry_ms }))
        }
        ClientControlReq::ApiHeaders {
            access_token,
            accept_language,
            now_ms,
        } => {
            let headers = client.inner.api_headers(
                access_token.as_deref(),
                accept_language.as_deref(),
                now_ms,
            );
            to_json_string(&serde_json::json!({ "headers": headers }))
        }
        ClientControlReq::SanitizeErrorBody { body_utf8 } => {
            let detail = sanitize_error_body_detail(body_utf8.as_bytes());
            to_json_string(&serde_json::json!({ "detail": detail }))
        }
    }
}

pub async fn pixiv_client_execute(
    client: &NativePixivClient,
    request: PixivApiRequestDto,
    cancel_token: &NativeCancelToken,
) -> Result<PixivApiResponseDto, PixivFfiError> {
    let resp = client
        .inner
        .issue(
            &request.url,
            &request.method,
            request.body,
            request.content_type.as_deref(),
            &request.access_token,
            request.accept_language.as_deref(),
            Some(cancel_token.inner.clone()),
        )
        .await?;
    Ok(PixivApiResponseDto {
        status_code: resp.status_code,
        headers: resp
            .headers
            .into_iter()
            .map(|(name, value)| TransportHeaderDto { name, value })
            .collect(),
        body: resp.body,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pixiv_ffi_dtos_redact_tokens_queries_and_bodies() {
        let secret = "secret-bearer-token-999";
        let query_secret = "query-secret-abc";
        let req = PixivApiRequestDto {
            method: "POST".to_owned(),
            url: format!("https://app-api.pixiv.net/v2/illust/bookmark/add?token={query_secret}"),
            body: format!("token={secret}").into_bytes(),
            content_type: Some("application/x-www-form-urlencoded".to_owned()),
            access_token: secret.to_owned(),
            accept_language: Some("zh-CN".to_owned()),
        };
        let req_dbg = format!("{req:?}");
        assert!(!req_dbg.contains(secret));
        assert!(!req_dbg.contains(query_secret));
        assert!(req_dbg.contains("https://app-api.pixiv.net/v2/illust/bookmark/add"));

        let resp = PixivApiResponseDto {
            status_code: 200,
            headers: vec![TransportHeaderDto {
                name: "authorization".to_owned(),
                value: format!("Bearer {secret}"),
            }],
            body: secret.as_bytes().to_vec(),
        };
        let resp_dbg = format!("{resp:?}");
        assert!(!resp_dbg.contains(secret));
        assert!(!resp_dbg.contains("Bearer"));

        let oauth_local = PixivFfiError::from(OAuthError::local_network_blocked("nas.local"));
        assert_eq!(oauth_local.kind, PixivFfiErrorKindDto::LocalNetworkBlocked);
        assert_eq!(oauth_local.message, "nas.local");
        let api_disposed = PixivFfiError::from(PixivApiError::PolicyDisposed);
        assert_eq!(api_disposed.kind, PixivFfiErrorKindDto::Disposed);
    }

    #[test]
    fn client_control_sync_parses_record_429_and_cooldown_ops() {
        let client = pixiv_client_new("{}".to_owned()).expect("client");
        let rec = pixiv_client_control_sync(
            &client,
            r#"{"op":"record_429","accountId":"100","retryAfterHeader":"7","nowMs":1000}"#
                .to_owned(),
        )
        .expect("record_429");
        assert!(rec.contains("7000"));
        let rem = pixiv_client_control_sync(
            &client,
            r#"{"op":"check_read_cooldown","accountId":"100","nowMs":3000}"#.to_owned(),
        )
        .expect("check_read_cooldown");
        assert!(rem.contains("5000"));
    }
}
