//! Deterministic parity tests for `parfait_net::policy::continued_fetch`
//! (1:1 coverage of `test/continued_fetch_test.dart`) plus resumable
//! `ParfaitNetworkPolicy::execute_continued_fetch_from` loopback integration
//! tests (`NET-15`, `NET-16`).

use std::future::Future;
use std::net::{IpAddr, Ipv4Addr};
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use bytes::Bytes;
use http::{Response, StatusCode};
use http_body_util::{Full, StreamBody};
use hyper::body::Frame;
use hyper::service::service_fn;
use hyper_util::rt::{TokioExecutor, TokioIo};
use hyper_util::server::conn::auto::Builder as ServerBuilder;
use parfait_core::net::destination::{NetworkFailureKind, PixivDestinationPurpose};
use parfait_net::error::TransportError;
use parfait_net::policy::{
    AsyncChunkStream, ContinuationOpener, ContinuedFetchConfig, ContinuedFetchError,
    ContinuedFetchStream, OpenedRangeResponse, ParfaitNetworkPolicy, PolicyConfig,
    PolicyContinuedOutcome, PolicyError, PolicyHttpRequest, DEFAULT_MAX_CONTINUATIONS,
};
use parfait_net::resolver::{
    EchConfigResult, NetworkRevision, ResolvedHost, ResolverError, SecureResolver,
};
use parfait_net::CancellationToken;
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use tokio::net::TcpListener;
use tokio::sync::mpsc;
use tokio_rustls::TlsAcceptor;

const MIB: usize = 1 << 20;

#[derive(Clone, Copy)]
struct Plan {
    chunk: usize,
    interval: Duration,
    stall_at: Option<usize>,
    fail_at: Option<usize>,
    end_at: Option<usize>,
    status: u16,
    shift_range: i64,
    extra_bytes: usize,
}

impl Plan {
    const fn fast() -> Self {
        Self {
            chunk: 64 * 1024,
            interval: Duration::from_millis(10),
            stall_at: None,
            fail_at: None,
            end_at: None,
            status: 206,
            shift_range: 0,
            extra_bytes: 0,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct RecordedRequest {
    start: u64,
    if_range: Option<String>,
    elsewhere: bool,
}

struct PacedStream {
    rx: mpsc::UnboundedReceiver<Result<Vec<u8>, TransportError>>,
    open_conns: Arc<AtomicUsize>,
    closed: Arc<AtomicBool>,
    producer_abort: CancellationToken,
}

impl PacedStream {
    fn hang_up(&self) {
        if !self.closed.swap(true, Ordering::AcqRel) {
            self.producer_abort.cancel();
            self.open_conns.fetch_sub(1, Ordering::AcqRel);
        }
    }
}

impl Drop for PacedStream {
    fn drop(&mut self) {
        self.hang_up();
    }
}

impl AsyncChunkStream for PacedStream {
    fn next_chunk(
        &mut self,
    ) -> Pin<Box<dyn Future<Output = Result<Option<bytes::Bytes>, TransportError>> + Send + '_>>
    {
        Box::pin(async move {
            match self.rx.recv().await {
                Some(Ok(bytes)) => Ok(Some(bytes::Bytes::from(bytes))),
                Some(Err(err)) => Err(err),
                None => Ok(None),
            }
        })
    }
}

type PlanFn = Arc<dyn Fn(usize) -> Plan + Send + Sync>;

struct MockRangeServer {
    data: Arc<Vec<u8>>,
    etag: Option<String>,
    plan: PlanFn,
    requests: Arc<Mutex<Vec<RecordedRequest>>>,
    open_connections: Arc<AtomicUsize>,
    peak_connections: Arc<AtomicUsize>,
}

impl MockRangeServer {
    fn new(
        size: usize,
        etag: Option<&str>,
        plan: impl Fn(usize) -> Plan + Send + Sync + 'static,
    ) -> Self {
        let data: Vec<u8> = (0..size).map(|i| ((i * 31) % 251) as u8).collect();
        Self {
            data: Arc::new(data),
            etag: etag.map(str::to_owned),
            plan: Arc::new(plan),
            requests: Arc::new(Mutex::new(Vec::new())),
            open_connections: Arc::new(AtomicUsize::new(0)),
            peak_connections: Arc::new(AtomicUsize::new(0)),
        }
    }

    fn open_response(
        &self,
        start: u64,
        if_range: Option<String>,
        elsewhere: bool,
        cancel: CancellationToken,
    ) -> OpenedRangeResponse<PacedStream> {
        let nth = {
            let mut reqs = self.requests.lock().unwrap();
            let idx = reqs.len();
            reqs.push(RecordedRequest {
                start,
                if_range,
                elsewhere,
            });
            idx
        };
        let plan = (self.plan)(nth);
        let cur = self.open_connections.fetch_add(1, Ordering::AcqRel) + 1;
        self.peak_connections.fetch_max(cur, Ordering::AcqRel);

        let closed = Arc::new(AtomicBool::new(false));
        let producer_abort = cancel.child_token();
        let (tx, rx) = mpsc::unbounded_channel();

        let data = Arc::clone(&self.data);
        let open_conns = Arc::clone(&self.open_connections);
        let closed_task = Arc::clone(&closed);
        let abort_task = producer_abort.clone();

        tokio::spawn(async move {
            let payload: Vec<u8> = if plan.status == 200 {
                (*data).clone()
            } else {
                let mut slice = data[start as usize..].to_vec();
                if plan.extra_bytes > 0 {
                    slice.extend(std::iter::repeat_n(0xAA, plan.extra_bytes));
                }
                slice
            };
            let mut sent = 0usize;
            loop {
                tokio::select! {
                    biased;
                    _ = abort_task.cancelled() => {
                        if !closed_task.swap(true, Ordering::AcqRel) {
                            open_conns.fetch_sub(1, Ordering::AcqRel);
                        }
                        break;
                    }
                    _ = tokio::time::sleep(plan.interval) => {}
                }
                if plan.fail_at.is_some_and(|at| sent >= at) {
                    let _ = tx.send(Err(TransportError::Connection("reset".to_owned())));
                    if !closed_task.swap(true, Ordering::AcqRel) {
                        open_conns.fetch_sub(1, Ordering::AcqRel);
                    }
                    break;
                }
                if plan.end_at.is_some_and(|at| sent >= at) {
                    if !closed_task.swap(true, Ordering::AcqRel) {
                        open_conns.fetch_sub(1, Ordering::AcqRel);
                    }
                    break;
                }
                if plan.stall_at.is_some_and(|at| sent >= at) {
                    continue;
                }
                let n = plan.chunk.min(payload.len().saturating_sub(sent));
                if n > 0 && tx.send(Ok(payload[sent..sent + n].to_vec())).is_err() {
                    if !closed_task.swap(true, Ordering::AcqRel) {
                        open_conns.fetch_sub(1, Ordering::AcqRel);
                    }
                    break;
                }
                sent += n;
                if sent >= payload.len() {
                    if !closed_task.swap(true, Ordering::AcqRel) {
                        open_conns.fetch_sub(1, Ordering::AcqRel);
                    }
                    break;
                }
            }
        });

        let total = self.data.len() as u64;
        let shown = (start as i64 + plan.shift_range).max(0) as u64;
        OpenedRangeResponse {
            status_code: plan.status,
            content_range: (plan.status == 206)
                .then(|| format!("bytes {shown}-{}/{total}", total - 1)),
            etag: self.etag.clone(),
            stream: PacedStream {
                rx,
                open_conns: Arc::clone(&self.open_connections),
                closed,
                producer_abort,
            },
            abort_token: cancel,
        }
    }

    fn starts(&self) -> Vec<u64> {
        self.requests
            .lock()
            .unwrap()
            .iter()
            .map(|r| r.start)
            .collect()
    }

    fn elsewhere(&self) -> Vec<bool> {
        self.requests
            .lock()
            .unwrap()
            .iter()
            .map(|r| r.elsewhere)
            .collect()
    }

    fn request_count(&self) -> usize {
        self.requests.lock().unwrap().len()
    }

    fn open_conns(&self) -> usize {
        self.open_connections.load(Ordering::Acquire)
    }

    fn peak_conns(&self) -> usize {
        self.peak_connections.load(Ordering::Acquire)
    }
}

struct ServerOpener(Arc<MockRangeServer>);

impl ContinuationOpener<PacedStream> for ServerOpener {
    fn open(
        &self,
        start_byte: u64,
        if_range: Option<String>,
        elsewhere: bool,
        cancel: CancellationToken,
    ) -> Pin<
        Box<
            dyn Future<Output = Result<OpenedRangeResponse<PacedStream>, ContinuedFetchError>>
                + Send
                + '_,
        >,
    > {
        let resp = self
            .0
            .open_response(start_byte, if_range, elsewhere, cancel);
        Box::pin(async move { Ok(resp) })
    }
}

async fn flush_tasks() {
    for _ in 0..16 {
        tokio::task::yield_now().await;
    }
}

// ---------------------------------------------------------------------------
// 1. 1:1 parity with `test/continued_fetch_test.dart`
// ---------------------------------------------------------------------------

#[tokio::test(start_paused = true)]
async fn streams_1b_1mib_and_10_5mib_on_single_connection() {
    for size in [1, MIB, 10 * MIB + MIB / 2] {
        let server = Arc::new(MockRangeServer::new(size, None, |_| Plan::fast()));
        let first = server.open_response(0, None, false, CancellationToken::new());
        let mut cf = ContinuedFetchStream::new(
            first,
            ServerOpener(Arc::clone(&server)),
            ContinuedFetchConfig::default(),
            CancellationToken::new(),
        )
        .unwrap();

        let mut got = Vec::with_capacity(size);
        while let Some(chunk) = cf.next_chunk().await.unwrap() {
            got.extend_from_slice(&chunk);
        }
        drop(cf);
        flush_tasks().await;

        assert_eq!(got, *server.data, "byte-exact match for size={size}");
        assert_eq!(server.request_count(), 1);
        assert_eq!(server.open_conns(), 0);
        assert_eq!(server.peak_conns(), 1);
    }
}

#[tokio::test(start_paused = true)]
async fn stalled_body_continues_after_2s_and_zero_byte_stall_goes_elsewhere() {
    let server = Arc::new(MockRangeServer::new(2 * MIB, None, |nth| match nth {
        0 => Plan {
            stall_at: Some(320 * 1024),
            ..Plan::fast()
        },
        1 => Plan {
            stall_at: Some(0),
            ..Plan::fast()
        },
        _ => Plan::fast(),
    }));
    let first = server.open_response(0, None, false, CancellationToken::new());
    let mut cf = ContinuedFetchStream::new(
        first,
        ServerOpener(Arc::clone(&server)),
        ContinuedFetchConfig::default(),
        CancellationToken::new(),
    )
    .unwrap();

    // Drain initial 320 KiB on connection 0.
    let mut got = Vec::new();
    while got.len() < 320 * 1024 {
        got.extend_from_slice(&cf.next_chunk().await.unwrap().unwrap());
    }
    assert_eq!(server.starts(), vec![0]);

    // Drive the remainder: stall at 2s opens hop 1 (same route), hop 1 stalls with 0 bytes ->
    // 2s later opens hop 2 (elsewhere=true) which finishes the file.
    while let Some(chunk) = cf.next_chunk().await.unwrap() {
        got.extend_from_slice(&chunk);
    }
    drop(cf);
    flush_tasks().await;

    assert_eq!(got, *server.data);
    assert_eq!(server.starts(), vec![0, 320 * 1024, 320 * 1024]);
    assert_eq!(server.elsewhere(), vec![false, false, true]);
    assert_eq!(server.open_conns(), 0);
    assert_eq!(server.peak_conns(), 1);
}

#[tokio::test(start_paused = true)]
async fn dropped_connection_continues_on_same_route() {
    let server = Arc::new(MockRangeServer::new(2 * MIB, None, |nth| {
        if nth == 0 {
            Plan {
                fail_at: Some(512 * 1024),
                ..Plan::fast()
            }
        } else {
            Plan::fast()
        }
    }));
    let first = server.open_response(0, None, false, CancellationToken::new());
    let mut cf = ContinuedFetchStream::new(
        first,
        ServerOpener(Arc::clone(&server)),
        ContinuedFetchConfig::default(),
        CancellationToken::new(),
    )
    .unwrap();

    let mut got = Vec::new();
    while let Some(chunk) = cf.next_chunk().await.unwrap() {
        got.extend_from_slice(&chunk);
    }
    drop(cf);
    flush_tasks().await;

    assert_eq!(got, *server.data);
    assert_eq!(server.starts(), vec![0, 512 * 1024]);
    assert_eq!(server.elsewhere(), vec![false, false]);
    assert_eq!(server.open_conns(), 0);
    assert_eq!(server.peak_conns(), 1);
}

#[tokio::test(start_paused = true)]
async fn continuations_stop_at_bound_then_failure_or_early_end_fails_as_transport() {
    for early_end in [false, true] {
        let server = Arc::new(MockRangeServer::new(2 * MIB, None, move |nth| match nth {
            0 => Plan {
                stall_at: Some(64 * 1024),
                ..Plan::fast()
            },
            n if n == DEFAULT_MAX_CONTINUATIONS => {
                if early_end {
                    Plan {
                        end_at: Some(0),
                        interval: Duration::from_secs(15),
                        ..Plan::fast()
                    }
                } else {
                    Plan {
                        stall_at: Some(0),
                        fail_at: Some(0),
                        interval: Duration::from_secs(15),
                        ..Plan::fast()
                    }
                }
            }
            _ => Plan {
                stall_at: Some(0),
                ..Plan::fast()
            },
        }));
        let first = server.open_response(0, None, false, CancellationToken::new());
        let mut cf = ContinuedFetchStream::new(
            first,
            ServerOpener(Arc::clone(&server)),
            ContinuedFetchConfig::default(),
            CancellationToken::new(),
        )
        .unwrap();

        assert_eq!(cf.next_chunk().await.unwrap().unwrap().len(), 64 * 1024);
        let started = tokio::time::Instant::now();
        let err = cf.next_chunk().await.unwrap_err();
        drop(cf);
        flush_tasks().await;

        assert!(
            matches!(
                err,
                ContinuedFetchError::Transport(NetworkFailureKind::Reset, _)
            ),
            "expected transport Reset for early_end={early_end}, got {err:?}"
        );
        assert_eq!(server.request_count(), 1 + DEFAULT_MAX_CONTINUATIONS);
        // 4 stalls (8s) + last connection left alone for its full 15s interval (~23s total).
        assert!(started.elapsed() >= Duration::from_secs(20));
        assert_eq!(server.open_conns(), 0);
    }
}

#[tokio::test(start_paused = true)]
async fn continuations_send_if_range_and_reject_200_or_shifted_range_or_overshoot() {
    // 1. Valid continuation sends If-Range with first ETag.
    let server = Arc::new(MockRangeServer::new(2 * MIB, Some("\"abc\""), |nth| {
        if nth == 0 {
            Plan {
                fail_at: Some(64 * 1024),
                ..Plan::fast()
            }
        } else {
            Plan::fast()
        }
    }));
    let first = server.open_response(0, None, false, CancellationToken::new());
    let mut cf = ContinuedFetchStream::new(
        first,
        ServerOpener(Arc::clone(&server)),
        ContinuedFetchConfig::default(),
        CancellationToken::new(),
    )
    .unwrap();
    let mut got = Vec::new();
    while let Some(c) = cf.next_chunk().await.unwrap() {
        got.extend_from_slice(&c);
    }
    assert_eq!(got, *server.data);
    assert_eq!(
        server.requests.lock().unwrap()[1].if_range.as_deref(),
        Some("\"abc\"")
    );

    // 2. 200 to If-Range AND shifted Content-Range both fail terminally without appending/retry.
    for (plan, etag) in [
        (
            Plan {
                status: 200,
                ..Plan::fast()
            },
            Some("\"abc\""),
        ),
        (
            Plan {
                shift_range: 1,
                ..Plan::fast()
            },
            None,
        ),
    ] {
        let srv = Arc::new(MockRangeServer::new(2 * MIB, etag, move |nth| {
            if nth == 0 {
                Plan {
                    fail_at: Some(64 * 1024),
                    ..Plan::fast()
                }
            } else {
                plan
            }
        }));
        let first = srv.open_response(0, None, false, CancellationToken::new());
        let mut cf = ContinuedFetchStream::new(
            first,
            ServerOpener(Arc::clone(&srv)),
            ContinuedFetchConfig::default(),
            CancellationToken::new(),
        )
        .unwrap();
        let mut bytes = 0usize;
        let err = loop {
            match cf.next_chunk().await {
                Ok(Some(c)) => bytes += c.len(),
                Ok(None) => panic!("expected mismatch error"),
                Err(e) => break e,
            }
        };
        drop(cf);
        flush_tasks().await;
        assert!(matches!(err, ContinuedFetchError::Mismatch(_)));
        assert_eq!(bytes, 64 * 1024);
        assert_eq!(srv.request_count(), 2);
        assert_eq!(srv.open_conns(), 0);
    }

    // 3. Body overshoot fails terminally with Mismatch.
    let overshoot_srv = Arc::new(MockRangeServer::new(64 * 1024, None, |_| Plan {
        extra_bytes: 16,
        ..Plan::fast()
    }));
    let first = overshoot_srv.open_response(0, None, false, CancellationToken::new());
    let mut cf = ContinuedFetchStream::new(
        first,
        ServerOpener(Arc::clone(&overshoot_srv)),
        ContinuedFetchConfig::default(),
        CancellationToken::new(),
    )
    .unwrap();
    let err = loop {
        match cf.next_chunk().await {
            Ok(Some(_)) => {}
            Ok(None) => panic!("expected overshoot mismatch"),
            Err(e) => break e,
        }
    };
    drop(cf);
    flush_tasks().await;
    assert!(matches!(err, ContinuedFetchError::Mismatch(_)));
    assert_eq!(overshoot_srv.open_conns(), 0);
}

#[tokio::test(start_paused = true)]
async fn continuation_200_without_if_range_retries_elsewhere_or_fails_if_always_200() {
    for always in [false, true] {
        let srv = Arc::new(MockRangeServer::new(2 * MIB, None, move |nth| match nth {
            0 => Plan {
                fail_at: Some(64 * 1024),
                ..Plan::fast()
            },
            1 => Plan {
                status: 200,
                ..Plan::fast()
            },
            _ => {
                if always {
                    Plan {
                        status: 200,
                        ..Plan::fast()
                    }
                } else {
                    Plan::fast()
                }
            }
        }));
        let first = srv.open_response(0, None, false, CancellationToken::new());
        let mut cf = ContinuedFetchStream::new(
            first,
            ServerOpener(Arc::clone(&srv)),
            ContinuedFetchConfig::default(),
            CancellationToken::new(),
        )
        .unwrap();

        let mut got = Vec::new();
        let mut terminal_err = None;
        loop {
            match cf.next_chunk().await {
                Ok(Some(c)) => got.extend_from_slice(&c),
                Ok(None) => break,
                Err(e) => {
                    terminal_err = Some(e);
                    break;
                }
            }
        }
        drop(cf);
        flush_tasks().await;

        if always {
            assert!(matches!(
                terminal_err,
                Some(ContinuedFetchError::Mismatch(_))
            ));
            assert_eq!(got.len(), 64 * 1024);
            assert_eq!(srv.request_count(), 1 + DEFAULT_MAX_CONTINUATIONS);
        } else {
            assert_eq!(terminal_err, None);
            assert_eq!(got, *srv.data);
            assert_eq!(srv.elsewhere(), vec![false, false, true]);
        }
        assert_eq!(srv.open_conns(), 0);
    }
}

#[tokio::test(start_paused = true)]
async fn cancelling_mid_transfer_and_before_listening_closes_live_connection() {
    // 1. Mid-transfer cancellation.
    let srv = Arc::new(MockRangeServer::new(10 * MIB, None, |_| Plan {
        chunk: 1000,
        interval: Duration::from_millis(100),
        ..Plan::fast()
    }));
    let cancel = CancellationToken::new();
    let first = srv.open_response(0, None, false, CancellationToken::new());
    let mut cf = ContinuedFetchStream::new(
        first,
        ServerOpener(Arc::clone(&srv)),
        ContinuedFetchConfig::default(),
        cancel.clone(),
    )
    .unwrap();
    let first_chunk = cf.next_chunk().await.unwrap().unwrap();
    assert_eq!(first_chunk.len(), 1000);
    assert_eq!(srv.open_conns(), 1);
    cancel.cancel();
    assert_eq!(cf.next_chunk().await, Err(ContinuedFetchError::Cancelled));
    drop(cf);
    flush_tasks().await;
    assert_eq!(srv.open_conns(), 0);

    // 2. Cancelled before first poll leaves nothing running.
    let srv2 = Arc::new(MockRangeServer::new(4 * MIB, None, |_| Plan::fast()));
    let cancel2 = CancellationToken::new();
    let first2 = srv2.open_response(0, None, false, CancellationToken::new());
    let mut cf2 = ContinuedFetchStream::new(
        first2,
        ServerOpener(Arc::clone(&srv2)),
        ContinuedFetchConfig::default(),
        cancel2.clone(),
    )
    .unwrap();
    cancel2.cancel();
    assert_eq!(cf2.next_chunk().await, Err(ContinuedFetchError::Cancelled));
    drop(cf2);
    flush_tasks().await;
    assert_eq!(srv2.request_count(), 1);
    assert_eq!(srv2.open_conns(), 0);
}

#[tokio::test(start_paused = true)]
async fn paused_reader_is_not_a_stall_and_resuming_finishes() {
    let srv = Arc::new(MockRangeServer::new(2 * MIB, None, |_| Plan::fast()));
    let first = srv.open_response(0, None, false, CancellationToken::new());
    let mut cf = ContinuedFetchStream::new(
        first,
        ServerOpener(Arc::clone(&srv)),
        ContinuedFetchConfig::default(),
        CancellationToken::new(),
    )
    .unwrap();

    // Pause reading for 10s (well beyond 2s body stall); pull-based stream must NOT open continuations.
    tokio::time::sleep(Duration::from_secs(10)).await;
    assert_eq!(srv.request_count(), 1);

    let mut got = Vec::new();
    while let Some(c) = cf.next_chunk().await.unwrap() {
        got.extend_from_slice(&c);
    }
    drop(cf);
    flush_tasks().await;
    assert_eq!(got, *srv.data);
    assert_eq!(srv.request_count(), 1);
    assert_eq!(srv.open_conns(), 0);
}

// ---------------------------------------------------------------------------
// 2. Resumable `ParfaitNetworkPolicy::execute_continued_fetch_from` integration
// ---------------------------------------------------------------------------

struct OfflineResolver;
impl SecureResolver for OfflineResolver {
    fn resolve(
        &self,
        _host: String,
        _revision: NetworkRevision,
        _cancel: Option<CancellationToken>,
    ) -> parfait_net::resolver::BoxFuture<'static, Result<ResolvedHost, ResolverError>> {
        Box::pin(async { Err(ResolverError::Resolution("offline".into())) })
    }
}

async fn spawn_range_tls_server<F, Fut>(
    san_host: &str,
    handler: F,
) -> (u16, Vec<u8>, tokio::task::JoinHandle<()>)
where
    F: Fn(hyper::Request<hyper::body::Incoming>) -> Fut + Send + Sync + 'static,
    Fut: Future<
            Output = Response<
                http_body_util::combinators::BoxBody<Bytes, std::convert::Infallible>,
            >,
        > + Send
        + 'static,
{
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
    server_cfg.alpn_protocols = vec![b"http/1.1".to_vec()];
    let acceptor = TlsAcceptor::from(Arc::new(server_cfg));

    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let handler = Arc::new(handler);

    let handle = tokio::spawn(async move {
        while let Ok((tcp, _)) = listener.accept().await {
            let acceptor = acceptor.clone();
            let handler = Arc::clone(&handler);
            tokio::spawn(async move {
                let Ok(tls) = acceptor.accept(tcp).await else {
                    return;
                };
                let service = service_fn(move |req| {
                    let h = Arc::clone(&handler);
                    async move { Ok::<_, std::convert::Infallible>(h(req).await) }
                });
                let _ = ServerBuilder::new(TokioExecutor::new())
                    .serve_connection(TokioIo::new(tls), service)
                    .await;
            });
        }
    });

    (port, cert_der, handle)
}

fn full_body(
    bytes: impl Into<Bytes>,
) -> http_body_util::combinators::BoxBody<Bytes, std::convert::Infallible> {
    use http_body_util::BodyExt;
    Full::new(bytes.into()).boxed()
}

#[tokio::test]
async fn execute_continued_fetch_from_resumes_validates_range_handles_plain_and_preserves_headers()
{
    let payload: Vec<u8> = (0..1000u32).map(|i| (i % 251) as u8).collect();
    let payload_srv = Arc::new(payload.clone());
    type RecordedHeaders = Arc<Mutex<Vec<(String, Vec<(String, String)>)>>>;
    let seen_headers: RecordedHeaders = Arc::new(Mutex::new(Vec::new()));
    let seen_srv = Arc::clone(&seen_headers);
    let resume_hits = Arc::new(AtomicUsize::new(0));
    let resume_hits_srv = Arc::clone(&resume_hits);

    let (port, cert_der, server) = spawn_range_tls_server("i.pximg.net", move |req| {
        let data = Arc::clone(&payload_srv);
        let seen = Arc::clone(&seen_srv);
        let hits = Arc::clone(&resume_hits_srv);
        async move {
            let path = req.uri().path().to_owned();
            let hdrs: Vec<(String, String)> = req
                .headers()
                .iter()
                .map(|(k, v)| (k.as_str().to_owned(), v.to_str().unwrap_or("").to_owned()))
                .collect();
            seen.lock().unwrap().push((path.clone(), hdrs.clone()));
            let range_val = hdrs
                .iter()
                .find(|(k, _)| k.eq_ignore_ascii_case("range"))
                .map(|(_, v)| v.as_str());

            match path.as_str() {
                "/resume-ok" => {
                    let n = hits.fetch_add(1, Ordering::AcqRel);
                    if n == 0 {
                        // First resumed hop from 400: delivers 400..650 then truncated EOF.
                        assert_eq!(range_val, Some("bytes=400-"));
                        Response::builder()
                            .status(StatusCode::PARTIAL_CONTENT)
                            .header("content-range", "bytes 400-649/1000")
                            .header("etag", "\"v1\"")
                            .body(full_body(data[400..650].to_vec()))
                            .unwrap()
                    } else {
                        // Continuation hop from 650: delivers remaining 650..1000.
                        assert_eq!(range_val, Some("bytes=650-"));
                        Response::builder()
                            .status(StatusCode::PARTIAL_CONTENT)
                            .header("content-range", "bytes 650-999/1000")
                            .header("etag", "\"v1\"")
                            .body(full_body(data[650..1000].to_vec()))
                            .unwrap()
                    }
                }
                "/mismatch-wrong-start" => Response::builder()
                    .status(StatusCode::PARTIAL_CONTENT)
                    .header("content-range", "bytes 0-999/1000")
                    .body(full_body(data.as_slice().to_vec()))
                    .unwrap(),
                "/mismatch-unsized" => Response::builder()
                    .status(StatusCode::PARTIAL_CONTENT)
                    .header("content-range", "bytes 400-999/*")
                    .body(full_body(data[400..].to_vec()))
                    .unwrap(),
                "/plain-200" => Response::builder()
                    .status(StatusCode::OK)
                    .header("content-length", "1000")
                    .body(full_body(data.as_slice().to_vec()))
                    .unwrap(),
                "/plain-416" => Response::builder()
                    .status(StatusCode::RANGE_NOT_SATISFIABLE)
                    .header("content-range", "bytes */1000")
                    .body(full_body(Vec::new()))
                    .unwrap(),
                "/ugoira-oversized" => Response::builder()
                    .status(StatusCode::PARTIAL_CONTENT)
                    .header("content-range", "bytes 0-3/50000000")
                    .body(full_body(b"PK\x03\x04".to_vec()))
                    .unwrap(),
                _ => Response::builder()
                    .status(StatusCode::NOT_FOUND)
                    .body(full_body(Vec::new()))
                    .unwrap(),
            }
        }
    })
    .await;

    let policy = Arc::new(ParfaitNetworkPolicy::new(
        PolicyConfig {
            bootstrap_no_sni_enabled: true,
            ..PolicyConfig::default()
        },
        Arc::new(OfflineResolver),
    ));
    policy.set_test_tls_loopback(Some(port), vec![cert_der]);
    policy.seed_fast_route("i.pximg.net", IpAddr::V4(Ipv4Addr::LOCALHOST));

    // 1. Resumed transfer (resume_offset = 400): deduplicates caller Range header,
    //    preserves Referer/custom headers, validates start == 400, and continues to EOF!
    let outcome = policy
        .execute_continued_fetch_from(
            PolicyHttpRequest {
                purpose: PixivDestinationPurpose::Image,
                method: "GET".into(),
                url: "https://i.pximg.net/resume-ok".into(),
                headers: vec![
                    ("Referer".into(), "https://www.pixiv.net/".into()),
                    ("Range".into(), "bytes=0-10".into()),
                ],
                body: Vec::new(),
                background: false,
                pin: None,
                track: None,
            },
            400,
            ContinuedFetchConfig::default(),
            None,
            None,
        )
        .await
        .expect("resumed 206 succeeds");

    let mut resumed_stream = match outcome {
        PolicyContinuedOutcome::Continued { head, stream, .. } => {
            assert_eq!(head.status_code, 206);
            assert_eq!(stream.tracker().from_byte(), 400);
            assert_eq!(stream.tracker().expected_length(), 600);
            assert_eq!(stream.tracker().total_bytes(), 1000);
            stream
        }
        PolicyContinuedOutcome::Plain(_) => panic!("expected Continued outcome"),
    };
    let mut got_tail = Vec::new();
    while let Some(chunk) = resumed_stream.next_chunk().await.unwrap() {
        got_tail.extend_from_slice(&chunk);
    }
    assert_eq!(got_tail, payload[400..]);

    // Verify caller headers preserved and Range was NOT duplicated.
    {
        let log = seen_headers.lock().unwrap();
        let (_, first_hdrs) = &log[0];
        let range_headers: Vec<&str> = first_hdrs
            .iter()
            .filter(|(k, _)| k.eq_ignore_ascii_case("range"))
            .map(|(_, v)| v.as_str())
            .collect();
        assert_eq!(range_headers, vec!["bytes=400-"]);
        assert!(first_hdrs
            .iter()
            .any(|(k, v)| k.eq_ignore_ascii_case("referer") && v == "https://www.pixiv.net/"));
    }

    // 2. Mismatched 206 (wrong start OR unsized total) returns distinct ContinuedFetchMismatch!
    for path in ["/mismatch-wrong-start", "/mismatch-unsized"] {
        let err = policy
            .execute_continued_fetch_from(
                PolicyHttpRequest {
                    purpose: PixivDestinationPurpose::Image,
                    method: "GET".into(),
                    url: format!("https://i.pximg.net{path}"),
                    headers: Vec::new(),
                    body: Vec::new(),
                    background: false,
                    pin: None,
                    track: None,
                },
                400,
                ContinuedFetchConfig::default(),
                None,
                None,
            )
            .await
            .err()
            .unwrap();
        assert!(
            matches!(err, PolicyError::ContinuedFetchMismatch(ref m) if m.contains("asked bytes=400-")),
            "expected ContinuedFetchMismatch for {path}, got {err:?}"
        );
    }

    // 3. Non-206 (200 full body and 416 range not satisfiable) returns Plain with actual status/body!
    let plain_200 = policy
        .execute_continued_fetch_from(
            PolicyHttpRequest {
                purpose: PixivDestinationPurpose::Image,
                method: "GET".into(),
                url: "https://i.pximg.net/plain-200".into(),
                headers: Vec::new(),
                body: Vec::new(),
                background: false,
                pin: None,
                track: None,
            },
            400,
            ContinuedFetchConfig::default(),
            None,
            None,
        )
        .await
        .expect("200 returns Plain");
    match plain_200 {
        PolicyContinuedOutcome::Plain(mut p) => {
            assert_eq!(p.stream.head.status_code, 200);
            let mut full = Vec::new();
            while let Some(c) = p.stream.next_chunk().await.unwrap() {
                full.extend_from_slice(&c);
            }
            assert_eq!(full, payload);
        }
        PolicyContinuedOutcome::Continued { .. } => panic!("expected Plain on 200"),
    }

    let plain_416 = policy
        .execute_continued_fetch_from(
            PolicyHttpRequest {
                purpose: PixivDestinationPurpose::Image,
                method: "GET".into(),
                url: "https://i.pximg.net/plain-416".into(),
                headers: Vec::new(),
                body: Vec::new(),
                background: false,
                pin: None,
                track: None,
            },
            400,
            ContinuedFetchConfig::default(),
            None,
            None,
        )
        .await
        .expect("416 returns Plain");
    match plain_416 {
        PolicyContinuedOutcome::Plain(p) => {
            assert_eq!(p.stream.head.status_code, 416);
        }
        PolicyContinuedOutcome::Continued { .. } => panic!("expected Plain on 416"),
    }

    // 4. Fresh transfer (resume_offset = 0) exposes total_bytes upfront before reading chunks
    //    so UgoiraRepository can enforce maxArchiveCompressedBytes without buffering!
    let ugoira = policy
        .execute_continued_fetch_from(
            PolicyHttpRequest {
                purpose: PixivDestinationPurpose::Image,
                method: "GET".into(),
                url: "https://i.pximg.net/ugoira-oversized".into(),
                headers: Vec::new(),
                body: Vec::new(),
                background: false,
                pin: None,
                track: None,
            },
            0,
            ContinuedFetchConfig::default(),
            None,
            None,
        )
        .await
        .expect("ugoira 206 opens");
    match ugoira {
        PolicyContinuedOutcome::Continued { head, stream, .. } => {
            assert_eq!(head.status_code, 206);
            assert_eq!(stream.tracker().total_bytes(), 50_000_000);
            // Caller aborts immediately without pulling chunks.
            drop(stream);
        }
        PolicyContinuedOutcome::Plain(_) => panic!("expected Continued for sized 206"),
    }

    policy.dispose();
    server.abort();
}

#[tokio::test]
async fn execute_continued_fetch_from_sets_pin_resuming_and_honors_idle_timeout_override() {
    // 1. Verify resume_offset > 0 sets ImageRoutePin.resuming = true so a route that
    //    previously ignored Range (serves_ranges = false) is deprioritized behind `origin`.
    struct StaticEchResolver {
        front: IpAddr,
    }
    impl SecureResolver for StaticEchResolver {
        fn resolve(
            &self,
            _host: String,
            _revision: NetworkRevision,
            _cancel: Option<CancellationToken>,
        ) -> parfait_net::resolver::BoxFuture<'static, Result<ResolvedHost, ResolverError>>
        {
            Box::pin(async { Err(ResolverError::Resolution("offline".into())) })
        }
        fn supports_ech(&self) -> bool {
            true
        }
        fn lookup_ech_config(
            &self,
            _front_host: String,
            _revision: NetworkRevision,
            _cancel: Option<CancellationToken>,
        ) -> parfait_net::resolver::BoxFuture<'static, Result<EchConfigResult, ResolverError>>
        {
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

    let (port, cert_der, server) = spawn_range_tls_server("i.pximg.net", move |req| async move {
        if req.uri().path() == "/idle-stall" {
            // Send 1 chunk then stall forever so idle_timeout_override triggers!
            let (tx, rx) =
                mpsc::unbounded_channel::<Result<Frame<Bytes>, std::convert::Infallible>>();
            let _ = tx.send(Ok(Frame::data(Bytes::from_static(b"head"))));
            tokio::spawn(async move {
                let _hold = tx;
                tokio::time::sleep(Duration::from_secs(60)).await;
            });
            let stream = futures_util::stream::unfold(rx, |mut rx| async move {
                rx.recv().await.map(|item| (item, rx))
            });
            use http_body_util::BodyExt;
            return Response::builder()
                .status(StatusCode::OK)
                .body(StreamBody::new(stream).boxed())
                .unwrap();
        }
        Response::builder()
            .status(StatusCode::PARTIAL_CONTENT)
            .header("content-range", "bytes 100-103/104")
            .body(full_body(b"tail".to_vec()))
            .unwrap()
    })
    .await;

    let unroutable_front = IpAddr::V4(Ipv4Addr::new(198, 51, 100, 10));
    let front_key = format!("ech:{unroutable_front}");
    let policy = Arc::new(ParfaitNetworkPolicy::new(
        PolicyConfig {
            bootstrap_no_sni_enabled: true,
            ..PolicyConfig::default()
        },
        Arc::new(StaticEchResolver {
            front: unroutable_front,
        }),
    ));
    policy.set_test_tls_loopback(Some(port), vec![cert_der]);
    policy.seed_fast_route("i.pximg.net", IpAddr::V4(Ipv4Addr::LOCALHOST));
    policy.update_discovery("initial", Vec::new(), std::collections::HashMap::new());
    // Mark ECH front as range-ignoring (`serves_ranges = false`) while leaving `origin` serving ranges.
    // Because `resume_offset = 100` sets `ImageRoutePin.resuming = true`, `select_image_route`
    // MUST pick `origin` first (reaching our loopback server immediately instead of dialing the unroutable front!).
    policy.note_image_route_ranges("initial", &front_key, false);

    let outcome = tokio::time::timeout(
        Duration::from_secs(2),
        policy.execute_continued_fetch_from(
            PolicyHttpRequest {
                purpose: PixivDestinationPurpose::Image,
                method: "GET".into(),
                url: "https://i.pximg.net/resuming-route".into(),
                headers: Vec::new(),
                body: Vec::new(),
                background: false,
                pin: None,
                track: None,
            },
            100,
            ContinuedFetchConfig::default(),
            None,
            None,
        ),
    )
    .await
    .expect("resuming fetch must pick range-serving origin immediately")
    .expect("resumed 206 ok");
    match outcome {
        PolicyContinuedOutcome::Continued {
            mut stream, route, ..
        } => {
            assert_eq!(route.image_candidate().as_deref(), Some("origin"));
            assert_eq!(
                stream.next_chunk().await.unwrap().as_deref(),
                Some(b"tail".as_slice())
            );
            assert_eq!(stream.next_chunk().await.unwrap(), None);
        }
        PolicyContinuedOutcome::Plain(_) => panic!("expected Continued"),
    }

    // 2. Verify `idle_timeout_override` triggers per-chunk timeout on Plain stream well below default 15s.
    let stall_outcome = policy
        .execute_continued_fetch_from(
            PolicyHttpRequest {
                purpose: PixivDestinationPurpose::Image,
                method: "GET".into(),
                url: "https://i.pximg.net/idle-stall".into(),
                headers: Vec::new(),
                body: Vec::new(),
                background: false,
                pin: Some(parfait_net::policy::ImageRoutePin {
                    resuming: false,
                    away: None,
                    route: Some("origin".to_owned()),
                }),
                track: None,
            },
            0,
            ContinuedFetchConfig::default(),
            Some(Duration::from_millis(80)),
            None,
        )
        .await
        .expect("plain 200 opens");
    match stall_outcome {
        PolicyContinuedOutcome::Plain(mut plain) => {
            assert_eq!(
                plain.stream.next_chunk().await.unwrap().as_deref(),
                Some(b"head".as_slice())
            );
            let err = tokio::time::timeout(Duration::from_secs(2), plain.stream.next_chunk())
                .await
                .expect("idle timeout must fire promptly")
                .unwrap_err();
            assert!(
                matches!(err, TransportError::Timeout(_)),
                "expected Timeout from idle_timeout_override, got {err:?}"
            );
        }
        PolicyContinuedOutcome::Continued { .. } => panic!("expected Plain 200"),
    }

    policy.dispose();
    server.abort();
}
