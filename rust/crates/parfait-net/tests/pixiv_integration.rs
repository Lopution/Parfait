use std::collections::{BTreeSet, HashMap};
use std::net::{IpAddr, Ipv4Addr};
use std::sync::atomic::{AtomicI64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use http_body_util::{BodyExt, Full};
use hyper::body::{Bytes, Incoming};
use hyper::service::service_fn;
use hyper::{Request, Response, StatusCode};
use hyper_util::rt::{TokioExecutor, TokioIo};
use hyper_util::server::conn::auto::Builder as ServerBuilder;
use parfait_core::net::destination::{
    NetworkFailureKind, NetworkRouteKind, PixivDestinationPurpose,
};
use parfait_net::client::{ParfaitClientConfig, ParfaitTransportClient, TransportRequest};
use parfait_net::pixiv::{
    compute_client_hash, validate_post_response_json, BoxFuture, OAuthBeginResult, OAuthError,
    OAuthErrorKind, OAuthService, OAuthServiceConfig, PixivApiError, PixivAuthSession,
    PixivClientCore, PixivHttpClient, PixivHttpClientConfig, PixivHttpTransport,
    PixivPostValidationError, PixivRawRequest, PixivRawResponse, PixivTransportError,
    PolicyPixivTransport, RedirectDecision, RefreshFailure, RefreshOutcome, TokenRefreshGate,
    PIXIV_CLIENT_ID, PIXIV_CLIENT_SECRET, PIXIV_OAUTH_REDIRECT_URI,
};
use parfait_net::policy::{ParfaitNetworkPolicy, PolicyConfig, PolicySideEffect, RouteGroup};
use parfait_net::resolver::{
    DnsSource, NetworkRevision, ResolvedHost, ResolverError, SecureResolver,
};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use tokio::net::TcpListener;
use tokio::sync::{Barrier, Notify};
use tokio_rustls::TlsAcceptor;
use tokio_util::sync::CancellationToken;

struct LoopbackTransport {
    client: ParfaitTransportClient,
}

impl PixivHttpTransport for LoopbackTransport {
    fn send(
        &self,
        req: PixivRawRequest,
        timeout: Duration,
        cancel: Option<CancellationToken>,
    ) -> BoxFuture<'_, Result<PixivRawResponse, PixivTransportError>> {
        Box::pin(async move {
            let fut = self.client.request_bytes(
                TransportRequest {
                    method: req.method,
                    url: req.url,
                    headers: req.headers,
                    body: req.body,
                },
                cancel,
            );
            let resp = tokio::time::timeout(timeout, fut)
                .await
                .map_err(|_| PixivTransportError::Timeout)?
                .map_err(|e| {
                    PixivTransportError::Network(NetworkFailureKind::Connect, e.to_string())
                })?;
            Ok(PixivRawResponse {
                status_code: resp.status_code,
                headers: resp.headers,
                body: resp.body,
            })
        })
    }
}

struct RecordedRequest {
    method: String,
    url: String,
    headers: HashMap<String, String>,
    body: String,
}

async fn spawn_loopback_server(
    handler: impl Fn(RecordedRequest) -> (StatusCode, Vec<(&'static str, &'static str)>, String)
        + Send
        + Sync
        + 'static,
) -> (
    String,
    Arc<Mutex<Vec<RecordedRequest>>>,
    tokio::task::JoinHandle<()>,
) {
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let addr = listener.local_addr().expect("addr");
    let recorded = Arc::new(Mutex::new(Vec::<RecordedRequest>::new()));
    let recorded_srv = Arc::clone(&recorded);
    let handler = Arc::new(handler);

    let task = tokio::spawn(async move {
        loop {
            let Ok((stream, _)) = listener.accept().await else {
                break;
            };
            let recorded_conn = Arc::clone(&recorded_srv);
            let handler_conn = Arc::clone(&handler);
            tokio::spawn(async move {
                let io = TokioIo::new(stream);
                let _ = hyper::server::conn::http1::Builder::new()
                    .serve_connection(
                        io,
                        service_fn(move |req: Request<Incoming>| {
                            let recorded_req = Arc::clone(&recorded_conn);
                            let handler_req = Arc::clone(&handler_conn);
                            async move {
                                let method = req.method().as_str().to_owned();
                                let url = req.uri().to_string();
                                let mut headers = HashMap::new();
                                for (k, v) in req.headers() {
                                    if let Ok(s) = v.to_str() {
                                        headers
                                            .insert(k.as_str().to_ascii_lowercase(), s.to_owned());
                                    }
                                }
                                let body_bytes = req
                                    .into_body()
                                    .collect()
                                    .await
                                    .map(|c| c.to_bytes())
                                    .unwrap_or_default();
                                let body = String::from_utf8_lossy(&body_bytes).into_owned();
                                let rec = RecordedRequest {
                                    method,
                                    url,
                                    headers,
                                    body,
                                };
                                let (status, resp_headers, resp_body) =
                                    handler_req(RecordedRequest {
                                        method: rec.method.clone(),
                                        url: rec.url.clone(),
                                        headers: rec.headers.clone(),
                                        body: rec.body.clone(),
                                    });
                                recorded_req.lock().unwrap().push(rec);
                                let mut builder = Response::builder().status(status);
                                for (k, v) in resp_headers {
                                    builder = builder.header(k, v);
                                }
                                Ok::<_, hyper::Error>(
                                    builder
                                        .body(Full::new(Bytes::from(resp_body)))
                                        .expect("response"),
                                )
                            }
                        }),
                    )
                    .await;
            });
        }
    });

    (format!("http://{addr}"), recorded, task)
}

#[test]
fn oauth_pkce_lifecycle_expiry_handoff_and_single_use() {
    let svc = OAuthService::new(
        OAuthServiceConfig {
            session_ttl: Duration::from_secs(60),
            ..OAuthServiceConfig::default()
        },
        None,
    )
    .expect("service");

    assert!(!svc.has_live_session());
    let first = svc.begin_session().expect("first");
    assert!(svc.has_live_session());
    assert!(first
        .authorize_url
        .starts_with("https://app-api.pixiv.net/web/v1/login?"));
    assert!(first.authorize_url.contains("code_challenge_method=S256"));
    assert!(first.authorize_url.contains("client=pixiv-android"));

    // Starting a second session supersedes the first.
    let second = svc.begin_session().expect("second");
    assert_ne!(first.session_id, second.session_id);
    assert_ne!(first.state, second.state);

    // Non-callback URLs return Other.
    assert_eq!(
        svc.validate_redirect("https://accounts.pixiv.net/login"),
        RedirectDecision::Other
    );

    // Wrong state is rejected and discards the live session.
    assert!(matches!(
        svc.validate_redirect("pixiv://account/login?code=abc&state=wrong"),
        RedirectDecision::Invalid(_)
    ));
    assert!(!svc.has_live_session());

    // Correct callback succeeds once, then single-use blocks replay.
    let valid_sess = svc.begin_session().expect("valid");
    let callback = format!(
        "pixiv://account/login?code=ok-code&state={}",
        valid_sess.state
    );
    assert_eq!(
        svc.validate_redirect(&callback),
        RedirectDecision::Code {
            code: "ok-code".to_owned(),
            state: Some(valid_sess.state.clone()),
        }
    );
    assert!(matches!(
        svc.validate_redirect(&callback),
        RedirectDecision::Invalid(_)
    ));

    // mark_callback_handoff protects discard_session(for_dispose=true) once;
    // a subsequent discard_session(for_dispose=false) clears it immediately.
    let third = svc.begin_session().expect("third");
    svc.mark_callback_handoff();
    svc.discard_session(None, true);
    assert!(svc.has_live_session());
    svc.discard_session(None, false);
    assert!(!svc.has_live_session());
    let _ = third;

    // Zero TTL immediately expires.
    let zero_ttl = OAuthService::new(
        OAuthServiceConfig {
            session_ttl: Duration::ZERO,
            ..OAuthServiceConfig::default()
        },
        None,
    )
    .expect("zero ttl");
    zero_ttl.begin_session().expect("begin zero ttl");
    assert!(!zero_ttl.has_live_session());
}

#[tokio::test]
async fn oauth_exchange_and_refresh_over_loopback_http_with_client_hash() {
    let (base_url, recorded, server) = spawn_loopback_server(|req| {
        if req.body.contains("grant_type=authorization_code") {
            (
                StatusCode::OK,
                vec![("content-type", "application/json")],
                r#"{
                    "access_token": "secret-access-1",
                    "refresh_token": "secret-refresh-1",
                    "expires_in": 3600,
                    "user": {
                        "id": "42",
                        "name": "Tester",
                        "account": "tester_42",
                        "is_premium": true,
                        "profile_image_urls": {"px_170x170": "https://i.pximg.net/170.jpg"}
                    }
                }"#
                .to_owned(),
            )
        } else {
            (
                StatusCode::OK,
                vec![("content-type", "application/json")],
                r#"{
                    "access_token": "secret-access-2",
                    "refresh_token": "secret-refresh-2",
                    "expires_in": 3600,
                    "user": {"id": "42", "name": "Tester", "is_premium": false}
                }"#
                .to_owned(),
            )
        }
    })
    .await;

    let transport: Arc<dyn PixivHttpTransport> = Arc::new(LoopbackTransport {
        client: ParfaitTransportClient::new(ParfaitClientConfig::default()).expect("client"),
    });
    let svc = OAuthService::new(
        OAuthServiceConfig {
            token_endpoint: Some(format!("{base_url}/auth/token")),
            language_tag: "ja-JP".to_owned(),
            ..OAuthServiceConfig::default()
        },
        Some(transport),
    )
    .expect("oauth svc");

    let begin = svc.begin_session().expect("begin");
    let _ = begin;
    let token = svc
        .exchange_code("auth-code-123", None)
        .await
        .expect("exchange");
    assert_eq!(token.credential.access_token, "secret-access-1");
    assert_eq!(token.credential.refresh_token, "secret-refresh-1");
    assert_eq!(token.profile.user_id, 42);
    assert!(token.profile.is_premium);
    assert!(!svc.has_live_session());

    let refreshed = svc
        .refresh_session("secret-refresh-1", None)
        .await
        .expect("refresh");
    assert_eq!(refreshed.credential.access_token, "secret-access-2");
    assert!(!refreshed.profile.is_premium);

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 2);
    for r in reqs.iter() {
        assert_eq!(r.method, "POST");
        assert_eq!(r.url, "/auth/token");
        assert_eq!(
            r.headers.get("accept-language").map(String::as_str),
            Some("ja-JP")
        );
        let client_time = r.headers.get("x-client-time").expect("x-client-time");
        let client_hash = r.headers.get("x-client-hash").expect("x-client-hash");
        assert_eq!(client_hash, &compute_client_hash(client_time));
        assert!(r.body.contains(&format!("client_id={PIXIV_CLIENT_ID}")));
        assert!(r
            .body
            .contains(&format!("client_secret={PIXIV_CLIENT_SECRET}")));
    }
    assert!(reqs[0].body.contains("code=auth-code-123"));
    assert!(reqs[0].body.contains("code_verifier="));
    assert!(reqs[0]
        .body
        .contains(&url_encode_check(PIXIV_OAUTH_REDIRECT_URI)));
    assert!(reqs[1].body.contains("grant_type=refresh_token"));
    assert!(reqs[1].body.contains("refresh_token=secret-refresh-1"));

    server.abort();
}

fn url_encode_check(s: &str) -> String {
    let mut out = String::new();
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

#[tokio::test]
async fn oauth_exchange_clears_verifier_on_failure_and_classifies_rejects_credential() {
    let (base_url, _, server) = spawn_loopback_server(|_| {
        (
            StatusCode::BAD_REQUEST,
            vec![("content-type", "application/json")],
            r#"{"error":"invalid_grant"}"#.to_owned(),
        )
    })
    .await;

    let transport: Arc<dyn PixivHttpTransport> = Arc::new(LoopbackTransport {
        client: ParfaitTransportClient::new(ParfaitClientConfig::default()).expect("client"),
    });
    let svc = OAuthService::new(
        OAuthServiceConfig {
            token_endpoint: Some(format!("{base_url}/auth/token")),
            ..OAuthServiceConfig::default()
        },
        Some(transport),
    )
    .expect("svc");

    let _begin = svc.begin_session().expect("begin");
    let err = svc
        .exchange_code("bad-code", None)
        .await
        .expect_err("must fail");
    assert_eq!(err.kind, OAuthErrorKind::Http);
    assert_eq!(err.status_code, Some(400));
    assert!(err.rejects_credential());
    assert!(!svc.has_live_session());

    // 408/429/500 do NOT reject credential; 400/401/403 DO.
    assert!(OAuthError::http("rejected", 401).rejects_credential());
    assert!(OAuthError::http("rejected", 403).rejects_credential());
    assert!(!OAuthError::http("timeout", 408).rejects_credential());
    assert!(!OAuthError::http("rate limited", 429).rejects_credential());
    assert!(!OAuthError::http("server", 500).rejects_credential());
    assert!(!OAuthError::network("reset").rejects_credential());

    server.abort();
}

type ScriptedHandler = Arc<
    dyn Fn(
            PixivRawRequest,
            Option<CancellationToken>,
        ) -> BoxFuture<'static, Result<PixivRawResponse, PixivTransportError>>
        + Send
        + Sync,
>;

struct ScriptedTransport {
    handler: ScriptedHandler,
}

impl PixivHttpTransport for ScriptedTransport {
    fn send(
        &self,
        req: PixivRawRequest,
        _timeout: Duration,
        cancel: Option<CancellationToken>,
    ) -> BoxFuture<'_, Result<PixivRawResponse, PixivTransportError>> {
        (self.handler)(req, cancel)
    }
}

type RefreshHandler = Arc<dyn Fn(&str) -> BoxFuture<'static, RefreshOutcome> + Send + Sync>;

struct MockAuthSession {
    current_id: Mutex<Option<String>>,
    tokens: Mutex<HashMap<String, String>>,
    refresh_calls: AtomicUsize,
    reauth_marked: Mutex<Vec<String>>,
    refresh_fn: RefreshHandler,
}

impl PixivAuthSession for MockAuthSession {
    fn usable_current_account_id(&self) -> BoxFuture<'_, Option<String>> {
        let id = self.current_id.lock().unwrap().clone();
        Box::pin(async move { id })
    }

    fn read_access_token(&self, account_id: String) -> BoxFuture<'_, Option<String>> {
        let tok = self.tokens.lock().unwrap().get(&account_id).cloned();
        Box::pin(async move { tok })
    }

    fn refresh_account(&self, account_id: String) -> BoxFuture<'_, RefreshOutcome> {
        self.refresh_calls.fetch_add(1, Ordering::SeqCst);
        let fut = (self.refresh_fn)(&account_id);
        let tokens = self.tokens.lock().unwrap().clone();
        let _ = tokens;
        Box::pin(async move {
            let outcome = fut.await;
            if let RefreshOutcome::Refreshed(ref tok) = outcome {
                self.tokens.lock().unwrap().insert(account_id, tok.clone());
            }
            outcome
        })
    }

    fn mark_reauth_required(&self, account_id: String) -> BoxFuture<'_, ()> {
        self.reauth_marked.lock().unwrap().push(account_id);
        Box::pin(async {})
    }
}

#[tokio::test]
async fn pixiv_client_coalesces_get_by_url_token_and_accept_language_with_cancel_isolation() {
    let calls = Arc::new(AtomicUsize::new(0));
    let gate = Arc::new(Notify::new());
    let calls_t = Arc::clone(&calls);
    let gate_t = Arc::clone(&gate);

    let transport: Arc<dyn PixivHttpTransport> = Arc::new(ScriptedTransport {
        handler: Arc::new(move |req, cancel| {
            let calls_inner = Arc::clone(&calls_t);
            let gate_inner = Arc::clone(&gate_t);
            Box::pin(async move {
                let n = calls_inner.fetch_add(1, Ordering::SeqCst) + 1;
                if let Some(c) = cancel {
                    tokio::select! {
                        _ = c.cancelled() => return Err(PixivTransportError::Cancelled),
                        _ = gate_inner.notified() => {}
                    }
                } else {
                    gate_inner.notified().await;
                }
                let lang = req
                    .headers
                    .iter()
                    .find(|(k, _)| k.eq_ignore_ascii_case("accept-language"))
                    .map(|(_, v)| v.clone())
                    .unwrap_or_default();
                Ok(PixivRawResponse {
                    status_code: 200,
                    headers: Vec::new(),
                    body: format!(r#"{{"call":{n},"lang":"{lang}"}}"#).into_bytes(),
                })
            })
        }),
    });

    let core = Arc::new(PixivClientCore::new(
        PixivHttpClientConfig::default(),
        Some(transport),
        Arc::new(|| 1_700_000_000_000),
    ));

    let url = "https://app-api.pixiv.net/v1/illust/detail?illust_id=1";
    let cancel_a = CancellationToken::new();
    let cancel_b = CancellationToken::new();

    // Two concurrent GETs with identical (url, token, accept_language) share 1 flight,
    // even when one waiter cancels!
    let c1 = Arc::clone(&core);
    let c2 = Arc::clone(&core);
    let c3 = Arc::clone(&core);
    let c4 = Arc::clone(&core);
    let ca = cancel_a.clone();
    let cb = cancel_b.clone();

    let t1 = tokio::spawn(async move {
        c1.issue(
            url,
            "GET",
            Vec::new(),
            None,
            "tok-1",
            Some("zh-CN"),
            Some(ca),
        )
        .await
    });
    let t2 = tokio::spawn(async move {
        c2.issue(
            url,
            "GET",
            Vec::new(),
            None,
            "tok-1",
            Some("zh-CN"),
            Some(cb),
        )
        .await
    });
    // Different token => separate flight.
    let t3 = tokio::spawn(async move {
        c3.issue(url, "GET", Vec::new(), None, "tok-2", Some("zh-CN"), None)
            .await
    });
    // Different accept_language => separate flight.
    let t4 = tokio::spawn(async move {
        c4.issue(url, "GET", Vec::new(), None, "tok-1", Some("ja-JP"), None)
            .await
    });

    tokio::time::sleep(Duration::from_millis(20)).await;
    assert_eq!(calls.load(Ordering::SeqCst), 3);

    // Cancelling waiter 1 must NOT abort waiter 2's shared flight.
    cancel_a.cancel();
    assert_eq!(t1.await.unwrap().unwrap_err(), PixivApiError::Cancelled);

    gate.notify_waiters();
    let r2 = t2.await.unwrap().expect("waiter 2 succeeds");
    let r3 = t3.await.unwrap().expect("tok-2 succeeds");
    let r4 = t4.await.unwrap().expect("ja-JP succeeds");
    assert!(String::from_utf8_lossy(&r2.body).contains("zh-CN"));
    assert!(String::from_utf8_lossy(&r3.body).contains("zh-CN"));
    assert!(String::from_utf8_lossy(&r4.body).contains("ja-JP"));
    assert_eq!(calls.load(Ordering::SeqCst), 3);
}

#[tokio::test]
async fn pixiv_client_cancels_underlying_flight_when_sole_waiter_cancels() {
    let flight_aborted = Arc::new(Notify::new());
    let started = Arc::new(Notify::new());
    let aborted_t = Arc::clone(&flight_aborted);
    let started_t = Arc::clone(&started);

    let transport: Arc<dyn PixivHttpTransport> = Arc::new(ScriptedTransport {
        handler: Arc::new(move |_req, cancel| {
            let aborted_inner = Arc::clone(&aborted_t);
            let started_inner = Arc::clone(&started_t);
            Box::pin(async move {
                started_inner.notify_one();
                if let Some(c) = cancel {
                    c.cancelled().await;
                    aborted_inner.notify_one();
                    return Err(PixivTransportError::Cancelled);
                }
                std::future::pending().await
            })
        }),
    });

    let core = PixivClientCore::new(
        PixivHttpClientConfig::default(),
        Some(transport),
        Arc::new(|| 1_700_000_000_000),
    );
    let token = CancellationToken::new();
    let token_c = token.clone();
    let cancel_task = tokio::spawn(async move {
        started.notified().await;
        token_c.cancel();
    });
    let err = core
        .issue(
            "https://app-api.pixiv.net/v1/illust/recommended",
            "GET",
            Vec::new(),
            None,
            "tok-1",
            None,
            Some(token),
        )
        .await
        .expect_err("cancelled");
    assert_eq!(err, PixivApiError::Cancelled);
    cancel_task.await.unwrap();
    tokio::time::timeout(Duration::from_secs(1), flight_aborted.notified())
        .await
        .expect("sole waiter cancel must abort underlying transport flight");
}

#[tokio::test]
async fn pixiv_client_401_and_400_invalid_grant_single_flight_refresh_under_concurrency() {
    for reject_status in [401u16, 400u16] {
        let refresh_gate = Arc::new(TokenRefreshGate::new());
        let session = Arc::new(MockAuthSession {
            current_id: Mutex::new(Some("100".to_owned())),
            tokens: Mutex::new(HashMap::from([(
                "100".to_owned(),
                "stale-token".to_owned(),
            )])),
            refresh_calls: AtomicUsize::new(0),
            reauth_marked: Mutex::new(Vec::new()),
            refresh_fn: Arc::new(|_| {
                Box::pin(async {
                    tokio::time::sleep(Duration::from_millis(25)).await;
                    RefreshOutcome::Refreshed("fresh-token".to_owned())
                })
            }),
        });

        let transport: Arc<dyn PixivHttpTransport> = Arc::new(ScriptedTransport {
            handler: Arc::new(move |req, _| {
                Box::pin(async move {
                    let auth = req
                        .headers
                        .iter()
                        .find(|(k, _)| k.eq_ignore_ascii_case("authorization"))
                        .map(|(_, v)| v.as_str())
                        .unwrap_or("");
                    if auth == "Bearer stale-token" {
                        return Ok(PixivRawResponse {
                            status_code: reject_status,
                            headers: Vec::new(),
                            body: br#"{"error":"invalid_grant"}"#.to_vec(),
                        });
                    }
                    Ok(PixivRawResponse {
                        status_code: 200,
                        headers: Vec::new(),
                        body: br#"{"ok":true}"#.to_vec(),
                    })
                })
            }),
        });

        let client = Arc::new(PixivHttpClient::new(
            PixivHttpClientConfig::default(),
            transport,
            Arc::clone(&session),
            refresh_gate,
            Arc::new(|| 1_700_000_000_000),
        ));

        let n = 12;
        let barrier = Arc::new(Barrier::new(n));
        let mut handles = Vec::with_capacity(n);
        for i in 0..n {
            let c = Arc::clone(&client);
            let b = Arc::clone(&barrier);
            handles.push(tokio::spawn(async move {
                b.wait().await;
                let url = format!("https://app-api.pixiv.net/v1/illust/detail?illust_id={i}");
                c.get(&url, None, None).await
            }));
        }
        for h in handles {
            let resp = h
                .await
                .unwrap()
                .expect("succeeds after single-flight refresh");
            assert_eq!(resp.status_code, 200);
        }
        assert_eq!(session.refresh_calls.load(Ordering::SeqCst), 1);
    }
}

#[tokio::test]
async fn pixiv_client_plain_400_never_triggers_refresh_and_allow_auth_replay_enforced() {
    let session = Arc::new(MockAuthSession {
        current_id: Mutex::new(Some("100".to_owned())),
        tokens: Mutex::new(HashMap::from([(
            "100".to_owned(),
            "stale-token".to_owned(),
        )])),
        refresh_calls: AtomicUsize::new(0),
        reauth_marked: Mutex::new(Vec::new()),
        refresh_fn: Arc::new(|_| {
            Box::pin(async { RefreshOutcome::Refreshed("fresh-token".to_owned()) })
        }),
    });
    let api_hits = Arc::new(AtomicUsize::new(0));
    let api_hits_t = Arc::clone(&api_hits);

    let transport: Arc<dyn PixivHttpTransport> = Arc::new(ScriptedTransport {
        handler: Arc::new(move |req, _| {
            let hits = Arc::clone(&api_hits_t);
            Box::pin(async move {
                hits.fetch_add(1, Ordering::SeqCst);
                if req.url.contains("plain-400") {
                    return Ok(PixivRawResponse {
                        status_code: 400,
                        headers: Vec::new(),
                        body: br#"{"error":{"message":"Illust not found"}}"#.to_vec(),
                    });
                }
                // Always 401 for bookmark tests.
                Ok(PixivRawResponse {
                    status_code: 401,
                    headers: Vec::new(),
                    body: br#"{"error":"invalid_grant"}"#.to_vec(),
                })
            })
        }),
    });

    let client = PixivHttpClient::new(
        PixivHttpClientConfig::default(),
        transport,
        Arc::clone(&session),
        Arc::new(TokenRefreshGate::new()),
        Arc::new(|| 1_700_000_000_000),
    );

    // 1. Plain 400 never triggers refresh.
    let err = client
        .get("https://app-api.pixiv.net/v1/plain-400", None, None)
        .await
        .expect_err("plain 400");
    assert!(matches!(
        err,
        PixivApiError::Http {
            status_code: 400,
            ..
        }
    ));
    assert_eq!(session.refresh_calls.load(Ordering::SeqCst), 0);

    // 2. POST with allow_auth_replay=false refreshes once and suppresses replay (NET-06).
    api_hits.store(0, Ordering::SeqCst);
    let err = client
        .post_form(
            "https://app-api.pixiv.net/v2/illust/bookmark/add",
            &[("illust_id", "42")],
            false,
            None,
            None,
        )
        .await
        .expect_err("replay suppressed");
    assert!(matches!(err, PixivApiError::Unauthorized(_)));
    assert_eq!(session.refresh_calls.load(Ordering::SeqCst), 1);
    assert_eq!(api_hits.load(Ordering::SeqCst), 1);

    // 3. POST with allow_auth_replay=true replays at most once then fails on second 401.
    api_hits.store(0, Ordering::SeqCst);
    session
        .tokens
        .lock()
        .unwrap()
        .insert("100".to_owned(), "stale-again".to_owned());
    let err = client
        .post_form(
            "https://app-api.pixiv.net/v2/illust/bookmark/add",
            &[("illust_id", "42")],
            true,
            None,
            None,
        )
        .await
        .expect_err("second 401 fatal");
    assert!(matches!(err, PixivApiError::Unauthorized(_)));
    assert_eq!(api_hits.load(Ordering::SeqCst), 2);
}

#[tokio::test]
async fn pixiv_client_429_per_account_cooldown_blocks_get_not_post_and_clamps_retry_after() {
    let now_ms = Arc::new(AtomicI64::new(1_000_000));
    let now_clock = Arc::clone(&now_ms);
    let sent_methods = Arc::new(Mutex::new(Vec::<String>::new()));
    let sent_t = Arc::clone(&sent_methods);
    let first_429 = Arc::new(AtomicUsize::new(0));
    let first_t = Arc::clone(&first_429);

    let transport: Arc<dyn PixivHttpTransport> = Arc::new(ScriptedTransport {
        handler: Arc::new(move |req, _| {
            let sent = Arc::clone(&sent_t);
            let first = Arc::clone(&first_t);
            Box::pin(async move {
                sent.lock().unwrap().push(req.method.clone());
                if req.method == "GET" && first.fetch_add(1, Ordering::SeqCst) == 0 {
                    return Ok(PixivRawResponse {
                        status_code: 429,
                        headers: vec![("Retry-After".to_owned(), "9999".to_owned())],
                        body: b"limited".to_vec(),
                    });
                }
                Ok(PixivRawResponse {
                    status_code: 200,
                    headers: Vec::new(),
                    body: br#"{"ok":true}"#.to_vec(),
                })
            })
        }),
    });

    let session = Arc::new(MockAuthSession {
        current_id: Mutex::new(Some("100".to_owned())),
        tokens: Mutex::new(HashMap::from([
            ("100".to_owned(), "tok-100".to_owned()),
            ("200".to_owned(), "tok-200".to_owned()),
        ])),
        refresh_calls: AtomicUsize::new(0),
        reauth_marked: Mutex::new(Vec::new()),
        refresh_fn: Arc::new(|_| {
            Box::pin(async { RefreshOutcome::Failed(RefreshFailure::Terminal("n/a".to_owned())) })
        }),
    });

    let client = PixivHttpClient::new(
        PixivHttpClientConfig::default(),
        transport,
        Arc::clone(&session),
        Arc::new(TokenRefreshGate::new()),
        Arc::new(move || now_clock.load(Ordering::SeqCst)),
    );

    // 429 installs clamped 120s cooldown for account 100.
    let err = client
        .get("https://app-api.pixiv.net/v1/feed", None, None)
        .await
        .expect_err("429");
    assert_eq!(
        err,
        PixivApiError::RateLimited {
            retry_after_ms: Some(9_999_000)
        }
    );

    // Subsequent GET on account 100 fails fast with clamped remaining (120s - 5s = 115s).
    now_ms.fetch_add(5_000, Ordering::SeqCst);
    let err = client
        .get("https://app-api.pixiv.net/v1/feed", None, None)
        .await
        .expect_err("cooling down");
    assert_eq!(
        err,
        PixivApiError::RateLimited {
            retry_after_ms: Some(115_000)
        }
    );

    // POST on account 100 still goes through.
    client
        .post_form(
            "https://app-api.pixiv.net/v2/illust/bookmark/add",
            &[("illust_id", "1")],
            false,
            None,
            None,
        )
        .await
        .expect("POST passes during read cooldown");

    // Account 200 GET is unaffected.
    *session.current_id.lock().unwrap() = Some("200".to_owned());
    client
        .get("https://app-api.pixiv.net/v1/feed", None, None)
        .await
        .expect("account 200 unaffected");

    // Switch back to 100 and advance past 120s -> GET resumes.
    *session.current_id.lock().unwrap() = Some("100".to_owned());
    now_ms.fetch_add(115_000, Ordering::SeqCst);
    client
        .get("https://app-api.pixiv.net/v1/feed", None, None)
        .await
        .expect("cooldown expired");

    assert_eq!(
        *sent_methods.lock().unwrap(),
        vec!["GET", "POST", "GET", "GET"]
    );
}

#[tokio::test]
async fn pixiv_client_get_with_credential_enforces_allowlist_and_skips_refresh() {
    let session = Arc::new(MockAuthSession {
        current_id: Mutex::new(None),
        tokens: Mutex::new(HashMap::new()),
        refresh_calls: AtomicUsize::new(0),
        reauth_marked: Mutex::new(Vec::new()),
        refresh_fn: Arc::new(|_| {
            Box::pin(async { RefreshOutcome::Refreshed("unused".to_owned()) })
        }),
    });
    let transport: Arc<dyn PixivHttpTransport> = Arc::new(ScriptedTransport {
        handler: Arc::new(|req, _| {
            Box::pin(async move {
                let auth = req
                    .headers
                    .iter()
                    .find(|(k, _)| k.eq_ignore_ascii_case("authorization"))
                    .map(|(_, v)| v.as_str())
                    .unwrap_or("");
                if auth == "Bearer good-import" {
                    Ok(PixivRawResponse {
                        status_code: 200,
                        headers: Vec::new(),
                        body: br#"{"user":{}}"#.to_vec(),
                    })
                } else {
                    Ok(PixivRawResponse {
                        status_code: 401,
                        headers: Vec::new(),
                        body: br#"{"error":"invalid_grant"}"#.to_vec(),
                    })
                }
            })
        }),
    });
    let client = PixivHttpClient::new(
        PixivHttpClientConfig::default(),
        transport,
        Arc::clone(&session),
        Arc::new(TokenRefreshGate::new()),
        Arc::new(|| 1_700_000_000_000),
    );

    // Non-allowlisted host is rejected before transport.
    assert_eq!(
        client
            .get_with_credential("https://evil.example.com/v1/user", "good-import", None)
            .await
            .expect_err("evil host"),
        PixivApiError::DestinationNotAllowed(PixivDestinationPurpose::AppApi)
    );

    // Rejected token returns Unauthorized without triggering refresh.
    assert!(matches!(
        client
            .get_with_credential(
                "https://app-api.pixiv.net/v1/user/detail",
                "bad-import",
                None
            )
            .await
            .expect_err("bad cred"),
        PixivApiError::Unauthorized(_)
    ));
    assert_eq!(session.refresh_calls.load(Ordering::SeqCst), 0);

    // Valid token succeeds even when no account is signed in.
    let resp = client
        .get_with_credential(
            "https://app-api.pixiv.net/v1/user/detail",
            "good-import",
            None,
        )
        .await
        .expect("ok");
    assert_eq!(resp.status_code, 200);
}

#[test]
fn pixiv_validate_post_response_json_and_redacted_debug_net13() {
    assert!(validate_post_response_json(200, b"").is_ok());
    assert!(validate_post_response_json(204, b"").is_ok());
    assert!(validate_post_response_json(200, b"{}").is_ok());
    assert!(validate_post_response_json(200, b"[]").is_ok());
    assert_eq!(
        validate_post_response_json(500, b"{}").unwrap_err(),
        PixivPostValidationError::Http {
            status_code: 500,
            detail: None
        }
    );
    assert_eq!(
        validate_post_response_json(200, br#"{"is_success":false,"message":"denied"}"#)
            .unwrap_err(),
        PixivPostValidationError::Http {
            status_code: 200,
            detail: Some("denied".to_owned())
        }
    );
    assert!(matches!(
        validate_post_response_json(200, br#"{"error":"boom"}"#).unwrap_err(),
        PixivPostValidationError::Http {
            status_code: 200,
            detail: Some(_)
        }
    ));
    assert!(matches!(
        validate_post_response_json(200, b"not-json").unwrap_err(),
        PixivPostValidationError::Parse(_)
    ));

    // NET-13: Debug/Display must never expose tokens, refresh tokens, or headers.
    let secret = "super-secret-access-token-xyz";
    let req = PixivRawRequest {
        method: "GET".to_owned(),
        url: "https://app-api.pixiv.net/v1/test".to_owned(),
        headers: vec![("Authorization".to_owned(), format!("Bearer {secret}"))],
        body: secret.as_bytes().to_vec(),
    };
    let req_dbg = format!("{req:?}");
    assert!(!req_dbg.contains(secret));
    assert!(!req_dbg.contains("Bearer"));

    let outcome = RefreshOutcome::Refreshed(secret.to_owned());
    assert!(!format!("{outcome:?}").contains(secret));

    let net_err = PixivApiError::Network(NetworkFailureKind::Connect, format!("Bearer {secret}"));
    assert!(!format!("{net_err:?}").contains(secret));
    assert!(!format!("{net_err}").contains(secret));

    let begin = OAuthBeginResult {
        authorize_url: format!(
            "https://app-api.pixiv.net/web/v1/login?code_challenge=abc&state={secret}"
        ),
        session_id: "sess-1".to_owned(),
        state: secret.to_owned(),
    };
    let begin_dbg = format!("{begin:?}");
    assert!(!begin_dbg.contains(secret), "leaked state: {begin_dbg}");
    assert!(
        !begin_dbg.contains("code_challenge="),
        "leaked authorize query: {begin_dbg}"
    );
    assert!(begin_dbg.contains("sess-1"));

    let redirect = RedirectDecision::Code {
        code: secret.to_owned(),
        state: Some(format!("state-{secret}")),
    };
    let redir_dbg = format!("{redirect:?}");
    assert!(
        !redir_dbg.contains(secret),
        "leaked code/state: {redir_dbg}"
    );

    let local_err = PixivApiError::LocalNetworkBlocked("router.local".to_owned());
    assert!(format!("{local_err:?}").contains("router.local"));
}

struct LoopbackDohResolver;

impl SecureResolver for LoopbackDohResolver {
    fn resolve(
        &self,
        host: String,
        revision: NetworkRevision,
        _cancel: Option<CancellationToken>,
    ) -> BoxFuture<'static, Result<ResolvedHost, ResolverError>> {
        Box::pin(async move {
            Ok(ResolvedHost {
                host,
                addresses: vec![IpAddr::V4(Ipv4Addr::LOCALHOST)],
                dns_source: DnsSource::Doh,
                revision,
                ttl: Duration::from_secs(60),
            })
        })
    }
}

#[tokio::test]
async fn policy_pixiv_transport_preserves_learned_side_effects_local_block_and_disposed() {
    let san_hosts = vec![
        "app-api.pixiv.net".to_owned(),
        "oauth.secure.pixiv.net".to_owned(),
    ];
    let certified = rcgen::generate_simple_self_signed(san_hosts).expect("cert");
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
    let server = tokio::spawn(async move {
        while let Ok((tcp, _)) = listener.accept().await {
            let acceptor = acceptor.clone();
            tokio::spawn(async move {
                let Ok(tls) = acceptor.accept(tcp).await else {
                    return;
                };
                let service = service_fn(|_req: Request<Incoming>| async move {
                    Ok::<_, hyper::Error>(
                        Response::builder()
                            .status(StatusCode::OK)
                            .header("content-type", "application/json")
                            .body(Full::new(Bytes::from_static(br#"{"ok":true}"#)))
                            .unwrap(),
                    )
                });
                let _ = ServerBuilder::new(TokioExecutor::new())
                    .serve_connection(TokioIo::new(tls), service)
                    .await;
            });
        }
    });

    let resolver: Arc<dyn SecureResolver> = Arc::new(LoopbackDohResolver);
    let policy = Arc::new(ParfaitNetworkPolicy::new(PolicyConfig::default(), resolver));
    policy.set_test_tls_loopback(Some(port), vec![cert_der]);

    // 1. Live PolicyPixivTransport request over ParfaitNetworkPolicy succeeds via DohRealSni
    //    and leaves LearnedGroupKind in policy.side_effects for Dart's drainNativeSideEffects().
    let core = PixivClientCore::with_policy(PixivHttpClientConfig::default(), Arc::clone(&policy));
    let resp = core
        .issue(
            "https://app-api.pixiv.net/v1/illust/detail?illust_id=1",
            "GET",
            Vec::new(),
            None,
            "access-token",
            None,
            None,
        )
        .await
        .expect("loopback TLS through ParfaitNetworkPolicy succeeds");
    assert_eq!(resp.status_code, 200);

    let drained = policy.drain_side_effects();
    assert!(
        drained.iter().any(|eff| matches!(
            eff,
            PolicySideEffect::LearnedGroupKind {
                group: RouteGroup::Cloudflare,
                kind: NetworkRouteKind::DohRealSni,
                ..
            }
        )),
        "expected LearnedGroupKind(Cloudflare -> DohRealSni) to remain drainable after PolicyPixivTransport::send, got: {drained:?}"
    );

    // 2. NET-17 LocalNetworkBlocked propagates through PolicyPixivTransport to both OAuthService & PixivClientCore.
    let mut blocked_hosts = BTreeSet::new();
    blocked_hosts.insert("oauth.secure.pixiv.net".to_owned());
    blocked_hosts.insert("app-api.pixiv.net".to_owned());
    let blocked_policy = Arc::new(ParfaitNetworkPolicy::new(
        PolicyConfig {
            local_network_blocked_hosts: blocked_hosts,
            ..PolicyConfig::default()
        },
        Arc::new(LoopbackDohResolver),
    ));

    let oauth_blocked =
        OAuthService::with_policy(OAuthServiceConfig::default(), Arc::clone(&blocked_policy))
            .expect("oauth service");
    let oauth_err = oauth_blocked
        .refresh_session("refresh-tok", None)
        .await
        .expect_err("must preserve LocalNetworkBlocked");
    assert_eq!(oauth_err.kind, OAuthErrorKind::LocalNetworkBlocked);
    assert_eq!(oauth_err.message, "oauth.secure.pixiv.net");
    assert!(!oauth_err.rejects_credential());

    let api_blocked = PixivClientCore::with_policy(
        PixivHttpClientConfig::default(),
        Arc::clone(&blocked_policy),
    );
    let api_err = api_blocked
        .issue(
            "https://app-api.pixiv.net/v1/user/detail",
            "GET",
            Vec::new(),
            None,
            "tok",
            None,
            None,
        )
        .await
        .expect_err("must preserve LocalNetworkBlocked");
    assert_eq!(
        api_err,
        PixivApiError::LocalNetworkBlocked("app-api.pixiv.net".to_owned())
    );

    // 3. Disposed policy maps structurally to PolicyDisposed / OAuthErrorKind::Disposed.
    policy.dispose();
    let api_disposed = core
        .issue(
            "https://app-api.pixiv.net/v1/user/detail",
            "GET",
            Vec::new(),
            None,
            "tok",
            None,
            None,
        )
        .await
        .expect_err("disposed policy");
    assert_eq!(api_disposed, PixivApiError::PolicyDisposed);

    let oauth_transport =
        PolicyPixivTransport::new(Arc::clone(&policy), PixivDestinationPurpose::OAuth);
    let tx_err = oauth_transport
        .send(
            PixivRawRequest {
                method: "POST".to_owned(),
                url: "https://oauth.secure.pixiv.net/auth/token".to_owned(),
                headers: Vec::new(),
                body: Vec::new(),
            },
            Duration::from_secs(5),
            None,
        )
        .await
        .expect_err("disposed transport");
    assert_eq!(tx_err, PixivTransportError::PolicyDisposed);

    server.abort();
}

#[tokio::test]
async fn pixiv_client_and_oauth_support_live_language_update_cooldown_clear_and_cert_failure_kind()
{
    use parfait_core::net::destination::NetworkFailureKind;

    // 1. Live language tag update preserves 429 cooldowns; clear_429_cooldown clears per-account or all.
    let core = PixivClientCore::new(
        PixivHttpClientConfig {
            language_tag: "zh-CN".to_owned(),
            ..PixivHttpClientConfig::default()
        },
        None,
        Arc::new(|| 1_000),
    );
    core.record_429("acc-1", Some("12"), Some(1_000));
    core.record_429("acc-2", Some("12"), Some(1_000));
    core.set_language_tag("ja-JP");
    assert_eq!(core.language_tag(), "ja-JP");
    let headers = core.api_headers(Some("tok"), None, Some(1_000));
    assert!(headers
        .iter()
        .any(|(k, v)| k == "Accept-Language" && v == "ja-JP"));
    assert_eq!(core.check_read_cooldown("acc-1", Some(2_000)), Some(11_000));

    core.clear_429_cooldown(Some("acc-1"));
    assert_eq!(core.check_read_cooldown("acc-1", Some(2_000)), None);
    assert_eq!(core.check_read_cooldown("acc-2", Some(2_000)), Some(11_000));
    core.clear_429_cooldown(None);
    assert_eq!(core.check_read_cooldown("acc-2", Some(2_000)), None);

    // 2. OAuthService live language update preserves live PKCE session and updates token headers.
    struct CertMismatchTransport;
    impl PixivHttpTransport for CertMismatchTransport {
        fn send(
            &self,
            _request: PixivRawRequest,
            _timeout: Duration,
            _cancel: Option<CancellationToken>,
        ) -> BoxFuture<'_, Result<PixivRawResponse, PixivTransportError>> {
            Box::pin(async {
                Err(PixivTransportError::Network(
                    NetworkFailureKind::CertificateMismatch,
                    "forged cert".to_owned(),
                ))
            })
        }
    }

    let oauth = OAuthService::new(
        OAuthServiceConfig {
            language_tag: "zh-CN".to_owned(),
            ..OAuthServiceConfig::default()
        },
        Some(Arc::new(CertMismatchTransport)),
    )
    .expect("oauth");
    let _session = oauth.begin_session().expect("begin");
    assert!(oauth.has_live_session());
    oauth.set_language_tag("en-US");
    assert!(oauth.has_live_session());
    let refresh_req = oauth.build_refresh_request("r-tok");
    assert!(refresh_req
        .headers
        .iter()
        .any(|(k, v)| k == "Accept-Language" && v == "en-US"));

    // 3. CertificateMismatch preserves structured NetworkFailureKind on OAuthError (NET-07).
    let cert_err = oauth
        .refresh_session("r-tok", None)
        .await
        .expect_err("cert mismatch");
    assert_eq!(cert_err.kind, OAuthErrorKind::Network);
    assert_eq!(
        cert_err.failure_kind,
        Some(NetworkFailureKind::CertificateMismatch)
    );
}

#[tokio::test]
async fn pixiv_client_core_dispose_cancels_active_coalesced_get_and_rejects_subsequent_requests() {
    use tokio::sync::Notify;

    struct BlockingTransport {
        calls: AtomicUsize,
        entered: Arc<Notify>,
        cancelled: Arc<Notify>,
    }

    impl PixivHttpTransport for BlockingTransport {
        fn send(
            &self,
            _request: PixivRawRequest,
            _timeout: Duration,
            cancel: Option<CancellationToken>,
        ) -> BoxFuture<'_, Result<PixivRawResponse, PixivTransportError>> {
            self.calls.fetch_add(1, Ordering::AcqRel);
            let entered = Arc::clone(&self.entered);
            let cancelled = Arc::clone(&self.cancelled);
            Box::pin(async move {
                entered.notify_waiters();
                if let Some(tok) = cancel {
                    tok.cancelled().await;
                    cancelled.notify_waiters();
                } else {
                    std::future::pending::<()>().await;
                }
                Err(PixivTransportError::Cancelled)
            })
        }
    }

    let entered = Arc::new(Notify::new());
    let cancelled = Arc::new(Notify::new());
    let transport = Arc::new(BlockingTransport {
        calls: AtomicUsize::new(0),
        entered: Arc::clone(&entered),
        cancelled: Arc::clone(&cancelled),
    });
    let core = Arc::new(PixivClientCore::new(
        PixivHttpClientConfig::default(),
        Some(Arc::clone(&transport) as Arc<dyn PixivHttpTransport>),
        Arc::new(|| 1_000),
    ));

    let url = "https://app-api.pixiv.net/v1/illust/recommended";
    let c1 = Arc::clone(&core);
    let c2 = Arc::clone(&core);
    let f1 = tokio::spawn(async move {
        c1.issue(url, "GET", Vec::new(), None, "tok", None, None)
            .await
    });
    let f2 = tokio::spawn(async move {
        c2.issue(url, "GET", Vec::new(), None, "tok", None, None)
            .await
    });

    tokio::time::timeout(Duration::from_secs(2), entered.notified())
        .await
        .expect("coalesced GET entered transport");
    assert_eq!(transport.calls.load(Ordering::Acquire), 1);

    core.dispose();
    assert!(core.is_disposed());

    tokio::time::timeout(Duration::from_secs(2), cancelled.notified())
        .await
        .expect("dispose cancelled active coalesced GET flight");
    assert_eq!(f1.await.unwrap(), Err(PixivApiError::Cancelled));
    assert_eq!(f2.await.unwrap(), Err(PixivApiError::Cancelled));

    // Subsequent GET and POST requests fail immediately without touching transport.
    assert_eq!(
        core.issue(url, "GET", Vec::new(), None, "tok", None, None)
            .await,
        Err(PixivApiError::Cancelled)
    );
    assert_eq!(
        core.issue(url, "POST", b"a=1".to_vec(), None, "tok", None, None)
            .await,
        Err(PixivApiError::Cancelled)
    );
    assert_eq!(transport.calls.load(Ordering::Acquire), 1);
}
