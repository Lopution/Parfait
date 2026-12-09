//! WebPKI-only `rustls::ClientConfig` builder (`RHTTP-07`, `NET-07`).
//!
//! Verification is unconditionally enabled against bundled Mozilla roots
//! (`webpki-root-certs`); there is no `dangerous()` or unverified mode in this crate.

use std::sync::{Arc, LazyLock};

use rustls::client::{EchConfig, EchMode};
use rustls::crypto::aws_lc_rs;
use rustls::pki_types::{CertificateDer, EchConfigListBytes};
use rustls::{ClientConfig, RootCertStore};

use crate::client::HttpVersionMode;
use crate::error::TransportError;

static CRYPTO_PROVIDER: LazyLock<Arc<rustls::crypto::CryptoProvider>> =
    LazyLock::new(|| Arc::new(aws_lc_rs::default_provider()));

static WEBPKI_ROOTS: LazyLock<Arc<RootCertStore>> = LazyLock::new(|| {
    let mut store = RootCertStore::empty();
    for cert in webpki_root_certs::TLS_SERVER_ROOT_CERTS {
        // Bundled Mozilla roots are statically validated DER certificates.
        let _ = store.add(CertificateDer::from(cert.as_ref().to_vec()));
    }
    Arc::new(store)
});

/// Per-route TLS ClientHello presentation. Every variant enforces full WebPKI
/// certificate chain and hostname verification (`NET-07`).
#[derive(Clone, PartialEq, Eq)]
pub enum TlsPresentation {
    /// Standard TLS 1.2/1.3 with real SNI.
    RealSni,
    /// TLS 1.3 with Encrypted ClientHello (`EchConfigList` from HTTPS RR).
    Ech(Vec<u8>),
    /// TLS 1.2/1.3 with empty SNI (`enable_sni = false`), full cert verification intact.
    NoSni,
}

impl std::fmt::Debug for TlsPresentation {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::RealSni => f.write_str("RealSni"),
            Self::Ech(bytes) => write!(f, "Ech({} bytes)", bytes.len()),
            Self::NoSni => f.write_str("NoSni"),
        }
    }
}

/// Builds a `rustls::ClientConfig` verified against bundled WebPKI roots.
pub(crate) fn build_tls_config(
    presentation: &TlsPresentation,
    http_version: HttpVersionMode,
) -> Result<Arc<ClientConfig>, TransportError> {
    build_tls_config_inner(presentation, http_version, Arc::clone(&WEBPKI_ROOTS))
}

#[cfg(feature = "test-roots")]
pub(crate) fn build_tls_config_with_extra_roots(
    presentation: &TlsPresentation,
    http_version: HttpVersionMode,
    extra_roots_der: &[Vec<u8>],
) -> Result<Arc<ClientConfig>, TransportError> {
    if extra_roots_der.is_empty() {
        return build_tls_config(presentation, http_version);
    }
    let mut store = (**WEBPKI_ROOTS).clone();
    for der in extra_roots_der {
        store
            .add(CertificateDer::from(der.clone()))
            .map_err(|e| TransportError::Protocol(format!("invalid test root cert: {e}")))?;
    }
    build_tls_config_inner(presentation, http_version, Arc::new(store))
}

fn build_tls_config_inner(
    presentation: &TlsPresentation,
    http_version: HttpVersionMode,
    roots: Arc<RootCertStore>,
) -> Result<Arc<ClientConfig>, TransportError> {
    let provider = Arc::clone(&CRYPTO_PROVIDER);

    let mut cfg = match presentation {
        TlsPresentation::Ech(ech_bytes) => {
            if ech_bytes.is_empty() {
                return Err(TransportError::Protocol(
                    "ECH presentation requires non-empty ECHConfigList".to_owned(),
                ));
            }
            let ech_cfg = EchConfig::new(
                EchConfigListBytes::from(ech_bytes.clone()),
                aws_lc_rs::hpke::ALL_SUPPORTED_SUITES,
            )
            .map_err(|e| TransportError::Protocol(format!("invalid ECHConfigList: {e}")))?;

            ClientConfig::builder_with_provider(provider)
                .with_ech(EchMode::Enable(ech_cfg))
                .map_err(|e| TransportError::Protocol(format!("failed to enable ECH: {e}")))?
                .with_root_certificates(roots)
                .with_no_client_auth()
        }
        TlsPresentation::RealSni | TlsPresentation::NoSni => {
            ClientConfig::builder_with_provider(provider)
                .with_safe_default_protocol_versions()
                .map_err(|e| {
                    TransportError::Protocol(format!("failed to configure TLS versions: {e}"))
                })?
                .with_root_certificates(roots)
                .with_no_client_auth()
        }
    };

    if matches!(presentation, TlsPresentation::NoSni) {
        cfg.enable_sni = false;
    }

    cfg.alpn_protocols = match http_version {
        HttpVersionMode::Http1Only => vec![b"http/1.1".to_vec()],
        HttpVersionMode::Http2PriorKnowledge => vec![b"h2".to_vec()],
        HttpVersionMode::Negotiate => vec![b"h2".to_vec(), b"http/1.1".to_vec()],
    };

    Ok(Arc::new(cfg))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_real_cloudflare_ech_config_and_enables_ech() {
        let hex = "0045fe0d0041d500200020c15c0dc77c1a06fdc9673c404f8498b784449370bf\
                   fe2c8373d9c271bb956e420004000100010012636c6f7564666c6172652d6563682e636f6d0000";
        let bytes: Vec<u8> = (0..hex.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap())
            .collect();
        let cfg = build_tls_config(&TlsPresentation::Ech(bytes), HttpVersionMode::Negotiate)
            .expect("valid Cloudflare ECH config");
        assert!(cfg.enable_sni);
        assert_eq!(
            cfg.alpn_protocols,
            vec![b"h2".to_vec(), b"http/1.1".to_vec()]
        );
    }

    #[test]
    fn no_sni_disables_sni_and_http1_only_sets_http1_alpn() {
        let cfg = build_tls_config(&TlsPresentation::NoSni, HttpVersionMode::Http1Only)
            .expect("no-sni config");
        assert!(!cfg.enable_sni);
        assert_eq!(cfg.alpn_protocols, vec![b"http/1.1".to_vec()]);
    }
}
