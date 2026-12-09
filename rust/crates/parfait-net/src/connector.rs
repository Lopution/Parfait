//! Custom `hyper-util` connector supporting static IP overrides (`NET-01`),
//! connect timeouts, plain HTTP (loopback/dev), and WebPKI-only TLS (`tokio-rustls`).

use std::collections::HashMap;
use std::error::Error;
use std::fmt;
use std::future::Future;
use std::io;
use std::net::{IpAddr, SocketAddr};
use std::pin::Pin;
use std::sync::Arc;
use std::task::{Context, Poll};
use std::time::Duration;

use http::Uri;
use hyper::rt::{Read, ReadBufCursor, Write};
use hyper_util::client::legacy::connect::{Connected, Connection};
use hyper_util::rt::TokioIo;
use rustls::pki_types::ServerName;
use rustls::ClientConfig;
use tokio::net::TcpStream;
use tokio::time::Instant;
use tokio_rustls::client::TlsStream;
use tokio_rustls::TlsConnector;
use tower_service::Service;

use crate::error::{is_invalid_certificate_error, TransportError};

/// Error wrapper returned by [`ParfaitConnector`] so [`crate::ParfaitTransportClient`]
/// can recover the exact structured [`TransportError`] from `hyper_util::Error`.
#[derive(Debug)]
pub struct ConnectorError(pub(crate) TransportError);

impl fmt::Display for ConnectorError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        fmt::Display::fmt(&self.0, f)
    }
}

impl Error for ConnectorError {}

/// Either a plain TCP stream (`http://`) or a `tokio-rustls` TLS stream (`https://`).
pub enum ParfaitStream {
    Plain(TokioIo<TcpStream>),
    Tls(Box<TokioIo<TlsStream<TcpStream>>>),
}

impl Read for ParfaitStream {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: ReadBufCursor<'_>,
    ) -> Poll<io::Result<()>> {
        match self.get_mut() {
            Self::Plain(s) => Pin::new(s).poll_read(cx, buf),
            Self::Tls(s) => Pin::new(&mut **s).poll_read(cx, buf),
        }
    }
}

impl Write for ParfaitStream {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        match self.get_mut() {
            Self::Plain(s) => Pin::new(s).poll_write(cx, buf),
            Self::Tls(s) => Pin::new(&mut **s).poll_write(cx, buf),
        }
    }

    fn poll_flush(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        match self.get_mut() {
            Self::Plain(s) => Pin::new(s).poll_flush(cx),
            Self::Tls(s) => Pin::new(&mut **s).poll_flush(cx),
        }
    }

    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        match self.get_mut() {
            Self::Plain(s) => Pin::new(s).poll_shutdown(cx),
            Self::Tls(s) => Pin::new(&mut **s).poll_shutdown(cx),
        }
    }

    fn is_write_vectored(&self) -> bool {
        match self {
            Self::Plain(s) => s.is_write_vectored(),
            Self::Tls(s) => s.is_write_vectored(),
        }
    }

    fn poll_write_vectored(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        bufs: &[io::IoSlice<'_>],
    ) -> Poll<io::Result<usize>> {
        match self.get_mut() {
            Self::Plain(s) => Pin::new(s).poll_write_vectored(cx, bufs),
            Self::Tls(s) => Pin::new(&mut **s).poll_write_vectored(cx, bufs),
        }
    }
}

impl Connection for ParfaitStream {
    fn connected(&self) -> Connected {
        let base = Connected::new();
        match self {
            Self::Plain(_) => base,
            Self::Tls(s) => {
                let (_, session) = s.inner().get_ref();
                if session.alpn_protocol() == Some(b"h2") {
                    base.negotiated_h2()
                } else {
                    base
                }
            }
        }
    }
}

/// Connector dialing static IP overrides (zero system DNS leak) or system DNS,
/// then wrapping HTTPS connections in `tokio-rustls` with the route's WebPKI config.
#[derive(Clone)]
pub struct ParfaitConnector {
    tls_config: Arc<ClientConfig>,
    dns_overrides: Arc<HashMap<String, Vec<IpAddr>>>,
    connect_timeout: Option<Duration>,
}

impl ParfaitConnector {
    pub fn new(
        tls_config: Arc<ClientConfig>,
        dns_overrides: HashMap<String, Vec<IpAddr>>,
        connect_timeout: Option<Duration>,
    ) -> Self {
        let normalized: HashMap<String, Vec<IpAddr>> = dns_overrides
            .into_iter()
            .map(|(k, v)| (k.to_ascii_lowercase(), v))
            .collect();
        Self {
            tls_config,
            dns_overrides: Arc::new(normalized),
            connect_timeout,
        }
    }
}

impl Service<Uri> for ParfaitConnector {
    type Response = ParfaitStream;
    type Error = ConnectorError;
    type Future = Pin<Box<dyn Future<Output = Result<Self::Response, Self::Error>> + Send>>;

    fn poll_ready(&mut self, _cx: &mut Context<'_>) -> Poll<Result<(), Self::Error>> {
        Poll::Ready(Ok(()))
    }

    fn call(&mut self, uri: Uri) -> Self::Future {
        let tls_config = Arc::clone(&self.tls_config);
        let dns_overrides = Arc::clone(&self.dns_overrides);
        let connect_timeout = self.connect_timeout;

        Box::pin(async move {
            connect_uri(uri, tls_config, dns_overrides, connect_timeout)
                .await
                .map_err(ConnectorError)
        })
    }
}

async fn connect_uri(
    uri: Uri,
    tls_config: Arc<ClientConfig>,
    dns_overrides: Arc<HashMap<String, Vec<IpAddr>>>,
    connect_timeout: Option<Duration>,
) -> Result<ParfaitStream, TransportError> {
    let scheme = uri.scheme_str().unwrap_or("https");
    let is_https = match scheme {
        "https" => true,
        "http" => false,
        other => {
            return Err(TransportError::Protocol(format!(
                "unsupported URI scheme: {other}"
            )))
        }
    };

    let raw_host = uri
        .host()
        .ok_or_else(|| TransportError::Protocol("URI missing host".to_owned()))?;
    let host = raw_host
        .strip_prefix('[')
        .and_then(|s| s.strip_suffix(']'))
        .unwrap_or(raw_host)
        .to_owned();
    let port = uri.port_u16().unwrap_or(if is_https { 443 } else { 80 });
    let deadline = connect_timeout.map(|d| Instant::now() + d);

    let addrs = resolve_addrs(&host, port, &dns_overrides, deadline).await?;
    let tcp = dial_tcp(&addrs, deadline).await?;
    let _ = tcp.set_nodelay(true);

    if !is_https {
        return Ok(ParfaitStream::Plain(TokioIo::new(tcp)));
    }

    let server_name = ServerName::try_from(host)
        .map_err(|_| TransportError::Protocol("invalid TLS server name".to_owned()))?;
    let connector = TlsConnector::from(tls_config);

    let tls_fut = connector.connect(server_name, tcp);
    let tls_res = match deadline {
        Some(dl) => match tokio::time::timeout_at(dl, tls_fut).await {
            Ok(res) => res,
            Err(_) => {
                return Err(TransportError::Timeout(
                    "TLS handshake timed out".to_owned(),
                ))
            }
        },
        None => tls_fut.await,
    };

    match tls_res {
        Ok(stream) => Ok(ParfaitStream::Tls(Box::new(TokioIo::new(stream)))),
        Err(err) => {
            if is_invalid_certificate_error(&err) {
                Err(TransportError::InvalidCertificate(err.to_string()))
            } else {
                Err(TransportError::Connection(format!(
                    "TLS handshake failed: {err}"
                )))
            }
        }
    }
}

async fn resolve_addrs(
    host: &str,
    port: u16,
    dns_overrides: &HashMap<String, Vec<IpAddr>>,
    deadline: Option<Instant>,
) -> Result<Vec<SocketAddr>, TransportError> {
    let key = host.to_ascii_lowercase();
    if let Some(ips) = dns_overrides.get(&key) {
        if ips.is_empty() {
            return Err(TransportError::Connection(
                "DNS override list is empty".to_owned(),
            ));
        }
        return Ok(ips.iter().map(|&ip| SocketAddr::new(ip, port)).collect());
    }

    if let Ok(ip) = host.parse::<IpAddr>() {
        return Ok(vec![SocketAddr::new(ip, port)]);
    }

    let lookup_fut = tokio::net::lookup_host((host, port));
    let resolved = match deadline {
        Some(dl) => match tokio::time::timeout_at(dl, lookup_fut).await {
            Ok(res) => res,
            Err(_) => return Err(TransportError::Timeout("DNS lookup timed out".to_owned())),
        },
        None => lookup_fut.await,
    };

    let addrs: Vec<SocketAddr> = resolved
        .map_err(|e| TransportError::Connection(format!("failed host lookup: {e}")))?
        .collect();
    if addrs.is_empty() {
        return Err(TransportError::Connection(
            "failed host lookup: no addresses".to_owned(),
        ));
    }
    Ok(addrs)
}

async fn dial_tcp(
    addrs: &[SocketAddr],
    deadline: Option<Instant>,
) -> Result<TcpStream, TransportError> {
    let mut last_err: Option<io::Error> = None;
    for &addr in addrs {
        let connect_fut = TcpStream::connect(addr);
        let res = match deadline {
            Some(dl) => match tokio::time::timeout_at(dl, connect_fut).await {
                Ok(r) => r,
                Err(_) => return Err(TransportError::Timeout("connect timed out".to_owned())),
            },
            None => connect_fut.await,
        };
        match res {
            Ok(stream) => return Ok(stream),
            Err(err) => last_err = Some(err),
        }
    }
    let detail = last_err
        .map(|e| e.to_string())
        .unwrap_or_else(|| "no reachable address".to_owned());
    Err(TransportError::Connection(format!(
        "TCP connect failed: {detail}"
    )))
}
