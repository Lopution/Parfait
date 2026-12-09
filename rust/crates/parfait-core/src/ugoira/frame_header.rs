//! Bounded image-header dimension parsing for JPEG, PNG, GIF, and WebP.
//!
//! Runs before any pixel codec allocation so forged oversized frames fail early.

use std::fmt;

use super::{UgoiraArchiveError, UgoiraLimits};

const PNG_MAGIC: [u8; 8] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

/// Supported image container formats recognized by [`UgoiraFrameHeader::parse`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum UgoiraImageFormat {
    Jpeg,
    Png,
    Gif,
    Webp,
}

impl fmt::Display for UgoiraImageFormat {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Jpeg => f.write_str("jpeg"),
            Self::Png => f.write_str("png"),
            Self::Gif => f.write_str("gif"),
            Self::Webp => f.write_str("webp"),
        }
    }
}

/// Image dimensions extracted from a bounded format header without decoding pixels.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct UgoiraFrameHeader {
    pub format: UgoiraImageFormat,
    pub width: u32,
    pub height: u32,
}

impl UgoiraFrameHeader {
    pub const fn pixel_count(&self) -> u64 {
        (self.width as u64) * (self.height as u64)
    }

    /// Enforces frame dimension, pixel count, and decoded-window caps before decode.
    pub fn validate(&self, limits: &UgoiraLimits) -> Result<(), UgoiraArchiveError> {
        let pixels = self.pixel_count();
        if self.width == 0
            || self.height == 0
            || self.width > limits.max_frame_dimension
            || self.height > limits.max_frame_dimension
            || pixels > limits.max_frame_pixels
            || pixels > limits.max_decoded_window_bytes / 4
        {
            return Err(UgoiraArchiveError::FrameDimensionsExceedLimit);
        }
        Ok(())
    }

    /// Parses header dimensions for PNG, JPEG, GIF, or WebP (VP8X / VP8 / VP8L).
    pub fn parse(bytes: &[u8]) -> Result<Self, UgoiraArchiveError> {
        if bytes.starts_with(&PNG_MAGIC) {
            return parse_png(bytes);
        }
        if bytes.starts_with(&[0xff, 0xd8]) {
            return parse_jpeg(bytes);
        }
        if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
            return parse_gif(bytes);
        }
        if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
            return parse_webp(bytes);
        }
        Err(UgoiraArchiveError::UnsupportedImageFormat)
    }
}

fn parse_png(bytes: &[u8]) -> Result<UgoiraFrameHeader, UgoiraArchiveError> {
    if bytes.len() < 24 || &bytes[12..16] != b"IHDR" {
        return Err(UgoiraArchiveError::PngHeaderMalformed);
    }
    let width = read_u32_be(bytes, 16);
    let height = read_u32_be(bytes, 20);
    if width == 0 || height == 0 {
        return Err(UgoiraArchiveError::PngHeaderMalformed);
    }
    Ok(UgoiraFrameHeader {
        format: UgoiraImageFormat::Png,
        width,
        height,
    })
}

fn parse_jpeg(bytes: &[u8]) -> Result<UgoiraFrameHeader, UgoiraArchiveError> {
    let mut offset = 2usize;
    while offset + 3 < bytes.len() {
        if bytes[offset] != 0xff {
            return Err(UgoiraArchiveError::JpegMarkerMalformed);
        }
        while offset < bytes.len() && bytes[offset] == 0xff {
            offset += 1;
        }
        if offset >= bytes.len() {
            break;
        }
        let marker = bytes[offset];
        offset += 1;
        if marker == 0xd9 || marker == 0xda {
            break;
        }
        if marker == 0x01 || (0xd0..=0xd7).contains(&marker) {
            continue;
        }
        if offset + 2 > bytes.len() {
            break;
        }
        let length = usize::from(read_u16_be(bytes, offset));
        if length < 2
            || offset
                .checked_add(length)
                .is_none_or(|end| end > bytes.len())
        {
            break;
        }
        if is_jpeg_sof_marker(marker) {
            if length < 7 {
                break;
            }
            let height = u32::from(read_u16_be(bytes, offset + 3));
            let width = u32::from(read_u16_be(bytes, offset + 5));
            if width == 0 || height == 0 {
                break;
            }
            return Ok(UgoiraFrameHeader {
                format: UgoiraImageFormat::Jpeg,
                width,
                height,
            });
        }
        offset += length;
    }
    Err(UgoiraArchiveError::JpegDimensionsMissing)
}

fn parse_gif(bytes: &[u8]) -> Result<UgoiraFrameHeader, UgoiraArchiveError> {
    if bytes.len() < 10 {
        return Err(UgoiraArchiveError::GifHeaderMalformed);
    }
    let width = u32::from(read_u16_le(bytes, 6));
    let height = u32::from(read_u16_le(bytes, 8));
    if width == 0 || height == 0 {
        return Err(UgoiraArchiveError::GifHeaderMalformed);
    }
    Ok(UgoiraFrameHeader {
        format: UgoiraImageFormat::Gif,
        width,
        height,
    })
}

fn parse_webp(bytes: &[u8]) -> Result<UgoiraFrameHeader, UgoiraArchiveError> {
    if bytes.len() < 16 {
        return Err(UgoiraArchiveError::WebpHeaderMalformed);
    }
    match &bytes[12..16] {
        b"VP8X" => {
            if bytes.len() < 30 {
                return Err(UgoiraArchiveError::WebpHeaderMalformed);
            }
            let width = 1 + read_u24_le(bytes, 24);
            let height = 1 + read_u24_le(bytes, 27);
            Ok(UgoiraFrameHeader {
                format: UgoiraImageFormat::Webp,
                width,
                height,
            })
        }
        b"VP8 " => {
            // Lossy VP8 bitstream header (RFC 6386 §9.1): 12-byte RIFF + 8-byte chunk header
            // + 3-byte frame tag (bit 0 == 0 for keyframe) + 3-byte sync code (0x9d 0x01 0x2a)
            // + 16-bit LE width & height (14-bit masked).
            if bytes.len() < 30 || (bytes[20] & 0x01) != 0 || bytes[23..26] != [0x9d, 0x01, 0x2a] {
                return Err(UgoiraArchiveError::WebpHeaderMalformed);
            }
            let width = u32::from(read_u16_le(bytes, 26) & 0x3fff);
            let height = u32::from(read_u16_le(bytes, 28) & 0x3fff);
            if width == 0 || height == 0 {
                return Err(UgoiraArchiveError::WebpHeaderMalformed);
            }
            Ok(UgoiraFrameHeader {
                format: UgoiraImageFormat::Webp,
                width,
                height,
            })
        }
        b"VP8L" => {
            // Lossless VP8L header: 12-byte RIFF + 8-byte chunk header + 0x2f signature
            // + 4 bytes packing 14-bit (width - 1) and 14-bit (height - 1).
            if bytes.len() < 25 || bytes[20] != 0x2f {
                return Err(UgoiraArchiveError::WebpHeaderMalformed);
            }
            let packed = read_u32_le(bytes, 21);
            let width = (packed & 0x3fff) + 1;
            let height = ((packed >> 14) & 0x3fff) + 1;
            Ok(UgoiraFrameHeader {
                format: UgoiraImageFormat::Webp,
                width,
                height,
            })
        }
        _ => Err(UgoiraArchiveError::WebpHeaderMalformed),
    }
}

const fn is_jpeg_sof_marker(marker: u8) -> bool {
    matches!(marker, 0xc0..=0xc3 | 0xc5..=0xc7 | 0xc9..=0xcb | 0xcd..=0xcf)
}

const fn read_u16_be(bytes: &[u8], offset: usize) -> u16 {
    u16::from_be_bytes([bytes[offset], bytes[offset + 1]])
}

const fn read_u32_be(bytes: &[u8], offset: usize) -> u32 {
    u32::from_be_bytes([
        bytes[offset],
        bytes[offset + 1],
        bytes[offset + 2],
        bytes[offset + 3],
    ])
}

const fn read_u16_le(bytes: &[u8], offset: usize) -> u16 {
    u16::from_le_bytes([bytes[offset], bytes[offset + 1]])
}

const fn read_u24_le(bytes: &[u8], offset: usize) -> u32 {
    (bytes[offset] as u32) | ((bytes[offset + 1] as u32) << 8) | ((bytes[offset + 2] as u32) << 16)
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

    fn make_png(width: u32, height: u32) -> Vec<u8> {
        let mut out = Vec::with_capacity(24);
        out.extend_from_slice(&PNG_MAGIC);
        out.extend_from_slice(&13u32.to_be_bytes());
        out.extend_from_slice(b"IHDR");
        out.extend_from_slice(&width.to_be_bytes());
        out.extend_from_slice(&height.to_be_bytes());
        out
    }

    fn make_jpeg(width: u16, height: u16, sof_marker: u8) -> Vec<u8> {
        let mut out = vec![0xff, 0xd8];
        // APP0 segment to exercise skipping before SOF, plus fill 0xff bytes & RST marker.
        out.extend_from_slice(&[0xff, 0xe0, 0x00, 0x04, 0x00, 0x00]);
        out.extend_from_slice(&[0xff, 0xd0]); // standalone RST0
        out.extend_from_slice(&[0xff, 0xff, sof_marker]);
        out.extend_from_slice(&11u16.to_be_bytes()); // length
        out.push(8); // precision
        out.extend_from_slice(&height.to_be_bytes());
        out.extend_from_slice(&width.to_be_bytes());
        out.extend_from_slice(&[1, 1, 0x11, 0]);
        out.extend_from_slice(&[0xff, 0xd9]);
        out
    }

    fn make_gif(version: &[u8; 6], width: u16, height: u16) -> Vec<u8> {
        let mut out = Vec::with_capacity(13);
        out.extend_from_slice(version);
        out.extend_from_slice(&width.to_le_bytes());
        out.extend_from_slice(&height.to_le_bytes());
        out.extend_from_slice(&[0, 0, 0]);
        out
    }

    fn make_webp_vp8x(width: u32, height: u32) -> Vec<u8> {
        let mut out = vec![0u8; 30];
        out[0..4].copy_from_slice(b"RIFF");
        out[4..8].copy_from_slice(&22u32.to_le_bytes());
        out[8..12].copy_from_slice(b"WEBP");
        out[12..16].copy_from_slice(b"VP8X");
        out[16..20].copy_from_slice(&10u32.to_le_bytes());
        let w = width - 1;
        let h = height - 1;
        out[24] = (w & 0xff) as u8;
        out[25] = ((w >> 8) & 0xff) as u8;
        out[26] = ((w >> 16) & 0xff) as u8;
        out[27] = (h & 0xff) as u8;
        out[28] = ((h >> 8) & 0xff) as u8;
        out[29] = ((h >> 16) & 0xff) as u8;
        out
    }

    fn make_webp_vp8(width: u16, height: u16) -> Vec<u8> {
        let mut out = vec![0u8; 30];
        out[0..4].copy_from_slice(b"RIFF");
        out[4..8].copy_from_slice(&22u32.to_le_bytes());
        out[8..12].copy_from_slice(b"WEBP");
        out[12..16].copy_from_slice(b"VP8 ");
        out[16..20].copy_from_slice(&10u32.to_le_bytes());
        out[23..26].copy_from_slice(&[0x9d, 0x01, 0x2a]);
        out[26..28].copy_from_slice(&width.to_le_bytes());
        out[28..30].copy_from_slice(&height.to_le_bytes());
        out
    }

    fn make_webp_vp8l(width: u32, height: u32) -> Vec<u8> {
        let mut out = vec![0u8; 25];
        out[0..4].copy_from_slice(b"RIFF");
        out[4..8].copy_from_slice(&17u32.to_le_bytes());
        out[8..12].copy_from_slice(b"WEBP");
        out[12..16].copy_from_slice(b"VP8L");
        out[16..20].copy_from_slice(&5u32.to_le_bytes());
        out[20] = 0x2f;
        let packed = (width - 1) | ((height - 1) << 14);
        out[21..25].copy_from_slice(&packed.to_le_bytes());
        out
    }

    #[test]
    fn parses_png_jpeg_gif_and_webp_variants() {
        let png = UgoiraFrameHeader::parse(&make_png(640, 480)).unwrap();
        assert_eq!(
            png,
            UgoiraFrameHeader {
                format: UgoiraImageFormat::Png,
                width: 640,
                height: 480
            }
        );
        assert_eq!(png.pixel_count(), 307_200);

        let jpeg = UgoiraFrameHeader::parse(&make_jpeg(1920, 1080, 0xc2)).unwrap();
        assert_eq!(
            jpeg,
            UgoiraFrameHeader {
                format: UgoiraImageFormat::Jpeg,
                width: 1920,
                height: 1080
            }
        );

        let gif89 = UgoiraFrameHeader::parse(&make_gif(b"GIF89a", 320, 240)).unwrap();
        assert_eq!(
            gif89,
            UgoiraFrameHeader {
                format: UgoiraImageFormat::Gif,
                width: 320,
                height: 240
            }
        );

        let gif87 = UgoiraFrameHeader::parse(&make_gif(b"GIF87a", 12, 34)).unwrap();
        assert_eq!(
            gif87,
            UgoiraFrameHeader {
                format: UgoiraImageFormat::Gif,
                width: 12,
                height: 34
            }
        );

        let vp8x = UgoiraFrameHeader::parse(&make_webp_vp8x(800, 600)).unwrap();
        assert_eq!(
            vp8x,
            UgoiraFrameHeader {
                format: UgoiraImageFormat::Webp,
                width: 800,
                height: 600
            }
        );

        let vp8 = UgoiraFrameHeader::parse(&make_webp_vp8(512, 256)).unwrap();
        assert_eq!(
            vp8,
            UgoiraFrameHeader {
                format: UgoiraImageFormat::Webp,
                width: 512,
                height: 256
            }
        );

        let vp8l = UgoiraFrameHeader::parse(&make_webp_vp8l(1024, 768)).unwrap();
        assert_eq!(
            vp8l,
            UgoiraFrameHeader {
                format: UgoiraImageFormat::Webp,
                width: 1024,
                height: 768
            }
        );
    }

    #[test]
    fn rejects_malformed_and_unsupported_headers() {
        assert_eq!(
            UgoiraFrameHeader::parse(&make_png(0, 10)),
            Err(UgoiraArchiveError::PngHeaderMalformed)
        );
        assert_eq!(
            UgoiraFrameHeader::parse(&PNG_MAGIC),
            Err(UgoiraArchiveError::PngHeaderMalformed)
        );

        let bad_jpeg_marker = vec![0xff, 0xd8, 0x00, 0x01, 0x02, 0x03];
        assert_eq!(
            UgoiraFrameHeader::parse(&bad_jpeg_marker),
            Err(UgoiraArchiveError::JpegMarkerMalformed)
        );

        let no_sof_jpeg = vec![0xff, 0xd8, 0xff, 0xda, 0x00, 0x02, 0xff, 0xd9];
        assert_eq!(
            UgoiraFrameHeader::parse(&no_sof_jpeg),
            Err(UgoiraArchiveError::JpegDimensionsMissing)
        );

        assert_eq!(
            UgoiraFrameHeader::parse(&make_gif(b"GIF89a", 0, 10)),
            Err(UgoiraArchiveError::GifHeaderMalformed)
        );
        assert_eq!(
            UgoiraFrameHeader::parse(b"GIF89a123"),
            Err(UgoiraArchiveError::GifHeaderMalformed)
        );

        let mut bad_webp = make_webp_vp8(10, 10);
        bad_webp[23] = 0x00;
        assert_eq!(
            UgoiraFrameHeader::parse(&bad_webp),
            Err(UgoiraArchiveError::WebpHeaderMalformed)
        );

        let mut interframe_vp8 = make_webp_vp8(10, 10);
        interframe_vp8[20] = 0x01; // non-keyframe bit set (RFC 6386 §9.1)
        assert_eq!(
            UgoiraFrameHeader::parse(&interframe_vp8),
            Err(UgoiraArchiveError::WebpHeaderMalformed)
        );

        assert_eq!(
            UgoiraFrameHeader::parse(b"BM\x00\x00\x00\x00"),
            Err(UgoiraArchiveError::UnsupportedImageFormat)
        );
    }

    #[test]
    fn validate_enforces_dimension_pixel_and_window_caps() {
        let header = UgoiraFrameHeader {
            format: UgoiraImageFormat::Png,
            width: 4096,
            height: 4096,
        };
        assert!(header.validate(&UgoiraLimits::default()).is_ok());

        let dim_cap = UgoiraLimits {
            max_frame_dimension: 32,
            ..UgoiraLimits::default()
        };
        assert_eq!(
            header.validate(&dim_cap),
            Err(UgoiraArchiveError::FrameDimensionsExceedLimit)
        );

        let pixel_cap = UgoiraLimits {
            max_frame_pixels: 1000,
            ..UgoiraLimits::default()
        };
        assert_eq!(
            header.validate(&pixel_cap),
            Err(UgoiraArchiveError::FrameDimensionsExceedLimit)
        );

        let window_cap = UgoiraLimits {
            max_decoded_window_bytes: 16 * 1024, // 4096 px max
            ..UgoiraLimits::default()
        };
        assert_eq!(
            header.validate(&window_cap),
            Err(UgoiraArchiveError::FrameDimensionsExceedLimit)
        );
    }
}
