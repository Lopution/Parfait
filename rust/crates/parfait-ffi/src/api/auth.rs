//! Synchronous FRB FFI surface for `parfait-core::auth`.

use std::fmt;

use flutter_rust_bridge::frb;
use parfait_core::auth::oauth::is_auth_failure;
use parfait_core::auth::pkce::{compute_challenge, parse_pixiv_account_callback, PixivCallback};
use parfait_core::auth::transfer::{
    is_bare_pixiv_refresh_token, parse_transfer_input, ParsedTransferInput, TransferAccountPayload,
    TransferEnvelope, TransferError,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PixivCallbackKindDto {
    Code,
    Other,
    Invalid,
}

#[derive(Clone, PartialEq, Eq)]
pub struct PixivCallbackDto {
    pub kind: PixivCallbackKindDto,
    pub code: Option<String>,
    pub state: Option<String>,
    pub reason: Option<String>,
}

impl fmt::Debug for PixivCallbackDto {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PixivCallbackDto")
            .field("kind", &self.kind)
            .field("has_code", &self.code.is_some())
            .field("has_state", &self.state.is_some())
            .field("reason", &self.reason)
            .finish()
    }
}

#[derive(Clone, PartialEq, Eq)]
pub struct TransferEnvelopeDto {
    pub version: u32,
    pub payload_type: String,
    pub account_id: String,
    pub user_id: i64,
    pub access_token: String,
    pub refresh_token: String,
    pub cookie: Option<String>,
    pub checksum: String,
}

impl fmt::Debug for TransferEnvelopeDto {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("TransferEnvelopeDto")
            .field("version", &self.version)
            .field("payload_type", &self.payload_type)
            .field("account_id", &self.account_id)
            .field("user_id", &self.user_id)
            .field("access_token", &"<redacted>")
            .field("refresh_token", &"<redacted>")
            .field("has_cookie", &self.cookie.is_some())
            .finish()
    }
}

impl From<TransferEnvelope> for TransferEnvelopeDto {
    fn from(e: TransferEnvelope) -> Self {
        Self {
            version: e.version,
            payload_type: e.payload_type,
            account_id: e.payload.account_id,
            user_id: e.payload.user_id,
            access_token: e.payload.access_token,
            refresh_token: e.payload.refresh_token,
            cookie: e.payload.cookie,
            checksum: e.checksum,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ParsedTransferInputKindDto {
    Envelope,
    RefreshToken,
}

#[derive(Clone, PartialEq, Eq)]
pub struct ParsedTransferInputDto {
    pub kind: ParsedTransferInputKindDto,
    pub envelope: Option<TransferEnvelopeDto>,
    pub refresh_token: Option<String>,
}

impl fmt::Debug for ParsedTransferInputDto {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ParsedTransferInputDto")
            .field("kind", &self.kind)
            .field("envelope", &self.envelope)
            .field("has_refresh_token", &self.refresh_token.is_some())
            .finish()
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TransferFfiError {
    pub message: String,
}

impl fmt::Display for TransferFfiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for TransferFfiError {}

impl From<TransferError> for TransferFfiError {
    fn from(err: TransferError) -> Self {
        Self {
            message: err.to_string(),
        }
    }
}

#[frb(sync)]
pub fn auth_pkce_compute_challenge(verifier: String) -> String {
    compute_challenge(&verifier)
}

#[frb(sync)]
pub fn auth_parse_pixiv_account_callback(raw_uri: String) -> PixivCallbackDto {
    match parse_pixiv_account_callback(&raw_uri) {
        PixivCallback::Code { code, state } => PixivCallbackDto {
            kind: PixivCallbackKindDto::Code,
            code: Some(code),
            state,
            reason: None,
        },
        PixivCallback::Other => PixivCallbackDto {
            kind: PixivCallbackKindDto::Other,
            code: None,
            state: None,
            reason: None,
        },
        PixivCallback::Invalid { reason } => PixivCallbackDto {
            kind: PixivCallbackKindDto::Invalid,
            code: None,
            state: None,
            reason: Some(reason),
        },
    }
}

#[frb(sync)]
pub fn auth_transfer_create_envelope(
    account_id: String,
    user_id: i64,
    access_token: String,
    refresh_token: String,
    cookie: Option<String>,
) -> TransferEnvelopeDto {
    TransferEnvelope::create(TransferAccountPayload {
        account_id,
        user_id,
        access_token,
        refresh_token,
        cookie,
    })
    .into()
}

#[frb(sync)]
pub fn auth_transfer_encode_envelope(
    account_id: String,
    user_id: i64,
    access_token: String,
    refresh_token: String,
    cookie: Option<String>,
) -> String {
    TransferEnvelope::create(TransferAccountPayload {
        account_id,
        user_id,
        access_token,
        refresh_token,
        cookie,
    })
    .encode()
}

#[frb(sync)]
pub fn auth_transfer_parse_envelope(
    encoded: String,
) -> Result<TransferEnvelopeDto, TransferFfiError> {
    TransferEnvelope::parse(&encoded)
        .map(Into::into)
        .map_err(Into::into)
}

#[frb(sync)]
pub fn auth_transfer_is_bare_refresh_token(raw: String) -> bool {
    is_bare_pixiv_refresh_token(&raw)
}

#[frb(sync)]
pub fn auth_transfer_parse_input(raw: String) -> Result<ParsedTransferInputDto, TransferFfiError> {
    match parse_transfer_input(&raw)? {
        ParsedTransferInput::Envelope(env) => Ok(ParsedTransferInputDto {
            kind: ParsedTransferInputKindDto::Envelope,
            envelope: Some(env.into()),
            refresh_token: None,
        }),
        ParsedTransferInput::RefreshToken(token) => Ok(ParsedTransferInputDto {
            kind: ParsedTransferInputKindDto::RefreshToken,
            envelope: None,
            refresh_token: Some(token),
        }),
    }
}

#[frb(sync)]
pub fn auth_is_auth_failure(status_code: u16, body: Vec<u8>) -> bool {
    is_auth_failure(status_code, &body)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dto_debug_redacts_tokens_cookies_and_oauth_codes() {
        let cb = PixivCallbackDto {
            kind: PixivCallbackKindDto::Code,
            code: Some("secret-oauth-code".to_owned()),
            state: Some("secret-oauth-state".to_owned()),
            reason: None,
        };
        let cb_dbg = format!("{cb:?}");
        assert!(!cb_dbg.contains("secret-oauth-code"));
        assert!(!cb_dbg.contains("secret-oauth-state"));

        let env = auth_transfer_create_envelope(
            "42".to_owned(),
            42,
            "secret-access-token".to_owned(),
            "secret-refresh-token".to_owned(),
            Some("PHPSESSID=secret-cookie".to_owned()),
        );
        let env_dbg = format!("{env:?}");
        assert!(!env_dbg.contains("secret-access-token"));
        assert!(!env_dbg.contains("secret-refresh-token"));
        assert!(!env_dbg.contains("secret-cookie"));
        assert!(env_dbg.contains("<redacted>"));

        let parsed = ParsedTransferInputDto {
            kind: ParsedTransferInputKindDto::RefreshToken,
            envelope: Some(env),
            refresh_token: Some("secret-bare-refresh-token".to_owned()),
        };
        let parsed_dbg = format!("{parsed:?}");
        assert!(!parsed_dbg.contains("secret-bare-refresh-token"));
        assert!(!parsed_dbg.contains("secret-access-token"));
        assert!(!parsed_dbg.contains("secret-refresh-token"));
        assert!(!parsed_dbg.contains("secret-cookie"));
    }
}
