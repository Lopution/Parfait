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
    tmp_nonce: u64,
    next_generation: u64,
    total_bytes: u64,
    scanning: bool,
    scan_state: ScanState,
}

#[derive(Debug, Clone, Copy)]
struct CacheEntry {
    size: u64,
    accessed: SystemTime,
    generation: u64,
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

    /// Looks up `(path, byte_size)` for `url`.
    ///
    /// Pass `await_mtime = false` on scroll hot paths to avoid awaiting inode
    /// mtime updates on the caller's critical path.
    pub async fn lookup_entry(&self, url: &str, await_mtime: bool) -> Option<(PathBuf, u64)> {
        let key = Self::key_for(url);
        let path = self.file_path(&key);
        let now = (self.inner.clock)();

        let initial = {
            let state = self.inner.state.lock().unwrap();
            match state.entries.get(&key) {
                Some(entry) => LookupBranch::Indexed(*entry),
                None if state.scanning && !state.removed_during_scan.contains(&key) => {
                    LookupBranch::ProbeDeferred
                }
                None => return None,
            }
        };

        match initial {
            LookupBranch::ProbeDeferred => {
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
                    if state.removed_during_scan.contains(&key) {
                        DeferredOutcome::Miss
                    } else if !state.scanning {
                        match state.entries.remove(&key) {
                            None => DeferredOutcome::Miss,
                            Some(current) => {
                                let touch = should_touch_mtime(now, current.accessed);
                                let next_accessed = if touch { now } else { current.accessed };
                                let generation = state.alloc_generation();
                                state.entries.insert_tail(
                                    key,
                                    CacheEntry {
                                        size: current.size,
                                        accessed: next_accessed,
                                        generation,
                                    },
                                );
                                if touch {
                                    DeferredOutcome::HitTouch {
                                        size: current.size,
                                        previous: None,
                                    }
                                } else {
                                    DeferredOutcome::HitNoTouch(current.size)
                                }
                            }
                        }
                    } else if let Some(existing) = state.entries.remove(&key) {
                        state.entries.insert_tail(key, existing);
                        DeferredOutcome::HitNoTouch(existing.size)
                    } else {
                        let generation = state.alloc_generation();
                        state.entries.insert_tail(
                            key,
                            CacheEntry {
                                size: disk_size,
                                accessed: now,
                                generation,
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
                    let current = state.entries.remove(&key)?;
                    let touch = should_touch_mtime(now, current.accessed);
                    let next_accessed = if touch { now } else { current.accessed };
                    let generation = state.alloc_generation();
                    state.entries.insert_tail(
                        key,
                        CacheEntry {
                            size: current.size,
                            accessed: next_accessed,
                            generation,
                        },
                    );
                    (current.size, touch)
                };

                if touch {
                    touch_mtime(path.clone(), now, await_mtime).await;
                }
                Some((path, size))
            }
        }
    }

    /// Streams `body` into a temp file (buffered in 256 KiB writes) and commits
    /// it atomically under `url`'s content-addressed key.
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
    ) -> Result<PathBuf, ImageStoreError<ImageCacheError, E>>
    where
        S: Stream<Item = Result<B, E>>,
        B: AsRef<[u8]> + Send + 'static,
    {
        let key = Self::key_for(url);
        let now_micros = (self.inner.clock)()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_micros();
        let tmp_name = {
            let mut state = self.inner.state.lock().unwrap();
            state.tmp_nonce += 1;
            let name = format!("{key}.tmp-{now_micros}-{}", state.tmp_nonce);
            state.active_tmp_names.insert(name.clone());
            name
        };
        let tmp_path = self.inner.dir.join(&tmp_name);
        let final_path = self.file_path(&key);

        let mut guard = ActiveTmpGuard {
            inner: Arc::clone(&self.inner),
            tmp_name,
            tmp_path: tmp_path.clone(),
            active: true,
            needs_delete: false,
        };

        // Open temp file (recreating the cache directory on demand if the OS
        // cleared it while running). Drop `body` immediately on failure so any
        // upstream stream/socket cancels right away.
        let dir_for_open = self.inner.dir.clone();
        let tmp_for_open = tmp_path.clone();
        let open_res = tokio::task::spawn_blocking(move || match File::create(&tmp_for_open) {
            Ok(file) => Ok(file),
            Err(_) => {
                fs::create_dir_all(&dir_for_open)?;
                File::create(&tmp_for_open)
            }
        })
        .await
        .map_err(|err| ImageStoreError::Store(ImageCacheError::Io(std::io::Error::other(err))))?;

        let mut file = match open_res {
            Ok(file) => {
                guard.needs_delete = true;
                file
            }
            Err(err) => {
                drop(body);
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
                        let write_res = tokio::task::spawn_blocking(move || {
                            let res = file.write_all(chunk.as_ref());
                            (file, res)
                        })
                        .await;
                        match write_res {
                            Ok((returned_file, Ok(()))) => file = returned_file,
                            Ok((returned_file, Err(err))) => {
                                cleanup_failed_write(returned_file, tmp_path, &mut guard).await;
                                return Err(ImageStoreError::Store(ImageCacheError::Io(err)));
                            }
                            Err(err) => {
                                guard.needs_delete = true;
                                return Err(ImageStoreError::Store(ImageCacheError::Io(
                                    std::io::Error::other(err),
                                )));
                            }
                        }
                    } else {
                        buffer.extend_from_slice(chunk.as_ref());
                        if buffer.len() >= Self::WRITE_BUFFER_BYTES {
                            let to_write = std::mem::take(&mut buffer);
                            let write_res = tokio::task::spawn_blocking(move || {
                                let res = file.write_all(&to_write);
                                (file, to_write, res)
                            })
                            .await;
                            match write_res {
                                Ok((returned_file, mut returned_buf, Ok(()))) => {
                                    file = returned_file;
                                    returned_buf.clear();
                                    buffer = returned_buf;
                                }
                                Ok((returned_file, _, Err(err))) => {
                                    cleanup_failed_write(returned_file, tmp_path, &mut guard).await;
                                    return Err(ImageStoreError::Store(ImageCacheError::Io(err)));
                                }
                                Err(err) => {
                                    guard.needs_delete = true;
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
                    cleanup_failed_write(file, tmp_path, &mut guard).await;
                    return Err(ImageStoreError::Stream(stream_err));
                }
                None => break,
            }
        }

        // Flush tail buffer, close handle, validate expected length, and rename atomically.
        let tmp_for_commit = tmp_path.clone();
        let final_for_commit = final_path.clone();
        let commit_res = tokio::task::spawn_blocking(move || -> Result<(), ImageCacheError> {
            let result = (|| -> Result<(), ImageCacheError> {
                if !buffer.is_empty() {
                    file.write_all(&buffer)?;
                }
                file.flush()?;
                drop(file);
                if let Some(expected) = expected_length {
                    if expected != written {
                        let _ = fs::remove_file(&tmp_for_commit);
                        return Err(ImageCacheError::Incomplete {
                            path: tmp_for_commit.clone(),
                            expected,
                            received: written,
                        });
                    }
                }
                fs::rename(&tmp_for_commit, &final_for_commit)?;
                Ok(())
            })();
            if result.is_err() {
                let _ = fs::remove_file(&tmp_for_commit);
            }
            result
        })
        .await;

        match commit_res {
            Ok(Ok(())) => {
                guard.needs_delete = false;
            }
            Ok(Err(err)) => {
                guard.needs_delete = false;
                guard.release_active();
                return Err(ImageStoreError::Store(err));
            }
            Err(err) => {
                return Err(ImageStoreError::Store(ImageCacheError::Io(
                    std::io::Error::other(err),
                )));
            }
        }

        // Index the committed file BEFORE releasing `active_tmp_names` so a
        // concurrent `clear()` never sees a gap where `key` is neither in
        // `state.entries` nor protected by an active `{key}.tmp-` writer.
        let evicted = self.track_entry(key, written);
        guard.release_active();
        if !evicted.is_empty() {
            let _ = tokio::task::spawn_blocking(move || {
                for evicted_path in evicted {
                    let _ = fs::remove_file(evicted_path);
                }
            })
            .await;
        }

        Ok(final_path)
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
            Ok(path) => Ok(path),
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
            Ok(path) => Ok(path),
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
        let active_tmps = {
            let mut state = self.inner.state.lock().unwrap_or_else(|e| e.into_inner());
            let existing = state.entries.drain_in_order();
            if state.scanning {
                for (key, _) in existing {
                    state.removed_during_scan.insert(key);
                }
            }
            state.total_bytes = 0;
            state.active_tmp_names.clone()
        };

        let dir = self.inner.dir.clone();
        let inner = Arc::clone(&self.inner);
        tokio::task::spawn_blocking(move || -> Result<(), ImageCacheError> {
            let read_dir = match fs::read_dir(&dir) {
                Ok(rd) => rd,
                Err(err) if err.kind() == std::io::ErrorKind::NotFound => return Ok(()),
                Err(err) => return Err(ImageCacheError::Io(err)),
            };
            for entry in read_dir.flatten() {
                let path = entry.path();
                let Ok(meta) = entry.metadata() else {
                    continue;
                };
                if !meta.is_file() {
                    continue;
                }
                let Some(name) = entry.file_name().to_str().map(str::to_owned) else {
                    continue;
                };
                let should_skip = {
                    let mut state = inner.state.lock().unwrap_or_else(|e| e.into_inner());
                    let tmp_prefix = format!("{name}.tmp-");
                    let protected = active_tmps.contains(&name)
                        || state.active_tmp_names.contains(&name)
                        || state.entries.get(&name).is_some()
                        || state
                            .active_tmp_names
                            .iter()
                            .any(|t| t.starts_with(&tmp_prefix));
                    if !protected && DiskImageCache::is_valid_key(&name) && state.scanning {
                        state.removed_during_scan.insert(name);
                    }
                    protected
                };
                if should_skip {
                    continue;
                }
                let _ = fs::remove_file(&path);
            }
            Ok(())
        })
        .await
        .map_err(|err| ImageCacheError::Io(std::io::Error::other(err)))?
    }

    fn scan_sync(&self) -> Result<(), ImageCacheError> {
        let mut found = Vec::new();
        for entry in fs::read_dir(&self.inner.dir)? {
            let entry = entry?;
            let path = entry.path();
            let Ok(meta) = entry.metadata() else {
                continue;
            };
            if !meta.is_file() {
                continue;
            }
            let Some(name) = entry.file_name().to_str().map(str::to_owned) else {
                continue;
            };
            if name.contains(".tmp") {
                let _ = fs::remove_file(&path);
                continue;
            }
            if !Self::is_valid_key(&name) {
                continue;
            }
            let accessed = meta.modified().unwrap_or_else(|_| (self.inner.clock)());
            found.push((name, meta.len(), accessed));
        }

        found.sort_by_key(|(_, _, accessed)| *accessed);

        let evicted = {
            let mut state = self.inner.state.lock().unwrap();
            for (name, size, accessed) in found {
                let generation = state.alloc_generation();
                state.entries.insert_tail(
                    name,
                    CacheEntry {
                        size,
                        accessed,
                        generation,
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

    fn track_entry(&self, key: String, size: u64) -> Vec<PathBuf> {
        let now = (self.inner.clock)();
        let mut state = self.inner.state.lock().unwrap();
        state.removed_during_scan.remove(&key);
        if let Some(existing) = state.entries.remove(&key) {
            state.total_bytes = state.total_bytes.saturating_sub(existing.size);
        }
        let generation = state.alloc_generation();
        state.entries.insert_tail(
            key,
            CacheEntry {
                size,
                accessed: now,
                generation,
            },
        );
        state.total_bytes = state.total_bytes.saturating_add(size);
        if state.scanning {
            Vec::new()
        } else {
            collect_evictions(&mut state, &self.inner.dir, self.inner.max_bytes)
        }
    }

    fn file_path(&self, key: &str) -> PathBuf {
        self.inner.dir.join(key)
    }
}

enum LookupBranch {
    Indexed(CacheEntry),
    ProbeDeferred,
}

impl CacheState {
    fn new(scanning: bool, scan_state: ScanState) -> Self {
        Self {
            entries: LruMap::new(),
            removed_during_scan: HashSet::new(),
            active_tmp_names: HashSet::new(),
            tmp_nonce: 0,
            next_generation: 0,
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

struct ActiveTmpGuard {
    inner: Arc<CacheInner>,
    tmp_name: String,
    tmp_path: PathBuf,
    active: bool,
    needs_delete: bool,
}

impl ActiveTmpGuard {
    fn release_active(&mut self) {
        if self.active {
            self.active = false;
            self.inner
                .state
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .active_tmp_names
                .remove(&self.tmp_name);
        }
    }
}

impl Drop for ActiveTmpGuard {
    fn drop(&mut self) {
        if self.needs_delete {
            let _ = fs::remove_file(&self.tmp_path);
            self.needs_delete = false;
        }
        self.release_active();
    }
}

async fn cleanup_failed_write(file: File, tmp_path: PathBuf, guard: &mut ActiveTmpGuard) {
    let _ = tokio::task::spawn_blocking(move || {
        drop(file);
        let _ = fs::remove_file(&tmp_path);
    })
    .await;
    guard.needs_delete = false;
}

fn run_deferred_scan(inner: &CacheInner) {
    let mut found = Vec::new();
    if let Ok(read_dir) = fs::read_dir(&inner.dir) {
        for entry in read_dir.flatten() {
            let path = entry.path();
            let Some(name) = entry.file_name().to_str().map(str::to_owned) else {
                continue;
            };
            if name.contains(".tmp") {
                let is_active = inner.state.lock().unwrap().active_tmp_names.contains(&name);
                if !is_active {
                    let _ = fs::remove_file(&path);
                }
                continue;
            }
            if !DiskImageCache::is_valid_key(&name) {
                continue;
            }
            let skip = {
                let state = inner.state.lock().unwrap();
                state.entries.contains_key(&name) || state.removed_during_scan.contains(&name)
            };
            if skip {
                continue;
            }
            let Ok(meta) = fs::metadata(&path) else {
                continue;
            };
            if !meta.is_file() {
                continue;
            }
            let accessed = meta.modified().unwrap_or_else(|_| (inner.clock)());
            found.push((name, meta.len(), accessed));
        }
    }

    found.sort_by_key(|(_, _, accessed)| *accessed);

    let evicted = {
        let mut state = inner.state.lock().unwrap();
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

        for (key, size, accessed) in to_insert {
            let generation = state.alloc_generation();
            state.entries.insert_tail(
                key,
                CacheEntry {
                    size,
                    accessed,
                    generation,
                },
            );
            state.total_bytes = state.total_bytes.saturating_add(size);
        }
        for (key, entry) in recent {
            state.entries.insert_tail(key, entry);
        }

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
