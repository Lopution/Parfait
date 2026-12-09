//! Native async HTTP/TLS transport for Parfait built directly on `tokio`,
//! `hyper`, `hyper-util`, `tokio-rustls`, `rustls` (`aws_lc_rs` + bundled
//! `webpki-root-certs` only), and `flate2`.
//!
//! Designed with zero Flutter, FRB, JNI, `reqwest`, `rustls-platform-verifier`,
//! or ICU dependencies so the same transport powers Flutter FFI, `parfait-cli`,
//! and headless Rust tests.

pub mod client;
pub mod connector;
pub mod error;
pub mod gzip;
pub mod image_pipeline;
pub mod tls;

pub use client::{
    BufferedResponse, HttpVersionMode, ParfaitClientConfig, ParfaitTransportClient,
    StreamResponseHead, StreamingResponse, TransportRequest,
};
pub use error::TransportError;
pub use tls::TlsPresentation;
pub use tokio_util::sync::CancellationToken;
