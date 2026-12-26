//! Deterministic local integration tests for `parfait-net` using loopback
//! `TcpListener` + `rcgen` certificates (zero external network calls, `NET-14`).

use std::collections::HashMap;
use std::io::Write;
use std::net::{IpAddr, Ipv4Addr};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use bytes::Bytes;
use flate2::write::GzEncoder;
use flate2::Compression;
use http::{Response, StatusCode};
use http_body_util::Full;
use hyper::service::service_fn;
use hyper_util::rt::{TokioExecutor, TokioIo};
use hyper_util::server::conn::auto::Builder as ServerBuilder;
use parfait_net::client::HttpProtocolVersion;
use parfait_net::{
    CancellationToken, HttpVersionMode, ParfaitClientConfig, ParfaitTransportClient,
    TlsPresentation, TransportError, TransportRequest,
};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use tokio::net::TcpListener;
use tokio_rustls::TlsAcceptor;

struct LocalTlsServer {
    port: u16,
    cert_der: Vec<u8>,
    observed_sni: Arc<Mutex<Vec<Option<String>>>>,
    observed_accept_encoding: Arc<Mutex<Vec<Option<String>>>>,
}

async fn spawn_local_tls_server(
    san_host: &str,
    server_alpn: Vec<Vec<u8>>,
    delay: Duration,
    gzip_body: bool,
    status: StatusCode,
) -> LocalTlsServer {
    let certified = rcgen::generate_simple_self_signed(vec![san_host.to_owned()])
        .expect("generate self-signed cert");
    let cert_der = certified.cert.der().to_vec();
    let key_der = certified.signing_key.serialize_der();

    let provider = Arc::new(rustls::crypto::aws_lc_rs::default_provider());
    let mut server_cfg = rustls::ServerConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_no_client_auth()
        .with_single_cert(
            vec![CertificateDer::from(cert_der.clone())],
            PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(key_der)),
        )
        .unwrap();
    server_cfg.alpn_protocols = server_alpn;
    let acceptor = TlsAcceptor::from(Arc::new(server_cfg));

    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let observed_sni = Arc::new(Mutex::new(Vec::new()));
    let observed_accept_encoding = Arc::new(Mutex::new(Vec::new()));
    let sni_clone = Arc::clone(&observed_sni);
    let ae_clone = Arc::clone(&observed_accept_encoding);

    tokio::spawn(async move {
        while let Ok((tcp, _)) = listener.accept().await {
            let acceptor = acceptor.clone();
            let sni_log = Arc::clone(&sni_clone);
            let ae_log = Arc::clone(&ae_clone);
            tokio::spawn(async move {
                let Ok(tls_stream) = acceptor.accept(tcp).await else {
                    return;
                };
                let sni = tls_stream.get_ref().1.server_name().map(str::to_owned);
                sni_log.lock().unwrap().push(sni);

                let service = service_fn(move |req: hyper::Request<hyper::body::Incoming>| {
                    let ae_log = Arc::clone(&ae_log);
                    async move {
                        let ae = req
                            .headers()
                            .get(http::header::ACCEPT_ENCODING)
                            .and_then(|v| v.to_str().ok())
                            .map(str::to_owned);
                        ae_log.lock().unwrap().push(ae);

                        if !delay.is_zero() {
                            tokio::time::sleep(delay).await;
                        }

                        let raw_payload = b"parfait-net-payload-".repeat(64);
                        let mut builder = Response::builder().status(status);
                        let body_bytes = if gzip_body {
                            let mut enc = GzEncoder::new(Vec::new(), Compression::default());
                            enc.write_all(&raw_payload).unwrap();
                            let gz = enc.finish().unwrap();
                            builder = builder
                                .header(http::header::CONTENT_ENCODING, "gzip")
                                .header(http::header::CONTENT_LENGTH, gz.len().to_string());
                            gz
                        } else {
                            builder = builder.header(
                                http::header::CONTENT_LENGTH,
                                raw_payload.len().to_string(),
                            );
                            raw_payload
                        };
                        if status == StatusCode::FOUND {
                            builder = builder.header(http::header::LOCATION, "/redirected");
                        }
                        Ok::<_, std::convert::Infallible>(
                            builder.body(Full::new(Bytes::from(body_bytes))).unwrap(),
                        )
                    }
                });

                let _ = ServerBuilder::new(TokioExecutor::new())
                    .serve_connection(TokioIo::new(tls_stream), service)
                    .await;
            });
        }
    });

    LocalTlsServer {
        port,
        cert_der,
        observed_sni,
        observed_accept_encoding,
    }
}

fn override_localhost(host: &str) -> HashMap<String, Vec<IpAddr>> {
    HashMap::from([(host.to_owned(), vec![IpAddr::V4(Ipv4Addr::LOCALHOST)])])
}

#[tokio::test]
async fn static_ip_real_sni_h2_negotiation_and_gzip_decoding() {
    let srv = spawn_local_tls_server(
        "app-api.pixiv.test",
        vec![b"h2".to_vec(), b"http/1.1".to_vec()],
        Duration::ZERO,
        true,
        StatusCode::OK,
    )
    .await;

    let client = ParfaitTransportClient::new_with_extra_roots(
        ParfaitClientConfig {
            http_version: HttpVersionMode::Negotiate,
            tls: TlsPresentation::RealSni,
            dns_overrides: override_localhost("app-api.pixiv.test"),
            connect_timeout: Some(Duration::from_secs(3)),
            timeout: Some(Duration::from_secs(5)),
        },
        std::slice::from_ref(&srv.cert_der),
    )
    .unwrap();

    let resp = client
        .request_bytes(
            TransportRequest {
                method: "GET".to_owned(),
                url: format!("https://app-api.pixiv.test:{}/v1/test", srv.port),
                headers: vec![],
                body: vec![],
            },
            None,
        )
        .await
        .unwrap();

    assert_eq!(resp.status_code, 200);
    assert_eq!(resp.version, HttpProtocolVersion::Http2);
    assert_eq!(resp.body, b"parfait-net-payload-".repeat(64));
    assert!(!resp.headers.iter().any(|(k, _)| k == "content-encoding"));
    assert!(!resp.headers.iter().any(|(k, _)| k == "content-length"));
    assert_eq!(
        srv.observed_sni.lock().unwrap().as_slice(),
        &[Some("app-api.pixiv.test".to_owned())]
    );
    assert_eq!(
        srv.observed_accept_encoding.lock().unwrap().as_slice(),
        &[Some("gzip".to_owned())]
    );
}

#[tokio::test]
async fn http1_only_no_sni_streaming_gzip_and_range_skips_gzip_header() {
    let srv = spawn_local_tls_server(
        "i.pximg.test",
        vec![b"h2".to_vec(), b"http/1.1".to_vec()],
        Duration::ZERO,
        true,
        StatusCode::OK,
    )
    .await;

    let client = ParfaitTransportClient::new_with_extra_roots(
        ParfaitClientConfig {
            http_version: HttpVersionMode::Http1Only,
            tls: TlsPresentation::NoSni,
            dns_overrides: override_localhost("i.pximg.test"),
            connect_timeout: Some(Duration::from_secs(3)),
            timeout: None,
        },
        std::slice::from_ref(&srv.cert_der),
    )
    .unwrap();

    let mut stream = client
        .request_stream(
            TransportRequest {
                method: "GET".to_owned(),
                url: format!("https://i.pximg.test:{}/img-original/a.jpg", srv.port),
                headers: vec![],
                body: vec![],
            },
            None,
        )
        .await
        .unwrap();

    assert_eq!(stream.head.status_code, 200);
    assert_eq!(stream.head.version, HttpProtocolVersion::Http11);
    let mut assembled = Vec::new();
    while let Some(chunk) = stream.next_chunk().await.unwrap() {
        assembled.extend_from_slice(&chunk);
    }
    assert_eq!(assembled, b"parfait-net-payload-".repeat(64));
    // Server must see empty SNI (None) while client still verified cert for i.pximg.test!
    assert_eq!(srv.observed_sni.lock().unwrap()[0], None);

    // Range requests must NOT inject Accept-Encoding: gzip (NET-15).
    let _ = client
        .request_bytes(
            TransportRequest {
                method: "GET".to_owned(),
                url: format!("https://i.pximg.test:{}/img-original/a.jpg", srv.port),
                headers: vec![("Range".to_owned(), "bytes=0-15".to_owned())],
                body: vec![],
            },
            None,
        )
        .await
        .unwrap();
    assert_eq!(srv.observed_accept_encoding.lock().unwrap()[1], None);
}

#[tokio::test]
async fn untrusted_cert_maps_structurally_to_invalid_certificate_for_real_and_no_sni() {
    let srv = spawn_local_tls_server(
        "untrusted.pixiv.test",
        vec![b"http/1.1".to_vec()],
        Duration::ZERO,
        false,
        StatusCode::OK,
    )
    .await;

    for tls in [TlsPresentation::RealSni, TlsPresentation::NoSni] {
        let client = ParfaitTransportClient::new(ParfaitClientConfig {
            http_version: HttpVersionMode::Http1Only,
            tls,
            dns_overrides: override_localhost("untrusted.pixiv.test"),
            connect_timeout: Some(Duration::from_secs(3)),
            timeout: Some(Duration::from_secs(3)),
        })
        .unwrap();

        let err = client
            .request_bytes(
                TransportRequest {
                    method: "GET".to_owned(),
                    url: format!("https://untrusted.pixiv.test:{}/", srv.port),
                    headers: vec![],
                    body: vec![],
                },
                None,
            )
            .await
            .unwrap_err();
        assert!(
            matches!(err, TransportError::InvalidCertificate(_)),
            "expected InvalidCertificate, got {err:?}"
        );
    }
}

#[tokio::test]
async fn timeout_cancel_and_no_redirect_behave_deterministically() {
    // 1. Timeout
    let slow_srv = spawn_local_tls_server(
        "slow.pixiv.test",
        vec![b"http/1.1".to_vec()],
        Duration::from_secs(2),
        false,
        StatusCode::OK,
    )
    .await;

    let timeout_client = ParfaitTransportClient::new_with_extra_roots(
        ParfaitClientConfig {
            http_version: HttpVersionMode::Http1Only,
            tls: TlsPresentation::RealSni,
            dns_overrides: override_localhost("slow.pixiv.test"),
            connect_timeout: Some(Duration::from_secs(3)),
            timeout: Some(Duration::from_millis(120)),
        },
        std::slice::from_ref(&slow_srv.cert_der),
    )
    .unwrap();

    let timeout_err = timeout_client
        .request_bytes(
            TransportRequest {
                method: "GET".to_owned(),
                url: format!("https://slow.pixiv.test:{}/slow", slow_srv.port),
                headers: vec![],
                body: vec![],
            },
            None,
        )
        .await
        .unwrap_err();
    assert!(matches!(timeout_err, TransportError::Timeout(_)));

    // 2. Cooperative cancellation
    let cancel_client = ParfaitTransportClient::new_with_extra_roots(
        ParfaitClientConfig {
            http_version: HttpVersionMode::Http1Only,
            tls: TlsPresentation::RealSni,
            dns_overrides: override_localhost("slow.pixiv.test"),
            connect_timeout: Some(Duration::from_secs(3)),
            timeout: Some(Duration::from_secs(5)),
        },
        std::slice::from_ref(&slow_srv.cert_der),
    )
    .unwrap();
    let token = CancellationToken::new();
    let token_bg = token.clone();
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_millis(80)).await;
        token_bg.cancel();
    });
    let cancel_err = cancel_client
        .request_bytes(
            TransportRequest {
                method: "GET".to_owned(),
                url: format!("https://slow.pixiv.test:{}/slow", slow_srv.port),
                headers: vec![],
                body: vec![],
            },
            Some(token),
        )
        .await
        .unwrap_err();
    assert_eq!(cancel_err, TransportError::Cancel);

    // 3. Redirects are NOT followed (302 returned verbatim, NET-02)
    let redir_srv = spawn_local_tls_server(
        "redir.pixiv.test",
        vec![b"http/1.1".to_vec()],
        Duration::ZERO,
        false,
        StatusCode::FOUND,
    )
    .await;
    let redir_client = ParfaitTransportClient::new_with_extra_roots(
        ParfaitClientConfig {
            http_version: HttpVersionMode::Http1Only,
            tls: TlsPresentation::RealSni,
            dns_overrides: override_localhost("redir.pixiv.test"),
            connect_timeout: Some(Duration::from_secs(3)),
            timeout: Some(Duration::from_secs(3)),
        },
        std::slice::from_ref(&redir_srv.cert_der),
    )
    .unwrap();
    let redir_resp = redir_client
        .request_bytes(
            TransportRequest {
                method: "GET".to_owned(),
                url: format!("https://redir.pixiv.test:{}/start", redir_srv.port),
                headers: vec![],
                body: vec![],
            },
            None,
        )
        .await
        .unwrap();
    assert_eq!(redir_resp.status_code, 302);
}

#[tokio::test]
async fn plain_http_loopback_and_mid_stream_cancel_and_redacted_debug() {
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
    let port = listener.local_addr().unwrap().port();
    tokio::spawn(async move {
        while let Ok((tcp, _)) = listener.accept().await {
            tokio::spawn(async move {
                let service = service_fn(|req: hyper::Request<hyper::body::Incoming>| async move {
                    if req.uri().path() == "/slow-stream" {
                        tokio::time::sleep(Duration::from_secs(5)).await;
                    }
                    Ok::<_, std::convert::Infallible>(
                        Response::builder()
                            .status(StatusCode::OK)
                            .header(http::header::SET_COOKIE, "PHPSESSID=secret-cookie-val")
                            .body(Full::new(Bytes::from_static(
                                b"{\"access_token\":\"secret-oauth-body\"}",
                            )))
                            .unwrap(),
                    )
                });
                let _ = ServerBuilder::new(TokioExecutor::new())
                    .serve_connection(TokioIo::new(tcp), service)
                    .await;
            });
        }
    });

    let client = ParfaitTransportClient::new(ParfaitClientConfig::default()).unwrap();
    let req = TransportRequest {
        method: "GET".to_owned(),
        url: format!("http://127.0.0.1:{port}/__pixiv__/app-api.pixiv.net/v1/ok?token=secret"),
        headers: vec![("Authorization".to_owned(), "Bearer secret-tok".to_owned())],
        body: vec![],
    };
    let req_dbg = format!("{req:?}");
    assert!(!req_dbg.contains("secret-tok"));
    assert!(!req_dbg.contains("token=secret"));

    let resp = client.request_bytes(req, None).await.unwrap();
    assert_eq!(resp.status_code, 200);
    assert_eq!(resp.body, b"{\"access_token\":\"secret-oauth-body\"}");
    let resp_dbg = format!("{resp:?}");
    assert!(!resp_dbg.contains("secret-cookie-val"));
    assert!(!resp_dbg.contains("secret-oauth-body"));

    let stream = client
        .request_stream(
            TransportRequest {
                method: "GET".to_owned(),
                url: format!("http://127.0.0.1:{port}/head-redact"),
                headers: vec![],
                body: vec![],
            },
            None,
        )
        .await
        .unwrap();
    let head_dbg = format!("{:?}", stream.head);
    assert!(!head_dbg.contains("secret-cookie-val"));
    drop(stream);

    // Cooperative cancel during streaming header wait returns Cancel immediately.
    let token = CancellationToken::new();
    let cancel_bg = token.clone();
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_millis(60)).await;
        cancel_bg.cancel();
    });
    let err = client
        .request_stream(
            TransportRequest {
                method: "GET".to_owned(),
                url: format!("http://127.0.0.1:{port}/slow-stream"),
                headers: vec![],
                body: vec![],
            },
            Some(token),
        )
        .await
        .err()
        .expect("must cancel");
    assert_eq!(err, TransportError::Cancel);
}

#[tokio::test]
async fn buffered_wire_cap_gzip_bomb_identity_non_decompress_doh_cap_and_hyper_redaction() {
    use parfait_net::resolver::{DohWireTransport, ParfaitDohTransport, ResolverError};
    use tokio::io::AsyncWriteExt;

    // Pre-build a 256 KiB gzip bomb (~300 bytes compressed) and a 100 KiB raw payload.
    let bomb_plain = vec![b'Z'; 256 * 1024];
    let mut gz_enc = GzEncoder::new(Vec::new(), Compression::best());
    gz_enc.write_all(&bomb_plain).unwrap();
    let gz_bomb = gz_enc.finish().unwrap();
    assert!(gz_bomb.len() < 1024);

    let big_wire = vec![b'W'; 100 * 1024];
    let gz_bomb_srv = gz_bomb.clone();
    let big_wire_srv = big_wire.clone();

    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
    let port = listener.local_addr().unwrap().port();
    tokio::spawn(async move {
        while let Ok((tcp, _)) = listener.accept().await {
            let gz_bomb = gz_bomb_srv.clone();
            let big_wire = big_wire_srv.clone();
            tokio::spawn(async move {
                let service = service_fn(move |req: hyper::Request<hyper::body::Incoming>| {
                    let gz_bomb = gz_bomb.clone();
                    let big_wire = big_wire.clone();
                    async move {
                        let resp = match req.uri().path() {
                            "/gzip-bomb" => Response::builder()
                                .status(StatusCode::OK)
                                .header(http::header::CONTENT_ENCODING, "gzip")
                                .body(Full::new(Bytes::from(gz_bomb)))
                                .unwrap(),
                            "/big-wire" => Response::builder()
                                .status(StatusCode::OK)
                                .body(Full::new(Bytes::from(big_wire)))
                                .unwrap(),
                            _ => Response::builder()
                                .status(StatusCode::OK)
                                .body(Full::new(Bytes::from_static(b"ok")))
                                .unwrap(),
                        };
                        Ok::<_, std::convert::Infallible>(resp)
                    }
                });
                let _ = ServerBuilder::new(TokioExecutor::new())
                    .serve_connection(TokioIo::new(tcp), service)
                    .await;
            });
        }
    });

    let client = ParfaitTransportClient::new(ParfaitClientConfig::default()).unwrap();

    // 1. Wire body cap rejects oversized buffered response.
    let wire_err = client
        .request_bytes_with_limit(
            TransportRequest {
                method: "GET".to_owned(),
                url: format!("http://127.0.0.1:{port}/big-wire"),
                headers: vec![],
                body: vec![],
            },
            None,
            16 * 1024,
        )
        .await
        .unwrap_err();
    assert!(matches!(wire_err, TransportError::Protocol(msg) if msg.contains("exceeded")));

    // 2. Buffered gzip bomb is rejected by decode_buffered cap even though wire bytes are < 1 KiB.
    let bomb_err = client
        .request_bytes_with_limit(
            TransportRequest {
                method: "GET".to_owned(),
                url: format!("http://127.0.0.1:{port}/gzip-bomb"),
                headers: vec![],
                body: vec![],
            },
            None,
            16 * 1024,
        )
        .await
        .unwrap_err();
    assert!(matches!(bomb_err, TransportError::Protocol(msg) if msg.contains("exceeded")));

    // 3. Streaming gzip bomb with optional total cap is rejected cleanly.
    let mut stream = client
        .request_stream_with_limit(
            TransportRequest {
                method: "GET".to_owned(),
                url: format!("http://127.0.0.1:{port}/gzip-bomb"),
                headers: vec![],
                body: vec![],
            },
            None,
            Some(16 * 1024),
        )
        .await
        .unwrap();
    let stream_bomb_err = stream.next_chunk().await.unwrap_err();
    assert!(matches!(stream_bomb_err, TransportError::Protocol(msg) if msg.contains("limit")));

    // 4. Outbound `Accept-Encoding: identity` MUST disable automatic gzip decompression
    //    for BOTH buffered and streaming responses (closing ParfaitDohTransport bypass).
    let id_resp = client
        .request_bytes_with_limit(
            TransportRequest {
                method: "GET".to_owned(),
                url: format!("http://127.0.0.1:{port}/gzip-bomb"),
                headers: vec![("accept-encoding".to_owned(), "identity".to_owned())],
                body: vec![],
            },
            None,
            16 * 1024,
        )
        .await
        .unwrap();
    assert_eq!(id_resp.body, gz_bomb);
    assert!(id_resp
        .headers
        .iter()
        .any(|(k, v)| k == "content-encoding" && v == "gzip"));

    let mut id_stream = client
        .request_stream_with_limit(
            TransportRequest {
                method: "GET".to_owned(),
                url: format!("http://127.0.0.1:{port}/gzip-bomb"),
                headers: vec![("Accept-Encoding".to_owned(), "IDENTITY".to_owned())],
                body: vec![],
            },
            None,
            Some(16 * 1024),
        )
        .await
        .unwrap();
    assert!(id_stream
        .head
        .headers
        .iter()
        .any(|(k, v)| k == "content-encoding" && v == "gzip"));
    let mut raw_chunks = Vec::new();
    while let Some(chunk) = id_stream.next_chunk().await.unwrap() {
        raw_chunks.extend_from_slice(&chunk);
    }
    assert_eq!(raw_chunks, gz_bomb);

    // 5. ParfaitDohTransport enforces the 64 KiB cap even if caller passes a larger limit,
    //    and does NOT decompress a Content-Encoding: gzip response.
    let doh_transport = ParfaitDohTransport::new(HashMap::new(), Duration::from_secs(3)).unwrap();
    let doh_big_err = doh_transport
        .post_dns(
            format!("http://127.0.0.1:{port}/big-wire"),
            vec![0, 1],
            Duration::from_secs(3),
            1024 * 1024,
        )
        .await
        .unwrap_err();
    assert!(matches!(doh_big_err, ResolverError::Resolution(msg) if msg.contains("too large")));

    let (doh_status, doh_gz_raw) = doh_transport
        .post_dns(
            format!("http://127.0.0.1:{port}/gzip-bomb"),
            vec![0, 1],
            Duration::from_secs(3),
            64 * 1024,
        )
        .await
        .unwrap();
    assert_eq!(doh_status, 200);
    assert_eq!(doh_gz_raw, gz_bomb);

    // 6. Raw hyper errors (malformed HTTP / abrupt close) are redacted (NET-13):
    //    no query secrets or raw wire bytes leak into TransportError strings.
    let bad_listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
    let bad_port = bad_listener.local_addr().unwrap().port();
    tokio::spawn(async move {
        if let Ok((mut tcp, _)) = bad_listener.accept().await {
            let _ = tcp
                .write_all(b"NOT_HTTP_SECRET_LEAK_TOKEN_999\r\n\r\n")
                .await;
            let _ = tcp.shutdown().await;
        }
    });
    let secret_query = "super-secret-query-param-xyz";
    let bad_err = client
        .request_bytes(
            TransportRequest {
                method: "GET".to_owned(),
                url: format!("http://127.0.0.1:{bad_port}/v1/secret?token={secret_query}"),
                headers: vec![],
                body: vec![],
            },
            None,
        )
        .await
        .unwrap_err();
    let rendered = format!("{bad_err} | {bad_err:?}");
    assert!(
        !rendered.contains(secret_query),
        "leaked URL query: {rendered}"
    );
    assert!(
        !rendered.contains("NOT_HTTP_SECRET_LEAK_TOKEN_999"),
        "leaked raw hyper wire string: {rendered}"
    );
}
