//! Pure-Rust baseline JPEG encoder for tightly-packed RGBA8 buffers.

use jpeg_encoder::{ColorType, Encoder};

use super::MediaError;

/// Encodes tightly-packed RGBA8 pixels into a baseline JPEG byte buffer.
///
/// Alpha bytes are ignored (callers flatten transparency onto white before
/// calling when visual background flattening is required). `quality` is clamped
/// to `1..=100`.
pub fn encode_jpeg_rgba(
    width: u32,
    height: u32,
    rgba: &[u8],
    quality: u8,
) -> Result<Vec<u8>, MediaError> {
    if width == 0 || height == 0 || width > u32::from(u16::MAX) || height > u32::from(u16::MAX) {
        return Err(MediaError::InvalidDimensions(
            "JPEG dimensions are invalid".to_owned(),
        ));
    }
    let expected_len = (width as usize)
        .checked_mul(height as usize)
        .and_then(|px| px.checked_mul(4))
        .ok_or_else(|| MediaError::InvalidDimensions("JPEG pixels overflow".to_owned()))?;
    if rgba.len() != expected_len {
        return Err(MediaError::InvalidBufferSize);
    }

    let clamped_quality = quality.clamp(1, 100);
    let mut out = Vec::new();
    let encoder = Encoder::new(&mut out, clamped_quality);
    encoder
        .encode(rgba, width as u16, height as u16, ColorType::Rgba)
        .map_err(|e| MediaError::EncodeFailed(e.to_string()))?;
    Ok(out)
}
