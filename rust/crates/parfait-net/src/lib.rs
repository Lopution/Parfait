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
pub mod pixiv;
pub mod policy;
pub mod resolver;
pub mod tls;

pub use client::{
    BufferedResponse, HttpVersionMode, ParfaitClientConfig, ParfaitTransportClient,
    StreamResponseHead, StreamingResponse, TransportRequest,
};
pub use error::TransportError;
pub use policy::{
    ContinuedFetchConfig, ContinuedFetchError, ContinuedFetchStream, ContinuedFetchTracker,
    IdleGuardConfig, IdleGuardedStream, ImageRoutePin, ImageRouteStanding, ImageRouteTrack,
    NetworkDiagnosticEvent, NetworkDiagnostics, NetworkIpFamily, NetworkRoute,
    ParfaitNetworkPolicy, PolicyBufferedOutcome, PolicyConfig, PolicyContinuedOutcome, PolicyError,
    PolicyHttpRequest, PolicySideEffect, PolicyStreamOutcome, RouteGroup,
};
pub use resolver::{
    default_doh_endpoints, default_doh_host_overrides, default_ech_doh_endpoints, system_clock,
    validate_dns_name, validate_doh_endpoint_url, Clock, DnsSource, DohResolver, DohResolverConfig,
    DohWireTransport, EchConfigResult, NetworkRevision, ParfaitDohTransport, ResolvedHost,
    ResolverError, SecureResolver, SystemSecureResolver,
};
pub use tls::TlsPresentation;
pub use tokio_util::sync::CancellationToken;
