//! Content-addressed LRU disk image cache compatible with Dart's `parfait_images_v2`.
//!
//! Keys are the 40-character lowercase hex SHA-1 digest of the *canonical* URL
//! (before mirror rewriting) plus an optional sanitized extension
//! (`^[0-9a-f]{40}(\.[a-z0-9]{1,5})?$`). Writes stream into unique
//! `<key>.tmp-<micros>-<nonce>` files buffered in 256 KiB chunks and commit via
//! atomic `rename`, so readers never observe partially written files (`IMG-12`).

use std::collections::{HashMap, HashSet};
use std::convert::Infallible;
use std::error::Error;
use std::fmt;
use std::fs::{self, File, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use aws_lc_rs::digest::{digest, SHA1_FOR_LEGACY_USE_ONLY};
use bytes::Bytes;
use futures_util::{Stream, StreamExt};
use tokio::sync::watch;

/// Injectable wall clock for deterministic cache tests.
pub type CacheClock = Arc<dyn Fn() -> SystemTime + Send + Sync>;

/// Error raised by [`DiskImageCache`] operations.
#[derive(Debug)]
pub enum ImageCacheError {
    /// The stored body did not match the declared `Content-Length` — the partial
    /// temp file was deleted rather than committed.
    Incomplete {
        path: PathBuf,
        expected: u64,
        received: u64,
    },
    /// Filesystem I/O failure.
    Io(std::io::Error),
}

impl fmt::Display for ImageCacheError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Incomplete {
                path,
                expected,
                received,
            } => write!(
                f,
                "ImageCacheIncomplete: {} expected {expected} bytes, got {received}",
                path.display()
            ),
            Self::Io(err) => write!(f, "image cache I/O error: {err}"),
        }
    }
}

impl Error for ImageCacheError {
    fn source(&self) -> Option<&(dyn Error + 'static)> {
        match self {
            Self::Incomplete { .. } => None,
            Self::Io(err) => Some(err),
        }
    }
}

impl From<std::io::Error> for ImageCacheError {
    fn from(err: std::io::Error) -> Self {
        Self::Io(err)
    }
}

/// Error returned when streaming a body into a store/cache sink.
#[derive(Debug)]
pub enum ImageStoreError<SE, StreamErr> {
    /// The store itself failed (e.g., disk I/O or declared length mismatch).
    Store(SE),
    /// The upstream byte stream failed before EOF.
    Stream(StreamErr),
}

impl<SE: fmt::Display, StreamErr: fmt::Display> fmt::Display for ImageStoreError<SE, StreamErr> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Store(err) => fmt::Display::fmt(err, f),
            Self::Stream(err) => fmt::Display::fmt(err, f),
        }
    }
}

impl<SE, StreamErr> Error for ImageStoreError<SE, StreamErr>
where
    SE: Error + 'static,
    StreamErr: Error + 'static,
{
    fn source(&self) -> Option<&(dyn Error + 'static)> {
        match self {
            Self::Store(err) => Some(err),
            Self::Stream(err) => Some(err),
        }
    }
}

/// On-disk LRU image store with `parfait_images_v2` layout parity.
#[derive(Clone)]
pub struct DiskImageCache {
    inner: Arc<CacheInner>,
}

struct CacheInner {
    dir: PathBuf,
    max_bytes: u64,
    clock: CacheClock,
    state: Mutex<CacheState>,
    scan_done_tx: watch::Sender<bool>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ScanState {
    NotStarted,
    InProgress,
    Done,
}

struct CacheState {
    entries: LruMap<String, CacheEntry>,
    removed_during_scan: HashSet<String>,
    active_tmp_names: HashSet<String>,
    committing_keys: HashMap<String, usize>,
    tmp_nonce: u64,
    next_generation: u64,
    clear_epoch: u64,
    total_bytes: u64,
    scanning: bool,
    scan_state: ScanState,
}

#[derive(Debug, Clone, Copy)]
struct CacheEntry {
    size: u64,
    accessed: SystemTime,
    generation: u64,
    clear_epoch: u64,
}

impl DiskImageCache {
    /// Cache directory name under the platform temporary directory.
    pub const DIRECTORY_NAME: &'static str = "parfait_images_v2";

    /// Default cache size ceiling (256 MiB).
    pub const DEFAULT_MAX_BYTES: u64 = 256 * 1024 * 1024;

    /// Minimum interval between persisted file `mtime` updates on cache hits.
    pub const MTIME_TOUCH_INTERVAL: Duration = Duration::from_secs(10 * 60);

    /// Write coalescing buffer threshold before issuing a blocking file write (`IMG-12`).
    pub const WRITE_BUFFER_BYTES: usize = 256 * 1024;

    /// Opens the store over `dir` (creating it if missing), sweeping leftover
    /// `.tmp` files and rebuilding the LRU index synchronously.
    pub fn open(dir: impl Into<PathBuf>) -> Result<Self, ImageCacheError> {
        Self::open_with_options(dir, Self::DEFAULT_MAX_BYTES, None)
    }

    /// Opens the store synchronously with custom `max_bytes` and optional `clock`.
    pub fn open_with_options(
        dir: impl Into<PathBuf>,
        max_bytes: u64,
        clock: Option<CacheClock>,
    ) -> Result<Self, ImageCacheError> {
        let dir = dir.into();
        fs::create_dir_all(&dir)?;
        let clock = clock.unwrap_or_else(|| Arc::new(SystemTime::now));
        let (scan_done_tx, _) = watch::channel(true);
        let cache = Self {
            inner: Arc::new(CacheInner {
                dir,
                max_bytes,
                clock,
                state: Mutex::new(CacheState::new(false, ScanState::Done)),
                scan_done_tx,
            }),
        };
        cache.scan_sync()?;
        Ok(cache)
    }

    /// Opens `dir` without blocking startup on a full directory stat scan.
    ///
    /// Call [`Self::finish_scan`] once ready; until the scan completes,
    /// [`Self::lookup_entry`] falls back to direct content-addressed probes so
    /// cached cold-start images render immediately.
    pub fn open_deferred(dir: impl Into<PathBuf>) -> Result<Self, ImageCacheError> {
        Self::open_deferred_with_options(dir, Self::DEFAULT_MAX_BYTES, None)
    }

    /// Opens `dir` in deferred-scan mode with custom `max_bytes` and optional `clock`.
    pub fn open_deferred_with_options(
        dir: impl Into<PathBuf>,
        max_bytes: u64,
        clock: Option<CacheClock>,
    ) -> Result<Self, ImageCacheError> {
        let dir = dir.into();
        fs::create_dir_all(&dir)?;
        let clock = clock.unwrap_or_else(|| Arc::new(SystemTime::now));
        let (scan_done_tx, _) = watch::channel(false);
        Ok(Self {
            inner: Arc::new(CacheInner {
                dir,
                max_bytes,
                clock,
                state: Mutex::new(CacheState::new(true, ScanState::NotStarted)),
                scan_done_tx,
            }),
        })
    }

    /// Root directory backing this cache.
    pub fn dir(&self) -> &Path {
        &self.inner.dir
    }

    /// Returns `true` when `self` and `other` share the exact same underlying
    /// `Arc<CacheInner>` instance (used to verify shared cache rebuilds).
    pub fn same_instance(&self, other: &Self) -> bool {
        Arc::ptr_eq(&self.inner, &other.inner)
    }

    /// Configured maximum byte budget.
    pub fn max_bytes(&self) -> u64 {
        self.inner.max_bytes
    }

    /// Current total indexed bytes.
    pub fn total_bytes(&self) -> u64 {
        self.inner.state.lock().unwrap().total_bytes
    }

    /// Current number of indexed entries.
    pub fn entry_count(&self) -> usize {
        self.inner.state.lock().unwrap().entries.len()
    }

    /// Whether the deferred initial scan has not yet completed.
    pub fn is_scanning(&self) -> bool {
        self.inner.state.lock().unwrap().scanning
    }

    /// Completes immediately if no deferred scan is running; otherwise awaits
    /// the in-progress [`Self::finish_scan`].
    pub async fn scan_complete(&self) {
        let should_wait = {
            let state = self.inner.state.lock().unwrap();
            state.scan_state == ScanState::InProgress
        };
        if should_wait {
            let mut rx = self.inner.scan_done_tx.subscribe();
            let _ = rx.wait_for(|&done| done).await;
        }
    }

    /// Asynchronously populates the LRU index and sweeps stale `.tmp` files
    /// after [`Self::open_deferred`]. Idempotent across concurrent callers.
    pub async fn finish_scan(&self) {
        let should_run = {
            let mut state = self.inner.state.lock().unwrap();
            match state.scan_state {
                ScanState::Done => return,
                ScanState::InProgress => false,
                ScanState::NotStarted => {
                    state.scan_state = ScanState::InProgress;
                    true
                }
            }
        };

        if !should_run {
            let mut rx = self.inner.scan_done_tx.subscribe();
            let _ = rx.wait_for(|&done| done).await;
            return;
        }

        let inner = Arc::clone(&self.inner);
        let _ = tokio::task::spawn_blocking(move || {
            run_deferred_scan(&inner);
        })
        .await;
    }

    /// Content-addressed filename for `url`: 40-char lowercase SHA-1 hex plus
    /// the URL's sanitized lowercase extension (1..=5 ASCII alphanumerics).
    pub fn key_for(url: &str) -> String {
        let hash = digest(&SHA1_FOR_LEGACY_USE_ONLY, url.as_bytes());
        let mut out = String::with_capacity(46);
        for byte in hash.as_ref() {
            const HEX: &[u8; 16] = b"0123456789abcdef";
            out.push(HEX[(byte >> 4) as usize] as char);
            out.push(HEX[(byte & 0x0f) as usize] as char);
        }
        if let Some(ext) = extract_url_extension(url) {
            out.push('.');
            out.push_str(&ext);
        }
        out
    }

    /// Validates whether `name` matches `^[0-9a-f]{40}(\.[a-z0-9]{1,5})?$`.
    pub fn is_valid_key(name: &str) -> bool {
        let bytes = name.as_bytes();
        if bytes.len() < 40 {
            return false;
        }
        if !bytes[..40]
            .iter()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
        {
            return false;
        }
        if bytes.len() == 40 {
            return true;
        }
        bytes[40] == b'.'
            && (42..=46).contains(&bytes.len())
            && bytes[41..]
                .iter()
                .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'z'))
    }

    /// Looks up the cached file path for `url`, awaiting mtime refresh when due.
    pub async fn lookup(&self, url: &str) -> Option<PathBuf> {
        self.lookup_entry(url, true).await.map(|(path, _)| path)
    }

    /// Looks up `(path, byte_size)` for `url`, verifying on disk that an
    /// indexed file still exists (and evicting stale index entries if missing).
    ///
    /// Pass `await_mtime = false` on hot paths to avoid awaiting inode mtime
    /// updates on the caller's critical path.
    pub async fn lookup_entry(&self, url: &str, await_mtime: bool) -> Option<(PathBuf, u64)> {
        self.lookup_entry_inner(url, await_mtime, true).await
    }

    /// Hot-path lookup for callers that open the returned file immediately and
    /// evict on open failure (such as `WorkerImageProvider`).
    ///
    /// Trusts `LookupBranch::Indexed` entries without spawning a blocking
    /// `fs::metadata` task on every cache hit. Deferred cold-start probes
    /// (`LookupBranch::ProbeDeferred`) still stat disk as usual.
    pub async fn lookup_entry_trusted(
        &self,
        url: &str,
        await_mtime: bool,
    ) -> Option<(PathBuf, u64)> {
        self.lookup_entry_inner(url, await_mtime, false).await
    }

    async fn lookup_entry_inner(
        &self,
        url: &str,
        await_mtime: bool,
        verify_exists: bool,
    ) -> Option<(PathBuf, u64)> {
        let key = Self::key_for(url);
        let path = self.file_path(&key);
        let now = (self.inner.clock)();

        if !verify_exists {
            let fast = {
                let mut state = self.inner.state.lock().unwrap();
                let next_gen = state.next_generation + 1;
                if let Some((size, touch)) = state.entries.touch_tail(&key, |current| {
                    let touch = should_touch_mtime(now, current.accessed);
                    if touch {
                        current.accessed = now;
                    }
                    current.generation = next_gen;
                    (current.size, touch)
                }) {
                    state.next_generation = next_gen;
                    Some(Ok((size, touch)))
                } else if state.scanning
                    && state.clear_epoch == 0
                    && !state.removed_during_scan.contains(&key)
                {
                    Some(Err(state.clear_epoch))
                } else {
                    None
                }
            };
            match fast? {
                Ok((size, touch)) => {
                    if touch {
                        touch_mtime(path.clone(), now, await_mtime).await;
                    }
                    return Some((path, size));
                }
                Err(probe_epoch) => {
                    return self
                        .probe_deferred_entry(key, path, now, probe_epoch, await_mtime)
                        .await;
                }
            }
        }

        let initial = {
            let state = self.inner.state.lock().unwrap();
            match state.entries.get(&key) {
                Some(entry) => LookupBranch::Indexed(*entry),
                None if state.scanning
                    && state.clear_epoch == 0
                    && !state.removed_during_scan.contains(&key) =>
                {
                    LookupBranch::ProbeDeferred(state.clear_epoch)
                }
                None => return None,
            }
        };

        match initial {
            LookupBranch::ProbeDeferred(probe_epoch) => {
                self.probe_deferred_entry(key, path, now, probe_epoch, await_mtime)
                    .await
            }
            LookupBranch::Indexed(snapshot) => {
                let exists_path = path.clone();
                let exists = tokio::task::spawn_blocking(move || {
                    fs::metadata(&exists_path)
                        .map(|m| m.is_file())
                        .unwrap_or(false)
                })
                .await
                .unwrap_or(false);

                if !exists {
                    let mut state = self.inner.state.lock().unwrap();
                    if state
                        .entries
                        .get(&key)
                        .is_some_and(|cur| cur.generation == snapshot.generation)
                    {
                        if let Some(removed) = state.entries.remove(&key) {
                            state.total_bytes = state.total_bytes.saturating_sub(removed.size);
                        }
                    }
                    return None;
                }

                let (size, touch) = {
                    let mut state = self.inner.state.lock().unwrap();
                    let next_gen = state.next_generation + 1;
                    let result = state.entries.touch_tail(&key, |current| {
                        let touch = should_touch_mtime(now, current.accessed);
                        if touch {
                            current.accessed = now;
                        }
                        current.generation = next_gen;
                        (current.size, touch)
                    })?;
                    state.next_generation = next_gen;
                    result
                };

                if touch {
                    touch_mtime(path.clone(), now, await_mtime).await;
                }
                Some((path, size))
            }
        }
    }

    async fn probe_deferred_entry(
        &self,
        key: String,
        path: PathBuf,
        now: SystemTime,
        probe_epoch: u64,
        await_mtime: bool,
    ) -> Option<(PathBuf, u64)> {
        let probe_path = path.clone();
        let stat = tokio::task::spawn_blocking(move || match fs::metadata(&probe_path) {
            Ok(meta) if meta.is_file() => Some((meta.len(), meta.modified().ok())),
            _ => None,
        })
        .await
        .ok()??;
        let (disk_size, disk_mtime) = stat;

        enum DeferredOutcome {
            Miss,
            HitNoTouch(u64),
            HitTouch {
                size: u64,
                previous: Option<SystemTime>,
            },
        }

        let outcome = {
            let mut state = self.inner.state.lock().unwrap();
            if state.clear_epoch != probe_epoch || state.removed_during_scan.contains(&key) {
                DeferredOutcome::Miss
            } else if !state.scanning {
                let next_gen = state.next_generation + 1;
                match state.entries.touch_tail(&key, |current| {
                    let touch = should_touch_mtime(now, current.accessed);
                    if touch {
                        current.accessed = now;
                    }
                    current.generation = next_gen;
                    if touch {
                        DeferredOutcome::HitTouch {
                            size: current.size,
                            previous: None,
                        }
                    } else {
                        DeferredOutcome::HitNoTouch(current.size)
                    }
                }) {
                    None => DeferredOutcome::Miss,
                    Some(outcome) => {
                        state.next_generation = next_gen;
                        outcome
                    }
                }
            } else if let Some(size) = state.entries.touch_tail(&key, |existing| existing.size) {
                DeferredOutcome::HitNoTouch(size)
            } else {
                let generation = state.alloc_generation();
                let clear_epoch = state.clear_epoch;
                state.entries.insert_tail(
                    key,
                    CacheEntry {
                        size: disk_size,
                        accessed: now,
                        generation,
                        clear_epoch,
                    },
                );
                state.total_bytes = state.total_bytes.saturating_add(disk_size);
                DeferredOutcome::HitTouch {
                    size: disk_size,
                    previous: disk_mtime,
                }
            }
        };

        match outcome {
            DeferredOutcome::Miss => None,
            DeferredOutcome::HitNoTouch(size) => Some((path, size)),
            DeferredOutcome::HitTouch { size, previous } => {
                let do_touch = previous
                    .map(|prev| should_touch_mtime(now, prev))
                    .unwrap_or(true);
                if do_touch {
                    touch_mtime(path.clone(), now, await_mtime).await;
                }
                Some((path, size))
            }
        }
    }

    /// Streams `body` into a temp file (buffered in 256 KiB writes) and commits
    /// it atomically under `url`'s content-addressed key, returning
    /// `(final_path, written_bytes)`.
    ///
    /// When `expected_length` is `Some(expected)` and the received byte count
    /// differs, the temp file is deleted and [`ImageCacheError::Incomplete`] is
    /// returned. If the temp file cannot be opened, `body` is dropped promptly
    /// so the upstream connection is released.
    pub async fn store<S, B, E>(
        &self,
        url: &str,
        body: S,
        expected_length: Option<u64>,
    ) -> Result<(PathBuf, u64), ImageStoreError<ImageCacheError, E>>
    where
        S: Stream<Item = Result<B, E>>,
        B: AsRef<[u8]> + Send + 'static,
    {
        let key = Self::key_for(url);
        let now_micros = (self.inner.clock)()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_micros();
        // Register `.tmp-*` in `active_tmp_names` BEFORE `File::create`.
        let tmp_name = {
            let mut state = self.inner.state.lock().unwrap_or_else(|e| e.into_inner());
            state.tmp_nonce += 1;
            let name = format!("{key}.tmp-{now_micros}-{}", state.tmp_nonce);
            state.active_tmp_names.insert(name.clone());
            name
        };
        let tmp_path = self.inner.dir.join(&tmp_name);
        let final_path = self.file_path(&key);

        let cancelled = Arc::new(AtomicBool::new(false));
        let mut cancel_guard = CancelFlagGuard {
            cancelled: Arc::clone(&cancelled),
            armed: true,
        };

        let tmp = ManagedTmpFile {
            file: None,
            inner: Arc::clone(&self.inner),
            tmp_name,
            tmp_path: tmp_path.clone(),
            committed: false,
        };

        // Open temp file (recreating the cache directory on demand if the OS
        // cleared it while running). Drop `body` immediately on failure so any
        // upstream stream/socket cancels right away.
        let dir_for_open = self.inner.dir.clone();
        let cancel_for_open = Arc::clone(&cancelled);
        let open_res = tokio::task::spawn_blocking(move || {
            let mut tmp = tmp;
            if cancel_for_open.load(Ordering::Acquire) {
                tmp.cleanup_sync();
                return Err(std::io::Error::new(
                    std::io::ErrorKind::Interrupted,
                    "store cancelled",
                ));
            }
            let created = match File::create(&tmp.tmp_path) {
                Ok(file) => Ok(file),
                Err(_) => {
                    fs::create_dir_all(&dir_for_open)?;
                    File::create(&tmp.tmp_path)
                }
            };
            match created {
                Ok(file) => {
                    tmp.file = Some(file);
                    if cancel_for_open.load(Ordering::Acquire) {
                        tmp.cleanup_sync();
                        return Err(std::io::Error::new(
                            std::io::ErrorKind::Interrupted,
                            "store cancelled",
                        ));
                    }
                    Ok(tmp)
                }
                Err(err) => {
                    tmp.cleanup_sync();
                    Err(err)
                }
            }
        })
        .await
        .map_err(|err| ImageStoreError::Store(ImageCacheError::Io(std::io::Error::other(err))))?;

        let mut tmp = match open_res {
            Ok(tmp) => tmp,
            Err(err) => {
                drop(body);
                cancel_guard.disarm();
                return Err(ImageStoreError::Store(ImageCacheError::Io(err)));
            }
        };

        let mut buffer = Vec::new();
        let mut written: u64 = 0;
        let body = Some(body);
        tokio::pin!(body);

        loop {
            let next_item = match body.as_mut().as_pin_mut() {
                Some(mut stream) => stream.next().await,
                None => None,
            };
            match next_item {
                Some(Ok(chunk)) => {
                    let len = chunk.as_ref().len();
                    if len == 0 {
                        continue;
                    }
                    written = written.saturating_add(len as u64);
                    if buffer.is_empty() && len >= Self::WRITE_BUFFER_BYTES {
                        let cancel_for_write = Arc::clone(&cancelled);
                        let write_res = tokio::task::spawn_blocking(move || {
                            let mut tmp = tmp;
                            let res = tmp
                                .file
                                .as_mut()
                                .expect("open temp file")
                                .write_all(chunk.as_ref());
                            if res.is_err() || cancel_for_write.load(Ordering::Acquire) {
                                tmp.cleanup_sync();
                                return Err(res.err().unwrap_or_else(|| {
                                    std::io::Error::new(
                                        std::io::ErrorKind::Interrupted,
                                        "store cancelled",
                                    )
                                }));
                            }
                            Ok(tmp)
                        })
                        .await;
                        match write_res {
                            Ok(Ok(returned_tmp)) => tmp = returned_tmp,
                            Ok(Err(err)) => {
                                cancel_guard.disarm();
                                return Err(ImageStoreError::Store(ImageCacheError::Io(err)));
                            }
                            Err(err) => {
                                cancel_guard.disarm();
                                return Err(ImageStoreError::Store(ImageCacheError::Io(
                                    std::io::Error::other(err),
                                )));
                            }
                        }
                    } else {
                        if buffer.is_empty() {
                            let target = expected_length.map_or(Self::WRITE_BUFFER_BYTES, |exp| {
                                usize::try_from(exp)
                                    .unwrap_or(usize::MAX)
                                    .min(Self::WRITE_BUFFER_BYTES)
                            });
                            buffer.reserve(target.max(len).min(Self::WRITE_BUFFER_BYTES));
                        }
                        buffer.extend_from_slice(chunk.as_ref());
                        if buffer.len() >= Self::WRITE_BUFFER_BYTES {
                            let to_write = std::mem::take(&mut buffer);
                            let cancel_for_write = Arc::clone(&cancelled);
                            let write_res = tokio::task::spawn_blocking(move || {
                                let mut tmp = tmp;
                                let res = tmp
                                    .file
                                    .as_mut()
                                    .expect("open temp file")
                                    .write_all(&to_write);
                                if res.is_err() || cancel_for_write.load(Ordering::Acquire) {
                                    tmp.cleanup_sync();
                                    return Err(res.err().unwrap_or_else(|| {
                                        std::io::Error::new(
                                            std::io::ErrorKind::Interrupted,
                                            "store cancelled",
                                        )
                                    }));
                                }
                                Ok((tmp, to_write))
                            })
                            .await;
                            match write_res {
                                Ok(Ok((returned_tmp, mut returned_buf))) => {
                                    tmp = returned_tmp;
                                    returned_buf.clear();
                                    buffer = returned_buf;
                                }
                                Ok(Err(err)) => {
                                    cancel_guard.disarm();
                                    return Err(ImageStoreError::Store(ImageCacheError::Io(err)));
                                }
                                Err(err) => {
                                    cancel_guard.disarm();
                                    return Err(ImageStoreError::Store(ImageCacheError::Io(
                                        std::io::Error::other(err),
                                    )));
                                }
                            }
                        }
                    }
                }
                Some(Err(stream_err)) => {
                    body.set(None);
                    let _ = tokio::task::spawn_blocking(move || {
                        tmp.cleanup_sync();
                    })
                    .await;
                    cancel_guard.disarm();
                    return Err(ImageStoreError::Stream(stream_err));
                }
                None => break,
            }
        }

        // Flush tail buffer, close handle, validate expected length, atomically
        // rename AND commit `state.entries`/`total_bytes` + evictions inside the
        // same `spawn_blocking` closure so outer Future cancellation can NEVER
        // leave an untracked committed file or an orphaned `.tmp-*` file.
        let final_for_commit = final_path.clone();
        let cancel_for_commit = Arc::clone(&cancelled);
        let commit_res = tokio::task::spawn_blocking(move || -> Result<(), ImageCacheError> {
            let mut tmp = tmp;
            if cancel_for_commit.load(Ordering::Acquire) {
                tmp.cleanup_sync();
                return Err(ImageCacheError::Io(std::io::Error::new(
                    std::io::ErrorKind::Interrupted,
                    "store cancelled",
                )));
            }
            if let Some(mut file) = tmp.file.take() {
                if !buffer.is_empty() {
                    if let Err(err) = file.write_all(&buffer) {
                        drop(file);
                        tmp.cleanup_sync();
                        return Err(ImageCacheError::Io(err));
                    }
                }
                if let Err(err) = file.flush() {
                    drop(file);
                    tmp.cleanup_sync();
                    return Err(ImageCacheError::Io(err));
                }
                // Drop `File` handle BEFORE length check, rename, or remove_file.
                drop(file);
            }

            if let Some(expected) = expected_length {
                if expected != written {
                    let incomplete_path = tmp.tmp_path.clone();
                    tmp.cleanup_sync();
                    return Err(ImageCacheError::Incomplete {
                        path: incomplete_path,
                        expected,
                        received: written,
                    });
                }
            }

            if cancel_for_commit.load(Ordering::Acquire) {
                tmp.cleanup_sync();
                return Err(ImageCacheError::Io(std::io::Error::new(
                    std::io::ErrorKind::Interrupted,
                    "store cancelled",
                )));
            }

            // Protect `key` across the brief rename + index-commit window so a
            // concurrent `clear()` never deletes the newly renamed final file
            // before `state.entries` records it.
            {
                let mut state = tmp.inner.state.lock().unwrap_or_else(|e| e.into_inner());
                *state.committing_keys.entry(key.clone()).or_insert(0) += 1;
            }
            let rename_res = fs::rename(&tmp.tmp_path, &final_for_commit);
            let now = (tmp.inner.clock)();
            let evicted = {
                let mut state = tmp.inner.state.lock().unwrap_or_else(|e| e.into_inner());
                if let Some(count) = state.committing_keys.get_mut(&key) {
                    *count = count.saturating_sub(1);
                    if *count == 0 {
                        state.committing_keys.remove(&key);
                    }
                }
                state.active_tmp_names.remove(&tmp.tmp_name);
                tmp.committed = true;
                if rename_res.is_ok() {
                    state.removed_during_scan.remove(&key);
                    if let Some(existing) = state.entries.remove(&key) {
                        state.total_bytes = state.total_bytes.saturating_sub(existing.size);
                    }
                    let generation = state.alloc_generation();
                    let clear_epoch = state.clear_epoch;
                    state.entries.insert_tail(
                        key,
                        CacheEntry {
                            size: written,
                            accessed: now,
                            generation,
                            clear_epoch,
                        },
                    );
                    state.total_bytes = state.total_bytes.saturating_add(written);
                    if state.scanning {
                        Vec::new()
                    } else {
                        collect_evictions(&mut state, &tmp.inner.dir, tmp.inner.max_bytes)
                    }
                } else {
                    Vec::new()
                }
            };

            if let Err(err) = rename_res {
                let _ = fs::remove_file(&tmp.tmp_path);
                return Err(ImageCacheError::Io(err));
            }
            for evicted_path in evicted {
                let _ = fs::remove_file(evicted_path);
            }
            Ok(())
        })
        .await;

        cancel_guard.disarm();
        match commit_res {
            Ok(Ok(())) => Ok((final_path, written)),
            Ok(Err(err)) => Err(ImageStoreError::Store(err)),
            Err(err) => Err(ImageStoreError::Store(ImageCacheError::Io(
                std::io::Error::other(err),
            ))),
        }
    }

    /// Commits an in-memory byte buffer under `url`'s key.
    pub async fn store_bytes(
        &self,
        url: &str,
        bytes: impl Into<Bytes>,
    ) -> Result<PathBuf, ImageCacheError> {
        let bytes = bytes.into();
        let len = bytes.len() as u64;
        let stream = futures_util::stream::iter(std::iter::once(Ok::<Bytes, Infallible>(bytes)));
        match self.store(url, stream, Some(len)).await {
            Ok((path, _)) => Ok(path),
            Err(ImageStoreError::Store(err)) => Err(err),
            Err(ImageStoreError::Stream(never)) => match never {},
        }
    }

    /// Commits an ordered sequence of byte chunks under `url`'s key, enforcing
    /// `expected_length` when provided.
    pub async fn store_chunks(
        &self,
        url: &str,
        chunks: Vec<Vec<u8>>,
        expected_length: Option<u64>,
    ) -> Result<PathBuf, ImageCacheError> {
        let stream = futures_util::stream::iter(
            chunks
                .into_iter()
                .map(|c| Ok::<Bytes, Infallible>(Bytes::from(c))),
        );
        match self.store(url, stream, expected_length).await {
            Ok((path, _)) => Ok(path),
            Err(ImageStoreError::Store(err)) => Err(err),
            Err(ImageStoreError::Stream(never)) => match never {},
        }
    }

    /// Removes `url` from the index and deletes its file from disk. Idempotent.
    pub async fn remove(&self, url: &str) {
        let key = Self::key_for(url);
        let should_delete = {
            let mut state = self.inner.state.lock().unwrap();
            if state.scanning {
                state.removed_during_scan.insert(key.clone());
            }
            if let Some(entry) = state.entries.remove(&key) {
                state.total_bytes = state.total_bytes.saturating_sub(entry.size);
                true
            } else {
                state.scanning
            }
        };
        if !should_delete {
            return;
        }
        let path = self.file_path(&key);
        let _ = tokio::task::spawn_blocking(move || {
            let _ = fs::remove_file(path);
        })
        .await;
    }

    /// Removes every committed entry from the index and deletes committed/stale
    /// files on disk while preserving any active in-flight `.tmp` writers.
    pub async fn clear(&self) -> Result<(), ImageCacheError> {
        let (clear_epoch, active_tmps) = {
            let mut state = self.inner.state.lock().unwrap_or_else(|e| e.into_inner());
            state.clear_epoch = state.clear_epoch.saturating_add(1);
            let epoch = state.clear_epoch;
            let existing = state.entries.drain_in_order();
            if state.scanning {
                for (key, _) in existing {
                    state.removed_during_scan.insert(key);
                }
            }
            state.total_bytes = 0;
            (epoch, state.active_tmp_names.clone())
        };

        let dir = self.inner.dir.clone();
        let inner = Arc::clone(&self.inner);
        tokio::task::spawn_blocking(move || -> Result<(), ImageCacheError> {
            let read_dir = match fs::read_dir(&dir) {
                Ok(rd) => rd,
                Err(err) if err.kind() == std::io::ErrorKind::NotFound => return Ok(()),
                Err(err) => return Err(ImageCacheError::Io(err)),
            };
            let flush_clear_batch = |batch: &mut Vec<(PathBuf, String)>| {
                if batch.is_empty() {
                    return;
                }
                let mut to_remove = Vec::with_capacity(batch.len());
                {
                    let mut state = inner.state.lock().unwrap_or_else(|e| e.into_inner());
                    for (path, name) in batch.drain(..) {
                        let protected = active_tmps.contains(&name)
                            || state.active_tmp_names.contains(&name)
                            || state.committing_keys.contains_key(&name)
                            || state
                                .entries
                                .get(&name)
                                .is_some_and(|e| e.clear_epoch >= clear_epoch);
                        if !protected {
                            if DiskImageCache::is_valid_key(&name) && state.scanning {
                                state.removed_during_scan.insert(name);
                            }
                            to_remove.push(path);
                        }
                    }
                }
                for path in to_remove {
                    let _ = fs::remove_file(&path);
                }
            };

            let mut batch: Vec<(PathBuf, String)> = Vec::with_capacity(SCAN_LOCK_BATCH);
            for entry in read_dir.flatten() {
                if !dir_entry_is_file(&entry) {
                    continue;
                }
                let Some(name) = entry.file_name().to_str().map(str::to_owned) else {
                    continue;
                };
                batch.push((entry.path(), name));
                if batch.len() >= SCAN_LOCK_BATCH {
                    flush_clear_batch(&mut batch);
                }
            }
            flush_clear_batch(&mut batch);
            Ok(())
        })
        .await
        .map_err(|err| ImageCacheError::Io(std::io::Error::other(err)))?
    }

    fn scan_sync(&self) -> Result<(), ImageCacheError> {
        let mut found = Vec::new();
        for entry in fs::read_dir(&self.inner.dir)? {
            let entry = entry?;
            let Some(name) = entry.file_name().to_str().map(str::to_owned) else {
                continue;
            };
            let is_tmp = name.contains(".tmp");
            if !is_tmp && !Self::is_valid_key(&name) {
                continue;
            }
            if let Ok(ft) = entry.file_type() {
                if ft.is_dir() {
                    continue;
                }
                if is_tmp && ft.is_file() {
                    let _ = fs::remove_file(entry.path());
                    continue;
                }
            }
            let path = entry.path();
            let Ok(meta) = entry.metadata() else {
                continue;
            };
            if !meta.is_file() {
                continue;
            }
            if is_tmp {
                let _ = fs::remove_file(&path);
                continue;
            }
            let accessed = meta.modified().unwrap_or_else(|_| (self.inner.clock)());
            found.push((name, meta.len(), accessed));
        }

        found.sort_by_key(|(_, _, accessed)| *accessed);

        let evicted = {
            let mut state = self.inner.state.lock().unwrap();
            let clear_epoch = state.clear_epoch;
            for (name, size, accessed) in found {
                let generation = state.alloc_generation();
                state.entries.insert_tail(
                    name,
                    CacheEntry {
                        size,
                        accessed,
                        generation,
                        clear_epoch,
                    },
                );
                state.total_bytes = state.total_bytes.saturating_add(size);
            }
            collect_evictions(&mut state, &self.inner.dir, self.inner.max_bytes)
        };

        for evicted_path in evicted {
            let _ = fs::remove_file(evicted_path);
        }
        Ok(())
    }

    fn file_path(&self, key: &str) -> PathBuf {
        self.inner.dir.join(key)
    }
}

enum LookupBranch {
    Indexed(CacheEntry),
    ProbeDeferred(u64),
}

impl CacheState {
    fn new(scanning: bool, scan_state: ScanState) -> Self {
        Self {
            entries: LruMap::new(),
            removed_during_scan: HashSet::new(),
            active_tmp_names: HashSet::new(),
            committing_keys: HashMap::new(),
            tmp_nonce: 0,
            next_generation: 0,
            clear_epoch: 0,
            total_bytes: 0,
            scanning,
            scan_state,
        }
    }

    fn alloc_generation(&mut self) -> u64 {
        self.next_generation += 1;
        self.next_generation
    }
}

struct CancelFlagGuard {
    cancelled: Arc<AtomicBool>,
    armed: bool,
}

impl CancelFlagGuard {
    fn disarm(&mut self) {
        self.armed = false;
    }
}

impl Drop for CancelFlagGuard {
    fn drop(&mut self) {
        if self.armed {
            self.cancelled.store(true, Ordering::Release);
        }
    }
}

struct ManagedTmpFile {
    file: Option<File>,
    inner: Arc<CacheInner>,
    tmp_name: String,
    tmp_path: PathBuf,
    committed: bool,
}

impl ManagedTmpFile {
    /// Closes the `File` handle first, deletes `.tmp-*`, and unregisters it
    /// from `active_tmp_names`. MUST only be called on a blocking thread.
    fn cleanup_sync(&mut self) {
        if self.committed {
            return;
        }
        self.committed = true;
        drop(self.file.take());
        let _ = fs::remove_file(&self.tmp_path);
        self.inner
            .state
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .active_tmp_names
            .remove(&self.tmp_name);
    }
}

impl Drop for ManagedTmpFile {
    fn drop(&mut self) {
        if self.committed {
            return;
        }
        self.committed = true;
        let file = self.file.take();
        let tmp_path = std::mem::take(&mut self.tmp_path);
        let tmp_name = std::mem::take(&mut self.tmp_name);
        let inner = Arc::clone(&self.inner);
        let cleanup = move || {
            // Close the OS handle BEFORE removing the file (required on Windows).
            drop(file);
            let _ = fs::remove_file(&tmp_path);
            inner
                .state
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .active_tmp_names
                .remove(&tmp_name);
        };
        // Never perform blocking `fs::remove_file` directly on a Tokio async worker.
        if let Ok(rt) = tokio::runtime::Handle::try_current() {
            rt.spawn_blocking(cleanup);
        } else {
            cleanup();
        }
    }
}

const SCAN_LOCK_BATCH: usize = 64;

fn dir_entry_is_file(entry: &fs::DirEntry) -> bool {
    match entry.file_type() {
        Ok(ft) if ft.is_file() => true,
        Ok(ft) if ft.is_dir() => false,
        _ => entry.metadata().is_ok_and(|m| m.is_file()),
    }
}

fn run_deferred_scan(inner: &CacheInner) {
    let scan_start_epoch = {
        let state = inner.state.lock().unwrap_or_else(|e| e.into_inner());
        state.clear_epoch
    };

    let mut found = Vec::new();
    // If `clear()` already ran before this deferred scan began, there are no
    // valid pre-clear files to index; skip discovering pre-clear entries.
    if scan_start_epoch == 0 {
        if let Ok(read_dir) = fs::read_dir(&inner.dir) {
            let mut batch: Vec<(PathBuf, String, bool)> = Vec::with_capacity(SCAN_LOCK_BATCH);
            let mut aborted = false;

            let mut flush_scan_batch = |batch: &mut Vec<(PathBuf, String, bool)>| -> bool {
                if batch.is_empty() {
                    return false;
                }
                let mut to_remove_tmp = Vec::new();
                let mut to_inspect = Vec::new();
                {
                    let state = inner.state.lock().unwrap_or_else(|e| e.into_inner());
                    if state.clear_epoch != scan_start_epoch {
                        batch.clear();
                        return true;
                    }
                    for (path, name, is_tmp) in batch.drain(..) {
                        if is_tmp {
                            if !state.active_tmp_names.contains(&name) {
                                to_remove_tmp.push(path);
                            }
                        } else if !state.entries.contains_key(&name)
                            && !state.removed_during_scan.contains(&name)
                        {
                            to_inspect.push((path, name));
                        }
                    }
                }
                for path in to_remove_tmp {
                    let _ = fs::remove_file(&path);
                }
                for (path, name) in to_inspect {
                    let Ok(meta) = fs::metadata(&path) else {
                        continue;
                    };
                    if !meta.is_file() {
                        continue;
                    }
                    let accessed = meta.modified().unwrap_or_else(|_| (inner.clock)());
                    found.push((name, meta.len(), accessed));
                }
                false
            };

            for entry in read_dir.flatten() {
                if let Ok(ft) = entry.file_type() {
                    if ft.is_dir() {
                        continue;
                    }
                }
                let Some(name) = entry.file_name().to_str().map(str::to_owned) else {
                    continue;
                };
                let is_tmp = name.contains(".tmp");
                if !is_tmp && !DiskImageCache::is_valid_key(&name) {
                    continue;
                }
                batch.push((entry.path(), name, is_tmp));
                if batch.len() >= SCAN_LOCK_BATCH && flush_scan_batch(&mut batch) {
                    aborted = true;
                    break;
                }
            }
            if !aborted && flush_scan_batch(&mut batch) {
                aborted = true;
            }
            if aborted {
                found.clear();
            }
        }
    }

    found.sort_by_key(|(_, _, accessed)| *accessed);

    let evicted = {
        let mut state = inner.state.lock().unwrap_or_else(|e| e.into_inner());
        if scan_start_epoch == 0 && state.clear_epoch == scan_start_epoch {
            let recent = state.entries.drain_in_order();
            let recent_keys: HashSet<&str> = recent.iter().map(|(k, _)| k.as_str()).collect();
            let mut to_insert = Vec::with_capacity(found.len());
            for (key, size, accessed) in found {
                if recent_keys.contains(key.as_str()) || state.removed_during_scan.contains(&key) {
                    continue;
                }
                to_insert.push((key, size, accessed));
            }
            drop(recent_keys);

            let clear_epoch = state.clear_epoch;
            for (key, size, accessed) in to_insert {
                let generation = state.alloc_generation();
                state.entries.insert_tail(
                    key,
                    CacheEntry {
                        size,
                        accessed,
                        generation,
                        clear_epoch,
                    },
                );
                state.total_bytes = state.total_bytes.saturating_add(size);
            }
            for (key, entry) in recent {
                state.entries.insert_tail(key, entry);
            }
        }
        // If `clear()` advanced `clear_epoch` before or during this scan, discard
        // pre-clear scanned entries and preserve any post-clear entries untouched.
        state.scanning = false;
        state.scan_state = ScanState::Done;
        state.removed_during_scan.clear();
        collect_evictions(&mut state, &inner.dir, inner.max_bytes)
    };

    for evicted_path in evicted {
        let _ = fs::remove_file(evicted_path);
    }

    let _ = inner.scan_done_tx.send_replace(true);
}

fn collect_evictions(state: &mut CacheState, dir: &Path, max_bytes: u64) -> Vec<PathBuf> {
    let mut evicted = Vec::new();
    while state.total_bytes > max_bytes && !state.entries.is_empty() {
        if let Some((key, entry)) = state.entries.pop_oldest() {
            state.total_bytes = state.total_bytes.saturating_sub(entry.size);
            evicted.push(dir.join(key));
        }
    }
    evicted
}

fn should_touch_mtime(now: SystemTime, previous: SystemTime) -> bool {
    now.duration_since(previous).unwrap_or(Duration::ZERO) >= DiskImageCache::MTIME_TOUCH_INTERVAL
}

async fn touch_mtime(path: PathBuf, now: SystemTime, await_mtime: bool) {
    let handle = tokio::task::spawn_blocking(move || {
        set_file_mtime(&path, now);
    });
    if await_mtime {
        let _ = handle.await;
    }
}

fn set_file_mtime(path: &Path, mtime: SystemTime) {
    #[cfg(unix)]
    let opened = File::open(path);
    #[cfg(not(unix))]
    let opened = OpenOptions::new().write(true).open(path);

    if let Ok(file) = opened {
        let _ = file.set_modified(mtime);
    } else if let Ok(file) = OpenOptions::new().write(true).open(path) {
        let _ = file.set_modified(mtime);
    }
}

/// Extracts the sanitized lowercase extension from `url`'s last path segment,
/// matching Dart's `Uri.tryParse(url)?.pathSegments.lastOrNull` + `\.([a-z0-9]{1,5})$`.
fn extract_url_extension(url: &str) -> Option<String> {
    // Strip fragment and query first.
    let without_frag = url.split_once('#').map_or(url, |(before, _)| before);
    let without_query = without_frag
        .split_once('?')
        .map_or(without_frag, |(before, _)| before);

    let path = if let Some((scheme, rest)) = without_query.split_once("://") {
        if !is_valid_scheme(scheme) {
            return None;
        }
        let idx = rest.find('/')?;
        &rest[idx..]
    } else {
        match (without_query.find(':'), without_query.find('/')) {
            (Some(colon), Some(slash)) if colon < slash => {
                if !is_valid_scheme(&without_query[..colon]) {
                    return None;
                }
                &without_query[colon + 1..]
            }
            (Some(colon), None) => {
                if !is_valid_scheme(&without_query[..colon]) {
                    return None;
                }
                &without_query[colon + 1..]
            }
            _ => without_query,
        }
    };

    let last_segment = path.rsplit('/').next().unwrap_or("");
    let (_, ext) = last_segment.rsplit_once('.')?;
    if (1..=5).contains(&ext.len()) && ext.bytes().all(|b| b.is_ascii_alphanumeric()) {
        Some(ext.to_ascii_lowercase())
    } else {
        None
    }
}

fn is_valid_scheme(scheme: &str) -> bool {
    let mut bytes = scheme.bytes();
    let Some(first) = bytes.next() else {
        return false;
    };
    first.is_ascii_alphabetic()
        && bytes.all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'-' | b'.'))
}

/// O(1) insertion/access-ordered map (oldest at `head`, newest at `tail`).
struct LruMap<K, V> {
    index: HashMap<K, usize>,
    nodes: Vec<Option<LruNode<K, V>>>,
    free: Vec<usize>,
    head: Option<usize>,
    tail: Option<usize>,
}

struct LruNode<K, V> {
    key: K,
    value: V,
    prev: Option<usize>,
    next: Option<usize>,
}

impl<K, V> LruMap<K, V>
where
    K: Eq + std::hash::Hash + Clone,
{
    fn new() -> Self {
        Self {
            index: HashMap::new(),
            nodes: Vec::new(),
            free: Vec::new(),
            head: None,
            tail: None,
        }
    }

    fn len(&self) -> usize {
        self.index.len()
    }

    fn is_empty(&self) -> bool {
        self.index.is_empty()
    }

    fn contains_key(&self, key: &K) -> bool {
        self.index.contains_key(key)
    }

    fn get(&self, key: &K) -> Option<&V> {
        let &idx = self.index.get(key)?;
        self.nodes[idx].as_ref().map(|node| &node.value)
    }

    fn touch_tail<R>(&mut self, key: &K, f: impl FnOnce(&mut V) -> R) -> Option<R> {
        let &idx = self.index.get(key)?;
        let out = {
            let node = self.nodes[idx].as_mut().expect("indexed node exists");
            f(&mut node.value)
        };
        if self.tail != Some(idx) {
            self.unlink(idx);
            self.push_tail_idx(idx);
        }
        Some(out)
    }

    fn insert_tail(&mut self, key: K, value: V) -> Option<V> {
        if let Some(&idx) = self.index.get(&key) {
            let old = {
                let node = self.nodes[idx].as_mut().expect("indexed node exists");
                std::mem::replace(&mut node.value, value)
            };
            if self.tail != Some(idx) {
                self.unlink(idx);
                self.push_tail_idx(idx);
            }
            return Some(old);
        }

        let node = LruNode {
            key: key.clone(),
            value,
            prev: None,
            next: None,
        };
        let idx = if let Some(slot) = self.free.pop() {
            self.nodes[slot] = Some(node);
            slot
        } else {
            let slot = self.nodes.len();
            self.nodes.push(Some(node));
            slot
        };
        self.index.insert(key, idx);
        self.push_tail_idx(idx);
        None
    }

    fn remove(&mut self, key: &K) -> Option<V> {
        let idx = self.index.remove(key)?;
        self.unlink(idx);
        let node = self.nodes[idx].take().expect("indexed node exists");
        self.free.push(idx);
        Some(node.value)
    }

    fn pop_oldest(&mut self) -> Option<(K, V)> {
        let idx = self.head?;
        self.unlink(idx);
        let node = self.nodes[idx].take().expect("head node exists");
        self.index.remove(&node.key);
        self.free.push(idx);
        Some((node.key, node.value))
    }

    fn drain_in_order(&mut self) -> Vec<(K, V)> {
        let mut out = Vec::with_capacity(self.index.len());
        let mut cursor = self.head;
        while let Some(idx) = cursor {
            let node = self.nodes[idx].take().expect("linked node exists");
            cursor = node.next;
            out.push((node.key, node.value));
        }
        self.index.clear();
        self.nodes.clear();
        self.free.clear();
        self.head = None;
        self.tail = None;
        out
    }

    fn unlink(&mut self, idx: usize) {
        let (prev, next) = {
            let node = self.nodes[idx].as_mut().expect("node exists");
            let pair = (node.prev, node.next);
            node.prev = None;
            node.next = None;
            pair
        };

        if let Some(prev_idx) = prev {
            self.nodes[prev_idx]
                .as_mut()
                .expect("prev node exists")
                .next = next;
        } else {
            self.head = next;
        }

        if let Some(next_idx) = next {
            self.nodes[next_idx]
                .as_mut()
                .expect("next node exists")
                .prev = prev;
        } else {
            self.tail = prev;
        }
    }

    fn push_tail_idx(&mut self, idx: usize) {
        let old_tail = self.tail;
        {
            let node = self.nodes[idx].as_mut().expect("node exists");
            node.prev = old_tail;
            node.next = None;
        }
        if let Some(tail_idx) = old_tail {
            self.nodes[tail_idx]
                .as_mut()
                .expect("tail node exists")
                .next = Some(idx);
        } else {
            self.head = Some(idx);
        }
        self.tail = Some(idx);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lru_touch_tail_updates_in_place_and_reorders() {
        let mut map = LruMap::new();
        map.insert_tail("a".to_owned(), 1u32);
        map.insert_tail("b".to_owned(), 2u32);
        map.insert_tail("c".to_owned(), 3u32);

        assert_eq!(map.touch_tail(&"missing".to_owned(), |v| *v), None);
        assert_eq!(
            map.touch_tail(&"a".to_owned(), |v| {
                *v = 10;
                *v
            }),
            Some(10)
        );
        // Order should now be b (oldest), c, a (newest), with zero extra slots.
        assert_eq!(map.nodes.len(), 3);
        assert_eq!(map.len(), 3);
        assert_eq!(map.pop_oldest(), Some(("b".to_owned(), 2)));
        assert_eq!(map.pop_oldest(), Some(("c".to_owned(), 3)));
        assert_eq!(map.pop_oldest(), Some(("a".to_owned(), 10)));
        assert!(map.is_empty());
    }
}
