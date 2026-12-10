//! Deterministic loopback TLS integration tests for `parfait-net::{resolver,policy}`
//! (zero live network calls, `NET-14`).

use std::collections::HashMap;
use std::net::{IpAddr, Ipv4Addr};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use bytes::Bytes;
use http::{Response, StatusCode};
use http_body_util::{BodyExt, Full};
use hyper::service::service_fn;
use hyper_util::rt::{TokioExecutor, TokioIo};
use hyper_util::server::conn::auto::Builder as ServerBuilder;
use parfait_core::net::destination::{
    NetworkFailureKind, NetworkMode, NetworkRouteKind, PixivDestinationPurpose,
};
use parfait_core::net::dns::{decode_response, DNS_TYPE_A, DNS_TYPE_HTTPS};
use parfait_net::policy::{
    ContinuedFetchConfig, ParfaitNetworkPolicy, PolicyConfig, PolicyContinuedOutcome,
    PolicyHttpRequest,
};
use parfait_net::resolver::{
    system_clock, DohResolver, DohResolverConfig, NetworkRevision, ParfaitDohTransport,
    SecureResolver,
};
use parfait_net::CancellationToken;
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use tokio::net::TcpListener;
use tokio_rustls::TlsAcceptor;

fn build_a_packet(id: u16, host: &str, ip: [u8; 4], ttl: u32) -> Vec<u8> {
    let mut out = Vec::new();
    out.extend_from_slice(&id.to_be_bytes());
    out.extend_from_slice(&0x8180u16.to_be_bytes());
    out.extend_from_slice(&1u16.to_be_bytes());
    out.extend_from_slice(&1u16.to_be_bytes());
    out.extend_from_slice(&0u16.to_be_bytes());
    out.extend_from_slice(&0u16.to_be_bytes());
    for label in host.split('.') {
        out.push(label.len() as u8);
        out.extend_from_slice(label.as_bytes());
    }
    out.push(0);
    out.extend_from_slice(&DNS_TYPE_A.to_be_bytes());
    out.extend_from_slice(&1u16.to_be_bytes());
    out.extend_from_slice(&[0xc0, 0x0c]);
    out.extend_from_slice(&DNS_TYPE_A.to_be_bytes());
    out.extend_from_slice(&1u16.to_be_bytes());
    out.extend_from_slice(&ttl.to_be_bytes());
    out.extend_from_slice(&4u16.to_be_bytes());
    out.extend_from_slice(&ip);
    out
}

fn build_https_packet(id: u16, host: &str, ech: &[u8], hint: [u8; 4], ttl: u32) -> Vec<u8> {
    let mut rdata = Vec::new();
    rdata.extend_from_slice(&1u16.to_be_bytes());
    rdata.push(0);
    rdata.extend_from_slice(&4u16.to_be_bytes());
    rdata.extend_from_slice(&4u16.to_be_bytes());
    rdata.extend_from_slice(&hint);
    rdata.extend_from_slice(&5u16.to_be_bytes());
    rdata.extend_from_slice(&(ech.len() as u16).to_be_bytes());
    rdata.extend_from_slice(ech);

    let mut out = Vec::new();
    out.extend_from_slice(&id.to_be_bytes());
    out.extend_from_slice(&0x8180u16.to_be_bytes());
    out.extend_from_slice(&1u16.to_be_bytes());
    out.extend_from_slice(&1u16.to_be_bytes());
    out.extend_from_slice(&0u16.to_be_bytes());
    out.extend_from_slice(&0u16.to_be_bytes());
    for label in host.split('.') {
        out.push(label.len() as u8);
        out.extend_from_slice(label.as_bytes());
    }
    out.push(0);
    out.extend_from_slice(&DNS_TYPE_HTTPS.to_be_bytes());
    out.extend_from_slice(&1u16.to_be_bytes());
    out.extend_from_slice(&[0xc0, 0x0c]);
    out.extend_from_slice(&DNS_TYPE_HTTPS.to_be_bytes());
    out.extend_from_slice(&1u16.to_be_bytes());
    out.extend_from_slice(&ttl.to_be_bytes());
    out.extend_from_slice(&(rdata.len() as u16).to_be_bytes());
    out.extend_from_slice(&rdata);
    out
}

async fn spawn_local_doh_server(
    san_host: &str,
    answer_ip: [u8; 4],
) -> (u16, Vec<u8>, Arc<Mutex<usize>>) {
    let certified =
        rcgen::generate_simple_self_signed(vec![san_host.to_owned()]).expect("self-signed cert");
    let cert_der = certified.cert.der().to_vec();
    let key_der = certified.key_pair.serialize_der();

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
    server_cfg.alpn_protocols = vec![b"h2".to_vec(), b"http/1.1".to_vec()];
    let acceptor = TlsAcceptor::from(Arc::new(server_cfg));

    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let hits = Arc::new(Mutex::new(0usize));
    let hits_clone = Arc::clone(&hits);

    tokio::spawn(async move {
        while let Ok((tcp, _)) = listener.accept().await {
            let acceptor = acceptor.clone();
            let hits_ref = Arc::clone(&hits_clone);
            tokio::spawn(async move {
                let Ok(tls) = acceptor.accept(tcp).await else {
                    return;
                };
                let service = service_fn(move |req: hyper::Request<hyper::body::Incoming>| {
                    let hits_ref = Arc::clone(&hits_ref);
                    async move {
                        *hits_ref.lock().unwrap() += 1;
                        let body = req.into_body().collect().await.unwrap().to_bytes();
                        let decoded = decode_response(&body).unwrap();
                        let q = decoded.question.unwrap();
                        let resp_bytes = if q.qtype == DNS_TYPE_HTTPS {
                            build_https_packet(
                                decoded.id,
                                &q.name,
                                &[0x00, 0x04, 0xfe, 0x0d],
                                [104, 18, 10, 118],
                                120,
                            )
                        } else {
                            build_a_packet(decoded.id, &q.name, answer_ip, 90)
                        };
                        Ok::<_, hyper::Error>(
                            Response::builder()
                                .status(StatusCode::OK)
                                .header("content-type", "application/dns-message")
                                .body(Full::new(Bytes::from(resp_bytes)))
                                .unwrap(),
                        )
                    }
                });
                let _ = ServerBuilder::new(TokioExecutor::new())
                    .serve_connection(TokioIo::new(tls), service)
                    .await;
            });
        }
    });

    (port, cert_der, hits)
}

#[tokio::test]
async fn doh_resolver_executes_real_rfc8484_over_loopback_tls_and_rebinds_initial_identity() {
    let doh_host = "doh.parfait.test";
    let (port, cert_der, hits) = spawn_local_doh_server(doh_host, [104, 18, 10, 118]).await;

    let mut overrides = HashMap::new();
    overrides.insert(doh_host.to_owned(), vec![IpAddr::V4(Ipv4Addr::LOCALHOST)]);

    let transport = Arc::new(
        ParfaitDohTransport::new_with_extra_roots(
            overrides.clone(),
            Duration::from_secs(5),
            &[cert_der],
        )
        .unwrap(),
    );
    let endpoint = format!("https://{doh_host}:{port}/dns-query");
    let cfg = DohResolverConfig {
        endpoint_urls: vec![endpoint.clone()],
        ech_endpoint_urls: vec![endpoint],
        host_overrides: overrides,
        ..DohResolverConfig::default()
    };
    let resolver = DohResolver::with_transport(cfg, transport, system_clock()).unwrap();

    let rev0 = NetworkRevision::initial();
    let resolved = resolver
        .resolve("app-api.pixiv.net".into(), rev0.clone(), None)
        .await
        .unwrap();
    assert_eq!(
        resolved.addresses,
        vec![IpAddr::V4(Ipv4Addr::new(104, 18, 10, 118))]
    );
    assert_eq!(resolved.ttl, Duration::from_secs(90));
    assert_eq!(*hits.lock().unwrap(), 1);

    let ech = resolver
        .lookup_ech_config("cloudflare-ech.com".into(), rev0, None)
        .await
        .unwrap();
    assert_eq!(ech.ech_config, vec![0x00, 0x04, 0xfe, 0x0d]);
    assert_eq!(*hits.lock().unwrap(), 2);

    // Rebinding initial identity keeps cached address + ECH warm without extra wire queries (NET-19).
    resolver.rebind_initial_identity("mobile:46001");
    let rebound = NetworkRevision::new(0, "mobile:46001");
    let cached = resolver
        .resolve("app-api.pixiv.net".into(), rebound.clone(), None)
        .await
        .unwrap();
    assert_eq!(cached.revision, rebound);
    assert!(resolver
        .cached_ech_config("cloudflare-ech.com", &rebound)
        .is_some());
    assert_eq!(*hits.lock().unwrap(), 2);

    resolver.dispose();
}

#[tokio::test]
async fn policy_direct_only_and_continued_fetch_validate_allowlist_and_redacted_diagnostics() {
    let doh_host = "doh.parfait.test";
    let (port, cert_der, _) = spawn_local_doh_server(doh_host, [104, 18, 10, 118]).await;
    let mut overrides = HashMap::new();
    overrides.insert(doh_host.to_owned(), vec![IpAddr::V4(Ipv4Addr::LOCALHOST)]);
    let transport = Arc::new(
        ParfaitDohTransport::new_with_extra_roots(
            overrides.clone(),
            Duration::from_secs(5),
            &[cert_der],
        )
        .unwrap(),
    );
    let endpoint = format!("https://{doh_host}:{port}/dns-query");
    let resolver = Arc::new(
        DohResolver::with_transport(
            DohResolverConfig {
                endpoint_urls: vec![endpoint.clone()],
                ech_endpoint_urls: vec![endpoint],
                host_overrides: overrides,
                ..DohResolverConfig::default()
            },
            transport,
            system_clock(),
        )
        .unwrap(),
    );

    let mut cfg = PolicyConfig {
        mode: NetworkMode::DirectOnly,
        ..PolicyConfig::default()
    };
    cfg.local_network_blocked_hosts
        .insert("blocked.pixiv.re".to_owned());
    cfg.extra_image_hosts.insert("blocked.pixiv.re".to_owned());
    let policy = Arc::new(ParfaitNetworkPolicy::new(cfg, resolver));

    // Disallowed host rejected before any network I/O (NET-02).
    let err = policy
        .execute_buffered(
            PolicyHttpRequest {
                purpose: PixivDestinationPurpose::AppApi,
                method: "GET".into(),
                url: "https://evil.example.com/v1/test?token=secret123".into(),
                headers: vec![("authorization".into(), "Bearer supersecret".into())],
                body: Vec::new(),
                background: false,
                pin: None,
                track: None,
            },
            None,
        )
        .await
        .err()
        .unwrap();
    assert!(!format!("{err:?}").contains("secret123"));
    assert!(!format!("{err:?}").contains("supersecret"));

    // Local-network blocked host rejected before connecting (NET-17).
    let blocked_err = policy
        .execute_continued_fetch(
            PolicyHttpRequest {
                purpose: PixivDestinationPurpose::Image,
                method: "GET".into(),
                url: "https://blocked.pixiv.re/img/1.jpg".into(),
                headers: Vec::new(),
                body: Vec::new(),
                background: false,
                pin: None,
                track: None,
            },
            ContinuedFetchConfig::default(),
            Some(CancellationToken::new()),
        )
        .await
        .err()
        .unwrap();
    assert!(matches!(
        blocked_err,
        parfait_net::PolicyError::LocalNetworkBlocked(ref h) if h == "blocked.pixiv.re"
    ));

    // Verify PolicyContinuedOutcome type compiles and NET-13 diagnostics debug stays redacted.
    policy.record_failure(
        "app-api.pixiv.net",
        PixivDestinationPurpose::AppApi,
        &parfait_net::NetworkRoute::doh_real_sni(
            policy.revision(),
            IpAddr::V4(Ipv4Addr::new(104, 18, 10, 118)),
            parfait_net::DnsSource::Doh,
            Some(60_000),
        ),
        NetworkFailureKind::Connect,
        55,
        "baseline",
    );
    let diag_str = format!("{:?}", policy.diagnostics_events());
    assert!(diag_str.contains("app-api.pixiv.net"));
    assert!(diag_str.contains("DohRealSni"));
    assert!(!diag_str.contains("104.18.10.118"));
    let _ = std::mem::size_of::<PolicyContinuedOutcome>();
    let _ = NetworkRouteKind::Direct;

    policy.dispose();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn continued_fetch_image_range_and_client_error_do_not_deadlock_policy_state() {
    let certified =
        rcgen::generate_simple_self_signed(vec!["i.pximg.net".to_owned()]).expect("cert");
    let cert_der = certified.cert.der().to_vec();
    let key_der = certified.key_pair.serialize_der();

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
    server_cfg.alpn_protocols = vec![b"http/1.1".to_vec()];
    let acceptor = TlsAcceptor::from(Arc::new(server_cfg));

    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let hits = Arc::new(Mutex::new(0usize));
    let hits_server = Arc::clone(&hits);
    let server = tokio::spawn(async move {
        while let Ok((tcp, _)) = listener.accept().await {
            let acceptor = acceptor.clone();
            let hits_conn = Arc::clone(&hits_server);
            tokio::spawn(async move {
                let Ok(tls) = acceptor.accept(tcp).await else {
                    return;
                };
                let service = service_fn(move |req: hyper::Request<hyper::body::Incoming>| {
                    let hits_req = Arc::clone(&hits_conn);
                    async move {
                        *hits_req.lock().unwrap() += 1;
                        let path = req.uri().path().to_owned();
                        let resp = if path.contains("not-found") {
                            Response::builder()
                                .status(StatusCode::NOT_FOUND)
                                .body(Full::new(Bytes::from_static(b"missing")))
                                .unwrap()
                        } else if req.headers().contains_key("range") {
                            Response::builder()
                                .status(StatusCode::PARTIAL_CONTENT)
                                .header("content-range", "bytes 0-3/8")
                                .body(Full::new(Bytes::from_static(b"1234")))
                                .unwrap()
                        } else {
                            Response::builder()
                                .status(StatusCode::OK)
                                .body(Full::new(Bytes::from_static(b"12345678")))
                                .unwrap()
                        };
                        Ok::<_, hyper::Error>(resp)
                    }
                });
                let _ = ServerBuilder::new(TokioExecutor::new())
                    .serve_connection(TokioIo::new(tls), service)
                    .await;
            });
        }
    });

    struct OfflineResolver;
    impl SecureResolver for OfflineResolver {
        fn resolve(
            &self,
            _host: String,
            _revision: NetworkRevision,
            _cancel: Option<CancellationToken>,
        ) -> parfait_net::resolver::BoxFuture<
            'static,
            Result<parfait_net::resolver::ResolvedHost, parfait_net::resolver::ResolverError>,
        > {
            Box::pin(async {
                Err(parfait_net::resolver::ResolverError::Resolution(
                    "offline test resolver".into(),
                ))
            })
        }
    }

    let resolver: Arc<dyn SecureResolver> = Arc::new(OfflineResolver);
    let policy = Arc::new(ParfaitNetworkPolicy::new(
        PolicyConfig {
            bootstrap_no_sni_enabled: true,
            ..PolicyConfig::default()
        },
        resolver,
    ));
    policy.set_test_tls_loopback(Some(port), vec![cert_der]);
    policy.seed_fast_route("i.pximg.net", IpAddr::V4(Ipv4Addr::LOCALHOST));
    let origin_route = policy.origin_route_for("i.pximg.net", None, None);
    assert_eq!(origin_route.address, Some(IpAddr::V4(Ipv4Addr::LOCALHOST)));
    assert!(
        origin_route.image_candidate().is_some(),
        "BootstrapNoSni origin route must carry an image candidate key"
    );

    // 1. Range 206 response on an observed Pixiv image route previously
    //    self-deadlocked `ParfaitNetworkPolicy.state` via temporary MutexGuard
    //    lifetime in `if let Some(cand) = self.lock_state().current_candidate(...)`.
    let policy_for_range = Arc::clone(&policy);
    let range_outcome = tokio::time::timeout(
        Duration::from_secs(3),
        tokio::spawn(async move {
            policy_for_range
                .execute_continued_fetch(
                    PolicyHttpRequest {
                        purpose: PixivDestinationPurpose::Image,
                        method: "GET".into(),
                        url: "https://i.pximg.net/img-master/range.jpg".into(),
                        headers: vec![("Range".into(), "bytes=0-3".into())],
                        body: Vec::new(),
                        background: false,
                        pin: None,
                        track: None,
                    },
                    ContinuedFetchConfig::default(),
                    None,
                )
                .await
        }),
    )
    .await
    .unwrap_or_else(|e| {
        panic!(
            "range image fetch deadlocked policy.state: {e:?}; hits={}; diag={:?}",
            *hits.lock().unwrap(),
            policy.diagnostics_events()
        )
    })
    .expect("range image task panicked")
    .expect("range image fetch should succeed");
    let range_status = match range_outcome {
        PolicyContinuedOutcome::Plain(p) => p.stream.head.status_code,
        PolicyContinuedOutcome::Continued { head, .. } => head.status_code,
    };
    assert_eq!(range_status, 206);
    assert!(policy.image_scores_serves_ranges(origin_route.image_candidate().as_deref().unwrap()));

    // 2. Non-2xx < 500 image response (e.g. 404/403) previously self-deadlocked
    //    the same Mutex when releasing the candidate's in-flight score.
    let policy_for_404 = Arc::clone(&policy);
    let not_found_outcome = tokio::time::timeout(
        Duration::from_secs(3),
        tokio::spawn(async move {
            policy_for_404
                .execute_continued_fetch(
                    PolicyHttpRequest {
                        purpose: PixivDestinationPurpose::Image,
                        method: "GET".into(),
                        url: "https://i.pximg.net/img-master/not-found.jpg".into(),
                        headers: Vec::new(),
                        body: Vec::new(),
                        background: false,
                        pin: None,
                        track: None,
                    },
                    ContinuedFetchConfig::default(),
                    None,
                )
                .await
        }),
    )
    .await
    .expect("404 image fetch deadlocked policy.state")
    .expect("404 image task panicked")
    .expect("404 image fetch should return status without hanging");
    let not_found_status = match not_found_outcome {
        PolicyContinuedOutcome::Plain(p) => p.stream.head.status_code,
        PolicyContinuedOutcome::Continued { head, .. } => head.status_code,
    };
    assert_eq!(not_found_status, 404);

    // Subsequent sync state access (what Flutter UI calls via drain_side_effects)
    // must remain unblocked, and both requests must have hit loopback only.
    assert_eq!(*hits.lock().unwrap(), 2);
    let _ = policy.drain_side_effects();
    policy.dispose();
    server.abort();
}
