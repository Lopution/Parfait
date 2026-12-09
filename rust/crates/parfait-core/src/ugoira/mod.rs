//! Safe Ugoira archive indexing, bounded DEFLATE decompression, and image
//! frame-header inspection.
//!
//! Mirrors `lib/core/ugoira/ugoira_limits.dart` and `lib/core/ugoira/ugoira_zip.dart`
//! so every safety rail runs before allocating decoded frame buffers.

pub mod frame_header;
pub mod limits;
pub mod zip_index;

use std::fmt;

pub use frame_header::{UgoiraFrameHeader, UgoiraImageFormat};
pub use limits::{UgoiraLimits, MAX_UGOIRA_FRAME_DELAY_MS};
pub use zip_index::{
    inflate_capped, is_safe_entry_name, SafeZipIndex, UgoiraArchiveHandle, UgoiraZipEntry,
};

/// Strict Ugoira archive / frame-header error matching Dart's `UgoiraArchiveException`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UgoiraArchiveError {
    InvalidLimits(String),
    ArchiveExceedsCompressedLimit,
    CentralDirectoryExceedsLimit,
    ZipEndRecordMissing,
    Zip64OrMultiDiskRejected,
    CentralDirectoryRangeInvalid,
    EntryCountMismatch,
    CentralDirectoryEntryMalformed,
    UnsupportedEntryFeature,
    EntryRangeInvalid,
    EntryNameNotUtf8,
    UnexpectedEntryName,
    ArchiveSizeLimitExceeded,
    CentralDirectoryTrailingOrMissing,
    CompressionRatioExceeded,
    LocalHeaderRangeInvalid,
    LocalHeaderMalformed,
    LocalHeaderTruncated,
    LocalAndCentralHeadersDiffer,
    EntryDataRangeInvalid,
    EntriesOverlap,
    MissingMetadataFrame,
    CompressionMethodRejected,
    InflateExceedsDeclaredSize,
    EntrySizeMismatch,
    EntryCrcMismatch,
    DecompressionFailed(String),
    ReadRangeInvalid,
    ReadTruncated,
    ReadFailed(String),
    Disposed,
    FrameIndexOutOfBounds { index: usize, len: usize },
    FrameDimensionsExceedLimit,
    PngHeaderMalformed,
    JpegMarkerMalformed,
    JpegDimensionsMissing,
    GifHeaderMalformed,
    WebpHeaderMalformed,
    UnsupportedImageFormat,
}

impl fmt::Display for UgoiraArchiveError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidLimits(msg) => write!(f, "invalid ugoira limits: {msg}"),
            Self::ArchiveExceedsCompressedLimit => write!(f, "archive exceeds compressed limit"),
            Self::CentralDirectoryExceedsLimit => write!(f, "central directory exceeds limit"),
            Self::ZipEndRecordMissing => write!(f, "ZIP end record is missing"),
            Self::Zip64OrMultiDiskRejected => write!(f, "ZIP64 or multi-disk archive rejected"),
            Self::CentralDirectoryRangeInvalid => write!(f, "central directory range is invalid"),
            Self::EntryCountMismatch => write!(f, "ZIP entry count does not match frames"),
            Self::CentralDirectoryEntryMalformed => {
                write!(f, "central directory entry is malformed")
            }
            Self::UnsupportedEntryFeature => write!(f, "ZIP entry uses an unsupported feature"),
            Self::EntryRangeInvalid => write!(f, "ZIP entry range is invalid"),
            Self::EntryNameNotUtf8 => write!(f, "ZIP entry name is not valid UTF-8"),
            Self::UnexpectedEntryName => write!(f, "ZIP entry name is not an expected frame"),
            Self::ArchiveSizeLimitExceeded => write!(f, "archive size limit exceeded"),
            Self::CentralDirectoryTrailingOrMissing => {
                write!(f, "central directory has trailing or missing entries")
            }
            Self::CompressionRatioExceeded => {
                write!(f, "archive compression ratio exceeds limit")
            }
            Self::LocalHeaderRangeInvalid => write!(f, "local ZIP header range is invalid"),
            Self::LocalHeaderMalformed => write!(f, "local ZIP header is malformed"),
            Self::LocalHeaderTruncated => write!(f, "local ZIP header is truncated"),
            Self::LocalAndCentralHeadersDiffer => {
                write!(f, "local and central ZIP headers differ")
            }
            Self::EntryDataRangeInvalid => write!(f, "ZIP entry data range is invalid"),
            Self::EntriesOverlap => write!(f, "ZIP entries overlap"),
            Self::MissingMetadataFrame => write!(f, "ZIP entry is missing a metadata frame"),
            Self::CompressionMethodRejected => write!(f, "compression method rejected"),
            Self::InflateExceedsDeclaredSize => {
                write!(f, "entry inflates past its declared size")
            }
            Self::EntrySizeMismatch => write!(f, "entry size does not match metadata"),
            Self::EntryCrcMismatch => write!(f, "entry CRC mismatch"),
            Self::DecompressionFailed(msg) => write!(f, "frame decompression failed: {msg}"),
            Self::ReadRangeInvalid => write!(f, "archive read range is invalid"),
            Self::ReadTruncated => write!(f, "archive read was truncated"),
            Self::ReadFailed(msg) => write!(f, "archive read failed: {msg}"),
            Self::Disposed => write!(f, "ugoira archive is disposed"),
            Self::FrameIndexOutOfBounds { index, len } => {
                write!(f, "frame index {index} out of bounds for length {len}")
            }
            Self::FrameDimensionsExceedLimit => write!(f, "frame dimensions exceed limit"),
            Self::PngHeaderMalformed => write!(f, "PNG header is malformed"),
            Self::JpegMarkerMalformed => write!(f, "JPEG marker is malformed"),
            Self::JpegDimensionsMissing => write!(f, "JPEG dimensions are missing"),
            Self::GifHeaderMalformed => write!(f, "GIF header is malformed"),
            Self::WebpHeaderMalformed => write!(f, "WebP header is malformed"),
            Self::UnsupportedImageFormat => write!(f, "unsupported frame image format"),
        }
    }
}

impl std::error::Error for UgoiraArchiveError {}
