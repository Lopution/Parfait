//! Pure-Rust Pixiv authentication helpers: RFC 7636 PKCE, `pixiv://account`
//! callback validation, v2 account-transfer envelope codec, and OAuth token
//! response parsing / auth failure classification (`NET-08`, `NET-13`).

pub mod oauth;
pub mod pkce;
pub mod transfer;
