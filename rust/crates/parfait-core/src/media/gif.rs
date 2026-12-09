//! Bounded, incremental frame-at-a-time GIF encoder for Ugoira exports.
//!
//! Retains only the bounded GIF output stream and the single frame currently
//! being quantized — never the full decoded frame sequence.

use std::io::{self, Write};

use gif::{Encoder as GifEncoder, Frame as GifFrame, Repeat};

use crate::ugoira::{UgoiraArchiveHandle, UgoiraLimits};

use super::decode::decode_frame_to_rgba;
use super::MediaError;

const QUANTIZE_SPEED: i32 = 10;

/// Writer capping accumulated GIF bytes strictly at `max_bytes` so oversized
/// exports abort mid-frame without unbounded heap growth.
struct BoundedVecWriter {
    buf: Vec<u8>,
    max_bytes: usize,
    exceeded: bool,
}

impl BoundedVecWriter {
    fn new(max_bytes: usize) -> Self {
        Self {
            buf: Vec::new(),
            max_bytes,
            exceeded: false,
        }
    }

    fn into_inner(self) -> Vec<u8> {
        self.buf
    }
}

impl Write for BoundedVecWriter {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        if self.buf.len().saturating_add(data.len()) > self.max_bytes {
            self.exceeded = true;
            return Err(io::Error::other("GIF output exceeds limit"));
        }
        self.buf.extend_from_slice(data);
        Ok(data.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

/// Incremental Ugoira GIF export session enforcing [`UgoiraLimits`] on every frame.
pub struct GifExportSession {
    limits: UgoiraLimits,
    max_export_bytes: usize,
    width: Option<u16>,
    height: Option<u16>,
    frame_count: usize,
    finished: bool,
    disposed: bool,
    encoder: Option<GifEncoder<BoundedVecWriter>>,
}

impl GifExportSession {
    pub fn new(limits: UgoiraLimits) -> Result<Self, MediaError> {
        limits.validate()?;
        let max_export_bytes = usize::try_from(limits.max_export_bytes).unwrap_or(usize::MAX);
        Ok(Self {
            limits,
            max_export_bytes,
            width: None,
            height: None,
            frame_count: 0,
            finished: false,
            disposed: false,
            encoder: None,
        })
    }

    pub fn is_disposed(&self) -> bool {
        self.disposed
    }

    pub fn frame_count(&self) -> usize {
        self.frame_count
    }

    /// Reads frame `index` directly from `archive`, validates/decodes it, and
    /// writes the quantized GIF frame without bouncing frame bytes across FFI.
    pub fn add_archive_frame(
        &mut self,
        archive: &UgoiraArchiveHandle,
        index: usize,
        delay_cs: u16,
    ) -> Result<(), MediaError> {
        self.ensure_writable()?;
        if self.frame_count >= self.limits.max_frame_count {
            return Err(MediaError::FrameCountExceeded);
        }
        let encoded = archive.read_frame_bytes(index)?;
        self.add_encoded_frame(&encoded, delay_cs)
    }

    /// Validates, decodes a JPEG/PNG frame, quantizes it, and appends it.
    pub fn add_encoded_frame(&mut self, bytes: &[u8], delay_cs: u16) -> Result<(), MediaError> {
        self.ensure_writable()?;
        if self.frame_count >= self.limits.max_frame_count {
            return Err(MediaError::FrameCountExceeded);
        }
        let decoded = decode_frame_to_rgba(bytes, &self.limits)?;
        self.add_rgba_frame(decoded.width, decoded.height, decoded.rgba, delay_cs)
    }

    /// Quantizes and appends one tightly-packed RGBA8 frame.
    pub fn add_rgba_frame(
        &mut self,
        width: u32,
        height: u32,
        mut rgba: Vec<u8>,
        delay_cs: u16,
    ) -> Result<(), MediaError> {
        self.ensure_writable()?;
        if width == 0 || height == 0 {
            return Err(MediaError::InvalidDimensions(
                "GIF frame has invalid dimensions".to_owned(),
            ));
        }
        if width > u32::from(u16::MAX)
            || height > u32::from(u16::MAX)
            || width > self.limits.max_frame_dimension
            || height > self.limits.max_frame_dimension
        {
            return Err(MediaError::InvalidDimensions(
                "GIF frame dimensions exceed limit".to_owned(),
            ));
        }
        let pixels = u64::from(width) * u64::from(height);
        if pixels > self.limits.max_frame_pixels
            || pixels > self.limits.max_decoded_window_bytes / 4
        {
            return Err(MediaError::InvalidDimensions(
                "GIF frame pixels exceed limit".to_owned(),
            ));
        }
        if self.frame_count >= self.limits.max_frame_count {
            return Err(MediaError::FrameCountExceeded);
        }

        let w_u16 = width as u16;
        let h_u16 = height as u16;
        if let (Some(prev_w), Some(prev_h)) = (self.width, self.height) {
            if prev_w != w_u16 || prev_h != h_u16 {
                return Err(MediaError::InvalidDimensions(
                    "GIF frames have inconsistent dimensions".to_owned(),
                ));
            }
        }

        let expected_len = (width as usize)
            .checked_mul(height as usize)
            .and_then(|px| px.checked_mul(4))
            .ok_or_else(|| {
                MediaError::InvalidDimensions("GIF frame pixels exceed limit".to_owned())
            })?;
        if rgba.len() != expected_len {
            return Err(MediaError::InvalidBufferSize);
        }

        if self.encoder.is_none() {
            let writer = BoundedVecWriter::new(self.max_export_bytes);
            let mut enc = GifEncoder::new(writer, w_u16, h_u16, &[])
                .map_err(|e| map_gif_encode_error(e, false))?;
            enc.set_repeat(Repeat::Infinite)
                .map_err(|e| map_gif_encode_error(e, false))?;
            self.encoder = Some(enc);
        }

        let mut frame = GifFrame::from_rgba_speed(w_u16, h_u16, &mut rgba, QUANTIZE_SPEED);
        frame.delay = delay_cs.max(1);

        let enc = self.encoder.as_mut().expect("encoder initialized above");
        if let Err(err) = enc.write_frame(&frame) {
            let exceeded = self
                .encoder
                .take()
                .and_then(|e| e.into_inner().ok())
                .is_some_and(|w| w.exceeded);
            return Err(map_gif_encode_error(err, exceeded));
        }

        self.width = Some(w_u16);
        self.height = Some(h_u16);
        self.frame_count += 1;
        Ok(())
    }

    /// Finalizes the GIF trailer and returns the complete encoded GIF bytes.
    pub fn finish(&mut self) -> Result<Vec<u8>, MediaError> {
        self.ensure_writable()?;
        if self.frame_count == 0 {
            return Err(MediaError::EmptyGif);
        }
        self.finished = true;
        let enc = self.encoder.take().ok_or(MediaError::EmptyGif)?;
        let writer = enc
            .into_inner()
            .map_err(|e| map_gif_encode_error(e, false))?;
        let exceeded = writer.exceeded;
        let bytes = writer.into_inner();
        if exceeded || bytes.len() > self.max_export_bytes {
            return Err(MediaError::ExportSizeExceeded);
        }
        Ok(bytes)
    }

    /// Idempotently drops any buffered output and rejects further operations.
    pub fn dispose(&mut self) {
        self.disposed = true;
        self.encoder.take();
    }

    fn ensure_writable(&self) -> Result<(), MediaError> {
        if self.disposed {
            return Err(MediaError::Disposed);
        }
        if self.finished {
            return Err(MediaError::Finished);
        }
        Ok(())
    }
}

fn map_gif_encode_error(err: gif::EncodingError, writer_exceeded: bool) -> MediaError {
    if writer_exceeded {
        return MediaError::ExportSizeExceeded;
    }
    if let gif::EncodingError::Io(ref io_err) = err {
        if io_err.to_string().contains("GIF output exceeds limit") {
            return MediaError::ExportSizeExceeded;
        }
    }
    MediaError::EncodeFailed(err.to_string())
}

#[cfg(test)]
mod tests {
    use std::io::Cursor;

    use png::{BitDepth, ColorType, Encoder as PngEncoder};

    use super::*;
    use crate::media::{decode_frame_to_rgba, encode_jpeg_rgba};
    use crate::ugoira::{UgoiraFrameHeader, UgoiraImageFormat};

    fn make_png(width: u32, height: u32, rgba: &[u8]) -> Vec<u8> {
        let mut out = Vec::new();
        {
            let mut enc = PngEncoder::new(&mut out, width, height);
            enc.set_color(ColorType::Rgba);
            enc.set_depth(BitDepth::Eight);
            let mut writer = enc.write_header().unwrap();
            writer.write_image_data(rgba).unwrap();
        }
        out
    }

    fn solid_rgba(width: u32, height: u32, pixel: [u8; 4]) -> Vec<u8> {
        let mut out = Vec::with_capacity((width * height * 4) as usize);
        for _ in 0..(width * height) {
            out.extend_from_slice(&pixel);
        }
        out
    }

    fn make_stored_zip(entries: &[(&str, &[u8])]) -> Vec<u8> {
        let mut data = Vec::new();
        let mut cd = Vec::new();
        for &(name, body) in entries {
            let offset = data.len() as u32;
            let crc = crc32fast::hash(body);
            let name_bytes = name.as_bytes();
            data.extend_from_slice(&0x0403_4b50u32.to_le_bytes());
            data.extend_from_slice(&20u16.to_le_bytes());
            data.extend_from_slice(&0u16.to_le_bytes());
            data.extend_from_slice(&0u16.to_le_bytes()); // stored
            data.extend_from_slice(&0u16.to_le_bytes());
            data.extend_from_slice(&0u16.to_le_bytes());
            data.extend_from_slice(&crc.to_le_bytes());
            data.extend_from_slice(&(body.len() as u32).to_le_bytes());
            data.extend_from_slice(&(body.len() as u32).to_le_bytes());
            data.extend_from_slice(&(name_bytes.len() as u16).to_le_bytes());
            data.extend_from_slice(&0u16.to_le_bytes());
            data.extend_from_slice(name_bytes);
            data.extend_from_slice(body);

            cd.extend_from_slice(&0x0201_4b50u32.to_le_bytes());
            cd.extend_from_slice(&20u16.to_le_bytes());
            cd.extend_from_slice(&20u16.to_le_bytes());
            cd.extend_from_slice(&0u16.to_le_bytes());
            cd.extend_from_slice(&0u16.to_le_bytes());
            cd.extend_from_slice(&0u16.to_le_bytes());
            cd.extend_from_slice(&0u16.to_le_bytes());
            cd.extend_from_slice(&crc.to_le_bytes());
            cd.extend_from_slice(&(body.len() as u32).to_le_bytes());
            cd.extend_from_slice(&(body.len() as u32).to_le_bytes());
            cd.extend_from_slice(&(name_bytes.len() as u16).to_le_bytes());
            cd.extend_from_slice(&0u16.to_le_bytes());
            cd.extend_from_slice(&0u16.to_le_bytes());
            cd.extend_from_slice(&0u16.to_le_bytes());
            cd.extend_from_slice(&0u16.to_le_bytes());
            cd.extend_from_slice(&0u32.to_le_bytes());
            cd.extend_from_slice(&offset.to_le_bytes());
            cd.extend_from_slice(name_bytes);
        }
        let cd_offset = data.len() as u32;
        let cd_size = cd.len() as u32;
        data.extend_from_slice(&cd);
        data.extend_from_slice(&0x0605_4b50u32.to_le_bytes());
        data.extend_from_slice(&0u16.to_le_bytes());
        data.extend_from_slice(&0u16.to_le_bytes());
        data.extend_from_slice(&(entries.len() as u16).to_le_bytes());
        data.extend_from_slice(&(entries.len() as u16).to_le_bytes());
        data.extend_from_slice(&cd_size.to_le_bytes());
        data.extend_from_slice(&cd_offset.to_le_bytes());
        data.extend_from_slice(&0u16.to_le_bytes());
        data
    }

    #[test]
    fn encodes_jpeg_and_round_trips_decode_and_header() {
        let rgba = solid_rgba(32, 24, [200, 80, 120, 255]);
        let jpg = encode_jpeg_rgba(32, 24, &rgba, 90).unwrap();
        let header = UgoiraFrameHeader::parse(&jpg).unwrap();
        assert_eq!(header.format, UgoiraImageFormat::Jpeg);
        assert_eq!((header.width, header.height), (32, 24));

        let decoded = decode_frame_to_rgba(&jpg, &UgoiraLimits::default()).unwrap();
        assert_eq!((decoded.width, decoded.height), (32, 24));
        assert_eq!(decoded.rgba.len(), 32 * 24 * 4);
        assert!(decoded.rgba[0].abs_diff(200) <= 6);
        assert!(decoded.rgba[1].abs_diff(80) <= 6);
        assert!(decoded.rgba[2].abs_diff(120) <= 6);
        assert_eq!(decoded.rgba[3], 255);
    }

    #[test]
    fn decodes_png_and_exports_multi_frame_gif_with_delays_and_archive_path() {
        let frame0_png = make_png(16, 12, &solid_rgba(16, 12, [255, 0, 0, 255]));
        let frame1_jpg = encode_jpeg_rgba(16, 12, &solid_rgba(16, 12, [0, 180, 255, 255]), 92)
            .expect("jpeg encode");
        let zip = make_stored_zip(&[("000000.png", &frame0_png), ("000001.jpg", &frame1_jpg)]);
        let archive = UgoiraArchiveHandle::from_bytes(
            zip,
            &["000000.png", "000001.jpg"],
            UgoiraLimits::default(),
        )
        .unwrap();

        let mut session = GifExportSession::new(UgoiraLimits::default()).unwrap();
        session.add_archive_frame(&archive, 0, 8).unwrap();
        session.add_archive_frame(&archive, 1, 12).unwrap();
        assert_eq!(session.frame_count(), 2);

        let gif_bytes = session.finish().unwrap();
        assert_eq!(&gif_bytes[..6], b"GIF89a");

        let mut dec = gif::DecodeOptions::new()
            .read_info(Cursor::new(&gif_bytes))
            .expect("decodable gif");
        assert_eq!((dec.width(), dec.height()), (16, 12));
        let f0 = dec.read_next_frame().unwrap().expect("frame 0");
        assert_eq!(f0.delay, 8);
        let f1 = dec.read_next_frame().unwrap().expect("frame 1");
        assert_eq!(f1.delay, 12);
        assert!(dec.read_next_frame().unwrap().is_none());
    }

    #[test]
    fn handles_one_pixel_rgba_frame_and_alpha() {
        let mut session = GifExportSession::new(UgoiraLimits::default()).unwrap();
        session
            .add_rgba_frame(1, 1, vec![12, 34, 56, 0], 5)
            .unwrap();
        let bytes = session.finish().unwrap();
        assert_eq!(&bytes[..6], b"GIF89a");
        let mut dec = gif::DecodeOptions::new()
            .read_info(Cursor::new(&bytes))
            .unwrap();
        assert_eq!((dec.width(), dec.height()), (1, 1));
        assert!(dec.read_next_frame().unwrap().is_some());
    }

    #[test]
    fn enforces_limits_dimension_consistency_and_lifecycle() {
        // Empty finish rejected
        let mut empty = GifExportSession::new(UgoiraLimits::default()).unwrap();
        assert_eq!(empty.finish(), Err(MediaError::EmptyGif));

        // Dimension mismatch rejected
        let mut mismatch = GifExportSession::new(UgoiraLimits::default()).unwrap();
        mismatch
            .add_rgba_frame(8, 8, solid_rgba(8, 8, [1, 2, 3, 255]), 8)
            .unwrap();
        assert!(matches!(
            mismatch.add_rgba_frame(8, 9, solid_rgba(8, 9, [1, 2, 3, 255]), 8),
            Err(MediaError::InvalidDimensions(_))
        ));

        // Frame count cap rejected
        let mut limited = GifExportSession::new(UgoiraLimits {
            max_frame_count: 1,
            ..UgoiraLimits::default()
        })
        .unwrap();
        limited
            .add_rgba_frame(4, 4, solid_rgba(4, 4, [9, 9, 9, 255]), 8)
            .unwrap();
        assert_eq!(
            limited.add_rgba_frame(4, 4, solid_rgba(4, 4, [9, 9, 9, 255]), 8),
            Err(MediaError::FrameCountExceeded)
        );

        // Export size cap rejected mid-write
        let mut tiny_cap = GifExportSession::new(UgoiraLimits {
            max_export_bytes: 32,
            ..UgoiraLimits::default()
        })
        .unwrap();
        assert_eq!(
            tiny_cap.add_rgba_frame(16, 16, solid_rgba(16, 16, [255, 128, 64, 255]), 8),
            Err(MediaError::ExportSizeExceeded)
        );

        // Dispose rejects further calls and is idempotent
        let mut disposed = GifExportSession::new(UgoiraLimits::default()).unwrap();
        disposed.dispose();
        disposed.dispose();
        assert_eq!(
            disposed.add_rgba_frame(2, 2, solid_rgba(2, 2, [0, 0, 0, 255]), 8),
            Err(MediaError::Disposed)
        );
        assert_eq!(disposed.finish(), Err(MediaError::Disposed));

        // Invalid buffer size rejected
        let mut bad_buf = GifExportSession::new(UgoiraLimits::default()).unwrap();
        assert_eq!(
            bad_buf.add_rgba_frame(4, 4, vec![0; 10], 8),
            Err(MediaError::InvalidBufferSize)
        );
    }

    #[test]
    fn rejects_invalid_jpeg_inputs_and_flags_webp_for_fallback() {
        assert_eq!(
            encode_jpeg_rgba(0, 10, &[], 90),
            Err(MediaError::InvalidDimensions(
                "JPEG dimensions are invalid".to_owned()
            ))
        );
        assert_eq!(
            encode_jpeg_rgba(4, 4, &[0; 12], 90),
            Err(MediaError::InvalidBufferSize)
        );

        // Minimal VP8X WebP header (2x2) should return UnsupportedEncodedFormat(Webp)
        let mut webp = Vec::new();
        webp.extend_from_slice(b"RIFF");
        webp.extend_from_slice(&22u32.to_le_bytes());
        webp.extend_from_slice(b"WEBP");
        webp.extend_from_slice(b"VP8X");
        webp.extend_from_slice(&10u32.to_le_bytes());
        webp.extend_from_slice(&[0u8; 4]); // flags
        webp.extend_from_slice(&[1, 0, 0]); // width - 1 = 1 -> 2
        webp.extend_from_slice(&[1, 0, 0]); // height - 1 = 1 -> 2
        assert_eq!(
            decode_frame_to_rgba(&webp, &UgoiraLimits::default()),
            Err(MediaError::UnsupportedEncodedFormat(
                UgoiraImageFormat::Webp
            ))
        );
    }
}
