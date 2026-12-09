//! FRB FFI surface for `parfait-net` (`ParfaitTransportClient`).
//!
//! Uses plain structs and unit enums so zero Freezed code generation is required.

use std::collections::HashMap;
use std::fmt;
use std::net::IpAddr;
use std::time::Duration;

use flutter_rust_bridge::frb;
use parfait_net::{
    CancellationToken, HttpVersionMode, ParfaitClientConfig, ParfaitTransportClient,
    TlsPresentation, TransportError, TransportRequest,
};

use crate::frb_generated::StreamSink;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TransportHttpVersionDto {
    Http1Only,
    Negotiate,
    Http2PriorKnowledge,
}

impl From<TransportHttpVersionDto> for HttpVersionMode {
    fn from(v: TransportHttpVersionDto) -> Self {
        match v {
            TransportHttpVersionDto::Http1Only => Self::Http1Only,
            TransportHttpVersionDto::Negotiate => Self::Negotiate,
            TransportHttpVersionDto::Http2PriorKnowledge => Self::Http2PriorKnowledge,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TransportTlsModeDto {
    RealSni,
    Ech,
    NoSni,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TransportDnsOverrideDto {
    pub host: String,
    pub addresses: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TransportClientConfigDto {
    pub http_version: TransportHttpVersionDto,
    pub tls_mode: TransportTlsModeDto,
    pub ech_config_list: Option<Vec<u8>>,
    pub dns_overrides: Vec<TransportDnsOverrideDto>,
    pub connect_timeout_ms: Option<i64>,
    pub timeout_ms: Option<i64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TransportErrorKindDto {
    InvalidCertificate,
    Timeout,
    Cancel,
    Connection,
    Protocol,
    ClientDisposed,
    Other,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TransportFfiError {
    pub kind: TransportErrorKindDto,
    pub message: String,
}

impl fmt::Display for TransportFfiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for TransportFfiError {}

impl From<TransportError> for TransportFfiError {
    fn from(err: TransportError) -> Self {
        let kind = match &err {
            TransportError::InvalidCertificate(_) => TransportErrorKindDto::InvalidCertificate,
            TransportError::Timeout(_) => TransportErrorKindDto::Timeout,
            TransportError::Cancel => TransportErrorKindDto::Cancel,
            TransportError::Connection(_) => TransportErrorKindDto::Connection,
            TransportError::Protocol(_) => TransportErrorKindDto::Protocol,
            TransportError::ClientDisposed => TransportErrorKindDto::ClientDisposed,
            TransportError::Other(_) => TransportErrorKindDto::Other,
        };
        Self {
            kind,
            message: err.to_string(),
        }
    }
}

#[derive(Clone, PartialEq, Eq)]
pub struct TransportHeaderDto {
    pub name: String,
    pub value: String,
}

impl fmt::Debug for TransportHeaderDto {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("TransportHeaderDto")
            .field("name", &self.name)
            .field("value", &"<redacted>")
            .finish()
    }
}

#[derive(Clone, PartialEq, Eq)]
pub struct TransportRequestDto {
    pub method: String,
    pub url: String,
    pub headers: Vec<TransportHeaderDto>,
    pub body: Vec<u8>,
}

impl fmt::Debug for TransportRequestDto {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("TransportRequestDto")
            .field("method", &self.method)
            .field("header_count", &self.headers.len())
            .field("body_len", &self.body.len())
            .finish()
    }
}

#[derive(Clone, PartialEq, Eq)]
pub struct TransportResponseDto {
    pub status_code: u16,
    pub headers: Vec<TransportHeaderDto>,
    pub body: Vec<u8>,
}

impl fmt::Debug for TransportResponseDto {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("TransportResponseDto")
            .field("status_code", &self.status_code)
            .field("header_count", &self.headers.len())
            .field("body_len", &self.body.len())
            .finish()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TransportStreamEventKindDto {
    Head,
    Chunk,
    Error,
}

#[derive(Clone, PartialEq, Eq)]
pub struct TransportStreamEventDto {
    pub kind: TransportStreamEventKindDto,
    pub status_code: Option<u16>,
    pub headers: Option<Vec<TransportHeaderDto>>,
    pub chunk: Option<Vec<u8>>,
    pub error_kind: Option<TransportErrorKindDto>,
    pub error_message: Option<String>,
}

impl fmt::Debug for TransportStreamEventDto {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("TransportStreamEventDto")
            .field("kind", &self.kind)
            .field("status_code", &self.status_code)
            .field("chunk_len", &self.chunk.as_ref().map(Vec::len))
            .field("error_kind", &self.error_kind)
            .finish()
    }
}

#[frb(opaque)]
pub struct NativeTransportClient {
    inner: ParfaitTransportClient,
}

#[frb(opaque)]
pub struct NativeCancelToken {
    pub(crate) inner: CancellationToken,
}

#[frb(sync)]
pub fn transport_cancel_token_new() -> NativeCancelToken {
    NativeCancelToken {
        inner: CancellationToken::new(),
    }
}

#[frb(sync)]
pub fn transport_cancel_token_cancel(token: &NativeCancelToken) {
    token.inner.cancel();
}

#[frb(sync)]
pub fn transport_client_create_sync(
    config: TransportClientConfigDto,
) -> Result<NativeTransportClient, TransportFfiError> {
    let tls = match config.tls_mode {
        TransportTlsModeDto::RealSni => TlsPresentation::RealSni,
        TransportTlsModeDto::NoSni => TlsPresentation::NoSni,
        TransportTlsModeDto::Ech => {
            TlsPresentation::Ech(config.ech_config_list.unwrap_or_default())
        }
    };

    let mut dns_overrides = HashMap::with_capacity(config.dns_overrides.len());
    for entry in config.dns_overrides {
        let mut parsed = Vec::with_capacity(entry.addresses.len());
        for raw_ip in entry.addresses {
            let ip = raw_ip.parse::<IpAddr>().map_err(|_| TransportFfiError {
                kind: TransportErrorKindDto::Protocol,
                message: "invalid DNS override IP address".to_owned(),
            })?;
            parsed.push(ip);
        }
        dns_overrides.insert(entry.host, parsed);
    }

    let connect_timeout = parse_optional_duration(config.connect_timeout_ms)?;
    let timeout = parse_optional_duration(config.timeout_ms)?;

    let inner = ParfaitTransportClient::new(ParfaitClientConfig {
        http_version: config.http_version.into(),
        tls,
        dns_overrides,
        connect_timeout,
        timeout,
    })?;

    Ok(NativeTransportClient { inner })
}

#[frb(sync)]
pub fn transport_client_dispose_sync(client: &NativeTransportClient, cancel_running: bool) {
    client.inner.dispose(cancel_running);
}

#[frb(sync)]
pub fn transport_client_is_disposed(client: &NativeTransportClient) -> bool {
    client.inner.is_disposed()
}

pub async fn transport_request_bytes(
    client: &NativeTransportClient,
    request: TransportRequestDto,
    cancel_token: &NativeCancelToken,
) -> Result<TransportResponseDto, TransportFfiError> {
    let resp = client
        .inner
        .request_bytes(
            into_transport_request(request),
            Some(cancel_token.inner.clone()),
        )
        .await?;
    Ok(TransportResponseDto {
        status_code: resp.status_code,
        headers: resp
            .headers
            .into_iter()
            .map(|(name, value)| TransportHeaderDto { name, value })
            .collect(),
        body: resp.body,
    })
}

pub async fn transport_request_stream(
    client: &NativeTransportClient,
    request: TransportRequestDto,
    cancel_token: &NativeCancelToken,
    sink: StreamSink<TransportStreamEventDto>,
) {
    let mut stream = match client
        .inner
        .request_stream(
            into_transport_request(request),
            Some(cancel_token.inner.clone()),
        )
        .await
    {
        Ok(s) => s,
        Err(err) => {
            let ffi_err: TransportFfiError = err.into();
            let _ = sink.add(TransportStreamEventDto {
                kind: TransportStreamEventKindDto::Error,
                status_code: None,
                headers: None,
                chunk: None,
                error_kind: Some(ffi_err.kind),
                error_message: Some(ffi_err.message),
            });
            return;
        }
    };

    let head_event = TransportStreamEventDto {
        kind: TransportStreamEventKindDto::Head,
        status_code: Some(stream.head.status_code),
        headers: Some(
            stream
                .head
                .headers
                .iter()
                .map(|(name, value)| TransportHeaderDto {
                    name: name.clone(),
                    value: value.clone(),
                })
                .collect(),
        ),
        chunk: None,
        error_kind: None,
        error_message: None,
    };
    if sink.add(head_event).is_err() {
        return;
    }

    loop {
        match stream.next_chunk().await {
            Ok(Some(chunk)) => {
                if sink
                    .add(TransportStreamEventDto {
                        kind: TransportStreamEventKindDto::Chunk,
                        status_code: None,
                        headers: None,
                        chunk: Some(chunk),
                        error_kind: None,
                        error_message: None,
                    })
                    .is_err()
                {
                    return;
                }
            }
            Ok(None) => return,
            Err(err) => {
                let ffi_err: TransportFfiError = err.into();
                let _ = sink.add(TransportStreamEventDto {
                    kind: TransportStreamEventKindDto::Error,
                    status_code: None,
                    headers: None,
                    chunk: None,
                    error_kind: Some(ffi_err.kind),
                    error_message: Some(ffi_err.message),
                });
                return;
            }
        }
    }
}

fn into_transport_request(req: TransportRequestDto) -> TransportRequest {
    TransportRequest {
        method: req.method,
        url: req.url,
        headers: req.headers.into_iter().map(|h| (h.name, h.value)).collect(),
        body: req.body,
    }
}

fn parse_optional_duration(ms: Option<i64>) -> Result<Option<Duration>, TransportFfiError> {
    match ms {
        None => Ok(None),
        Some(v) if v >= 0 => Ok(Some(Duration::from_millis(v as u64))),
        Some(_) => Err(TransportFfiError {
            kind: TransportErrorKindDto::Protocol,
            message: "timeout must be non-negative".to_owned(),
        }),
    }
}
