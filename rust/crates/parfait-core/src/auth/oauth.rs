//! OAuth response parsing and auth-failure classification (`NET-08`).

use std::fmt;

use serde_json::Value;

/// Per-account OAuth tokens and optional web session cookie.
///
/// `Debug` intentionally redacts all secret fields (`ERR-06`).
#[derive(Clone, PartialEq, Eq)]
pub struct CredentialRecord {
    pub access_token: String,
    pub refresh_token: String,
    pub cookie: Option<String>,
}

impl fmt::Debug for CredentialRecord {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("CredentialRecord")
            .field("access_token", &"<redacted>")
            .field("refresh_token", &"<redacted>")
            .field("has_cookie", &self.cookie.is_some())
            .finish()
    }
}

/// Returns true for HTTP responses that must trigger single-flight token refresh (`NET-08`).
///
/// Pixiv App API signals expired access tokens with `401`, except endpoints like
/// `/v1/illust/recommended` which return `400` with an `invalid_grant` body.
/// Plain `400` bodies without `invalid_grant` are parameter errors and never refresh.
pub fn is_auth_failure(status_code: u16, body: &[u8]) -> bool {
    if status_code == 401 {
        return true;
    }
    if status_code != 400 {
        return false;
    }
    std::str::from_utf8(body).is_ok_and(|s| s.contains("invalid_grant"))
}

/// Whether an OAuth token endpoint HTTP status rejects the credential itself
/// (4xx other than 408 Request Timeout and 429 Too Many Requests).
pub const fn oauth_status_rejects_credential(status_code: Option<u16>) -> bool {
    match status_code {
        Some(code) => code >= 400 && code < 500 && code != 408 && code != 429,
        None => false,
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OAuthUserProfile {
    pub user_id: i64,
    pub name: String,
    pub mail_address: Option<String>,
    pub profile_image_url: Option<String>,
    pub is_premium: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OAuthTokenResult {
    pub account_id: String,
    pub credential: CredentialRecord,
    pub profile: OAuthUserProfile,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OAuthParseError(pub String);

impl fmt::Display for OAuthParseError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for OAuthParseError {}

/// Parses Pixiv's `/auth/token` JSON payload into [`OAuthTokenResult`].
pub fn parse_oauth_token_response(body: &[u8]) -> Result<OAuthTokenResult, OAuthParseError> {
    let root: Value = serde_json::from_slice(body)
        .map_err(|_| OAuthParseError("token response is not valid JSON".to_owned()))?;
    let obj = root
        .as_object()
        .ok_or_else(|| OAuthParseError("token response is not a JSON object".to_owned()))?;

    let access_token = obj
        .get("access_token")
        .and_then(Value::as_str)
        .ok_or_else(|| OAuthParseError("token response missing tokens".to_owned()))?;
    let refresh_token = obj
        .get("refresh_token")
        .and_then(Value::as_str)
        .ok_or_else(|| OAuthParseError("token response missing tokens".to_owned()))?;

    let user = obj
        .get("user")
        .and_then(Value::as_object)
        .ok_or_else(|| OAuthParseError("token response missing user".to_owned()))?;

    let user_id = match user.get("id") {
        Some(Value::Number(n)) => n.as_i64(),
        Some(Value::String(s)) => s.parse::<i64>().ok(),
        _ => None,
    }
    .ok_or_else(|| OAuthParseError("token response user is incomplete".to_owned()))?;

    let name = user
        .get("name")
        .and_then(Value::as_str)
        .ok_or_else(|| OAuthParseError("token response user is incomplete".to_owned()))?;

    let mail_address = user
        .get("mail_address")
        .and_then(Value::as_str)
        .map(str::to_owned);
    let profile_image_url = user
        .get("profile_image_urls")
        .and_then(Value::as_object)
        .and_then(|urls| urls.get("px_170x170"))
        .and_then(Value::as_str)
        .map(str::to_owned);
    let is_premium = user.get("is_premium").and_then(Value::as_bool) == Some(true);

    Ok(OAuthTokenResult {
        account_id: user_id.to_string(),
        credential: CredentialRecord {
            access_token: access_token.to_owned(),
            refresh_token: refresh_token.to_owned(),
            cookie: None,
        },
        profile: OAuthUserProfile {
            user_id,
            name: name.to_owned(),
            mail_address,
            profile_image_url,
            is_premium,
        },
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn classifies_401_and_400_invalid_grant_only() {
        assert!(is_auth_failure(401, b""));
        assert!(is_auth_failure(
            400,
            br#"{"error":{"message":"Error occurred at the OAuth process. invalid_grant"}}"#
        ));
        assert!(!is_auth_failure(400, br#"{"error":"bad parameter"}"#));
        assert!(!is_auth_failure(400, &[0xff, 0xfe]));
        assert!(!is_auth_failure(403, b"invalid_grant"));
        assert!(!is_auth_failure(500, b"invalid_grant"));
    }

    #[test]
    fn classifies_credential_rejecting_oauth_statuses() {
        assert!(oauth_status_rejects_credential(Some(400)));
        assert!(oauth_status_rejects_credential(Some(401)));
        assert!(oauth_status_rejects_credential(Some(403)));
        assert!(!oauth_status_rejects_credential(Some(408)));
        assert!(!oauth_status_rejects_credential(Some(429)));
        assert!(!oauth_status_rejects_credential(Some(500)));
        assert!(!oauth_status_rejects_credential(None));
    }

    #[test]
    fn parses_oauth_token_response_string_or_int_user_id() {
        let body = br#"{
            "access_token": "tok-a",
            "refresh_token": "tok-r",
            "user": {
                "id": "100",
                "name": "tester",
                "mail_address": "t@example.com",
                "profile_image_urls": { "px_170x170": "https://img/170.jpg" },
                "is_premium": true
            }
        }"#;
        let parsed = parse_oauth_token_response(body).unwrap();
        assert_eq!(parsed.account_id, "100");
        assert_eq!(parsed.profile.user_id, 100);
        assert_eq!(parsed.profile.name, "tester");
        assert_eq!(
            parsed.profile.mail_address.as_deref(),
            Some("t@example.com")
        );
        assert_eq!(
            parsed.profile.profile_image_url.as_deref(),
            Some("https://img/170.jpg")
        );
        assert!(parsed.profile.is_premium);
    }

    #[test]
    fn credential_record_debug_redacts_secrets() {
        let record = CredentialRecord {
            access_token: "super-secret-access".to_owned(),
            refresh_token: "super-secret-refresh".to_owned(),
            cookie: Some("PHPSESSID=123_secret".to_owned()),
        };
        let rendered = format!("{record:?}");
        assert!(!rendered.contains("super-secret-access"));
        assert!(!rendered.contains("super-secret-refresh"));
        assert!(!rendered.contains("PHPSESSID"));
        assert!(!rendered.contains("123_secret"));
        assert!(rendered.contains("<redacted>"));
        assert!(rendered.contains("has_cookie: true"));
    }
}
