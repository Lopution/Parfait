//! Pure-Rust bounded media codecs (JPEG/PNG decode, GIF quantization/encoding,
//! JPEG encoding) for Parfait.
//!
//! Intentionally carries zero Flutter, FRB, Tokio, or C dependencies so the
//! same codecs power Flutter FFI, `parfait-cli`, and native frontends.

pub mod decode;
pub mod gif;
pub mod jpeg;

use std::fmt;

use crate::ugoira::{UgoiraArchiveError, UgoiraImageFormat};

pub use decode::{decode_frame_to_rgba, DecodedRgbaFrame};
pub use gif::GifExportSession;
pub use jpeg::encode_jpeg_rgba;

/// Structured error returned by `parfait-core::media` codecs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum MediaError {
    Disposed,
    Finished,
    EmptyGif,
    InvalidDimensions(String),
    FrameCountExceeded,
    ExportSizeExceeded,
    InvalidBufferSize,
    UnsupportedEncodedFormat(UgoiraImageFormat),
    DecodeFailed(String),
    EncodeFailed(String),
    Archive(UgoiraArchiveError),
}

impl fmt::Display for MediaError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Disposed => f.write_str("GIF encoder is disposed"),
            Self::Finished => f.write_str("GIF encoder is finished"),
            Self::EmptyGif => f.write_str("cannot export an empty GIF"),
            Self::InvalidDimensions(msg) => f.write_str(msg),
            Self::FrameCountExceeded => f.write_str("GIF frame count exceeds limit"),
            Self::ExportSizeExceeded => f.write_str("GIF output exceeds limit"),
            Self::InvalidBufferSize => f.write_str("GIF frame pixel buffer has invalid size"),
            Self::UnsupportedEncodedFormat(fmt_kind) => {
                write!(f, "encoded frame format {fmt_kind} requires RGBA fallback")
            }
            Self::DecodeFailed(msg) => write!(f, "GIF worker failed to decode frame: {msg}"),
            Self::EncodeFailed(msg) => write!(f, "media encode failed: {msg}"),
            Self::Archive(err) => fmt::Display::fmt(err, f),
        }
    }
}

impl std::error::Error for MediaError {}

impl From<UgoiraArchiveError> for MediaError {
    fn from(err: UgoiraArchiveError) -> Self {
        Self::Archive(err)
    }
}
