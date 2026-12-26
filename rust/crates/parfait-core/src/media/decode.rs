//! Bounded pure-Rust JPEG and PNG decoding to tightly-packed RGBA8 buffers.

use std::io::Cursor;

use png::{ColorType as PngColorType, Decoder as PngDecoder, Limits as PngLimits, Transformations};
use zune_jpeg::zune_core::colorspace::ColorSpace;
use zune_jpeg::zune_core::options::DecoderOptions;
use zune_jpeg::JpegDecoder;

use crate::ugoira::{UgoiraFrameHeader, UgoiraImageFormat, UgoiraLimits};

use super::MediaError;

/// Validated RGBA8 image buffer decoded from an encoded JPEG or PNG frame.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DecodedRgbaFrame {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
}

/// Validates the encoded image header against `limits`, decodes JPEG/PNG frames
/// into RGBA8, and verifies decoded dimensions match the header exactly.
///
/// Rare `Webp` / `Gif` frames return [`MediaError::UnsupportedEncodedFormat`]
/// so the host can decode them via the platform codec and submit RGBA pixels.
pub fn decode_frame_to_rgba(
    bytes: &[u8],
    limits: &UgoiraLimits,
) -> Result<DecodedRgbaFrame, MediaError> {
    let mut rgba = Vec::new();
    let mut decode_scratch = Vec::new();
    let (width, height) =
        decode_frame_into_rgba(bytes, limits, &mut rgba, &mut decode_scratch)?;
    Ok(DecodedRgbaFrame {
        width,
        height,
        rgba,
    })
}

/// Decodes a JPEG or PNG frame directly into caller-owned scratch buffers
/// (`rgba_out` and `decode_scratch`), avoiding per-frame allocations across
/// multi-frame exports while preserving all validation invariants.
pub(crate) fn decode_frame_into_rgba(
    bytes: &[u8],
    limits: &UgoiraLimits,
    rgba_out: &mut Vec<u8>,
    decode_scratch: &mut Vec<u8>,
) -> Result<(u32, u32), MediaError> {
    limits.validate()?;
    let header = UgoiraFrameHeader::parse(bytes)?;
    header.validate(limits)?;

    if header.width > u32::from(u16::MAX) || header.height > u32::from(u16::MAX) {
        return Err(MediaError::InvalidDimensions(
            "GIF frame dimensions are invalid".to_owned(),
        ));
    }

    let (width, height) = match header.format {
        UgoiraImageFormat::Jpeg => {
            decode_jpeg_into_rgba(bytes, limits, rgba_out, decode_scratch)?
        }
        UgoiraImageFormat::Png => {
            decode_png_into_rgba(bytes, limits, rgba_out, decode_scratch)?
        }
        other @ (UgoiraImageFormat::Webp | UgoiraImageFormat::Gif) => {
            return Err(MediaError::UnsupportedEncodedFormat(other));
        }
    };

    if width != header.width || height != header.height {
        return Err(MediaError::InvalidDimensions(
            "decoded frame dimensions differ from header".to_owned(),
        ));
    }
    let expected_len = (width as usize)
        .checked_mul(height as usize)
        .and_then(|px| px.checked_mul(4))
        .ok_or_else(|| MediaError::InvalidDimensions("GIF frame pixels exceed limit".to_owned()))?;
    if rgba_out.len() != expected_len {
        return Err(MediaError::InvalidBufferSize);
    }
    Ok((width, height))
}

fn decode_jpeg_into_rgba(
    bytes: &[u8],
    limits: &UgoiraLimits,
    rgba_out: &mut Vec<u8>,
    decode_scratch: &mut Vec<u8>,
) -> Result<(u32, u32), MediaError> {
    let max_dim = (limits.max_frame_dimension as usize).min(usize::from(u16::MAX));
    // Always request `ColorSpace::RGB` before `decode_headers()`:
    // 1. zune-jpeg 0.4.21 locks `color_convert_16` during `decode_headers()` and
    //    `set_options()` afterwards does not update it, so switching RGBA -> RGB
    //    post-header panics in YCCK's SIMD YCbCr pass ("Slice to small").
    // 2. `(RGB, RGBA)` is unimplemented (Adobe APP14 transform=0 3-ch RGB) and
    //    `(CMYK | YCCK, RGBA)` hardcode 3-byte strides, corrupting pixels/alpha.
    // Requesting `ColorSpace::RGB` up front converts YCbCr, RGB, CMYK, and YCCK
    // cleanly (while 1-ch grayscale still auto-selects `Luma`), then we expand
    // to opaque RGBA8 below.
    let options = DecoderOptions::default()
        .jpeg_set_out_colorspace(ColorSpace::RGB)
        .set_max_width(max_dim)
        .set_max_height(max_dim);
    let mut decoder = JpegDecoder::new_with_options(bytes, options);
    decoder
        .decode_headers()
        .map_err(|e| MediaError::DecodeFailed(e.to_string()))?;
    let info = decoder
        .info()
        .ok_or_else(|| MediaError::DecodeFailed("missing JPEG frame header".to_owned()))?;
    let width = u32::from(info.width);
    let height = u32::from(info.height);
    check_decoded_bounds(width, height, limits)?;

    let out_size = decoder
        .output_buffer_size()
        .ok_or_else(|| MediaError::InvalidDimensions("GIF frame pixels exceed limit".to_owned()))?;
    let max_buf = usize::try_from(limits.max_frame_pixels.saturating_mul(4)).unwrap_or(usize::MAX);
    if out_size > max_buf {
        return Err(MediaError::InvalidDimensions(
            "GIF frame pixels exceed limit".to_owned(),
        ));
    }
    decode_scratch.resize(out_size, 0);
    decoder
        .decode_into(&mut decode_scratch[..out_size])
        .map_err(|e| MediaError::DecodeFailed(e.to_string()))?;
    let colorspace = decoder.get_output_colorspace().unwrap_or(ColorSpace::RGB);
    normalize_jpeg_colorspace_into(
        &decode_scratch[..out_size],
        width as usize,
        height as usize,
        colorspace,
        rgba_out,
    )?;
    Ok((width, height))
}

fn normalize_jpeg_colorspace_into(
    raw: &[u8],
    width: usize,
    height: usize,
    colorspace: ColorSpace,
    out: &mut Vec<u8>,
) -> Result<(), MediaError> {
    let pixels = width
        .checked_mul(height)
        .ok_or_else(|| MediaError::InvalidDimensions("GIF frame pixels exceed limit".to_owned()))?;
    let expected_rgba = pixels
        .checked_mul(4)
        .ok_or_else(|| MediaError::InvalidDimensions("GIF frame pixels exceed limit".to_owned()))?;
    out.clear();
    if out.capacity() < expected_rgba {
        out.reserve(expected_rgba);
    }
    match colorspace {
        ColorSpace::RGBA => {
            if raw.len() != expected_rgba {
                return Err(MediaError::InvalidBufferSize);
            }
            out.extend_from_slice(raw);
            Ok(())
        }
        ColorSpace::RGB => {
            if raw.len() != pixels * 3 {
                return Err(MediaError::InvalidBufferSize);
            }
            for rgb in raw.as_chunks::<3>().0 {
                out.extend_from_slice(&[rgb[0], rgb[1], rgb[2], 255]);
            }
            Ok(())
        }
        ColorSpace::Luma => {
            if raw.len() != pixels {
                return Err(MediaError::InvalidBufferSize);
            }
            for &y in raw {
                out.extend_from_slice(&[y, y, y, 255]);
            }
            Ok(())
        }
        ColorSpace::LumaA => {
            if raw.len() != pixels * 2 {
                return Err(MediaError::InvalidBufferSize);
            }
            for ya in raw.as_chunks::<2>().0 {
                out.extend_from_slice(&[ya[0], ya[0], ya[0], ya[1]]);
            }
            Ok(())
        }
        other => Err(MediaError::DecodeFailed(format!(
            "unsupported JPEG output colorspace: {other:?}"
        ))),
    }
}

fn decode_png_into_rgba(
    bytes: &[u8],
    limits: &UgoiraLimits,
    rgba_out: &mut Vec<u8>,
    decode_scratch: &mut Vec<u8>,
) -> Result<(u32, u32), MediaError> {
    let max_bytes = limits
        .max_frame_pixels
        .saturating_mul(8)
        .min(limits.max_decoded_window_bytes.saturating_mul(2))
        .max(64 * 1024);
    let mut decoder = PngDecoder::new_with_limits(
        Cursor::new(bytes),
        PngLimits {
            bytes: usize::try_from(max_bytes).unwrap_or(usize::MAX),
        },
    );
    decoder.set_transformations(
        Transformations::EXPAND | Transformations::STRIP_16 | Transformations::ALPHA,
    );
    let mut reader = decoder
        .read_info()
        .map_err(|e| MediaError::DecodeFailed(e.to_string()))?;
    let (width, height) = {
        let info = reader.info();
        (info.width, info.height)
    };
    check_decoded_bounds(width, height, limits)?;

    let buf_size = reader
        .output_buffer_size()
        .ok_or_else(|| MediaError::InvalidDimensions("GIF frame pixels exceed limit".to_owned()))?;
    let max_buf = usize::try_from(limits.max_frame_pixels.saturating_mul(4)).unwrap_or(usize::MAX);
    if buf_size > max_buf {
        return Err(MediaError::InvalidDimensions(
            "GIF frame pixels exceed limit".to_owned(),
        ));
    }
    let pixels = (width as usize)
        .checked_mul(height as usize)
        .ok_or_else(|| MediaError::InvalidDimensions("GIF frame pixels exceed limit".to_owned()))?;

    // Fast path: decode RGBA PNGs directly into `rgba_out` without an
    // intermediate `raw.to_vec()` copy.
    if reader.output_color_type().0 == PngColorType::Rgba {
        rgba_out.resize(buf_size, 0);
        let frame_info = reader
            .next_frame(&mut rgba_out[..buf_size])
            .map_err(|e| MediaError::DecodeFailed(e.to_string()))?;
        let frame_len = frame_info.buffer_size();
        if frame_info.color_type == PngColorType::Rgba {
            if frame_len != pixels * 4 {
                return Err(MediaError::InvalidBufferSize);
            }
            rgba_out.truncate(frame_len);
            return Ok((width, height));
        }
        // Fallback if decoder unexpectedly changed color type.
        decode_scratch.clear();
        decode_scratch.extend_from_slice(&rgba_out[..frame_len]);
        expand_png_colorspace_into(
            &decode_scratch[..frame_len],
            pixels,
            frame_info.color_type,
            rgba_out,
        )?;
        return Ok((width, height));
    }

    decode_scratch.resize(buf_size, 0);
    let frame_info = reader
        .next_frame(&mut decode_scratch[..buf_size])
        .map_err(|e| MediaError::DecodeFailed(e.to_string()))?;
    expand_png_colorspace_into(
        &decode_scratch[..frame_info.buffer_size()],
        pixels,
        frame_info.color_type,
        rgba_out,
    )?;
    Ok((width, height))
}

fn expand_png_colorspace_into(
    raw: &[u8],
    pixels: usize,
    color_type: PngColorType,
    out: &mut Vec<u8>,
) -> Result<(), MediaError> {
    let expected_rgba = pixels
        .checked_mul(4)
        .ok_or_else(|| MediaError::InvalidDimensions("GIF frame pixels exceed limit".to_owned()))?;
    out.clear();
    if out.capacity() < expected_rgba {
        out.reserve(expected_rgba);
    }
    match color_type {
        PngColorType::Rgba => {
            if raw.len() != expected_rgba {
                return Err(MediaError::InvalidBufferSize);
            }
            out.extend_from_slice(raw);
            Ok(())
        }
        PngColorType::Rgb => {
            if raw.len() != pixels * 3 {
                return Err(MediaError::InvalidBufferSize);
            }
            for rgb in raw.as_chunks::<3>().0 {
                out.extend_from_slice(&[rgb[0], rgb[1], rgb[2], 255]);
            }
            Ok(())
        }
        PngColorType::GrayscaleAlpha => {
            if raw.len() != pixels * 2 {
                return Err(MediaError::InvalidBufferSize);
            }
            for ya in raw.as_chunks::<2>().0 {
                out.extend_from_slice(&[ya[0], ya[0], ya[0], ya[1]]);
            }
            Ok(())
        }
        PngColorType::Grayscale => {
            if raw.len() != pixels {
                return Err(MediaError::InvalidBufferSize);
            }
            for &y in raw {
                out.extend_from_slice(&[y, y, y, 255]);
            }
            Ok(())
        }
        other => Err(MediaError::DecodeFailed(format!(
            "unexpected PNG color type after transform: {other:?}"
        ))),
    }
}

fn check_decoded_bounds(width: u32, height: u32, limits: &UgoiraLimits) -> Result<(), MediaError> {
    if width == 0
        || height == 0
        || width > u32::from(u16::MAX)
        || height > u32::from(u16::MAX)
        || width > limits.max_frame_dimension
        || height > limits.max_frame_dimension
    {
        return Err(MediaError::InvalidDimensions(
            "GIF frame dimensions are invalid".to_owned(),
        ));
    }
    let pixels = u64::from(width) * u64::from(height);
    if pixels > limits.max_frame_pixels || pixels > limits.max_decoded_window_bytes / 4 {
        return Err(MediaError::InvalidDimensions(
            "GIF frame pixels exceed limit".to_owned(),
        ));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use jpeg_encoder::{ColorType, Encoder};

    use super::*;

    fn blinn_8x8(a: u8, b: u8) -> u8 {
        let t = u16::from(a) * u16::from(b) + 128;
        ((t + (t >> 8)) >> 8) as u8
    }

    fn expected_rgb_from_cmyk(cmyk: [u8; 4]) -> [u8; 3] {
        let k = 255 - cmyk[3];
        [
            blinn_8x8(255 - cmyk[0], k),
            blinn_8x8(255 - cmyk[1], k),
            blinn_8x8(255 - cmyk[2], k),
        ]
    }

    fn two_stripe_cmyk_buffer(width: u16, height: u16, top: [u8; 4], bottom: [u8; 4]) -> Vec<u8> {
        let mut buf = Vec::with_capacity(usize::from(width) * usize::from(height) * 4);
        for y in 0..height {
            let px = if y < height / 2 { top } else { bottom };
            for _ in 0..width {
                buf.extend_from_slice(&px);
            }
        }
        buf
    }

    fn encode_4ch_jpeg(width: u16, height: u16, data: &[u8], color_type: ColorType) -> Vec<u8> {
        let mut out = Vec::new();
        let encoder = Encoder::new(&mut out, 100);
        encoder.encode(data, width, height, color_type).unwrap();
        out
    }

    #[test]
    fn decodes_4_component_cmyk_jpeg_to_exact_rgba_without_stride_corruption() {
        let top_cmyk = [0, 255, 255, 0]; // pure red: [255, 0, 0]
        let bottom_cmyk = [51, 153, 204, 51]; // [163, 82, 41]
        let cmyk_buf = two_stripe_cmyk_buffer(16, 16, top_cmyk, bottom_cmyk);
        let jpg = encode_4ch_jpeg(16, 16, &cmyk_buf, ColorType::Cmyk);

        let mut probe = JpegDecoder::new(jpg.as_slice());
        probe.decode_headers().unwrap();
        assert_eq!(probe.info().unwrap().components, 4);
        assert_eq!(probe.get_input_colorspace(), Some(ColorSpace::CMYK));

        let decoded = decode_frame_to_rgba(&jpg, &UgoiraLimits::default()).unwrap();
        assert_eq!((decoded.width, decoded.height), (16, 16));
        assert_eq!(decoded.rgba.len(), 16 * 16 * 4);

        let top_rgb = expected_rgb_from_cmyk(top_cmyk);
        let bottom_rgb = expected_rgb_from_cmyk(bottom_cmyk);
        assert_eq!(top_rgb, [255, 0, 0]);
        assert_eq!(bottom_rgb, [163, 82, 41]);

        for y in 0..16usize {
            let want = if y < 8 { top_rgb } else { bottom_rgb };
            for x in 0..16usize {
                let idx = (y * 16 + x) * 4;
                assert_eq!(
                    &decoded.rgba[idx..idx + 4],
                    &[want[0], want[1], want[2], 255],
                    "CMYK mismatch at ({x}, {y})"
                );
            }
        }
    }

    #[test]
    fn decodes_4_component_ycck_jpeg_to_exact_rgba_without_stride_corruption() {
        let top_cmyk = [255, 0, 255, 0]; // pure green: [0, 255, 0]
        let bottom_cmyk = [255, 255, 0, 0]; // pure blue: [0, 0, 255]
        let cmyk_buf = two_stripe_cmyk_buffer(16, 16, top_cmyk, bottom_cmyk);
        let jpg = encode_4ch_jpeg(16, 16, &cmyk_buf, ColorType::CmykAsYcck);

        let mut probe = JpegDecoder::new(jpg.as_slice());
        probe.decode_headers().unwrap();
        assert_eq!(probe.info().unwrap().components, 4);
        assert_eq!(probe.get_input_colorspace(), Some(ColorSpace::YCCK));

        let decoded = decode_frame_to_rgba(&jpg, &UgoiraLimits::default()).unwrap();
        assert_eq!((decoded.width, decoded.height), (16, 16));
        assert_eq!(decoded.rgba.len(), 16 * 16 * 4);

        let top_rgb = expected_rgb_from_cmyk(top_cmyk);
        let bottom_rgb = expected_rgb_from_cmyk(bottom_cmyk);
        assert_eq!(top_rgb, [0, 255, 0]);
        assert_eq!(bottom_rgb, [0, 0, 255]);

        for y in 0..16usize {
            let want = if y < 8 { top_rgb } else { bottom_rgb };
            for x in 0..16usize {
                let idx = (y * 16 + x) * 4;
                assert_eq!(decoded.rgba[idx + 3], 255, "alpha mismatch at ({x}, {y})");
                assert!(
                    decoded.rgba[idx].abs_diff(want[0]) <= 2
                        && decoded.rgba[idx + 1].abs_diff(want[1]) <= 2
                        && decoded.rgba[idx + 2].abs_diff(want[2]) <= 2,
                    "YCCK mismatch at ({x}, {y}): got {:?}, want {:?}",
                    &decoded.rgba[idx..idx + 4],
                    [want[0], want[1], want[2], 255]
                );
            }
        }
    }

    #[test]
    fn decodes_grayscale_luma_jpeg_when_rgb_output_requested_up_front() {
        let gray = vec![140u8; 16 * 16];
        let jpg = encode_4ch_jpeg(16, 16, &gray, ColorType::Luma);

        let decoded = decode_frame_to_rgba(&jpg, &UgoiraLimits::default()).unwrap();
        assert_eq!((decoded.width, decoded.height), (16, 16));
        for &px in decoded.rgba.as_chunks::<4>().0 {
            assert_eq!(px, [140, 140, 140, 255]);
        }
    }
}
