//! Typed resource caps for Ugoira archives, frames, and decode windows.
//!
//! Direct port of `lib/core/ugoira/ugoira_limits.dart`: every cap is validated
//! before allocating archive or pixel buffers.

use super::UgoiraArchiveError;

/// Maximum accepted single-frame delay in milliseconds (matches `kMaxUgoiraFrameDelayMs`).
pub const MAX_UGOIRA_FRAME_DELAY_MS: u32 = 60_000;

/// Resource caps protecting against ZIP bombs and forged frame headers.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct UgoiraLimits {
    /// Largest accepted ZIP file size on disk.
    pub max_archive_compressed_bytes: u64,
    /// Sum of declared uncompressed entry sizes across the archive.
    pub max_archive_uncompressed_bytes: u64,
    /// Maximum number of entries in the ZIP.
    pub max_entry_count: usize,
    /// Maximum number of metadata-referenced animation frames.
    pub max_frame_count: usize,
    /// Maximum central-directory allocation while indexing an archive.
    pub max_central_directory_bytes: usize,
    /// Uncompressed/compressed ratio ceiling before rejecting as a zip bomb.
    pub max_compression_ratio: f64,
    /// Maximum uncompressed size of a single entry (one encoded frame image).
    pub max_frame_uncompressed_bytes: u64,
    /// Maximum width or height of a single decoded frame.
    pub max_frame_dimension: u32,
    /// Maximum number of decoded pixels in one frame.
    pub max_frame_pixels: u64,
    /// Combined byte budget of the decoded-frame LRU window (`width * height * 4`).
    pub max_decoded_window_bytes: u64,
    /// Maximum encoded GIF output retained before writing to a sink.
    pub max_export_bytes: u64,
}

impl Default for UgoiraLimits {
    fn default() -> Self {
        Self {
            max_archive_compressed_bytes: 64 * 1024 * 1024,
            max_archive_uncompressed_bytes: 256 * 1024 * 1024,
            max_entry_count: 1024,
            max_frame_count: 2048,
            max_central_directory_bytes: 8 * 1024 * 1024,
            max_compression_ratio: 200.0,
            max_frame_uncompressed_bytes: 48 * 1024 * 1024,
            max_frame_dimension: 16_384,
            max_frame_pixels: 16 * 1024 * 1024,
            max_decoded_window_bytes: 96 * 1024 * 1024,
            max_export_bytes: 128 * 1024 * 1024,
        }
    }
}

impl UgoiraLimits {
    /// Validates all 11 limit invariants (mirroring the Dart constructor asserts).
    pub fn validate(&self) -> Result<(), UgoiraArchiveError> {
        if self.max_archive_compressed_bytes == 0 {
            return Err(UgoiraArchiveError::InvalidLimits(
                "max_archive_compressed_bytes must be > 0".to_owned(),
            ));
        }
        if self.max_archive_uncompressed_bytes <= self.max_archive_compressed_bytes {
            return Err(UgoiraArchiveError::InvalidLimits(
                "max_archive_uncompressed_bytes must be > max_archive_compressed_bytes".to_owned(),
            ));
        }
        if self.max_entry_count == 0 {
            return Err(UgoiraArchiveError::InvalidLimits(
                "max_entry_count must be > 0".to_owned(),
            ));
        }
        if self.max_frame_count == 0 {
            return Err(UgoiraArchiveError::InvalidLimits(
                "max_frame_count must be > 0".to_owned(),
            ));
        }
        if self.max_central_directory_bytes == 0 {
            return Err(UgoiraArchiveError::InvalidLimits(
                "max_central_directory_bytes must be > 0".to_owned(),
            ));
        }
        if !self.max_compression_ratio.is_finite() || self.max_compression_ratio <= 1.0 {
            return Err(UgoiraArchiveError::InvalidLimits(
                "max_compression_ratio must be finite and > 1".to_owned(),
            ));
        }
        if self.max_frame_uncompressed_bytes == 0 {
            return Err(UgoiraArchiveError::InvalidLimits(
                "max_frame_uncompressed_bytes must be > 0".to_owned(),
            ));
        }
        if self.max_frame_dimension == 0 {
            return Err(UgoiraArchiveError::InvalidLimits(
                "max_frame_dimension must be > 0".to_owned(),
            ));
        }
        if self.max_frame_pixels == 0 {
            return Err(UgoiraArchiveError::InvalidLimits(
                "max_frame_pixels must be > 0".to_owned(),
            ));
        }
        if self.max_decoded_window_bytes == 0 {
            return Err(UgoiraArchiveError::InvalidLimits(
                "max_decoded_window_bytes must be > 0".to_owned(),
            ));
        }
        if self.max_export_bytes == 0 {
            return Err(UgoiraArchiveError::InvalidLimits(
                "max_export_bytes must be > 0".to_owned(),
            ));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_limits_match_dart_constants_and_validate() {
        let limits = UgoiraLimits::default();
        assert_eq!(limits.max_archive_compressed_bytes, 64 * 1024 * 1024);
        assert_eq!(limits.max_archive_uncompressed_bytes, 256 * 1024 * 1024);
        assert_eq!(limits.max_entry_count, 1024);
        assert_eq!(limits.max_frame_count, 2048);
        assert_eq!(limits.max_central_directory_bytes, 8 * 1024 * 1024);
        assert_eq!(limits.max_compression_ratio, 200.0);
        assert_eq!(limits.max_frame_uncompressed_bytes, 48 * 1024 * 1024);
        assert_eq!(limits.max_frame_dimension, 16_384);
        assert_eq!(limits.max_frame_pixels, 16 * 1024 * 1024);
        assert_eq!(limits.max_decoded_window_bytes, 96 * 1024 * 1024);
        assert_eq!(limits.max_export_bytes, 128 * 1024 * 1024);
        assert_eq!(MAX_UGOIRA_FRAME_DELAY_MS, 60_000);
        assert!(limits.validate().is_ok());
    }

    #[test]
    fn validate_rejects_every_broken_cap() {
        let cases = [
            UgoiraLimits {
                max_archive_compressed_bytes: 0,
                ..UgoiraLimits::default()
            },
            UgoiraLimits {
                max_archive_uncompressed_bytes: 64 * 1024 * 1024,
                ..UgoiraLimits::default()
            },
            UgoiraLimits {
                max_entry_count: 0,
                ..UgoiraLimits::default()
            },
            UgoiraLimits {
                max_frame_count: 0,
                ..UgoiraLimits::default()
            },
            UgoiraLimits {
                max_central_directory_bytes: 0,
                ..UgoiraLimits::default()
            },
            UgoiraLimits {
                max_compression_ratio: 1.0,
                ..UgoiraLimits::default()
            },
            UgoiraLimits {
                max_compression_ratio: f64::NAN,
                ..UgoiraLimits::default()
            },
            UgoiraLimits {
                max_compression_ratio: f64::INFINITY,
                ..UgoiraLimits::default()
            },
            UgoiraLimits {
                max_frame_uncompressed_bytes: 0,
                ..UgoiraLimits::default()
            },
            UgoiraLimits {
                max_frame_dimension: 0,
                ..UgoiraLimits::default()
            },
            UgoiraLimits {
                max_frame_pixels: 0,
                ..UgoiraLimits::default()
            },
            UgoiraLimits {
                max_decoded_window_bytes: 0,
                ..UgoiraLimits::default()
            },
            UgoiraLimits {
                max_export_bytes: 0,
                ..UgoiraLimits::default()
            },
        ];
        for bad in cases {
            assert!(
                matches!(bad.validate(), Err(UgoiraArchiveError::InvalidLimits(_))),
                "expected InvalidLimits for {bad:?}"
            );
        }
    }
}
