//! Comprehensive behavioral parity tests for `parfait_net::image_pipeline`.
//!
//! Mirrors every scenario from:
//! - `test/disk_image_cache_test.dart`
//! - `test/image_fetch_scheduler_test.dart`
//! - `test/hedged_image_fetch_test.dart`
//!
//! Plus Rust-specific cancellation, disposal, and end-to-end cache+scheduler+hedge invariants.

use std::collections::{BTreeSet, HashMap};
use std::convert::Infallible;
use std::error::Error;
use std::fmt;
use std::fs;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::task::{Context, Poll};
use std::time::{Duration, SystemTime};

use bytes::Bytes;
use futures_util::{Stream, StreamExt};
use parfait_net::image_pipeline::{
    BoxFuture, CacheClock, DiskImageCache, HedgeBudget, HedgeConfig, HedgeWinner, HedgedFetchError,
    HedgedFetchOutcome, HedgedImageFetch, ImageAttemptBackend, ImageAttemptRequest,
    ImageAttemptResponse, ImageBodyStream, ImageCacheError, ImageFetchDropped, ImageFetchError,
    ImageFetchHandle, ImageFetchPriority, ImageFetchScheduler, ImageFlight, ImageRouteTrack,
    ImageStall, ImageStoreError, ImageStoreFn, LaneKind, LanePermitGate, SchedulerConfig,
};
use parfait_net::CancellationToken;
use tokio::sync::{mpsc, oneshot};

// ---------------------------------------------------------------------------
// Shared test helpers
// ---------------------------------------------------------------------------

static TEMP_SEQ: AtomicU64 = AtomicU64::new(0);

struct TestDir {
    path: PathBuf,
}

impl TestDir {
    fn new(prefix: &str) -> Self {
        let seq = TEMP_SEQ.fetch_add(1, Ordering::Relaxed);
        let path = std::env::temp_dir().join(format!("{prefix}-{}-{seq}", std::process::id()));
        let _ = fs::remove_dir_all(&path);
        fs::create_dir_all(&path).expect("create test temp dir");
        Self { path }
    }

    fn path(&self) -> &Path {
        &self.path
    }
}

impl Drop for TestDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.path);
        let _ = fs::remove_file(&self.path);
    }
}

fn pattern_bytes(seed: usize, size: usize) -> Vec<u8> {
    (0..size).map(|i| ((seed + i) % 251) as u8).collect()
}

async fn flush_tasks() {
    for _ in 0..16 {
        tokio::task::yield_now().await;
    }
}

async fn advance_and_flush(ms: u64) {
    // Match Dart `fakeAsync.elapse`: settle tasks already runnable at the current
    // virtual instant before advancing the clock, then settle newly woken tasks.
    flush_tasks().await;
    tokio::time::advance(Duration::from_millis(ms)).await;
    flush_tasks().await;
}

/// Stream wrapper that sets an `AtomicBool` on `Drop`, verifying that consumers
/// promptly cancel/release upstream connections on failure or superseding.
struct DropTrackingStream<E> {
    rx: mpsc::UnboundedReceiver<Result<Bytes, E>>,
    dropped: Arc<AtomicBool>,
}

impl<E> Drop for DropTrackingStream<E> {
    fn drop(&mut self) {
        self.dropped.store(true, Ordering::Release);
    }
}

impl<E> Stream for DropTrackingStream<E> {
    type Item = Result<Bytes, E>;

    fn poll_next(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<Option<Self::Item>> {
        self.rx.poll_recv(cx)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct TestErr(String);

impl TestErr {
    fn new(msg: impl Into<String>) -> Self {
        Self(msg.into())
    }
}

impl fmt::Display for TestErr {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl Error for TestErr {}

// ---------------------------------------------------------------------------
// 1. DiskImageCache parity tests (`test/disk_image_cache_test.dart`)
// ---------------------------------------------------------------------------

#[tokio::test]
async fn cache_miss_returns_none_and_stored_file_round_trips_bytes() {
    let dir = TestDir::new("parfait-dcache-rt");
    let cache = DiskImageCache::open(dir.path()).expect("open cache");
    let url = "https://i.pximg.net/img-master/img/1_p0_master1200.jpg";

    assert!(cache.lookup(url).await.is_none());

    let expected = pattern_bytes(7, 4096);
    let file = cache
        .store_bytes(url, expected.clone())
        .await
        .expect("store bytes");
    assert_eq!(fs::read(&file).unwrap(), expected);
    assert_eq!(file.parent().unwrap(), dir.path());
    assert_eq!(cache.total_bytes(), 4096);
    assert_eq!(cache.entry_count(), 1);

    let hit = cache.lookup(url).await.expect("cache hit");
    assert_eq!(fs::read(&hit).unwrap(), expected);
}

#[test]
fn cache_key_keeps_extension_matches_dart_sha1_vector_and_validates_pattern() {
    let url = "https://i.pximg.net/img-original/img/2020/01/01/00/00/01_p0.png";
    let key = DiskImageCache::key_for(url);
    // Exact cross-language parity with Dart `crypto` SHA-1 + `.png`.
    assert_eq!(key, "ce5f2ef030abbb02bb9d0803327121e3ad73c890.png");
    assert!(DiskImageCache::is_valid_key(&key));
    assert_eq!(DiskImageCache::key_for(url), key);

    let other = DiskImageCache::key_for(
        "https://i.pximg.net/c/540x540_70/img-master/img/1_p0_master1200.jpg",
    );
    assert_ne!(other, key);
    assert!(other.ends_with(".jpg"));
    assert!(DiskImageCache::is_valid_key(&other));

    // Query string stripped before extension check.
    let ico = DiskImageCache::key_for("https://i.pximg.net/favicon.ico?x=1");
    assert!(ico.ends_with(".ico"));
    assert!(DiskImageCache::is_valid_key(&ico));

    // Uppercase extension is lowercased; fragment stripped.
    let upper = DiskImageCache::key_for("https://i.pximg.net/img/pic.WEBP#hero");
    assert!(upper.ends_with(".webp"));

    // Extensionless, overly long (>5), trailing slash, or non-alnum suffix yields pure 40-hex hash.
    for raw in [
        "https://i.pximg.net/img/noext",
        "https://i.pximg.net/img/file.toolong",
        "https://i.pximg.net/img/file.jp_g",
        "https://i.pximg.net/img/file.jpg/",
        "https://i.pximg.net",
        "https://i.pximg.net/",
    ] {
        let k = DiskImageCache::key_for(raw);
        assert_eq!(k.len(), 40, "expected pure sha1 for {raw}, got {k}");
        assert!(DiskImageCache::is_valid_key(&k));
    }

    // Invalid cache filenames rejected.
    assert!(!DiskImageCache::is_valid_key("short.jpg"));
    assert!(!DiskImageCache::is_valid_key(
        "CE5F2EF030ABBB02BB9D0803327121E3AD73C890.png"
    ));
    assert!(!DiskImageCache::is_valid_key(
        "ce5f2ef030abbb02bb9d0803327121e3ad73c890.abcdef"
    ));
    assert!(!DiskImageCache::is_valid_key(
        "ce5f2ef030abbb02bb9d0803327121e3ad73c890.png.tmp-1"
    ));
}

#[tokio::test]
async fn cache_half_written_tmp_file_is_never_a_hit_and_is_swept_on_open() {
    let dir = TestDir::new("parfait-dcache-tmp");
    let cache = DiskImageCache::open(dir.path()).expect("open");
    let url = "https://i.pximg.net/a.jpg";
    let key = DiskImageCache::key_for(url);
    let tmp = dir.path().join(format!("{key}.tmp-1"));
    fs::write(&tmp, pattern_bytes(1, 100)).unwrap();

    assert!(cache.lookup(url).await.is_none());
    assert_eq!(cache.entry_count(), 0);

    let reopened = DiskImageCache::open(dir.path()).expect("reopen");
    assert!(!tmp.exists());
    assert_eq!(reopened.entry_count(), 0);
}

#[tokio::test]
async fn cache_body_shorter_or_longer_than_expected_length_is_not_committed() {
    let dir = TestDir::new("parfait-dcache-incomplete");
    let cache = DiskImageCache::open(dir.path()).expect("open");

    // Shorter than declared.
    let short_url = "https://i.pximg.net/short.jpg";
    let stream = futures_util::stream::iter(vec![
        Ok::<Bytes, Infallible>(Bytes::from(pattern_bytes(0, 50))),
        Ok(Bytes::from(pattern_bytes(1, 50))),
    ]);
    let err = cache
        .store(short_url, stream, Some(150))
        .await
        .expect_err("short body must fail");
    match err {
        ImageStoreError::Store(ImageCacheError::Incomplete {
            expected: 150,
            received: 100,
            ..
        }) => {}
        other => panic!("unexpected error: {other:?}"),
    }
    assert!(cache.lookup(short_url).await.is_none());
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 0);

    // Longer than declared.
    let long_url = "https://i.pximg.net/long.jpg";
    let stream = futures_util::stream::iter(vec![Ok::<Bytes, Infallible>(Bytes::from(
        pattern_bytes(2, 120),
    ))]);
    let err = cache
        .store(long_url, stream, Some(100))
        .await
        .expect_err("long body must fail");
    assert!(matches!(
        err,
        ImageStoreError::Store(ImageCacheError::Incomplete {
            expected: 100,
            received: 120,
            ..
        })
    ));
    assert!(cache.lookup(long_url).await.is_none());
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 0);
}

#[tokio::test]
async fn cache_directory_cleared_while_running_is_recreated_by_next_write() {
    let dir = TestDir::new("parfait-dcache-recreate");
    let cache = DiskImageCache::open(dir.path()).expect("open");
    fs::remove_dir_all(dir.path()).unwrap();

    let url = "https://i.pximg.net/after-clear.jpg";
    let expected = pattern_bytes(0, 10);
    let (tx, rx) = mpsc::unbounded_channel::<Result<Bytes, Infallible>>();
    let dropped = Arc::new(AtomicBool::new(false));
    let stream = DropTrackingStream { rx, dropped };

    let payload = expected.clone();
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_millis(20)).await;
        let _ = tx.send(Ok(Bytes::from(payload)));
    });

    cache
        .store(url, stream, Some(10))
        .await
        .expect("store recreates missing dir");
    let hit = cache.lookup(url).await.expect("cached hit");
    assert_eq!(fs::read(hit).unwrap(), expected);
}

#[tokio::test]
async fn cache_unwritable_directory_fails_alone_and_releases_body_stream() {
    let dir = TestDir::new("parfait-dcache-unwritable");
    let cache = DiskImageCache::open(dir.path()).expect("open");
    // Replace directory with a regular file so no temp file can be created under it.
    fs::remove_dir_all(dir.path()).unwrap();
    fs::write(dir.path(), b"").unwrap();

    let (tx, rx) = mpsc::unbounded_channel::<Result<Bytes, Infallible>>();
    let released = Arc::new(AtomicBool::new(false));
    let stream = DropTrackingStream {
        rx,
        dropped: Arc::clone(&released),
    };

    let res = cache
        .store("https://i.pximg.net/nowhere.jpg", stream, None)
        .await;
    assert!(matches!(
        res,
        Err(ImageStoreError::Store(ImageCacheError::Io(_)))
    ));
    assert!(released.load(Ordering::Acquire));
    // Sending after stream drop fails because receiver was released.
    assert!(tx.send(Ok(Bytes::from_static(b"late"))).is_err());
}

#[tokio::test]
async fn cache_oldest_entries_are_evicted_once_size_cap_exceeded() {
    let dir = TestDir::new("parfait-dcache-evict");
    let cache = DiskImageCache::open_with_options(dir.path(), 1000, None).expect("open");
    for i in 0..4 {
        cache
            .store_bytes(
                &format!("https://i.pximg.net/{i}.jpg"),
                pattern_bytes(i, 400),
            )
            .await
            .unwrap();
    }
    assert_eq!(cache.entry_count(), 2);
    assert!(cache.lookup("https://i.pximg.net/0.jpg").await.is_none());
    assert!(cache.lookup("https://i.pximg.net/1.jpg").await.is_none());
    assert!(cache.lookup("https://i.pximg.net/2.jpg").await.is_some());
    assert!(cache.lookup("https://i.pximg.net/3.jpg").await.is_some());
    assert_eq!(cache.total_bytes(), 800);
}

#[tokio::test]
async fn cache_lookup_refreshes_recency_so_read_entry_survives_eviction() {
    let dir = TestDir::new("parfait-dcache-lru");
    let cache = DiskImageCache::open_with_options(dir.path(), 1000, None).expect("open");
    cache
        .store_bytes("https://i.pximg.net/0.jpg", pattern_bytes(0, 400))
        .await
        .unwrap();
    cache
        .store_bytes("https://i.pximg.net/1.jpg", pattern_bytes(1, 400))
        .await
        .unwrap();

    // Reading 0 promotes it to most-recent; 1 becomes oldest.
    assert!(cache.lookup("https://i.pximg.net/0.jpg").await.is_some());

    cache
        .store_bytes("https://i.pximg.net/2.jpg", pattern_bytes(2, 400))
        .await
        .unwrap();

    assert!(cache.lookup("https://i.pximg.net/0.jpg").await.is_some());
    assert!(cache.lookup("https://i.pximg.net/1.jpg").await.is_none());
    assert!(cache.lookup("https://i.pximg.net/2.jpg").await.is_some());
}

#[tokio::test]
async fn cache_reopen_rebuilds_index_and_preserves_mtime_order_with_throttled_touch() {
    let dir = TestDir::new("parfait-dcache-mtime");
    // Start well ahead of OS wall clock so mtime touch moves cleanly forward on disk.
    let base = SystemTime::now() + Duration::from_secs(3600);
    let now_cell = Arc::new(Mutex::new(base));
    let clock: CacheClock = {
        let cell = Arc::clone(&now_cell);
        Arc::new(move || *cell.lock().unwrap())
    };

    let cache = DiskImageCache::open_with_options(
        dir.path(),
        DiskImageCache::DEFAULT_MAX_BYTES,
        Some(clock),
    )
    .expect("open");

    let old_path = cache
        .store_bytes("https://i.pximg.net/old.jpg", pattern_bytes(0, 300))
        .await
        .unwrap();
    cache
        .store_bytes("https://i.pximg.net/new.jpg", pattern_bytes(1, 300))
        .await
        .unwrap();

    let mtime_before = fs::metadata(&old_path).unwrap().modified().unwrap();

    // Lookup within 10-minute throttle window does NOT rewrite file mtime.
    *now_cell.lock().unwrap() = base + Duration::from_secs(5 * 60);
    assert!(cache.lookup("https://i.pximg.net/old.jpg").await.is_some());
    let mtime_throttled = fs::metadata(&old_path).unwrap().modified().unwrap();
    assert_eq!(mtime_throttled, mtime_before);

    // Lookup after >= 10 minutes touches file mtime so old.jpg survives post-restart cap check.
    *now_cell.lock().unwrap() = base + Duration::from_secs(60 * 60);
    assert!(cache.lookup("https://i.pximg.net/old.jpg").await.is_some());
    let mtime_touched = fs::metadata(&old_path).unwrap().modified().unwrap();
    assert!(mtime_touched > mtime_before);

    let reopened = DiskImageCache::open_with_options(dir.path(), 400, None).expect("reopen");
    assert_eq!(reopened.entry_count(), 1);
    assert_eq!(reopened.total_bytes(), 300);
    assert!(reopened
        .lookup("https://i.pximg.net/old.jpg")
        .await
        .is_some());
    assert!(reopened
        .lookup("https://i.pximg.net/new.jpg")
        .await
        .is_none());
}

#[tokio::test]
async fn cache_remove_deletes_file_frees_budget_and_is_idempotent() {
    let dir = TestDir::new("parfait-dcache-remove");
    let cache = DiskImageCache::open_with_options(dir.path(), 500, None).expect("open");
    let url = "https://i.pximg.net/a.jpg";
    let path = cache.store_bytes(url, pattern_bytes(0, 400)).await.unwrap();
    assert!(path.exists());

    cache.remove(url).await;
    assert!(!path.exists());
    assert!(cache.lookup(url).await.is_none());
    assert_eq!(cache.total_bytes(), 0);
    assert_eq!(cache.entry_count(), 0);

    // Idempotent second remove.
    cache.remove(url).await;
    assert_eq!(cache.total_bytes(), 0);
}

#[tokio::test]
async fn cache_open_creates_missing_nested_directory() {
    let root = TestDir::new("parfait-dcache-nested");
    let nested = root.path().join("nested/cache");
    assert!(!nested.exists());
    let cache = DiskImageCache::open(&nested).expect("open nested");
    assert!(nested.exists());
    cache
        .store_bytes("https://i.pximg.net/a.jpg", pattern_bytes(0, 10))
        .await
        .unwrap();
    assert!(cache.lookup("https://i.pximg.net/a.jpg").await.is_some());
}

#[tokio::test]
async fn cache_file_deleted_behind_index_misses_and_frees_budget() {
    let dir = TestDir::new("parfait-dcache-external-del");
    let cache = DiskImageCache::open(dir.path()).expect("open");
    let url = "https://i.pximg.net/a.jpg";
    let path = cache.store_bytes(url, pattern_bytes(0, 400)).await.unwrap();
    fs::remove_file(&path).unwrap();

    // Hot-path trusted lookup avoids stat() on indexed entries.
    assert_eq!(
        cache.lookup_entry_trusted(url, false).await,
        Some((path.clone(), 400))
    );
    // Verified lookup still detects external deletion and frees budget.
    assert!(cache.lookup(url).await.is_none());
    assert_eq!(cache.entry_count(), 0);
    assert_eq!(cache.total_bytes(), 0);
}

#[tokio::test]
async fn cache_batched_deferred_scan_and_clear_handle_more_than_one_batch() {
    let dir = TestDir::new("parfait-dcache-batch");
    let seed = DiskImageCache::open(dir.path()).expect("seed");
    for i in 0..80u32 {
        seed.store_bytes(&format!("https://i.pximg.net/batch/{i}.jpg"), vec![1u8; 32])
            .await
            .unwrap();
    }
    // Add a subdirectory and a stale .tmp file to verify file_type() filtering.
    fs::create_dir_all(dir.path().join("ignored_subdir")).unwrap();
    let stale_tmp = dir.path().join(format!(
        "{}.tmp-stale",
        DiskImageCache::key_for("https://i.pximg.net/t.jpg")
    ));
    fs::write(&stale_tmp, b"partial").unwrap();

    let deferred = DiskImageCache::open_deferred(dir.path()).expect("open deferred");
    deferred.finish_scan().await;
    assert_eq!(deferred.entry_count(), 80);
    assert_eq!(deferred.total_bytes(), 80 * 32);
    assert!(!stale_tmp.exists());
    assert!(dir.path().join("ignored_subdir").is_dir());

    deferred.clear().await.expect("clear");
    assert_eq!(deferred.entry_count(), 0);
    assert_eq!(deferred.total_bytes(), 0);
    assert!(dir.path().join("ignored_subdir").is_dir());
}

#[tokio::test]
async fn cache_buffered_multi_chunk_write_over_256kib_commits_exact_bytes() {
    let dir = TestDir::new("parfait-dcache-buf");
    let cache = DiskImageCache::open(dir.path()).expect("open");

    // 300 KiB across 30 x 10 KiB chunks exercises both a 256 KiB flush and a tail flush.
    let chunks: Vec<Bytes> = (0..30)
        .map(|i| Bytes::from(vec![(i & 0xff) as u8; 10 * 1024]))
        .collect();
    let expected: Vec<u8> = chunks.iter().flat_map(|c| c.iter().copied()).collect();
    let stream = futures_util::stream::iter(chunks.into_iter().map(Ok::<Bytes, Infallible>));

    let (path, written) = cache
        .store(
            "https://i.pximg.net/img-original/img/buffered.png",
            stream,
            Some(expected.len() as u64),
        )
        .await
        .expect("store buffered");
    assert_eq!(written, expected.len() as u64);
    assert_eq!(fs::metadata(&path).unwrap().len(), expected.len() as u64);
    assert_eq!(fs::read(&path).unwrap(), expected);
}

#[tokio::test]
async fn cache_open_deferred_keeps_active_tmp_files_and_avoids_double_counting_concurrent_lookups()
{
    let dir = TestDir::new("parfait-dcache-deferred");
    let url_a = "https://i.pximg.net/deferred-a.jpg";
    let url_b = "https://i.pximg.net/deferred-b.jpg";
    let bytes_a = pattern_bytes(3, 512);
    let bytes_b = pattern_bytes(9, 768);

    // Seed one committed entry and one stale interrupted .tmp file on disk.
    let seed = DiskImageCache::open(dir.path()).expect("seed open");
    seed.store_bytes(url_a, bytes_a.clone()).await.unwrap();
    let stale_tmp = dir
        .path()
        .join(format!("{}.tmp-0", DiskImageCache::key_for(url_b)));
    fs::write(&stale_tmp, pattern_bytes(1, 64)).unwrap();

    let cache = DiskImageCache::open_deferred(dir.path()).expect("open deferred");
    assert!(cache.is_scanning());

    let (tx, rx) = mpsc::unbounded_channel::<Result<Bytes, Infallible>>();
    let stream = DropTrackingStream {
        rx,
        dropped: Arc::new(AtomicBool::new(false)),
    };
    let cache_for_store = cache.clone();
    let bytes_b_len = bytes_b.len() as u64;
    let store_task = tokio::spawn(async move {
        cache_for_store
            .store(url_b, stream, Some(bytes_b_len))
            .await
    });

    // Push first chunk and wait until the active `.tmp-` file exists on disk.
    tx.send(Ok(Bytes::copy_from_slice(&bytes_b[..256])))
        .unwrap();
    for _ in 0..200 {
        let has_active_tmp = fs::read_dir(dir.path())
            .unwrap()
            .filter_map(Result::ok)
            .any(|e| {
                let p = e.path();
                p != stale_tmp && e.file_name().to_str().is_some_and(|n| n.contains(".tmp-"))
            });
        if has_active_tmp {
            break;
        }
        tokio::time::sleep(Duration::from_millis(5)).await;
    }

    // Concurrently probe url_a twice and run finish_scan while url_b is streaming.
    let (hit1, hit2, ()) = tokio::join!(
        cache.lookup_entry(url_a, true),
        cache.lookup_entry(url_a, false),
        cache.finish_scan(),
    );
    assert_eq!(hit1.map(|(_, len)| len), Some(bytes_a.len() as u64));
    assert_eq!(hit2.map(|(_, len)| len), Some(bytes_a.len() as u64));
    assert!(!stale_tmp.exists());
    assert!(!cache.is_scanning());

    // Finish streaming url_b: its active .tmp file must have survived the scan.
    tx.send(Ok(Bytes::copy_from_slice(&bytes_b[256..])))
        .unwrap();
    drop(tx);
    let (stored_b, stored_b_len) = store_task.await.unwrap().expect("store b succeeds");
    assert_eq!(stored_b_len, bytes_b.len() as u64);
    assert_eq!(fs::read(&stored_b).unwrap(), bytes_b);
    assert_eq!(cache.entry_count(), 2);
    assert_eq!(cache.total_bytes(), (bytes_a.len() + bytes_b.len()) as u64);
}

#[tokio::test]
async fn cache_open_deferred_respects_removed_during_scan_tombstone() {
    let dir = TestDir::new("parfait-dcache-tombstone");
    let url_a = "https://i.pximg.net/remove-me.jpg";
    let url_b = "https://i.pximg.net/keep-me.jpg";

    let seed = DiskImageCache::open(dir.path()).expect("seed");
    seed.store_bytes(url_a, pattern_bytes(1, 200))
        .await
        .unwrap();
    seed.store_bytes(url_b, pattern_bytes(2, 300))
        .await
        .unwrap();

    let cache = DiskImageCache::open_deferred(dir.path()).expect("open deferred");
    cache.remove(url_a).await;
    assert!(cache.lookup(url_a).await.is_none());

    cache.finish_scan().await;
    cache.scan_complete().await;

    assert!(cache.lookup(url_a).await.is_none());
    assert!(cache.lookup(url_b).await.is_some());
    assert_eq!(cache.entry_count(), 1);
    assert_eq!(cache.total_bytes(), 300);
}

#[tokio::test]
async fn cache_overwrite_existing_url_updates_total_bytes_without_double_counting() {
    let dir = TestDir::new("parfait-dcache-overwrite");
    let cache = DiskImageCache::open(dir.path()).expect("open");
    let url = "https://i.pximg.net/same.jpg";

    cache.store_bytes(url, pattern_bytes(1, 500)).await.unwrap();
    assert_eq!(cache.total_bytes(), 500);
    assert_eq!(cache.entry_count(), 1);

    cache.store_bytes(url, pattern_bytes(2, 120)).await.unwrap();
    assert_eq!(cache.total_bytes(), 120);
    assert_eq!(cache.entry_count(), 1);
    let path = cache.lookup(url).await.unwrap();
    assert_eq!(fs::read(path).unwrap(), pattern_bytes(2, 120));
}

// ---------------------------------------------------------------------------
// 2. LanePermitGate & ImageFetchScheduler parity tests
//    (`test/image_fetch_scheduler_test.dart`)
// ---------------------------------------------------------------------------

#[tokio::test]
async fn lane_permit_gate_fifo_drop_and_take_invariants() {
    let mut gate = LanePermitGate::new(LaneKind::Background, 1);
    let rx1 = gate.acquire("u1");
    let rx2 = gate.acquire("u2");
    let rx3 = gate.acquire("u3");
    assert_eq!(gate.in_flight(), 1);
    assert_eq!(gate.queued(), 2);
    assert_eq!(rx1.await.unwrap(), Ok(LaneKind::Background));

    // Take u2 out of the queue and promote/drop it without holding a slot.
    let waiter2 = gate.take("u2").expect("u2 queued");
    assert_eq!(waiter2.url(), "u2");
    assert_eq!(gate.queued(), 1);
    LanePermitGate::drop_waiter(waiter2);
    assert_eq!(rx2.await.unwrap(), Err(ImageFetchDropped::new("u2")));

    // Releasing passes slot directly to u3 when wanted.
    gate.release_with(|u| u == "u3");
    assert_eq!(gate.in_flight(), 1);
    assert_eq!(gate.queued(), 0);
    assert_eq!(rx3.await.unwrap(), Ok(LaneKind::Background));

    gate.release();
    assert_eq!(gate.in_flight(), 0);
}

type PendingExecutions = Arc<Mutex<HashMap<String, Vec<oneshot::Sender<Result<String, TestErr>>>>>>;

struct SchedulerHarness {
    scheduler: ImageFetchScheduler<String, TestErr>,
    started: Arc<Mutex<Vec<String>>>,
    pending: PendingExecutions,
    flights: Arc<Mutex<Vec<ImageFlight>>>,
}

impl SchedulerHarness {
    fn new(foreground: usize, background: usize) -> Self {
        let started = Arc::new(Mutex::new(Vec::new()));
        let pending: PendingExecutions = Arc::new(Mutex::new(HashMap::new()));
        let flights = Arc::new(Mutex::new(Vec::new()));

        let s_started = Arc::clone(&started);
        let s_pending = Arc::clone(&pending);
        let s_flights = Arc::clone(&flights);

        let scheduler = ImageFetchScheduler::with_config(
            SchedulerConfig {
                foreground_slots: foreground,
                background_slots: background,
                abortable: Arc::new(|url| url.starts_with("original")),
                ..SchedulerConfig::default()
            },
            Arc::new(move |url, flight| {
                let s_started = Arc::clone(&s_started);
                let s_pending = Arc::clone(&s_pending);
                let s_flights = Arc::clone(&s_flights);
                Box::pin(async move {
                    s_started.lock().unwrap().push(url.clone());
                    let (tx, rx) = oneshot::channel();
                    s_pending.lock().unwrap().entry(url).or_default().push(tx);
                    s_flights.lock().unwrap().push(flight);
                    rx.await.unwrap_or_else(|_| Err(TestErr::new("dropped")))
                })
            }),
        );

        Self {
            scheduler,
            started,
            pending,
            flights,
        }
    }

    fn fg(&self, id: u64, url: &str) -> ImageFetchHandle<String, TestErr> {
        self.scheduler
            .submit(id, url, ImageFetchPriority::Foreground)
    }

    fn bg(&self, id: u64, url: &str) -> ImageFetchHandle<String, TestErr> {
        self.scheduler
            .submit(id, url, ImageFetchPriority::Background)
    }

    fn started(&self) -> Vec<String> {
        self.started.lock().unwrap().clone()
    }

    fn flights(&self) -> Vec<ImageFlight> {
        self.flights.lock().unwrap().clone()
    }

    fn finish(&self, url: &str, value: &str) {
        let tx = self
            .pending
            .lock()
            .unwrap()
            .get_mut(url)
            .and_then(|q| (!q.is_empty()).then(|| q.remove(0)))
            .unwrap_or_else(|| panic!("no pending execution for {url}"));
        let _ = tx.send(Ok(value.to_owned()));
    }

    fn fail(&self, url: &str, msg: &str) {
        let tx = self
            .pending
            .lock()
            .unwrap()
            .get_mut(url)
            .and_then(|q| (!q.is_empty()).then(|| q.remove(0)))
            .unwrap_or_else(|| panic!("no pending execution for {url}"));
        let _ = tx.send(Err(TestErr::new(msg)));
    }
}

#[tokio::test(start_paused = true)]
async fn scheduler_same_url_requests_share_one_flight_and_result() {
    let h = SchedulerHarness::new(8, 2);
    let a = h.bg(1, "a");
    let b = h.bg(2, "a");
    flush_tasks().await;
    assert_eq!(h.started(), vec!["a"]);

    h.finish("a", "bytes");
    assert_eq!(a.await.unwrap(), "bytes");
    assert_eq!(b.await.unwrap(), "bytes");
}

#[tokio::test(start_paused = true)]
async fn scheduler_lane_caps_hold_and_finished_transfer_admits_next_waiter() {
    let h = SchedulerHarness::new(2, 1);
    let _f1 = h.fg(1, "f1");
    let _f2 = h.fg(2, "f2");
    let _f3 = h.fg(3, "f3");
    let _b1 = h.bg(4, "b1");
    let _b2 = h.bg(5, "b2");
    flush_tasks().await;

    assert_eq!(h.started(), vec!["f1", "f2", "b1"]);
    assert_eq!(h.scheduler.in_flight(), 3);
    assert_eq!(h.scheduler.queued(), 2);

    h.finish("b1", "ok");
    flush_tasks().await;
    assert_eq!(h.started().last().map(String::as_str), Some("b2"));

    h.finish("f1", "ok");
    flush_tasks().await;
    assert_eq!(h.started().last().map(String::as_str), Some("f3"));
}

#[tokio::test(start_paused = true)]
async fn scheduler_foreground_interest_promotes_queued_background_fetch_and_returns_slot_to_foreground(
) {
    let h = SchedulerHarness::new(1, 1);
    let _bg = h.bg(1, "bg");
    let _fg = h.fg(2, "fg");
    let queued = h.bg(3, "warm");
    flush_tasks().await;
    assert!(!h.started().contains(&"warm".to_owned()));

    // A visible request promotes "warm" onto foreground, overtaking bg2.
    let _bg2 = h.bg(4, "bg2");
    let visible = h.fg(5, "warm");
    flush_tasks().await;
    assert!(!h.started().contains(&"warm".to_owned()));
    assert_eq!(h.scheduler.foreground_queued(), 1);
    assert_eq!(h.scheduler.background_queued(), 1);

    h.finish("fg", "ok");
    flush_tasks().await;
    assert_eq!(h.started().last().map(String::as_str), Some("warm"));

    // Promoted waiter must report background() == false.
    assert!(!h.flights().last().unwrap().background());

    h.finish("warm", "ok");
    flush_tasks().await;
    assert_eq!(queued.await.unwrap(), "ok");
    assert_eq!(visible.await.unwrap(), "ok");

    // Slot returned to foreground, NOT background: bg2 still waits for bg.
    assert!(!h.started().contains(&"bg2".to_owned()));
    assert_eq!(h.scheduler.foreground_in_flight(), 0);
    assert_eq!(h.scheduler.background_in_flight(), 1);

    h.finish("bg", "ok");
    flush_tasks().await;
    assert_eq!(h.started().last().map(String::as_str), Some("bg2"));
}

#[tokio::test(start_paused = true)]
async fn scheduler_promote_url_moves_queued_background_fetch_to_foreground() {
    let h = SchedulerHarness::new(1, 1);
    let _bg = h.bg(1, "bg");
    let _fg = h.fg(2, "fg");
    let warm = h.bg(3, "warm");
    flush_tasks().await;
    assert_eq!(h.scheduler.background_queued(), 1);
    assert_eq!(h.scheduler.foreground_queued(), 0);

    h.scheduler.promote_url("warm");
    assert_eq!(h.scheduler.background_queued(), 0);
    assert_eq!(h.scheduler.foreground_queued(), 1);

    h.finish("fg", "ok");
    flush_tasks().await;
    assert_eq!(h.started().last().map(String::as_str), Some("warm"));
    h.finish("warm", "promoted");
    assert_eq!(warm.await.unwrap(), "promoted");
}

#[tokio::test(start_paused = true)]
async fn scheduler_cancelled_queued_request_drops_after_grace_window() {
    let h = SchedulerHarness::new(1, 1);
    let _fg = h.fg(1, "fg");
    let _bg = h.bg(2, "bg");
    let dead = h.bg(3, "warm");
    flush_tasks().await;

    // Caller fails immediately on cancel, while queue slot is held during grace.
    h.scheduler.cancel(3);
    assert!(matches!(
        dead.await,
        Err(ImageFetchError::Dropped { ref url }) if url == "warm"
    ));
    assert_eq!(h.scheduler.queued(), 1);

    advance_and_flush(500).await;
    assert_eq!(h.scheduler.queued(), 0);
    assert!(!h.started().contains(&"warm".to_owned()));

    let _next = h.bg(4, "next");
    flush_tasks().await;
    assert_eq!(h.scheduler.queued(), 1);
    h.finish("bg", "ok");
    flush_tasks().await;
    assert_eq!(h.started().last().map(String::as_str), Some("next"));
}

#[tokio::test(start_paused = true)]
async fn scheduler_resubmitted_inside_grace_keeps_queue_position() {
    let h = SchedulerHarness::new(0, 1);
    let _bg = h.bg(1, "bg");
    let gone = h.bg(2, "warm");
    let _after = h.bg(9, "after");
    flush_tasks().await;

    h.scheduler.cancel(2);
    assert!(matches!(gone.await, Err(ImageFetchError::Dropped { .. })));

    // Re-submitted inside the 500ms grace window: keeps its spot ahead of "after".
    let reborn = h.bg(3, "warm");
    advance_and_flush(500).await;
    assert_eq!(h.scheduler.queued(), 2);

    h.finish("bg", "ok");
    flush_tasks().await;
    assert_eq!(h.started().last().map(String::as_str), Some("warm"));
    h.finish("warm", "ok");
    assert_eq!(reborn.await.unwrap(), "ok");
}

#[tokio::test(start_paused = true)]
async fn scheduler_streaming_transfer_is_not_interrupted_by_cancel() {
    let h = SchedulerHarness::new(1, 1);
    let streaming = h.fg(1, "fg");
    flush_tasks().await;
    assert_eq!(h.started(), vec!["fg"]);

    h.scheduler.cancel(1);
    assert!(matches!(
        streaming.await,
        Err(ImageFetchError::Dropped { ref url }) if url == "fg"
    ));

    advance_and_flush(1000).await;
    assert_eq!(h.scheduler.in_flight(), 1);
    assert!(!h.flights()[0].is_cancelled());

    h.finish("fg", "ok");
    flush_tasks().await;
    assert_eq!(h.scheduler.in_flight(), 0);
}

#[tokio::test(start_paused = true)]
async fn scheduler_streaming_transfer_stalls_then_unwanted_stops_and_admits_next() {
    for leave_first in [false, true] {
        let h = SchedulerHarness::new(1, 2);
        let _a = h.fg(1, "a");
        let _b = h.fg(2, "b");
        flush_tasks().await;
        let flight = h.flights()[0].clone();

        if leave_first {
            h.scheduler.cancel(1);
            assert!(!flight.is_cancelled());
            flight.set_stalled(true);
        } else {
            flight.set_stalled(true);
            assert!(!flight.is_cancelled());
            h.scheduler.cancel(1);
        }
        assert!(flight.is_cancelled());

        // Asked again immediately: starts a fresh flight instead of joining the ending one.
        let _a2 = h.fg(3, "a");
        h.fail("a", "aborted");
        flush_tasks().await;
        assert_eq!(h.started(), vec!["a", "b"]);

        h.finish("b", "ok");
        flush_tasks().await;
        assert_eq!(h.started(), vec!["a", "b", "a"]);
    }
}

#[tokio::test(start_paused = true)]
async fn scheduler_stall_cleared_lets_transfer_run_on_after_cancel() {
    let h = SchedulerHarness::new(8, 2);
    let _a = h.fg(1, "a");
    flush_tasks().await;
    let flight = h.flights()[0].clone();
    flight.set_stalled(true);
    flight.set_stalled(false);

    h.scheduler.cancel(1);
    assert!(!flight.is_cancelled());
}

#[tokio::test(start_paused = true)]
async fn scheduler_foreground_joining_streaming_flight_is_seen_and_triggers_on_seen() {
    let h = SchedulerHarness::new(8, 2);
    let _bg = h.bg(1, "a");
    flush_tasks().await;
    let flight = h.flights()[0].clone();
    let seen_hits = Arc::new(AtomicU64::new(0));
    let hits_clone = Arc::clone(&seen_hits);
    flight.set_on_seen(Some(Arc::new(move || {
        hits_clone.fetch_add(1, Ordering::Relaxed);
    })));
    assert!(flight.background());
    assert!(!flight.seen());

    let _fg = h.fg(2, "a");
    assert_eq!(seen_hits.load(Ordering::Relaxed), 1);
    assert!(flight.seen());

    h.scheduler.cancel(2);
    assert!(!flight.seen());
}

#[tokio::test(start_paused = true)]
async fn scheduler_abortable_original_stops_when_last_interest_leaves_and_runs_when_shared() {
    let h = SchedulerHarness::new(8, 2);
    let _a = h.fg(1, "original");
    let _b = h.fg(2, "original");
    flush_tasks().await;
    let first = h.flights()[0].clone();

    h.scheduler.cancel(1);
    assert!(!first.is_cancelled());
    h.scheduler.cancel(2);
    assert!(first.is_cancelled());

    // Swiped back at once: a fresh flight, not the ending one.
    let back = h.fg(3, "original");
    h.fail("original", "aborted");
    flush_tasks().await;
    assert_eq!(h.started(), vec!["original", "original"]);
    assert!(!h.flights().last().unwrap().is_cancelled());

    h.finish("original", "ok");
    assert_eq!(back.await.unwrap(), "ok");
    assert_eq!(h.scheduler.in_flight(), 0);
}

#[tokio::test(start_paused = true)]
async fn scheduler_cancel_after_result_is_noop_and_later_request_starts_fresh_flight() {
    let h = SchedulerHarness::new(8, 2);
    let done = h.fg(1, "a");
    flush_tasks().await;
    h.finish("a", "bytes");
    assert_eq!(done.await.unwrap(), "bytes");

    // Late cancel must be a no-op.
    h.scheduler.cancel(1);
    flush_tasks().await;

    let _second = h.fg(2, "a");
    flush_tasks().await;
    assert_eq!(h.started(), vec!["a", "a"]);
}

#[tokio::test(start_paused = true)]
async fn scheduler_execute_error_fans_out_to_every_interest() {
    let h = SchedulerHarness::new(8, 2);
    let a = h.fg(1, "x");
    let b = h.fg(2, "x");
    flush_tasks().await;

    h.fail("x", "boom");
    let err_a = a.await.expect_err("a fails");
    let err_b = b.await.expect_err("b fails");
    assert!(matches!(err_a, ImageFetchError::Failed(e) if e.0 == "boom"));
    assert!(matches!(err_b, ImageFetchError::Failed(e) if e.0 == "boom"));
    assert_eq!(h.scheduler.in_flight(), 0);
}

#[tokio::test(start_paused = true)]
async fn scheduler_queued_unwanted_fetch_is_dropped_at_its_turn() {
    let h = SchedulerHarness::new(0, 1);
    let _bg = h.bg(1, "bg");
    let dead = h.bg(2, "warm");
    flush_tasks().await;

    h.scheduler.cancel(2);
    assert!(matches!(dead.await, Err(ImageFetchError::Dropped { .. })));

    h.finish("bg", "ok");
    flush_tasks().await;
    assert!(!h.started().contains(&"warm".to_owned()));

    let _next = h.bg(3, "next");
    flush_tasks().await;
    assert_eq!(h.started().last().map(String::as_str), Some("next"));
}

#[tokio::test(start_paused = true)]
async fn scheduler_immediate_resubmit_after_queued_drop_starts_fresh_flight_and_succeeds() {
    // Path A: waiter dropped at its turn inside release_lane_locked.
    let h = SchedulerHarness::new(0, 1);
    let bg = h.bg(1, "bg");
    let dead = h.bg(2, "warm");
    flush_tasks().await;

    h.scheduler.cancel(2);
    assert!(matches!(dead.await, Err(ImageFetchError::Dropped { .. })));

    // Finish "bg" and await ONLY `bg`'s handle so `release_lane_locked` has just
    // dropped "warm"'s waiter without waiting for "warm"'s old `run_fetch` task.
    h.finish("bg", "ok");
    assert_eq!(bg.await.unwrap(), "ok");

    // Re-submitting immediately (no yield) must create a fresh flight, not hit a zombie entry.
    let fresh = h.bg(3, "warm");
    flush_tasks().await;
    assert_eq!(h.started(), vec!["bg", "warm"]);
    h.finish("warm", "fresh-turn");
    assert_eq!(fresh.await.unwrap(), "fresh-turn");

    // Path B: waiter dropped by cancel-grace timer inside drop_queued_if_unwanted.
    let bg2 = h.bg(10, "bg2");
    let dead2 = h.bg(11, "warm2");
    flush_tasks().await;

    h.scheduler.cancel(11);
    assert!(matches!(dead2.await, Err(ImageFetchError::Dropped { .. })));

    // Advance to the 500ms grace deadline and yield just until the grace-timer
    // task runs `drop_queued_if_unwanted` (before the woken old `run_fetch` runs).
    flush_tasks().await;
    tokio::time::advance(Duration::from_millis(500)).await;
    for _ in 0..8 {
        if h.scheduler.queued() == 0 {
            break;
        }
        tokio::task::yield_now().await;
    }
    assert_eq!(h.scheduler.queued(), 0);

    let fresh2 = h.bg(12, "warm2");
    assert_eq!(h.scheduler.queued(), 1);
    h.finish("bg2", "ok");
    assert_eq!(bg2.await.unwrap(), "ok");
    flush_tasks().await;
    assert_eq!(h.started().last().map(String::as_str), Some("warm2"));
    h.finish("warm2", "fresh-grace");
    assert_eq!(fresh2.await.unwrap(), "fresh-grace");
}

#[tokio::test(start_paused = true)]
async fn scheduler_dispose_cancels_streaming_drops_queued_and_rejects_future_submits() {
    let h = SchedulerHarness::new(1, 0);
    let live = h.fg(1, "live");
    let queued = h.fg(2, "queued");
    flush_tasks().await;
    let flight = h.flights()[0].clone();
    assert_eq!(h.scheduler.in_flight(), 1);
    assert_eq!(h.scheduler.queued(), 1);

    h.scheduler.dispose();
    assert!(flight.is_cancelled());
    assert!(matches!(live.await, Err(ImageFetchError::Disposed)));
    assert!(matches!(queued.await, Err(ImageFetchError::Disposed)));

    // Future submits fail immediately with Disposed.
    let after = h.fg(3, "after");
    assert!(matches!(after.await, Err(ImageFetchError::Disposed)));
}

// ---------------------------------------------------------------------------
// 3. HedgedImageFetch parity tests (`test/hedged_image_fetch_test.dart`)
// ---------------------------------------------------------------------------

type MockHeadersSender = oneshot::Sender<Result<ImageAttemptResponse<TestErr>, TestErr>>;
type ProgressLog = Arc<Mutex<Vec<(u64, Option<u64>)>>>;

struct MockSend {
    track: ImageRouteTrack,
    cancel: CancellationToken,
    is_hedge: bool,
    headers_tx: Mutex<Option<MockHeadersSender>>,
    body_tx: Mutex<Option<mpsc::UnboundedSender<Result<Bytes, TestErr>>>>,
    stream_dropped: Arc<AtomicBool>,
}

impl MockSend {
    fn answer(&self, status: u16, length: Option<u64>) {
        let (body_tx, body_rx) = mpsc::unbounded_channel();
        *self.body_tx.lock().unwrap() = Some(body_tx);
        let stream: ImageBodyStream<TestErr> = Box::pin(DropTrackingStream {
            rx: body_rx,
            dropped: Arc::clone(&self.stream_dropped),
        });
        let resp = ImageAttemptResponse {
            status_code: status,
            content_length: length,
            route: None,
            body: stream,
        };
        let tx = self.headers_tx.lock().unwrap().take();
        if let Some(tx) = tx {
            let _ = tx.send(Ok(resp));
        }
    }

    fn answer_ok(&self) {
        self.answer(200, Some(4));
    }

    fn fail_headers(&self, msg: &str) {
        let tx = self.headers_tx.lock().unwrap().take();
        if let Some(tx) = tx {
            let _ = tx.send(Err(TestErr::new(msg)));
        }
    }

    fn send(&self, bytes: &[u8]) {
        if let Some(ref tx) = *self.body_tx.lock().unwrap() {
            let _ = tx.send(Ok(Bytes::copy_from_slice(bytes)));
        }
    }

    fn fail_body(&self, msg: &str) {
        if let Some(ref tx) = *self.body_tx.lock().unwrap() {
            let _ = tx.send(Err(TestErr::new(msg)));
        }
    }

    fn finish(&self) {
        self.body_tx.lock().unwrap().take();
    }

    fn aborted(&self) -> bool {
        self.cancel.is_cancelled()
    }

    fn stream_dropped(&self) -> bool {
        self.stream_dropped.load(Ordering::Acquire)
    }
}

struct MockBackend {
    sends: Arc<Mutex<HashMap<String, Vec<Arc<MockSend>>>>>,
    record_routes: bool,
}

impl MockBackend {
    fn new(record_routes: bool) -> Self {
        Self {
            sends: Arc::new(Mutex::new(HashMap::new())),
            record_routes,
        }
    }

    fn sends_for(&self, url: &str) -> Vec<Arc<MockSend>> {
        self.sends
            .lock()
            .unwrap()
            .get(url)
            .cloned()
            .unwrap_or_default()
    }
}

impl ImageAttemptBackend for MockBackend {
    type Error = TestErr;

    fn send(
        &self,
        request: ImageAttemptRequest,
    ) -> BoxFuture<'_, Result<ImageAttemptResponse<Self::Error>, Self::Error>> {
        let sends = Arc::clone(&self.sends);
        let record_routes = self.record_routes;
        Box::pin(async move {
            if record_routes {
                request
                    .track
                    .record_sent(if request.is_hedge { "other" } else { "first" });
            }
            let (headers_tx, headers_rx) = oneshot::channel();
            let mock = Arc::new(MockSend {
                track: request.track.clone(),
                cancel: request.cancel.clone(),
                is_hedge: request.is_hedge,
                headers_tx: Mutex::new(Some(headers_tx)),
                body_tx: Mutex::new(None),
                stream_dropped: Arc::new(AtomicBool::new(false)),
            });
            sends
                .lock()
                .unwrap()
                .entry(request.url)
                .or_default()
                .push(mock);

            tokio::select! {
                biased;
                _ = request.cancel.cancelled() => Err(TestErr::new("aborted")),
                res = headers_rx => res.unwrap_or_else(|_| Err(TestErr::new("dropped"))),
            }
        })
    }
}

type HedgeFetchResult =
    Result<HedgedFetchOutcome<Vec<u8>>, ImageFetchError<HedgedFetchError<TestErr, TestErr>>>;

struct HedgeWorker {
    budget: HedgeBudget,
    backend: Arc<MockBackend>,
    scheduler: ImageFetchScheduler<HedgedFetchOutcome<Vec<u8>>, HedgedFetchError<TestErr, TestErr>>,
    stored: Arc<Mutex<Vec<Vec<u8>>>>,
    progress: ProgressLog,
}

impl HedgeWorker {
    fn new() -> Self {
        Self::with_options(ImageStall::MAX_HEDGES, true, HedgeConfig::default())
    }

    fn with_options(hedges: usize, record_routes: bool, config: HedgeConfig) -> Self {
        let budget = HedgeBudget::new(hedges);
        let backend = Arc::new(MockBackend::new(record_routes));
        let stored: Arc<Mutex<Vec<Vec<u8>>>> = Arc::new(Mutex::new(Vec::new()));
        let progress: ProgressLog = Arc::new(Mutex::new(Vec::new()));

        let b_budget = budget.clone();
        let b_backend = Arc::clone(&backend);
        let b_stored = Arc::clone(&stored);
        let b_progress = Arc::clone(&progress);

        let scheduler = ImageFetchScheduler::new(Arc::new(move |url, flight| {
            let budget = b_budget.clone();
            let backend = Arc::clone(&b_backend);
            let stored = Arc::clone(&b_stored);
            let progress = Arc::clone(&b_progress);
            Box::pin(async move {
                let store_vec = Arc::clone(&stored);
                let store_fn: ImageStoreFn<Vec<u8>, TestErr, TestErr> =
                    Arc::new(move |mut body, _len| {
                        let store_vec = Arc::clone(&store_vec);
                        Box::pin(async move {
                            let mut out = Vec::new();
                            while let Some(item) = body.next().await {
                                let chunk = item.map_err(ImageStoreError::Stream)?;
                                out.extend_from_slice(&chunk);
                                // Simulate async disk write pause.
                                tokio::task::yield_now().await;
                            }
                            store_vec.lock().unwrap().push(out.clone());
                            Ok(out)
                        })
                    });

                let progress_vec = Arc::clone(&progress);
                HedgedImageFetch::new(url, flight, budget, backend, store_fn)
                    .with_config(config)
                    .with_progress(Arc::new(move |received, total| {
                        progress_vec.lock().unwrap().push((received, total));
                    }))
                    .run()
                    .await
            })
        }));

        Self {
            budget,
            backend,
            scheduler,
            stored,
            progress,
        }
    }

    async fn fetch(
        &self,
        url: &str,
        id: u64,
        priority: ImageFetchPriority,
    ) -> ImageFetchHandle<HedgedFetchOutcome<Vec<u8>>, HedgedFetchError<TestErr, TestErr>> {
        let handle = self.scheduler.submit(id, url, priority);
        flush_tasks().await;
        handle
    }

    fn sends(&self, url: &str) -> Vec<Arc<MockSend>> {
        self.backend.sends_for(url)
    }

    fn stored(&self) -> Vec<Vec<u8>> {
        self.stored.lock().unwrap().clone()
    }

    fn progress(&self) -> Vec<(u64, Option<u64>)> {
        self.progress.lock().unwrap().clone()
    }
}

#[tokio::test(start_paused = true)]
async fn hedge_stalled_after_first_bytes_hedges_at_2s_and_stores_second_body_once() {
    let worker = HedgeWorker::new();
    let result = worker.fetch("a", 1, ImageFetchPriority::Foreground).await;
    let first = worker.sends("a")[0].clone();
    first.answer_ok();
    first.send(&[1, 2]);
    advance_and_flush(1900).await;
    assert_eq!(worker.sends("a").len(), 1);

    advance_and_flush(200).await;
    let sends = worker.sends("a");
    assert_eq!(sends.len(), 2);
    let hedge = sends[1].clone();
    assert!(hedge.is_hedge);
    assert_eq!(hedge.track.avoid(), &BTreeSet::from(["first".to_owned()]));

    hedge.answer_ok();
    hedge.send(&[1, 2, 3, 4]);
    hedge.finish();

    let outcome = result.await.expect("hedge wins");
    assert_eq!(outcome.value, vec![1, 2, 3, 4]);
    assert_eq!(outcome.diagnostics.winner, HedgeWinner::Hedge);
    assert!(outcome.diagnostics.stalled);
    assert!(outcome.diagnostics.hedge_launched);
    assert_eq!(outcome.diagnostics.primary_routes, vec!["first"]);
    assert_eq!(outcome.diagnostics.hedge_routes, vec!["other"]);
    assert_eq!(worker.stored(), vec![vec![1, 2, 3, 4]]);
    assert!(first.aborted());
    assert!(first.stream_dropped());
    assert_eq!(worker.budget.in_use(), 0);
}

#[tokio::test(start_paused = true)]
async fn hedge_first_send_finishing_stops_hedge_and_releases_budget() {
    let worker = HedgeWorker::new();
    let result = worker.fetch("a", 1, ImageFetchPriority::Foreground).await;
    let first = worker.sends("a")[0].clone();
    first.answer_ok();
    first.send(&[1, 2]);
    advance_and_flush(2100).await;

    let hedge = worker.sends("a")[1].clone();
    hedge.answer_ok();
    hedge.send(&[1]);
    flush_tasks().await;

    first.send(&[3, 4]);
    first.finish();

    let outcome = result.await.expect("primary wins");
    assert_eq!(outcome.value, vec![1, 2, 3, 4]);
    assert_eq!(outcome.diagnostics.winner, HedgeWinner::Primary);
    assert!(outcome.diagnostics.hedge_launched);
    assert_eq!(worker.stored().len(), 1);
    assert!(hedge.aborted());
    assert!(hedge.stream_dropped());
    assert_eq!(worker.budget.in_use(), 0);
}

#[tokio::test(start_paused = true)]
async fn hedge_headers_at_2400ms_are_in_time_without_hedging() {
    let worker = HedgeWorker::new();
    let result = worker.fetch("a", 1, ImageFetchPriority::Foreground).await;
    advance_and_flush(2400).await;
    let first = worker.sends("a")[0].clone();
    first.answer_ok();
    first.send(&[1, 2, 3, 4]);
    first.finish();

    let outcome = result.await.expect("primary finishes on time");
    assert_eq!(outcome.value, vec![1, 2, 3, 4]);
    assert_eq!(worker.sends("a").len(), 1);
    assert!(!outcome.diagnostics.hedge_launched);
    assert!(!outcome.diagnostics.stalled);
}

#[tokio::test(start_paused = true)]
async fn hedge_no_headers_after_2500ms_dispatches_hedge() {
    let worker = HedgeWorker::new();
    let result = worker.fetch("a", 1, ImageFetchPriority::Foreground).await;
    advance_and_flush(2500).await;
    assert_eq!(worker.sends("a").len(), 2);

    let first = worker.sends("a")[0].clone();
    first.answer_ok();
    first.send(&[1, 2, 3, 4]);
    first.finish();

    let outcome = result.await.expect("primary succeeds after hedge launched");
    assert_eq!(outcome.value, vec![1, 2, 3, 4]);
    assert_eq!(worker.sends("a").len(), 2);
    assert!(outcome.diagnostics.hedge_launched);
    assert_eq!(worker.budget.in_use(), 0);
}

#[tokio::test(start_paused = true)]
async fn hedge_fourth_stalled_image_is_not_hedged_over_budget_cap() {
    let worker = HedgeWorker::new();
    let mut handles = Vec::new();
    for (i, url) in ["a", "b", "c", "d"].into_iter().enumerate() {
        handles.push(
            worker
                .fetch(url, i as u64 + 1, ImageFetchPriority::Foreground)
                .await,
        );
        worker.sends(url)[0].answer_ok();
    }
    advance_and_flush(2100).await;

    let counts: Vec<usize> = ["a", "b", "c", "d"]
        .into_iter()
        .map(|u| worker.sends(u).len())
        .collect();
    assert_eq!(counts, vec![2, 2, 2, 1]);
    assert_eq!(worker.budget.in_use(), 3);
    worker.scheduler.dispose();
    drop(handles);
}

#[tokio::test(start_paused = true)]
async fn hedge_prefetch_hedges_only_once_foreground_request_joins() {
    let worker = HedgeWorker::new();
    let _bg = worker.fetch("a", 1, ImageFetchPriority::Background).await;
    worker.sends("a")[0].answer_ok();
    advance_and_flush(5000).await;
    assert_eq!(worker.sends("a").len(), 1);

    let _fg = worker.fetch("a", 2, ImageFetchPriority::Foreground).await;
    assert_eq!(worker.sends("a").len(), 2);
    worker.scheduler.dispose();
}

#[tokio::test(start_paused = true)]
async fn hedge_failure_no_other_route_503_or_too_large_ends_alone_and_primary_succeeds() {
    enum HedgeFailureCase {
        NoOtherRoute,
        Http503,
        DeclaredTooLarge,
        StreamedTooLarge,
    }

    for case in [
        HedgeFailureCase::NoOtherRoute,
        HedgeFailureCase::Http503,
        HedgeFailureCase::DeclaredTooLarge,
        HedgeFailureCase::StreamedTooLarge,
    ] {
        // Use a small max_hedge_bytes (64 bytes) for the streamed-overflow case to stay fast.
        let config = match case {
            HedgeFailureCase::StreamedTooLarge => HedgeConfig {
                max_hedge_bytes: 64,
                ..HedgeConfig::default()
            },
            _ => HedgeConfig::default(),
        };
        let worker = HedgeWorker::with_options(ImageStall::MAX_HEDGES, true, config);
        let result = worker.fetch("a", 1, ImageFetchPriority::Foreground).await;
        let first = worker.sends("a")[0].clone();
        first.answer_ok();
        first.send(&[1, 2]);
        advance_and_flush(2100).await;

        let hedge = worker.sends("a")[1].clone();
        match case {
            HedgeFailureCase::NoOtherRoute => hedge.fail_headers("NoOtherImageRoute"),
            HedgeFailureCase::Http503 => hedge.answer(503, None),
            HedgeFailureCase::DeclaredTooLarge => {
                hedge.answer(200, Some((ImageStall::MAX_HEDGE_BYTES + 1) as u64))
            }
            HedgeFailureCase::StreamedTooLarge => {
                hedge.answer(200, None);
                hedge.send(&[0u8; 40]);
                hedge.send(&[0u8; 40]);
            }
        }
        flush_tasks().await;
        assert_eq!(worker.budget.in_use(), 0);

        first.send(&[3, 4]);
        first.finish();
        let outcome = result.await.expect("primary completes cleanly");
        assert_eq!(outcome.value, vec![1, 2, 3, 4]);
        assert_eq!(outcome.diagnostics.winner, HedgeWinner::Primary);
    }
}

#[tokio::test(start_paused = true)]
async fn hedge_truncated_or_oversized_eof_does_not_abort_healthy_primary() {
    for bad_payload in [&[1u8, 2][..], &[1u8, 2, 3, 4, 5][..]] {
        let worker = HedgeWorker::new();
        let result = worker.fetch("a", 1, ImageFetchPriority::Foreground).await;
        let first = worker.sends("a")[0].clone();
        first.answer(200, Some(4));
        first.send(&[1, 2]);
        advance_and_flush(2100).await;

        let hedge = worker.sends("a")[1].clone();
        hedge.answer(200, Some(4));
        hedge.send(bad_payload);
        hedge.finish();
        flush_tasks().await;

        // Bad hedge length must fail silently without aborting primary or leaking budget.
        assert!(!first.aborted());
        assert!(!first.stream_dropped());
        assert_eq!(worker.budget.in_use(), 0);

        first.send(&[3, 4]);
        first.finish();
        let outcome = result.await.expect("healthy primary still wins");
        assert_eq!(outcome.value, vec![1, 2, 3, 4]);
        assert_eq!(outcome.diagnostics.winner, HedgeWinner::Primary);
        assert_eq!(worker.stored(), vec![vec![1, 2, 3, 4]]);
    }
}

#[tokio::test(start_paused = true)]
async fn hedge_both_sends_failing_returns_primary_error_when_hedge_fails_first() {
    let worker = HedgeWorker::new();
    let result = worker.fetch("a", 1, ImageFetchPriority::Foreground).await;
    let first = worker.sends("a")[0].clone();
    first.answer(404, Some(4));
    advance_and_flush(2600).await;
    // Primary is still draining its 404 body when the hedge goes out.
    assert_eq!(worker.sends("a").len(), 2);

    worker.sends("a")[1].fail_headers("reset");
    flush_tasks().await;
    first.finish();

    let err: HedgeFetchResult = result.await;
    assert!(matches!(
        err,
        Err(ImageFetchError::Failed(ref inner))
            if matches!(inner.as_ref(), HedgedFetchError::HttpStatus { status_code: 404 })
    ));
    assert_eq!(worker.budget.in_use(), 0);
}

#[tokio::test(start_paused = true)]
async fn hedge_both_sends_failing_returns_primary_error_when_primary_fails_first() {
    let worker = HedgeWorker::new();
    let result = worker.fetch("a", 1, ImageFetchPriority::Foreground).await;
    let first = worker.sends("a")[0].clone();
    first.answer_ok();
    first.send(&[1]);
    advance_and_flush(2100).await;
    assert_eq!(worker.sends("a").len(), 2);

    // Primary fails mid-body while hedge is still running.
    first.fail_body("primary-reset");
    flush_tasks().await;

    // Hedge also fails: primary's error must surface, not hedge's.
    worker.sends("a")[1].fail_headers("hedge-timeout");
    let err = result.await;
    assert!(matches!(
        err,
        Err(ImageFetchError::Failed(ref inner))
            if matches!(inner.as_ref(), HedgedFetchError::Backend(e) if e.0 == "primary-reset")
    ));
    assert_eq!(worker.budget.in_use(), 0);
}

#[tokio::test(start_paused = true)]
async fn hedge_primary_fails_while_hedge_running_and_hedge_wins() {
    let worker = HedgeWorker::new();
    let result = worker.fetch("a", 1, ImageFetchPriority::Foreground).await;
    let first = worker.sends("a")[0].clone();
    first.answer_ok();
    first.send(&[1]);
    advance_and_flush(2100).await;
    let hedge = worker.sends("a")[1].clone();

    first.fail_body("primary-reset");
    flush_tasks().await;

    hedge.answer_ok();
    hedge.send(&[9, 8, 7, 6]);
    hedge.finish();

    let outcome = result.await.expect("hedge rescues failed primary");
    assert_eq!(outcome.value, vec![9, 8, 7, 6]);
    assert_eq!(outcome.diagnostics.winner, HedgeWinner::Hedge);
    assert_eq!(worker.budget.in_use(), 0);
}

#[tokio::test(start_paused = true)]
async fn hedge_progress_follows_further_of_two_sends() {
    let worker = HedgeWorker::new();
    let _result = worker.fetch("a", 1, ImageFetchPriority::Foreground).await;
    let first = worker.sends("a")[0].clone();
    first.answer_ok();
    first.send(&[1]);
    advance_and_flush(2100).await;

    let hedge = worker.sends("a")[1].clone();
    hedge.answer_ok();
    hedge.send(&[1]);
    hedge.send(&[2, 3]);
    flush_tasks().await;

    assert_eq!(worker.progress(), vec![(1, Some(4)), (3, Some(4))]);
    worker.scheduler.dispose();
}

#[tokio::test(start_paused = true)]
async fn hedge_stalled_image_nobody_wants_is_aborted_without_hedging() {
    let worker = HedgeWorker::new();
    let result = worker.fetch("a", 1, ImageFetchPriority::Foreground).await;
    let first = worker.sends("a")[0].clone();
    first.answer_ok();
    first.send(&[1]);
    flush_tasks().await;

    worker.scheduler.cancel(1);
    assert!(matches!(result.await, Err(ImageFetchError::Dropped { .. })));
    assert!(!first.aborted());

    advance_and_flush(2100).await;
    assert!(first.aborted());
    assert_eq!(worker.sends("a").len(), 1);
    assert_eq!(worker.scheduler.in_flight(), 0);
}

#[tokio::test(start_paused = true)]
async fn hedge_lazy_monotonic_timer_resets_across_chunk_bursts_and_stalls_on_time() {
    let worker = HedgeWorker::new();
    let _result = worker.fetch("a", 1, ImageFetchPriority::Foreground).await;
    let first = worker.sends("a")[0].clone();
    first.answer(200, None);
    flush_tasks().await;

    for i in 0u8..6 {
        advance_and_flush(800).await;
        first.send(&[i]);
        flush_tasks().await;
    }
    // Still active after 4.8s because chunks kept arriving < 2s apart.
    assert_eq!(worker.sends("a").len(), 1);

    advance_and_flush(2000).await;
    assert_eq!(worker.sends("a").len(), 2);
    worker.scheduler.dispose();
}

#[tokio::test(start_paused = true)]
async fn hedge_mirror_with_empty_sent_track_never_hedges() {
    let worker = HedgeWorker::with_options(ImageStall::MAX_HEDGES, false, HedgeConfig::default());
    let _result = worker.fetch("a", 1, ImageFetchPriority::Foreground).await;
    let first = worker.sends("a")[0].clone();
    first.answer_ok();
    first.send(&[1]);
    advance_and_flush(5000).await;

    assert_eq!(worker.sends("a").len(), 1);
    assert_eq!(worker.budget.in_use(), 0);
    worker.scheduler.dispose();
}

// ---------------------------------------------------------------------------
// 4. End-to-end integration: DiskImageCache + ImageFetchScheduler + HedgedImageFetch
// ---------------------------------------------------------------------------

#[tokio::test(start_paused = true)]
async fn pipeline_end_to_end_cache_scheduler_and_hedge_winner_commits_cleanly_without_stray_tmp() {
    let dir = TestDir::new("parfait-pipeline-e2e");
    let cache = DiskImageCache::open(dir.path()).expect("open cache");
    let budget = HedgeBudget::default();
    let backend = Arc::new(MockBackend::new(true));

    let exec_cache = cache.clone();
    let exec_budget = budget.clone();
    let exec_backend = Arc::clone(&backend);

    let scheduler: ImageFetchScheduler<
        HedgedFetchOutcome<PathBuf>,
        HedgedFetchError<TestErr, ImageCacheError>,
    > = ImageFetchScheduler::new(Arc::new(move |url, flight| {
        let cache = exec_cache.clone();
        let budget = exec_budget.clone();
        let backend = Arc::clone(&exec_backend);
        Box::pin(async move {
            let store_cache = cache.clone();
            let store_url = url.clone();
            let store_fn: ImageStoreFn<PathBuf, TestErr, ImageCacheError> =
                Arc::new(move |body, expected_len| {
                    let store_cache = store_cache.clone();
                    let store_url = store_url.clone();
                    Box::pin(async move {
                        store_cache
                            .store(&store_url, body, expected_len)
                            .await
                            .map(|(path, _)| path)
                    })
                });
            HedgedImageFetch::new(url, flight, budget, backend, store_fn)
                .run()
                .await
        })
    }));

    let url = "https://i.pximg.net/img-master/img/999_p0_master1200.jpg";
    let expected = pattern_bytes(42, 2048);

    // Coalesce two foreground callers onto the same flight.
    let h1 = scheduler.submit(1, url, ImageFetchPriority::Foreground);
    let h2 = scheduler.submit(2, url, ImageFetchPriority::Foreground);
    flush_tasks().await;

    let first = backend.sends_for(url)[0].clone();
    first.answer(200, Some(expected.len() as u64));
    first.send(&expected[..512]);
    // Let primary open its .tmp file and stream partial bytes, then stall past 2s.
    advance_and_flush(2100).await;

    let sends = backend.sends_for(url);
    assert_eq!(sends.len(), 2);
    let hedge = sends[1].clone();
    hedge.answer(200, Some(expected.len() as u64));
    hedge.send(&expected[..1024]);
    hedge.send(&expected[1024..]);
    hedge.finish();

    let out1 = h1.await.expect("caller 1 succeeds");
    let out2 = h2.await.expect("caller 2 succeeds");
    assert_eq!(out1.value, out2.value);
    assert_eq!(out1.diagnostics.winner, HedgeWinner::Hedge);
    assert_eq!(out1.diagnostics.received_bytes, expected.len() as u64);
    assert_eq!(fs::read(&out1.value).unwrap(), expected);

    // Primary's partial .tmp file must have been cleaned up, leaving only the committed file.
    let entries: Vec<String> = fs::read_dir(dir.path())
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .collect();
    assert_eq!(entries, vec![DiskImageCache::key_for(url)]);

    // Subsequent cache lookup hits with exact size and zero active budget/in-flight slots.
    let (cached_path, cached_len) = cache.lookup_entry(url, true).await.expect("disk cache hit");
    assert_eq!(cached_path, out1.value);
    assert_eq!(cached_len, expected.len() as u64);
    assert_eq!(budget.in_use(), 0);
    assert_eq!(scheduler.in_flight(), 0);
}

#[test]
fn cache_clock_epoch_sanity_for_key_constants() {
    assert_eq!(DiskImageCache::DIRECTORY_NAME, "parfait_images_v2");
    assert_eq!(DiskImageCache::DEFAULT_MAX_BYTES, 256 * 1024 * 1024);
    assert_eq!(
        DiskImageCache::MTIME_TOUCH_INTERVAL,
        Duration::from_secs(600)
    );
    assert_eq!(DiskImageCache::WRITE_BUFFER_BYTES, 256 * 1024);
    assert_eq!(ImageStall::HEADERS_TIMEOUT, Duration::from_millis(2500));
    assert_eq!(ImageStall::BODY_TIMEOUT, Duration::from_secs(2));
    assert_eq!(ImageStall::MAX_HEDGES, 3);
    assert_eq!(ImageStall::MAX_HEDGE_BYTES, 8 << 20);
}

#[tokio::test]
async fn cache_clear_during_deferred_scan_discards_pre_clear_entries_and_deletes_disk_files() {
    let dir = TestDir::new("parfait-dcache-clear-vs-scan");

    // 1. Race `clear()` concurrently with `finish_scan()` across multiple rounds.
    for round in 0..12usize {
        // Seed 24 pre-clear files on disk.
        let seed = DiskImageCache::open(dir.path()).expect("seed open");
        let mut pre_urls = Vec::new();
        for i in 0..24usize {
            let url = format!("https://i.pximg.net/pre_{round}_{i}.jpg");
            seed.store_bytes(&url, pattern_bytes(i, 256)).await.unwrap();
            pre_urls.push(url);
        }
        drop(seed);

        let cache = DiskImageCache::open_deferred(dir.path()).expect("open deferred");
        assert!(cache.is_scanning());

        let c_scan = cache.clone();
        let c_clear = cache.clone();
        let scan_task = tokio::spawn(async move { c_scan.finish_scan().await });
        let clear_task = tokio::spawn(async move { c_clear.clear().await.unwrap() });
        let (scan_res, clear_res) = tokio::join!(scan_task, clear_task);
        scan_res.unwrap();
        clear_res.unwrap();

        assert!(!cache.is_scanning());
        assert_eq!(
            cache.entry_count(),
            0,
            "round {round}: pre-clear scanned entries must NEVER resurrect after clear()"
        );
        assert_eq!(cache.total_bytes(), 0);
        for url in &pre_urls {
            assert!(cache.lookup(url).await.is_none());
            let disk_path = dir.path().join(DiskImageCache::key_for(url));
            assert!(
                !disk_path.exists(),
                "round {round}: pre-clear file must be deleted from disk: {}",
                disk_path.display()
            );
        }
    }

    // 2. `clear()` BEFORE `finish_scan()` followed by post-clear `store_bytes()` must
    //    delete all pre-clear files while keeping post-clear entries intact.
    let seed = DiskImageCache::open(dir.path()).expect("seed2");
    let pre_url = "https://i.pximg.net/pre_before_scan.jpg";
    seed.store_bytes(pre_url, pattern_bytes(7, 512))
        .await
        .unwrap();
    drop(seed);

    let cache = DiskImageCache::open_deferred(dir.path()).expect("open deferred 2");
    cache.clear().await.unwrap();
    let post_url = "https://i.pximg.net/post_after_clear.jpg";
    cache
        .store_bytes(post_url, pattern_bytes(11, 333))
        .await
        .unwrap();
    cache.finish_scan().await;

    assert!(cache.lookup(pre_url).await.is_none());
    assert!(!dir.path().join(DiskImageCache::key_for(pre_url)).exists());
    assert_eq!(
        cache.lookup_entry(post_url, false).await.map(|(_, s)| s),
        Some(333)
    );
    assert_eq!(cache.entry_count(), 1);
    assert_eq!(cache.total_bytes(), 333);
}

#[tokio::test]
async fn cache_store_cancellation_leaves_zero_tmp_files_and_accurate_total_bytes() {
    let dir = TestDir::new("parfait-dcache-store-cancel");
    let cache = DiskImageCache::open(dir.path()).expect("open");

    // 1. Cancel while awaiting stream chunks after a 256 KiB write has flushed to disk.
    let chunk_256k = Bytes::from(pattern_bytes(5, DiskImageCache::WRITE_BUFFER_BYTES));
    for round in 0..8usize {
        let (tx, rx) = mpsc::unbounded_channel::<Result<Bytes, Infallible>>();
        let dropped = Arc::new(AtomicBool::new(false));
        let stream = DropTrackingStream {
            rx,
            dropped: Arc::clone(&dropped),
        };
        let url = format!("https://i.pximg.net/cancel_mid_{round}.jpg");
        let cache_clone = cache.clone();
        let store_task = tokio::spawn(async move { cache_clone.store(&url, stream, None).await });

        tx.send(Ok(chunk_256k.clone())).unwrap();
        // Wait briefly so the blocking write begins or completes, then abort the outer Future.
        tokio::time::sleep(Duration::from_millis((round as u64 % 4) * 2)).await;
        store_task.abort();
        let _ = store_task.await;
        drop(tx);
    }

    // 2. Cancel right around commit (small immediate stream raced against abort).
    for round in 0..20usize {
        let url = format!("https://i.pximg.net/cancel_commit_{round}.jpg");
        let payload = pattern_bytes(round, 4096);
        let cache_clone = cache.clone();
        let store_task = tokio::spawn(async move { cache_clone.store_bytes(&url, payload).await });
        if round % 2 == 0 {
            tokio::task::yield_now().await;
        }
        store_task.abort();
        let _ = store_task.await;
    }

    // Wait briefly for any offloaded Drop blocking cleanup tasks to finish.
    for _ in 0..100 {
        let has_tmp = fs::read_dir(dir.path())
            .unwrap()
            .filter_map(Result::ok)
            .any(|e| e.file_name().to_string_lossy().contains(".tmp"));
        if !has_tmp {
            break;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }

    let mut disk_files = 0usize;
    let mut disk_bytes = 0u64;
    let mut tmp_files = 0usize;
    for entry in fs::read_dir(dir.path()).unwrap().filter_map(Result::ok) {
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.contains(".tmp") {
            tmp_files += 1;
        } else if DiskImageCache::is_valid_key(&name) {
            disk_files += 1;
            disk_bytes += entry.metadata().unwrap().len();
        }
    }

    assert_eq!(tmp_files, 0, "cancelled stores must leave 0 .tmp-* files");
    assert_eq!(
        cache.entry_count(),
        disk_files,
        "every committed file on disk must be tracked in state.entries"
    );
    assert_eq!(
        cache.total_bytes(),
        disk_bytes,
        "state.total_bytes must equal exact sum of committed files on disk"
    );
}
