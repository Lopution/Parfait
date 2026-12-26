//! End-to-end integration tests for [`parfait_net::image_pipeline::ParfaitImagePipeline`]
//! over real loopback HTTP/TLS `hyper` servers and a shared `Arc<ParfaitNetworkPolicy>`
//! (zero live network calls, `NET-14`).

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::net::{IpAddr, Ipv4Addr};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use bytes::Bytes;
use futures_util::stream;
use http::{Response, StatusCode};
use http_body_util::{BodyExt, Full, StreamBody};
use hyper::body::Frame;
use hyper::service::service_fn;
use hyper_util::rt::{TokioExecutor, TokioIo};
use hyper_util::server::conn::auto::Builder as ServerBuilder;
use parfait_core::net::destination::{NetworkFailureKind, NetworkMode, PixivDestinationPurpose};
use parfait_core::net::dns::{decode_response, DNS_TYPE_A, DNS_TYPE_HTTPS};
use parfait_core::net::identity::DOWNLOAD_REFERER;
use parfait_core::net::scores::ImageRouteSample;
use parfait_net::client::{
    ParfaitClientConfig, ParfaitTransportClient, StreamingResponse, TransportRequest,
};
use parfait_net::image_pipeline::{
    is_original_url, BoxFuture, DiskImageCache, FetchImageRequest, FrontDiscoveryBackend,
    FrontDiscoveryRules, FrontProbeError, FrontProbeHttpResponse, HedgeConfig, HedgeWinner,
    ImageAttemptRequest, ImageAttemptResponse, ImageBodyStream, ImageMirrorSpec,
    ImagePipelineConfig, ImagePipelineError, ImagePipelineSideEffect, ImagePipelineTransport,
    ImageProgressThrottle, ImageRouteDiscovery, OpenedOriginalStream, OriginRefreshBackend,
    ParfaitImagePipeline, ProvenOrigins, SeededFrontRng,
};
use parfait_net::policy::continued_fetch::OpenRangeFuture;
use parfait_net::policy::{
    AsyncChunkStream, ContinuationOpener, ContinuedFetchConfig, ContinuedFetchError,
    ContinuedFetchStream, OpenedRangeResponse, ParfaitNetworkPolicy, PolicyConfig, PolicyError,
};
use parfait_net::resolver::{
    system_clock, DohResolver, DohResolverConfig, NetworkRevision, ParfaitDohTransport,
    SecureResolver,
};
use parfait_net::CancellationToken;
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use tokio::net::TcpListener;
use tokio::sync::{mpsc, Notify};
use tokio_rustls::TlsAcceptor;

// ---------------------------------------------------------------------------
// Temp directory & fixture helpers
// ---------------------------------------------------------------------------

struct TempDirGuard {
    path: PathBuf,
}

impl TempDirGuard {
    fn new(label: &str) -> Self {
        static COUNTER: AtomicU64 = AtomicU64::new(0);
        let id = COUNTER.fetch_add(1, Ordering::Relaxed);
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let path = std::env::temp_dir().join(format!(
            "parfait_img_orch_{label}_{}_{}_{}",
            std::process::id(),
            nanos,
            id
        ));
        std::fs::create_dir_all(&path).expect("create temp cache dir");
        Self { path }
    }

    fn path(&self) -> &Path {
        &self.path
    }
}

impl Drop for TempDirGuard {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

fn pattern_bytes(len: usize) -> Vec<u8> {
    (0..len).map(|i| ((i * 31 + 17) & 0xff) as u8).collect()
}

fn count_tmp_files(dir: &Path) -> usize {
    std::fs::read_dir(dir)
        .unwrap()
        .flatten()
        .filter(|e| e.file_name().to_string_lossy().contains(".tmp"))
        .count()
}

fn make_noop_policy(mode: NetworkMode, identity: &str) -> Arc<ParfaitNetworkPolicy> {
    let resolver: Arc<dyn SecureResolver> =
        Arc::new(DohResolver::new(DohResolverConfig::default()).expect("default doh resolver"));
    let cfg = PolicyConfig {
        mode,
        revision: NetworkRevision::new(0, identity),
        ech_front_host: "cloudflare-ech.com".to_owned(),
        bootstrap_no_sni_enabled: false,
        local_network_blocked_hosts: BTreeSet::new(),
        ..PolicyConfig::default()
    };
    Arc::new(ParfaitNetworkPolicy::new(cfg, resolver))
}

// ---------------------------------------------------------------------------
// Real loopback TLS hyper server helpers
// ---------------------------------------------------------------------------

struct TlsCertBundle {
    cert_der: Vec<u8>,
    acceptor: TlsAcceptor,
}

fn generate_tls_bundle(san_hosts: &[&str]) -> TlsCertBundle {
    let certified = rcgen::generate_simple_self_signed(
        san_hosts
            .iter()
            .map(|s| (*s).to_owned())
            .collect::<Vec<_>>(),
    )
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
    server_cfg.alpn_protocols = vec![b"http/1.1".to_vec()];
    TlsCertBundle {
        cert_der,
        acceptor: TlsAcceptor::from(Arc::new(server_cfg)),
    }
}

type BoxBody = http_body_util::combinators::BoxBody<Bytes, std::io::Error>;

fn full_body(bytes: impl Into<Bytes>) -> BoxBody {
    Full::new(bytes.into())
        .map_err(|never| match never {})
        .boxed()
}

fn streaming_body(rx: mpsc::Receiver<Result<Frame<Bytes>, std::io::Error>>) -> BoxBody {
    let s = stream::unfold(rx, |mut rx| async move {
        let item = rx.recv().await?;
        Some((item, rx))
    });
    BodyExt::boxed(StreamBody::new(s))
}

async fn spawn_tls_server<F, Fut>(san_hosts: &[&str], handler: F) -> (u16, Vec<u8>)
where
    F: Fn(hyper::Request<hyper::body::Incoming>) -> Fut + Send + Sync + 'static,
    Fut: std::future::Future<Output = Response<BoxBody>> + Send + 'static,
{
    let bundle = generate_tls_bundle(san_hosts);
    let cert_der = bundle.cert_der;
    let acceptor = bundle.acceptor;
    let handler = Arc::new(handler);

    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
    let port = listener.local_addr().unwrap().port();

    tokio::spawn(async move {
        while let Ok((tcp, _)) = listener.accept().await {
            let acceptor = acceptor.clone();
            let handler = Arc::clone(&handler);
            tokio::spawn(async move {
                let Ok(tls) = acceptor.accept(tcp).await else {
                    return;
                };
                let service = service_fn(move |req: hyper::Request<hyper::body::Incoming>| {
                    let handler = Arc::clone(&handler);
                    async move { Ok::<_, hyper::Error>(handler(req).await) }
                });
                let _ = ServerBuilder::new(TokioExecutor::new())
                    .serve_connection(TokioIo::new(tls), service)
                    .await;
            });
        }
    });

    (port, cert_der)
}

fn rewrite_url_with_port(url: &str, port: u16) -> String {
    let (scheme, rest) = url.split_once("://").expect("scheme");
    let (authority, tail) = match rest.find(['/', '?', '#']) {
        Some(idx) => (&rest[..idx], &rest[idx..]),
        None => (rest, ""),
    };
    let host = authority.split(':').next().unwrap();
    format!("{scheme}://{host}:{port}{tail}")
}

/// Real TLS loopback transport backed by [`ParfaitTransportClient::new_with_extra_roots`]
/// and real [`ContinuedFetchStream`] for `/img-original/` range resumption.
struct LoopbackTlsTransport {
    client: Arc<ParfaitTransportClient>,
    mirror: Arc<RwLock<ImageMirrorSpec>>,
    port: u16,
    referer: String,
    continued_config: ContinuedFetchConfig,
    /// Optional secondary server for hedge attempts (`!track.avoid().is_empty()`).
    hedge_route: Option<(u16, String)>,
    primary_route_label: Option<String>,
}

impl LoopbackTlsTransport {
    fn new(
        san_hosts: &[&str],
        port: u16,
        extra_roots: &[Vec<u8>],
        mirror: Arc<RwLock<ImageMirrorSpec>>,
    ) -> Self {
        let mut dns_overrides = HashMap::new();
        for host in san_hosts {
            dns_overrides.insert((*host).to_owned(), vec![IpAddr::V4(Ipv4Addr::LOCALHOST)]);
        }
        let cfg = ParfaitClientConfig {
            dns_overrides,
            connect_timeout: Some(Duration::from_secs(5)),
            timeout: None,
            ..ParfaitClientConfig::default()
        };
        let client =
            Arc::new(ParfaitTransportClient::new_with_extra_roots(cfg, extra_roots).unwrap());
        Self {
            client,
            mirror,
            port,
            referer: DOWNLOAD_REFERER.to_owned(),
            continued_config: ContinuedFetchConfig::default(),
            hedge_route: None,
            primary_route_label: None,
        }
    }

    fn with_hedge_server(
        mut self,
        primary_label: impl Into<String>,
        hedge_port: u16,
        hedge_label: impl Into<String>,
    ) -> Self {
        self.primary_route_label = Some(primary_label.into());
        self.hedge_route = Some((hedge_port, hedge_label.into()));
        self
    }

    fn with_continued_config(mut self, cfg: ContinuedFetchConfig) -> Self {
        self.continued_config = cfg;
        self
    }

    fn target_url(&self, canonical_url: &str, port: u16) -> String {
        let rewritten = self.mirror.read().unwrap().rewrite_url(canonical_url);
        rewrite_url_with_port(&rewritten, port)
    }
}

struct TransportChunkAdapter {
    stream: StreamingResponse,
}

#[allow(clippy::manual_async_fn)]
impl AsyncChunkStream for TransportChunkAdapter {
    fn next_chunk(
        &mut self,
    ) -> std::pin::Pin<
        Box<
            dyn std::future::Future<
                    Output = Result<Option<bytes::Bytes>, parfait_net::TransportError>,
                > + Send
                + '_,
        >,
    > {
        Box::pin(async move { self.stream.next_chunk().await })
    }
}

struct LoopbackRangeOpener {
    client: Arc<ParfaitTransportClient>,
    wire_url: String,
    referer: String,
}

impl ContinuationOpener<TransportChunkAdapter> for LoopbackRangeOpener {
    fn open(
        &self,
        start_byte: u64,
        if_range: Option<String>,
        _elsewhere: bool,
        cancel: CancellationToken,
    ) -> OpenRangeFuture<'_, TransportChunkAdapter> {
        Box::pin(async move {
            let mut headers = vec![
                ("referer".to_owned(), self.referer.clone()),
                ("range".to_owned(), format!("bytes={start_byte}-")),
            ];
            if let Some(ir) = if_range {
                headers.push(("if-range".to_owned(), ir));
            }
            let abort_token = cancel.child_token();
            let next = self
                .client
                .request_stream(
                    TransportRequest {
                        method: "GET".to_owned(),
                        url: self.wire_url.clone(),
                        headers,
                        body: Vec::new(),
                    },
                    Some(abort_token.clone()),
                )
                .await
                .map_err(|e| {
                    ContinuedFetchError::Transport(NetworkFailureKind::Unknown, e.to_string())
                })?;
            let next_status = next.head.status_code;
            let next_cr = next
                .head
                .headers
                .iter()
                .find(|(k, _)| k.eq_ignore_ascii_case("content-range"))
                .map(|(_, v)| v.clone());
            let next_etag = next
                .head
                .headers
                .iter()
                .find(|(k, _)| k.eq_ignore_ascii_case("etag"))
                .map(|(_, v)| v.clone());
            Ok(OpenedRangeResponse {
                status_code: next_status,
                content_range: next_cr,
                etag: next_etag,
                stream: TransportChunkAdapter { stream: next },
                abort_token,
            })
        })
    }
}

impl ImagePipelineTransport for LoopbackTlsTransport {
    fn send_attempt(
        &self,
        request: ImageAttemptRequest,
    ) -> BoxFuture<'_, Result<ImageAttemptResponse<ImagePipelineError>, ImagePipelineError>> {
        Box::pin(async move {
            let (port, route_label) = if !request.track.avoid().is_empty() {
                if let Some((hedge_port, ref hedge_label)) = self.hedge_route {
                    (hedge_port, Some(hedge_label.clone()))
                } else {
                    (self.port, self.primary_route_label.clone())
                }
            } else {
                (self.port, self.primary_route_label.clone())
            };

            if let Some(ref label) = route_label {
                request.track.record_sent(label.clone());
            }

            let wire_url = self.target_url(&request.url, port);
            let stream = self
                .client
                .request_stream(
                    TransportRequest {
                        method: "GET".to_owned(),
                        url: wire_url,
                        headers: vec![("referer".to_owned(), self.referer.clone())],
                        body: Vec::new(),
                    },
                    Some(request.cancel.clone()),
                )
                .await
                .map_err(|e| ImagePipelineError::Transport(e.to_string()))?;

            let status_code = stream.head.status_code;
            let content_length = stream
                .head
                .headers
                .iter()
                .find(|(k, _)| k.eq_ignore_ascii_case("content-length"))
                .and_then(|(_, v)| v.trim().parse::<u64>().ok());

            let body: ImageBodyStream<ImagePipelineError> =
                Box::pin(stream::unfold(stream, |mut s| async move {
                    match s.next_chunk().await {
                        Ok(Some(chunk)) => Some((Ok(Bytes::from(chunk)), s)),
                        Ok(None) => None,
                        Err(err) => Some((Err(ImagePipelineError::Transport(err.to_string())), s)),
                    }
                }));

            Ok(ImageAttemptResponse {
                status_code,
                content_length,
                route: route_label,
                body,
            })
        })
    }

    fn open_original(
        &self,
        canonical_url: String,
        _background: bool,
        cancel: CancellationToken,
    ) -> BoxFuture<'_, Result<OpenedOriginalStream, ImagePipelineError>> {
        Box::pin(async move {
            let wire_url = self.target_url(&canonical_url, self.port);
            let first = self
                .client
                .request_stream(
                    TransportRequest {
                        method: "GET".to_owned(),
                        url: wire_url.clone(),
                        headers: vec![
                            ("referer".to_owned(), self.referer.clone()),
                            ("range".to_owned(), "bytes=0-".to_owned()),
                        ],
                        body: Vec::new(),
                    },
                    Some(cancel.clone()),
                )
                .await
                .map_err(|e| ImagePipelineError::Transport(e.to_string()))?;

            let status_code = first.head.status_code;
            let content_range = first
                .head
                .headers
                .iter()
                .find(|(k, _)| k.eq_ignore_ascii_case("content-range"))
                .map(|(_, v)| v.clone());
            let etag = first
                .head
                .headers
                .iter()
                .find(|(k, _)| k.eq_ignore_ascii_case("etag"))
                .map(|(_, v)| v.clone());

            if status_code == 206 {
                let parsed = content_range
                    .as_deref()
                    .and_then(parfait_core::net::range::parse_content_range);
                if let Some(range) = parsed {
                    if range.start == 0 {
                        if let Some(total) = range.total {
                            let first_resp = OpenedRangeResponse {
                                status_code: 206,
                                content_range,
                                etag,
                                stream: TransportChunkAdapter { stream: first },
                                abort_token: cancel.child_token(),
                            };
                            let opener = LoopbackRangeOpener {
                                client: Arc::clone(&self.client),
                                wire_url,
                                referer: self.referer.clone(),
                            };

                            let cf = ContinuedFetchStream::new(
                                first_resp,
                                opener,
                                self.continued_config,
                                cancel,
                            )
                            .map_err(|e| ImagePipelineError::Transport(e.to_string()))?;

                            let body: ImageBodyStream<ImagePipelineError> =
                                Box::pin(stream::unfold(cf, |mut s| async move {
                                    match s.next_chunk().await {
                                        Ok(Some(chunk)) => Some((Ok(Bytes::from(chunk)), s)),
                                        Ok(None) => None,
                                        Err(ContinuedFetchError::Cancelled) => {
                                            Some((Err(ImagePipelineError::Dropped), s))
                                        }
                                        Err(err) => Some((
                                            Err(ImagePipelineError::Transport(err.to_string())),
                                            s,
                                        )),
                                    }
                                }));
                            return Ok(OpenedOriginalStream {
                                status_code: 200,
                                total_bytes: Some(total),
                                route: Some("loopback-range".to_owned()),
                                body,
                            });
                        }
                    }
                }
            }

            let content_length = first
                .head
                .headers
                .iter()
                .find(|(k, _)| k.eq_ignore_ascii_case("content-length"))
                .and_then(|(_, v)| v.trim().parse::<u64>().ok());
            let body: ImageBodyStream<ImagePipelineError> =
                Box::pin(stream::unfold(first, |mut s| async move {
                    match s.next_chunk().await {
                        Ok(Some(chunk)) => Some((Ok(Bytes::from(chunk)), s)),
                        Ok(None) => None,
                        Err(err) => Some((Err(ImagePipelineError::Transport(err.to_string())), s)),
                    }
                }));
            Ok(OpenedOriginalStream {
                status_code,
                total_bytes: content_length,
                route: Some("loopback-plain".to_owned()),
                body,
            })
        })
    }
}

struct NoopFrontBackend {
    identity: String,
}

impl FrontDiscoveryBackend for NoopFrontBackend {
    fn current_network_identity(&self) -> String {
        self.identity.clone()
    }

    fn image_route_discovery(&self) -> ImageRouteDiscovery {
        ImageRouteDiscovery::initial()
    }

    fn current_image_route_scores(
        &self,
    ) -> BTreeMap<String, parfait_core::net::scores::ImageRouteScore> {
        BTreeMap::new()
    }

    fn update_image_route_discovery(&self, _id: &str, _discovery: ImageRouteDiscovery) {}

    fn image_fronts_named(&self) -> BoxFuture<'_, Option<Vec<IpAddr>>> {
        Box::pin(async { None })
    }

    fn probe_get(
        &self,
        _front: IpAddr,
        _url: String,
        _max_bytes: usize,
        _cancel: CancellationToken,
    ) -> BoxFuture<'_, Result<FrontProbeHttpResponse, FrontProbeError>> {
        Box::pin(async { Err(FrontProbeError::NoImageFront) })
    }
}

struct NoopOriginBackend;

impl OriginRefreshBackend for NoopOriginBackend {
    fn bootstrap_no_sni_enabled(&self) -> bool {
        false
    }

    fn proven_origins(&self) -> BoxFuture<'_, Option<ProvenOrigins>> {
        Box::pin(async { None })
    }

    fn remember_proven_origins(&self, _origins: ProvenOrigins) {}

    fn resolve_image_origins(&self) -> BoxFuture<'_, Result<Option<Vec<IpAddr>>, String>> {
        Box::pin(async { Ok(None) })
    }

    fn probe_origin_image(
        &self,
        _origin_ip: IpAddr,
        _url: String,
        _cancel: CancellationToken,
    ) -> BoxFuture<'_, bool> {
        Box::pin(async { false })
    }
}

// ---------------------------------------------------------------------------
// 1-3. Pure unit checks (mirror, progress throttle, original URL detection)
// ---------------------------------------------------------------------------

#[test]
fn image_mirror_spec_rewrites_presets_custom_prefixes_and_rejects_unsafe() {
    assert_eq!(ImageMirrorSpec::from_source(""), ImageMirrorSpec::Direct);
    assert_eq!(
        ImageMirrorSpec::from_source("i.pximg.net"),
        ImageMirrorSpec::Direct
    );
    assert_eq!(
        ImageMirrorSpec::from_source("auto"),
        ImageMirrorSpec::Direct
    );
    assert!(ImageMirrorSpec::Direct.extra_hosts().is_empty());

    let re = ImageMirrorSpec::from_source("i.pixiv.re");
    assert_eq!(
        re.rewrite_url("https://i.pximg.net/img-master/img/a_p0.jpg?x=1#f"),
        "https://i.pixiv.re/img-master/img/a_p0.jpg?x=1#f"
    );
    assert_eq!(
        re.rewrite_url("https://s.pximg.net/common/images/b.png"),
        "https://s.pixiv.re/common/images/b.png"
    );
    assert_eq!(
        re.rewrite_url("https://app-api.pixiv.net/v1/illust/detail"),
        "https://app-api.pixiv.net/v1/illust/detail"
    );
    let hosts = re.extra_hosts();
    assert!(hosts.contains("i.pixiv.re") && hosts.contains("s.pixiv.re"));

    let custom = ImageMirrorSpec::from_source("https://cdn.example.com/pixiv/");
    assert_eq!(
        custom.rewrite_url("https://i.pximg.net/img-master/img/a.jpg?v=2"),
        "https://cdn.example.com/pixiv/img-master/img/a.jpg?v=2"
    );
    assert!(custom.extra_hosts().contains("cdn.example.com"));

    let bare_custom = ImageMirrorSpec::from_source("mirror.example.org");
    assert_eq!(
        bare_custom.rewrite_url("https://i.pximg.net/a.png"),
        "https://mirror.example.org/a.png"
    );

    // Unsafe custom inputs degrade safely to Direct.
    let bad_port_url = format!("https://mirror.example.org:{}", 8443);
    for bad in [
        "http://mirror.example.org",
        "https://127.0.0.1",
        bad_port_url.as_str(),
        "https://mirror.example.org?q=1",
        "https://user@mirror.example.org",
        "https://mirror..example.org",
    ] {
        assert_eq!(
            ImageMirrorSpec::from_source(bad),
            ImageMirrorSpec::Direct,
            "expected Direct for {bad}"
        );
    }
}

#[test]
fn image_progress_throttle_matches_tenth_and_interval_rules() {
    let mut now = 1_700_000_000_000i64;
    let mut throttle = ImageProgressThrottle::default();

    // First bytes report immediately even short of a tenth.
    assert!(throttle.should_report(1, Some(1000), now));

    // Same tenth is suppressed even after long wait.
    now += 500;
    assert!(!throttle.should_report(99, Some(1000), now));
    // Reaching next tenth after >= 100ms reports.
    assert!(throttle.should_report(100, Some(1000), now));
    // Next tenth too soon (< 100ms) is suppressed.
    now += 50;
    assert!(!throttle.should_report(250, Some(1000), now));
    now += 50;
    assert!(throttle.should_report(260, Some(1000), now));

    // Jump over several tenths reports once; final 100% reports on step 10.
    let mut jump = ImageProgressThrottle::default();
    let mut t = 1_700_000_000_000i64;
    assert!(jump.should_report(10, Some(1000), t));
    t += 100;
    assert!(jump.should_report(900, Some(1000), t));
    t += 100;
    assert!(!jump.should_report(990, Some(1000), t));
    assert!(jump.should_report(1000, Some(1000), t));

    // Unknown total reports only the first bytes.
    let mut unknown = ImageProgressThrottle::default();
    assert!(unknown.should_report(10, None, t));
    assert!(!unknown.should_report(1 << 20, None, t + 1000));
}

#[test]
fn is_original_url_detects_only_img_original_paths() {
    assert!(is_original_url(
        "https://i.pximg.net/img-original/img/2026/01/01/1234_p0.png"
    ));
    assert!(is_original_url(
        "https://i.pximg.net/img-original/img/1234_p0.jpg?foo=1#bar"
    ));
    assert!(!is_original_url(
        "https://i.pximg.net/img-master/img/2026/01/01/1234_p0_master1200.jpg"
    ));
    assert!(!is_original_url(
        "https://i.pximg.net/img-master/img/1234.jpg?ref=/img-original/"
    ));
}

// ---------------------------------------------------------------------------
// 4. Loopback TLS cache hit/miss, Referer, disk-hit bypass, evict & clear
// ---------------------------------------------------------------------------

#[tokio::test]
async fn loopback_tls_fetch_streams_to_disk_sends_referer_and_serves_disk_hit_while_lanes_full() {
    let dir = TempDirGuard::new("cache_hit");
    let payload = pattern_bytes(2048);
    let payload_for_srv = payload.clone();
    let hits: Arc<Mutex<HashMap<String, usize>>> = Arc::new(Mutex::new(HashMap::new()));
    let referers: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let release_holds = Arc::new(Notify::new());
    let held_count = Arc::new(AtomicUsize::new(0));
    let two_held = Arc::new(Notify::new());

    let hits_srv = Arc::clone(&hits);
    let referers_srv = Arc::clone(&referers);
    let release_srv = Arc::clone(&release_holds);
    let held_srv = Arc::clone(&held_count);
    let two_held_srv = Arc::clone(&two_held);

    let (port, cert_der) = spawn_tls_server(&["i.pximg.net"], move |req| {
        let path = req.uri().path().to_owned();
        let referer = req
            .headers()
            .get("referer")
            .and_then(|v| v.to_str().ok())
            .unwrap_or("")
            .to_owned();
        let hits = Arc::clone(&hits_srv);
        let referers = Arc::clone(&referers_srv);
        let release = Arc::clone(&release_srv);
        let held = Arc::clone(&held_srv);
        let two_held = Arc::clone(&two_held_srv);
        let body = payload_for_srv.clone();
        async move {
            *hits.lock().unwrap().entry(path.clone()).or_insert(0) += 1;
            referers.lock().unwrap().push(referer);
            if path.starts_with("/hold/") {
                if held.fetch_add(1, Ordering::AcqRel) + 1 >= 2 {
                    two_held.notify_waiters();
                }
                release.notified().await;
            }
            Response::builder()
                .status(StatusCode::OK)
                .header("content-length", body.len().to_string())
                .body(full_body(body))
                .unwrap()
        }
    })
    .await;

    let policy = make_noop_policy(NetworkMode::DirectOnly, "home");
    let mirror = Arc::new(RwLock::new(ImageMirrorSpec::Direct));
    let transport = Arc::new(LoopbackTlsTransport::new(
        &["i.pximg.net"],
        port,
        &[cert_der],
        Arc::clone(&mirror),
    ));
    let mut cfg = ImagePipelineConfig::new(dir.path());
    cfg.foreground_slots = 2;
    cfg.deferred_cache_scan = false;

    let pipeline = ParfaitImagePipeline::with_backends(
        policy,
        cfg,
        mirror,
        transport,
        Arc::new(NoopFrontBackend {
            identity: "home".to_owned(),
        }),
        Arc::new(NoopOriginBackend),
    )
    .unwrap();

    let url = "https://i.pximg.net/img-master/img/one.png";
    let first = pipeline
        .fetch(FetchImageRequest::foreground(url))
        .await
        .unwrap();
    assert!(!first.from_cache);
    assert_eq!(first.bytes, payload.len() as u64);
    assert_eq!(std::fs::read(&first.path).unwrap(), payload);
    assert_eq!(referers.lock().unwrap().as_slice(), &[DOWNLOAD_REFERER]);
    assert_eq!(
        pipeline.peek_cached(url).await,
        Some((first.path.clone(), payload.len() as u64))
    );
    assert_eq!(pipeline.cache_stats().entry_count, 1);

    // Saturate all 2 foreground lanes with held-open requests.
    let p1 = pipeline.clone();
    let h1 = tokio::spawn(async move {
        p1.fetch(FetchImageRequest::foreground(
            "https://i.pximg.net/hold/a.png",
        ))
        .await
    });
    let p2 = pipeline.clone();
    let h2 = tokio::spawn(async move {
        p2.fetch(FetchImageRequest::foreground(
            "https://i.pximg.net/hold/b.png",
        ))
        .await
    });
    tokio::time::timeout(Duration::from_secs(3), two_held.notified())
        .await
        .expect("both foreground lanes active");

    // Disk hit MUST bypass the saturated foreground lanes and emit zero progress.
    let progress_calls = Arc::new(AtomicUsize::new(0));
    let progress_clone = Arc::clone(&progress_calls);
    let second = tokio::time::timeout(
        Duration::from_secs(2),
        pipeline.fetch(
            FetchImageRequest::foreground(url).with_progress(Arc::new(move |_, _| {
                progress_clone.fetch_add(1, Ordering::Relaxed);
            })),
        ),
    )
    .await
    .expect("disk hit must not queue behind busy lanes")
    .unwrap();
    assert!(second.from_cache);
    assert_eq!(second.path, first.path);
    assert_eq!(progress_calls.load(Ordering::Relaxed), 0);
    assert_eq!(
        hits.lock().unwrap().get("/img-master/img/one.png"),
        Some(&1)
    );

    release_holds.notify_waiters();
    h1.await.unwrap().unwrap();
    h2.await.unwrap().unwrap();
    assert_eq!(pipeline.cache_stats().entry_count, 3);

    // Evict one entry -> miss, then re-fetches from server.
    pipeline.evict_url(url).await;
    assert!(pipeline.peek_cached(url).await.is_none());
    let refetched = pipeline
        .fetch(FetchImageRequest::foreground(url))
        .await
        .unwrap();
    assert!(!refetched.from_cache);
    assert_eq!(
        hits.lock().unwrap().get("/img-master/img/one.png"),
        Some(&2)
    );

    // Clear removes all committed entries.
    pipeline.clear_cache().await.unwrap();
    assert_eq!(pipeline.cache_stats().entry_count, 0);
    assert_eq!(pipeline.cache_stats().total_bytes, 0);
    assert!(pipeline.peek_cached(url).await.is_none());
    assert_eq!(count_tmp_files(dir.path()), 0);
}

// ---------------------------------------------------------------------------
// 5. Coalescing, ref-counted cancel, and foreground promotion
// ---------------------------------------------------------------------------

#[tokio::test]
async fn loopback_tls_coalescing_refcounted_cancel_and_foreground_promotion() {
    let dir = TempDirGuard::new("coalesce_promote");
    let body = pattern_bytes(1024);
    let body_srv = body.clone();
    let hits: Arc<Mutex<HashMap<String, usize>>> = Arc::new(Mutex::new(HashMap::new()));
    let hits_srv = Arc::clone(&hits);

    let bg_started = Arc::new(Notify::new());
    let bg_started_srv = Arc::clone(&bg_started);
    let release_bg = Arc::new(Notify::new());
    let release_bg_srv = Arc::clone(&release_bg);

    let coal_started = Arc::new(Notify::new());
    let coal_started_srv = Arc::clone(&coal_started);
    let release_coal = Arc::new(Notify::new());
    let release_coal_srv = Arc::clone(&release_coal);

    let (port, cert_der) = spawn_tls_server(&["i.pximg.net"], move |req| {
        let path = req.uri().path().to_owned();
        let hits = Arc::clone(&hits_srv);
        let bg_started = Arc::clone(&bg_started_srv);
        let release_bg = Arc::clone(&release_bg_srv);
        let coal_started = Arc::clone(&coal_started_srv);
        let release_coal = Arc::clone(&release_coal_srv);
        let data = body_srv.clone();
        async move {
            *hits.lock().unwrap().entry(path.clone()).or_insert(0) += 1;
            if path == "/img-master/bg0.png" {
                bg_started.notify_waiters();
                release_bg.notified().await;
            } else if path == "/img-master/coalesced.png" {
                coal_started.notify_waiters();
                release_coal.notified().await;
            }
            Response::builder()
                .status(StatusCode::OK)
                .header("content-length", data.len().to_string())
                .body(full_body(data))
                .unwrap()
        }
    })
    .await;

    let policy = make_noop_policy(NetworkMode::DirectOnly, "home");
    let mirror = Arc::new(RwLock::new(ImageMirrorSpec::Direct));
    let transport = Arc::new(LoopbackTlsTransport::new(
        &["i.pximg.net"],
        port,
        &[cert_der],
        Arc::clone(&mirror),
    ));
    let mut cfg = ImagePipelineConfig::new(dir.path());
    cfg.foreground_slots = 2;
    cfg.background_slots = 1;
    cfg.deferred_cache_scan = false;

    let pipeline = ParfaitImagePipeline::with_backends(
        policy,
        cfg,
        mirror,
        transport,
        Arc::new(NoopFrontBackend {
            identity: "home".to_owned(),
        }),
        Arc::new(NoopOriginBackend),
    )
    .unwrap();

    // Part A: Coalescing + ref-counted cancellation (cancelling A keeps B alive).
    let coal_url = "https://i.pximg.net/img-master/coalesced.png";
    let cancel_a = CancellationToken::new();
    let p_a = pipeline.clone();
    let c_a = cancel_a.clone();
    let task_a = tokio::spawn(async move {
        p_a.fetch(FetchImageRequest::foreground(coal_url).with_cancel(c_a))
            .await
    });
    tokio::time::timeout(Duration::from_secs(3), coal_started.notified())
        .await
        .expect("coalesced request in flight");

    let p_b = pipeline.clone();
    let task_b =
        tokio::spawn(async move { p_b.fetch(FetchImageRequest::foreground(coal_url)).await });
    tokio::task::yield_now().await;

    cancel_a.cancel();
    assert!(matches!(
        task_a.await.unwrap(),
        Err(ImagePipelineError::Dropped)
    ));

    release_coal.notify_waiters();
    let res_b = task_b.await.unwrap().unwrap();
    assert_eq!(res_b.bytes, body.len() as u64);
    assert_eq!(
        hits.lock().unwrap().get("/img-master/coalesced.png"),
        Some(&1)
    );

    // Part B: Foreground promotion moves a queued background URL into a free foreground slot.
    let p_bg0 = pipeline.clone();
    let bg0_task = tokio::spawn(async move {
        p_bg0
            .fetch(FetchImageRequest::background(
                "https://i.pximg.net/img-master/bg0.png",
            ))
            .await
    });
    tokio::time::timeout(Duration::from_secs(3), bg_started.notified())
        .await
        .expect("bg0 occupying the sole background slot");

    let bg2_url = "https://i.pximg.net/img-master/bg2.png";
    let p_bg1 = pipeline.clone();
    let bg1_task = tokio::spawn(async move {
        p_bg1
            .fetch(FetchImageRequest::background(
                "https://i.pximg.net/img-master/bg1.png",
            ))
            .await
    });
    let p_bg2 = pipeline.clone();
    let bg2_task =
        tokio::spawn(async move { p_bg2.fetch(FetchImageRequest::background(bg2_url)).await });

    // Wait until both bg1 and bg2 are queued behind bg0.
    tokio::time::timeout(Duration::from_secs(2), async {
        while pipeline.cache_stats().queued < 2 {
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
    })
    .await
    .expect("bg1 and bg2 queued");

    // Promote bg2 to foreground: it immediately acquires a free foreground slot and completes
    // while bg0 is still held open and bg1 remains queued.
    pipeline.promote_url(bg2_url);
    let bg2_res = tokio::time::timeout(Duration::from_secs(2), bg2_task)
        .await
        .expect("promoted bg2 finishes immediately")
        .unwrap()
        .unwrap();
    assert_eq!(bg2_res.bytes, body.len() as u64);
    assert!(!hits.lock().unwrap().contains_key("/img-master/bg1.png"));

    release_bg.notify_waiters();
    bg0_task.await.unwrap().unwrap();
    bg1_task.await.unwrap().unwrap();
}

// ---------------------------------------------------------------------------
// 6. Non-200 HTTP status & throttled progress tenths
// ---------------------------------------------------------------------------

#[tokio::test]
async fn loopback_tls_non_200_maps_to_http_status_and_reports_progress_tenths() {
    let dir = TempDirGuard::new("status_progress");
    const CHUNK: usize = 4096;
    const TOTAL: usize = CHUNK * 10;
    let payload = pattern_bytes(TOTAL);
    let payload_srv = payload.clone();

    let (port, cert_der) = spawn_tls_server(&["i.pximg.net"], move |req| {
        let path = req.uri().path().to_owned();
        let data = payload_srv.clone();
        async move {
            if path == "/img-master/forbidden.png" {
                return Response::builder()
                    .status(StatusCode::FORBIDDEN)
                    .body(full_body(Bytes::new()))
                    .unwrap();
            }
            let (tx, rx) = mpsc::channel(16);
            tokio::spawn(async move {
                for chunk in data.chunks(CHUNK) {
                    if tx
                        .send(Ok(Frame::data(Bytes::copy_from_slice(chunk))))
                        .await
                        .is_err()
                    {
                        break;
                    }
                    tokio::time::sleep(Duration::from_millis(2)).await;
                }
            });
            Response::builder()
                .status(StatusCode::OK)
                .header("content-length", TOTAL.to_string())
                .body(streaming_body(rx))
                .unwrap()
        }
    })
    .await;

    // Advance synthetic clock by 1s per read so every tenth passes the 100ms interval gate.
    let fake_now = Arc::new(AtomicU64::new(1_700_000_000_000));
    let clock_ref = Arc::clone(&fake_now);
    let policy = make_noop_policy(NetworkMode::DirectOnly, "home");
    let mirror = Arc::new(RwLock::new(ImageMirrorSpec::Direct));
    let transport = Arc::new(LoopbackTlsTransport::new(
        &["i.pximg.net"],
        port,
        &[cert_der],
        Arc::clone(&mirror),
    ));
    let mut cfg = ImagePipelineConfig::new(dir.path());
    cfg.deferred_cache_scan = false;
    cfg.clock = Some(Arc::new(move || {
        clock_ref.fetch_add(1_000, Ordering::Relaxed) as i64
    }));

    let pipeline = ParfaitImagePipeline::with_backends(
        policy,
        cfg,
        mirror,
        transport,
        Arc::new(NoopFrontBackend {
            identity: "home".to_owned(),
        }),
        Arc::new(NoopOriginBackend),
    )
    .unwrap();

    // Non-200 maps to HttpStatus without caching.
    let err = pipeline
        .fetch(FetchImageRequest::foreground(
            "https://i.pximg.net/img-master/forbidden.png",
        ))
        .await
        .unwrap_err();
    assert!(matches!(
        err,
        ImagePipelineError::HttpStatus { status_code: 403 }
    ));
    assert_eq!(pipeline.cache_stats().entry_count, 0);
    assert_eq!(count_tmp_files(dir.path()), 0);

    // Multi-chunk 200 reports monotonic progress tenths up to TOTAL.
    let reports = Arc::new(Mutex::new(Vec::<(u64, Option<u64>)>::new()));
    let reports_cb = Arc::clone(&reports);
    let ok = pipeline
        .fetch(
            FetchImageRequest::foreground("https://i.pximg.net/img-master/ten_chunks.png")
                .with_progress(Arc::new(move |received, total| {
                    reports_cb.lock().unwrap().push((received, total));
                })),
        )
        .await
        .unwrap();
    assert_eq!(ok.bytes, TOTAL as u64);
    assert_eq!(std::fs::read(&ok.path).unwrap(), payload);

    let recorded = reports.lock().unwrap().clone();
    assert!(!recorded.is_empty());
    assert!(recorded.iter().all(|(_, t)| *t == Some(TOTAL as u64)));
    assert_eq!(recorded.last().unwrap().0, TOTAL as u64);
    for pair in recorded.windows(2) {
        assert!(pair[0].0 < pair[1].0);
    }
}

// ---------------------------------------------------------------------------
// 7. Stall-hedging over two loopback TLS servers + primary .tmp cleanup
// ---------------------------------------------------------------------------

#[tokio::test]
async fn loopback_tls_stall_hedge_races_secondary_server_and_cleans_primary_tmp() {
    let dir = TempDirGuard::new("stall_hedge");
    let full_payload = pattern_bytes(8192);
    let partial_chunk = full_payload[..1024].to_vec();
    let hedge_payload = full_payload.clone();

    let primary_hits = Arc::new(AtomicUsize::new(0));
    let primary_hits_srv = Arc::clone(&primary_hits);
    let secondary_hits = Arc::new(AtomicUsize::new(0));
    let secondary_hits_srv = Arc::clone(&secondary_hits);

    // Primary sends headers + 1 KiB, then stalls forever.
    let (primary_port, primary_cert) = spawn_tls_server(&["i.pximg.net"], move |_req| {
        primary_hits_srv.fetch_add(1, Ordering::Relaxed);
        let first = partial_chunk.clone();
        let total = full_payload.len();
        async move {
            let (tx, rx) = mpsc::channel(4);
            tokio::spawn(async move {
                let _ = tx.send(Ok(Frame::data(Bytes::from(first)))).await;
                // Keep tx alive indefinitely to simulate a mid-body network stall.
                std::future::pending::<()>().await;
                drop(tx);
            });
            Response::builder()
                .status(StatusCode::OK)
                .header("content-length", total.to_string())
                .body(streaming_body(rx))
                .unwrap()
        }
    })
    .await;

    // Secondary responds promptly with the complete image.
    let hedge_payload_for_assert = hedge_payload.clone();
    let (secondary_port, secondary_cert) = spawn_tls_server(&["i.pximg.net"], move |_req| {
        secondary_hits_srv.fetch_add(1, Ordering::Relaxed);
        let data = hedge_payload.clone();
        async move {
            Response::builder()
                .status(StatusCode::OK)
                .header("content-length", data.len().to_string())
                .body(full_body(data))
                .unwrap()
        }
    })
    .await;

    let policy = make_noop_policy(NetworkMode::DirectOnly, "home");
    let mirror = Arc::new(RwLock::new(ImageMirrorSpec::Direct));
    let transport = Arc::new(
        LoopbackTlsTransport::new(
            &["i.pximg.net"],
            primary_port,
            &[primary_cert, secondary_cert],
            Arc::clone(&mirror),
        )
        .with_hedge_server("ech:104.18.10.118", secondary_port, "origin"),
    );

    let mut cfg = ImagePipelineConfig::new(dir.path());
    cfg.deferred_cache_scan = false;
    cfg.hedge_config = HedgeConfig {
        headers_timeout: Duration::from_millis(150),
        body_timeout: Duration::from_millis(120),
        max_hedge_bytes: 8 << 20,
    };

    let pipeline = ParfaitImagePipeline::with_backends(
        policy,
        cfg,
        mirror,
        transport,
        Arc::new(NoopFrontBackend {
            identity: "home".to_owned(),
        }),
        Arc::new(NoopOriginBackend),
    )
    .unwrap();

    let outcome = tokio::time::timeout(
        Duration::from_secs(5),
        pipeline.fetch(FetchImageRequest::foreground(
            "https://i.pximg.net/img-master/stalled.png",
        )),
    )
    .await
    .expect("hedge should resolve stalled primary promptly")
    .unwrap();

    assert!(!outcome.from_cache);
    assert_eq!(outcome.bytes, hedge_payload_for_assert.len() as u64);
    assert_eq!(
        std::fs::read(&outcome.path).unwrap(),
        hedge_payload_for_assert
    );
    assert_eq!(primary_hits.load(Ordering::Relaxed), 1);
    assert_eq!(secondary_hits.load(Ordering::Relaxed), 1);

    let diag = outcome.hedge.expect("hedge diagnostics present");
    assert_eq!(diag.winner, HedgeWinner::Hedge);
    assert!(diag.stalled);
    assert!(diag.hedge_launched);
    assert_eq!(diag.primary_routes, vec!["ech:104.18.10.118"]);
    assert_eq!(diag.hedge_routes, vec!["origin"]);
    assert_eq!(diag.winner_route.as_deref(), Some("origin"));
    assert_eq!(outcome.route.as_deref(), Some("origin"));

    // Allow primary's aborted cleanup task a brief moment, then confirm zero leftover .tmp files.
    tokio::time::timeout(Duration::from_secs(2), async {
        while count_tmp_files(dir.path()) > 0 {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .expect("primary .tmp file deleted after hedge won");
    assert_eq!(pipeline.cache_stats().hedges_in_use, 0);
}

// ---------------------------------------------------------------------------
// 8. `/img-original/` ContinuedFetch range resume + cancel abort
// ---------------------------------------------------------------------------

#[tokio::test]
async fn loopback_tls_original_continued_fetch_resumes_range_and_aborts_on_cancel() {
    let dir = TempDirGuard::new("original_range");
    let full = pattern_bytes(64 * 1024);
    let full_srv = full.clone();
    let seen_ranges = Arc::new(Mutex::new(Vec::<(Option<String>, Option<String>)>::new()));
    let seen_ranges_srv = Arc::clone(&seen_ranges);
    let cancel_started = Arc::new(Notify::new());
    let cancel_started_srv = Arc::clone(&cancel_started);

    let (port, cert_der) = spawn_tls_server(&["i.pximg.net"], move |req| {
        let path = req.uri().path().to_owned();
        let range = req
            .headers()
            .get("range")
            .and_then(|v| v.to_str().ok())
            .map(str::to_owned);
        let if_range = req
            .headers()
            .get("if-range")
            .and_then(|v| v.to_str().ok())
            .map(str::to_owned);
        let data = full_srv.clone();
        let seen = Arc::clone(&seen_ranges_srv);
        let cancel_started = Arc::clone(&cancel_started_srv);

        async move {
            if path == "/img-original/img/cancelled.png" {
                let (tx, rx) = mpsc::channel(4);
                let first = data[..4096].to_vec();
                tokio::spawn(async move {
                    let _ = tx.send(Ok(Frame::data(Bytes::from(first)))).await;
                    cancel_started.notify_waiters();
                    std::future::pending::<()>().await;
                    drop(tx);
                });
                return Response::builder()
                    .status(StatusCode::PARTIAL_CONTENT)
                    .header(
                        "content-range",
                        format!("bytes 0-{}/{}", data.len() - 1, data.len()),
                    )
                    .header("etag", "\"orig-cancel\"")
                    .body(streaming_body(rx))
                    .unwrap();
            }

            seen.lock().unwrap().push((range.clone(), if_range));
            let start: usize = range
                .as_deref()
                .and_then(|r| r.strip_prefix("bytes="))
                .and_then(|r| r.split('-').next())
                .and_then(|s| s.parse().ok())
                .unwrap_or(0);

            if start == 0 {
                // First leg sends 16 KiB, lets TLS flush it to the client, then breaks mid-stream.
                let (tx, rx) = mpsc::channel(4);
                let first_slice = data[..16 * 1024].to_vec();
                tokio::spawn(async move {
                    let _ = tx.send(Ok(Frame::data(Bytes::from(first_slice)))).await;
                    tokio::time::sleep(Duration::from_millis(30)).await;
                    let _ = tx
                        .send(Err(std::io::Error::new(
                            std::io::ErrorKind::ConnectionReset,
                            "simulated mid-stream drop",
                        )))
                        .await;
                });
                Response::builder()
                    .status(StatusCode::PARTIAL_CONTENT)
                    .header(
                        "content-range",
                        format!("bytes 0-{}/{}", data.len() - 1, data.len()),
                    )
                    .header("etag", "\"orig-v1\"")
                    .body(streaming_body(rx))
                    .unwrap()
            } else {
                // Continuation leg sends the exact tail bytes.
                let tail = data[start..].to_vec();
                Response::builder()
                    .status(StatusCode::PARTIAL_CONTENT)
                    .header(
                        "content-range",
                        format!("bytes {start}-{}/{}", data.len() - 1, data.len()),
                    )
                    .header("etag", "\"orig-v1\"")
                    .header("content-length", tail.len().to_string())
                    .body(full_body(tail))
                    .unwrap()
            }
        }
    })
    .await;

    let policy = make_noop_policy(NetworkMode::DirectOnly, "home");
    let mirror = Arc::new(RwLock::new(ImageMirrorSpec::Direct));
    let transport = Arc::new(
        LoopbackTlsTransport::new(&["i.pximg.net"], port, &[cert_der], Arc::clone(&mirror))
            .with_continued_config(ContinuedFetchConfig {
                stall_after: Duration::from_secs(2),
                headers_stall: Duration::from_secs(2),
                max_continuations: 4,
            }),
    );
    let mut cfg = ImagePipelineConfig::new(dir.path());
    cfg.deferred_cache_scan = false;

    let pipeline = ParfaitImagePipeline::with_backends(
        policy,
        cfg,
        mirror,
        transport,
        Arc::new(NoopFrontBackend {
            identity: "home".to_owned(),
        }),
        Arc::new(NoopOriginBackend),
    )
    .unwrap();

    // Part A: Mid-stream drop resumes transparently with Range + If-Range ETag.
    let res = pipeline
        .fetch(FetchImageRequest::foreground(
            "https://i.pximg.net/img-original/img/full.png",
        ))
        .await
        .unwrap();
    assert!(!res.from_cache);
    assert!(res.hedge.is_none());
    assert_eq!(res.bytes, full.len() as u64);
    assert_eq!(std::fs::read(&res.path).unwrap(), full);

    let ranges = seen_ranges.lock().unwrap().clone();
    assert_eq!(
        ranges,
        vec![
            (Some("bytes=0-".to_owned()), None),
            (
                Some("bytes=16384-".to_owned()),
                Some("\"orig-v1\"".to_owned())
            ),
        ]
    );

    // Part B: Cancelling an `/img-original/` aborts promptly and deletes its partial `.tmp`.
    let cancel = CancellationToken::new();
    let p_cancel = pipeline.clone();
    let c_clone = cancel.clone();
    let cancel_task = tokio::spawn(async move {
        p_cancel
            .fetch(
                FetchImageRequest::foreground("https://i.pximg.net/img-original/img/cancelled.png")
                    .with_cancel(c_clone),
            )
            .await
    });

    tokio::time::timeout(Duration::from_secs(3), cancel_started.notified())
        .await
        .expect("original transfer streaming");
    cancel.cancel();

    let err = tokio::time::timeout(Duration::from_secs(2), cancel_task)
        .await
        .expect("cancelled original aborts quickly")
        .unwrap()
        .unwrap_err();
    assert!(matches!(err, ImagePipelineError::Dropped));

    tokio::time::timeout(Duration::from_secs(2), async {
        while count_tmp_files(dir.path()) > 0 {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .expect("partial original .tmp deleted");
    assert!(pipeline
        .peek_cached("https://i.pximg.net/img-original/img/cancelled.png")
        .await
        .is_none());
}

// ---------------------------------------------------------------------------
// 9. Mirror rewriting keyed on canonical `i.pximg.net` URL
// ---------------------------------------------------------------------------

#[tokio::test]
async fn loopback_tls_mirror_rewriting_routes_wire_to_mirror_while_keying_canonical_url() {
    let dir = TempDirGuard::new("mirror_rewrite");
    let payload = pattern_bytes(512);
    let payload_srv = payload.clone();
    let seen_hosts: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let seen_hosts_srv = Arc::clone(&seen_hosts);

    let (port, cert_der) = spawn_tls_server(&["i.pximg.net", "i.pixiv.re"], move |req| {
        let host = req
            .headers()
            .get("host")
            .and_then(|v| v.to_str().ok())
            .unwrap_or("")
            .to_owned();
        let hosts = Arc::clone(&seen_hosts_srv);
        let data = payload_srv.clone();
        async move {
            hosts.lock().unwrap().push(host);
            Response::builder()
                .status(StatusCode::OK)
                .header("content-length", data.len().to_string())
                .body(full_body(data))
                .unwrap()
        }
    })
    .await;

    let policy = make_noop_policy(NetworkMode::DirectOnly, "home");
    let mirror = Arc::new(RwLock::new(ImageMirrorSpec::Direct));
    let transport = Arc::new(LoopbackTlsTransport::new(
        &["i.pximg.net", "i.pixiv.re"],
        port,
        &[cert_der],
        Arc::clone(&mirror),
    ));
    let mut cfg = ImagePipelineConfig::new(dir.path());
    cfg.deferred_cache_scan = false;

    let pipeline = ParfaitImagePipeline::with_backends(
        policy,
        cfg,
        mirror,
        transport,
        Arc::new(NoopFrontBackend {
            identity: "home".to_owned(),
        }),
        Arc::new(NoopOriginBackend),
    )
    .unwrap();

    pipeline.set_image_mirror(Some("i.pixiv.re"));
    let canonical = "https://i.pximg.net/img-master/img/mirrored.png";
    let fetched = pipeline
        .fetch(FetchImageRequest::foreground(canonical))
        .await
        .unwrap();
    assert!(!fetched.from_cache);
    assert_eq!(std::fs::read(&fetched.path).unwrap(), payload);

    // Wire request went to i.pixiv.re, NOT i.pximg.net.
    let hosts = seen_hosts.lock().unwrap().clone();
    assert_eq!(hosts.len(), 1);
    assert!(hosts[0].starts_with("i.pixiv.re"), "got host {}", hosts[0]);

    // Cache file is keyed on canonical `i.pximg.net` SHA-1 key.
    assert_eq!(
        fetched.path.file_name().unwrap().to_string_lossy(),
        DiskImageCache::key_for(canonical)
    );

    // Switching back to Direct still hits disk cache with zero additional wire requests.
    pipeline.set_image_mirror(None);
    let cached = pipeline
        .fetch(FetchImageRequest::foreground(canonical))
        .await
        .unwrap();
    assert!(cached.from_cache);
    assert_eq!(cached.path, fetched.path);
    assert_eq!(seen_hosts.lock().unwrap().len(), 1);
}

// ---------------------------------------------------------------------------
// 10. Network-change single internal retry (`IMG-08`)
// ---------------------------------------------------------------------------

struct FirstBreaksTransport {
    attempts: AtomicUsize,
    first_started: Notify,
    release_first: Notify,
    first_status: Option<u16>,
    payload: Vec<u8>,
}

impl ImagePipelineTransport for FirstBreaksTransport {
    fn send_attempt(
        &self,
        _request: ImageAttemptRequest,
    ) -> BoxFuture<'_, Result<ImageAttemptResponse<ImagePipelineError>, ImagePipelineError>> {
        Box::pin(async move {
            let n = self.attempts.fetch_add(1, Ordering::AcqRel) + 1;
            if n == 1 {
                self.first_started.notify_waiters();
                self.release_first.notified().await;
                if let Some(code) = self.first_status {
                    return Ok(ImageAttemptResponse {
                        status_code: code,
                        content_length: Some(0),
                        route: Some("origin".to_owned()),
                        body: Box::pin(stream::empty()),
                    });
                }
                return Err(ImagePipelineError::Transport(
                    "pool closed by network switch".to_owned(),
                ));
            }
            let bytes = Bytes::from(self.payload.clone());
            let len = bytes.len() as u64;
            Ok(ImageAttemptResponse {
                status_code: 200,
                content_length: Some(len),
                route: Some("origin".to_owned()),
                body: Box::pin(stream::once(async move { Ok(bytes) })),
            })
        })
    }

    fn open_original(
        &self,
        _canonical_url: String,
        _background: bool,
        _cancel: CancellationToken,
    ) -> BoxFuture<'_, Result<OpenedOriginalStream, ImagePipelineError>> {
        Box::pin(async { Err(ImagePipelineError::Transport("unused".to_owned())) })
    }
}

#[tokio::test]
async fn network_change_grants_one_internal_retry_and_same_network_fails_once() {
    for (label, switch_network, first_status, expect_ok, expected_attempts) in [
        ("retry_on_network_switch", true, None, true, 2usize),
        ("fail_once_on_same_network", false, None, false, 1usize),
        (
            "no_retry_on_http_status_even_if_switched",
            true,
            Some(404),
            false,
            1usize,
        ),
    ] {
        let dir = TempDirGuard::new(label);
        let policy = make_noop_policy(NetworkMode::DirectOnly, "home");
        let mirror = Arc::new(RwLock::new(ImageMirrorSpec::Direct));
        let transport = Arc::new(FirstBreaksTransport {
            attempts: AtomicUsize::new(0),
            first_started: Notify::new(),
            release_first: Notify::new(),
            first_status,
            payload: pattern_bytes(256),
        });
        let mut cfg = ImagePipelineConfig::new(dir.path());
        cfg.deferred_cache_scan = false;

        let pipeline = ParfaitImagePipeline::with_backends(
            policy,
            cfg,
            mirror,
            Arc::clone(&transport) as Arc<dyn ImagePipelineTransport>,
            Arc::new(NoopFrontBackend {
                identity: "home".to_owned(),
            }),
            Arc::new(NoopOriginBackend),
        )
        .unwrap();

        let p = pipeline.clone();
        let task = tokio::spawn(async move {
            p.fetch(FetchImageRequest::foreground(
                "https://i.pximg.net/img-master/switch.jpg",
            ))
            .await
        });

        tokio::time::timeout(Duration::from_secs(2), transport.first_started.notified())
            .await
            .expect("first attempt started");

        if switch_network {
            let rev = pipeline.on_network_changed("cafe", false);
            assert_eq!(rev.value, 1);
            assert_eq!(rev.network_identity, "cafe");
        }
        transport.release_first.notify_waiters();

        let res = task.await.unwrap();
        assert_eq!(res.is_ok(), expect_ok, "case {label}: {res:?}");
        assert_eq!(
            transport.attempts.load(Ordering::Acquire),
            expected_attempts,
            "case {label}"
        );
    }
}

// ---------------------------------------------------------------------------
// 11. Idle triggers FrontDiscovery (`NET-20`) & OriginRefresh (`NET-21`) + side effects
// ---------------------------------------------------------------------------

struct ScriptedFrontBackend {
    policy: Arc<ParfaitNetworkPolicy>,
    discovery: Mutex<ImageRouteDiscovery>,
}

impl FrontDiscoveryBackend for ScriptedFrontBackend {
    fn current_network_identity(&self) -> String {
        self.policy.revision().network_identity
    }

    fn image_route_discovery(&self) -> ImageRouteDiscovery {
        self.discovery.lock().unwrap().clone()
    }

    fn current_image_route_scores(
        &self,
    ) -> BTreeMap<String, parfait_core::net::scores::ImageRouteScore> {
        self.policy.current_image_route_scores(None)
    }

    fn update_image_route_discovery(&self, _id: &str, discovery: ImageRouteDiscovery) {
        *self.discovery.lock().unwrap() = discovery;
    }

    fn image_fronts_named(&self) -> BoxFuture<'_, Option<Vec<IpAddr>>> {
        Box::pin(async { Some(vec![IpAddr::V4(Ipv4Addr::new(104, 18, 10, 118))]) })
    }

    fn probe_get(
        &self,
        _front: IpAddr,
        url: String,
        _max_bytes: usize,
        _cancel: CancellationToken,
    ) -> BoxFuture<'_, Result<FrontProbeHttpResponse, FrontProbeError>> {
        Box::pin(async move {
            if url.contains("/cdn-cgi/trace") {
                Ok(FrontProbeHttpResponse {
                    status_code: 200,
                    body: b"fl=1\ncolo=NRT\n".to_vec(),
                    headers_elapsed: Duration::from_millis(20),
                    total_elapsed: Duration::from_millis(25),
                })
            } else {
                Ok(FrontProbeHttpResponse {
                    status_code: 200,
                    body: pattern_bytes(32 * 1024),
                    headers_elapsed: Duration::from_millis(30),
                    total_elapsed: Duration::from_millis(50),
                })
            }
        })
    }
}

struct ScriptedOriginBackend {
    origins: Vec<IpAddr>,
    saved: Mutex<Option<ProvenOrigins>>,
}

impl OriginRefreshBackend for ScriptedOriginBackend {
    fn bootstrap_no_sni_enabled(&self) -> bool {
        true
    }

    fn proven_origins(&self) -> BoxFuture<'_, Option<ProvenOrigins>> {
        let cur = self.saved.lock().unwrap().clone();
        Box::pin(async move { cur })
    }

    fn remember_proven_origins(&self, origins: ProvenOrigins) {
        *self.saved.lock().unwrap() = Some(origins);
    }

    fn resolve_image_origins(&self) -> BoxFuture<'_, Result<Option<Vec<IpAddr>>, String>> {
        let ips = self.origins.clone();
        Box::pin(async move { Ok(Some(ips)) })
    }

    fn probe_origin_image(
        &self,
        _origin_ip: IpAddr,
        _url: String,
        _cancel: CancellationToken,
    ) -> BoxFuture<'_, bool> {
        Box::pin(async { true })
    }
}

#[tokio::test]
async fn idle_triggers_front_discovery_and_origin_refresh_and_emits_side_effects() {
    let dir = TempDirGuard::new("idle_discovery");
    let policy = make_noop_policy(NetworkMode::Automatic, "home");
    let mirror = Arc::new(RwLock::new(ImageMirrorSpec::Direct));
    let front_backend = Arc::new(ScriptedFrontBackend {
        policy: Arc::clone(&policy),
        discovery: Mutex::new(ImageRouteDiscovery::initial()),
    });
    // Non-built-in public IP so OriginRefresh probes and proves it (`NET-21` skips built-ins).
    let proven_ip = IpAddr::V4(Ipv4Addr::new(210, 140, 139, 200));
    let origin_backend = Arc::new(ScriptedOriginBackend {
        origins: vec![proven_ip],
        saved: Mutex::new(None),
    });

    let mut cfg = ImagePipelineConfig::new(dir.path());
    cfg.deferred_cache_scan = false;
    cfg.bootstrap_no_sni_enabled = true;
    cfg.clock = Some(Arc::new(|| 1_700_000_000_000i64));
    cfg.discovery_rng = Some(Box::new(SeededFrontRng::new(42)));

    let transport = Arc::new(FirstBreaksTransport {
        attempts: AtomicUsize::new(0),
        first_started: Notify::new(),
        release_first: Notify::new(),
        first_status: None,
        payload: Vec::new(),
    });

    let pipeline = ParfaitImagePipeline::with_backends(
        Arc::clone(&policy),
        cfg,
        mirror,
        transport,
        front_backend,
        origin_backend,
    )
    .unwrap();

    // Seed RUN_AFTER_LOADS samples on the shared policy so FrontDiscovery starts a full run.
    let loads = FrontDiscoveryRules::RUN_AFTER_LOADS as i64;
    for i in 0..loads {
        policy.record_image_route_sample(
            "home",
            ImageRouteSample::load(
                "ech:104.18.10.118",
                50_000,
                200_000,
                16_384,
                1_700_000_000_000 + i,
            ),
            Some(1_700_000_000_000 + i),
        );
    }

    // Idle nudge flushes samples into FrontDiscovery & OriginRefresh and kicks off idle probes.
    pipeline.on_idle();
    tokio::time::timeout(Duration::from_secs(5), pipeline.front_discovery_settled())
        .await
        .expect("front discovery settled");
    tokio::time::timeout(Duration::from_secs(5), pipeline.origin_refresh_settled())
        .await
        .expect("origin refresh settled");

    let effects = pipeline.drain_side_effects();
    let sample_count = effects
        .iter()
        .filter(|e| matches!(e, ImagePipelineSideEffect::ImageSample { .. }))
        .count();
    assert_eq!(sample_count, loads as usize);

    assert!(
        effects.iter().any(|e| matches!(
            e,
            ImagePipelineSideEffect::RouteDiscoveryUpdated { network_identity, discovery }
            if network_identity == "home" && discovery.last_run_at_ms.is_some()
        )),
        "expected RouteDiscoveryUpdated in {effects:?}"
    );
    assert!(
        effects.iter().any(|e| matches!(
            e,
            ImagePipelineSideEffect::ProvenOriginsUpdated { origins }
            if origins.addresses == vec![proven_ip]
        )),
        "expected ProvenOriginsUpdated in {effects:?}"
    );

    // Second drain is empty.
    assert!(pipeline.drain_side_effects().is_empty());
}

// ---------------------------------------------------------------------------
// 12. Production `ParfaitImagePipeline::new` over shared `Arc<ParfaitNetworkPolicy>`
//     + RFC 8484 loopback DoH + allowlist + NET-19 rebind + dispose isolation
// ---------------------------------------------------------------------------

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

#[tokio::test]
async fn production_new_shares_policy_enforces_allowlist_rebinds_initial_and_dispose_preserves_policy(
) {
    let dir = TempDirGuard::new("prod_policy");
    let doh_host = "doh.image-pipeline.test";
    let doh_hits = Arc::new(AtomicUsize::new(0));
    let doh_hits_srv = Arc::clone(&doh_hits);

    let (doh_port, doh_cert) = spawn_tls_server(&[doh_host], move |req| {
        let hits = Arc::clone(&doh_hits_srv);
        async move {
            hits.fetch_add(1, Ordering::Relaxed);
            let body = req.into_body().collect().await.unwrap().to_bytes();
            let decoded = decode_response(&body).unwrap();
            let q = decoded.question.unwrap();
            let wire = if q.qtype == DNS_TYPE_HTTPS {
                build_https_packet(
                    decoded.id,
                    &q.name,
                    &[0x00, 0x04, 0xfe, 0x0d],
                    [104, 18, 10, 118],
                    120,
                )
            } else {
                build_a_packet(decoded.id, &q.name, [210, 140, 139, 133], 90)
            };
            Response::builder()
                .status(StatusCode::OK)
                .header("content-type", "application/dns-message")
                .body(full_body(wire))
                .unwrap()
        }
    })
    .await;

    let mut overrides = HashMap::new();
    overrides.insert(doh_host.to_owned(), vec![IpAddr::V4(Ipv4Addr::LOCALHOST)]);
    let doh_transport = Arc::new(
        ParfaitDohTransport::new_with_extra_roots(
            overrides.clone(),
            Duration::from_secs(5),
            &[doh_cert],
        )
        .unwrap(),
    );
    let endpoint = format!("https://{doh_host}:{doh_port}/dns-query");
    let resolver: Arc<dyn SecureResolver> = Arc::new(
        DohResolver::with_transport(
            DohResolverConfig {
                endpoint_urls: vec![endpoint.clone()],
                ech_endpoint_urls: vec![endpoint],
                host_overrides: overrides,
                ..DohResolverConfig::default()
            },
            doh_transport,
            system_clock(),
        )
        .unwrap(),
    );

    let mut blocked = BTreeSet::new();
    blocked.insert("i.pximg.net".to_owned());
    let policy = Arc::new(ParfaitNetworkPolicy::new(
        PolicyConfig {
            mode: NetworkMode::DirectOnly,
            revision: NetworkRevision::initial(),
            ech_front_host: "cloudflare-ech.com".to_owned(),
            bootstrap_no_sni_enabled: false,
            local_network_blocked_hosts: blocked,
            ..PolicyConfig::default()
        },
        resolver,
    ));

    let mut cfg = ImagePipelineConfig::new(dir.path());
    cfg.deferred_cache_scan = true;

    let pipeline = ParfaitImagePipeline::new(Arc::clone(&policy), cfg).unwrap();
    pipeline.wait_cache_ready().await;
    assert!(!pipeline.cache_stats().scanning);

    // 1. Disallowed destination is blocked immediately at the shared policy boundary (NET-02).
    let disallowed = pipeline
        .fetch(FetchImageRequest::foreground("https://evil.example/a.png"))
        .await
        .unwrap_err();
    assert!(matches!(
        disallowed,
        ImagePipelineError::Policy(PolicyError::DestinationNotAllowed(
            PixivDestinationPurpose::Image
        ))
    ));

    // 2. Local-network blocked host in DirectOnly is blocked before opening any socket.
    let local_blocked = pipeline
        .fetch(FetchImageRequest::foreground(
            "https://i.pximg.net/img-master/blocked.jpg",
        ))
        .await
        .unwrap_err();
    assert!(matches!(
        local_blocked,
        ImagePipelineError::Policy(PolicyError::LocalNetworkBlocked(_))
    ));

    // 3. Switch policy to Automatic, warm DoH on 0/initial, then rebind initial identity in place (NET-19).
    policy.set_mode(NetworkMode::Automatic);
    let r0 = policy.resolve_host("i.pximg.net", None).await.unwrap();
    assert_eq!(
        r0.addresses,
        vec![IpAddr::V4(Ipv4Addr::new(210, 140, 139, 133))]
    );
    assert_eq!(doh_hits.load(Ordering::Relaxed), 1);

    let rebound = pipeline.on_network_changed("mobile:46001", true);
    assert_eq!(rebound.value, 0);
    assert_eq!(rebound.network_identity, "mobile:46001");
    // Rebound DoH cache stays warm — zero additional wire queries!
    let r_warm = policy.resolve_host("i.pximg.net", None).await.unwrap();
    assert_eq!(r_warm.revision, rebound);
    assert_eq!(doh_hits.load(Ordering::Relaxed), 1);

    // Subsequent transition advances revision to 1.
    let advanced = pipeline.on_network_changed("wifi:home", true);
    assert_eq!(advanced.value, 1);
    assert_eq!(advanced.network_identity, "wifi:home");

    // 4. Standings reflect live policy scores.
    let now_ms = (system_clock())();
    policy.record_image_route_sample(
        "wifi:home",
        ImageRouteSample::load("origin", 40_000, 120_000, 8192, now_ms),
        Some(now_ms),
    );
    let standings = pipeline.image_route_standings();
    assert_eq!(standings.len(), 1);
    assert!(standings[0].cloudflare.is_none());

    // 5. Disposing the pipeline rejects future fetches while keeping the shared policy usable!
    pipeline.dispose();
    assert!(pipeline.is_disposed());
    let after_dispose = pipeline
        .fetch(FetchImageRequest::foreground(
            "https://i.pximg.net/img-master/after.jpg",
        ))
        .await
        .unwrap_err();
    assert!(matches!(after_dispose, ImagePipelineError::Disposed));

    // Shared `Arc<ParfaitNetworkPolicy>` MUST still be alive and functional!
    let still_alive = policy.resolve_host("i.pximg.net", None).await.unwrap();
    assert_eq!(still_alive.revision, advanced);
    assert_eq!(
        still_alive.addresses,
        vec![IpAddr::V4(Ipv4Addr::new(210, 140, 139, 133))]
    );

    // Explicit sanity check that PixivDestinationPurpose::Image is still valid on shared policy.
    assert!(policy.resolve_host("s.pximg.net", None).await.is_ok());
    let _ = PixivDestinationPurpose::Image;
    policy.dispose();
}

#[tokio::test]
async fn policy_discovery_and_origin_backends_wire_directly_onto_shared_policy_and_doh() {
    use parfait_net::image_pipeline::{
        ExtraFront, ImageRouteDiscoveryMemory, PolicyFrontDiscoveryBackend,
        PolicyOriginRefreshBackend, ProvenOriginsMemory,
    };
    use std::sync::atomic::AtomicBool;

    let doh_host = "doh.adapters.test";
    let (doh_port, doh_cert) = spawn_tls_server(&[doh_host], move |req| async move {
        let body = req.into_body().collect().await.unwrap().to_bytes();
        let decoded = decode_response(&body).unwrap();
        let q = decoded.question.unwrap();
        let wire = if q.qtype == DNS_TYPE_HTTPS {
            build_https_packet(
                decoded.id,
                &q.name,
                &[0x00, 0x04, 0xfe, 0x0d],
                [104, 18, 10, 118],
                120,
            )
        } else {
            build_a_packet(decoded.id, &q.name, [210, 140, 139, 200], 90)
        };
        Response::builder()
            .status(StatusCode::OK)
            .header("content-type", "application/dns-message")
            .body(full_body(wire))
            .unwrap()
    })
    .await;

    let mut overrides = HashMap::new();
    overrides.insert(doh_host.to_owned(), vec![IpAddr::V4(Ipv4Addr::LOCALHOST)]);
    let doh_transport = Arc::new(
        ParfaitDohTransport::new_with_extra_roots(
            overrides.clone(),
            Duration::from_secs(5),
            &[doh_cert],
        )
        .unwrap(),
    );
    let endpoint = format!("https://{doh_host}:{doh_port}/dns-query");
    let resolver: Arc<dyn SecureResolver> = Arc::new(
        DohResolver::with_transport(
            DohResolverConfig {
                endpoint_urls: vec![endpoint.clone()],
                ech_endpoint_urls: vec![endpoint],
                host_overrides: overrides,
                ..DohResolverConfig::default()
            },
            doh_transport,
            system_clock(),
        )
        .unwrap(),
    );
    let policy = Arc::new(ParfaitNetworkPolicy::new(
        PolicyConfig {
            mode: NetworkMode::Automatic,
            revision: NetworkRevision::new(0, "wifi:lab"),
            ech_front_host: "cloudflare-ech.com".to_owned(),
            bootstrap_no_sni_enabled: true,
            ..PolicyConfig::default()
        },
        resolver,
    ));

    let side_effects = Arc::new(Mutex::new(Vec::new()));
    let disc_mem = ImageRouteDiscoveryMemory::new();
    let front_backend = PolicyFrontDiscoveryBackend::new(
        Arc::clone(&policy),
        disc_mem.clone(),
        "cloudflare-ech.com",
        DOWNLOAD_REFERER,
        Arc::clone(&side_effects),
    );

    // 1. Named fronts fetched live via RFC 8484 HTTPS record over loopback DoH.
    let named = front_backend.image_fronts_named().await.unwrap();
    assert_eq!(named, vec![IpAddr::V4(Ipv4Addr::new(104, 18, 10, 118))]);

    // 2. Discovery updates sync into memory + policy and emit RouteDiscoveryUpdated.
    let extra = IpAddr::V4(Ipv4Addr::new(104, 18, 11, 22));
    let disc = ImageRouteDiscovery {
        fronts: vec![ExtraFront {
            address: extra,
            at_ms: 1_700_000_000_000,
            worse_since_ms: None,
        }],
        rejected: BTreeMap::new(),
        last_run_at_ms: Some(1_700_000_000_000),
        fruitless: 0,
        colos: BTreeMap::new(),
    };
    front_backend.update_image_route_discovery("wifi:lab", disc.clone());
    assert_eq!(disc_mem.discovery_or_initial("wifi:lab"), disc);

    // 3. Origin refresh backend resolves DoH-only origins and emits ProvenOriginsUpdated.
    let bootstrap_flag = Arc::new(AtomicBool::new(true));
    let origins_mem = ProvenOriginsMemory::new(None);
    let origin_backend = PolicyOriginRefreshBackend::new(
        Arc::clone(&policy),
        bootstrap_flag,
        origins_mem.clone(),
        DOWNLOAD_REFERER,
        Arc::clone(&side_effects),
    );
    let origins = origin_backend
        .resolve_image_origins()
        .await
        .unwrap()
        .unwrap();
    assert_eq!(origins, vec![IpAddr::V4(Ipv4Addr::new(210, 140, 139, 200))]);

    let proven = ProvenOrigins::new(origins.clone(), 1_700_000_000_000);
    origin_backend.remember_proven_origins(proven.clone());
    assert_eq!(origins_mem.current(), Some(proven.clone()));

    // In DirectOnly mode, both backends cleanly suppress DoH discovery/resolution.
    policy.set_mode(NetworkMode::DirectOnly);
    assert!(front_backend.image_fronts_named().await.is_none());
    assert_eq!(origin_backend.resolve_image_origins().await.unwrap(), None);

    let drained = std::mem::take(&mut *side_effects.lock().unwrap());
    assert_eq!(drained.len(), 2);
    assert!(matches!(
        &drained[0],
        ImagePipelineSideEffect::RouteDiscoveryUpdated { network_identity, discovery }
        if network_identity == "wifi:lab" && discovery == &disc
    ));
    assert!(matches!(
        &drained[1],
        ImagePipelineSideEffect::ProvenOriginsUpdated { origins: o }
        if o == &proven
    ));
    policy.dispose();
}

#[tokio::test]
async fn dropping_pipeline_without_dispose_breaks_arc_cycle_and_releases_shared_policy() {
    let dir = TempDirGuard::new("drop_breaks_cycle");
    let policy = make_noop_policy(NetworkMode::Automatic, "home");
    assert_eq!(Arc::strong_count(&policy), 1);

    {
        let mut cfg = ImagePipelineConfig::new(dir.path());
        cfg.deferred_cache_scan = false;
        let pipeline = ParfaitImagePipeline::new(Arc::clone(&policy), cfg).unwrap();
        assert!(Arc::strong_count(&policy) > 1);
        // Drop `pipeline` WITHOUT calling `pipeline.dispose()`.
        drop(pipeline);
    }

    assert_eq!(
        Arc::strong_count(&policy),
        1,
        "PipelineInner::drop must break internal Arc cycles and release shared policy"
    );
    policy.dispose();
}

#[tokio::test]
async fn concurrent_clear_and_store_never_leaves_ghost_index_entry() {
    let dir = TempDirGuard::new("clear_store_race");
    let cache = DiskImageCache::open(dir.path()).unwrap();
    let payload = pattern_bytes(16 * 1024);

    for round in 0..30usize {
        let url_old = format!("https://i.pximg.net/img-master/old_{round}.png");
        cache.store_bytes(&url_old, payload.clone()).await.unwrap();

        let url_new = format!("https://i.pximg.net/img-master/new_{round}.png");
        let cache_store = cache.clone();
        let cache_clear = cache.clone();
        let bytes_for_store = payload.clone();
        let url_for_store = url_new.clone();

        let store_task = tokio::spawn(async move {
            cache_store
                .store_bytes(&url_for_store, bytes_for_store)
                .await
                .unwrap()
        });
        let clear_task = tokio::spawn(async move { cache_clear.clear().await.unwrap() });

        let (stored_path, clear_res) = tokio::join!(store_task, clear_task);
        let stored_path = stored_path.unwrap();
        clear_res.unwrap();

        // Any entry still indexed MUST exist on disk with exact bytes (no ghost entries).
        if let Some((path, size)) = cache.lookup_entry(&url_new, false).await {
            assert_eq!(path, stored_path);
            assert_eq!(size, payload.len() as u64);
            assert_eq!(
                std::fs::read(&path).expect("indexed entry must exist on disk"),
                payload
            );
        }
        assert_eq!(count_tmp_files(dir.path()), 0);
    }
}

#[tokio::test]
async fn stale_reseed_does_not_overwrite_locally_discovered_fronts_or_proven_origins_on_policy() {
    use parfait_net::image_pipeline::{ExtraFront, FrontColo};

    let dir = TempDirGuard::new("stale_reseed_protection");
    let policy = make_noop_policy(NetworkMode::Automatic, "wifi:home");
    let mirror = Arc::new(RwLock::new(ImageMirrorSpec::Direct));
    let now_ms = 1_700_000_000_000i64;
    let fresh_origin = IpAddr::V4(Ipv4Addr::new(210, 140, 139, 205));

    let front_backend = Arc::new(ScriptedFrontBackend {
        policy: Arc::clone(&policy),
        discovery: Mutex::new(ImageRouteDiscovery::initial()),
    });
    let origin_backend = Arc::new(ScriptedOriginBackend {
        origins: vec![fresh_origin],
        saved: Mutex::new(None),
    });
    let idle_transport = Arc::new(FirstBreaksTransport {
        attempts: AtomicUsize::new(0),
        first_started: Notify::new(),
        release_first: Notify::new(),
        first_status: None,
        payload: Vec::new(),
    });
    let mut cfg = ImagePipelineConfig::new(dir.path());
    cfg.deferred_cache_scan = false;
    cfg.bootstrap_no_sni_enabled = true;
    cfg.clock = Some(Arc::new(move || now_ms));
    cfg.discovery_rng = Some(Box::new(SeededFrontRng::new(42)));
    let pipeline = ParfaitImagePipeline::with_backends(
        Arc::clone(&policy),
        cfg,
        mirror,
        idle_transport as Arc<dyn ImagePipelineTransport>,
        front_backend,
        origin_backend,
    )
    .unwrap();

    // Seed enough samples on the shared policy for both OriginRefresh and FrontDiscovery to fire.
    for i in 0..FrontDiscoveryRules::RUN_AFTER_LOADS {
        policy.record_image_route_sample(
            "wifi:home",
            ImageRouteSample::failure("origin", now_ms + i64::from(i)),
            Some(now_ms + i64::from(i)),
        );
    }
    pipeline.on_idle();
    pipeline.origin_refresh_settled().await;
    pipeline.front_discovery_settled().await;

    let effects = pipeline.drain_side_effects();
    assert!(
        effects.iter().any(|e| matches!(
            e,
            ImagePipelineSideEffect::ProvenOriginsUpdated { origins }
            if origins.addresses == vec![fresh_origin]
        )),
        "OriginRefresh should prove fresh_origin locally: {effects:?}"
    );
    let discovered = effects
        .iter()
        .rev()
        .find_map(|e| match e {
            ImagePipelineSideEffect::RouteDiscoveryUpdated {
                network_identity,
                discovery,
            } if network_identity == "wifi:home" => Some(discovery.clone()),
            _ => None,
        })
        .expect("FrontDiscovery should persist local discovery for wifi:home");
    let local_front = discovered
        .fronts
        .first()
        .expect("FrontDiscovery should keep at least one discovered front")
        .address;

    // Simulate a stale `applyConfig` arriving with empty proven origins and stale discovery.
    pipeline.reseed_proven_origins(Some(ProvenOrigins::new(vec![], now_ms - 86_400_000)));
    let stale_ip = IpAddr::V4(Ipv4Addr::new(104, 16, 99, 99));
    let stale_disc = ImageRouteDiscovery {
        fronts: vec![ExtraFront::new(stale_ip, now_ms - 10_000)],
        rejected: BTreeMap::new(),
        last_run_at_ms: None,
        fruitless: 0,
        colos: BTreeMap::from([(
            stale_ip,
            FrontColo {
                colo: "STALE".to_owned(),
                at_ms: now_ms - 10_000,
            },
        )]),
    };
    pipeline.reseed_discovery("wifi:home", Some(stale_disc));

    // Verify shared `policy` STILL keeps `fresh_origin` right after the default bootstrap origin.
    let first_route = policy.origin_route_for("i.pximg.net", None, Some(now_ms));
    policy.image_route_failed("i.pximg.net", &first_route, Some(now_ms));
    let second_route = policy.origin_route_for("i.pximg.net", None, Some(now_ms));
    assert_eq!(
        second_route.address,
        Some(fresh_origin),
        "stale reseed_proven_origins must NOT wipe locally proven origin on shared policy"
    );

    // Verify shared `policy` STILL keeps locally discovered `"NRT"` front (not `"STALE"`).
    policy.record_image_route_sample(
        "wifi:home",
        ImageRouteSample::load(
            format!("ech:{local_front}"),
            30_000,
            60_000,
            8192,
            now_ms + 50,
        ),
        Some(now_ms + 50),
    );
    policy.record_image_route_sample(
        "wifi:home",
        ImageRouteSample::load(
            format!("ech:{stale_ip}"),
            50_000,
            100_000,
            8192,
            now_ms + 100,
        ),
        Some(now_ms + 100),
    );
    let standings = policy.image_route_standings(Some(now_ms + 100));
    assert!(
        standings.iter().any(|s| s.colo.as_deref() == Some("NRT")),
        "locally discovered NRT front must survive stale reseed on shared policy: {standings:?}"
    );
    assert!(
        standings.iter().all(|s| s.colo.as_deref() != Some("STALE")),
        "stale reseed_discovery must NOT overwrite locally discovered state on shared policy: {standings:?}"
    );
    pipeline.dispose();
    policy.dispose();
}

#[tokio::test]
async fn sync_network_revision_only_bumps_retry_epoch_when_revision_advances() {
    // 1. `bind_initial_network_identity` keeps revision 0: `sync_network_revision` must sync
    //    remembered discovery for the bound identity WITHOUT bumping `network_epoch` (no retry!).
    {
        let dir = TempDirGuard::new("sync_rev_initial_bind");
        let policy = make_noop_policy(NetworkMode::Automatic, "initial");
        let mirror = Arc::new(RwLock::new(ImageMirrorSpec::Direct));
        let transport = Arc::new(FirstBreaksTransport {
            attempts: AtomicUsize::new(0),
            first_started: Notify::new(),
            release_first: Notify::new(),
            first_status: None,
            payload: pattern_bytes(256),
        });
        let mut cfg = ImagePipelineConfig::new(dir.path());
        cfg.deferred_cache_scan = false;

        let pipeline = ParfaitImagePipeline::with_backends(
            Arc::clone(&policy),
            cfg,
            mirror,
            Arc::clone(&transport) as Arc<dyn ImagePipelineTransport>,
            Arc::new(NoopFrontBackend {
                identity: "initial".to_owned(),
            }),
            Arc::new(NoopOriginBackend),
        )
        .unwrap();

        let p = pipeline.clone();
        let task = tokio::spawn(async move {
            p.fetch(FetchImageRequest::foreground(
                "https://i.pximg.net/img-master/bind0.jpg",
            ))
            .await
        });
        tokio::time::timeout(Duration::from_secs(2), transport.first_started.notified())
            .await
            .expect("first attempt started");

        let (bound, did_rebind) = policy.bind_initial_network_identity("wifi:home");
        assert!(did_rebind);
        assert_eq!(bound.value, 0);
        let synced = pipeline.sync_network_revision();
        assert_eq!(synced.value, 0);
        assert_eq!(synced.network_identity, "wifi:home");

        transport.release_first.notify_waiters();
        assert!(
            task.await.unwrap().is_err(),
            "in-flight failure must NOT retry when revision stayed at 0"
        );
        assert_eq!(transport.attempts.load(Ordering::Acquire), 1);
        pipeline.dispose();
        policy.dispose();
    }

    // 2. Advancing revision on the SAME network identity (`wifi:home` rev 1 -> rev 2):
    //    `sync_network_revision` MUST bump `network_epoch` so an in-flight failure retries once.
    {
        let dir = TempDirGuard::new("sync_rev_same_identity_advance");
        let policy = make_noop_policy(NetworkMode::Automatic, "wifi:home");
        let mirror = Arc::new(RwLock::new(ImageMirrorSpec::Direct));
        let transport = Arc::new(FirstBreaksTransport {
            attempts: AtomicUsize::new(0),
            first_started: Notify::new(),
            release_first: Notify::new(),
            first_status: None,
            payload: pattern_bytes(256),
        });
        let mut cfg = ImagePipelineConfig::new(dir.path());
        cfg.deferred_cache_scan = false;

        let pipeline = ParfaitImagePipeline::with_backends(
            Arc::clone(&policy),
            cfg,
            mirror,
            Arc::clone(&transport) as Arc<dyn ImagePipelineTransport>,
            Arc::new(NoopFrontBackend {
                identity: "wifi:home".to_owned(),
            }),
            Arc::new(NoopOriginBackend),
        )
        .unwrap();

        let _ = policy.advance_network_revision(Some("wifi:home"));
        assert_eq!(pipeline.sync_network_revision().value, 1);

        let p = pipeline.clone();
        let task = tokio::spawn(async move {
            p.fetch(FetchImageRequest::foreground(
                "https://i.pximg.net/img-master/same_id_rev2.jpg",
            ))
            .await
        });
        tokio::time::timeout(Duration::from_secs(2), transport.first_started.notified())
            .await
            .expect("first attempt started");

        let rev2 = policy.advance_network_revision(Some("wifi:home"));
        assert_eq!(rev2.value, 2);
        assert_eq!(rev2.network_identity, "wifi:home");
        assert_eq!(pipeline.sync_network_revision().value, 2);

        transport.release_first.notify_waiters();
        let outcome = task.await.unwrap().expect("must retry once and succeed");
        assert_eq!(outcome.bytes, 256);
        assert_eq!(transport.attempts.load(Ordering::Acquire), 2);
        pipeline.dispose();
        policy.dispose();
    }
}

#[test]
fn on_idle_and_drain_outside_tokio_runtime_never_panic() {
    assert!(tokio::runtime::Handle::try_current().is_err());
    let dir = TempDirGuard::new("sync-no-rt");
    let doh = Arc::new(
        DohResolver::new(DohResolverConfig {
            endpoint_urls: vec!["https://1.1.1.1/dns-query".to_owned()],
            ech_endpoint_urls: Vec::new(),
            blocked_hosts: BTreeSet::from(["i.pximg.net".to_owned()]),
            ..DohResolverConfig::default()
        })
        .unwrap(),
    );
    let policy = Arc::new(ParfaitNetworkPolicy::new(
        PolicyConfig {
            mode: NetworkMode::Automatic,
            revision: NetworkRevision::new(1, "wifi:sync"),
            bootstrap_no_sni_enabled: true,
            ..PolicyConfig::default()
        },
        doh,
    ));
    let mut cfg = ImagePipelineConfig::new(&dir.path);
    cfg.bootstrap_no_sni_enabled = true;
    let pipeline = ParfaitImagePipeline::new(Arc::clone(&policy), cfg).unwrap();

    pipeline.on_idle();
    let _ = pipeline.drain_side_effects();
    pipeline.dispose();
    policy.dispose();
}

#[tokio::test]
async fn new_with_cache_shares_single_disk_cache_instance_across_policy_rebuilds() {
    let dir = TempDirGuard::new("new_with_cache_rebuild");
    let policy1 = make_noop_policy(NetworkMode::Automatic, "wifi:one");
    let policy2 = make_noop_policy(NetworkMode::Automatic, "wifi:two");

    let mut cfg1 = ImagePipelineConfig::new(dir.path());
    cfg1.deferred_cache_scan = false;
    let old_pipeline = ParfaitImagePipeline::new(Arc::clone(&policy1), cfg1).unwrap();

    // Store one image into the old pipeline's cache.
    let url = "https://i.pximg.net/img-master/shared_cache_rebuild.jpg";
    let payload = pattern_bytes(1024);
    old_pipeline
        .cache()
        .store_bytes(url, payload.clone())
        .await
        .unwrap();

    // Rebuild onto policy2 sharing `old_pipeline.cache().clone()` via `new_with_cache`.
    let mut cfg2 = ImagePipelineConfig::new(dir.path());
    cfg2.deferred_cache_scan = true; // Must NOT trigger a second scan because cache is reused!
    let rebuilt = ParfaitImagePipeline::new_with_cache(
        Arc::clone(&policy2),
        old_pipeline.cache().clone(),
        cfg2,
    );

    assert!(
        rebuilt.cache().same_instance(old_pipeline.cache()),
        "rebuilt pipeline must share the exact same Arc<CacheInner>"
    );
    assert!(!rebuilt.cache().is_scanning());
    assert_eq!(rebuilt.cache().entry_count(), 1);
    assert_eq!(rebuilt.cache().total_bytes(), payload.len() as u64);

    // Disposing old_pipeline does NOT break rebuilt's cache hits.
    old_pipeline.dispose();
    let hit = rebuilt
        .fetch(FetchImageRequest::foreground(url))
        .await
        .expect("rebuilt pipeline hits shared cache immediately");
    assert!(hit.from_cache);
    assert_eq!(hit.bytes, payload.len() as u64);

    rebuilt.dispose();
    policy1.dispose();
    policy2.dispose();
}

#[tokio::test]
async fn dual_queues_prevent_dart_drain_from_starving_front_discovery_and_origin_refresh_without_deadlock(
) {
    let dir = TempDirGuard::new("dual_queues_no_starve");
    let policy = make_noop_policy(NetworkMode::Automatic, "home");
    let mirror = Arc::new(RwLock::new(ImageMirrorSpec::Direct));
    let front_backend = Arc::new(ScriptedFrontBackend {
        policy: Arc::clone(&policy),
        discovery: Mutex::new(ImageRouteDiscovery::initial()),
    });
    let proven_ip = IpAddr::V4(Ipv4Addr::new(210, 140, 139, 201));
    let origin_backend = Arc::new(ScriptedOriginBackend {
        origins: vec![proven_ip],
        saved: Mutex::new(None),
    });

    let mut cfg = ImagePipelineConfig::new(dir.path());
    cfg.deferred_cache_scan = false;
    cfg.bootstrap_no_sni_enabled = true;
    cfg.clock = Some(Arc::new(|| 1_700_000_000_000i64));
    cfg.discovery_rng = Some(Box::new(SeededFrontRng::new(42)));

    let transport = Arc::new(FirstBreaksTransport {
        attempts: AtomicUsize::new(0),
        first_started: Notify::new(),
        release_first: Notify::new(),
        first_status: None,
        payload: Vec::new(),
    });

    let pipeline = ParfaitImagePipeline::with_backends(
        Arc::clone(&policy),
        cfg,
        mirror,
        transport,
        front_backend,
        origin_backend,
    )
    .unwrap();

    // Record RUN_AFTER_LOADS samples on the shared policy.
    let loads = FrontDiscoveryRules::RUN_AFTER_LOADS as i64;
    for i in 0..loads {
        policy.record_image_route_sample(
            "home",
            ImageRouteSample::load(
                "ech:104.18.10.118",
                50_000,
                200_000,
                16_384,
                1_700_000_000_000 + i,
            ),
            Some(1_700_000_000_000 + i),
        );
    }

    // Simulate Dart `drainNativeSideEffects()` draining `dart_side_effects` FIRST
    // before `pipeline.on_idle()` runs.
    let dart_drained = policy.drain_side_effects();
    assert_eq!(dart_drained.len(), loads as usize);
    assert!(policy.drain_side_effects().is_empty());

    // Now `pipeline.on_idle()` MUST still receive all 20 samples via `pipeline_image_samples`
    // (without deadlocking when FrontDiscovery::note_sample re-acquires PolicyState's mutex!)
    // and trigger both FrontDiscovery and OriginRefresh.
    pipeline.on_idle();
    tokio::time::timeout(Duration::from_secs(5), pipeline.front_discovery_settled())
        .await
        .expect("front discovery settled without deadlock or starvation");
    tokio::time::timeout(Duration::from_secs(5), pipeline.origin_refresh_settled())
        .await
        .expect("origin refresh settled without deadlock or starvation");

    let pipe_effects = pipeline.drain_side_effects();
    assert!(
        pipe_effects.iter().any(|e| matches!(
            e,
            ImagePipelineSideEffect::RouteDiscoveryUpdated { network_identity, discovery }
            if network_identity == "home" && discovery.last_run_at_ms.is_some()
        )),
        "FrontDiscovery must still fire after Dart drained dart_side_effects: {pipe_effects:?}"
    );
    assert!(
        pipe_effects.iter().any(|e| matches!(
            e,
            ImagePipelineSideEffect::ProvenOriginsUpdated { origins }
            if origins.addresses == vec![proven_ip]
        )),
        "OriginRefresh must still fire after Dart drained dart_side_effects: {pipe_effects:?}"
    );

    pipeline.dispose();
    policy.dispose();
}

#[tokio::test]
async fn original_non_200_error_body_drain_aborts_immediately_on_cancel() {
    struct StalledNon200OriginalTransport {
        opened: Notify,
    }
    impl ImagePipelineTransport for StalledNon200OriginalTransport {
        fn send_attempt(
            &self,
            _request: ImageAttemptRequest,
        ) -> BoxFuture<'_, Result<ImageAttemptResponse<ImagePipelineError>, ImagePipelineError>>
        {
            Box::pin(async { Err(ImagePipelineError::Transport("unused".to_owned())) })
        }

        fn open_original(
            &self,
            _canonical_url: String,
            _background: bool,
            _cancel: CancellationToken,
        ) -> BoxFuture<'_, Result<OpenedOriginalStream, ImagePipelineError>> {
            self.opened.notify_waiters();
            // Non-200 error response whose body stream never ends.
            let pending_body: ImageBodyStream<ImagePipelineError> =
                Box::pin(futures_util::stream::pending::<
                    Result<Bytes, ImagePipelineError>,
                >());
            Box::pin(async move {
                Ok(OpenedOriginalStream {
                    status_code: 503,
                    total_bytes: None,
                    route: Some("origin".to_owned()),
                    body: pending_body,
                })
            })
        }
    }

    let dir = TempDirGuard::new("original_non_200_cancel");
    let policy = make_noop_policy(NetworkMode::Automatic, "home");
    let mirror = Arc::new(RwLock::new(ImageMirrorSpec::Direct));
    let transport = Arc::new(StalledNon200OriginalTransport {
        opened: Notify::new(),
    });
    let mut cfg = ImagePipelineConfig::new(dir.path());
    cfg.deferred_cache_scan = false;

    let pipeline = ParfaitImagePipeline::with_backends(
        Arc::clone(&policy),
        cfg,
        mirror,
        Arc::clone(&transport) as Arc<dyn ImagePipelineTransport>,
        Arc::new(NoopFrontBackend {
            identity: "home".to_owned(),
        }),
        Arc::new(NoopOriginBackend),
    )
    .unwrap();

    let cancel = CancellationToken::new();
    let cancel_bg = cancel.clone();
    let p = pipeline.clone();
    let fetch_task = tokio::spawn(async move {
        p.fetch(
            FetchImageRequest::foreground("https://i.pximg.net/img-original/stalled_503.png")
                .with_cancel(cancel_bg),
        )
        .await
    });

    tokio::time::timeout(Duration::from_secs(2), transport.opened.notified())
        .await
        .expect("opened non-200 original");
    cancel.cancel();

    let err = tokio::time::timeout(Duration::from_secs(1), fetch_task)
        .await
        .expect("cancel must abort non-200 body drain promptly")
        .unwrap()
        .unwrap_err();
    assert!(matches!(err, ImagePipelineError::Dropped), "got {err:?}");

    pipeline.dispose();
    policy.dispose();
}

#[tokio::test]
async fn sync_network_revision_resets_front_discovery_on_initial_identity_rebind() {
    let dir = TempDirGuard::new("sync_rev_initial_rebind_front");
    let policy = make_noop_policy(NetworkMode::Automatic, "initial");
    let mirror = Arc::new(RwLock::new(ImageMirrorSpec::Direct));
    let front_backend = Arc::new(ScriptedFrontBackend {
        policy: Arc::clone(&policy),
        discovery: Mutex::new(ImageRouteDiscovery::initial()),
    });
    let transport = Arc::new(FirstBreaksTransport {
        attempts: AtomicUsize::new(0),
        first_started: Notify::new(),
        release_first: Notify::new(),
        first_status: None,
        payload: Vec::new(),
    });

    let mut cfg = ImagePipelineConfig::new(dir.path());
    cfg.deferred_cache_scan = false;
    cfg.clock = Some(Arc::new(|| 1_700_000_000_000i64));
    cfg.discovery_rng = Some(Box::new(SeededFrontRng::new(7)));

    let pipeline = ParfaitImagePipeline::with_backends(
        Arc::clone(&policy),
        cfg,
        mirror,
        transport,
        front_backend,
        Arc::new(NoopOriginBackend),
    )
    .unwrap();

    // Feed RUN_AFTER_LOADS - 1 (19) loads while still on `0/initial`.
    let loads_before = (FrontDiscoveryRules::RUN_AFTER_LOADS - 1) as i64;
    for i in 0..loads_before {
        policy.record_image_route_sample(
            "initial",
            ImageRouteSample::load(
                "ech:104.18.10.118",
                40_000,
                100_000,
                16_384,
                1_700_000_000_000 + i,
            ),
            Some(1_700_000_000_000 + i),
        );
    }
    pipeline.on_idle();
    pipeline.front_discovery_settled().await;
    let _ = pipeline.drain_side_effects();

    // Rebind `0/initial -> 0/wifi:home` externally on shared policy, then sync.
    let (bound, did_rebind) = policy.bind_initial_network_identity("wifi:home");
    assert!(did_rebind);
    assert_eq!(bound.value, 0);
    let synced = pipeline.sync_network_revision();
    assert_eq!(synced.value, 0);
    assert_eq!(synced.network_identity, "wifi:home");

    // 1 single sample on `wifi:home` MUST NOT trigger discovery (proving FrontDiscovery's
    // load counter was reset on the `0/initial -> 0/wifi:home` rebind!).
    policy.record_image_route_sample(
        "wifi:home",
        ImageRouteSample::load(
            "ech:104.18.10.118",
            40_000,
            100_000,
            16_384,
            1_700_000_000_100,
        ),
        Some(1_700_000_000_100),
    );
    pipeline.on_idle();
    pipeline.front_discovery_settled().await;
    let after_one = pipeline.drain_side_effects();
    assert!(
        !after_one
            .iter()
            .any(|e| matches!(e, ImagePipelineSideEffect::RouteDiscoveryUpdated { .. })),
        "FrontDiscovery load counter should have reset on 0/initial -> 0/wifi:home rebind"
    );

    // Remaining 19 samples on `wifi:home` reach RUN_AFTER_LOADS (20) and trigger discovery for `wifi:home`.
    for i in 1..FrontDiscoveryRules::RUN_AFTER_LOADS as i64 {
        policy.record_image_route_sample(
            "wifi:home",
            ImageRouteSample::load(
                "ech:104.18.10.118",
                40_000,
                100_000,
                16_384,
                1_700_000_000_200 + i,
            ),
            Some(1_700_000_000_200 + i),
        );
    }
    pipeline.on_idle();
    tokio::time::timeout(Duration::from_secs(5), pipeline.front_discovery_settled())
        .await
        .expect("discovery settles on wifi:home");
    let after_twenty = pipeline.drain_side_effects();
    assert!(
        after_twenty.iter().any(|e| matches!(
            e,
            ImagePipelineSideEffect::RouteDiscoveryUpdated { network_identity, discovery }
            if network_identity == "wifi:home" && discovery.last_run_at_ms.is_some()
        )),
        "expected RouteDiscoveryUpdated for wifi:home: {after_twenty:?}"
    );

    pipeline.dispose();
    policy.dispose();
}
