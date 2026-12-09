//! FRB FFI surface for `parfait-core::media` (bounded GIF export & JPEG encoding).
//!
//! Uses plain structs + unit enums (zero Freezed codegen) and dispatches all
//! pixel decode/quantize/encode work onto `tokio::task::spawn_blocking`.

use std::fmt;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use flutter_rust_bridge::frb;
use parfait_core::media::{encode_jpeg_rgba, GifExportSession, MediaError};
use parfait_core::ugoira::{UgoiraArchiveError, UgoiraLimits};

use super::ugoira::{NativeUgoiraArchive, UgoiraLimitsDto};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MediaFfiErrorKind {
    Disposed,
    Finished,
    UnsupportedEncodedFormat,
    Archive,
    IndexOutOfBounds,
    Format,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MediaFfiError {
    pub kind: MediaFfiErrorKind,
    pub message: String,
}

impl fmt::Display for MediaFfiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for MediaFfiError {}

impl From<MediaError> for MediaFfiError {
    fn from(err: MediaError) -> Self {
        let kind = match &err {
            MediaError::Disposed => MediaFfiErrorKind::Disposed,
            MediaError::Finished => MediaFfiErrorKind::Finished,
            MediaError::UnsupportedEncodedFormat(_) => MediaFfiErrorKind::UnsupportedEncodedFormat,
            MediaError::Archive(UgoiraArchiveError::Disposed) => MediaFfiErrorKind::Disposed,
            MediaError::Archive(UgoiraArchiveError::FrameIndexOutOfBounds { .. }) => {
                MediaFfiErrorKind::IndexOutOfBounds
            }
            MediaError::Archive(_) => MediaFfiErrorKind::Archive,
            MediaError::EmptyGif
            | MediaError::InvalidDimensions(_)
            | MediaError::FrameCountExceeded
            | MediaError::ExportSizeExceeded
            | MediaError::InvalidBufferSize
            | MediaError::DecodeFailed(_)
            | MediaError::EncodeFailed(_) => MediaFfiErrorKind::Format,
        };
        Self {
            kind,
            message: err.to_string(),
        }
    }
}

/// Opaque bounded GIF encoder session owned across frame calls.
#[frb(opaque)]
pub struct NativeGifEncoder {
    session: Arc<Mutex<GifExportSession>>,
    cancelled: Arc<AtomicBool>,
}

#[frb(sync)]
pub fn media_gif_encoder_new(limits: UgoiraLimitsDto) -> Result<NativeGifEncoder, MediaFfiError> {
    let core_limits: UgoiraLimits = limits.into();
    let session = GifExportSession::new(core_limits)?;
    Ok(NativeGifEncoder {
        session: Arc::new(Mutex::new(session)),
        cancelled: Arc::new(AtomicBool::new(false)),
    })
}

/// Reads frame `index` directly from `archive` in Rust (zero frame bytes across
/// FFI), validates/decodes it, quantizes it, and appends it to the GIF stream.
pub async fn media_gif_add_archive_frame(
    encoder: &NativeGifEncoder,
    archive: &NativeUgoiraArchive,
    index: u32,
    delay_cs: u16,
) -> Result<(), MediaFfiError> {
    if encoder.cancelled.load(Ordering::Acquire) {
        return Err(MediaError::Disposed.into());
    }
    let session = Arc::clone(&encoder.session);
    let cancelled = Arc::clone(&encoder.cancelled);
    let archive_handle = Arc::clone(&archive.inner);
    let idx = usize::try_from(index).map_err(|_| MediaFfiError {
        kind: MediaFfiErrorKind::IndexOutOfBounds,
        message: "frame index out of range".to_owned(),
    })?;
    tokio::task::spawn_blocking(move || {
        if cancelled.load(Ordering::Acquire) {
            return Err(MediaError::Disposed.into());
        }
        let mut guard = session
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if cancelled.load(Ordering::Acquire) {
            guard.dispose();
            return Err(MediaError::Disposed.into());
        }
        guard
            .add_archive_frame(&archive_handle, idx, delay_cs)
            .map_err(Into::into)
    })
    .await
    .map_err(join_error)?
}

/// Decodes a JPEG/PNG encoded frame buffer, quantizes it, and appends it.
pub async fn media_gif_add_encoded_frame(
    encoder: &NativeGifEncoder,
    bytes: Vec<u8>,
    delay_cs: u16,
) -> Result<(), MediaFfiError> {
    if encoder.cancelled.load(Ordering::Acquire) {
        return Err(MediaError::Disposed.into());
    }
    let session = Arc::clone(&encoder.session);
    let cancelled = Arc::clone(&encoder.cancelled);
    tokio::task::spawn_blocking(move || {
        if cancelled.load(Ordering::Acquire) {
            return Err(MediaError::Disposed.into());
        }
        let mut guard = session
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if cancelled.load(Ordering::Acquire) {
            guard.dispose();
            return Err(MediaError::Disposed.into());
        }
        guard
            .add_encoded_frame(&bytes, delay_cs)
            .map_err(Into::into)
    })
    .await
    .map_err(join_error)?
}

/// Quantizes and appends one tightly-packed RGBA8 frame (used for `ui.Image`
/// inputs and rare WebP/GIF frame fallback decoding).
pub async fn media_gif_add_rgba_frame(
    encoder: &NativeGifEncoder,
    width: u32,
    height: u32,
    rgba: Vec<u8>,
    delay_cs: u16,
) -> Result<(), MediaFfiError> {
    if encoder.cancelled.load(Ordering::Acquire) {
        return Err(MediaError::Disposed.into());
    }
    let session = Arc::clone(&encoder.session);
    let cancelled = Arc::clone(&encoder.cancelled);
    tokio::task::spawn_blocking(move || {
        if cancelled.load(Ordering::Acquire) {
            return Err(MediaError::Disposed.into());
        }
        let mut guard = session
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if cancelled.load(Ordering::Acquire) {
            guard.dispose();
            return Err(MediaError::Disposed.into());
        }
        guard
            .add_rgba_frame(width, height, rgba, delay_cs)
            .map_err(Into::into)
    })
    .await
    .map_err(join_error)?
}

/// Finalizes the GIF trailer and returns the complete GIF byte buffer.
pub async fn media_gif_finish(encoder: &NativeGifEncoder) -> Result<Vec<u8>, MediaFfiError> {
    if encoder.cancelled.load(Ordering::Acquire) {
        return Err(MediaError::Disposed.into());
    }
    let session = Arc::clone(&encoder.session);
    let cancelled = Arc::clone(&encoder.cancelled);
    tokio::task::spawn_blocking(move || {
        if cancelled.load(Ordering::Acquire) {
            return Err(MediaError::Disposed.into());
        }
        let mut guard = session
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        if cancelled.load(Ordering::Acquire) {
            guard.dispose();
            return Err(MediaError::Disposed.into());
        }
        guard.finish().map_err(Into::into)
    })
    .await
    .map_err(join_error)?
}

/// Marks the encoder disposed immediately and releases its buffer on the
/// blocking pool so cancellation never stalls the UI isolate.
pub async fn media_gif_dispose(encoder: &NativeGifEncoder) {
    encoder.cancelled.store(true, Ordering::Release);
    let session = Arc::clone(&encoder.session);
    let _ = tokio::task::spawn_blocking(move || {
        let mut guard = session
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        guard.dispose();
    })
    .await;
}

/// Encodes tightly-packed RGBA8 pixels into a baseline JPEG buffer on the
/// blocking pool (`ReverseImageDownscale.toJpeg`).
pub async fn media_encode_jpeg_rgba(
    width: u32,
    height: u32,
    rgba: Vec<u8>,
    quality: u8,
) -> Result<Vec<u8>, MediaFfiError> {
    tokio::task::spawn_blocking(move || {
        encode_jpeg_rgba(width, height, &rgba, quality).map_err(Into::into)
    })
    .await
    .map_err(join_error)?
}

fn join_error(err: tokio::task::JoinError) -> MediaFfiError {
    MediaFfiError {
        kind: MediaFfiErrorKind::Format,
        message: format!("media worker failed: {err}"),
    }
}
