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

#[tokio::test]
async fn continuation_opener_retains_net_15_range_note_and_concurrent_side_effects() {
    use parfait_net::policy::{NetworkRoute, PolicySideEffect, RouteGroup};
    use parfait_net::resolver::DnsSource;

    let certified =
        rcgen::generate_simple_self_signed(vec!["i.pximg.net".to_owned()]).expect("cert");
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
    server_cfg.alpn_protocols = vec![b"http/1.1".to_vec()];
    let acceptor = TlsAcceptor::from(Arc::new(server_cfg));

    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let req_count = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let req_count_srv = Arc::clone(&req_count);
    let server = tokio::spawn(async move {
        while let Ok((tcp, _)) = listener.accept().await {
            let acceptor = acceptor.clone();
            let req_count = Arc::clone(&req_count_srv);
            tokio::spawn(async move {
                let Ok(tls) = acceptor.accept(tcp).await else {
                    return;
                };
                let service = service_fn(move |_req: hyper::Request<hyper::body::Incoming>| {
                    let n = req_count.fetch_add(1, std::sync::atomic::Ordering::AcqRel);
                    async move {
                        if n == 0 {
                            // Hop 1: sized 206 claiming 8 total bytes, delivering only 4 then EOF.
                            Ok::<_, hyper::Error>(
                                Response::builder()
                                    .status(StatusCode::PARTIAL_CONTENT)
                                    .header("content-range", "bytes 0-3/8")
                                    .body(Full::new(Bytes::from_static(b"1234")))
                                    .unwrap(),
                            )
                        } else {
                            // Hop 2 (continuation): server ignores Range and replies 200 OK
                            // (NET-15 -> note_image_route_ranges(..., false)).
                            Ok::<_, hyper::Error>(
                                Response::builder()
                                    .status(StatusCode::OK)
                                    .body(Full::new(Bytes::from_static(b"12345678")))
                                    .unwrap(),
                            )
                        }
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
                    "offline".into(),
                ))
            })
        }
    }

    let policy = Arc::new(ParfaitNetworkPolicy::new(
        PolicyConfig {
            bootstrap_no_sni_enabled: true,
            ..PolicyConfig::default()
        },
        Arc::new(OfflineResolver),
    ));
    policy.set_test_tls_loopback(Some(port), vec![cert_der]);
    policy.seed_fast_route("i.pximg.net", IpAddr::V4(Ipv4Addr::LOCALHOST));

    let outcome = policy
        .execute_continued_fetch_keep_side_effects(
            PolicyHttpRequest {
                purpose: PixivDestinationPurpose::Image,
                method: "GET".into(),
                url: "https://i.pximg.net/img-original/1.jpg".into(),
                headers: Vec::new(),
                body: Vec::new(),
                background: false,
                pin: None,
                track: None,
            },
            ContinuedFetchConfig {
                max_continuations: 1,
                ..ContinuedFetchConfig::default()
            },
            None,
        )
        .await
        .expect("hop 1 opens 206");

    let mut cf_stream = match outcome {
        PolicyContinuedOutcome::Continued { stream, .. } => stream,
        PolicyContinuedOutcome::Plain(_) => panic!("expected Continued 206 stream"),
    };

    // Enqueue a concurrent API side effect before continuation hop 2 runs.
    let api_route = NetworkRoute::doh_real_sni(
        policy.revision(),
        IpAddr::V4(Ipv4Addr::new(104, 18, 10, 118)),
        DnsSource::Doh,
        Some(60_000),
    );
    policy.remember_route(
        "app-api.pixiv.net",
        &api_route,
        PixivDestinationPurpose::AppApi,
        None,
    );

    // Read chunk 1 ("1234"), then drive continuation hop 2 (returns 200 -> NET-15 mismatch).
    assert_eq!(
        cf_stream.next_chunk().await.unwrap().as_deref(),
        Some(b"1234".as_slice())
    );
    let _ = cf_stream.next_chunk().await.unwrap_err();
    drop(cf_stream);

    // PolicyContinuationOpener::open MUST NOT drain dart_side_effects:
    // both the NET-15 range-ignoring note AND the concurrent LearnedGroupKind survive!
    let effects = policy.drain_side_effects();
    assert!(
        effects.iter().any(|e| matches!(
            e,
            PolicySideEffect::ImageRangeNote { candidate, served: false, .. }
            if candidate == "origin"
        )),
        "expected NET-15 ImageRangeNote(served=false) to be retained, got {effects:?}"
    );
    assert!(
        effects.iter().any(|e| matches!(
            e,
            PolicySideEffect::LearnedGroupKind {
                group: RouteGroup::Cloudflare,
                kind: NetworkRouteKind::DohRealSni,
                ..
            }
        )),
        "expected concurrent LearnedGroupKind to be retained, got {effects:?}"
    );

    policy.dispose();
    server.abort();
}

#[tokio::test]
async fn policy_image_attempt_backend_uses_single_order_call_for_net_04_exploration_and_stall_track(
) {
    use parfait_core::net::scores::ImageRouteSample;
    use parfait_net::image_pipeline::{
        ImageAttemptBackend, ImageAttemptRequest, ImageRouteTrack as HedgeTrack,
        PolicyImageAttemptBackend,
    };
    use parfait_net::resolver::EchConfigResult;
    use tokio::sync::Notify;

    let certified =
        rcgen::generate_simple_self_signed(vec!["i.pximg.net".to_owned()]).expect("cert");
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
    server_cfg.alpn_protocols = vec![b"http/1.1".to_vec()];
    let acceptor = TlsAcceptor::from(Arc::new(server_cfg));

    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let stall_started = Arc::new(Notify::new());
    let stall_release = Arc::new(Notify::new());
    let stall_started_srv = Arc::clone(&stall_started);
    let stall_release_srv = Arc::clone(&stall_release);
    let server = tokio::spawn(async move {
        while let Ok((tcp, _)) = listener.accept().await {
            let acceptor = acceptor.clone();
            let stall_started = Arc::clone(&stall_started_srv);
            let stall_release = Arc::clone(&stall_release_srv);
            tokio::spawn(async move {
                let Ok(tls) = acceptor.accept(tcp).await else {
                    return;
                };
                let service = service_fn(move |req: hyper::Request<hyper::body::Incoming>| {
                    let stall_started = Arc::clone(&stall_started);
                    let stall_release = Arc::clone(&stall_release);
                    async move {
                        if req.uri().path().contains("stall") {
                            stall_started.notify_one();
                            stall_release.notified().await;
                        }
                        Ok::<_, hyper::Error>(
                            Response::builder()
                                .status(StatusCode::OK)
                                .body(Full::new(Bytes::from_static(b"image-ok")))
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

    // Resolver advertising an ECH front (unroutable IP so ECH would fail if picked first,
    // while `origin` routes to loopback TLS server).
    struct StaticEchFrontResolver {
        front: IpAddr,
    }
    impl SecureResolver for StaticEchFrontResolver {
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
                    "offline".into(),
                ))
            })
        }
        fn supports_ech(&self) -> bool {
            true
        }
        fn lookup_ech_config(
            &self,
            _front_host: String,
            _revision: NetworkRevision,
            _cancel: Option<CancellationToken>,
        ) -> parfait_net::resolver::BoxFuture<
            'static,
            Result<EchConfigResult, parfait_net::resolver::ResolverError>,
        > {
            let front = self.front;
            Box::pin(async move {
                Ok(EchConfigResult {
                    ech_config: vec![0x00, 0x04, 0xfe, 0x0d],
                    ttl: Duration::from_secs(60),
                    front_addresses: vec![front],
                })
            })
        }
    }

    let front_ip = IpAddr::V4(Ipv4Addr::new(104, 18, 10, 118));
    let ech_cand = format!("ech:{front_ip}");
    let now_ms = 1_700_000_000_000i64;
    let policy = Arc::new(ParfaitNetworkPolicy::with_clock(
        PolicyConfig {
            bootstrap_no_sni_enabled: true,
            ..PolicyConfig::default()
        },
        Arc::new(StaticEchFrontResolver { front: front_ip }),
        Arc::new(move || now_ms),
    ));
    policy.set_test_tls_loopback(Some(port), vec![cert_der]);
    policy.seed_fast_route("i.pximg.net", IpAddr::V4(Ipv4Addr::LOCALHOST));
    // Clear the built-in seed front so candidates are strictly `[ech_cand, "origin"]`.
    policy.update_discovery("initial", Vec::new(), std::collections::HashMap::new());
    // Make `ech_cand` the scored leader (cost ~1.2 < unprobed `origin` prior 2.2) while
    // `origin` is unprobed (due for NET-04 background exploration).
    policy.record_image_route_sample(
        "initial",
        ImageRouteSample::load(ech_cand.clone(), 300_000, 800_000, 100_000, now_ms),
        Some(now_ms),
    );
    let _ = policy.drain_side_effects();

    let backend = PolicyImageAttemptBackend::direct(Arc::clone(&policy));

    // 1. Background attempt MUST call `ImageRouteScores::order()` ONCE so NET-04
    //    exploration picks the unprobed `origin` candidate (instead of double-calling
    //    `order()` which used to lease `origin` and then send to `ech_cand`).
    let explore_track = HedgeTrack::new();
    let resp = backend
        .send(ImageAttemptRequest {
            url: "https://i.pximg.net/img-master/explore.jpg".to_owned(),
            track: explore_track.clone(),
            cancel: CancellationToken::new(),
            is_hedge: false,
            background: true,
        })
        .await
        .unwrap_or_else(|e| {
            panic!(
                "background exploration must hit origin directly on first order(): {e:?} (sent={:?}, diag={:?})",
                explore_track.sent(),
                policy.diagnostics_events()
            )
        });
    assert_eq!(resp.status_code, 200);
    assert_eq!(resp.route.as_deref(), Some("origin"));
    assert_eq!(explore_track.sent(), vec!["origin".to_owned()]);
    drop(resp);

    // 2. While a primary request is stalled before headers arrive, `request.track.sent()`
    //    MUST already contain the selected candidate so 2.5s headers-stall hedging works
    //    without any `predict_first_image_candidate` pre-call.
    // Seed `origin` clearly faster than `ech_cand` (>15% switch hysteresis) so foreground attempt dials our loopback server and stalls.
    for _ in 0..2 {
        policy.record_image_route_sample(
            "initial",
            ImageRouteSample::load("origin", 5_000, 10_000, 100_000, now_ms),
            Some(now_ms),
        );
    }
    let stall_track = HedgeTrack::new();
    let stall_cancel = CancellationToken::new();
    let backend_stall = backend.clone();
    let track_for_send = stall_track.clone();
    let cancel_for_send = stall_cancel.clone();
    let stall_task = tokio::spawn(async move {
        backend_stall
            .send(ImageAttemptRequest {
                url: "https://i.pximg.net/img-master/stall.jpg".to_owned(),
                track: track_for_send,
                cancel: cancel_for_send,
                is_hedge: false,
                background: false,
            })
            .await
    });

    tokio::time::timeout(Duration::from_secs(2), stall_started.notified())
        .await
        .expect("server received stalled request");
    assert_eq!(
        stall_track.sent(),
        vec!["origin".to_owned()],
        "selected candidate must be published into shared track BEFORE headers arrive"
    );
    stall_release.notify_waiters();
    let ok_resp = stall_task.await.unwrap().expect("unblocked response");
    assert_eq!(ok_resp.status_code, 200);

    policy.dispose();
    server.abort();
}

#[tokio::test]
async fn original_continued_fetch_propagates_policy_disposed_immediately_without_retries() {
    use futures_util::StreamExt;
    use parfait_net::image_pipeline::PolicyImageAttemptBackend;
    use parfait_net::policy::PolicyError;

    let certified =
        rcgen::generate_simple_self_signed(vec!["i.pximg.net".to_owned()]).expect("cert");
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
    server_cfg.alpn_protocols = vec![b"http/1.1".to_vec()];
    let acceptor = TlsAcceptor::from(Arc::new(server_cfg));

    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let req_count = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let req_count_srv = Arc::clone(&req_count);
    let server = tokio::spawn(async move {
        while let Ok((tcp, _)) = listener.accept().await {
            let acceptor = acceptor.clone();
            let req_count = Arc::clone(&req_count_srv);
            tokio::spawn(async move {
                let Ok(tls) = acceptor.accept(tcp).await else {
                    return;
                };
                let service = service_fn(move |_req: hyper::Request<hyper::body::Incoming>| {
                    req_count.fetch_add(1, std::sync::atomic::Ordering::AcqRel);
                    async move {
                        // Sized 206 claiming 8 total bytes, delivering only 4 then truncated EOF.
                        Ok::<_, hyper::Error>(
                            Response::builder()
                                .status(StatusCode::PARTIAL_CONTENT)
                                .header("content-range", "bytes 0-3/8")
                                .body(Full::new(Bytes::from_static(b"1234")))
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
                    "offline".into(),
                ))
            })
        }
    }

    let policy = Arc::new(ParfaitNetworkPolicy::new(
        PolicyConfig {
            bootstrap_no_sni_enabled: true,
            ..PolicyConfig::default()
        },
        Arc::new(OfflineResolver),
    ));
    policy.set_test_tls_loopback(Some(port), vec![cert_der]);
    policy.seed_fast_route("i.pximg.net", IpAddr::V4(Ipv4Addr::LOCALHOST));

    // Verify PolicyContinuationOpener + ContinuedFetchStream + PolicyImageAttemptBackend::open_original
    // propagate PolicyError::Disposed immediately on the first continuation hop (no retries).
    let backend = PolicyImageAttemptBackend::direct(Arc::clone(&policy));
    let mut original = backend
        .open_original(
            "https://i.pximg.net/img-original/disposed.jpg",
            false,
            CancellationToken::new(),
        )
        .await
        .expect("hop 1 opens sized 206");
    assert_eq!(original.status_code, 200);
    assert_eq!(original.total_bytes, Some(8));

    let first_chunk = original
        .body
        .next()
        .await
        .expect("chunk 1")
        .expect("chunk 1 ok");
    assert_eq!(&first_chunk[..], b"1234");

    // Dispose policy mid-stream before continuation hop attempts to resume bytes 4..8.
    policy.dispose();

    let next_err = original
        .body
        .next()
        .await
        .expect("terminal error")
        .expect_err("expected PolicyError::Disposed");
    assert!(
        matches!(next_err, PolicyError::Disposed),
        "expected PolicyError::Disposed, got {next_err:?}"
    );
    assert_eq!(req_count.load(std::sync::atomic::Ordering::Acquire), 1);

    server.abort();
}

// ---------------------------------------------------------------------------
// 1:1 Ladder, Scoring, Fast-Route Parity & Isolated `probe_route` Tests
// ---------------------------------------------------------------------------

mod parity_and_probe {
    use std::collections::BTreeSet;
    use std::net::{IpAddr, Ipv4Addr};
    use std::sync::atomic::{AtomicI64, AtomicUsize, Ordering};
    use std::sync::{Arc, Mutex};
    use std::time::Duration;

    use bytes::Bytes;
    use http::{Response, StatusCode};
    use http_body_util::{BodyExt, Full, StreamBody};
    use hyper::body::Frame;
    use hyper::service::service_fn;
    use hyper_util::rt::{TokioExecutor, TokioIo};
    use hyper_util::server::conn::auto::Builder as ServerBuilder;
    use parfait_core::net::destination::{
        NetworkFailureKind, NetworkMode, NetworkRouteKind, PixivDestinationPurpose,
    };
    use parfait_core::net::scores::ImageRouteSample;
    use parfait_net::error::TransportError;
    use parfait_net::policy::{
        classify_transport_error, is_retry_eligible, route_kind_name, ImageRoutePin,
        ImageRouteTrack, NetworkRoute, ParfaitNetworkPolicy, PolicyConfig, PolicyError,
        PolicyProbeRequest, PolicySideEffect, PolicyState,
    };
    use parfait_net::resolver::{
        BoxFuture, DnsSource, EchConfigResult, NetworkRevision, ResolvedHost, ResolverError,
        SecureResolver,
    };
    use parfait_net::CancellationToken;
    use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
    use tokio::net::TcpListener;
    use tokio::sync::{mpsc, Notify};
    use tokio_rustls::TlsAcceptor;

    struct CountingResolver {
        addrs: Vec<IpAddr>,
        ech: Option<(Vec<u8>, Vec<IpAddr>, Duration)>,
        resolve_calls: AtomicUsize,
        ech_calls: AtomicUsize,
    }

    impl CountingResolver {
        fn host_only(ip: [u8; 4]) -> Arc<Self> {
            Arc::new(Self {
                addrs: vec![IpAddr::V4(Ipv4Addr::from(ip))],
                ech: None,
                resolve_calls: AtomicUsize::new(0),
                ech_calls: AtomicUsize::new(0),
            })
        }

        fn with_ech(host_ip: [u8; 4], front_ip: [u8; 4], ttl_secs: u64) -> Arc<Self> {
            Arc::new(Self {
                addrs: vec![IpAddr::V4(Ipv4Addr::from(host_ip))],
                ech: Some((
                    vec![0x00, 0x04, 0xfe, 0x0d],
                    vec![IpAddr::V4(Ipv4Addr::from(front_ip))],
                    Duration::from_secs(ttl_secs),
                )),
                resolve_calls: AtomicUsize::new(0),
                ech_calls: AtomicUsize::new(0),
            })
        }
    }

    impl SecureResolver for CountingResolver {
        fn resolve(
            &self,
            host: String,
            revision: NetworkRevision,
            _cancel: Option<CancellationToken>,
        ) -> BoxFuture<'_, Result<ResolvedHost, ResolverError>> {
            self.resolve_calls.fetch_add(1, Ordering::AcqRel);
            let addrs = self.addrs.clone();
            Box::pin(async move {
                Ok(ResolvedHost {
                    host,
                    addresses: addrs,
                    dns_source: DnsSource::Doh,
                    revision,
                    ttl: Duration::from_secs(60),
                })
            })
        }

        fn supports_ech(&self) -> bool {
            self.ech.is_some()
        }

        fn lookup_ech_config(
            &self,
            _front_host: String,
            _revision: NetworkRevision,
            _cancel: Option<CancellationToken>,
        ) -> BoxFuture<'_, Result<EchConfigResult, ResolverError>> {
            self.ech_calls.fetch_add(1, Ordering::AcqRel);
            let ech = self.ech.clone();
            Box::pin(async move {
                match ech {
                    Some((ech_config, front_addresses, ttl)) => Ok(EchConfigResult {
                        ech_config,
                        ttl,
                        front_addresses,
                    }),
                    None => Err(ResolverError::Resolution("no ECH".into())),
                }
            })
        }
    }

    #[test]
    fn route_pool_keys_distinguish_ech_rotations_canonical_hosts_and_clear_on_mode_or_revision() {
        let rev = NetworkRevision::initial();
        let addr = IpAddr::V4(Ipv4Addr::new(1, 2, 3, 30));
        let first = NetworkRoute::ech(rev.clone(), addr, vec![1, 2, 3], DnsSource::Doh, None);
        let second = NetworkRoute::ech(rev.clone(), addr, vec![1, 2, 4], DnsSource::Doh, None);
        assert_ne!(first.key(), second.key());

        let mut state = PolicyState::new(PolicyConfig::default());
        let strict = NetworkRoute::doh_real_sni(rev.clone(), addr, DnsSource::Doh, Some(60_000));
        let c_api = state
            .client_for(
                PixivDestinationPurpose::AppApi,
                &strict,
                "app-api.pixiv.net",
            )
            .unwrap();
        let c_oauth = state
            .client_for(
                PixivDestinationPurpose::AppApi,
                &strict,
                "oauth.secure.pixiv.net",
            )
            .unwrap();
        assert_eq!(state.clients.len(), 2);

        // Image hosts also get separate pooled clients by canonical host.
        let direct = NetworkRoute::direct(rev);
        let c_i = state
            .client_for(PixivDestinationPurpose::Image, &direct, "i.pximg.net")
            .unwrap();
        let c_s = state
            .client_for(PixivDestinationPurpose::Image, &direct, "s.pximg.net")
            .unwrap();
        assert_eq!(state.clients.len(), 4);

        // Mode change and revision advance clear pooled clients and dispose old pools.
        state.set_mode(NetworkMode::DirectOnly);
        assert_eq!(state.clients.len(), 0);
        assert!(c_api.is_disposed());
        assert!(c_oauth.is_disposed());
        assert!(c_i.is_disposed());
        assert!(c_s.is_disposed());

        let next = state.advance_network_revision(Some("cellular"));
        assert_eq!(next, NetworkRevision::new(1, "cellular"));
        let fresh = state
            .client_for(
                PixivDestinationPurpose::AppApi,
                &NetworkRoute::direct(next),
                "app-api.pixiv.net",
            )
            .unwrap();
        assert!(!fresh.is_disposed());
        assert_eq!(state.clients.len(), 1);
    }

    #[test]
    fn transport_classifier_and_retry_eligibility_keep_security_and_protocol_failures_terminal() {
        assert_eq!(
            classify_transport_error(&TransportError::Connection(
                "Failed host lookup: app-api.pixiv.net".into()
            )),
            NetworkFailureKind::Dns
        );
        assert_eq!(
            classify_transport_error(&TransportError::Connection("Connection refused".into())),
            NetworkFailureKind::Connect
        );
        assert_eq!(
            classify_transport_error(&TransportError::Connection("handshake reset".into())),
            NetworkFailureKind::Reset
        );
        assert_eq!(
            classify_transport_error(&TransportError::Connection("tls handshake failed".into())),
            NetworkFailureKind::TlsHandshake
        );
        assert_eq!(
            classify_transport_error(&TransportError::InvalidCertificate(
                "hostname mismatch".into()
            )),
            NetworkFailureKind::CertificateMismatch
        );
        assert_eq!(
            classify_transport_error(&TransportError::Timeout("timed out".into())),
            NetworkFailureKind::Timeout
        );
        assert_eq!(
            classify_transport_error(&TransportError::Cancel),
            NetworkFailureKind::Cancelled
        );

        assert!(is_retry_eligible(
            true,
            NetworkFailureKind::Reset,
            NetworkRouteKind::Direct
        ));
        assert!(is_retry_eligible(
            true,
            NetworkFailureKind::TlsHandshake,
            NetworkRouteKind::Direct
        ));
        assert!(!is_retry_eligible(
            true,
            NetworkFailureKind::Auth,
            NetworkRouteKind::Direct
        ));
        assert!(!is_retry_eligible(
            true,
            NetworkFailureKind::Cancelled,
            NetworkRouteKind::Direct
        ));
        assert!(!is_retry_eligible(
            true,
            NetworkFailureKind::CertificateMismatch,
            NetworkRouteKind::DohRealSni
        ));
        assert!(is_retry_eligible(
            false,
            NetworkFailureKind::CertificateMismatch,
            NetworkRouteKind::NoSni
        ));
    }

    #[tokio::test]
    async fn strict_tier_preferred_for_get_and_post_and_mutation_prefers_ech() {
        // GET and POST without ECH both try DohRealSni first and skip Direct.
        for can_replay in [true, false] {
            let resolver = CountingResolver::host_only([1, 2, 3, 4]);
            let policy = ParfaitNetworkPolicy::new(PolicyConfig::default(), resolver.clone());
            let seen = Arc::new(Mutex::new(Vec::new()));
            let seen_ref = Arc::clone(&seen);
            let (_, winner) = policy
                .run_ladder(
                    PixivDestinationPurpose::AppApi,
                    "https://app-api.pixiv.net/v1/illust/recommended",
                    can_replay,
                    false,
                    false,
                    None,
                    None,
                    None,
                    move |route, _| {
                        seen_ref.lock().unwrap().push(route.kind);
                        async { Ok("ok") }
                    },
                    |_| {},
                )
                .await
                .unwrap();
            assert_eq!(winner.kind, NetworkRouteKind::DohRealSni);
            assert_eq!(*seen.lock().unwrap(), vec![NetworkRouteKind::DohRealSni]);
            assert_eq!(resolver.resolve_calls.load(Ordering::Acquire), 1);
            assert!(policy.has_strict_route_memory("app-api.pixiv.net", None));
        }

        // Mutation (POST) with ECH available uses ECH alone without DohRealSni or Direct.
        let ech_resolver = CountingResolver::with_ech([1, 2, 3, 20], [1, 2, 3, 21], 60);
        let policy = ParfaitNetworkPolicy::new(PolicyConfig::default(), ech_resolver.clone());
        let seen = Arc::new(Mutex::new(Vec::new()));
        let seen_ref = Arc::clone(&seen);
        let (_, winner) = policy
            .run_ladder(
                PixivDestinationPurpose::AppApi,
                "https://app-api.pixiv.net/v1/illust/bookmark/add",
                false,
                false,
                false,
                None,
                None,
                None,
                move |route, _| {
                    seen_ref.lock().unwrap().push(route.kind);
                    async { Ok("ech-ok") }
                },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(winner.kind, NetworkRouteKind::Ech);
        assert_eq!(*seen.lock().unwrap(), vec![NetworkRouteKind::Ech]);
        assert_eq!(ech_resolver.ech_calls.load(Ordering::Acquire), 1);
        assert_eq!(ech_resolver.resolve_calls.load(Ordering::Acquire), 0);
    }

    #[tokio::test]
    async fn remembered_ech_reused_within_config_ttl_and_shared_across_cloudflare_group() {
        let base_ms = 1_700_000_000_000i64;
        let now = Arc::new(AtomicI64::new(base_ms));
        let now_clk = Arc::clone(&now);
        let resolver = CountingResolver::with_ech([1, 2, 3, 22], [1, 2, 3, 23], 30);
        let policy = ParfaitNetworkPolicy::with_clock(
            PolicyConfig::default(),
            resolver.clone(),
            Arc::new(move || now_clk.load(Ordering::Acquire)),
        );

        let seen = Arc::new(Mutex::new(Vec::new()));
        let seen_ref = Arc::clone(&seen);
        let (_, w1) = policy
            .run_ladder(
                PixivDestinationPurpose::AppApi,
                "https://app-api.pixiv.net/v1/illust/recommended",
                true,
                false,
                false,
                None,
                None,
                None,
                move |route, _| {
                    seen_ref.lock().unwrap().push(route.kind);
                    async { Ok(()) }
                },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(w1.kind, NetworkRouteKind::Ech);
        assert_eq!(
            policy.remembered_route_kind("app-api.pixiv.net", None),
            Some(NetworkRouteKind::Ech)
        );
        assert_eq!(
            policy.remembered_group_route_kind(
                PixivDestinationPurpose::OAuth,
                "oauth.secure.pixiv.net",
                None
            ),
            Some(NetworkRouteKind::Ech)
        );

        // At +20s: remembered ECH is reused without re-querying ECH and does NOT extend RR TTL.
        now.store(base_ms + 20_000, Ordering::Release);
        let seen_ref2 = Arc::clone(&seen);
        let (_, w2) = policy
            .run_ladder(
                PixivDestinationPurpose::AppApi,
                "https://app-api.pixiv.net/v1/illust/recommended",
                true,
                false,
                false,
                None,
                None,
                None,
                move |route, _| {
                    seen_ref2.lock().unwrap().push(route.kind);
                    async { Ok(()) }
                },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(w2.kind, NetworkRouteKind::Ech);
        assert_eq!(resolver.ech_calls.load(Ordering::Acquire), 1);

        // Another Cloudflare host (OAuth) prefers the verified Cloudflare-group ECH tier first.
        let oauth_seen = Arc::new(Mutex::new(Vec::new()));
        let oauth_ref = Arc::clone(&oauth_seen);
        let (_, w_oauth) = policy
            .run_ladder(
                PixivDestinationPurpose::OAuth,
                "https://oauth.secure.pixiv.net/auth/token",
                true,
                false,
                false,
                None,
                None,
                None,
                move |route, _| {
                    oauth_ref.lock().unwrap().push(route.kind);
                    async { Ok(()) }
                },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(w_oauth.kind, NetworkRouteKind::Ech);
        assert_eq!(*oauth_seen.lock().unwrap(), vec![NetworkRouteKind::Ech]);

        // At +45s (past 30s ECH TTL): both per-host and Cloudflare group memory expire!
        now.store(base_ms + 45_000, Ordering::Release);
        assert!(!policy.has_strict_route_memory("app-api.pixiv.net", None));
        assert_eq!(
            policy.remembered_group_route_kind(
                PixivDestinationPurpose::OAuth,
                "oauth.secure.pixiv.net",
                None
            ),
            None
        );

        // Fresh learn + network revision handover clears group preference immediately.
        policy
            .run_ladder(
                PixivDestinationPurpose::AppApi,
                "https://app-api.pixiv.net/v1/illust/recommended",
                true,
                false,
                false,
                None,
                None,
                None,
                |_, _| async { Ok(()) },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(
            policy.remembered_group_route_kind(
                PixivDestinationPurpose::AppApi,
                "app-api.pixiv.net",
                None
            ),
            Some(NetworkRouteKind::Ech)
        );
        policy.advance_network_revision(Some("cellular"));
        assert_eq!(
            policy.remembered_group_route_kind(
                PixivDestinationPurpose::AppApi,
                "app-api.pixiv.net",
                None
            ),
            None
        );
    }

    #[tokio::test]
    async fn failed_route_invalidates_without_repeat_and_terminal_or_cancelled_errors_do_not_fallback(
    ) {
        // 1. Failed ECH route advances to DohRealSni without repeating ECH and remembers DohRealSni.
        let policy = ParfaitNetworkPolicy::new(
            PolicyConfig::default(),
            CountingResolver::with_ech([1, 2, 3, 24], [1, 2, 3, 25], 60),
        );
        let tried = Arc::new(Mutex::new(Vec::new()));
        let tried_ref = Arc::clone(&tried);
        let (_, winner) = policy
            .run_ladder(
                PixivDestinationPurpose::AppApi,
                "https://app-api.pixiv.net/v1/illust/recommended",
                true,
                false,
                false,
                None,
                None,
                None,
                move |route, _| {
                    tried_ref.lock().unwrap().push(route.kind);
                    async move {
                        if route.kind == NetworkRouteKind::Ech {
                            Err(PolicyError::Transport(
                                NetworkFailureKind::Reset,
                                "reset".into(),
                            ))
                        } else {
                            Ok("doh")
                        }
                    }
                },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(winner.kind, NetworkRouteKind::DohRealSni);
        assert_eq!(
            *tried.lock().unwrap(),
            vec![NetworkRouteKind::Ech, NetworkRouteKind::DohRealSni]
        );
        assert_eq!(
            policy.remembered_route_kind("app-api.pixiv.net", None),
            Some(NetworkRouteKind::DohRealSni)
        );

        // 2. CertificateMismatch (on DohRealSni), Auth, and Cancelled do NOT fall back to Direct.
        for fk in [
            NetworkFailureKind::CertificateMismatch,
            NetworkFailureKind::Auth,
            NetworkFailureKind::Cancelled,
        ] {
            let p = ParfaitNetworkPolicy::new(
                PolicyConfig::default(),
                CountingResolver::host_only([1, 2, 3, 6]),
            );
            let seen = Arc::new(Mutex::new(Vec::new()));
            let seen_ref = Arc::clone(&seen);
            let err = p
                .run_ladder::<(), _, _, _>(
                    PixivDestinationPurpose::AppApi,
                    "https://app-api.pixiv.net/v1/illust/recommended",
                    true,
                    false,
                    false,
                    None,
                    None,
                    None,
                    move |route, _| {
                        seen_ref.lock().unwrap().push(route.kind);
                        async move { Err(PolicyError::Transport(fk, "terminal".into())) }
                    },
                    |_| {},
                )
                .await
                .unwrap_err();
            assert_eq!(err.failure_kind(), fk);
            assert_eq!(*seen.lock().unwrap(), vec![NetworkRouteKind::DohRealSni]);
        }

        // 3. Cancellation during first strict attempt prevents fallback even if attempt returns Connect.
        let p_cancel = ParfaitNetworkPolicy::new(
            PolicyConfig::default(),
            CountingResolver::host_only([1, 2, 3, 7]),
        );
        let cancel = CancellationToken::new();
        let cancel_in_attempt = cancel.clone();
        let seen_cancel = Arc::new(Mutex::new(Vec::new()));
        let seen_cancel_ref = Arc::clone(&seen_cancel);
        let err = p_cancel
            .run_ladder::<(), _, _, _>(
                PixivDestinationPurpose::AppApi,
                "https://app-api.pixiv.net/v1/illust/recommended",
                true,
                false,
                false,
                None,
                None,
                Some(cancel),
                move |route, _| {
                    seen_cancel_ref.lock().unwrap().push(route.kind);
                    let tok = cancel_in_attempt.clone();
                    async move {
                        tok.cancel();
                        Err(PolicyError::Transport(
                            NetworkFailureKind::Connect,
                            "socket closed".into(),
                        ))
                    }
                },
                |_| {},
            )
            .await
            .unwrap_err();
        assert_eq!(err.failure_kind(), NetworkFailureKind::Connect);
        assert_eq!(
            *seen_cancel.lock().unwrap(),
            vec![NetworkRouteKind::DohRealSni]
        );
    }

    #[tokio::test]
    async fn per_host_memory_reuses_route_expires_clears_and_reports_snapshot() {
        let base_ms = 1_700_000_000_000i64;
        let now = Arc::new(AtomicI64::new(base_ms));
        let now_clk = Arc::clone(&now);
        let resolver = CountingResolver::host_only([1, 2, 3, 8]);
        let policy = ParfaitNetworkPolicy::with_clock(
            PolicyConfig::default(),
            resolver.clone(),
            Arc::new(move || now_clk.load(Ordering::Acquire)),
        );
        assert!(policy.effective_route_snapshot(None).is_empty());

        for _ in 0..2 {
            let (_, w) = policy
                .run_ladder(
                    PixivDestinationPurpose::AppApi,
                    "https://app-api.pixiv.net/v1/illust/recommended",
                    true,
                    false,
                    false,
                    None,
                    None,
                    None,
                    |route, _| async move {
                        assert_eq!(route.kind, NetworkRouteKind::DohRealSni);
                        Ok(())
                    },
                    |_| {},
                )
                .await
                .unwrap();
            assert_eq!(w.kind, NetworkRouteKind::DohRealSni);
        }
        // Second call reused remembered strict route without re-resolving.
        assert_eq!(resolver.resolve_calls.load(Ordering::Acquire), 1);
        assert!(policy.has_strict_route_memory("app-api.pixiv.net", None));
        assert_eq!(
            policy
                .effective_route_snapshot(None)
                .get("app-api.pixiv.net"),
            Some(&NetworkRouteKind::DohRealSni)
        );

        // Past 11 minutes TTL (> 60s resolved TTL and > 10m default TTL), memory expires.
        assert!(
            !policy.has_strict_route_memory("app-api.pixiv.net", Some(base_ms + 11 * 60 * 1000))
        );

        // Revision handover clears memory immediately.
        policy.advance_network_revision(Some("cellular"));
        assert!(!policy.has_strict_route_memory("app-api.pixiv.net", None));
    }

    #[tokio::test]
    async fn mid_request_network_change_re_resolves_and_private_ip_is_rejected() {
        // 1. Mid-request advance_network_revision drops stale DNS answer and re-resolves.
        let resolver = CountingResolver::host_only([1, 2, 3, 8]);
        let mut cfg = PolicyConfig::default();
        cfg.extra_image_hosts.insert("i.pixiv.re".to_owned());
        let policy = Arc::new(ParfaitNetworkPolicy::new(cfg, resolver.clone()));
        let nosni_started = Arc::new(Notify::new());
        let gate = Arc::new(Notify::new());

        let policy_req = Arc::clone(&policy);
        let nosni_started_cb = Arc::clone(&nosni_started);
        let gate_cb = Arc::clone(&gate);
        let task = tokio::spawn(async move {
            policy_req
                .run_ladder(
                    PixivDestinationPurpose::Image,
                    "https://i.pixiv.re/a.jpg",
                    true,
                    true,
                    false,
                    None,
                    None,
                    None,
                    move |route, _| {
                        let started = Arc::clone(&nosni_started_cb);
                        let gate = Arc::clone(&gate_cb);
                        async move {
                            match route.kind {
                                NetworkRouteKind::Direct => {
                                    gate.notified().await;
                                    Err(PolicyError::Transport(
                                        NetworkFailureKind::Connect,
                                        "direct failed".into(),
                                    ))
                                }
                                NetworkRouteKind::NoSni => {
                                    started.notify_one();
                                    gate.notified().await;
                                    Err(PolicyError::Transport(
                                        NetworkFailureKind::Connect,
                                        "nosni failed".into(),
                                    ))
                                }
                                NetworkRouteKind::DohRealSni => Ok("ok"),
                                _ => unreachable!(),
                            }
                        }
                    },
                    |_| {},
                )
                .await
        });

        tokio::time::timeout(Duration::from_secs(2), nosni_started.notified())
            .await
            .expect("noSni leg started");
        policy.advance_network_revision(Some("cellular"));
        gate.notify_waiters();

        let (val, winner) = task.await.unwrap().expect("succeeds on DohRealSni");
        assert_eq!(val, "ok");
        assert_eq!(winner.kind, NetworkRouteKind::DohRealSni);
        assert_eq!(resolver.resolve_calls.load(Ordering::Acquire), 2);

        // 2. Private IP from resolver is rejected without invoking attempt or repeating lookup.
        let private_resolver = CountingResolver::host_only([192, 168, 1, 10]);
        let p_priv = ParfaitNetworkPolicy::new(PolicyConfig::default(), private_resolver.clone());
        let attempt_called = Arc::new(AtomicUsize::new(0));
        let attempt_ref = Arc::clone(&attempt_called);
        let err = p_priv
            .run_ladder::<(), _, _, _>(
                PixivDestinationPurpose::AppApi,
                "https://app-api.pixiv.net/v1/illust/recommended",
                true,
                false,
                false,
                None,
                None,
                None,
                move |route, _| {
                    attempt_ref.fetch_add(1, Ordering::AcqRel);
                    async move {
                        if route.kind == NetworkRouteKind::Direct {
                            Err(PolicyError::Transport(
                                NetworkFailureKind::Connect,
                                "direct refused".into(),
                            ))
                        } else {
                            panic!("private strict route must never be attempted")
                        }
                    }
                },
                |_| {},
            )
            .await
            .unwrap_err();
        // Exact parity with Dart's SecureResolutionException: private strict IP surfaces Dns,
        // Direct was the only attempted fallback, and resolver lookup was NOT repeated.
        assert_eq!(err.failure_kind(), NetworkFailureKind::Dns);
        assert_eq!(private_resolver.resolve_calls.load(Ordering::Acquire), 1);
        assert_eq!(attempt_called.load(Ordering::Acquire), 1);
        // Directly calling resolve_host rejects private IP with Dns error.
        let resolve_err = p_priv
            .resolve_host("app-api.pixiv.net", None)
            .await
            .unwrap_err();
        assert_eq!(resolve_err.failure_kind(), NetworkFailureKind::Dns);
    }

    #[tokio::test]
    async fn shared_policy_routes_api_and_images_and_refused_oauth_post_advances_once() {
        // 1. Shared policy: API remembers strict host memory, Pixiv image uses scores (not host memory).
        let resolver = CountingResolver::host_only([1, 2, 3, 11]);
        let policy = ParfaitNetworkPolicy::new(PolicyConfig::default(), resolver.clone());
        policy
            .run_ladder(
                PixivDestinationPurpose::AppApi,
                "https://app-api.pixiv.net/v1/illust/recommended",
                true,
                false,
                false,
                None,
                None,
                None,
                |route, _| async move {
                    assert_eq!(route.kind, NetworkRouteKind::DohRealSni);
                    Ok(())
                },
                |_| {},
            )
            .await
            .unwrap();
        policy
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-master/img/1/2/3/a.jpg",
                true,
                true,
                false,
                None,
                None,
                None,
                |route, _| async move {
                    assert_eq!(route.kind, NetworkRouteKind::DohRealSni);
                    Ok(())
                },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(resolver.resolve_calls.load(Ordering::Acquire), 2);
        assert!(policy.has_strict_route_memory("app-api.pixiv.net", None));
        assert!(!policy.has_strict_route_memory("i.pximg.net", None));

        // 2. Refused OAuth POST advances ECH -> DohRealSni -> Direct (sent once on Direct).
        let oauth_policy = ParfaitNetworkPolicy::new(
            PolicyConfig::default(),
            CountingResolver::with_ech([1, 2, 3, 47], [1, 2, 3, 48], 60),
        );
        let tried = Arc::new(Mutex::new(Vec::new()));
        let tried_ref = Arc::clone(&tried);
        let (_, winner) = oauth_policy
            .run_ladder(
                PixivDestinationPurpose::OAuth,
                "https://oauth.secure.pixiv.net/auth/token",
                false,
                false,
                false,
                None,
                None,
                None,
                move |route, _| {
                    tried_ref.lock().unwrap().push(route.kind);
                    async move {
                        if route.kind == NetworkRouteKind::Direct {
                            Ok("token-ok")
                        } else {
                            Err(PolicyError::Transport(
                                NetworkFailureKind::Connect,
                                "refused".into(),
                            ))
                        }
                    }
                },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(winner.kind, NetworkRouteKind::Direct);
        assert_eq!(
            *tried.lock().unwrap(),
            vec![
                NetworkRouteKind::Ech,
                NetworkRouteKind::DohRealSni,
                NetworkRouteKind::Direct,
            ]
        );
    }

    #[tokio::test]
    async fn mirror_ladder_skips_ech_races_cold_drops_replacement_on_cert_mismatch_and_honors_group_seed(
    ) {
        // 1. Extra image host allowed ONLY for Image, rejected for all 4 other purposes;
        //    unregistered mirror rejected for Image.
        let mut cfg = PolicyConfig::default();
        cfg.extra_image_hosts.insert("i.pixiv.cat".to_owned());
        let resolver = CountingResolver::with_ech([1, 2, 3, 60], [1, 2, 3, 61], 60);
        let policy = ParfaitNetworkPolicy::new(cfg, resolver.clone());
        for purpose in [
            PixivDestinationPurpose::AppApi,
            PixivDestinationPurpose::OAuth,
            PixivDestinationPurpose::AccountsWeb,
            PixivDestinationPurpose::PixivWeb,
        ] {
            let err = policy
                .run_ladder::<(), _, _, _>(
                    purpose,
                    "https://i.pixiv.cat/v1/x",
                    true,
                    false,
                    false,
                    None,
                    None,
                    None,
                    |_, _| async { Ok(()) },
                    |_| {},
                )
                .await
                .unwrap_err();
            assert_eq!(err, PolicyError::DestinationNotAllowed(purpose));
        }
        let unreg_err = policy
            .run_ladder::<(), _, _, _>(
                PixivDestinationPurpose::Image,
                "https://unregistered.example.com/a.jpg",
                true,
                true,
                false,
                None,
                None,
                None,
                |_, _| async { Ok(()) },
                |_| {},
            )
            .await
            .unwrap_err();
        assert_eq!(
            unreg_err,
            PolicyError::DestinationNotAllowed(PixivDestinationPurpose::Image)
        );

        // 2. Cold mirror skips ECH, races Direct (slow) + NoSni (fast), remembers NoSni;
        //    warm 2nd request sends ONLY 1 request (no race); cold AppApi stays serial (1 request).
        let attempts = Arc::new(Mutex::new(Vec::new()));
        let attempts_ref = Arc::clone(&attempts);
        let (_, winner) = policy
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pixiv.cat/img-original/1.jpg",
                true,
                true,
                false,
                None,
                None,
                None,
                move |route, _| {
                    attempts_ref.lock().unwrap().push(route.kind);
                    async move {
                        if route.kind == NetworkRouteKind::Direct {
                            tokio::time::sleep(Duration::from_millis(200)).await;
                        }
                        Ok(route.kind)
                    }
                },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(winner.kind, NetworkRouteKind::NoSni);
        assert_eq!(resolver.ech_calls.load(Ordering::Acquire), 0);
        assert_eq!(attempts.lock().unwrap().len(), 2);
        assert!(policy.has_strict_route_memory("i.pixiv.cat", None));

        // Warm 2nd request sends alone on remembered NoSni.
        let warm_attempts = Arc::new(AtomicUsize::new(0));
        let warm_ref = Arc::clone(&warm_attempts);
        let (_, w2) = policy
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pixiv.cat/img-original/2.jpg",
                true,
                true,
                false,
                None,
                None,
                None,
                move |route, _| {
                    warm_ref.fetch_add(1, Ordering::AcqRel);
                    async move { Ok(route.kind) }
                },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(w2.kind, NetworkRouteKind::NoSni);
        assert_eq!(warm_attempts.load(Ordering::Acquire), 1);

        // Cold API GET stays serial (1 attempt).
        let api_attempts = Arc::new(AtomicUsize::new(0));
        let api_ref = Arc::clone(&api_attempts);
        policy
            .run_ladder(
                PixivDestinationPurpose::AppApi,
                "https://app-api.pixiv.net/v1/illust/recommended",
                true,
                false,
                false,
                None,
                None,
                None,
                move |_, _| {
                    api_ref.fetch_add(1, Ordering::AcqRel);
                    async { Ok(()) }
                },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(api_attempts.load(Ordering::Acquire), 1);

        // 3. Real-SNI CertificateMismatch on Direct stays terminal and IMMEDIATELY drops
        //    hanging replacement DohRealSni (must not wait 1 hour!).
        let mut cfg_cert = PolicyConfig::default();
        cfg_cert.extra_image_hosts.insert("i.pixiv.re".to_owned());
        let cert_policy =
            ParfaitNetworkPolicy::new(cfg_cert.clone(), CountingResolver::host_only([1, 2, 3, 66]));
        let started = tokio::time::Instant::now();
        let cert_err = cert_policy
            .run_ladder::<(), _, _, _>(
                PixivDestinationPurpose::Image,
                "https://i.pixiv.re/a.jpg",
                true,
                true,
                false,
                None,
                None,
                None,
                |route, _| async move {
                    match route.kind {
                        NetworkRouteKind::Direct => {
                            tokio::time::sleep(Duration::from_millis(20)).await;
                            Err(PolicyError::Transport(
                                NetworkFailureKind::CertificateMismatch,
                                "hostname mismatch".into(),
                            ))
                        }
                        NetworkRouteKind::NoSni => Err(PolicyError::Transport(
                            NetworkFailureKind::Connect,
                            "refused".into(),
                        )),
                        _ => {
                            tokio::time::sleep(Duration::from_secs(3600)).await;
                            Ok(())
                        }
                    }
                },
                |_| {},
            )
            .await
            .unwrap_err();
        assert_eq!(
            cert_err.failure_kind(),
            NetworkFailureKind::CertificateMismatch
        );
        assert!(
            started.elapsed() < Duration::from_secs(1),
            "terminal cert mismatch must drop hanging replacement immediately"
        );

        // 4. Cold mirror answers from Direct even when DoH returns private IP (no DoH tier buildable).
        let priv_policy = ParfaitNetworkPolicy::new(
            PolicyConfig {
                mode: NetworkMode::CompatPrefer,
                ..cfg_cert.clone()
            },
            CountingResolver::host_only([192, 168, 1, 10]),
        );
        let (_, w_direct) = priv_policy
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pixiv.re/a.jpg",
                true,
                true,
                false,
                None,
                None,
                None,
                |route, _| async move {
                    tokio::time::sleep(Duration::from_millis(15)).await;
                    assert_eq!(route.kind, NetworkRouteKind::Direct);
                    Ok(())
                },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(w_direct.kind, NetworkRouteKind::Direct);
        assert_eq!(
            priv_policy.remembered_route_kind("i.pixiv.re", None),
            Some(NetworkRouteKind::Direct)
        );

        // 5. Persisted group preference seeds imageMirror -> DohRealSni and skips cold race.
        let seeded =
            ParfaitNetworkPolicy::new(cfg_cert.clone(), CountingResolver::host_only([1, 2, 3, 4]));
        seeded.seed_persisted_group_kinds(
            &[("imageMirror".to_owned(), "dohRealSni".to_owned())],
            None,
        );
        let seeded_seen = Arc::new(Mutex::new(Vec::new()));
        let seeded_ref = Arc::clone(&seeded_seen);
        let (_, w_seed) = seeded
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pixiv.re/a.jpg",
                true,
                true,
                false,
                None,
                None,
                None,
                move |route, _| {
                    seeded_ref.lock().unwrap().push(route.kind);
                    async { Ok(()) }
                },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(w_seed.kind, NetworkRouteKind::DohRealSni);
        assert_eq!(
            *seeded_seen.lock().unwrap(),
            vec![NetworkRouteKind::DohRealSni]
        );

        // 6. Only mirror exhaustion emits ImageHostExhausted; Pixiv i.pximg.net does NOT.
        let exh_policy =
            ParfaitNetworkPolicy::new(cfg_cert, CountingResolver::host_only([1, 2, 3, 62]));
        for url in [
            "https://i.pximg.net/img/a.jpg",
            "https://i.pixiv.re/img/a.jpg",
        ] {
            let _ = exh_policy
                .run_ladder::<(), _, _, _>(
                    PixivDestinationPurpose::Image,
                    url,
                    true,
                    true,
                    false,
                    None,
                    None,
                    None,
                    |_, _| async {
                        Err(PolicyError::Transport(
                            NetworkFailureKind::Connect,
                            "refused".into(),
                        ))
                    },
                    |_| {},
                )
                .await
                .unwrap_err();
        }
        let exhausted_hosts: Vec<String> = exh_policy
            .drain_side_effects()
            .into_iter()
            .filter_map(|e| match e {
                PolicySideEffect::ImageHostExhausted { host } => Some(host),
                _ => None,
            })
            .collect();
        assert_eq!(exhausted_hosts, vec!["i.pixiv.re".to_owned()]);
    }

    #[tokio::test]
    async fn pixiv_image_ladder_order_scores_pins_tracks_resuming_and_network_seed_parity() {
        // 1. Exhausting i.pximg.net walks exact candidate + fallback order in Automatic & CompatPrefer.
        for mode in [NetworkMode::Automatic, NetworkMode::CompatPrefer] {
            let policy = ParfaitNetworkPolicy::new(
                PolicyConfig {
                    mode,
                    bootstrap_no_sni_enabled: true,
                    ..PolicyConfig::default()
                },
                CountingResolver::with_ech([1, 2, 3, 70], [1, 2, 3, 81], 60),
            );
            let order = Arc::new(Mutex::new(Vec::new()));
            let order_ref = Arc::clone(&order);
            let _ = policy
                .run_ladder::<(), _, _, _>(
                    PixivDestinationPurpose::Image,
                    "https://i.pximg.net/img-master/img/x_p0.jpg",
                    true,
                    true,
                    false,
                    None,
                    None,
                    None,
                    move |route, _| {
                        let addr = route.address.map(|ip| ip.to_string()).unwrap_or_default();
                        order_ref.lock().unwrap().push(format!(
                            "{} {}",
                            route_kind_name(route.kind),
                            addr
                        ));
                        async {
                            Err(PolicyError::Transport(
                                NetworkFailureKind::Connect,
                                "refused".into(),
                            ))
                        }
                    },
                    |_| {},
                )
                .await
                .unwrap_err();
            assert_eq!(
                *order.lock().unwrap(),
                vec![
                    "ech 1.2.3.81",
                    "ech 162.159.152.4",
                    "bootstrapNoSni 210.140.139.133",
                    "dohRealSni 1.2.3.70",
                    "direct ",
                ],
                "mode={mode:?}"
            );
        }

        // Helper for Pixiv image candidate selection tests with two ECH fronts: 1.2.3.81 & seed 162.159.152.4.
        let make_ech_policy = |network: &str, now_ms: i64| {
            ParfaitNetworkPolicy::with_clock(
                PolicyConfig {
                    revision: NetworkRevision::new(0, network),
                    ..PolicyConfig::default()
                },
                CountingResolver::with_ech([1, 2, 3, 80], [1, 2, 3, 81], 60),
                Arc::new(move || now_ms),
            )
        };
        let now_ms = 1_700_000_000_000i64;

        // 2. Background prefetch explores unprobed seed front while visible load stays on leader.
        let bg_policy = make_ech_policy("initial", now_ms);
        let (_, r_bg) = bg_policy
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-master/img/x_p0.jpg",
                true,
                true,
                true,
                None,
                None,
                None,
                |_, _| async { Ok(()) },
                |_| {},
            )
            .await
            .unwrap();
        let (_, r_fg) = bg_policy
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-master/img/x_p0.jpg",
                true,
                true,
                false,
                None,
                None,
                None,
                |_, _| async { Ok(()) },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(r_bg.address.unwrap().to_string(), "162.159.152.4");
        assert_eq!(r_fg.address.unwrap().to_string(), "1.2.3.81");

        // 3. Pinned transfer keeps to first route even after it turns bad, and fails without fallback.
        let pin_policy = make_ech_policy("initial", now_ms);
        let mut pin = ImageRoutePin::default();
        let (_, p1) = pin_policy
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-original/img/x_p0.png",
                true,
                true,
                false,
                Some(&mut pin),
                None,
                None,
                |_, _| async { Ok(()) },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(p1.address.unwrap().to_string(), "1.2.3.81");
        assert_eq!(pin.route.as_deref(), Some("ech:1.2.3.81"));

        pin_policy.record_image_route_sample(
            "initial",
            ImageRouteSample::failure("ech:1.2.3.81", now_ms),
            Some(now_ms),
        );
        // Unpinned moves to seed front; pinned stays on 1.2.3.81; failure on pinned does NOT fall back.
        let (_, unpinned) = pin_policy
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-original/img/x_p0.png",
                true,
                true,
                false,
                None,
                None,
                None,
                |_, _| async { Ok(()) },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(unpinned.address.unwrap().to_string(), "162.159.152.4");

        let (_, pinned_ok) = pin_policy
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-original/img/x_p0.png",
                true,
                true,
                false,
                Some(&mut pin),
                None,
                None,
                |_, _| async { Ok(()) },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(pinned_ok.address.unwrap().to_string(), "1.2.3.81");

        let pinned_attempts = Arc::new(Mutex::new(Vec::new()));
        let pinned_ref = Arc::clone(&pinned_attempts);
        let _ = pin_policy
            .run_ladder::<(), _, _, _>(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-original/img/x_p0.png",
                true,
                true,
                false,
                Some(&mut pin),
                None,
                None,
                move |route, _| {
                    pinned_ref
                        .lock()
                        .unwrap()
                        .push(route.address.unwrap().to_string());
                    async {
                        Err(PolicyError::Transport(
                            NetworkFailureKind::Connect,
                            "refused".into(),
                        ))
                    }
                },
                |_| {},
            )
            .await
            .unwrap_err();
        assert_eq!(*pinned_attempts.lock().unwrap(), vec!["1.2.3.81"]);

        // 4. Resumed transfer tries range-ignoring route last until it serves ranges again.
        let range_policy = make_ech_policy("initial", now_ms);
        range_policy.note_image_route_ranges("initial", "ech:1.2.3.81", false);
        let mut resuming_pin = ImageRoutePin {
            resuming: true,
            ..ImageRoutePin::default()
        };
        let (_, r_resumed) = range_policy
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-original/img/x_p0.png",
                true,
                true,
                false,
                Some(&mut resuming_pin),
                None,
                None,
                |_, _| async { Ok(()) },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(r_resumed.address.unwrap().to_string(), "162.159.152.4");

        // Fresh (non-resuming) load still uses 1.2.3.81; once it serves ranges, resume returns there.
        range_policy.note_image_route_ranges("initial", "ech:1.2.3.81", true);
        let mut resuming_pin2 = ImageRoutePin {
            resuming: true,
            ..ImageRoutePin::default()
        };
        let (_, r_resumed2) = range_policy
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-original/img/x_p0.png",
                true,
                true,
                false,
                Some(&mut resuming_pin2),
                None,
                None,
                |_, _| async { Ok(()) },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(r_resumed2.address.unwrap().to_string(), "1.2.3.81");

        // 5. ImageRouteTrack avoid picks untried candidate, then returns NoOtherImageRoute.
        let track_policy = make_ech_policy("initial", now_ms);
        let mut t1 = ImageRouteTrack::default();
        let (_, tr1) = track_policy
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-master/img/x_p0.jpg",
                true,
                true,
                false,
                None,
                Some(&mut t1),
                None,
                |_, _| async { Ok(()) },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(tr1.address.unwrap().to_string(), "1.2.3.81");
        assert_eq!(t1.sent, BTreeSet::from(["ech:1.2.3.81".to_owned()]));

        let mut t2 = ImageRouteTrack {
            avoid: t1.sent.clone(),
            sent: BTreeSet::new(),
        };
        let (_, tr2) = track_policy
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-master/img/x_p0.jpg",
                true,
                true,
                false,
                None,
                Some(&mut t2),
                None,
                |_, _| async { Ok(()) },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(tr2.address.unwrap().to_string(), "162.159.152.4");
        assert_eq!(t2.sent, BTreeSet::from(["ech:162.159.152.4".to_owned()]));

        let mut t3 = ImageRouteTrack {
            avoid: t1.sent.union(&t2.sent).cloned().collect(),
            sent: BTreeSet::new(),
        };
        let err3 = track_policy
            .run_ladder::<(), _, _, _>(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-master/img/x_p0.jpg",
                true,
                true,
                false,
                None,
                Some(&mut t3),
                None,
                |_, _| async { Ok(()) },
                |_| {},
            )
            .await
            .unwrap_err();
        assert_eq!(err3, PolicyError::NoOtherImageRoute);

        // 6. ImageRoutePin::away_from moves to another range-serving candidate, else back to its own.
        let away_policy = make_ech_policy("initial", now_ms);
        let mut p_orig = ImageRoutePin::default();
        let (_, a1) = away_policy
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-original/img/x_p0.png",
                true,
                true,
                false,
                Some(&mut p_orig),
                None,
                None,
                |_, _| async { Ok(()) },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(a1.address.unwrap().to_string(), "1.2.3.81");

        let mut away1 = ImageRoutePin::away_from(&p_orig);
        let (_, a2) = away_policy
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-original/img/x_p0.png",
                true,
                true,
                false,
                Some(&mut away1),
                None,
                None,
                |_, _| async { Ok(()) },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(a2.address.unwrap().to_string(), "162.159.152.4");

        // Mark seed front as not serving ranges -> next away_from falls back to 1.2.3.81!
        away_policy.note_image_route_ranges("initial", "ech:162.159.152.4", false);
        let mut away2 = ImageRoutePin::away_from(&p_orig);
        let (_, a3) = away_policy
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-original/img/x_p0.png",
                true,
                true,
                false,
                Some(&mut away2),
                None,
                None,
                |_, _| async { Ok(()) },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(a3.address.unwrap().to_string(), "1.2.3.81");

        // 7. Per-network seeded image scores: home starts on seed front, cafe starts on 1.2.3.81,
        //    switching cafe to home and seeding home scores moves to seed front.
        let home_first = make_ech_policy("home", now_ms);
        home_first.record_image_route_sample(
            "home",
            ImageRouteSample::failure("ech:1.2.3.81", now_ms),
            Some(now_ms),
        );
        let saved_home: Vec<_> = home_first
            .current_image_route_scores(Some(now_ms))
            .into_iter()
            .collect();

        let home_restarted = make_ech_policy("home", now_ms);
        home_restarted.image_scores_seed(&saved_home, Some(now_ms));
        let (_, h_r) = home_restarted
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-master/img/x_p0.jpg",
                true,
                true,
                false,
                None,
                None,
                None,
                |_, _| async { Ok(()) },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(h_r.address.unwrap().to_string(), "162.159.152.4");

        let cafe = make_ech_policy("cafe", now_ms);
        let (_, c_r) = cafe
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-master/img/x_p0.jpg",
                true,
                true,
                false,
                None,
                None,
                None,
                |_, _| async { Ok(()) },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(c_r.address.unwrap().to_string(), "1.2.3.81");

        cafe.advance_network_revision(Some("home"));
        cafe.image_scores_seed(&saved_home, Some(now_ms));
        let (_, switched) = cafe
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-master/img/x_p0.jpg",
                true,
                true,
                false,
                None,
                None,
                None,
                |_, _| async { Ok(()) },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(switched.address.unwrap().to_string(), "162.159.152.4");
    }

    #[tokio::test]
    async fn fast_route_origin_rotation_seeding_and_non_image_never_bootstrap() {
        // 1. Shared policy with bootstrap_no_sni_enabled: API & OAuth resolve via DoH once each,
        //    i.pximg.net & s.pximg.net go straight to origin bootstrap without DoH lookup.
        let resolver = CountingResolver::host_only([1, 2, 3, 4]);
        let shared = ParfaitNetworkPolicy::new(
            PolicyConfig {
                bootstrap_no_sni_enabled: true,
                ..PolicyConfig::default()
            },
            resolver.clone(),
        );
        for (url, purpose) in [
            (
                "https://app-api.pixiv.net/v1/illust/recommended",
                PixivDestinationPurpose::AppApi,
            ),
            (
                "https://oauth.secure.pixiv.net/auth/token",
                PixivDestinationPurpose::OAuth,
            ),
            (
                "https://i.pximg.net/img-master/img/1/2/3/a.jpg",
                PixivDestinationPurpose::Image,
            ),
            (
                "https://s.pximg.net/img-original/img/1/2/3/a.jpg",
                PixivDestinationPurpose::Image,
            ),
        ] {
            shared
                .run_ladder(
                    purpose,
                    url,
                    true,
                    false,
                    false,
                    None,
                    None,
                    None,
                    |_, _| async { Ok(()) },
                    |_| {},
                )
                .await
                .unwrap();
        }
        assert_eq!(resolver.resolve_calls.load(Ordering::Acquire), 2);

        // 2. seed_fast_route accepts download hosts, ignores non-download hosts; unseeded defaults to .133.
        let seeded = ParfaitNetworkPolicy::new(
            PolicyConfig {
                bootstrap_no_sni_enabled: true,
                ..PolicyConfig::default()
            },
            CountingResolver::host_only([1, 2, 3, 4]),
        );
        seeded.seed_fast_route("i.pximg.net", IpAddr::V4(Ipv4Addr::new(1, 2, 3, 44)));
        seeded.seed_fast_route("app-api.pixiv.net", IpAddr::V4(Ipv4Addr::new(1, 2, 3, 45)));
        assert_eq!(
            seeded.origin_route_for("i.pximg.net", None, None).address,
            Some(IpAddr::V4(Ipv4Addr::new(1, 2, 3, 44)))
        );
        assert_eq!(
            seeded.origin_route_for("s.pximg.net", None, None).address,
            Some(IpAddr::V4(Ipv4Addr::new(210, 140, 139, 133)))
        );

        // 3. Failed origin 210.140.139.133 falls back to dohRealSni, next start rotates to .129
        //    and emits LearnedFastRoute so a restarted policy begins on .129.
        let rot = ParfaitNetworkPolicy::new(
            PolicyConfig {
                bootstrap_no_sni_enabled: true,
                ..PolicyConfig::default()
            },
            CountingResolver::host_only([1, 2, 3, 4]),
        );
        let sent = Arc::new(Mutex::new(Vec::new()));
        for _ in 0..2 {
            let sent_ref = Arc::clone(&sent);
            rot.run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-master/a.jpg",
                true,
                true,
                false,
                None,
                None,
                None,
                move |route, _| {
                    let addr = route.address.map(|ip| ip.to_string()).unwrap_or_default();
                    sent_ref.lock().unwrap().push(format!(
                        "{} {}",
                        route_kind_name(route.kind),
                        addr
                    ));
                    async move {
                        if addr == "210.140.139.133" {
                            Err(PolicyError::Transport(
                                NetworkFailureKind::Connect,
                                "refused".into(),
                            ))
                        } else {
                            Ok(())
                        }
                    }
                },
                |_| {},
            )
            .await
            .unwrap();
        }
        let learned_ip = rot
            .drain_side_effects()
            .into_iter()
            .find_map(|e| match e {
                PolicySideEffect::LearnedFastRoute { host, address } if host == "i.pximg.net" => {
                    Some(address)
                }
                _ => None,
            })
            .expect("expected LearnedFastRoute side effect");
        assert_eq!(learned_ip, IpAddr::V4(Ipv4Addr::new(210, 140, 139, 129)));

        let restarted = ParfaitNetworkPolicy::new(
            PolicyConfig {
                bootstrap_no_sni_enabled: true,
                ..PolicyConfig::default()
            },
            CountingResolver::host_only([1, 2, 3, 4]),
        );
        restarted.seed_fast_route("i.pximg.net", learned_ip);
        let sent_ref = Arc::clone(&sent);
        restarted
            .run_ladder(
                PixivDestinationPurpose::Image,
                "https://i.pximg.net/img-master/a.jpg",
                true,
                true,
                false,
                None,
                None,
                None,
                move |route, _| {
                    let addr = route.address.map(|ip| ip.to_string()).unwrap_or_default();
                    sent_ref.lock().unwrap().push(format!(
                        "{} {}",
                        route_kind_name(route.kind),
                        addr
                    ));
                    async { Ok(()) }
                },
                |_| {},
            )
            .await
            .unwrap();
        assert_eq!(
            *sent.lock().unwrap(),
            vec![
                "bootstrapNoSni 210.140.139.133",
                "dohRealSni 1.2.3.4",
                "bootstrapNoSni 210.140.139.129",
                "bootstrapNoSni 210.140.139.129",
            ]
        );

        // 4. Persisted cloudflare=bootstrapNoSni is dropped on seeding, and API/OAuth/Web NEVER
        //    attempt BootstrapNoSni even when every tier fails.
        let non_img = ParfaitNetworkPolicy::new(
            PolicyConfig {
                bootstrap_no_sni_enabled: true,
                ..PolicyConfig::default()
            },
            CountingResolver::host_only([1, 2, 3, 4]),
        );
        non_img.seed_persisted_group_kinds(
            &[("cloudflare".to_owned(), "bootstrapNoSni".to_owned())],
            None,
        );
        assert_eq!(
            non_img.remembered_group_route_kind(
                PixivDestinationPurpose::AppApi,
                "app-api.pixiv.net",
                None
            ),
            None
        );
        for (url, purpose) in [
            (
                "https://app-api.pixiv.net/v1/ping",
                PixivDestinationPurpose::AppApi,
            ),
            (
                "https://oauth.secure.pixiv.net/auth/token",
                PixivDestinationPurpose::OAuth,
            ),
            (
                "https://www.pixiv.net/ajax/user/11",
                PixivDestinationPurpose::PixivWeb,
            ),
            (
                "https://accounts.pixiv.net/login",
                PixivDestinationPurpose::AccountsWeb,
            ),
        ] {
            let attempted = Arc::new(Mutex::new(Vec::new()));
            let att_ref = Arc::clone(&attempted);
            let _ = non_img
                .run_ladder::<(), _, _, _>(
                    purpose,
                    url,
                    false,
                    false,
                    false,
                    None,
                    None,
                    None,
                    move |route, _| {
                        att_ref.lock().unwrap().push(route.kind);
                        async {
                            Err(PolicyError::Transport(
                                NetworkFailureKind::Connect,
                                "refused".into(),
                            ))
                        }
                    },
                    |_| {},
                )
                .await
                .unwrap_err();
            let list = attempted.lock().unwrap();
            assert!(!list.is_empty());
            assert!(!list.contains(&NetworkRouteKind::BootstrapNoSni));
        }
    }

    #[tokio::test]
    async fn probe_route_executes_single_route_without_fallback_or_mutating_policy_state() {
        let certified = rcgen::generate_simple_self_signed(vec![
            "app-api.pixiv.net".to_owned(),
            "i.pximg.net".to_owned(),
        ])
        .expect("cert");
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
        server_cfg.alpn_protocols = vec![b"http/1.1".to_vec()];
        let acceptor = TlsAcceptor::from(Arc::new(server_cfg));

        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let observed_sni = Arc::new(Mutex::new(Vec::<Option<String>>::new()));
        let sni_srv = Arc::clone(&observed_sni);

        let server = tokio::spawn(async move {
            while let Ok((tcp, _)) = listener.accept().await {
                let acceptor = acceptor.clone();
                let sni_log = Arc::clone(&sni_srv);
                tokio::spawn(async move {
                    let Ok(tls) = acceptor.accept(tcp).await else {
                        return;
                    };
                    let sni = tls.get_ref().1.server_name().map(str::to_owned);
                    sni_log.lock().unwrap().push(sni);
                    let service =
                        service_fn(|req: hyper::Request<hyper::body::Incoming>| async move {
                            let resp = match req.uri().path() {
                                "/v1/misdirected" => Response::builder()
                                    .status(StatusCode::MISDIRECTED_REQUEST)
                                    .body(Full::new(Bytes::from_static(b"421")).boxed())
                                    .unwrap(),
                                "/v1/slow" => {
                                    let (_tx, rx) = mpsc::unbounded_channel::<
                                        Result<Frame<Bytes>, std::convert::Infallible>,
                                    >();
                                    tokio::time::sleep(Duration::from_secs(5)).await;
                                    let stream =
                                        futures_util::stream::unfold(rx, |mut rx| async move {
                                            rx.recv().await.map(|i| (i, rx))
                                        });
                                    Response::builder()
                                        .status(StatusCode::OK)
                                        .body(StreamBody::new(stream).boxed())
                                        .unwrap()
                                }
                                _ => Response::builder()
                                    .status(StatusCode::OK)
                                    .body(Full::new(Bytes::from_static(b"probe-ok")).boxed())
                                    .unwrap(),
                            };
                            Ok::<_, std::convert::Infallible>(resp)
                        });
                    let _ = ServerBuilder::new(TokioExecutor::new())
                        .serve_connection(TokioIo::new(tls), service)
                        .await;
                });
            }
        });

        let mut cfg = PolicyConfig {
            bootstrap_no_sni_enabled: true,
            ..PolicyConfig::default()
        };
        cfg.extra_image_hosts
            .insert("unresolvable.invalid".to_owned());
        cfg.local_network_blocked_hosts
            .insert("blocked.pixiv.re".to_owned());
        cfg.extra_image_hosts.insert("blocked.pixiv.re".to_owned());

        let resolver = CountingResolver::host_only([127, 0, 0, 1]);
        let policy = Arc::new(ParfaitNetworkPolicy::new(cfg, resolver.clone()));
        policy.set_test_tls_loopback(Some(port), vec![cert_der]);

        // Seed production PolicyState before any probe so we can verify ZERO mutation!
        let pre_route = NetworkRoute::doh_real_sni(
            policy.revision(),
            IpAddr::V4(Ipv4Addr::new(104, 18, 10, 118)),
            DnsSource::Doh,
            Some(60_000),
        );
        let now_ms = 1_700_000_000_000i64;
        policy.remember_route(
            "app-api.pixiv.net",
            &pre_route,
            PixivDestinationPurpose::AppApi,
            Some(now_ms),
        );
        policy.record_image_route_sample(
            "initial",
            ImageRouteSample::load("origin", 10_000, 30_000, 64_000, now_ms),
            Some(now_ms),
        );
        let _ = policy.drain_side_effects();
        let _ = policy.drain_pipeline_image_samples();

        let snap_before = policy.effective_route_snapshot(Some(now_ms));
        let group_before = policy.remembered_group_route_kind(
            PixivDestinationPurpose::AppApi,
            "app-api.pixiv.net",
            Some(now_ms),
        );
        let scores_before = policy.current_image_route_scores(Some(now_ms));
        let diag_before = policy.diagnostics_events();
        let pools_before = policy.pooled_client_count();

        // 1. NoSni probe against loopback TLS server: sends empty SNI and returns 200 / 421.
        let no_sni_ok = policy
            .probe_route(
                PolicyProbeRequest {
                    purpose: PixivDestinationPurpose::AppApi,
                    route_kind: NetworkRouteKind::NoSni,
                    url: "https://app-api.pixiv.net/v1/illust/prime".into(),
                    headers: vec![],
                    timeout: Duration::from_secs(3),
                    address: Some(IpAddr::V4(Ipv4Addr::LOCALHOST)),
                    ech_config: None,
                },
                None,
            )
            .await
            .unwrap();
        assert_eq!(no_sni_ok.status_code, Some(200));
        assert_eq!(no_sni_ok.resolved_ip, Some(IpAddr::V4(Ipv4Addr::LOCALHOST)));
        assert!(!no_sni_ok.ech_used);
        assert_eq!(no_sni_ok.failure_kind, None);

        let no_sni_421 = policy
            .probe_route(
                PolicyProbeRequest {
                    purpose: PixivDestinationPurpose::AppApi,
                    route_kind: NetworkRouteKind::NoSni,
                    url: "https://app-api.pixiv.net/v1/misdirected".into(),
                    headers: vec![],
                    timeout: Duration::from_secs(3),
                    address: None, // resolves via CountingResolver -> 127.0.0.1
                    ech_config: None,
                },
                None,
            )
            .await
            .unwrap();
        assert_eq!(no_sni_421.status_code, Some(421));
        assert_eq!(no_sni_421.dns_source, DnsSource::Doh);
        assert!(!no_sni_421.ech_used);

        // 2. DohRealSni probe sends real SNI and returns 200.
        let real_sni = policy
            .probe_route(
                PolicyProbeRequest {
                    purpose: PixivDestinationPurpose::Image,
                    route_kind: NetworkRouteKind::DohRealSni,
                    url: "https://i.pximg.net/v1/illust/prime".into(),
                    headers: vec![],
                    timeout: Duration::from_secs(3),
                    address: Some(IpAddr::V4(Ipv4Addr::LOCALHOST)),
                    ech_config: None,
                },
                None,
            )
            .await
            .unwrap();
        assert_eq!(real_sni.status_code, Some(200));
        assert!(!real_sni.ech_used);

        assert_eq!(
            *observed_sni.lock().unwrap(),
            vec![None, None, Some("i.pximg.net".to_owned())]
        );

        // 3. Direct probe on unresolvable.invalid fails on Direct WITHOUT falling back to DoH/NoSni!
        let resolve_before = resolver.resolve_calls.load(Ordering::Acquire);
        let direct_fail = policy
            .probe_route(
                PolicyProbeRequest {
                    purpose: PixivDestinationPurpose::Image,
                    route_kind: NetworkRouteKind::Direct,
                    url: "https://unresolvable.invalid/probe".into(),
                    headers: vec![],
                    timeout: Duration::from_millis(250),
                    address: None,
                    ech_config: None,
                },
                None,
            )
            .await
            .unwrap();
        assert_eq!(direct_fail.status_code, None);
        assert!(direct_fail.failure_kind.is_some());
        assert_eq!(direct_fail.dns_source, DnsSource::System);
        assert!(!direct_fail.ech_used);
        assert_eq!(
            resolver.resolve_calls.load(Ordering::Acquire),
            resolve_before,
            "direct probe must never fall back to DoH resolver"
        );

        // 4. ECH probe with invalid/malformed ECH config fails WITHOUT falling back to plain TLS!
        let sni_count_before = observed_sni.lock().unwrap().len();
        let ech_fail = policy
            .probe_route(
                PolicyProbeRequest {
                    purpose: PixivDestinationPurpose::AppApi,
                    route_kind: NetworkRouteKind::Ech,
                    url: "https://app-api.pixiv.net/v1/illust/prime".into(),
                    headers: vec![],
                    timeout: Duration::from_secs(2),
                    address: Some(IpAddr::V4(Ipv4Addr::LOCALHOST)),
                    ech_config: Some(vec![0xde, 0xad, 0xbe, 0xef]),
                },
                None,
            )
            .await
            .unwrap();
        assert_eq!(ech_fail.status_code, None);
        assert!(ech_fail.ech_used);
        assert!(ech_fail.failure_kind.is_some());
        assert_eq!(
            observed_sni.lock().unwrap().len(),
            sni_count_before,
            "failed ECH probe must never fall back to plain TLS / NoSni"
        );

        // 5. Timeout and cancellation return clean ProbeOutcome without mutating state.
        let timed_out = policy
            .probe_route(
                PolicyProbeRequest {
                    purpose: PixivDestinationPurpose::AppApi,
                    route_kind: NetworkRouteKind::NoSni,
                    url: "https://app-api.pixiv.net/v1/slow".into(),
                    headers: vec![],
                    timeout: Duration::from_millis(80),
                    address: Some(IpAddr::V4(Ipv4Addr::LOCALHOST)),
                    ech_config: None,
                },
                None,
            )
            .await
            .unwrap();
        assert_eq!(timed_out.status_code, None);
        assert_eq!(timed_out.failure_kind, Some(NetworkFailureKind::Timeout));

        let pre_cancel = CancellationToken::new();
        pre_cancel.cancel();
        let cancelled = policy
            .probe_route(
                PolicyProbeRequest {
                    purpose: PixivDestinationPurpose::AppApi,
                    route_kind: NetworkRouteKind::NoSni,
                    url: "https://app-api.pixiv.net/v1/illust/prime".into(),
                    headers: vec![],
                    timeout: Duration::from_secs(3),
                    address: Some(IpAddr::V4(Ipv4Addr::LOCALHOST)),
                    ech_config: None,
                },
                Some(pre_cancel),
            )
            .await
            .unwrap();
        assert_eq!(cancelled.failure_kind, Some(NetworkFailureKind::Cancelled));

        // 6. Contract/security guards: disallowed host, local blocked host, empty ECH, private IP.
        assert!(matches!(
            policy
                .probe_route(
                    PolicyProbeRequest {
                        purpose: PixivDestinationPurpose::AppApi,
                        route_kind: NetworkRouteKind::Direct,
                        url: "https://evil.example.com/probe".into(),
                        headers: vec![],
                        timeout: Duration::from_secs(1),
                        address: None,
                        ech_config: None,
                    },
                    None,
                )
                .await,
            Err(PolicyError::DestinationNotAllowed(
                PixivDestinationPurpose::AppApi
            ))
        ));
        assert!(matches!(
            policy
                .probe_route(
                    PolicyProbeRequest {
                        purpose: PixivDestinationPurpose::Image,
                        route_kind: NetworkRouteKind::Direct,
                        url: "https://blocked.pixiv.re/probe".into(),
                        headers: vec![],
                        timeout: Duration::from_secs(1),
                        address: None,
                        ech_config: None,
                    },
                    None,
                )
                .await,
            Err(PolicyError::LocalNetworkBlocked(ref h)) if h == "blocked.pixiv.re"
        ));
        assert!(matches!(
            policy
                .probe_route(
                    PolicyProbeRequest {
                        purpose: PixivDestinationPurpose::AppApi,
                        route_kind: NetworkRouteKind::Ech,
                        url: "https://app-api.pixiv.net/v1/illust/prime".into(),
                        headers: vec![],
                        timeout: Duration::from_secs(1),
                        address: Some(IpAddr::V4(Ipv4Addr::LOCALHOST)),
                        ech_config: Some(vec![]),
                    },
                    None,
                )
                .await,
            Err(PolicyError::InvalidRoute(_))
        ));
        assert!(matches!(
            policy
                .probe_route(
                    PolicyProbeRequest {
                        purpose: PixivDestinationPurpose::AppApi,
                        route_kind: NetworkRouteKind::NoSni,
                        url: "https://app-api.pixiv.net/v1/illust/prime".into(),
                        headers: vec![],
                        timeout: Duration::from_secs(1),
                        address: Some(IpAddr::V4(Ipv4Addr::new(192, 168, 1, 10))),
                        ech_config: None,
                    },
                    None,
                )
                .await,
            Err(PolicyError::InvalidRoute(_))
        ));

        // 7. CRITICAL INVARIANT: ZERO mutation to PolicyState across all probes!
        assert_eq!(policy.effective_route_snapshot(Some(now_ms)), snap_before);
        assert_eq!(
            policy.remembered_group_route_kind(
                PixivDestinationPurpose::AppApi,
                "app-api.pixiv.net",
                Some(now_ms),
            ),
            group_before
        );
        assert_eq!(
            policy.current_image_route_scores(Some(now_ms)),
            scores_before
        );
        assert_eq!(policy.diagnostics_events(), diag_before);
        assert_eq!(policy.pooled_client_count(), pools_before);
        assert!(policy.drain_side_effects().is_empty());
        assert!(policy.drain_pipeline_image_samples().is_empty());

        // 8. Diagnostic probe still works when production policy mode is DirectOnly, and rejects Disposed.
        policy.set_mode(NetworkMode::DirectOnly);
        let direct_only_probe = policy
            .probe_route(
                PolicyProbeRequest {
                    purpose: PixivDestinationPurpose::AppApi,
                    route_kind: NetworkRouteKind::NoSni,
                    url: "https://app-api.pixiv.net/v1/illust/prime".into(),
                    headers: vec![],
                    timeout: Duration::from_secs(3),
                    address: None,
                    ech_config: None,
                },
                None,
            )
            .await
            .unwrap();
        assert_eq!(direct_only_probe.status_code, Some(200));

        policy.dispose();
        assert!(matches!(
            policy
                .probe_route(
                    PolicyProbeRequest {
                        purpose: PixivDestinationPurpose::AppApi,
                        route_kind: NetworkRouteKind::Direct,
                        url: "https://app-api.pixiv.net/v1/illust/prime".into(),
                        headers: vec![],
                        timeout: Duration::from_secs(1),
                        address: None,
                        ech_config: None,
                    },
                    None,
                )
                .await,
            Err(PolicyError::Disposed)
        ));

        server.abort();
    }

    #[tokio::test(start_paused = true)]
    async fn probe_route_ech_front_lookup_timeout_reports_timeout_not_cancelled() {
        struct HangingEchResolver {
            resolve_calls: AtomicUsize,
        }

        impl SecureResolver for HangingEchResolver {
            fn resolve(
                &self,
                host: String,
                revision: NetworkRevision,
                _cancel: Option<CancellationToken>,
            ) -> parfait_net::resolver::BoxFuture<
                '_,
                Result<parfait_net::resolver::ResolvedHost, parfait_net::resolver::ResolverError>,
            > {
                self.resolve_calls.fetch_add(1, Ordering::AcqRel);
                Box::pin(async move {
                    Ok(parfait_net::resolver::ResolvedHost {
                        host,
                        addresses: vec![IpAddr::V4(Ipv4Addr::new(104, 18, 10, 118))],
                        dns_source: DnsSource::Doh,
                        revision,
                        ttl: Duration::from_secs(60),
                    })
                })
            }

            fn supports_ech(&self) -> bool {
                true
            }

            fn lookup_ech_config(
                &self,
                _front_host: String,
                _revision: NetworkRevision,
                _cancel: Option<CancellationToken>,
            ) -> parfait_net::resolver::BoxFuture<
                '_,
                Result<
                    parfait_net::resolver::EchConfigResult,
                    parfait_net::resolver::ResolverError,
                >,
            > {
                Box::pin(async {
                    std::future::pending::<()>().await;
                    unreachable!()
                })
            }
        }

        let resolver = Arc::new(HangingEchResolver {
            resolve_calls: AtomicUsize::new(0),
        });
        let policy = Arc::new(ParfaitNetworkPolicy::new(
            PolicyConfig::default(),
            resolver.clone(),
        ));

        // With `start_paused = true`, `tokio::time::timeout` expires while
        // `std::time::Instant::elapsed()` is still < budget, deterministically
        // exercising the timer-wheel skew path in `resolve_probe_ech_front`.
        let outcome = policy
            .probe_route(
                PolicyProbeRequest {
                    purpose: PixivDestinationPurpose::AppApi,
                    route_kind: NetworkRouteKind::Ech,
                    url: "https://app-api.pixiv.net/v1/illust/prime".into(),
                    headers: vec![],
                    timeout: Duration::from_millis(50),
                    address: None,
                    ech_config: Some(vec![0xde, 0xad, 0xbe, 0xef]),
                },
                None,
            )
            .await
            .unwrap();
        assert_eq!(outcome.status_code, None);
        assert_eq!(outcome.failure_kind, Some(NetworkFailureKind::Timeout));
        assert_eq!(outcome.dns_source, DnsSource::Doh);
        assert_eq!(
            resolver.resolve_calls.load(Ordering::Acquire),
            0,
            "ECH front timeout must return Timeout immediately without falling through into resolve_front_for_probe"
        );
    }
}
