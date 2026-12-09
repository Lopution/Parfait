//! Structured, secret-free transport error taxonomy (`NET-06`, `NET-07`, `NET-13`).

use std::error::Error;
use std::fmt;

/// Classified native transport error.
///
/// Never includes request URLs with query strings, auth headers, cookies, or
/// response bodies (`NET-13` / `ERR-06`).
#[derive(Clone, PartialEq, Eq)]
pub enum TransportError {
    /// Server certificate failed WebPKI chain or hostname verification (`NET-07`).
    InvalidCertificate(String),
    /// Connect, headers, or total request timeout expired.
    Timeout(String),
    /// Request or client was cancelled cooperatively.
    Cancel,
    /// DNS, TCP connect, socket reset, or TLS handshake failure.
    Connection(String),
    /// Invalid HTTP method, URI, header, or wire protocol error.
    Protocol(String),
    /// Client was disposed before the request started.
    ClientDisposed,
    /// Fallback error category.
    Other(String),
}

impl fmt::Debug for TransportError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidCertificate(msg) => {
                f.debug_tuple("InvalidCertificate").field(msg).finish()
            }
            Self::Timeout(msg) => f.debug_tuple("Timeout").field(msg).finish(),
            Self::Cancel => f.write_str("Cancel"),
            Self::Connection(msg) => f.debug_tuple("Connection").field(msg).finish(),
            Self::Protocol(msg) => f.debug_tuple("Protocol").field(msg).finish(),
            Self::ClientDisposed => f.write_str("ClientDisposed"),
            Self::Other(msg) => f.debug_tuple("Other").field(msg).finish(),
        }
    }
}

impl fmt::Display for TransportError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidCertificate(msg) => write!(f, "invalid certificate: {msg}"),
            Self::Timeout(msg) => write!(f, "timeout: {msg}"),
            Self::Cancel => f.write_str("request cancelled"),
            Self::Connection(msg) => write!(f, "connection error: {msg}"),
            Self::Protocol(msg) => write!(f, "protocol error: {msg}"),
            Self::ClientDisposed => f.write_str("client disposed"),
            Self::Other(msg) => write!(f, "transport error: {msg}"),
        }
    }
}

impl Error for TransportError {}

/// Structurally detects `rustls::Error::InvalidCertificate` anywhere in the
/// error source chain (including wrapped inside `std::io::Error`), without
/// ever relying on fragile substring matching (`NET-07`).
pub(crate) fn is_invalid_certificate_error(err: &(dyn Error + 'static)) -> bool {
    let mut current: Option<&(dyn Error + 'static)> = Some(err);
    while let Some(e) = current {
        if let Some(rustls_err) = e.downcast_ref::<rustls::Error>() {
            if matches!(
                rustls_err,
                rustls::Error::InvalidCertificate(_) | rustls::Error::InvalidCertRevocationList(_)
            ) {
                return true;
            }
        }
        if let Some(io_err) = e.downcast_ref::<std::io::Error>() {
            if let Some(inner) = io_err.get_ref() {
                if is_invalid_certificate_error(inner) {
                    return true;
                }
            }
        }
        current = e.source();
    }
    false
}

/// Structurally detects timeout errors anywhere in the source chain.
pub(crate) fn is_timeout_error(err: &(dyn Error + 'static)) -> bool {
    let mut current: Option<&(dyn Error + 'static)> = Some(err);
    while let Some(e) = current {
        if let Some(io_err) = e.downcast_ref::<std::io::Error>() {
            if io_err.kind() == std::io::ErrorKind::TimedOut {
                return true;
            }
        }
        current = e.source();
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn detects_rustls_invalid_certificate_structurally_and_rejects_spoofed_text() {
        let cert_err = rustls::Error::InvalidCertificate(rustls::CertificateError::UnknownIssuer);
        let io_wrapped = std::io::Error::other(cert_err);
        assert!(is_invalid_certificate_error(&io_wrapped));

        let spoofed = std::io::Error::other("InvalidCertificate(UnknownIssuer) spoofed");
        assert!(!is_invalid_certificate_error(&spoofed));

        let handshake_err = rustls::Error::HandshakeNotComplete;
        assert!(!is_invalid_certificate_error(&handshake_err));
    }
}
