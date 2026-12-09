//! Pooled HTTP/1.1 & HTTP/2 transport client built on `hyper-util`.

use std::collections::HashMap;
use std::error::Error;
use std::net::IpAddr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use bytes::Bytes;
use http::header::{
    HeaderName, HeaderValue, ACCEPT_ENCODING, CONTENT_ENCODING, CONTENT_LENGTH, RANGE,
};
use http::{HeaderMap, Method, Request, Uri, Version};
use http_body_util::{BodyExt, Full};
use hyper::body::Incoming;
use hyper_util::client::legacy::Client;
use hyper_util::rt::{TokioExecutor, TokioTimer};
use tokio_util::sync::CancellationToken;

use crate::connector::{ConnectorError, ParfaitConnector};
use crate::error::{is_invalid_certificate_error, is_timeout_error, TransportError};
use crate::gzip::{decode_buffered, ResponseEncoding, StreamingDecoder};
use crate::tls::TlsPresentation;

use crate::tls::build_tls_config;
#[cfg(feature = "test-roots")]
use crate::tls::build_tls_config_with_extra_roots;

/// HTTP protocol negotiation policy (`NET-05`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HttpVersionMode {
    /// Strictly HTTP/1.1 (dedicated connection per transfer for images/downloads).
    Http1Only,
    /// ALPN negotiate HTTP/2 or HTTP/1.1 (API/OAuth/web).
    Negotiate,
    /// Force HTTP/2 prior knowledge (primarily for tests/diagnostics).
    Http2PriorKnowledge,
}

/// Immutable configuration for one [`ParfaitTransportClient`] pool.
#[derive(Debug, Clone)]
pub struct ParfaitClientConfig {
    pub http_version: HttpVersionMode,
    pub tls: TlsPresentation,
    pub dns_overrides: HashMap<String, Vec<IpAddr>>,
    pub connect_timeout: Option<Duration>,
    /// Total request timeout (headers + body). Leave `None` for streaming exits (`NET-05`).
    pub timeout: Option<Duration>,
}

impl Default for ParfaitClientConfig {
    fn default() -> Self {
        Self {
            http_version: HttpVersionMode::Negotiate,
            tls: TlsPresentation::RealSni,
            dns_overrides: HashMap::new(),
            connect_timeout: None,
            timeout: None,
        }
    }
}

/// Outbound HTTP request descriptor.
#[derive(Clone)]
pub struct TransportRequest {
    pub method: String,
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

impl std::fmt::Debug for TransportRequest {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TransportRequest")
            .field("method", &self.method)
            .field("header_count", &self.headers.len())
            .field("body_len", &self.body.len())
            .finish()
    }
}

/// Completed buffered HTTP response (single FFI hop for API/OAuth/DoH, `NET-05`).
#[derive(Clone)]
pub struct BufferedResponse {
    pub status_code: u16,
    pub version: HttpProtocolVersion,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

impl std::fmt::Debug for BufferedResponse {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("BufferedResponse")
            .field("status_code", &self.status_code)
            .field("version", &self.version)
            .field("header_count", &self.headers.len())
            .field("body_len", &self.body.len())
            .finish()
    }
}

/// Negotiated HTTP wire version.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HttpProtocolVersion {
    Http10,
    Http11,
    Http2,
    Other,
}

impl From<Version> for HttpProtocolVersion {
    fn from(v: Version) -> Self {
        match v {
            Version::HTTP_10 => Self::Http10,
            Version::HTTP_11 => Self::Http11,
            Version::HTTP_2 => Self::Http2,
            _ => Self::Other,
        }
    }
}

/// Response status + headers returned immediately when headers arrive for streaming exits.
#[derive(Clone)]
pub struct StreamResponseHead {
    pub status_code: u16,
    pub version: HttpProtocolVersion,
    pub headers: Vec<(String, String)>,
}

impl std::fmt::Debug for StreamResponseHead {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("StreamResponseHead")
            .field("status_code", &self.status_code)
            .field("version", &self.version)
            .field("header_count", &self.headers.len())
            .finish()
    }
}

/// Live streaming HTTP response body with incremental gzip decoding and cooperative cancel.
pub struct StreamingResponse {
    pub head: StreamResponseHead,
    body: Incoming,
    decoder: Option<StreamingDecoder>,
    saw_any_bytes: bool,
    client_cancel: CancellationToken,
    request_cancel: CancellationToken,
}

impl StreamingResponse {
    /// Pulls the next decoded chunk, returning `Ok(None)` cleanly at EOF.
    ///
    /// Cancellation immediately aborts polling and drops the stream without
    /// waiting on stalled peers (`NET-18`).
    pub async fn next_chunk(&mut self) -> Result<Option<Vec<u8>>, TransportError> {
        loop {
            let next_frame = tokio::select! {
                biased;
                _ = self.request_cancel.cancelled() => return Err(TransportError::Cancel),
                _ = self.client_cancel.cancelled() => return Err(TransportError::Cancel),
                frame = self.body.frame() => frame,
            };

            match next_frame {
                Some(Ok(frame)) => {
                    if let Ok(data) = frame.into_data() {
                        if data.is_empty() {
                            continue;
                        }
                        self.saw_any_bytes = true;
                        let out = match self.decoder.as_mut() {
                            Some(dec) => dec.push(&data)?,
                            None => data.to_vec(),
                        };
                        if !out.is_empty() {
                            return Ok(Some(out));
                        }
                    }
                }
                Some(Err(err)) => {
                    return Err(classify_hyper_error(err));
                }
                None => {
                    if let Some(dec) = self.decoder.take() {
                        if self.saw_any_bytes {
                            let tail = dec.finish()?;
                            if !tail.is_empty() {
                                return Ok(Some(tail));
                            }
                        }
                    }
                    return Ok(None);
                }
            }
        }
    }
}

/// Pooled native HTTP/TLS client enforcing WebPKI verification (`RHTTP-07`, `NET-07`).
#[derive(Clone)]
pub struct ParfaitTransportClient {
    inner: Client<ParfaitConnector, Full<Bytes>>,
    timeout: Option<Duration>,
    cancel_token: CancellationToken,
    disposed: Arc<AtomicBool>,
}

impl ParfaitTransportClient {
    pub fn new(config: ParfaitClientConfig) -> Result<Self, TransportError> {
        let tls_config = build_tls_config(&config.tls, config.http_version)?;
        Self::from_tls_config(config, tls_config)
    }

    #[cfg(feature = "test-roots")]
    pub fn new_with_extra_roots(
        config: ParfaitClientConfig,
        extra_roots_der: &[Vec<u8>],
    ) -> Result<Self, TransportError> {
        let tls_config =
            build_tls_config_with_extra_roots(&config.tls, config.http_version, extra_roots_der)?;
        Self::from_tls_config(config, tls_config)
    }

    fn from_tls_config(
        config: ParfaitClientConfig,
        tls_config: Arc<rustls::ClientConfig>,
    ) -> Result<Self, TransportError> {
        let connector =
            ParfaitConnector::new(tls_config, config.dns_overrides, config.connect_timeout);

        let mut builder = Client::builder(TokioExecutor::new());
        builder
            .pool_timer(TokioTimer::new())
            .timer(TokioTimer::new());
        if config.http_version == HttpVersionMode::Http2PriorKnowledge {
            builder.http2_only(true);
        }
        let inner = builder.build(connector);

        Ok(Self {
            inner,
            timeout: config.timeout,
            cancel_token: CancellationToken::new(),
            disposed: Arc::new(AtomicBool::new(false)),
        })
    }

    pub fn dispose(&self, cancel_running: bool) {
        self.disposed.store(true, Ordering::Release);
        if cancel_running {
            self.cancel_token.cancel();
        }
    }

    pub fn is_disposed(&self) -> bool {
        self.disposed.load(Ordering::Acquire)
    }

    /// Sends a request and buffers + decodes the full response body in one call (`NET-05`).
    pub async fn request_bytes(
        &self,
        req: TransportRequest,
        request_cancel: Option<CancellationToken>,
    ) -> Result<BufferedResponse, TransportError> {
        if self.is_disposed() {
            return Err(TransportError::ClientDisposed);
        }
        let req_cancel = request_cancel.unwrap_or_default();
        let is_head = req.method.eq_ignore_ascii_case("HEAD");
        let hyper_req = build_hyper_request(req)?;

        let work = async {
            let response = self
                .inner
                .request(hyper_req)
                .await
                .map_err(classify_client_error)?;
            let status = response.status().as_u16();
            let version = HttpProtocolVersion::from(response.version());
            let encoding = if is_head || status == 204 || status == 304 {
                ResponseEncoding::Identity
            } else {
                ResponseEncoding::from_headers(response.headers())
            };
            let headers = headers_to_vec(response.headers(), encoding.is_compressed());
            let collected = response
                .into_body()
                .collect()
                .await
                .map_err(classify_hyper_error)?
                .to_bytes();
            let body = decode_buffered(encoding, &collected)?;
            Ok(BufferedResponse {
                status_code: status,
                version,
                headers,
                body,
            })
        };

        let timed = async {
            match self.timeout {
                Some(limit) => tokio::time::timeout(limit, work)
                    .await
                    .map_err(|_| TransportError::Timeout("request timed out".to_owned()))?,
                None => work.await,
            }
        };

        tokio::select! {
            biased;
            _ = req_cancel.cancelled() => Err(TransportError::Cancel),
            _ = self.cancel_token.cancelled() => Err(TransportError::Cancel),
            res = timed => res,
        }
    }

    /// Sends a request and resolves as soon as response headers arrive, streaming the body (`NET-05`).
    pub async fn request_stream(
        &self,
        req: TransportRequest,
        request_cancel: Option<CancellationToken>,
    ) -> Result<StreamingResponse, TransportError> {
        if self.is_disposed() {
            return Err(TransportError::ClientDisposed);
        }
        let req_cancel = request_cancel.unwrap_or_default();
        let is_head = req.method.eq_ignore_ascii_case("HEAD");
        let hyper_req = build_hyper_request(req)?;

        let send_fut = self.inner.request(hyper_req);
        let response = tokio::select! {
            biased;
            _ = req_cancel.cancelled() => return Err(TransportError::Cancel),
            _ = self.cancel_token.cancelled() => return Err(TransportError::Cancel),
            res = send_fut => res.map_err(classify_client_error)?,
        };

        let status = response.status().as_u16();
        let version = HttpProtocolVersion::from(response.version());
        let encoding = if is_head || status == 204 || status == 304 {
            ResponseEncoding::Identity
        } else {
            ResponseEncoding::from_headers(response.headers())
        };
        let headers = headers_to_vec(response.headers(), encoding.is_compressed());
        let decoder = encoding
            .is_compressed()
            .then(|| StreamingDecoder::new(encoding));

        Ok(StreamingResponse {
            head: StreamResponseHead {
                status_code: status,
                version,
                headers,
            },
            body: response.into_body(),
            decoder,
            saw_any_bytes: false,
            client_cancel: self.cancel_token.clone(),
            request_cancel: req_cancel,
        })
    }
}

fn build_hyper_request(req: TransportRequest) -> Result<Request<Full<Bytes>>, TransportError> {
    let method = Method::from_bytes(req.method.as_bytes())
        .map_err(|_| TransportError::Protocol("invalid HTTP method".to_owned()))?;
    let uri: Uri = req
        .url
        .parse()
        .map_err(|_| TransportError::Protocol("invalid request URI".to_owned()))?;

    let mut builder = Request::builder().method(method).uri(uri);
    let mut has_accept_encoding = false;
    let mut has_range = false;

    for (raw_name, raw_value) in req.headers {
        let name = HeaderName::from_bytes(raw_name.as_bytes())
            .map_err(|_| TransportError::Protocol("invalid request header name".to_owned()))?;
        let value = HeaderValue::from_str(&raw_value)
            .map_err(|_| TransportError::Protocol("invalid request header value".to_owned()))?;
        if name == ACCEPT_ENCODING {
            has_accept_encoding = true;
        } else if name == RANGE {
            has_range = true;
        }
        builder = builder.header(name, value);
    }

    // Request gzip automatically unless the caller opted into an explicit
    // Accept-Encoding or a byte Range request (gzip breaks byte offsets, NET-15).
    if !has_accept_encoding && !has_range {
        builder = builder.header(ACCEPT_ENCODING, HeaderValue::from_static("gzip"));
    }

    builder
        .body(Full::new(Bytes::from(req.body)))
        .map_err(|e| TransportError::Protocol(format!("failed to build HTTP request: {e}")))
}

fn headers_to_vec(headers: &HeaderMap, strip_encoding_and_length: bool) -> Vec<(String, String)> {
    headers
        .iter()
        .filter(|(name, _)| {
            !(strip_encoding_and_length && (*name == CONTENT_ENCODING || *name == CONTENT_LENGTH))
        })
        .map(|(name, value)| {
            (
                name.as_str().to_owned(),
                String::from_utf8_lossy(value.as_bytes()).into_owned(),
            )
        })
        .collect()
}

fn classify_client_error(err: hyper_util::client::legacy::Error) -> TransportError {
    if let Some(conn_err) = find_connector_error(&err) {
        return conn_err.0.clone();
    }
    if is_invalid_certificate_error(&err) {
        return TransportError::InvalidCertificate(err.to_string());
    }
    if is_timeout_error(&err) {
        return TransportError::Timeout(err.to_string());
    }
    if err.is_connect() {
        return TransportError::Connection(err.to_string());
    }
    TransportError::Connection(err.to_string())
}

fn classify_hyper_error(err: hyper::Error) -> TransportError {
    if is_invalid_certificate_error(&err) {
        return TransportError::InvalidCertificate(err.to_string());
    }
    if is_timeout_error(&err) {
        return TransportError::Timeout(err.to_string());
    }
    if err.is_closed() || err.is_incomplete_message() || err.is_body_write_aborted() {
        return TransportError::Connection(format!("connection reset: {err}"));
    }
    TransportError::Connection(err.to_string())
}

fn find_connector_error<'a>(mut err: &'a (dyn Error + 'static)) -> Option<&'a ConnectorError> {
    loop {
        if let Some(found) = err.downcast_ref::<ConnectorError>() {
            return Some(found);
        }
        err = err.source()?;
    }
}
