//! Versioned v2 account-transfer envelope codec and clipboard paste parser.
//!
//! Secret fields are redacted from `Debug`/`Display` (`NET-13`, `ERR-06`).

use std::fmt;

use base64::{engine::general_purpose::STANDARD, Engine as _};
use serde::Serialize;
use serde_json::Value;
use sha2::{Digest, Sha256};

pub const CURRENT_VERSION: u32 = 2;
pub const CURRENT_PAYLOAD_TYPE: &str = "pixiv-account-transfer";
pub const MAX_ENCODED_LENGTH: usize = 32 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TransferError {
    Corrupt,
}

impl fmt::Display for TransferError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Corrupt => write!(f, "clipboard data is not a transfer envelope"),
        }
    }
}

impl std::error::Error for TransferError {}

#[derive(Clone, PartialEq, Eq)]
pub struct TransferAccountPayload {
    pub account_id: String,
    pub user_id: i64,
    pub access_token: String,
    pub refresh_token: String,
    pub cookie: Option<String>,
}

impl fmt::Debug for TransferAccountPayload {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("TransferAccountPayload")
            .field("account_id", &self.account_id)
            .field("user_id", &self.user_id)
            .field("access_token", &"<redacted>")
            .field("refresh_token", &"<redacted>")
            .field("has_cookie", &self.cookie.is_some())
            .finish()
    }
}

#[derive(Clone, PartialEq, Eq)]
pub struct TransferEnvelope {
    pub version: u32,
    pub payload_type: String,
    pub payload: TransferAccountPayload,
    pub checksum: String,
}

impl fmt::Debug for TransferEnvelope {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("TransferEnvelope")
            .field("version", &self.version)
            .field("payload_type", &self.payload_type)
            .finish()
    }
}

impl fmt::Display for TransferEnvelope {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "TransferEnvelope(version: {}, type: {})",
            self.version, self.payload_type
        )
    }
}

#[derive(Serialize)]
struct WireCredential<'a> {
    #[serde(rename = "accessToken")]
    access_token: &'a str,
    #[serde(rename = "refreshToken")]
    refresh_token: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    cookie: Option<&'a str>,
}

#[derive(Serialize)]
struct WirePayload<'a> {
    #[serde(rename = "accountId")]
    account_id: &'a str,
    #[serde(rename = "userId")]
    user_id: i64,
    credential: WireCredential<'a>,
}

#[derive(Serialize)]
struct WireUnsignedEnvelope<'a> {
    version: u32,
    #[serde(rename = "payloadType")]
    payload_type: &'a str,
    payload: WirePayload<'a>,
}

#[derive(Serialize)]
struct WireSignedEnvelope<'a> {
    version: u32,
    #[serde(rename = "payloadType")]
    payload_type: &'a str,
    payload: WirePayload<'a>,
    checksum: &'a str,
}

impl TransferEnvelope {
    pub fn create(payload: TransferAccountPayload) -> Self {
        let checksum = compute_checksum(CURRENT_VERSION, CURRENT_PAYLOAD_TYPE, &payload);
        Self {
            version: CURRENT_VERSION,
            payload_type: CURRENT_PAYLOAD_TYPE.to_owned(),
            payload,
            checksum,
        }
    }

    pub fn encode(&self) -> String {
        let signed = WireSignedEnvelope {
            version: self.version,
            payload_type: &self.payload_type,
            payload: wire_payload(&self.payload),
            checksum: &self.checksum,
        };
        let json = serde_json::to_string(&signed).expect("serializing transfer envelope");
        STANDARD.encode(json.as_bytes())
    }

    #[optimize(size)]
    pub fn parse(encoded: &str) -> Result<Self, TransferError> {
        if encoded.is_empty() || encoded.len() > MAX_ENCODED_LENGTH {
            return Err(TransferError::Corrupt);
        }
        let decoded_bytes = STANDARD
            .decode(encoded)
            .map_err(|_| TransferError::Corrupt)?;
        let json_str = std::str::from_utf8(&decoded_bytes).map_err(|_| TransferError::Corrupt)?;
        let root: Value = serde_json::from_str(json_str).map_err(|_| TransferError::Corrupt)?;
        let obj = root.as_object().ok_or(TransferError::Corrupt)?;

        if obj.get("version").and_then(Value::as_u64) != Some(u64::from(CURRENT_VERSION))
            || obj.get("payloadType").and_then(Value::as_str) != Some(CURRENT_PAYLOAD_TYPE)
        {
            return Err(TransferError::Corrupt);
        }

        let payload_obj = obj
            .get("payload")
            .and_then(Value::as_object)
            .ok_or(TransferError::Corrupt)?;
        let cred_obj = payload_obj
            .get("credential")
            .and_then(Value::as_object)
            .ok_or(TransferError::Corrupt)?;

        let account_id = payload_obj
            .get("accountId")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .ok_or(TransferError::Corrupt)?;
        let user_id = payload_obj
            .get("userId")
            .and_then(Value::as_i64)
            .ok_or(TransferError::Corrupt)?;
        let access_token = cred_obj
            .get("accessToken")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .ok_or(TransferError::Corrupt)?;
        let refresh_token = cred_obj
            .get("refreshToken")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .ok_or(TransferError::Corrupt)?;
        let cookie = match cred_obj.get("cookie") {
            None | Some(Value::Null) => None,
            Some(Value::String(s)) => Some(s.clone()),
            Some(_) => return Err(TransferError::Corrupt),
        };

        let envelope = Self::create(TransferAccountPayload {
            account_id: account_id.to_owned(),
            user_id,
            access_token: access_token.to_owned(),
            refresh_token: refresh_token.to_owned(),
            cookie,
        });

        let raw_checksum = obj
            .get("checksum")
            .and_then(Value::as_str)
            .ok_or(TransferError::Corrupt)?;
        if raw_checksum != envelope.checksum {
            return Err(TransferError::Corrupt);
        }
        Ok(envelope)
    }
}

fn wire_payload(payload: &TransferAccountPayload) -> WirePayload<'_> {
    WirePayload {
        account_id: &payload.account_id,
        user_id: payload.user_id,
        credential: WireCredential {
            access_token: &payload.access_token,
            refresh_token: &payload.refresh_token,
            cookie: payload.cookie.as_deref(),
        },
    }
}

fn compute_checksum(version: u32, payload_type: &str, payload: &TransferAccountPayload) -> String {
    let unsigned = WireUnsignedEnvelope {
        version,
        payload_type,
        payload: wire_payload(payload),
    };
    let json = serde_json::to_string(&unsigned).expect("serializing unsigned envelope");
    let digest = Sha256::digest(json.as_bytes());
    let mut hex = String::with_capacity(64);
    for b in digest {
        use std::fmt::Write as _;
        let _ = write!(&mut hex, "{b:02x}");
    }
    hex
}

/// Recognized account-transfer input parsed from clipboard or manual paste.
#[derive(Clone, PartialEq, Eq)]
pub enum ParsedTransferInput {
    Envelope(TransferEnvelope),
    RefreshToken(String),
}

impl fmt::Debug for ParsedTransferInput {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Envelope(env) => f.debug_tuple("Envelope").field(env).finish(),
            Self::RefreshToken(_) => f.debug_tuple("RefreshToken").field(&"<redacted>").finish(),
        }
    }
}

/// Whether `raw` matches a bare Pixiv OAuth `refresh_token` shape (40–64
/// URL-safe base64 characters without whitespace or delimiters).
pub fn is_bare_pixiv_refresh_token(raw: &str) -> bool {
    let trimmed = raw.trim();
    (40..=64).contains(&trimmed.len())
        && trimmed
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
}

fn extract_json_refresh_token(node: &Value, depth: u8) -> Option<String> {
    if depth > 3 {
        return None;
    }
    let obj = node.as_object()?;
    for key in ["refresh_token", "refreshToken"] {
        if let Some(s) = obj.get(key).and_then(Value::as_str) {
            if is_bare_pixiv_refresh_token(s) {
                return Some(s.trim().to_owned());
            }
        }
    }
    for nested_key in ["response", "credential", "payload", "data"] {
        if let Some(child) = obj.get(nested_key) {
            if let Some(found) = extract_json_refresh_token(child, depth + 1) {
                return Some(found);
            }
        }
    }
    None
}

/// Parses Parfait v2 [`TransferEnvelope`] strings, peer JSON credential exports
/// (`refresh_token` / `refreshToken`), or bare Pixiv `refresh_token` strings.
pub fn parse_transfer_input(raw: &str) -> Result<ParsedTransferInput, TransferError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.len() > MAX_ENCODED_LENGTH {
        return Err(TransferError::Corrupt);
    }
    if let Ok(envelope) = TransferEnvelope::parse(trimmed) {
        return Ok(ParsedTransferInput::Envelope(envelope));
    }
    if trimmed.starts_with('{') {
        if let Ok(decoded) = serde_json::from_str::<Value>(trimmed) {
            if let Some(token) = extract_json_refresh_token(&decoded, 0) {
                return Ok(ParsedTransferInput::RefreshToken(token));
            }
        }
    }
    if is_bare_pixiv_refresh_token(trimmed) {
        return Ok(ParsedTransferInput::RefreshToken(trimmed.to_owned()));
    }
    Err(TransferError::Corrupt)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_payload(cookie: Option<&str>) -> TransferAccountPayload {
        TransferAccountPayload {
            account_id: "42".to_owned(),
            user_id: 42,
            access_token: "access-token-for-test-only".to_owned(),
            refresh_token: "refresh-token-for-test-only".to_owned(),
            cookie: cookie.map(str::to_owned),
        }
    }

    #[test]
    fn round_trips_envelope_with_and_without_cookie_and_redacts_secrets() {
        for cookie in [Some("cookie-for-test-only"), None] {
            let env = TransferEnvelope::create(sample_payload(cookie));
            let encoded = env.encode();
            let parsed = TransferEnvelope::parse(&encoded).unwrap();
            assert_eq!(parsed, env);

            let display = format!("{env}");
            assert!(display.contains("TransferEnvelope"));
            assert!(!display.contains("access-token-for-test-only"));
            assert!(!display.contains("refresh-token-for-test-only"));
            assert!(!display.contains("cookie-for-test-only"));

            let debug = format!("{:?}", env.payload);
            assert!(!debug.contains("access-token-for-test-only"));
            assert!(!debug.contains("refresh-token-for-test-only"));
            assert!(!debug.contains("cookie-for-test-only"));
        }
    }

    #[test]
    fn rejects_corrupt_tampered_oversized_and_unknown_version_envelopes() {
        let env = TransferEnvelope::create(sample_payload(Some("c")));
        let encoded = env.encode();

        assert_eq!(TransferEnvelope::parse(""), Err(TransferError::Corrupt));
        assert_eq!(
            TransferEnvelope::parse("not base64"),
            Err(TransferError::Corrupt)
        );
        assert_eq!(
            TransferEnvelope::parse(&"A".repeat(MAX_ENCODED_LENGTH + 1)),
            Err(TransferError::Corrupt)
        );
        assert_eq!(
            TransferEnvelope::parse(&encoded[..encoded.len() - 8]),
            Err(TransferError::Corrupt)
        );

        // Tamper payload without recomputing checksum.
        let mut json: Value = serde_json::from_slice(&STANDARD.decode(&encoded).unwrap()).unwrap();
        json["payload"]["accountId"] = Value::String("43".to_owned());
        let tampered = STANDARD.encode(serde_json::to_string(&json).unwrap());
        assert_eq!(
            TransferEnvelope::parse(&tampered),
            Err(TransferError::Corrupt)
        );

        // Wrong version fails.
        json["version"] = Value::from(CURRENT_VERSION + 1);
        let bad_ver = STANDARD.encode(serde_json::to_string(&json).unwrap());
        assert_eq!(
            TransferEnvelope::parse(&bad_ver),
            Err(TransferError::Corrupt)
        );
    }

    #[test]
    fn parses_peer_json_and_bare_refresh_tokens() {
        let bare = "A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8S9t0U1v2";
        assert!(is_bare_pixiv_refresh_token(bare));
        assert!(!is_bare_pixiv_refresh_token("short"));
        assert_eq!(
            parse_transfer_input(&format!("  {bare}  ")).unwrap(),
            ParsedTransferInput::RefreshToken(bare.to_owned())
        );

        let token_debug = format!("{:?}", ParsedTransferInput::RefreshToken(bare.to_owned()));
        assert!(!token_debug.contains(bare));
        assert!(token_debug.contains("<redacted>"));

        let nested = format!(r#"{{"response":{{"credential":{{"refreshToken":"{bare}"}}}}}}"#);
        assert_eq!(
            parse_transfer_input(&nested).unwrap(),
            ParsedTransferInput::RefreshToken(bare.to_owned())
        );

        let env = TransferEnvelope::create(sample_payload(None));
        assert_eq!(
            parse_transfer_input(&env.encode()).unwrap(),
            ParsedTransferInput::Envelope(env)
        );
    }
}
