//! Ultra-slim Flutter Rust Bridge (`2.13.0`) FFI surface for
//! `parfait-net::image_pipeline` (`ParfaitImagePipeline`).
//!
//! Keeps FRB codegen minimal (**6 functions, 1 opaque handle, 4 small DTOs**):
//! - `image_pipeline_new`: shares the exact process-wide `Arc<ParfaitNetworkPolicy>`
//!   from `NativeNetworkPolicy` (zero duplicate policy, resolver, or client pools).
//! - `image_pipeline_fetch`: async disk-hit/coalesced/hedged/range-continued fetch
//!   with cooperative `NativeCancelToken` cancellation.
//! - `image_pipeline_progress_stream`: single pipeline-wide throttled progress
//!   stream driven by URL subscriptions (`IMG-02`).
//! - `image_pipeline_control_sync` / `image_pipeline_control_async`: JSON-multiplexed
//!   control, cache, mirror, standings, discovery, and side-effect endpoints.
//! - `image_pipeline_dispose`: tears down pipeline resources without disposing
//!   the shared `Arc<ParfaitNetworkPolicy>`.

use std::collections::BTreeMap;
use std::fmt;
use std::net::IpAddr;
use std::sync::{Arc, RwLock};
use std::time::Duration;

use flutter_rust_bridge::frb;
use parfait_net::image_pipeline::{
    DiskImageCache, ExtraFront, FetchImageRequest, FrontColo, HedgeConfig, HedgeWinner,
    ImageMirrorSpec, ImagePipelineConfig, ImagePipelineError, ImagePipelineSideEffect,
    ImageRouteDiscovery, LoopbackImageTransport, NoopFrontDiscoveryBackend,
    NoopOriginRefreshBackend, ParfaitImagePipeline, ProvenOrigins,
};
use parfait_net::policy::{route_kind_name, ContinuedFetchConfig, PolicyError};
use serde::Deserialize;
use serde_json::{json, Value};

use crate::api::policy::NativeNetworkPolicy;
use crate::api::transport::NativeCancelToken;
use crate::frb_generated::{StreamSink, FLUTTER_RUST_BRIDGE_HANDLER};

/// Enters FRB's shared Tokio runtime when invoked from a `#[frb(sync)]` call
/// on a non-Tokio thread (e.g. Android/Flutter UI isolate), so background
/// pipeline tasks (`DiskImageCache` deferred scan, `FrontDiscovery`,
/// `OriginRefresh`) schedule onto Tokio instead of panicking with
/// "there is no reactor running".
fn enter_runtime_if_needed() -> Option<tokio::runtime::EnterGuard<'static>> {
    if tokio::runtime::Handle::try_current().is_ok() {
        None
    } else {
        Some(FLUTTER_RUST_BRIDGE_HANDLER.async_runtime().0.enter())
    }
}

#[frb(opaque)]
pub struct NativeImagePipeline {
    inner: ParfaitImagePipeline,
    #[cfg(debug_assertions)]
    clock_ms: Option<Arc<std::sync::atomic::AtomicI64>>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ImagePipelineErrorKindDto {
    InvalidConfig,
    Cache,
    HttpStatus,
    Dropped,
    Disposed,
    LocalNetworkBlocked,
    DestinationNotAllowed,
    Transport,
}

#[derive(Clone, PartialEq, Eq)]
pub struct ImagePipelineFfiError {
    pub kind: ImagePipelineErrorKindDto,
    pub status_code: Option<u16>,
    pub message: String,
}

impl ImagePipelineFfiError {
    fn invalid(message: impl Into<String>) -> Self {
        Self {
            kind: ImagePipelineErrorKindDto::InvalidConfig,
            status_code: None,
            message: message.into(),
        }
    }
}

impl fmt::Debug for ImagePipelineFfiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ImagePipelineFfiError")
            .field("kind", &self.kind)
            .field("status_code", &self.status_code)
            .field("message", &self.message)
            .finish()
    }
}

impl fmt::Display for ImagePipelineFfiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{:?}: {}", self.kind, self.message)
    }
}

impl std::error::Error for ImagePipelineFfiError {}

impl From<ImagePipelineError> for ImagePipelineFfiError {
    fn from(err: ImagePipelineError) -> Self {
        match err {
            ImagePipelineError::Cache(msg) => Self {
                kind: ImagePipelineErrorKindDto::Cache,
                status_code: None,
                message: msg,
            },
            ImagePipelineError::HttpStatus { status_code } => Self {
                kind: ImagePipelineErrorKindDto::HttpStatus,
                status_code: Some(status_code),
                message: format!("HTTP {status_code}"),
            },
            ImagePipelineError::Dropped => Self {
                kind: ImagePipelineErrorKindDto::Dropped,
                status_code: None,
                message: "image fetch dropped".to_owned(),
            },
            ImagePipelineError::Disposed => Self {
                kind: ImagePipelineErrorKindDto::Disposed,
                status_code: None,
                message: "image pipeline disposed".to_owned(),
            },
            ImagePipelineError::Policy(PolicyError::LocalNetworkBlocked(host)) => Self {
                kind: ImagePipelineErrorKindDto::LocalNetworkBlocked,
                status_code: None,
                message: host,
            },
            ImagePipelineError::Policy(PolicyError::DestinationNotAllowed(purpose)) => Self {
                kind: ImagePipelineErrorKindDto::DestinationNotAllowed,
                status_code: None,
                message: format!("destination not allowed for {purpose:?}"),
            },
            ImagePipelineError::Policy(PolicyError::Disposed) => Self {
                kind: ImagePipelineErrorKindDto::Disposed,
                status_code: None,
                message: "network policy is disposed".to_owned(),
            },
            ImagePipelineError::Policy(other) => Self {
                kind: ImagePipelineErrorKindDto::Transport,
                status_code: None,
                message: other.to_string(),
            },
            ImagePipelineError::Transport(msg) => Self {
                kind: ImagePipelineErrorKindDto::Transport,
                status_code: None,
                message: msg,
            },
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ImageFetchOutcomeDto {
    pub path: String,
    pub bytes: u64,
    pub from_cache: bool,
    pub route: Option<String>,
    pub hedge_launched: bool,
    pub hedge_won: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ImageProgressDto {
    pub url: String,
    pub received: u64,
    pub total: Option<u64>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct PipelineInitJson {
    cache_dir: String,
    #[serde(default)]
    max_cache_bytes: Option<u64>,
    #[serde(default)]
    deferred_cache_scan: Option<bool>,
    #[serde(default)]
    foreground_slots: Option<usize>,
    #[serde(default)]
    background_slots: Option<usize>,
    #[serde(default)]
    cancel_grace_ms: Option<u64>,
    #[serde(default)]
    max_hedges: Option<usize>,
    #[serde(default)]
    headers_timeout_ms: Option<u64>,
    #[serde(default)]
    body_timeout_ms: Option<u64>,
    #[serde(default)]
    max_hedge_bytes: Option<usize>,
    #[serde(default)]
    continued_stall_ms: Option<u64>,
    #[serde(default)]
    continued_headers_stall_ms: Option<u64>,
    #[serde(default)]
    continued_max_continuations: Option<usize>,
    #[serde(default)]
    image_mirror: Option<String>,
    #[serde(default)]
    ech_front_host: Option<String>,
    #[serde(default)]
    bootstrap_no_sni_enabled: Option<bool>,
    #[serde(default)]
    initial_discovery: Option<Value>,
    #[serde(default)]
    initial_proven_origins: Option<Value>,
    #[cfg(debug_assertions)]
    #[serde(default)]
    initial_clock_ms: Option<i64>,
    #[serde(default)]
    dev_loopback_origin: Option<String>,
    #[cfg(debug_assertions)]
    #[serde(default)]
    dev_loopback_hedge_origin: Option<String>,
}

/// Creates a new [`NativeImagePipeline`] sharing the exact `Arc<ParfaitNetworkPolicy>`
/// owned by `policy`.
#[frb(sync)]
pub fn image_pipeline_new(
    policy: &NativeNetworkPolicy,
    config_json: String,
) -> Result<NativeImagePipeline, ImagePipelineFfiError> {
    build_pipeline_from_json(policy, &config_json, None)
}

/// Rebuilds a [`NativeImagePipeline`] onto `policy` while sharing `old`'s
/// existing [`DiskImageCache`] (`Arc<CacheInner>`) so no concurrent startup scan
/// runs against the same cache directory (`IMG-12`).
#[frb(sync)]
pub fn image_pipeline_rebuild_with_policy(
    old: &NativeImagePipeline,
    policy: &NativeNetworkPolicy,
    config_json: String,
) -> Result<NativeImagePipeline, ImagePipelineFfiError> {
    build_pipeline_from_json(policy, &config_json, Some(old.inner.cache().clone()))
}

fn build_pipeline_from_json(
    policy: &NativeNetworkPolicy,
    config_json: &str,
    reuse_cache: Option<DiskImageCache>,
) -> Result<NativeImagePipeline, ImagePipelineFfiError> {
    let _rt = enter_runtime_if_needed();
    let init: PipelineInitJson = serde_json::from_str(config_json).map_err(|e| {
        ImagePipelineFfiError::invalid(format!("invalid pipeline config JSON: {e}"))
    })?;

    let mut cfg = ImagePipelineConfig::new(&init.cache_dir);
    if let Some(max_bytes) = init.max_cache_bytes {
        cfg.max_cache_bytes = max_bytes;
    }
    if let Some(deferred) = init.deferred_cache_scan {
        cfg.deferred_cache_scan = deferred;
    }
    if let Some(slots) = init.foreground_slots {
        cfg.foreground_slots = slots.max(1);
    }
    if let Some(slots) = init.background_slots {
        cfg.background_slots = slots.max(1);
    }
    if let Some(grace_ms) = init.cancel_grace_ms {
        cfg.cancel_grace = Duration::from_millis(grace_ms);
    }
    if let Some(max_hedges) = init.max_hedges {
        cfg.max_hedges = max_hedges;
    }
    cfg.hedge_config = HedgeConfig {
        headers_timeout: init
            .headers_timeout_ms
            .map(Duration::from_millis)
            .unwrap_or(cfg.hedge_config.headers_timeout),
        body_timeout: init
            .body_timeout_ms
            .map(Duration::from_millis)
            .unwrap_or(cfg.hedge_config.body_timeout),
        max_hedge_bytes: init
            .max_hedge_bytes
            .unwrap_or(cfg.hedge_config.max_hedge_bytes),
    };
    cfg.continued_fetch_config = ContinuedFetchConfig {
        stall_after: init
            .continued_stall_ms
            .map(Duration::from_millis)
            .unwrap_or(cfg.continued_fetch_config.stall_after),
        headers_stall: init
            .continued_headers_stall_ms
            .map(Duration::from_millis)
            .unwrap_or(cfg.continued_fetch_config.headers_stall),
        max_continuations: init
            .continued_max_continuations
            .unwrap_or(cfg.continued_fetch_config.max_continuations),
    };
    cfg.image_mirror = init.image_mirror.clone();
    if let Some(ech_host) = init.ech_front_host {
        cfg.ech_front_host = ech_host;
    }
    if let Some(bootstrap) = init.bootstrap_no_sni_enabled {
        cfg.bootstrap_no_sni_enabled = bootstrap;
    }
    if let Some(disc_val) = init.initial_discovery.as_ref() {
        cfg.initial_discovery = Some(parse_discovery_json(disc_val));
    }
    if let Some(orig_val) = init.initial_proven_origins.as_ref() {
        cfg.initial_proven_origins = parse_proven_origins_json(orig_val);
    }

    #[cfg(debug_assertions)]
    let clock_ms = {
        use std::sync::atomic::{AtomicI64, Ordering};
        let clk = init.initial_clock_ms.map(|ms| Arc::new(AtomicI64::new(ms)));
        if let Some(ref shared_ms) = clk {
            let ep = Arc::clone(shared_ms);
            cfg.clock = Some(Arc::new(move || ep.load(Ordering::Acquire)));
            let cp = Arc::clone(shared_ms);
            cfg.cache_clock = Some(Arc::new(move || {
                let ms = cp.load(Ordering::Acquire).max(0) as u64;
                std::time::UNIX_EPOCH + Duration::from_millis(ms)
            }));
        }
        clk
    };

    let shared_policy = Arc::clone(&policy.inner);
    let inner = if let Some(loopback) = init
        .dev_loopback_origin
        .as_deref()
        .filter(|s| !s.trim().is_empty())
    {
        #[cfg(debug_assertions)]
        let hedge_origin = init.dev_loopback_hedge_origin.as_deref();
        #[cfg(not(debug_assertions))]
        let hedge_origin: Option<&str> = None;

        let mirror = Arc::new(RwLock::new(ImageMirrorSpec::from_optional(
            cfg.image_mirror.as_deref(),
        )));
        let transport = LoopbackImageTransport::new(
            loopback,
            hedge_origin,
            Arc::clone(&mirror),
            cfg.referer.clone(),
            cfg.continued_fetch_config,
        )
        .map_err(ImagePipelineFfiError::invalid)?;
        match reuse_cache {
            Some(cache) => ParfaitImagePipeline::with_backends_and_cache(
                Arc::clone(&shared_policy),
                cache,
                cfg,
                mirror,
                Arc::new(transport),
                Arc::new(NoopFrontDiscoveryBackend::new(shared_policy)),
                Arc::new(NoopOriginRefreshBackend),
            ),
            None => ParfaitImagePipeline::with_backends(
                Arc::clone(&shared_policy),
                cfg,
                mirror,
                Arc::new(transport),
                Arc::new(NoopFrontDiscoveryBackend::new(shared_policy)),
                Arc::new(NoopOriginRefreshBackend),
            )
            .map_err(|e| ImagePipelineFfiError {
                kind: ImagePipelineErrorKindDto::Cache,
                status_code: None,
                message: e.to_string(),
            })?,
        }
    } else {
        match reuse_cache {
            Some(cache) => ParfaitImagePipeline::new_with_cache(shared_policy, cache, cfg),
            None => ParfaitImagePipeline::new(shared_policy, cfg).map_err(|e| {
                ImagePipelineFfiError {
                    kind: ImagePipelineErrorKindDto::Cache,
                    status_code: None,
                    message: e.to_string(),
                }
            })?,
        }
    };

    Ok(NativeImagePipeline {
        inner,
        #[cfg(debug_assertions)]
        clock_ms,
    })
}

/// Fetches `url` from disk cache or network via Rust `ParfaitImagePipeline`.
pub async fn image_pipeline_fetch(
    pipeline: &NativeImagePipeline,
    url: String,
    foreground: bool,
    cancel_token: &NativeCancelToken,
) -> Result<ImageFetchOutcomeDto, ImagePipelineFfiError> {
    let req = if foreground {
        FetchImageRequest::foreground(url)
    } else {
        FetchImageRequest::background(url)
    }
    .with_cancel(cancel_token.inner.clone());
    let outcome = pipeline.inner.fetch(req).await?;
    let (hedge_launched, hedge_won) = match outcome.hedge {
        Some(diag) => (diag.hedge_launched, diag.winner == HedgeWinner::Hedge),
        None => (false, false),
    };
    Ok(ImageFetchOutcomeDto {
        path: outcome.path.to_string_lossy().into_owned(),
        bytes: outcome.bytes,
        from_cache: outcome.from_cache,
        route: outcome.route,
        hedge_launched,
        hedge_won,
    })
}

/// Attaches the pipeline-wide throttled progress stream (`IMG-02`).
pub fn image_pipeline_progress_stream(
    pipeline: &NativeImagePipeline,
    sink: StreamSink<ImageProgressDto>,
) -> Result<(), ImagePipelineFfiError> {
    if pipeline.inner.is_disposed() {
        return Err(ImagePipelineFfiError {
            kind: ImagePipelineErrorKindDto::Disposed,
            status_code: None,
            message: "image pipeline disposed".to_owned(),
        });
    }
    pipeline
        .inner
        .set_progress_listener(Some(Arc::new(move |url, received, total| {
            let _ = sink.add(ImageProgressDto {
                url: url.to_owned(),
                received,
                total,
            });
        })));
    Ok(())
}

/// Synchronous JSON-multiplexed control operations on [`NativeImagePipeline`].
#[frb(sync)]
pub fn image_pipeline_control_sync(
    pipeline: &NativeImagePipeline,
    request_json: String,
) -> Result<String, ImagePipelineFfiError> {
    let _rt = enter_runtime_if_needed();
    let req: Value = serde_json::from_str(&request_json)
        .map_err(|e| ImagePipelineFfiError::invalid(format!("invalid control JSON: {e}")))?;
    let op = req
        .get("op")
        .and_then(Value::as_str)
        .ok_or_else(|| ImagePipelineFfiError::invalid("missing op"))?;

    let resp = match op {
        "promote_url" => {
            let url = req_str(&req, "url")?;
            pipeline.inner.promote_url(url);
            json!({ "ok": true })
        }
        "watch_url" => {
            let url = req_str(&req, "url")?;
            let watching = req
                .get("watching")
                .and_then(Value::as_bool)
                .ok_or_else(|| ImagePipelineFfiError::invalid("missing watching"))?;
            pipeline.inner.set_url_watched(url, watching);
            json!({ "ok": true })
        }
        "cache_stats" => {
            let s = pipeline.inner.cache_stats();
            json!({
                "entryCount": s.entry_count,
                "totalBytes": s.total_bytes,
                "maxBytes": s.max_bytes,
                "scanning": s.scanning,
                "inFlight": s.in_flight,
                "queued": s.queued,
                "foregroundQueued": s.foreground_queued,
                "hedgesInUse": s.hedges_in_use,
            })
        }
        "set_image_mirror" => {
            let source = req.get("mirrorSource").and_then(Value::as_str);
            let spec = pipeline.inner.set_image_mirror(source);
            let extra_hosts: Vec<String> = spec.extra_hosts().into_iter().collect();
            json!({ "extraHosts": extra_hosts })
        }
        "set_bootstrap_no_sni" => {
            let enabled = req
                .get("enabled")
                .and_then(Value::as_bool)
                .ok_or_else(|| ImagePipelineFfiError::invalid("missing enabled"))?;
            pipeline.inner.set_bootstrap_no_sni_enabled(enabled);
            json!({ "ok": true })
        }
        "reseed_discovery" => {
            let id = req_str(&req, "networkIdentity")?;
            let disc = req
                .get("discovery")
                .filter(|v| !v.is_null())
                .map(parse_discovery_json);
            pipeline.inner.reseed_discovery(id, disc);
            json!({ "ok": true })
        }
        "reseed_proven_origins" => {
            let origins = req
                .get("origins")
                .filter(|v| !v.is_null())
                .and_then(parse_proven_origins_json);
            pipeline.inner.reseed_proven_origins(origins);
            json!({ "ok": true })
        }
        "on_network_changed" => {
            let id = req_str(&req, "networkIdentity")?;
            let bind_if_initial = req
                .get("bindIfInitial")
                .and_then(Value::as_bool)
                .unwrap_or(true);
            let rev = pipeline.inner.on_network_changed(id, bind_if_initial);
            json!({
                "revisionValue": rev.value,
                "networkIdentity": rev.network_identity,
            })
        }
        "sync_network_revision" => {
            let rev = pipeline.inner.sync_network_revision();
            json!({
                "revisionValue": rev.value,
                "networkIdentity": rev.network_identity,
            })
        }
        "on_idle" => {
            pipeline.inner.on_idle();
            json!({ "ok": true })
        }
        "route_snapshot" => {
            let hosts: BTreeMap<String, String> = pipeline
                .inner
                .policy()
                .effective_route_snapshot(None)
                .into_iter()
                .map(|(h, k)| (h, route_kind_name(k).to_owned()))
                .collect();
            let images: Vec<Value> = pipeline
                .inner
                .image_route_standings()
                .into_iter()
                .map(|st| {
                    json!({
                        "cloudflare": st.cloudflare,
                        "colo": st.colo,
                        "cost": st.cost,
                        "failureShare": st.failure_share,
                        "inUse": st.in_use,
                    })
                })
                .collect();
            json!({ "hosts": hosts, "images": images })
        }
        "drain_side_effects" => {
            let effects: Vec<Value> = pipeline
                .inner
                .drain_side_effects()
                .into_iter()
                .map(side_effect_to_json)
                .collect();
            json!({ "effects": effects })
        }
        "is_disposed" => json!({ "disposed": pipeline.inner.is_disposed() }),
        other => {
            #[cfg(debug_assertions)]
            if let Some(debug_resp) = debug_ops::try_control_sync(pipeline, other, &req)? {
                debug_resp
            } else {
                return Err(ImagePipelineFfiError::invalid(format!(
                    "unknown image_pipeline_control_sync op: {other}"
                )));
            }
            #[cfg(not(debug_assertions))]
            return Err(ImagePipelineFfiError::invalid(format!(
                "unknown image_pipeline_control_sync op: {other}"
            )));
        }
    };

    serde_json::to_string(&resp)
        .map_err(|e| ImagePipelineFfiError::invalid(format!("serialize error: {e}")))
}

/// Asynchronous JSON-multiplexed control operations on [`NativeImagePipeline`].
pub async fn image_pipeline_control_async(
    pipeline: &NativeImagePipeline,
    request_json: String,
) -> Result<String, ImagePipelineFfiError> {
    let req: Value = serde_json::from_str(&request_json)
        .map_err(|e| ImagePipelineFfiError::invalid(format!("invalid async control JSON: {e}")))?;
    let op = req
        .get("op")
        .and_then(Value::as_str)
        .ok_or_else(|| ImagePipelineFfiError::invalid("missing op"))?;

    let resp = match op {
        "peek_cached" => {
            let url = req_str(&req, "url")?;
            let await_mtime = req
                .get("awaitMtime")
                .and_then(Value::as_bool)
                .unwrap_or(false);
            let entry = pipeline.inner.cache().lookup_entry(url, await_mtime).await;
            match entry {
                Some((path, bytes)) => json!({
                    "path": path.to_string_lossy(),
                    "bytes": bytes,
                }),
                None => json!({ "path": Value::Null, "bytes": Value::Null }),
            }
        }
        "evict_url" => {
            let url = req_str(&req, "url")?;
            pipeline.inner.evict_url(url).await;
            json!({ "ok": true })
        }
        "clear_cache" => {
            pipeline
                .inner
                .clear_cache()
                .await
                .map_err(|e| ImagePipelineFfiError {
                    kind: ImagePipelineErrorKindDto::Cache,
                    status_code: None,
                    message: e.to_string(),
                })?;
            json!({ "ok": true })
        }
        "wait_cache_ready" => {
            pipeline.inner.wait_cache_ready().await;
            json!({ "ok": true })
        }
        "drain_side_effects" => {
            let effects: Vec<Value> = pipeline
                .inner
                .drain_side_effects()
                .into_iter()
                .map(side_effect_to_json)
                .collect();
            json!({ "effects": effects })
        }
        "on_idle" => {
            pipeline.inner.on_idle();
            json!({ "ok": true })
        }
        other => {
            #[cfg(debug_assertions)]
            if let Some(debug_resp) = debug_ops::try_control_async(pipeline, other, &req).await? {
                debug_resp
            } else {
                return Err(ImagePipelineFfiError::invalid(format!(
                    "unknown image_pipeline_control_async op: {other}"
                )));
            }
            #[cfg(not(debug_assertions))]
            return Err(ImagePipelineFfiError::invalid(format!(
                "unknown image_pipeline_control_async op: {other}"
            )));
        }
    };

    serde_json::to_string(&resp)
        .map_err(|e| ImagePipelineFfiError::invalid(format!("serialize error: {e}")))
}

/// Disposes pipeline-owned resources without disposing the shared
/// `Arc<ParfaitNetworkPolicy>`.
#[frb(sync)]
pub fn image_pipeline_dispose(pipeline: &NativeImagePipeline) {
    let _rt = enter_runtime_if_needed();
    pipeline.inner.set_progress_listener(None);
    pipeline.inner.dispose();
}

// ---------------------------------------------------------------------------
// JSON serialization & scripted FrontDiscovery / OriginRefresh runners
// ---------------------------------------------------------------------------

fn req_str<'a>(val: &'a Value, key: &str) -> Result<&'a str, ImagePipelineFfiError> {
    val.get(key)
        .and_then(Value::as_str)
        .ok_or_else(|| ImagePipelineFfiError::invalid(format!("missing {key}")))
}

fn extra_front_to_json(f: ExtraFront) -> Value {
    let mut obj = serde_json::Map::new();
    obj.insert("address".to_owned(), json!(f.address.to_string()));
    obj.insert("at".to_owned(), json!(f.at_ms));
    if let Some(worse) = f.worse_since_ms {
        obj.insert("worseSince".to_owned(), json!(worse));
    }
    Value::Object(obj)
}

fn discovery_to_json(d: ImageRouteDiscovery) -> Value {
    let fronts: Vec<Value> = d.fronts.into_iter().map(extra_front_to_json).collect();
    let rejected: serde_json::Map<String, Value> = d
        .rejected
        .into_iter()
        .map(|(ip, at)| (ip.to_string(), json!(at)))
        .collect();
    let colos: serde_json::Map<String, Value> = d
        .colos
        .into_iter()
        .map(|(ip, c)| (ip.to_string(), json!({ "colo": c.colo, "at": c.at_ms })))
        .collect();
    let mut obj = serde_json::Map::new();
    obj.insert("fronts".to_owned(), Value::Array(fronts));
    obj.insert("rejected".to_owned(), Value::Object(rejected));
    if let Some(last) = d.last_run_at_ms {
        obj.insert("lastRunAt".to_owned(), json!(last));
    }
    obj.insert("fruitless".to_owned(), json!(d.fruitless));
    obj.insert("colos".to_owned(), Value::Object(colos));
    Value::Object(obj)
}

fn proven_origins_to_json(p: ProvenOrigins) -> Value {
    json!({
        "addresses": p.addresses.into_iter().map(|ip| ip.to_string()).collect::<Vec<_>>(),
        "refreshedAt": p.refreshed_at_ms,
    })
}

fn side_effect_to_json(effect: ImagePipelineSideEffect) -> Value {
    match effect {
        ImagePipelineSideEffect::LearnedFastRoute { host, address } => json!({
            "kind": "learnedFastRoute",
            "host": host,
            "address": address.to_string(),
        }),
        ImagePipelineSideEffect::LearnedGroupKind {
            network_identity,
            group,
            kind,
        } => json!({
            "kind": "learnedGroupKind",
            "networkIdentity": network_identity,
            "group": group.as_str(),
            "routeKind": route_kind_name(kind),
        }),
        ImagePipelineSideEffect::ImageSample {
            network_identity,
            sample,
        } => json!({
            "kind": "imageSample",
            "networkIdentity": network_identity,
            "sample": {
                "candidate": sample.candidate,
                "cost": sample.cost,
                "failed": sample.failed,
                "at": sample.at_ms,
            }
        }),
        ImagePipelineSideEffect::ImageRangeNote {
            network_identity,
            candidate,
            served,
        } => json!({
            "kind": "imageRangeNote",
            "networkIdentity": network_identity,
            "candidate": candidate,
            "served": served,
        }),
        ImagePipelineSideEffect::ImageHostExhausted { host } => json!({
            "kind": "imageHostExhausted",
            "host": host,
        }),
        ImagePipelineSideEffect::RouteDiscoveryUpdated {
            network_identity,
            discovery,
        } => json!({
            "kind": "routeDiscoveryUpdated",
            "networkIdentity": network_identity,
            "discovery": discovery_to_json(discovery),
        }),
        ImagePipelineSideEffect::ProvenOriginsUpdated { origins } => json!({
            "kind": "provenOriginsUpdated",
            "origins": proven_origins_to_json(origins),
        }),
    }
}

fn parse_extra_fronts_json(val: &Value) -> Vec<ExtraFront> {
    let Some(arr) = val.as_array() else {
        return Vec::new();
    };
    arr.iter()
        .filter_map(|item| {
            let addr = item.get("address")?.as_str()?.parse::<IpAddr>().ok()?;
            let at_ms = item.get("at")?.as_i64()?;
            let worse_since_ms = item.get("worseSince").and_then(Value::as_i64);
            Some(ExtraFront {
                address: addr,
                at_ms,
                worse_since_ms,
            })
        })
        .collect()
}

fn parse_discovery_json(val: &Value) -> ImageRouteDiscovery {
    let Some(obj) = val.as_object() else {
        return ImageRouteDiscovery::initial();
    };
    let Some(fronts_val) = obj.get("fronts") else {
        return ImageRouteDiscovery::initial();
    };
    if !fronts_val.is_array() {
        return ImageRouteDiscovery::initial();
    }
    let fronts = parse_extra_fronts_json(fronts_val);
    let mut rejected = BTreeMap::new();
    if let Some(rej_map) = obj.get("rejected").and_then(Value::as_object) {
        for (k, v) in rej_map {
            if let (Ok(ip), Some(at)) = (k.parse::<IpAddr>(), v.as_i64()) {
                rejected.insert(ip, at);
            }
        }
    }
    let last_run_at_ms = obj.get("lastRunAt").and_then(Value::as_i64);
    let fruitless = obj.get("fruitless").and_then(Value::as_u64).unwrap_or(0) as u32;
    let mut colos = BTreeMap::new();
    if let Some(colo_map) = obj.get("colos").and_then(Value::as_object) {
        for (k, v) in colo_map {
            if let (Ok(ip), Some(colo), Some(at_ms)) = (
                k.parse::<IpAddr>(),
                v.get("colo").and_then(Value::as_str),
                v.get("at").and_then(Value::as_i64),
            ) {
                colos.insert(
                    ip,
                    FrontColo {
                        colo: colo.to_owned(),
                        at_ms,
                    },
                );
            }
        }
    }
    ImageRouteDiscovery {
        fronts,
        rejected,
        last_run_at_ms,
        fruitless,
        colos,
    }
}

fn parse_proven_origins_json(val: &Value) -> Option<ProvenOrigins> {
    let obj = val.as_object()?;
    let addrs_val = obj.get("addresses")?.as_array()?;
    let refreshed_at_ms = obj.get("refreshedAt")?.as_i64()?;
    let addresses: Vec<IpAddr> = addrs_val
        .iter()
        .filter_map(|v| v.as_str()?.parse::<IpAddr>().ok())
        .collect();
    Some(ProvenOrigins::new(addresses, refreshed_at_ms))
}

#[cfg(debug_assertions)]
mod debug_ops {
    use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
    use std::net::IpAddr;
    use std::sync::atomic::{AtomicI64, AtomicUsize, Ordering};
    use std::sync::{Arc, Mutex};
    use std::time::{Duration, SystemTime, UNIX_EPOCH};

    use parfait_core::net::scores::{ImageRouteSample, ImageRouteScore};
    use parfait_net::image_pipeline::{
        BoxFuture, CloudflarePrefixes, DiskImageCache, FrontDiscovery, FrontDiscoveryBackend,
        FrontDiscoveryRules, FrontProbeError, FrontProbeHttpResponse, ImageProgressThrottle,
        ImageRouteDiscovery, OriginRefresh, OriginRefreshBackend, ProvenOrigins, SeededFrontRng,
    };
    use serde::Deserialize;
    use serde_json::{json, Value};

    use super::{
        discovery_to_json, extra_front_to_json, parse_discovery_json, parse_extra_fronts_json,
        parse_proven_origins_json, proven_origins_to_json, req_str, ImagePipelineErrorKindDto,
        ImagePipelineFfiError, NativeImagePipeline,
    };

    pub(super) fn try_control_sync(
        pipeline: &NativeImagePipeline,
        op: &str,
        req: &Value,
    ) -> Result<Option<Value>, ImagePipelineFfiError> {
        let resp = match op {
            "key_for" => {
                let url = req_str(req, "url")?;
                json!({ "key": DiskImageCache::key_for(url) })
            }
            "set_clock_ms" => {
                let ms = req
                    .get("ms")
                    .and_then(Value::as_i64)
                    .ok_or_else(|| ImagePipelineFfiError::invalid("missing ms"))?;
                let Some(ref clk) = pipeline.clock_ms else {
                    return Err(ImagePipelineFfiError::invalid(
                        "pipeline was not initialized with initialClockMs",
                    ));
                };
                clk.store(ms, Ordering::Release);
                json!({ "ms": ms })
            }
            "advance_clock_ms" => {
                let delta = req
                    .get("deltaMs")
                    .and_then(Value::as_i64)
                    .ok_or_else(|| ImagePipelineFfiError::invalid("missing deltaMs"))?;
                let Some(ref clk) = pipeline.clock_ms else {
                    return Err(ImagePipelineFfiError::invalid(
                        "pipeline was not initialized with initialClockMs",
                    ));
                };
                let next = clk.fetch_add(delta, Ordering::AcqRel) + delta;
                json!({ "ms": next })
            }
            "progress_throttle_eval" => {
                let interval_ms = req.get("intervalMs").and_then(Value::as_u64);
                let mut throttle = match interval_ms {
                    Some(ms) => ImageProgressThrottle::new(Duration::from_millis(ms)),
                    None => ImageProgressThrottle::default(),
                };
                let events = req
                    .get("events")
                    .and_then(Value::as_array)
                    .ok_or_else(|| ImagePipelineFfiError::invalid("missing events"))?;
                let mut reports = Vec::with_capacity(events.len());
                for ev in events {
                    let arr = ev
                        .as_array()
                        .ok_or_else(|| ImagePipelineFfiError::invalid("event must be array"))?;
                    if arr.len() != 3 {
                        return Err(ImagePipelineFfiError::invalid(
                            "event must be [received, total, nowMs]",
                        ));
                    }
                    let received = arr[0]
                        .as_u64()
                        .ok_or_else(|| ImagePipelineFfiError::invalid("invalid received"))?;
                    let total = arr[1].as_u64();
                    let now_ms = arr[2]
                        .as_i64()
                        .ok_or_else(|| ImagePipelineFfiError::invalid("invalid nowMs"))?;
                    reports.push(throttle.should_report(received, total, now_ms));
                }
                json!({ "reports": reports })
            }
            "cloudflare_prefixes" => json!({ "all": CloudflarePrefixes::ALL_CIDRS }),
            "sample_cloudflare_prefixes" => {
                let seed = req
                    .get("seed")
                    .and_then(Value::as_u64)
                    .ok_or_else(|| ImagePipelineFfiError::invalid("missing seed"))?;
                let count = req
                    .get("count")
                    .and_then(Value::as_u64)
                    .ok_or_else(|| ImagePipelineFfiError::invalid("missing count"))?
                    as usize;
                let mut exclude = HashSet::new();
                if let Some(arr) = req.get("exclude").and_then(Value::as_array) {
                    for item in arr {
                        if let Some(ip) = item.as_str().and_then(|s| s.parse::<IpAddr>().ok()) {
                            exclude.insert(ip);
                        }
                    }
                }
                let mut rng = SeededFrontRng::new(seed);
                let addrs: Vec<String> = CloudflarePrefixes::sample(&mut rng, count, &exclude)
                    .into_iter()
                    .map(|ip| ip.to_string())
                    .collect();
                json!({ "addresses": addrs })
            }
            "front_discovery_due" => {
                let state = req
                    .get("discovery")
                    .map(parse_discovery_json)
                    .unwrap_or_else(ImageRouteDiscovery::initial);
                let loads = req.get("loads").and_then(Value::as_u64).unwrap_or(0) as u32;
                let scores = req.get("scores").map(parse_scores_json).unwrap_or_default();
                let now_ms = req
                    .get("nowMs")
                    .and_then(Value::as_i64)
                    .ok_or_else(|| ImagePipelineFfiError::invalid("missing nowMs"))?;
                let due = FrontDiscoveryRules::due(&state, loads, &scores, now_ms);
                json!({ "due": due })
            }
            "front_discovery_judge" => {
                let fronts = req
                    .get("fronts")
                    .map(parse_extra_fronts_json)
                    .unwrap_or_default();
                let scores = req.get("scores").map(parse_scores_json).unwrap_or_default();
                let now_ms = req
                    .get("nowMs")
                    .and_then(Value::as_i64)
                    .ok_or_else(|| ImagePipelineFfiError::invalid("missing nowMs"))?;
                let judged = FrontDiscoveryRules::judge(&fronts, &scores, now_ms);
                match judged {
                    None => json!({ "fronts": Value::Null }),
                    Some(list) => json!({
                        "fronts": list.into_iter().map(extra_front_to_json).collect::<Vec<_>>()
                    }),
                }
            }
            _ => return Ok(None),
        };
        Ok(Some(resp))
    }

    pub(super) async fn try_control_async(
        pipeline: &NativeImagePipeline,
        op: &str,
        req: &Value,
    ) -> Result<Option<Value>, ImagePipelineFfiError> {
        let resp = match op {
            "store_chunks" => {
                let url = req_str(req, "url")?;
                let chunks_val = req
                    .get("chunks")
                    .and_then(Value::as_array)
                    .ok_or_else(|| ImagePipelineFfiError::invalid("missing chunks"))?;
                let mut chunks = Vec::with_capacity(chunks_val.len());
                let mut total = 0u64;
                for c in chunks_val {
                    let arr = c.as_array().ok_or_else(|| {
                        ImagePipelineFfiError::invalid("chunk must be byte array")
                    })?;
                    let mut bytes = Vec::with_capacity(arr.len());
                    for b in arr {
                        let v = b
                            .as_u64()
                            .ok_or_else(|| ImagePipelineFfiError::invalid("invalid byte"))?;
                        bytes.push(v as u8);
                    }
                    total = total.saturating_add(bytes.len() as u64);
                    chunks.push(bytes);
                }
                let expected = req.get("expectedLength").and_then(Value::as_u64);
                let path = pipeline
                    .inner
                    .cache()
                    .store_chunks(url, chunks, expected)
                    .await
                    .map_err(|e| ImagePipelineFfiError {
                        kind: ImagePipelineErrorKindDto::Cache,
                        status_code: None,
                        message: e.to_string(),
                    })?;
                json!({
                    "path": path.to_string_lossy(),
                    "bytes": expected.unwrap_or(total),
                })
            }
            "front_discovery_settled" => {
                pipeline.inner.front_discovery_settled().await;
                json!({ "ok": true })
            }
            "origin_refresh_settled" => {
                pipeline.inner.origin_refresh_settled().await;
                json!({ "ok": true })
            }
            "simulate_front_discovery" => run_front_discovery_sim(req).await?,
            "simulate_origin_refresh" => run_origin_refresh_sim(req).await?,
            _ => return Ok(None),
        };
        Ok(Some(resp))
    }

    fn parse_scores_json(val: &Value) -> BTreeMap<String, ImageRouteScore> {
        let mut out = BTreeMap::new();
        let Some(map) = val.as_object() else {
            return out;
        };
        for (k, v) in map {
            if let (Some(cost), Some(weight), Some(failure_share), Some(at_ms)) = (
                v.get("cost").and_then(Value::as_f64),
                v.get("weight").and_then(Value::as_f64),
                v.get("failureShare").and_then(Value::as_f64),
                v.get("at").and_then(Value::as_i64),
            ) {
                let serves_ranges = v
                    .get("servesRanges")
                    .and_then(Value::as_bool)
                    .unwrap_or(true);
                out.insert(
                    k.clone(),
                    ImageRouteScore {
                        cost,
                        weight,
                        failure_share,
                        at_ms,
                        serves_ranges,
                    },
                );
            }
        }
        out
    }

    #[derive(Debug, Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct SimFrontSpec {
        colo: Option<String>,
        #[serde(default = "default_ok_status")]
        status: u16,
        #[serde(default)]
        headers_ms: u64,
        #[serde(default)]
        total_ms: Option<u64>,
        #[serde(default)]
        refused: bool,
        #[serde(default)]
        timeout: bool,
    }

    fn default_ok_status() -> u16 {
        200
    }

    #[derive(Debug, Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct SimFrontStep {
        kind: String,
        #[serde(default)]
        idle: Option<bool>,
        #[serde(default)]
        now_ms: Option<i64>,
        #[serde(default)]
        identity: Option<String>,
        #[serde(default)]
        candidate: Option<String>,
        #[serde(default)]
        failed: Option<bool>,
        #[serde(default)]
        cost: Option<f64>,
    }

    struct SimFrontBackend {
        identity: Mutex<String>,
        discovery: Mutex<ImageRouteDiscovery>,
        scores: Mutex<BTreeMap<String, ImageRouteScore>>,
        named: Vec<IpAddr>,
        specs: HashMap<IpAddr, SimFrontSpec>,
        paths: Mutex<HashMap<IpAddr, Vec<String>>>,
        updates: Mutex<Vec<(String, ImageRouteDiscovery)>>,
    }

    impl FrontDiscoveryBackend for SimFrontBackend {
        fn current_network_identity(&self) -> String {
            self.identity
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .clone()
        }

        fn image_route_discovery(&self) -> ImageRouteDiscovery {
            self.discovery
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .clone()
        }

        fn current_image_route_scores(&self) -> BTreeMap<String, ImageRouteScore> {
            self.scores
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .clone()
        }

        fn update_image_route_discovery(
            &self,
            network_identity: &str,
            discovery: ImageRouteDiscovery,
        ) {
            *self.discovery.lock().unwrap_or_else(|e| e.into_inner()) = discovery.clone();
            self.updates
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .push((network_identity.to_owned(), discovery));
        }

        fn image_fronts_named(&self) -> BoxFuture<'_, Option<Vec<IpAddr>>> {
            let named = self.named.clone();
            Box::pin(async move { Some(named) })
        }

        fn probe_get(
            &self,
            front: IpAddr,
            url: String,
            _max_bytes: usize,
            _cancel: parfait_net::CancellationToken,
        ) -> BoxFuture<'_, Result<FrontProbeHttpResponse, FrontProbeError>> {
            let path = url
                .split_once("://")
                .and_then(|(_, rest)| rest.find('/').map(|idx| rest[idx..].to_owned()))
                .unwrap_or_else(|| url.clone());
            self.paths
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .entry(front)
                .or_default()
                .push(path.clone());

            let spec = self.specs.get(&front);
            let result = match spec {
                None => Err(FrontProbeError::Failed("refused".to_owned())),
                Some(s) if s.refused => Err(FrontProbeError::Failed("refused".to_owned())),
                Some(s) if s.timeout => Err(FrontProbeError::Failed("timeout".to_owned())),
                Some(s) if path == "/cdn-cgi/trace" => {
                    let body = match &s.colo {
                        Some(colo) => format!("fl=1\ncolo={colo}\n").into_bytes(),
                        None => b"fl=1\n".to_vec(),
                    };
                    Ok(FrontProbeHttpResponse {
                        status_code: 200,
                        body,
                        headers_elapsed: Duration::from_millis(5),
                        total_elapsed: Duration::from_millis(10),
                    })
                }
                Some(s) => {
                    let headers_ms = s.headers_ms;
                    let total_ms = s.total_ms.unwrap_or(headers_ms);
                    Ok(FrontProbeHttpResponse {
                        status_code: s.status,
                        body: vec![0u8; 20 * 1024],
                        headers_elapsed: Duration::from_millis(headers_ms),
                        total_elapsed: Duration::from_millis(total_ms),
                    })
                }
            };
            Box::pin(async move { result })
        }
    }

    async fn run_front_discovery_sim(req: &Value) -> Result<Value, ImagePipelineFfiError> {
        let seed = req.get("seed").and_then(Value::as_u64).unwrap_or(3);
        let initial_identity = req_str(req, "identity")?.to_owned();
        let probe_url = req
            .get("probeUrl")
            .and_then(Value::as_str)
            .unwrap_or(FrontDiscoveryRules::FALLBACK_IMAGE_URL)
            .to_owned();
        let initial_now = req
            .get("nowMs")
            .and_then(Value::as_i64)
            .unwrap_or(1_700_000_000_000);
        let named: Vec<IpAddr> = req
            .get("namedFronts")
            .and_then(Value::as_array)
            .map(|arr| {
                arr.iter()
                    .filter_map(|v| v.as_str()?.parse::<IpAddr>().ok())
                    .collect()
            })
            .unwrap_or_default();
        let mut specs = HashMap::new();
        if let Some(map) = req.get("fronts").and_then(Value::as_object) {
            for (k, v) in map {
                let ip: IpAddr = k
                    .parse()
                    .map_err(|_| ImagePipelineFfiError::invalid(format!("invalid IP {k}")))?;
                let spec: SimFrontSpec = serde_json::from_value(v.clone()).map_err(|e| {
                    ImagePipelineFfiError::invalid(format!("invalid front spec: {e}"))
                })?;
                specs.insert(ip, spec);
            }
        }
        let scores = req.get("scores").map(parse_scores_json).unwrap_or_default();
        let steps: Vec<SimFrontStep> = req
            .get("steps")
            .cloned()
            .map(serde_json::from_value)
            .transpose()
            .map_err(|e| ImagePipelineFfiError::invalid(format!("invalid steps: {e}")))?
            .unwrap_or_default();

        let clock_ms = Arc::new(AtomicI64::new(initial_now));
        let idle_flag = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let backend = Arc::new(SimFrontBackend {
            identity: Mutex::new(initial_identity),
            discovery: Mutex::new(ImageRouteDiscovery::initial()),
            scores: Mutex::new(scores),
            named,
            specs,
            paths: Mutex::new(HashMap::new()),
            updates: Mutex::new(Vec::new()),
        });

        let idle_ref = Arc::clone(&idle_flag);
        let clock_ref = Arc::clone(&clock_ms);
        let fd = FrontDiscovery::with_options(
            Arc::clone(&backend),
            Arc::new(move || idle_ref.load(Ordering::Acquire)),
            Arc::new(move || probe_url.clone()),
            Box::new(SeededFrontRng::new(seed)),
            Arc::new(move || clock_ref.load(Ordering::Acquire)),
        );

        for step in steps {
            match step.kind.as_str() {
                "set_idle" => {
                    idle_flag.store(step.idle.unwrap_or(true), Ordering::Release);
                }
                "set_now" => {
                    if let Some(ms) = step.now_ms {
                        clock_ms.store(ms, Ordering::Release);
                    }
                }
                "set_identity" => {
                    if let Some(id) = step.identity {
                        *backend.identity.lock().unwrap_or_else(|e| e.into_inner()) = id.clone();
                        *backend.discovery.lock().unwrap_or_else(|e| e.into_inner()) =
                            ImageRouteDiscovery::initial();
                        fd.reset_for_network(&id);
                    }
                }
                "sample" => {
                    let id = step
                        .identity
                        .unwrap_or_else(|| backend.current_network_identity());
                    let cand = step.candidate.unwrap_or_default();
                    let failed = step.failed.unwrap_or(true);
                    let at_ms = clock_ms.load(Ordering::Acquire);
                    let sample = if failed {
                        ImageRouteSample::failure(cand.clone(), at_ms)
                    } else {
                        ImageRouteSample {
                            candidate: cand.clone(),
                            cost: step.cost.unwrap_or(1.0),
                            failed: false,
                            at_ms,
                        }
                    };
                    {
                        let mut sc = backend.scores.lock().unwrap_or_else(|e| e.into_inner());
                        let entry = sc.entry(cand).or_insert(ImageRouteScore {
                            cost: sample.cost,
                            weight: 0.0,
                            failure_share: 0.0,
                            at_ms,
                            serves_ranges: true,
                        });
                        entry.weight += 1.0;
                        entry.cost = sample.cost;
                        if failed {
                            entry.failure_share = 1.0;
                        }
                        entry.at_ms = at_ms;
                    }
                    fd.note_sample(&id, &sample);
                }
                "settle" => {
                    fd.settled().await;
                }
                other => {
                    return Err(ImagePipelineFfiError::invalid(format!(
                        "unknown sim front step: {other}"
                    )));
                }
            }
        }
        fd.settled().await;
        fd.close();

        let paths_map: serde_json::Map<String, Value> = backend
            .paths
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .iter()
            .map(|(ip, list)| (ip.to_string(), json!(list)))
            .collect();
        let updates: Vec<Value> = backend
            .updates
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .iter()
            .cloned()
            .map(|(id, d)| json!({ "identity": id, "discovery": discovery_to_json(d) }))
            .collect();
        let final_disc = backend.image_route_discovery();
        Ok(json!({
            "paths": paths_map,
            "updates": updates,
            "discovery": discovery_to_json(final_disc),
        }))
    }

    #[derive(Debug, Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct SimOriginStep {
        kind: String,
        #[serde(default)]
        idle: Option<bool>,
        #[serde(default)]
        now_ms: Option<i64>,
        #[serde(default)]
        pause_after_probes: Option<usize>,
    }

    struct SimOriginBackend {
        resolved: Vec<IpAddr>,
        ok_ips: HashSet<IpAddr>,
        resolve_calls: AtomicUsize,
        probed: Mutex<Vec<String>>,
        saved: Mutex<Option<ProvenOrigins>>,
        history: Mutex<Vec<ProvenOrigins>>,
        pause_after: Mutex<Option<usize>>,
        idle_flag: Arc<std::sync::atomic::AtomicBool>,
    }

    impl OriginRefreshBackend for SimOriginBackend {
        fn bootstrap_no_sni_enabled(&self) -> bool {
            true
        }

        fn proven_origins(&self) -> BoxFuture<'_, Option<ProvenOrigins>> {
            let cur = self.saved.lock().unwrap_or_else(|e| e.into_inner()).clone();
            Box::pin(async move { cur })
        }

        fn remember_proven_origins(&self, origins: ProvenOrigins) {
            *self.saved.lock().unwrap_or_else(|e| e.into_inner()) = Some(origins.clone());
            self.history
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .push(origins);
        }

        fn resolve_image_origins(&self) -> BoxFuture<'_, Result<Option<Vec<IpAddr>>, String>> {
            self.resolve_calls.fetch_add(1, Ordering::AcqRel);
            let ips = self.resolved.clone();
            Box::pin(async move { Ok(Some(ips)) })
        }

        fn probe_origin_image(
            &self,
            origin_ip: IpAddr,
            _url: String,
            _cancel: parfait_net::CancellationToken,
        ) -> BoxFuture<'_, bool> {
            let ok = self.ok_ips.contains(&origin_ip);
            let count = {
                let mut list = self.probed.lock().unwrap_or_else(|e| e.into_inner());
                list.push(origin_ip.to_string());
                list.len()
            };
            if self
                .pause_after
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .is_some_and(|n| count == n)
            {
                self.idle_flag.store(false, Ordering::Release);
            }
            Box::pin(async move { ok })
        }
    }

    async fn run_origin_refresh_sim(req: &Value) -> Result<Value, ImagePipelineFfiError> {
        let initial_now = req.get("nowMs").and_then(Value::as_i64).unwrap_or_else(|| {
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_millis() as i64)
                .unwrap_or(1_700_000_000_000)
        });
        let resolved: Vec<IpAddr> = req
            .get("resolved")
            .and_then(Value::as_array)
            .map(|arr| {
                arr.iter()
                    .filter_map(|v| v.as_str()?.parse::<IpAddr>().ok())
                    .collect()
            })
            .unwrap_or_default();
        let ok_ips: HashSet<IpAddr> = req
            .get("okIps")
            .and_then(Value::as_array)
            .map(|arr| {
                arr.iter()
                    .filter_map(|v| v.as_str()?.parse::<IpAddr>().ok())
                    .collect()
            })
            .unwrap_or_default();
        let initial_proven = req
            .get("initialProven")
            .filter(|v| !v.is_null())
            .and_then(parse_proven_origins_json);
        let steps: Vec<SimOriginStep> = req
            .get("steps")
            .cloned()
            .map(serde_json::from_value)
            .transpose()
            .map_err(|e| ImagePipelineFfiError::invalid(format!("invalid steps: {e}")))?
            .unwrap_or_default();

        let clock_ms = Arc::new(AtomicI64::new(initial_now));
        let idle_flag = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let backend = Arc::new(SimOriginBackend {
            resolved,
            ok_ips,
            resolve_calls: AtomicUsize::new(0),
            probed: Mutex::new(Vec::new()),
            saved: Mutex::new(initial_proven),
            history: Mutex::new(Vec::new()),
            pause_after: Mutex::new(None),
            idle_flag: Arc::clone(&idle_flag),
        });

        let idle_ref = Arc::clone(&idle_flag);
        let clock_ref = Arc::clone(&clock_ms);
        let mut refresh = OriginRefresh::with_clock(
            Arc::clone(&backend),
            Arc::new(move || idle_ref.load(Ordering::Acquire)),
            Arc::new(|| FrontDiscoveryRules::FALLBACK_IMAGE_URL.to_owned()),
            Arc::new(move || clock_ref.load(Ordering::Acquire)),
        );

        let mut snapshots = Vec::new();
        let sample = ImageRouteSample::failure("origin", initial_now);
        let mut queue = VecDeque::from(steps);
        while let Some(step) = queue.pop_front() {
            match step.kind.as_str() {
                "set_idle" => idle_flag.store(step.idle.unwrap_or(true), Ordering::Release),
                "set_now" => {
                    if let Some(ms) = step.now_ms {
                        clock_ms.store(ms, Ordering::Release);
                    }
                }
                "pause_after_probes" => {
                    *backend
                        .pause_after
                        .lock()
                        .unwrap_or_else(|e| e.into_inner()) = step.pause_after_probes;
                }
                "note_sample" => refresh.note_sample("unicom", &sample),
                "settle" => refresh.settled().await,
                "snapshot" => {
                    let saved = backend
                        .saved
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .clone();
                    let probed = backend
                        .probed
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .clone();
                    snapshots.push(json!({
                        "resolveCalls": backend.resolve_calls.load(Ordering::Acquire),
                        "probed": probed,
                        "saved": saved.map(proven_origins_to_json),
                    }));
                }
                "recreate" => {
                    refresh.close();
                    let idle_ref = Arc::clone(&idle_flag);
                    let clock_ref = Arc::clone(&clock_ms);
                    refresh = OriginRefresh::with_clock(
                        Arc::clone(&backend),
                        Arc::new(move || idle_ref.load(Ordering::Acquire)),
                        Arc::new(|| FrontDiscoveryRules::FALLBACK_IMAGE_URL.to_owned()),
                        Arc::new(move || clock_ref.load(Ordering::Acquire)),
                    );
                }
                other => {
                    return Err(ImagePipelineFfiError::invalid(format!(
                        "unknown sim origin step: {other}"
                    )));
                }
            }
        }
        refresh.settled().await;
        refresh.close();

        let saved = backend
            .saved
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone();
        let probed = backend
            .probed
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone();
        Ok(json!({
            "resolveCalls": backend.resolve_calls.load(Ordering::Acquire),
            "probed": probed,
            "saved": saved.map(proven_origins_to_json),
            "snapshots": snapshots,
        }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::policy::{
        policy_dispose, policy_doh_dispose, policy_doh_resolver_new, policy_new_with_doh,
    };

    /// Regression test: calling `#[frb(sync)]` image pipeline entry points
    /// directly from a non-Tokio OS thread (mirroring Android/Flutter UI
    /// isolate calls) must enter FRB's Tokio runtime and never abort with
    /// "there is no reactor running" during `on_idle` / `drain_side_effects`.
    #[test]
    fn sync_ffi_on_idle_and_drain_work_outside_tokio_runtime() {
        assert!(
            tokio::runtime::Handle::try_current().is_err(),
            "test must run outside any Tokio runtime"
        );
        let dir = std::env::temp_dir().join(format!(
            "parfait-ffi-sync-rt-{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap_or_default()
                .as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();

        let doh_cfg = json!({
            "endpointUrls": ["https://1.1.1.1/dns-query"],
            "echEndpointUrls": [],
            "hostOverrides": {},
            "blockedHosts": ["i.pximg.net"],
            "maxResponseBytes": 65536,
            "minTtlMs": 1000,
            "maxTtlMs": 60000,
            "requestTimeoutMs": 1000,
            "maxAddresses": 4,
            "endpointFailureWindowMs": 1000,
        })
        .to_string();
        let doh = policy_doh_resolver_new(doh_cfg).unwrap();

        let policy_cfg = json!({
            "extraImageHosts": [],
            "mode": "automatic",
            "revisionValue": 1,
            "networkIdentity": "wifi-sync-test",
            "echFrontHost": "i.pximg.net",
            "bootstrapNoSniEnabled": true,
            "localNetworkBlockedHosts": [],
            "maxDiagnosticEvents": 32,
            "imageHeadersTimeoutMs": 5000,
            "imageIdleTimeoutMs": 5000,
            "imageHeadersStallMs": 5000,
            "imageBodyStallMs": 5000,
        })
        .to_string();
        let policy = policy_new_with_doh(policy_cfg, &doh).unwrap();

        let pipe_cfg = json!({
            "cacheDir": dir.to_string_lossy(),
            "maxCacheBytes": 1024 * 1024,
            "deferredCacheScan": true,
            "bootstrapNoSniEnabled": true,
        })
        .to_string();
        let pipeline = image_pipeline_new(&policy, pipe_cfg).unwrap();

        // Both on_idle (triggers OriginRefresh / FrontDiscovery) and
        // drain_side_effects must succeed cleanly from a non-Tokio thread.
        let idle_resp = image_pipeline_control_sync(&pipeline, r#"{"op":"on_idle"}"#.to_owned())
            .expect("on_idle from non-Tokio thread must not fail");
        assert!(idle_resp.contains("\"ok\":true"));

        let drain_resp =
            image_pipeline_control_sync(&pipeline, r#"{"op":"drain_side_effects"}"#.to_owned())
                .expect("drain_side_effects from non-Tokio thread must not fail");
        assert!(drain_resp.contains("\"effects\""));

        image_pipeline_dispose(&pipeline);
        policy_dispose(&policy);
        policy_doh_dispose(&doh);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn image_pipeline_rebuild_with_policy_reuses_cache_and_preserves_local_network_blocked() {
        let dir = std::env::temp_dir().join(format!(
            "parfait-ffi-rebuild-cache-{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap_or_default()
                .as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();

        let doh_cfg = json!({
            "endpointUrls": ["https://1.1.1.1/dns-query"],
            "echEndpointUrls": [],
            "hostOverrides": {},
            "blockedHosts": ["i.pximg.net"],
            "maxResponseBytes": 65536,
            "minTtlMs": 1000,
            "maxTtlMs": 60000,
            "requestTimeoutMs": 1000,
            "maxAddresses": 4,
            "endpointFailureWindowMs": 1000,
        })
        .to_string();
        let doh = policy_doh_resolver_new(doh_cfg).unwrap();

        let policy_cfg = json!({
            "extraImageHosts": [],
            "mode": "automatic",
            "revisionValue": 1,
            "networkIdentity": "wifi-rebuild",
            "echFrontHost": "i.pximg.net",
            "bootstrapNoSniEnabled": true,
            "localNetworkBlockedHosts": [],
            "maxDiagnosticEvents": 32,
            "imageHeadersTimeoutMs": 5000,
            "imageIdleTimeoutMs": 5000,
            "imageHeadersStallMs": 5000,
            "imageBodyStallMs": 5000,
        })
        .to_string();
        let policy1 = policy_new_with_doh(policy_cfg.clone(), &doh).unwrap();
        let policy2 = policy_new_with_doh(policy_cfg, &doh).unwrap();

        let pipe_cfg = json!({
            "cacheDir": dir.to_string_lossy(),
            "maxCacheBytes": 1024 * 1024,
            "deferredCacheScan": true,
            "bootstrapNoSniEnabled": true,
        })
        .to_string();
        let old_pipeline = image_pipeline_new(&policy1, pipe_cfg.clone()).unwrap();
        let rebuilt = image_pipeline_rebuild_with_policy(&old_pipeline, &policy2, pipe_cfg)
            .expect("rebuild with new policy");
        assert!(
            rebuilt
                .inner
                .cache()
                .same_instance(old_pipeline.inner.cache()),
            "rebuilt pipeline must share the exact DiskImageCache instance"
        );

        let local_err = ImagePipelineFfiError::from(ImagePipelineError::Policy(
            parfait_net::policy::PolicyError::LocalNetworkBlocked("192.168.1.42".to_owned()),
        ));
        assert_eq!(
            local_err.kind,
            ImagePipelineErrorKindDto::LocalNetworkBlocked
        );
        assert_eq!(local_err.message, "192.168.1.42");

        image_pipeline_dispose(&rebuilt);
        image_pipeline_dispose(&old_pipeline);
        policy_dispose(&policy2);
        policy_dispose(&policy1);
        policy_doh_dispose(&doh);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
