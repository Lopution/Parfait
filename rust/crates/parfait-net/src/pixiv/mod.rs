//! Flutter-free Pixiv authentication and App API client core:
//! - [`TokenRefreshGate`]: per-account single-flight refresh coordinator with
//!   stale-token deduplication and waiter cancellation isolation.
//! - [`OAuthService`]: strict `oauth.secure.pixiv.net` PKCE session lifecycle,
//!   `X-Client-Time`/`X-Client-Hash` signing, and token exchange/refresh.
//! - [`PixivHttpClient`]: centralized headers, GET in-flight coalescing keyed by
//!   `(url, token, accept_language)`, per-account 429 cooldowns (`NET-09`),
//!   401/400-`invalid_grant` single-flight refresh + `allow_auth_replay` (`NET-06`),
//!   and redacted `Debug` (`NET-13`).

pub mod client;
pub mod oauth;
pub mod refresh_gate;

use std::fmt;
use std::future::Future;
use std::pin::Pin;
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use md5::{Digest, Md5};
use parfait_core::net::destination::{NetworkFailureKind, PixivDestinationPurpose};
pub use parfait_core::net::identity::{
    APP_OS as PIXIV_APP_OS, APP_OS_VERSION as PIXIV_APP_OS_VERSION,
    APP_VERSION as PIXIV_APP_VERSION, CLIENT_ID as PIXIV_CLIENT_ID,
    CLIENT_SECRET as PIXIV_CLIENT_SECRET, OAUTH_REDIRECT_URI as PIXIV_OAUTH_REDIRECT_URI,
    OAUTH_TOKEN_ENDPOINT as PIXIV_OAUTH_TOKEN_ENDPOINT, USER_AGENT as PIXIV_USER_AGENT,
    WEB_LOGIN_ENDPOINT as PIXIV_WEB_LOGIN_ENDPOINT,
};
use tokio_util::sync::CancellationToken;

use crate::policy::{ParfaitNetworkPolicy, PolicyError, PolicyHttpRequest};

pub use client::{
    validate_post_response_json, PixivApiError, PixivAuthSession, PixivClientCore, PixivHttpClient,
    PixivHttpClientConfig, PixivMultipartPart, PixivPostValidationError,
};
pub use oauth::{
    OAuthBeginResult, OAuthError, OAuthErrorKind, OAuthService, OAuthServiceConfig,
    OAuthTokenRequest, RedirectDecision,
};
pub use refresh_gate::{RefreshCancelled, RefreshFailure, RefreshOutcome, TokenRefreshGate};

/// Standard Pixiv Android `X-Client-Hash` MD5 salt (`md5(X-Client-Time + salt)`).
pub const PIXIV_HASH_SECRET: &str =
    "28c1fdd170a5204386cb1313c7077b34f83e4aaf4aa829ce78c231e05b0bae2c"; // gitleaks:allow
pub const DEFAULT_LANGUAGE_TAG: &str = "zh-CN";

pub type BoxFuture<'a, T> = Pin<Box<dyn Future<Output = T> + Send + 'a>>;

/// Formats a Unix epoch timestamp (milliseconds) as UTC RFC 3339 (`YYYY-MM-DDTHH:MM:SS+00:00`).
pub fn format_rfc3339_utc(now_ms: i64) -> String {
    let secs = now_ms.div_euclid(1000);
    let days = secs.div_euclid(86_400);
    let rem = secs.rem_euclid(86_400);
    let hour = rem / 3600;
    let minute = (rem % 3600) / 60;
    let second = rem % 60;
    let (year, month, day) = civil_from_days(days);
    format!("{year:04}-{month:02}-{day:02}T{hour:02}:{minute:02}:{second:02}+00:00")
}

/// Howard Hinnant's civil-from-days algorithm (days since 1970-01-01).
fn civil_from_days(z: i64) -> (i64, u32, u32) {
    let z = z + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
    let y = (yoe as i64) + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = if m <= 2 { y + 1 } else { y };
    (year, m as u32, d as u32)
}

/// Computes Pixiv's `X-Client-Hash = md5(client_time + PIXIV_HASH_SECRET)` as lowercase hex.
pub fn compute_client_hash(client_time: &str) -> String {
    let mut hasher = Md5::new();
    hasher.update(client_time.as_bytes());
    hasher.update(PIXIV_HASH_SECRET.as_bytes());
    let digest = hasher.finalize();
    let mut hex = String::with_capacity(32);
    for byte in digest {
        use std::fmt::Write as _;
        let _ = write!(&mut hex, "{byte:02x}");
    }
    hex
}

/// Builds centralized Pixiv OAuth headers (never carries a bearer token).
pub fn pixiv_oauth_headers(language_tag: &str, now_ms: i64) -> Vec<(String, String)> {
    let client_time = format_rfc3339_utc(now_ms);
    let client_hash = compute_client_hash(&client_time);
    vec![
        ("User-Agent".to_owned(), PIXIV_USER_AGENT.to_owned()),
        ("App-OS".to_owned(), PIXIV_APP_OS.to_owned()),
        ("App-OS-Version".to_owned(), PIXIV_APP_OS_VERSION.to_owned()),
        ("App-Version".to_owned(), PIXIV_APP_VERSION.to_owned()),
        ("Accept-Language".to_owned(), language_tag.to_owned()),
        ("X-Client-Time".to_owned(), client_time),
        ("X-Client-Hash".to_owned(), client_hash),
    ]
}

/// Builds centralized Pixiv App API headers, optionally carrying a bearer token.
pub fn pixiv_api_headers(
    language_tag: &str,
    access_token: Option<&str>,
    now_ms: i64,
) -> Vec<(String, String)> {
    let mut headers = pixiv_oauth_headers(language_tag, now_ms);
    if let Some(token) = access_token {
        headers.push(("Authorization".to_owned(), format!("Bearer {token}")));
    }
    headers
}

/// Encodes `application/x-www-form-urlencoded` form fields cleanly.
pub fn form_urlencode(fields: &[(&str, &str)]) -> Vec<u8> {
    let mut out = String::new();
    for (idx, (k, v)) in fields.iter().enumerate() {
        if idx > 0 {
            out.push('&');
        }
        push_form_component(&mut out, k);
        out.push('=');
        push_form_component(&mut out, v);
    }
    out.into_bytes()
}

fn push_form_component(out: &mut String, input: &str) {
    for &b in input.as_bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char);
            }
            b' ' => out.push('+'),
            _ => {
                use std::fmt::Write as _;
                let _ = write!(out, "%{b:02X}");
            }
        }
    }
}

/// Builds a `multipart/form-data` body from fields and binary file parts.
pub fn build_multipart_body(
    boundary: &str,
    fields: &[(String, String)],
    files: &[PixivMultipartPart],
) -> Vec<u8> {
    let mut buf = Vec::new();
    for (name, value) in fields {
        buf.extend_from_slice(
            format!(
                "--{boundary}\r\nContent-Disposition: form-data; name=\"{name}\"\r\n\r\n{value}\r\n"
            )
            .as_bytes(),
        );
    }
    for file in files {
        buf.extend_from_slice(
            format!(
                "--{boundary}\r\nContent-Disposition: form-data; name=\"{}\"; filename=\"{}\"\r\nContent-Type: {}\r\n\r\n",
                file.name, file.filename, file.content_type
            )
            .as_bytes(),
        );
        buf.extend_from_slice(&file.bytes);
        buf.extend_from_slice(b"\r\n");
    }
    buf.extend_from_slice(format!("--{boundary}--\r\n").as_bytes());
    buf
}

/// Sanitizes a non-2xx API response body snippet for diagnostics (`NET-13`):
/// strips ASCII control characters, trims, and clamps to 200 characters.
pub fn sanitize_error_body_detail(body: &[u8]) -> Option<String> {
    let text = std::str::from_utf8(body).ok()?;
    if text.is_empty() {
        return None;
    }
    let sanitized: String = text
        .chars()
        .map(|c| if (c as u32) <= 0x1f { ' ' } else { c })
        .collect();
    let trimmed = sanitized.trim();
    if trimmed.is_empty() {
        return None;
    }
    if trimmed.chars().count() <= 200 {
        Some(trimmed.to_owned())
    } else {
        let prefix: String = trimmed.chars().take(200).collect();
        Some(format!("{prefix}…"))
    }
}

pub fn system_now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as i64
}

pub(crate) fn system_now_us() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_micros() as i64
}

/// Raw buffered HTTP response returned by [`PixivHttpTransport`].
/// `Debug` redacts headers and body so secrets can never enter logs (`NET-13`).
#[derive(Clone, PartialEq, Eq)]
pub struct PixivRawResponse {
    pub status_code: u16,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

impl PixivRawResponse {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case(name))
            .map(|(_, v)| v.as_str())
    }
}

impl fmt::Debug for PixivRawResponse {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PixivRawResponse")
            .field("status_code", &self.status_code)
            .field("header_count", &self.headers.len())
            .field("body_len", &self.body.len())
            .finish()
    }
}

/// Transport error raised by [`PixivHttpTransport`] (`NET-13` redacted).
#[derive(Clone, PartialEq, Eq)]
pub enum PixivTransportError {
    Timeout,
    Cancelled,
    DestinationNotAllowed(PixivDestinationPurpose),
    LocalNetworkBlocked(String),
    PolicyDisposed,
    Redirect(u16),
    Network(NetworkFailureKind, String),
}

impl fmt::Debug for PixivTransportError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Timeout => f.write_str("Timeout"),
            Self::Cancelled => f.write_str("Cancelled"),
            Self::DestinationNotAllowed(p) => {
                f.debug_tuple("DestinationNotAllowed").field(p).finish()
            }
            Self::LocalNetworkBlocked(host) => {
                f.debug_tuple("LocalNetworkBlocked").field(host).finish()
            }
            Self::PolicyDisposed => f.write_str("PolicyDisposed"),
            Self::Redirect(code) => f.debug_tuple("Redirect").field(code).finish(),
            Self::Network(kind, _) => f
                .debug_tuple("Network")
                .field(kind)
                .field(&"<redacted>")
                .finish(),
        }
    }
}

impl fmt::Display for PixivTransportError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Timeout => f.write_str("request timed out"),
            Self::Cancelled => f.write_str("request cancelled"),
            Self::DestinationNotAllowed(p) => write!(f, "destination not allowed for {p:?}"),
            Self::LocalNetworkBlocked(host) => write!(f, "local network access blocked for {host}"),
            Self::PolicyDisposed => f.write_str("network policy is disposed"),
            Self::Redirect(code) => write!(f, "unexpected redirect HTTP {code}"),
            Self::Network(kind, _) => write!(f, "network error ({kind:?})"),
        }
    }
}

impl std::error::Error for PixivTransportError {}

/// Request payload passed to [`PixivHttpTransport`].
/// `Debug` redacts all headers and body bytes (`NET-13`).
#[derive(Clone)]
pub struct PixivRawRequest {
    pub method: String,
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

impl fmt::Debug for PixivRawRequest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PixivRawRequest")
            .field("method", &self.method)
            .field("header_count", &self.headers.len())
            .field("body_len", &self.body.len())
            .finish()
    }
}

/// Pluggable async transport boundary for [`OAuthService`] and [`PixivHttpClient`].
pub trait PixivHttpTransport: Send + Sync {
    fn send(
        &self,
        request: PixivRawRequest,
        timeout: Duration,
        cancel: Option<CancellationToken>,
    ) -> BoxFuture<'_, Result<PixivRawResponse, PixivTransportError>>;
}

/// Production [`PixivHttpTransport`] backed directly by [`ParfaitNetworkPolicy`].
pub struct PolicyPixivTransport {
    policy: Arc<ParfaitNetworkPolicy>,
    purpose: PixivDestinationPurpose,
}

impl PolicyPixivTransport {
    pub fn new(policy: Arc<ParfaitNetworkPolicy>, purpose: PixivDestinationPurpose) -> Self {
        Self { policy, purpose }
    }
}

impl PixivHttpTransport for PolicyPixivTransport {
    fn send(
        &self,
        request: PixivRawRequest,
        timeout: Duration,
        cancel: Option<CancellationToken>,
    ) -> BoxFuture<'_, Result<PixivRawResponse, PixivTransportError>> {
        let policy = Arc::clone(&self.policy);
        let purpose = self.purpose;
        Box::pin(async move {
            let token = cancel.unwrap_or_default();
            if token.is_cancelled() {
                return Err(PixivTransportError::Cancelled);
            }
            let child = token.child_token();
            let req = PolicyHttpRequest {
                purpose,
                method: request.method,
                url: request.url,
                headers: request.headers,
                body: request.body,
                background: false,
                pin: None,
                track: None,
            };
            let fut = policy.execute_buffered_keep_side_effects(req, Some(child.clone()));
            let timed = tokio::time::timeout(timeout, fut);
            let res = tokio::select! {
                biased;
                _ = token.cancelled() => {
                    child.cancel();
                    return Err(PixivTransportError::Cancelled);
                }
                out = timed => match out {
                    Ok(r) => r,
                    Err(_) => {
                        child.cancel();
                        return Err(PixivTransportError::Timeout);
                    }
                }
            };
            match res {
                Ok((response, _route)) => Ok(PixivRawResponse {
                    status_code: response.status_code,
                    headers: response.headers,
                    body: response.body,
                }),
                Err(PolicyError::Disposed) => Err(PixivTransportError::PolicyDisposed),
                Err(PolicyError::DestinationNotAllowed(p)) => {
                    Err(PixivTransportError::DestinationNotAllowed(p))
                }
                Err(PolicyError::LocalNetworkBlocked(host)) => {
                    Err(PixivTransportError::LocalNetworkBlocked(host))
                }
                Err(PolicyError::Redirect(code)) => Err(PixivTransportError::Redirect(code)),
                Err(PolicyError::Transport(NetworkFailureKind::Cancelled, _)) => {
                    Err(PixivTransportError::Cancelled)
                }
                Err(PolicyError::Transport(NetworkFailureKind::Timeout, _)) => {
                    Err(PixivTransportError::Timeout)
                }
                Err(other) => Err(PixivTransportError::Network(
                    other.failure_kind(),
                    other.to_string(),
                )),
            }
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn formats_rfc3339_utc_and_computes_deterministic_client_hash() {
        let formatted = format_rfc3339_utc(1_700_000_000_000);
        assert_eq!(formatted, "2023-11-14T22:13:20+00:00");
        let hash = compute_client_hash(&formatted);
        assert_eq!(hash.len(), 32);
        assert!(hash.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')));
        assert_eq!(hash, compute_client_hash(&formatted));

        // Leap day sanity check: 2024-02-29T00:00:00+00:00 = 1709164800s.
        assert_eq!(
            format_rfc3339_utc(1_709_164_800_000),
            "2024-02-29T00:00:00+00:00"
        );
    }

    #[test]
    fn headers_include_signing_and_oauth_omits_bearer() {
        let oauth = pixiv_oauth_headers("ja", 1_700_000_000_000);
        assert!(oauth
            .iter()
            .any(|(k, v)| k == "Accept-Language" && v == "ja"));
        assert!(oauth.iter().any(|(k, _)| k == "X-Client-Time"));
        assert!(oauth.iter().any(|(k, _)| k == "X-Client-Hash"));
        assert!(!oauth
            .iter()
            .any(|(k, _)| k.eq_ignore_ascii_case("authorization")));

        let api = pixiv_api_headers("zh-CN", Some("secret-tok"), 1_700_000_000_000);
        assert!(api
            .iter()
            .any(|(k, v)| k == "Authorization" && v == "Bearer secret-tok"));
    }

    #[test]
    fn raw_request_and_response_debug_redact_secrets() {
        let req = PixivRawRequest {
            method: "POST".to_owned(),
            url: "https://oauth.secure.pixiv.net/auth/token".to_owned(),
            headers: vec![("Authorization".to_owned(), "Bearer super-secret".to_owned())],
            body: b"refresh_token=top-secret-refresh".to_vec(),
        };
        let resp = PixivRawResponse {
            status_code: 200,
            headers: vec![(
                "set-cookie".to_owned(),
                "PHPSESSID=secret-cookie".to_owned(),
            )],
            body: br#"{"access_token":"top-secret-access"}"#.to_vec(),
        };
        let rendered = format!("{req:?} {resp:?}");
        for secret in [
            "super-secret",
            "top-secret-refresh",
            "secret-cookie",
            "top-secret-access",
            "Bearer",
        ] {
            assert!(!rendered.contains(secret), "leaked {secret}: {rendered}");
        }
    }
}
