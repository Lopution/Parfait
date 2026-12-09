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
    limits.validate()?;
    let header = UgoiraFrameHeader::parse(bytes)?;
    header.validate(limits)?;

    if header.width > u32::from(u16::MAX) || header.height > u32::from(u16::MAX) {
        return Err(MediaError::InvalidDimensions(
            "GIF frame dimensions are invalid".to_owned(),
        ));
    }

    let decoded = match header.format {
        UgoiraImageFormat::Jpeg => decode_jpeg_rgba(bytes, limits)?,
        UgoiraImageFormat::Png => decode_png_rgba(bytes, limits)?,
        other @ (UgoiraImageFormat::Webp | UgoiraImageFormat::Gif) => {
            return Err(MediaError::UnsupportedEncodedFormat(other));
        }
    };

    if decoded.width != header.width || decoded.height != header.height {
        return Err(MediaError::InvalidDimensions(
            "decoded frame dimensions differ from header".to_owned(),
        ));
    }
    let expected_len = (decoded.width as usize)
        .checked_mul(decoded.height as usize)
        .and_then(|px| px.checked_mul(4))
        .ok_or_else(|| MediaError::InvalidDimensions("GIF frame pixels exceed limit".to_owned()))?;
    if decoded.rgba.len() != expected_len {
        return Err(MediaError::InvalidBufferSize);
    }
    Ok(decoded)
}

fn decode_jpeg_rgba(bytes: &[u8], limits: &UgoiraLimits) -> Result<DecodedRgbaFrame, MediaError> {
    let max_dim = (limits.max_frame_dimension as usize).min(usize::from(u16::MAX));
    let options = DecoderOptions::default()
        .jpeg_set_out_colorspace(ColorSpace::RGBA)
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
    let components = info.components;
    check_decoded_bounds(width, height, limits)?;

    // zune-jpeg 0.4.21 marks Adobe APP14 transform=0 as CMYK during header
    // parsing and reclassifies 3-component frames to RGB inside `decode()`,
    // where `(RGB, RGBA)` is unimplemented while `(RGB, RGB)` is supported.
    let is_rgb_jpeg = matches!(decoder.get_input_colorspace(), Some(ColorSpace::RGB))
        || (components == 3 && decoder.get_input_colorspace() == Some(ColorSpace::CMYK));
    if is_rgb_jpeg {
        let opts = decoder
            .get_options()
            .jpeg_set_out_colorspace(ColorSpace::RGB);
        decoder.set_options(opts);
    }

    let raw = decoder
        .decode()
        .map_err(|e| MediaError::DecodeFailed(e.to_string()))?;
    let colorspace = decoder.get_output_colorspace().unwrap_or(ColorSpace::RGBA);
    let rgba = normalize_jpeg_colorspace(&raw, width as usize, height as usize, colorspace)?;
    Ok(DecodedRgbaFrame {
        width,
        height,
        rgba,
    })
}

fn normalize_jpeg_colorspace(
    raw: &[u8],
    width: usize,
    height: usize,
    colorspace: ColorSpace,
) -> Result<Vec<u8>, MediaError> {
    let pixels = width
        .checked_mul(height)
        .ok_or_else(|| MediaError::InvalidDimensions("GIF frame pixels exceed limit".to_owned()))?;
    match colorspace {
        ColorSpace::RGBA => {
            if raw.len() != pixels * 4 {
                return Err(MediaError::InvalidBufferSize);
            }
            Ok(raw.to_vec())
        }
        ColorSpace::RGB => {
            if raw.len() != pixels * 3 {
                return Err(MediaError::InvalidBufferSize);
            }
            let mut out = Vec::with_capacity(pixels * 4);
            for rgb in raw.as_chunks::<3>().0 {
                out.extend_from_slice(&[rgb[0], rgb[1], rgb[2], 255]);
            }
            Ok(out)
        }
        ColorSpace::Luma => {
            if raw.len() != pixels {
                return Err(MediaError::InvalidBufferSize);
            }
            let mut out = Vec::with_capacity(pixels * 4);
            for &y in raw {
                out.extend_from_slice(&[y, y, y, 255]);
            }
            Ok(out)
        }
        ColorSpace::LumaA => {
            if raw.len() != pixels * 2 {
                return Err(MediaError::InvalidBufferSize);
            }
            let mut out = Vec::with_capacity(pixels * 4);
            for ya in raw.as_chunks::<2>().0 {
                out.extend_from_slice(&[ya[0], ya[0], ya[0], ya[1]]);
            }
            Ok(out)
        }
        ColorSpace::CMYK | ColorSpace::YCCK => {
            if raw.len() != pixels * 4 {
                return Err(MediaError::InvalidBufferSize);
            }
            let mut out = Vec::with_capacity(pixels * 4);
            for cmyk in raw.as_chunks::<4>().0 {
                // Adobe inverted CMYK convention used in JPEGs: R = C*K/255.
                let k = u16::from(cmyk[3]);
                let r = ((u16::from(cmyk[0]) * k + 127) / 255) as u8;
                let g = ((u16::from(cmyk[1]) * k + 127) / 255) as u8;
                let b = ((u16::from(cmyk[2]) * k + 127) / 255) as u8;
                out.extend_from_slice(&[r, g, b, 255]);
            }
            Ok(out)
        }
        other => Err(MediaError::DecodeFailed(format!(
            "unsupported JPEG output colorspace: {other:?}"
        ))),
    }
}

fn decode_png_rgba(bytes: &[u8], limits: &UgoiraLimits) -> Result<DecodedRgbaFrame, MediaError> {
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
    let mut buf = vec![0u8; buf_size];
    let frame_info = reader
        .next_frame(&mut buf)
        .map_err(|e| MediaError::DecodeFailed(e.to_string()))?;
    let raw = &buf[..frame_info.buffer_size()];
    let pixels = (width as usize)
        .checked_mul(height as usize)
        .ok_or_else(|| MediaError::InvalidDimensions("GIF frame pixels exceed limit".to_owned()))?;

    let rgba = match frame_info.color_type {
        PngColorType::Rgba => {
            if raw.len() != pixels * 4 {
                return Err(MediaError::InvalidBufferSize);
            }
            raw.to_vec()
        }
        PngColorType::Rgb => {
            if raw.len() != pixels * 3 {
                return Err(MediaError::InvalidBufferSize);
            }
            let mut out = Vec::with_capacity(pixels * 4);
            for rgb in raw.as_chunks::<3>().0 {
                out.extend_from_slice(&[rgb[0], rgb[1], rgb[2], 255]);
            }
            out
        }
        PngColorType::GrayscaleAlpha => {
            if raw.len() != pixels * 2 {
                return Err(MediaError::InvalidBufferSize);
            }
            let mut out = Vec::with_capacity(pixels * 4);
            for ya in raw.as_chunks::<2>().0 {
                out.extend_from_slice(&[ya[0], ya[0], ya[0], ya[1]]);
            }
            out
        }
        PngColorType::Grayscale => {
            if raw.len() != pixels {
                return Err(MediaError::InvalidBufferSize);
            }
            let mut out = Vec::with_capacity(pixels * 4);
            for &y in raw {
                out.extend_from_slice(&[y, y, y, 255]);
            }
            out
        }
        other => {
            return Err(MediaError::DecodeFailed(format!(
                "unexpected PNG color type after transform: {other:?}"
            )))
        }
    };

    Ok(DecodedRgbaFrame {
        width,
        height,
        rgba,
    })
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
