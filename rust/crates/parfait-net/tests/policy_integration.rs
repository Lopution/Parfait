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

#[tokio::test]
async fn continuation_opener_retains_net_15_range_note_and_concurrent_side_effects() {
    use parfait_net::policy::{NetworkRoute, PolicySideEffect, RouteGroup};
    use parfait_net::resolver::DnsSource;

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
        cf_stream.next_chunk().await.unwrap(),
        Some(b"1234".to_vec())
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
