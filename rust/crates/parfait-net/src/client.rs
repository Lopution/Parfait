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
use crate::gzip::{
    decode_buffered, ResponseEncoding, StreamingDecoder, DEFAULT_MAX_STREAM_PUSH_BYTES,
};
use crate::tls::TlsPresentation;

/// Default wire + decompressed byte cap for buffered HTTP responses (16 MiB).
pub const DEFAULT_MAX_BUFFERED_RESPONSE_BYTES: usize = 16 * 1024 * 1024;

/// Maximum DoH wire response byte cap (64 KiB, RFC 8484).
pub const DEFAULT_DOH_MAX_RESPONSE_BYTES: usize = 64 * 1024;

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
    max_total_bytes: Option<usize>,
    wire_bytes: usize,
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
                        if let Some(limit) = self.max_total_bytes {
                            if self.wire_bytes.saturating_add(data.len()) > limit {
                                return Err(TransportError::Protocol(format!(
                                    "response body exceeded {limit} byte limit"
                                )));
                            }
                        }
                        self.wire_bytes = self.wire_bytes.saturating_add(data.len());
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

    /// Sends a request and buffers + decodes the full response body in one call (`NET-05`),
    /// enforcing the default 16 MiB wire and decompressed body cap.
    pub async fn request_bytes(
        &self,
        req: TransportRequest,
        request_cancel: Option<CancellationToken>,
    ) -> Result<BufferedResponse, TransportError> {
        self.request_bytes_with_limit(req, request_cancel, DEFAULT_MAX_BUFFERED_RESPONSE_BYTES)
            .await
    }

    /// Sends a request and buffers + decodes the full response body with an explicit
    /// `max_response_bytes` cap enforced on both wire frames and decompressed output.
    pub async fn request_bytes_with_limit(
        &self,
        req: TransportRequest,
        request_cancel: Option<CancellationToken>,
        max_response_bytes: usize,
    ) -> Result<BufferedResponse, TransportError> {
        if self.is_disposed() {
            return Err(TransportError::ClientDisposed);
        }
        let req_cancel = request_cancel.unwrap_or_default();
        let is_head = req.method.eq_ignore_ascii_case("HEAD");
        let (hyper_req, disable_auto_decompress) = build_hyper_request(req)?;

        let work = async {
            let response = self
                .inner
                .request(hyper_req)
                .await
                .map_err(classify_client_error)?;
            let status = response.status().as_u16();
            let version = HttpProtocolVersion::from(response.version());
            let no_body = is_head || status == 204 || status == 304;
            if !no_body
                && parse_content_length_header(response.headers())
                    .is_some_and(|cl| cl > max_response_bytes as u64)
            {
                return Err(TransportError::Protocol(format!(
                    "response body exceeded {max_response_bytes} byte limit"
                )));
            }
            let encoding = if disable_auto_decompress || no_body {
                ResponseEncoding::Identity
            } else {
                ResponseEncoding::from_headers(response.headers())
            };
            let headers = headers_to_vec(response.headers(), encoding.is_compressed());
            let collected = collect_body_bounded(response.into_body(), max_response_bytes).await?;
            let body = decode_buffered(encoding, &collected, max_response_bytes)?;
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
    ///
    /// Enforces a per-`push()` decompression cap against gzip bombs without placing a total
    /// length cap on large streaming downloads or `/img-original/` transfers.
    pub async fn request_stream(
        &self,
        req: TransportRequest,
        request_cancel: Option<CancellationToken>,
    ) -> Result<StreamingResponse, TransportError> {
        self.request_stream_with_limit(req, request_cancel, None)
            .await
    }

    /// Sends a streaming request with an optional caller-supplied total response byte cap
    /// in addition to the per-`push()` decompression bound.
    pub async fn request_stream_with_limit(
        &self,
        req: TransportRequest,
        request_cancel: Option<CancellationToken>,
        max_total_bytes: Option<usize>,
    ) -> Result<StreamingResponse, TransportError> {
        if self.is_disposed() {
            return Err(TransportError::ClientDisposed);
        }
        let req_cancel = request_cancel.unwrap_or_default();
        let is_head = req.method.eq_ignore_ascii_case("HEAD");
        let (hyper_req, disable_auto_decompress) = build_hyper_request(req)?;

        let send_fut = self.inner.request(hyper_req);
        let response = tokio::select! {
            biased;
            _ = req_cancel.cancelled() => return Err(TransportError::Cancel),
            _ = self.cancel_token.cancelled() => return Err(TransportError::Cancel),
            res = send_fut => res.map_err(classify_client_error)?,
        };

        let status = response.status().as_u16();
        let version = HttpProtocolVersion::from(response.version());
        let no_body = is_head || status == 204 || status == 304;
        if !no_body {
            if let Some(limit) = max_total_bytes {
                if parse_content_length_header(response.headers())
                    .is_some_and(|cl| cl > limit as u64)
                {
                    return Err(TransportError::Protocol(format!(
                        "response body exceeded {limit} byte limit"
                    )));
                }
            }
        }
        let encoding = if disable_auto_decompress || no_body {
            ResponseEncoding::Identity
        } else {
            ResponseEncoding::from_headers(response.headers())
        };
        let headers = headers_to_vec(response.headers(), encoding.is_compressed());
        let decoder = encoding.is_compressed().then(|| {
            StreamingDecoder::with_limits(encoding, DEFAULT_MAX_STREAM_PUSH_BYTES, max_total_bytes)
        });

        Ok(StreamingResponse {
            head: StreamResponseHead {
                status_code: status,
                version,
                headers,
            },
            body: response.into_body(),
            decoder,
            max_total_bytes,
            wire_bytes: 0,
            saw_any_bytes: false,
            client_cancel: self.cancel_token.clone(),
            request_cancel: req_cancel,
        })
    }
}

async fn collect_body_bounded(
    mut body: Incoming,
    max_wire_bytes: usize,
) -> Result<Vec<u8>, TransportError> {
    let mut out = Vec::new();
    while let Some(frame) = body.frame().await {
        let frame = frame.map_err(classify_hyper_error)?;
        if let Ok(data) = frame.into_data() {
            if data.is_empty() {
                continue;
            }
            if out.len().saturating_add(data.len()) > max_wire_bytes {
                return Err(TransportError::Protocol(format!(
                    "response body exceeded {max_wire_bytes} byte limit"
                )));
            }
            out.extend_from_slice(&data);
        }
    }
    Ok(out)
}

fn parse_content_length_header(headers: &HeaderMap) -> Option<u64> {
    headers
        .get(CONTENT_LENGTH)?
        .to_str()
        .ok()?
        .trim()
        .parse::<u64>()
        .ok()
}

fn accept_encoding_requests_identity_only(values: &[String]) -> bool {
    if values.is_empty() {
        return false;
    }
    let mut saw_identity = false;
    for raw in values {
        for part in raw.split(',') {
            let mut segments = part.split(';');
            let coding = segments.next().unwrap_or("").trim().to_ascii_lowercase();
            if coding.is_empty() {
                continue;
            }
            let zero_q = segments.any(|param| {
                let mut kv = param.splitn(2, '=');
                let key = kv.next().unwrap_or("").trim();
                let val = kv.next().unwrap_or("").trim();
                key.eq_ignore_ascii_case("q") && val.parse::<f32>().is_ok_and(|q| q <= 0.0)
            });
            if zero_q {
                continue;
            }
            if coding == "identity" {
                saw_identity = true;
            } else {
                return false;
            }
        }
    }
    saw_identity
}

fn build_hyper_request(
    req: TransportRequest,
) -> Result<(Request<Full<Bytes>>, bool), TransportError> {
    let method = Method::from_bytes(req.method.as_bytes())
        .map_err(|_| TransportError::Protocol("invalid HTTP method".to_owned()))?;
    let uri: Uri = req
        .url
        .parse()
        .map_err(|_| TransportError::Protocol("invalid request URI".to_owned()))?;

    let mut builder = Request::builder().method(method).uri(uri);
    let mut accept_encoding_values = Vec::new();
    let mut has_range = false;

    for (raw_name, raw_value) in req.headers {
        let name = HeaderName::from_bytes(raw_name.as_bytes())
            .map_err(|_| TransportError::Protocol("invalid request header name".to_owned()))?;
        let value = HeaderValue::from_str(&raw_value)
            .map_err(|_| TransportError::Protocol("invalid request header value".to_owned()))?;
        if name == ACCEPT_ENCODING {
            accept_encoding_values.push(raw_value);
        } else if name == RANGE {
            has_range = true;
        }
        builder = builder.header(name, value);
    }

    let disable_auto_decompress = accept_encoding_requests_identity_only(&accept_encoding_values);

    // Request gzip automatically unless the caller opted into an explicit
    // Accept-Encoding or a byte Range request (gzip breaks byte offsets, NET-15).
    if accept_encoding_values.is_empty() && !has_range {
        builder = builder.header(ACCEPT_ENCODING, HeaderValue::from_static("gzip"));
    }

    let built = builder
        .body(Full::new(Bytes::from(req.body)))
        .map_err(|_| TransportError::Protocol("failed to build HTTP request".to_owned()))?;
    Ok((built, disable_auto_decompress))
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

fn has_reset_io_error(mut err: &(dyn Error + 'static)) -> bool {
    loop {
        if let Some(io_err) = err.downcast_ref::<std::io::Error>() {
            if matches!(
                io_err.kind(),
                std::io::ErrorKind::ConnectionReset
                    | std::io::ErrorKind::ConnectionAborted
                    | std::io::ErrorKind::BrokenPipe
                    | std::io::ErrorKind::UnexpectedEof
            ) {
                return true;
            }
        }
        match err.source() {
            Some(next) => err = next,
            None => return false,
        }
    }
}

fn find_hyper_error<'a>(mut err: &'a (dyn Error + 'static)) -> Option<&'a hyper::Error> {
    loop {
        if let Some(found) = err.downcast_ref::<hyper::Error>() {
            return Some(found);
        }
        err = err.source()?;
    }
}

/// Redacts raw `hyper_util` error strings before surfacing (`NET-13`).
fn classify_client_error(err: hyper_util::client::legacy::Error) -> TransportError {
    if let Some(conn_err) = find_connector_error(&err) {
        return conn_err.0.clone();
    }
    if is_invalid_certificate_error(&err) {
        return TransportError::InvalidCertificate("certificate verification failed".to_owned());
    }
    if is_timeout_error(&err) {
        return TransportError::Timeout("request timed out".to_owned());
    }
    if let Some(hyper_err) = find_hyper_error(&err) {
        return classify_hyper_error_ref(hyper_err);
    }
    if has_reset_io_error(&err) {
        return TransportError::Connection("connection reset".to_owned());
    }
    if err.is_connect() {
        return TransportError::Connection("connection failed".to_owned());
    }
    TransportError::Connection("HTTP transport error".to_owned())
}

/// Redacts raw `hyper` error strings before surfacing (`NET-13`).
fn classify_hyper_error(err: hyper::Error) -> TransportError {
    classify_hyper_error_ref(&err)
}

fn classify_hyper_error_ref(err: &hyper::Error) -> TransportError {
    if is_invalid_certificate_error(err) {
        return TransportError::InvalidCertificate("certificate verification failed".to_owned());
    }
    if is_timeout_error(err) {
        return TransportError::Timeout("request timed out".to_owned());
    }
    if err.is_closed()
        || err.is_incomplete_message()
        || err.is_body_write_aborted()
        || err.is_canceled()
        || has_reset_io_error(err)
    {
        return TransportError::Connection("connection reset".to_owned());
    }
    if err.is_parse() {
        return TransportError::Protocol("malformed HTTP response".to_owned());
    }
    TransportError::Connection("HTTP stream error".to_owned())
}

fn find_connector_error<'a>(mut err: &'a (dyn Error + 'static)) -> Option<&'a ConnectorError> {
    loop {
        if let Some(found) = err.downcast_ref::<ConnectorError>() {
            return Some(found);
        }
        err = err.source()?;
    }
}
