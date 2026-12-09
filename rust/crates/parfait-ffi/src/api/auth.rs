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

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PixivCallbackDto {
    pub kind: PixivCallbackKindDto,
    pub code: Option<String>,
    pub state: Option<String>,
    pub reason: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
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

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ParsedTransferInputDto {
    pub kind: ParsedTransferInputKindDto,
    pub envelope: Option<TransferEnvelopeDto>,
    pub refresh_token: Option<String>,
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
