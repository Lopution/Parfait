//! RFC 7636 PKCE S256 helpers and `pixiv://account` redirect parsing.

use std::fmt;

use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _};
use sha2::{Digest, Sha256};

/// RFC 7636 unreserved characters allowed inside a code verifier.
pub const VERIFIER_CHARSET: &[u8] =
    b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~";

pub const VERIFIER_LENGTH: usize = 64;

/// Deterministically maps 64 caller-supplied random bytes into a valid RFC 7636
/// code verifier of length [`VERIFIER_LENGTH`].
pub fn generate_verifier_from_bytes(random_bytes: &[u8; VERIFIER_LENGTH]) -> String {
    let mut out = String::with_capacity(VERIFIER_LENGTH);
    for &b in random_bytes {
        let idx = usize::from(b) % VERIFIER_CHARSET.len();
        out.push(char::from(VERIFIER_CHARSET[idx]));
    }
    out
}

/// Computes the RFC 7636 S256 challenge: `base64url(SHA-256(ascii(verifier)))` without padding.
pub fn compute_challenge(verifier: &str) -> String {
    let digest = Sha256::digest(verifier.as_bytes());
    URL_SAFE_NO_PAD.encode(digest)
}

/// Result of validating a `pixiv://account?code=...` redirect URI.
#[derive(Clone, PartialEq, Eq)]
pub enum PixivCallback {
    Code { code: String, state: Option<String> },
    Other,
    Invalid { reason: String },
}

impl fmt::Debug for PixivCallback {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Code { state, .. } => f
                .debug_struct("Code")
                .field("code", &"<redacted>")
                .field("has_state", &state.is_some())
                .finish(),
            Self::Other => f.write_str("Other"),
            Self::Invalid { reason } => f.debug_struct("Invalid").field("reason", reason).finish(),
        }
    }
}

/// Parses a `pixiv://account` callback redirect URI.
///
/// Matches Dart `parsePixivAccountCallback`: accepts `pixiv://account` with any
/// path and vendor query params (`pixiv://account/login?code=...&via=...`),
/// rejects missing/empty/duplicate `code` or duplicate `state`, and classifies
/// non-matching scheme/host URIs as [`PixivCallback::Other`].
pub fn parse_pixiv_account_callback(raw_uri: &str) -> PixivCallback {
    let without_fragment = raw_uri.split('#').next().unwrap_or(raw_uri);
    let Some((scheme, after_scheme)) = without_fragment.split_once("://") else {
        return PixivCallback::Other;
    };
    if !scheme.eq_ignore_ascii_case("pixiv") {
        return PixivCallback::Other;
    }

    let (before_query, query_opt) = match after_scheme.split_once('?') {
        Some((head, q)) => (head, Some(q)),
        None => (after_scheme, None),
    };
    let authority = before_query.split('/').next().unwrap_or("");
    let host_port = authority.rsplit_once('@').map_or(authority, |(_, hp)| hp);
    let host = host_port.split(':').next().unwrap_or("");
    if !host.eq_ignore_ascii_case("account") {
        return PixivCallback::Other;
    }

    let mut codes: Vec<String> = Vec::new();
    let mut states: Vec<String> = Vec::new();
    if let Some(query) = query_opt {
        for pair in query.split('&') {
            if pair.is_empty() {
                continue;
            }
            let (raw_key, raw_val) = match pair.split_once('=') {
                Some((k, v)) => (k, v),
                None => (pair, ""),
            };
            let key = decode_query_component(raw_key);
            if key == "code" {
                codes.push(decode_query_component(raw_val));
            } else if key == "state" {
                states.push(decode_query_component(raw_val));
            }
        }
    }

    if codes.is_empty() {
        return PixivCallback::Invalid {
            reason: "missing code".to_owned(),
        };
    }
    if codes.len() > 1 {
        return PixivCallback::Invalid {
            reason: "duplicate code".to_owned(),
        };
    }
    let code = codes.into_iter().next().unwrap();
    if code.is_empty() {
        return PixivCallback::Invalid {
            reason: "empty code".to_owned(),
        };
    }
    if states.len() > 1 {
        return PixivCallback::Invalid {
            reason: "duplicate state".to_owned(),
        };
    }

    PixivCallback::Code {
        code,
        state: states.into_iter().next(),
    }
}

fn decode_query_component(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'+' => {
                out.push(b' ');
                i += 1;
            }
            b'%' if i + 2 < bytes.len() => {
                if let (Some(hi), Some(lo)) = (hex_nibble(bytes[i + 1]), hex_nibble(bytes[i + 2])) {
                    out.push((hi << 4) | lo);
                    i += 3;
                } else {
                    out.push(b'%');
                    i += 1;
                }
            }
            b => {
                out.push(b);
                i += 1;
            }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn hex_nibble(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn computes_rfc_7636_appendix_b_s256_vector() {
        assert_eq!(
            compute_challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        );
    }

    #[test]
    fn generates_valid_64_char_verifier_from_bytes() {
        let mut seed = [0u8; VERIFIER_LENGTH];
        for (i, b) in seed.iter_mut().enumerate() {
            *b = (i as u8).wrapping_mul(37);
        }
        let v = generate_verifier_from_bytes(&seed);
        assert_eq!(v.len(), VERIFIER_LENGTH);
        assert!(v.bytes().all(|b| VERIFIER_CHARSET.contains(&b)));
    }

    #[test]
    fn parses_pixiv_account_callback_variants() {
        assert_eq!(
            parse_pixiv_account_callback("pixiv://account?code=abc123"),
            PixivCallback::Code {
                code: "abc123".to_owned(),
                state: None,
            }
        );
        assert_eq!(
            parse_pixiv_account_callback("pixiv://account/login?code=abc&via=login"),
            PixivCallback::Code {
                code: "abc".to_owned(),
                state: None,
            }
        );
        assert_eq!(
            parse_pixiv_account_callback("pixiv://account?code=a%2Bb&state=s1"),
            PixivCallback::Code {
                code: "a+b".to_owned(),
                state: Some("s1".to_owned()),
            }
        );

        let cb_debug = format!(
            "{:?}",
            PixivCallback::Code {
                code: "secret-auth-code".to_owned(),
                state: Some("secret-state".to_owned()),
            }
        );
        assert!(!cb_debug.contains("secret-auth-code"));
        assert!(!cb_debug.contains("secret-state"));
        assert!(cb_debug.contains("<redacted>"));
        for other in [
            "https://account?code=abc",
            "pixiv://other?code=abc",
            "pixiv://",
            "https://www.pixiv.net/some/page",
        ] {
            assert_eq!(parse_pixiv_account_callback(other), PixivCallback::Other);
        }
        for (bad, reason) in [
            ("pixiv://account", "missing code"),
            ("pixiv://account?other=1", "missing code"),
            ("pixiv://account?code=", "empty code"),
            ("pixiv://account?code=a&code=b", "duplicate code"),
            ("pixiv://account?code=a&state=1&state=2", "duplicate state"),
        ] {
            assert_eq!(
                parse_pixiv_account_callback(bad),
                PixivCallback::Invalid {
                    reason: reason.to_owned(),
                },
                "uri={bad}"
            );
        }
    }
}
