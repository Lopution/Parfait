//! RFC 7636 PKCE S256 helpers and `pixiv://account` redirect parsing.

use std::fmt;

use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _};
use sha2::{Digest, Sha256};

/// RFC 7636 unreserved characters allowed inside a code verifier.
pub const VERIFIER_CHARSET: &[u8] =
    b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~";

pub const VERIFIER_LENGTH: usize = 64;

/// Upper bound (exclusive) for unbiased rejection sampling over `u8` into
/// [`VERIFIER_CHARSET`] (`66 * 3 = 198`, rejecting bytes `198..=255`).
pub const VERIFIER_REJECTION_LIMIT: u8 =
    ((256 / VERIFIER_CHARSET.len()) * VERIFIER_CHARSET.len()) as u8;

const _: () = {
    assert!(VERIFIER_CHARSET.len() == 66);
    assert!(VERIFIER_REJECTION_LIMIT == 198);
};

/// Generates a [`VERIFIER_LENGTH`]-character RFC 7636 code verifier by pulling
/// bytes from `next_byte` with unbiased rejection sampling
/// (`b < VERIFIER_REJECTION_LIMIT`).
///
/// Any byte `>= VERIFIER_REJECTION_LIMIT` is discarded and another byte is
/// drawn so every character in [`VERIFIER_CHARSET`] has equal probability.
pub fn generate_verifier_from_byte_source<E, F>(mut next_byte: F) -> Result<String, E>
where
    F: FnMut() -> Result<u8, E>,
{
    let mut out = String::with_capacity(VERIFIER_LENGTH);
    while out.len() < VERIFIER_LENGTH {
        let b = next_byte()?;
        if b < VERIFIER_REJECTION_LIMIT {
            let idx = usize::from(b) % VERIFIER_CHARSET.len();
            out.push(char::from(VERIFIER_CHARSET[idx]));
        }
    }
    Ok(out)
}

/// Generates a [`VERIFIER_LENGTH`]-character RFC 7636 code verifier using
/// unbiased rejection sampling over a streaming chunk-filling entropy source.
///
/// Refills an internal scratch buffer via `fill_entropy` as many times as
/// needed until [`VERIFIER_LENGTH`] unbiased characters have been collected,
/// propagating any entropy-source failure immediately.
pub fn generate_verifier_with_entropy<E, F>(mut fill_entropy: F) -> Result<String, E>
where
    F: FnMut(&mut [u8]) -> Result<(), E>,
{
    // With 198/256 (~77.3%) acceptance, 96 bytes yields ~74.25 accepted chars
    // on average, so a single CSPRNG call satisfies 64 chars >99% of the time.
    let mut buf = [0u8; 96];
    let mut pos = buf.len();
    generate_verifier_from_byte_source(|| {
        if pos == buf.len() {
            fill_entropy(&mut buf)?;
            pos = 0;
        }
        let b = buf[pos];
        pos += 1;
        Ok(b)
    })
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
    fn rejection_sampling_discards_biased_tail_and_refills() {
        // Interleave rejected bytes (198..=255) with accepted bytes (0..64).
        let mut stream = Vec::new();
        for i in 0..VERIFIER_LENGTH {
            stream.push(VERIFIER_REJECTION_LIMIT + (i as u8 % (256 - 198) as u8));
            stream.push(255);
            stream.push(i as u8);
        }
        let mut iter = stream.into_iter();
        let verifier =
            generate_verifier_from_byte_source(|| iter.next().ok_or("exhausted")).unwrap();

        assert_eq!(verifier.len(), VERIFIER_LENGTH);
        let expected: String = VERIFIER_CHARSET[..VERIFIER_LENGTH]
            .iter()
            .map(|&b| char::from(b))
            .collect();
        assert_eq!(verifier, expected);
        assert_eq!(iter.next(), None);
    }

    #[test]
    fn rejection_sampling_is_exact_uniform_over_full_u8_domain() {
        // 32 full passes of 0..=255 yield 32 * 198 = 6336 accepted bytes = 99 verifiers,
        // and each of the 66 charset characters must occur exactly 32 * 3 = 96 times.
        let mut counts = [0usize; 66];
        let mut next_u8: usize = 0;
        let passes = 32usize;
        let verifier_count = (passes * usize::from(VERIFIER_REJECTION_LIMIT)) / VERIFIER_LENGTH;
        assert_eq!(verifier_count, 99);

        for _ in 0..verifier_count {
            let v = generate_verifier_from_byte_source(|| -> Result<u8, ()> {
                let b = (next_u8 % 256) as u8;
                next_u8 += 1;
                Ok(b)
            })
            .unwrap();
            assert_eq!(v.len(), VERIFIER_LENGTH);
            for b in v.bytes() {
                let idx = VERIFIER_CHARSET
                    .iter()
                    .position(|&c| c == b)
                    .expect("valid RFC 7636 verifier char");
                counts[idx] += 1;
            }
        }

        // Exact consumption across 32 passes proves every 198..=255 byte was rejected.
        // The last pass ends after byte 197 (since 198..=255 are never pulled once
        // the 99th verifier hits 64 chars).
        assert_eq!(
            next_u8,
            (passes - 1) * 256 + usize::from(VERIFIER_REJECTION_LIMIT)
        );
        for (idx, &count) in counts.iter().enumerate() {
            assert_eq!(
                count,
                passes * 3,
                "charset index {idx} ({}) count mismatch",
                char::from(VERIFIER_CHARSET[idx])
            );
        }
    }

    #[test]
    fn entropy_refill_loops_across_rejected_chunks_and_propagates_errors() {
        let mut calls = 0usize;
        let verifier = generate_verifier_with_entropy(|buf| -> Result<(), &'static str> {
            calls += 1;
            match calls {
                1 => buf.fill(255),
                2 => {
                    for (i, slot) in buf.iter_mut().enumerate() {
                        *slot = VERIFIER_REJECTION_LIMIT + (i as u8 % 58);
                    }
                }
                3 => {
                    for (i, slot) in buf.iter_mut().enumerate() {
                        *slot = (i as u8) % VERIFIER_REJECTION_LIMIT;
                    }
                }
                _ => return Err("unexpected refill"),
            }
            Ok(())
        })
        .unwrap();

        assert_eq!(calls, 3);
        assert_eq!(verifier.len(), VERIFIER_LENGTH);
        assert!(verifier.bytes().all(|b| VERIFIER_CHARSET.contains(&b)));
        let expected: String = VERIFIER_CHARSET[..VERIFIER_LENGTH]
            .iter()
            .map(|&b| char::from(b))
            .collect();
        assert_eq!(verifier, expected);

        // Entropy failure on a refill after all-rejected first chunk propagates cleanly.
        let mut fail_calls = 0usize;
        let err = generate_verifier_with_entropy(|buf| -> Result<(), &'static str> {
            fail_calls += 1;
            if fail_calls == 1 {
                buf.fill(200);
                Ok(())
            } else {
                Err("rng unavailable")
            }
        })
        .unwrap_err();
        assert_eq!(fail_calls, 2);
        assert_eq!(err, "rng unavailable");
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
