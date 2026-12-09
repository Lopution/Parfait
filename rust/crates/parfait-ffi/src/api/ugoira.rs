//! FRB FFI surface for `parfait-core::ugoira`.
//!
//! Exposes both synchronous pure-header/in-memory entry points and blocking-pool
//! async archive operations backed by a thread-safe `Arc<UgoiraArchiveHandle>`.

use std::fmt;
use std::sync::Arc;

use flutter_rust_bridge::frb;
use parfait_core::ugoira::{
    inflate_capped, UgoiraArchiveError, UgoiraArchiveHandle, UgoiraFrameHeader, UgoiraImageFormat,
    UgoiraLimits, UgoiraZipEntry,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UgoiraImageFormatDto {
    Jpeg,
    Png,
    Gif,
    Webp,
}

impl From<UgoiraImageFormat> for UgoiraImageFormatDto {
    fn from(value: UgoiraImageFormat) -> Self {
        match value {
            UgoiraImageFormat::Jpeg => Self::Jpeg,
            UgoiraImageFormat::Png => Self::Png,
            UgoiraImageFormat::Gif => Self::Gif,
            UgoiraImageFormat::Webp => Self::Webp,
        }
    }
}

impl From<UgoiraImageFormatDto> for UgoiraImageFormat {
    fn from(value: UgoiraImageFormatDto) -> Self {
        match value {
            UgoiraImageFormatDto::Jpeg => Self::Jpeg,
            UgoiraImageFormatDto::Png => Self::Png,
            UgoiraImageFormatDto::Gif => Self::Gif,
            UgoiraImageFormatDto::Webp => Self::Webp,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct UgoiraFrameHeaderDto {
    pub format: UgoiraImageFormatDto,
    pub width: u32,
    pub height: u32,
}

impl From<UgoiraFrameHeader> for UgoiraFrameHeaderDto {
    fn from(value: UgoiraFrameHeader) -> Self {
        Self {
            format: value.format.into(),
            width: value.width,
            height: value.height,
        }
    }
}

impl From<UgoiraFrameHeaderDto> for UgoiraFrameHeader {
    fn from(value: UgoiraFrameHeaderDto) -> Self {
        Self {
            format: value.format.into(),
            width: value.width,
            height: value.height,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct UgoiraLimitsDto {
    pub max_archive_compressed_bytes: u64,
    pub max_archive_uncompressed_bytes: u64,
    pub max_entry_count: u32,
    pub max_frame_count: u32,
    pub max_central_directory_bytes: u64,
    pub max_compression_ratio: f64,
    pub max_frame_uncompressed_bytes: u64,
    pub max_frame_dimension: u32,
    pub max_frame_pixels: u64,
    pub max_decoded_window_bytes: u64,
    pub max_export_bytes: u64,
}

impl From<UgoiraLimitsDto> for UgoiraLimits {
    fn from(value: UgoiraLimitsDto) -> Self {
        Self {
            max_archive_compressed_bytes: value.max_archive_compressed_bytes,
            max_archive_uncompressed_bytes: value.max_archive_uncompressed_bytes,
            max_entry_count: value.max_entry_count as usize,
            max_frame_count: value.max_frame_count as usize,
            max_central_directory_bytes: usize::try_from(value.max_central_directory_bytes)
                .unwrap_or(usize::MAX),
            max_compression_ratio: value.max_compression_ratio,
            max_frame_uncompressed_bytes: value.max_frame_uncompressed_bytes,
            max_frame_dimension: value.max_frame_dimension,
            max_frame_pixels: value.max_frame_pixels,
            max_decoded_window_bytes: value.max_decoded_window_bytes,
            max_export_bytes: value.max_export_bytes,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UgoiraZipEntryDto {
    pub name: String,
    pub compression_method: u16,
    pub flags: u16,
    pub crc32: u32,
    pub compressed_size: u64,
    pub uncompressed_size: u64,
    pub local_header_offset: u64,
    pub data_offset: u64,
}

impl From<&UgoiraZipEntry> for UgoiraZipEntryDto {
    fn from(value: &UgoiraZipEntry) -> Self {
        Self {
            name: value.name.clone(),
            compression_method: value.compression_method,
            flags: value.flags,
            crc32: value.crc32,
            compressed_size: value.compressed_size,
            uncompressed_size: value.uncompressed_size,
            local_header_offset: value.local_header_offset,
            data_offset: value.data_offset,
        }
    }
}

/// Structured error crossing FRB without requiring Freezed code generation.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UgoiraFfiError {
    pub kind: UgoiraFfiErrorKind,
    pub message: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UgoiraFfiErrorKind {
    Archive,
    Disposed,
    IndexOutOfBounds,
}

impl fmt::Display for UgoiraFfiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for UgoiraFfiError {}

impl From<UgoiraArchiveError> for UgoiraFfiError {
    fn from(err: UgoiraArchiveError) -> Self {
        let kind = match &err {
            UgoiraArchiveError::Disposed => UgoiraFfiErrorKind::Disposed,
            UgoiraArchiveError::FrameIndexOutOfBounds { .. } => {
                UgoiraFfiErrorKind::IndexOutOfBounds
            }
            _ => UgoiraFfiErrorKind::Archive,
        };
        Self {
            kind,
            message: err.to_string(),
        }
    }
}

/// Opaque handle keeping a validated Ugoira archive open on the Rust side.
#[frb(opaque)]
pub struct NativeUgoiraArchive {
    pub(crate) inner: Arc<UgoiraArchiveHandle>,
}

#[frb(sync)]
pub fn ugoira_parse_frame_header(bytes: Vec<u8>) -> Result<UgoiraFrameHeaderDto, UgoiraFfiError> {
    UgoiraFrameHeader::parse(&bytes)
        .map(Into::into)
        .map_err(Into::into)
}

#[frb(sync)]
pub fn ugoira_validate_frame_header(
    header: UgoiraFrameHeaderDto,
    limits: UgoiraLimitsDto,
) -> Result<(), UgoiraFfiError> {
    let core_header: UgoiraFrameHeader = header.into();
    let core_limits: UgoiraLimits = limits.into();
    core_limits.validate()?;
    core_header.validate(&core_limits).map_err(Into::into)
}

#[frb(sync)]
pub fn ugoira_inflate_capped(
    compressed: Vec<u8>,
    declared_size: u64,
) -> Result<Vec<u8>, UgoiraFfiError> {
    let limit = usize::try_from(declared_size).map_err(|_| UgoiraFfiError {
        kind: UgoiraFfiErrorKind::Archive,
        message: "entry size does not match metadata".to_owned(),
    })?;
    inflate_capped(&compressed, limit).map_err(Into::into)
}

#[frb(sync)]
pub fn ugoira_open_bytes_sync(
    bytes: Vec<u8>,
    expected_frames: Vec<String>,
    limits: UgoiraLimitsDto,
) -> Result<NativeUgoiraArchive, UgoiraFfiError> {
    let handle = UgoiraArchiveHandle::from_bytes(bytes, &expected_frames, limits.into())?;
    Ok(NativeUgoiraArchive {
        inner: Arc::new(handle),
    })
}

pub async fn ugoira_open_file(
    path: String,
    expected_frames: Vec<String>,
    limits: UgoiraLimitsDto,
) -> Result<NativeUgoiraArchive, UgoiraFfiError> {
    let limits: UgoiraLimits = limits.into();
    let handle = tokio::task::spawn_blocking(move || {
        UgoiraArchiveHandle::open_file(path, &expected_frames, limits)
    })
    .await
    .map_err(|e| UgoiraFfiError {
        kind: UgoiraFfiErrorKind::Archive,
        message: format!("archive worker failed: {e}"),
    })??;
    Ok(NativeUgoiraArchive {
        inner: Arc::new(handle),
    })
}

#[frb(sync)]
pub fn ugoira_archive_entries(archive: &NativeUgoiraArchive) -> Vec<UgoiraZipEntryDto> {
    archive.inner.entries().iter().map(Into::into).collect()
}

pub async fn ugoira_read_frame_bytes(
    archive: &NativeUgoiraArchive,
    index: u32,
) -> Result<Vec<u8>, UgoiraFfiError> {
    let handle = Arc::clone(&archive.inner);
    tokio::task::spawn_blocking(move || handle.read_frame_bytes(index as usize))
        .await
        .map_err(|e| UgoiraFfiError {
            kind: UgoiraFfiErrorKind::Archive,
            message: format!("archive worker failed: {e}"),
        })?
        .map_err(Into::into)
}

pub async fn ugoira_inspect_frame(
    archive: &NativeUgoiraArchive,
    index: u32,
) -> Result<UgoiraFrameHeaderDto, UgoiraFfiError> {
    let handle = Arc::clone(&archive.inner);
    tokio::task::spawn_blocking(move || handle.inspect_frame(index as usize))
        .await
        .map_err(|e| UgoiraFfiError {
            kind: UgoiraFfiErrorKind::Archive,
            message: format!("archive worker failed: {e}"),
        })?
        .map(Into::into)
        .map_err(Into::into)
}

#[frb(sync)]
pub fn ugoira_dispose_archive(archive: &NativeUgoiraArchive) {
    archive.inner.dispose();
}
