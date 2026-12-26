//! Strict random-access ZIP indexer and thread-safe archive handle for Ugoira.
//!
//! Direct port of `lib/core/ugoira/ugoira_zip.dart`: validates EOCD, central
//! directory, local headers, non-overlapping layout, path safety, size/ratio
//! caps, capped raw DEFLATE inflation, and CRC32 before returning any frame.

use std::borrow::Cow;
use std::collections::{HashMap, HashSet};
use std::fs::File;
use std::io::Read;
#[cfg(not(unix))]
use std::io::{Seek, SeekFrom};
#[cfg(unix)]
use std::os::unix::fs::FileExt;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
#[cfg(not(unix))]
use std::sync::Mutex;
#[cfg(unix)]
use std::sync::RwLock;
use std::sync::Arc;

use flate2::read::DeflateDecoder;

use super::{UgoiraArchiveError, UgoiraFrameHeader, UgoiraLimits};

const EOCD_SIG: u32 = 0x0605_4b50;
const CD_SIG: u32 = 0x0201_4b50;
const LOCAL_SIG: u32 = 0x0403_4b50;
const MAX_EOCD_TAIL: u64 = 65_557; // 22-byte EOCD + 65,535-byte max comment
const INFLATE_CHUNK_BYTES: usize = 64 * 1024;
const LOCAL_HEADER_EXTRA_PREFETCH: usize = 64;
const MAX_INFLATE_PREALLOC_BYTES: usize = 4 * 1024 * 1024;

/// A central-directory entry whose local header and byte range were verified.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UgoiraZipEntry {
    pub name: String,
    pub compression_method: u16,
    pub flags: u16,
    pub crc32: u32,
    pub compressed_size: u64,
    pub uncompressed_size: u64,
    pub local_header_offset: u64,
    pub data_offset: u64,
}

/// Validated, immutable index over an Ugoira ZIP archive.
#[derive(Debug, Clone, PartialEq)]
pub struct SafeZipIndex {
    pub entries: Vec<UgoiraZipEntry>,
    pub limits: UgoiraLimits,
    pub archive_length: u64,
    pub central_offset: u64,
    pub total_compressed_bytes: u64,
    pub total_uncompressed_bytes: u64,
}

impl SafeZipIndex {
    /// Returns the archive-wide uncompressed/compressed ratio (`0.0` if empty).
    pub fn compression_ratio(&self) -> f64 {
        if self.total_compressed_bytes == 0 {
            0.0
        } else {
            (self.total_uncompressed_bytes as f64) / (self.total_compressed_bytes as f64)
        }
    }
}

/// Thread-safe (`Send + Sync`) random-access handle over a validated Ugoira ZIP.
///
/// Designed to live directly inside an FFI `RustAutoOpaque<UgoiraArchiveHandle>`
/// without spawning an extra Dart worker isolate: compressed bytes are read
/// under a short file lock (or zero-lock for memory buffers), while DEFLATE
/// inflation and CRC32 run lock-free across caller threads.
pub struct UgoiraArchiveHandle {
    index: SafeZipIndex,
    source: ArchiveSource,
    disposed: AtomicBool,
}

enum ArchiveSource {
    Memory(Arc<[u8]>),
    #[cfg(unix)]
    File(RwLock<Option<File>>),
    #[cfg(not(unix))]
    File(Mutex<Option<File>>),
}

impl UgoiraArchiveHandle {
    /// Indexes and validates an in-memory ZIP against ordered Pixiv metadata frame names.
    pub fn from_bytes<S: AsRef<str>>(
        bytes: Vec<u8>,
        expected_frames: &[S],
        limits: UgoiraLimits,
    ) -> Result<Self, UgoiraArchiveError> {
        let expected: Vec<&str> = expected_frames.iter().map(AsRef::as_ref).collect();
        Self::from_bytes_inner(bytes, Some(&expected), limits)
    }

    /// Indexes and validates an in-memory ZIP without external metadata (standalone CLI/tools).
    pub fn from_bytes_unfiltered(
        bytes: Vec<u8>,
        limits: UgoiraLimits,
    ) -> Result<Self, UgoiraArchiveError> {
        Self::from_bytes_inner(bytes, None, limits)
    }

    /// Opens, indexes, and validates a disk ZIP against ordered Pixiv metadata frame names.
    pub fn open_file<P: AsRef<Path>, S: AsRef<str>>(
        path: P,
        expected_frames: &[S],
        limits: UgoiraLimits,
    ) -> Result<Self, UgoiraArchiveError> {
        let expected: Vec<&str> = expected_frames.iter().map(AsRef::as_ref).collect();
        Self::open_file_inner(path.as_ref(), Some(&expected), limits)
    }

    /// Opens, indexes, and validates a disk ZIP without external metadata (standalone CLI/tools).
    pub fn open_file_unfiltered<P: AsRef<Path>>(
        path: P,
        limits: UgoiraLimits,
    ) -> Result<Self, UgoiraArchiveError> {
        Self::open_file_inner(path.as_ref(), None, limits)
    }

    fn from_bytes_inner(
        bytes: Vec<u8>,
        expected_frames: Option<&[&str]>,
        limits: UgoiraLimits,
    ) -> Result<Self, UgoiraArchiveError> {
        let archive_length = bytes.len() as u64;
        let index = build_index(archive_length, expected_frames, limits, |offset, len| {
            let start =
                usize::try_from(offset).map_err(|_| UgoiraArchiveError::ReadRangeInvalid)?;
            let end = start
                .checked_add(len)
                .ok_or(UgoiraArchiveError::ReadRangeInvalid)?;
            bytes
                .get(start..end)
                .map(Cow::Borrowed)
                .ok_or(UgoiraArchiveError::ReadTruncated)
        })?;
        Ok(Self {
            index,
            source: ArchiveSource::Memory(Arc::from(bytes)),
            disposed: AtomicBool::new(false),
        })
    }

    fn open_file_inner(
        path: &Path,
        expected_frames: Option<&[&str]>,
        limits: UgoiraLimits,
    ) -> Result<Self, UgoiraArchiveError> {
        let mut file =
            File::open(path).map_err(|e| UgoiraArchiveError::ReadFailed(e.to_string()))?;
        let archive_length = file
            .metadata()
            .map_err(|e| UgoiraArchiveError::ReadFailed(e.to_string()))?
            .len();
        let index = build_index(archive_length, expected_frames, limits, |offset, len| {
            read_file_slice(&mut file, offset, len).map(Cow::Owned)
        })?;
        Ok(Self {
            index,
            #[cfg(unix)]
            source: ArchiveSource::File(RwLock::new(Some(file))),
            #[cfg(not(unix))]
            source: ArchiveSource::File(Mutex::new(Some(file))),
            disposed: AtomicBool::new(false),
        })
    }

    pub fn index(&self) -> &SafeZipIndex {
        &self.index
    }

    pub fn entries(&self) -> &[UgoiraZipEntry] {
        &self.index.entries
    }

    pub fn frame_count(&self) -> usize {
        self.index.entries.len()
    }

    pub fn is_disposed(&self) -> bool {
        self.disposed.load(Ordering::Acquire)
    }

    /// Idempotently closes any underlying file handle and rejects future reads.
    pub fn dispose(&self) {
        self.disposed.store(true, Ordering::Release);
        if let ArchiveSource::File(lock) = &self.source {
            #[cfg(unix)]
            let mut guard = lock
                .write()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            #[cfg(not(unix))]
            let mut guard = lock
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            guard.take();
        }
    }

    fn load_verified_frame(&self, index: usize) -> Result<Cow<'_, [u8]>, UgoiraArchiveError> {
        if self.is_disposed() {
            return Err(UgoiraArchiveError::Disposed);
        }
        let entry =
            self.index
                .entries
                .get(index)
                .ok_or(UgoiraArchiveError::FrameIndexOutOfBounds {
                    index,
                    len: self.index.entries.len(),
                })?;
        let compressed_len = usize::try_from(entry.compressed_size)
            .map_err(|_| UgoiraArchiveError::ReadRangeInvalid)?;
        let uncompressed_len = usize::try_from(entry.uncompressed_size)
            .map_err(|_| UgoiraArchiveError::EntrySizeMismatch)?;

        let decoded: Cow<'_, [u8]> = match &self.source {
            ArchiveSource::Memory(bytes) => {
                let start = usize::try_from(entry.data_offset)
                    .map_err(|_| UgoiraArchiveError::ReadRangeInvalid)?;
                let end = start
                    .checked_add(compressed_len)
                    .ok_or(UgoiraArchiveError::ReadRangeInvalid)?;
                let compressed = bytes
                    .get(start..end)
                    .ok_or(UgoiraArchiveError::ReadRangeInvalid)?;
                match entry.compression_method {
                    0 => Cow::Borrowed(compressed),
                    8 => Cow::Owned(inflate_capped(compressed, uncompressed_len)?),
                    _ => return Err(UgoiraArchiveError::CompressionMethodRejected),
                }
            }
            ArchiveSource::File(lock) => {
                let compressed = {
                    #[cfg(unix)]
                    {
                        let guard = lock
                            .read()
                            .unwrap_or_else(|poisoned| poisoned.into_inner());
                        let file = guard.as_ref().ok_or(UgoiraArchiveError::Disposed)?;
                        read_file_slice_at(file, entry.data_offset, compressed_len)?
                    }
                    #[cfg(not(unix))]
                    {
                        let mut guard = lock
                            .lock()
                            .unwrap_or_else(|poisoned| poisoned.into_inner());
                        let file = guard.as_mut().ok_or(UgoiraArchiveError::Disposed)?;
                        read_file_slice(file, entry.data_offset, compressed_len)?
                    }
                };
                // DEFLATE and CRC32 run outside the file lock so concurrent frame
                // reads execute in parallel across worker threads.
                match entry.compression_method {
                    0 => Cow::Owned(compressed),
                    8 => Cow::Owned(inflate_capped(&compressed, uncompressed_len)?),
                    _ => return Err(UgoiraArchiveError::CompressionMethodRejected),
                }
            }
        };

        if decoded.len() != uncompressed_len {
            return Err(UgoiraArchiveError::EntrySizeMismatch);
        }
        if crc32fast::hash(&decoded) != entry.crc32 {
            return Err(UgoiraArchiveError::EntryCrcMismatch);
        }
        Ok(decoded)
    }

    /// Reads, bounds-inflates, and CRC32-verifies the frame at `index`,
    /// passing a borrowed byte slice to `f` without cloning stored (method 0)
    /// frames in memory archives.
    pub fn with_frame_bytes<T, E>(
        &self,
        index: usize,
        f: impl FnOnce(&[u8]) -> Result<T, E>,
    ) -> Result<T, E>
    where
        E: From<UgoiraArchiveError>,
    {
        let decoded = self.load_verified_frame(index)?;
        f(&decoded)
    }

    /// Reads, bounds-inflates, and CRC32-verifies the frame at `index`.
    pub fn read_frame_bytes(&self, index: usize) -> Result<Vec<u8>, UgoiraArchiveError> {
        self.load_verified_frame(index).map(Cow::into_owned)
    }

    /// Reads a frame, parses its image header, and enforces dimension/pixel limits.
    pub fn inspect_frame(&self, index: usize) -> Result<UgoiraFrameHeader, UgoiraArchiveError> {
        self.with_frame_bytes(index, |bytes| {
            let header = UgoiraFrameHeader::parse(bytes)?;
            header.validate(&self.index.limits)?;
            Ok(header)
        })
    }

    /// Verifies decompression, CRC32, and image-header caps for every entry in order.
    pub fn verify_all_frames(&self) -> Result<Vec<UgoiraFrameHeader>, UgoiraArchiveError> {
        let mut headers = Vec::with_capacity(self.frame_count());
        for i in 0..self.frame_count() {
            headers.push(self.inspect_frame(i)?);
        }
        Ok(headers)
    }
}

/// Inflates raw DEFLATE bytes directly into `out`, aborting as soon as output
/// passes `declared_size` (zero 64 KiB scratch buffer copy).
pub fn inflate_capped(
    compressed: &[u8],
    declared_size: usize,
) -> Result<Vec<u8>, UgoiraArchiveError> {
    let initial_cap = declared_size
        .min(compressed.len().saturating_mul(2).max(INFLATE_CHUNK_BYTES))
        .min(MAX_INFLATE_PREALLOC_BYTES);
    let mut out = Vec::with_capacity(initial_cap);
    let limit = (declared_size as u64).saturating_add(1);
    DeflateDecoder::new(compressed)
        .take(limit)
        .read_to_end(&mut out)
        .map_err(|e| UgoiraArchiveError::DecompressionFailed(e.to_string()))?;
    if out.len() > declared_size {
        return Err(UgoiraArchiveError::InflateExceedsDeclaredSize);
    }
    Ok(out)
}

/// Returns true iff `name` is a single flat filename safe against traversal/control chars.
pub fn is_safe_entry_name(name: &str) -> bool {
    if name.is_empty()
        || name.len() > 255
        || name.starts_with('/')
        || name.starts_with('\\')
        || name.contains('/')
        || name.contains('\\')
        || name == "."
        || name == ".."
        || name.contains("..")
    {
        return false;
    }
    !name.bytes().any(|b| b == 0 || b < 0x20 || b == 0x7f)
}

fn build_index<'a, F>(
    archive_length: u64,
    expected_frames: Option<&[&str]>,
    limits: UgoiraLimits,
    mut read_slice: F,
) -> Result<SafeZipIndex, UgoiraArchiveError>
where
    F: FnMut(u64, usize) -> Result<Cow<'a, [u8]>, UgoiraArchiveError>,
{
    limits.validate()?;
    if let Some(frames) = expected_frames {
        validate_expected_frames(frames, &limits)?;
    }
    if archive_length > limits.max_archive_compressed_bytes {
        return Err(UgoiraArchiveError::ArchiveExceedsCompressedLimit);
    }
    let tail_len = archive_length.min(MAX_EOCD_TAIL);
    let tail_offset = archive_length - tail_len;
    let tail = read_slice(tail_offset, tail_len as usize)?;
    let eocd = read_eocd(&tail, archive_length, tail_offset)?;
    let central_size = usize::try_from(eocd.central_size)
        .map_err(|_| UgoiraArchiveError::CentralDirectoryExceedsLimit)?;
    if central_size > limits.max_central_directory_bytes {
        return Err(UgoiraArchiveError::CentralDirectoryExceedsLimit);
    }
    let central = read_slice(eocd.central_offset, central_size)?;
    let parsed = parse_central(&central, archive_length, &eocd, expected_frames, &limits)?;

    let mut entries = Vec::with_capacity(parsed.drafts.len());
    for draft in &parsed.drafts {
        let remaining = archive_length.saturating_sub(draft.local_header_offset);
        let prefetch_len = if remaining < 30 {
            30
        } else {
            30usize
                .saturating_add(draft.name.len())
                .saturating_add(LOCAL_HEADER_EXTRA_PREFETCH)
                .min(usize::try_from(remaining).unwrap_or(usize::MAX))
        };
        let prefetched =
            read_slice(draft.local_header_offset, prefetch_len).map_err(|err| match err {
                UgoiraArchiveError::ReadRangeInvalid | UgoiraArchiveError::ReadTruncated => {
                    UgoiraArchiveError::LocalHeaderRangeInvalid
                }
                other => other,
            })?;
        let local_len = local_header_length(&prefetched)?;
        let fallback_local;
        let local = if local_len <= prefetched.len() {
            &prefetched[..local_len]
        } else {
            fallback_local =
                read_slice(draft.local_header_offset, local_len).map_err(|err| match err {
                    UgoiraArchiveError::ReadRangeInvalid | UgoiraArchiveError::ReadTruncated => {
                        UgoiraArchiveError::LocalHeaderTruncated
                    }
                    other => other,
                })?;
            &fallback_local
        };
        entries.push(complete_entry(
            draft,
            local,
            archive_length,
            eocd.central_offset,
        )?);
    }
    validate_entry_layout(&entries, eocd.central_offset)?;
    let ordered = order_entries(entries, expected_frames)?;
    Ok(SafeZipIndex {
        entries: ordered,
        limits,
        archive_length,
        central_offset: eocd.central_offset,
        total_compressed_bytes: parsed.compressed_total,
        total_uncompressed_bytes: parsed.uncompressed_total,
    })
}

fn validate_expected_frames(
    frames: &[&str],
    limits: &UgoiraLimits,
) -> Result<(), UgoiraArchiveError> {
    if frames.is_empty() || frames.len() > limits.max_frame_count {
        return Err(UgoiraArchiveError::EntryCountMismatch);
    }
    let mut seen = HashSet::with_capacity(frames.len());
    for &name in frames {
        if !is_safe_entry_name(name) || !seen.insert(name) {
            return Err(UgoiraArchiveError::UnexpectedEntryName);
        }
    }
    Ok(())
}

struct Eocd {
    central_offset: u64,
    central_size: u64,
    entry_count: usize,
}

struct EntryDraft {
    name: String,
    compression_method: u16,
    flags: u16,
    crc32: u32,
    compressed_size: u64,
    uncompressed_size: u64,
    local_header_offset: u64,
}

struct ParsedCentral {
    drafts: Vec<EntryDraft>,
    compressed_total: u64,
    uncompressed_total: u64,
}

fn read_eocd(
    bytes: &[u8],
    archive_length: u64,
    base_offset: u64,
) -> Result<Eocd, UgoiraArchiveError> {
    if bytes.len() < 22 {
        return Err(UgoiraArchiveError::ZipEndRecordMissing);
    }
    for i in (0..=bytes.len() - 22).rev() {
        if read_u32_le(bytes, i) != EOCD_SIG {
            continue;
        }
        let comment_len = usize::from(read_u16_le(bytes, i + 20));
        if i + 22 + comment_len != bytes.len() {
            continue;
        }
        let disk = read_u16_le(bytes, i + 4);
        let central_disk = read_u16_le(bytes, i + 6);
        let entries_on_disk = read_u16_le(bytes, i + 8);
        let entries = read_u16_le(bytes, i + 10);
        let central_size = read_u32_le(bytes, i + 12);
        let central_offset = read_u32_le(bytes, i + 16);
        if disk != 0
            || central_disk != 0
            || entries_on_disk != entries
            || entries == u16::MAX
            || central_size == u32::MAX
            || central_offset == u32::MAX
        {
            return Err(UgoiraArchiveError::Zip64OrMultiDiskRejected);
        }
        let central_offset = u64::from(central_offset);
        let central_size = u64::from(central_size);
        let eocd_offset = base_offset
            .checked_add(i as u64)
            .ok_or(UgoiraArchiveError::CentralDirectoryRangeInvalid)?;
        let central_end = central_offset
            .checked_add(central_size)
            .ok_or(UgoiraArchiveError::CentralDirectoryRangeInvalid)?;
        if central_end > archive_length || central_end > eocd_offset {
            return Err(UgoiraArchiveError::CentralDirectoryRangeInvalid);
        }
        return Ok(Eocd {
            central_offset,
            central_size,
            entry_count: usize::from(entries),
        });
    }
    Err(UgoiraArchiveError::ZipEndRecordMissing)
}

fn parse_central(
    central: &[u8],
    archive_length: u64,
    eocd: &Eocd,
    expected_frames: Option<&[&str]>,
    limits: &UgoiraLimits,
) -> Result<ParsedCentral, UgoiraArchiveError> {
    if central.len() > limits.max_central_directory_bytes {
        return Err(UgoiraArchiveError::CentralDirectoryExceedsLimit);
    }
    if eocd.entry_count > limits.max_entry_count || eocd.entry_count > limits.max_frame_count {
        return Err(UgoiraArchiveError::EntryCountMismatch);
    }
    let expected_set: Option<HashSet<&str>> = match expected_frames {
        Some(frames) => {
            if eocd.entry_count != frames.len() {
                return Err(UgoiraArchiveError::EntryCountMismatch);
            }
            Some(frames.iter().copied().collect())
        }
        None => {
            if eocd.entry_count == 0 {
                return Err(UgoiraArchiveError::EntryCountMismatch);
            }
            None
        }
    };

    let mut seen: HashSet<String> = HashSet::with_capacity(eocd.entry_count);
    let mut drafts = Vec::with_capacity(eocd.entry_count);
    let mut offset = 0usize;
    let mut compressed_total = 0u64;
    let mut uncompressed_total = 0u64;

    for _ in 0..eocd.entry_count {
        if offset.checked_add(46).is_none_or(|end| end > central.len())
            || read_u32_le(central, offset) != CD_SIG
        {
            return Err(UgoiraArchiveError::CentralDirectoryEntryMalformed);
        }
        let flags = read_u16_le(central, offset + 8);
        let compression = read_u16_le(central, offset + 10);
        let crc32 = read_u32_le(central, offset + 16);
        let compressed_raw = read_u32_le(central, offset + 20);
        let uncompressed_raw = read_u32_le(central, offset + 24);
        let name_len = usize::from(read_u16_le(central, offset + 28));
        let extra_len = usize::from(read_u16_le(central, offset + 30));
        let comment_len = usize::from(read_u16_le(central, offset + 32));
        let disk_number = read_u16_le(central, offset + 34);
        let local_header_raw = read_u32_le(central, offset + 42);

        let compressed_size = u64::from(compressed_raw);
        let uncompressed_size = u64::from(uncompressed_raw);
        let local_header_offset = u64::from(local_header_raw);

        if compressed_raw == u32::MAX
            || uncompressed_raw == u32::MAX
            || local_header_raw == u32::MAX
            || (flags & 0x1) != 0
            || disk_number != 0
            || (compression != 0 && compression != 8)
            || uncompressed_size > limits.max_frame_uncompressed_bytes
        {
            return Err(UgoiraArchiveError::UnsupportedEntryFeature);
        }

        let record_len = 46usize
            .checked_add(name_len)
            .and_then(|v| v.checked_add(extra_len))
            .and_then(|v| v.checked_add(comment_len))
            .ok_or(UgoiraArchiveError::EntryRangeInvalid)?;
        let next_offset = offset
            .checked_add(record_len)
            .ok_or(UgoiraArchiveError::EntryRangeInvalid)?;
        if next_offset > central.len()
            || archive_length < 30
            || local_header_offset > archive_length - 30
        {
            return Err(UgoiraArchiveError::EntryRangeInvalid);
        }

        let name = decode_utf8_name(&central[offset + 46..offset + 46 + name_len])?;
        if !is_safe_entry_name(&name)
            || expected_set
                .as_ref()
                .is_some_and(|expected| !expected.contains(name.as_str()))
            || !seen.insert(name.clone())
        {
            return Err(UgoiraArchiveError::UnexpectedEntryName);
        }

        compressed_total = compressed_total
            .checked_add(compressed_size)
            .ok_or(UgoiraArchiveError::ArchiveSizeLimitExceeded)?;
        uncompressed_total = uncompressed_total
            .checked_add(uncompressed_size)
            .ok_or(UgoiraArchiveError::ArchiveSizeLimitExceeded)?;
        if compressed_total > limits.max_archive_compressed_bytes
            || uncompressed_total > limits.max_archive_uncompressed_bytes
        {
            return Err(UgoiraArchiveError::ArchiveSizeLimitExceeded);
        }

        drafts.push(EntryDraft {
            name,
            compression_method: compression,
            flags,
            crc32,
            compressed_size,
            uncompressed_size,
            local_header_offset,
        });
        offset = next_offset;
    }

    if offset != central.len()
        || expected_set
            .as_ref()
            .is_some_and(|expected| seen.len() != expected.len())
    {
        return Err(UgoiraArchiveError::CentralDirectoryTrailingOrMissing);
    }

    if (compressed_total == 0 && uncompressed_total > 0)
        || (compressed_total > 0
            && (uncompressed_total as f64) / (compressed_total as f64)
                > limits.max_compression_ratio)
    {
        return Err(UgoiraArchiveError::CompressionRatioExceeded);
    }

    Ok(ParsedCentral {
        drafts,
        compressed_total,
        uncompressed_total,
    })
}

fn local_header_length(prefix: &[u8]) -> Result<usize, UgoiraArchiveError> {
    if prefix.len() < 30 || read_u32_le(prefix, 0) != LOCAL_SIG {
        return Err(UgoiraArchiveError::LocalHeaderMalformed);
    }
    let name_len = usize::from(read_u16_le(prefix, 26));
    let extra_len = usize::from(read_u16_le(prefix, 28));
    30usize
        .checked_add(name_len)
        .and_then(|v| v.checked_add(extra_len))
        .ok_or(UgoiraArchiveError::LocalHeaderTruncated)
}

fn complete_entry(
    draft: &EntryDraft,
    local: &[u8],
    archive_length: u64,
    central_offset: u64,
) -> Result<UgoiraZipEntry, UgoiraArchiveError> {
    if local.len() < 30 || read_u32_le(local, 0) != LOCAL_SIG {
        return Err(UgoiraArchiveError::LocalHeaderMalformed);
    }
    let local_flags = read_u16_le(local, 6);
    let local_compression = read_u16_le(local, 8);
    let local_crc = read_u32_le(local, 14);
    let local_compressed = u64::from(read_u32_le(local, 18));
    let local_uncompressed = u64::from(read_u32_le(local, 22));
    let name_len = usize::from(read_u16_le(local, 26));
    let extra_len = usize::from(read_u16_le(local, 28));
    let required_len = 30usize
        .checked_add(name_len)
        .and_then(|v| v.checked_add(extra_len))
        .ok_or(UgoiraArchiveError::LocalHeaderTruncated)?;
    if required_len > local.len() {
        return Err(UgoiraArchiveError::LocalHeaderTruncated);
    }

    let local_name = decode_utf8_name(&local[30..30 + name_len])?;
    let sizes_mismatch = (draft.flags & 0x8) == 0
        && (local_crc != draft.crc32
            || local_compressed != draft.compressed_size
            || local_uncompressed != draft.uncompressed_size);
    if local_name != draft.name
        || local_flags != draft.flags
        || local_compression != draft.compression_method
        || sizes_mismatch
    {
        return Err(UgoiraArchiveError::LocalAndCentralHeadersDiffer);
    }

    let data_offset = draft
        .local_header_offset
        .checked_add(required_len as u64)
        .ok_or(UgoiraArchiveError::EntryDataRangeInvalid)?;
    let data_end = data_offset
        .checked_add(draft.compressed_size)
        .ok_or(UgoiraArchiveError::EntryDataRangeInvalid)?;
    if data_end > archive_length || data_end > central_offset {
        return Err(UgoiraArchiveError::EntryDataRangeInvalid);
    }

    Ok(UgoiraZipEntry {
        name: draft.name.clone(),
        compression_method: draft.compression_method,
        flags: draft.flags,
        crc32: draft.crc32,
        compressed_size: draft.compressed_size,
        uncompressed_size: draft.uncompressed_size,
        local_header_offset: draft.local_header_offset,
        data_offset,
    })
}

fn validate_entry_layout(
    entries: &[UgoiraZipEntry],
    central_offset: u64,
) -> Result<(), UgoiraArchiveError> {
    let mut ranges: Vec<(u64, u64)> = Vec::with_capacity(entries.len());
    for entry in entries {
        let end = entry
            .data_offset
            .checked_add(entry.compressed_size)
            .ok_or(UgoiraArchiveError::EntriesOverlap)?;
        ranges.push((entry.local_header_offset, end));
    }
    ranges.sort_unstable_by_key(|&(start, _)| start);
    let mut previous_end = 0u64;
    for (start, end) in ranges {
        if end < start || end > central_offset || start < previous_end {
            return Err(UgoiraArchiveError::EntriesOverlap);
        }
        previous_end = end;
    }
    Ok(())
}

fn order_entries(
    entries: Vec<UgoiraZipEntry>,
    expected_frames: Option<&[&str]>,
) -> Result<Vec<UgoiraZipEntry>, UgoiraArchiveError> {
    let Some(frames) = expected_frames else {
        return Ok(entries);
    };
    let mut by_name: HashMap<String, UgoiraZipEntry> = entries
        .into_iter()
        .map(|entry| (entry.name.clone(), entry))
        .collect();
    let mut ordered = Vec::with_capacity(frames.len());
    for &frame in frames {
        let entry = by_name
            .remove(frame)
            .ok_or(UgoiraArchiveError::MissingMetadataFrame)?;
        ordered.push(entry);
    }
    Ok(ordered)
}

fn decode_utf8_name(bytes: &[u8]) -> Result<String, UgoiraArchiveError> {
    std::str::from_utf8(bytes)
        .map(str::to_owned)
        .map_err(|_| UgoiraArchiveError::EntryNameNotUtf8)
}

#[cfg(unix)]
fn read_file_slice_at(file: &File, offset: u64, len: usize) -> Result<Vec<u8>, UgoiraArchiveError> {
    let mut buf = vec![0u8; len];
    file.read_exact_at(&mut buf, offset).map_err(|e| {
        if e.kind() == std::io::ErrorKind::UnexpectedEof {
            UgoiraArchiveError::ReadTruncated
        } else {
            UgoiraArchiveError::ReadFailed(e.to_string())
        }
    })?;
    Ok(buf)
}

fn read_file_slice(
    file: &mut File,
    offset: u64,
    len: usize,
) -> Result<Vec<u8>, UgoiraArchiveError> {
    #[cfg(unix)]
    {
        read_file_slice_at(file, offset, len)
    }
    #[cfg(not(unix))]
    {
        file.seek(SeekFrom::Start(offset))
            .map_err(|e| UgoiraArchiveError::ReadFailed(e.to_string()))?;
        let mut buf = vec![0u8; len];
        file.read_exact(&mut buf).map_err(|e| {
            if e.kind() == std::io::ErrorKind::UnexpectedEof {
                UgoiraArchiveError::ReadTruncated
            } else {
                UgoiraArchiveError::ReadFailed(e.to_string())
            }
        })?;
        Ok(buf)
    }
}

const fn read_u16_le(bytes: &[u8], offset: usize) -> u16 {
    u16::from_le_bytes([bytes[offset], bytes[offset + 1]])
}

const fn read_u32_le(bytes: &[u8], offset: usize) -> u32 {
    u32::from_le_bytes([
        bytes[offset],
        bytes[offset + 1],
        bytes[offset + 2],
        bytes[offset + 3],
    ])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn handle_is_send_and_sync() {
        fn assert_send_sync<T: Send + Sync>() {}
        assert_send_sync::<UgoiraArchiveHandle>();
    }

    #[test]
    fn validate_entry_layout_rejects_overlapping_ranges() {
        let entries = vec![
            UgoiraZipEntry {
                name: "000000.png".to_owned(),
                compression_method: 0,
                flags: 0,
                crc32: 0,
                compressed_size: 20,
                uncompressed_size: 20,
                local_header_offset: 0,
                data_offset: 40,
            },
            UgoiraZipEntry {
                name: "000001.png".to_owned(),
                compression_method: 0,
                flags: 0,
                crc32: 0,
                compressed_size: 20,
                uncompressed_size: 20,
                local_header_offset: 50,
                data_offset: 90,
            },
        ];
        assert_eq!(
            validate_entry_layout(&entries, 200),
            Err(UgoiraArchiveError::EntriesOverlap)
        );
    }

    #[test]
    fn build_index_preserves_io_read_failed_on_local_header() {
        // Minimal valid 1-entry stored ZIP bytes; inject ReadFailed on the local-header read.
        let mut zip = Vec::new();
        let name = b"000000.png";
        let data = b"x";
        let crc = crc32fast::hash(data);
        // Local header (30 + 10 = 40) + 1 byte payload = 41
        zip.extend_from_slice(&LOCAL_SIG.to_le_bytes());
        zip.extend_from_slice(&20u16.to_le_bytes());
        zip.extend_from_slice(&0u16.to_le_bytes());
        zip.extend_from_slice(&0u16.to_le_bytes());
        zip.extend_from_slice(&0u32.to_le_bytes());
        zip.extend_from_slice(&crc.to_le_bytes());
        zip.extend_from_slice(&1u32.to_le_bytes());
        zip.extend_from_slice(&1u32.to_le_bytes());
        zip.extend_from_slice(&(name.len() as u16).to_le_bytes());
        zip.extend_from_slice(&0u16.to_le_bytes());
        zip.extend_from_slice(name);
        zip.extend_from_slice(data);
        let cd_offset = zip.len() as u32;
        // Central directory
        zip.extend_from_slice(&CD_SIG.to_le_bytes());
        zip.extend_from_slice(&20u16.to_le_bytes());
        zip.extend_from_slice(&20u16.to_le_bytes());
        zip.extend_from_slice(&0u16.to_le_bytes());
        zip.extend_from_slice(&0u16.to_le_bytes());
        zip.extend_from_slice(&0u32.to_le_bytes());
        zip.extend_from_slice(&crc.to_le_bytes());
        zip.extend_from_slice(&1u32.to_le_bytes());
        zip.extend_from_slice(&1u32.to_le_bytes());
        zip.extend_from_slice(&(name.len() as u16).to_le_bytes());
        zip.extend_from_slice(&0u16.to_le_bytes());
        zip.extend_from_slice(&0u16.to_le_bytes());
        zip.extend_from_slice(&0u16.to_le_bytes());
        zip.extend_from_slice(&0u16.to_le_bytes());
        zip.extend_from_slice(&0u32.to_le_bytes());
        zip.extend_from_slice(&0u32.to_le_bytes());
        zip.extend_from_slice(name);
        let cd_size = (zip.len() as u32) - cd_offset;
        // EOCD
        zip.extend_from_slice(&EOCD_SIG.to_le_bytes());
        zip.extend_from_slice(&0u32.to_le_bytes());
        zip.extend_from_slice(&1u16.to_le_bytes());
        zip.extend_from_slice(&1u16.to_le_bytes());
        zip.extend_from_slice(&cd_size.to_le_bytes());
        zip.extend_from_slice(&cd_offset.to_le_bytes());
        zip.extend_from_slice(&0u16.to_le_bytes());

        let mut call = 0usize;
        let res = build_index(
            zip.len() as u64,
            Some(&["000000.png"]),
            UgoiraLimits::default(),
            |off, len| {
                call += 1;
                if call == 3 {
                    return Err(UgoiraArchiveError::ReadFailed("EIO".to_owned()));
                }
                let start = off as usize;
                Ok(Cow::Borrowed(&zip[start..start + len]))
            },
        );
        assert_eq!(res, Err(UgoiraArchiveError::ReadFailed("EIO".to_owned())));
    }

    #[test]
    fn build_index_prefetches_local_header_in_one_read_and_falls_back_for_large_extra() {
        let make_zip = |extra_len: usize| -> Vec<u8> {
            let mut zip = Vec::new();
            let name = b"000000.png";
            let data = b"hello";
            let crc = crc32fast::hash(data);
            zip.extend_from_slice(&LOCAL_SIG.to_le_bytes());
            zip.extend_from_slice(&20u16.to_le_bytes());
            zip.extend_from_slice(&0u16.to_le_bytes());
            zip.extend_from_slice(&0u16.to_le_bytes());
            zip.extend_from_slice(&0u16.to_le_bytes());
            zip.extend_from_slice(&0u16.to_le_bytes());
            zip.extend_from_slice(&crc.to_le_bytes());
            zip.extend_from_slice(&(data.len() as u32).to_le_bytes());
            zip.extend_from_slice(&(data.len() as u32).to_le_bytes());
            zip.extend_from_slice(&(name.len() as u16).to_le_bytes());
            zip.extend_from_slice(&(extra_len as u16).to_le_bytes());
            zip.extend_from_slice(name);
            zip.resize(zip.len() + extra_len, 0xaa);
            zip.extend_from_slice(data);
            let cd_offset = zip.len() as u32;
            zip.extend_from_slice(&CD_SIG.to_le_bytes());
            zip.extend_from_slice(&20u16.to_le_bytes());
            zip.extend_from_slice(&20u16.to_le_bytes());
            zip.extend_from_slice(&0u16.to_le_bytes());
            zip.extend_from_slice(&0u16.to_le_bytes());
            zip.extend_from_slice(&0u32.to_le_bytes());
            zip.extend_from_slice(&crc.to_le_bytes());
            zip.extend_from_slice(&(data.len() as u32).to_le_bytes());
            zip.extend_from_slice(&(data.len() as u32).to_le_bytes());
            zip.extend_from_slice(&(name.len() as u16).to_le_bytes());
            zip.extend_from_slice(&0u16.to_le_bytes());
            zip.extend_from_slice(&0u16.to_le_bytes());
            zip.extend_from_slice(&0u16.to_le_bytes());
            zip.extend_from_slice(&0u16.to_le_bytes());
            zip.extend_from_slice(&0u32.to_le_bytes());
            zip.extend_from_slice(&0u32.to_le_bytes());
            zip.extend_from_slice(name);
            let cd_size = (zip.len() as u32) - cd_offset;
            zip.extend_from_slice(&EOCD_SIG.to_le_bytes());
            zip.extend_from_slice(&0u32.to_le_bytes());
            zip.extend_from_slice(&1u16.to_le_bytes());
            zip.extend_from_slice(&1u16.to_le_bytes());
            zip.extend_from_slice(&cd_size.to_le_bytes());
            zip.extend_from_slice(&cd_offset.to_le_bytes());
            zip.extend_from_slice(&0u16.to_le_bytes());
            zip
        };

        let small = make_zip(16);
        let mut small_reads = 0usize;
        build_index(
            small.len() as u64,
            Some(&["000000.png"]),
            UgoiraLimits::default(),
            |off, len| {
                small_reads += 1;
                let s = off as usize;
                Ok(Cow::Borrowed(&small[s..s + len]))
            },
        )
        .unwrap();
        assert_eq!(small_reads, 3); // tail + CD + single local header read

        let large = make_zip(96);
        let mut large_reads = 0usize;
        build_index(
            large.len() as u64,
            Some(&["000000.png"]),
            UgoiraLimits::default(),
            |off, len| {
                large_reads += 1;
                let s = off as usize;
                Ok(Cow::Borrowed(&large[s..s + len]))
            },
        )
        .unwrap();
        assert_eq!(large_reads, 4); // tail + CD + prefetch + full fallback read
    }
}
