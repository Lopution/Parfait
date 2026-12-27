//! Bounded, incremental frame-at-a-time GIF encoder for Ugoira exports.
//!
//! Retains only the bounded GIF output stream and the single frame currently
//! being quantized — never the full decoded frame sequence.

use std::fmt;
use std::io::{self, Write};

use gif::{DisposalMethod, Encoder as GifEncoder, Frame as GifFrame, Repeat};

use crate::ugoira::{UgoiraArchiveHandle, UgoiraLimits};

use super::decode::decode_frame_into_rgba;
use super::MediaError;

const QUANTIZE_SPEED: i32 = 10;

/// Structural IO error payload signaling that the GIF stream hit `max_export_bytes`.
#[derive(Debug)]
struct ExportLimitExceeded;

impl fmt::Display for ExportLimitExceeded {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("GIF output exceeds limit")
    }
}

impl std::error::Error for ExportLimitExceeded {}

/// Writer capping accumulated GIF bytes strictly at `max_bytes` so oversized
/// exports abort mid-frame without unbounded heap growth.
struct BoundedVecWriter {
    buf: Vec<u8>,
    max_bytes: usize,
}

impl BoundedVecWriter {
    fn new(max_bytes: usize) -> Self {
        Self {
            buf: Vec::new(),
            max_bytes,
        }
    }

    fn into_inner(self) -> Vec<u8> {
        self.buf
    }
}

impl Write for BoundedVecWriter {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        if self.buf.len().saturating_add(data.len()) > self.max_bytes {
            return Err(io::Error::other(ExportLimitExceeded));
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
    scratch_rgba: Vec<u8>,
    scratch_decode: Vec<u8>,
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
            scratch_rgba: Vec::new(),
            scratch_decode: Vec::new(),
        })
    }

    pub fn is_disposed(&self) -> bool {
        self.disposed
    }

    pub fn frame_count(&self) -> usize {
        self.frame_count
    }

    /// Reads frame `index` directly from `archive`, validates/decodes it, and
    /// writes the quantized GIF frame without bouncing frame bytes across FFI
    /// or cloning stored in-memory archive entries.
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
        archive.with_frame_bytes(index, |encoded| self.add_encoded_frame(encoded, delay_cs))
    }

    /// Validates, decodes a JPEG/PNG frame into reusable scratch buffers,
    /// quantizes it, and appends it.
    pub fn add_encoded_frame(&mut self, bytes: &[u8], delay_cs: u16) -> Result<(), MediaError> {
        self.ensure_writable()?;
        if self.frame_count >= self.limits.max_frame_count {
            return Err(MediaError::FrameCountExceeded);
        }
        let mut scratch_rgba = std::mem::take(&mut self.scratch_rgba);
        let mut scratch_decode = std::mem::take(&mut self.scratch_decode);
        let res =
            decode_frame_into_rgba(bytes, &self.limits, &mut scratch_rgba, &mut scratch_decode)
                .and_then(|(w, h)| self.add_rgba_slice(w, h, &mut scratch_rgba, delay_cs));
        if !self.disposed {
            self.scratch_rgba = scratch_rgba;
            self.scratch_decode = scratch_decode;
        }
        res
    }

    /// Quantizes and appends one tightly-packed RGBA8 frame.
    pub fn add_rgba_frame(
        &mut self,
        width: u32,
        height: u32,
        mut rgba: Vec<u8>,
        delay_cs: u16,
    ) -> Result<(), MediaError> {
        self.add_rgba_slice(width, height, &mut rgba, delay_cs)
    }

    fn add_rgba_slice(
        &mut self,
        width: u32,
        height: u32,
        rgba: &mut [u8],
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
            let mut enc = match GifEncoder::new(writer, w_u16, h_u16, &[]) {
                Ok(enc) => enc,
                Err(err) => {
                    self.dispose();
                    return Err(map_gif_encode_error(err));
                }
            };
            if let Err(err) = enc.set_repeat(Repeat::Infinite) {
                self.dispose();
                return Err(map_gif_encode_error(err));
            }
            self.encoder = Some(enc);
        }

        let mut frame = GifFrame::from_rgba_speed(w_u16, h_u16, rgba, QUANTIZE_SPEED);
        frame.delay = delay_cs.max(1);
        frame.dispose = DisposalMethod::Background;

        let enc = self.encoder.as_mut().expect("encoder initialized above");
        if let Err(err) = enc.write_frame(&frame) {
            self.dispose();
            return Err(map_gif_encode_error(err));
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
        self.scratch_rgba = Vec::new();
        self.scratch_decode = Vec::new();
        let enc = self.encoder.take().ok_or(MediaError::EmptyGif)?;
        let writer = enc.into_inner().map_err(map_gif_encode_error)?;
        let bytes = writer.into_inner();
        if bytes.len() > self.max_export_bytes {
            return Err(MediaError::ExportSizeExceeded);
        }
        Ok(bytes)
    }

    /// Idempotently drops any buffered output and rejects further operations.
    pub fn dispose(&mut self) {
        self.disposed = true;
        self.encoder.take();
        self.scratch_rgba = Vec::new();
        self.scratch_decode = Vec::new();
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

fn map_gif_encode_error(err: gif::EncodingError) -> MediaError {
    if let gif::EncodingError::Io(ref io_err) = err {
        if io_err
            .get_ref()
            .and_then(|inner| inner.downcast_ref::<ExportLimitExceeded>())
            .is_some()
        {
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
        assert_eq!(f0.dispose, DisposalMethod::Background);
        let f1 = dec.read_next_frame().unwrap().expect("frame 1");
        assert_eq!(f1.delay, 12);
        assert_eq!(f1.dispose, DisposalMethod::Background);
        assert!(dec.read_next_frame().unwrap().is_none());
    }

    #[test]
    fn sets_background_disposal_on_opaque_frame_to_prevent_transparent_ghosting() {
        let mut session = GifExportSession::new(UgoiraLimits::default()).unwrap();
        // Frame 0: completely opaque red.
        let frame0 = solid_rgba(4, 4, [255, 0, 0, 255]);
        // Frame 1: left half opaque blue, right half fully transparent.
        let mut frame1 = Vec::with_capacity(4 * 4 * 4);
        for _y in 0..4 {
            for x in 0..4 {
                if x < 2 {
                    frame1.extend_from_slice(&[0, 0, 255, 255]);
                } else {
                    frame1.extend_from_slice(&[0, 0, 0, 0]);
                }
            }
        }
        session.add_rgba_frame(4, 4, frame0, 8).unwrap();
        session.add_rgba_frame(4, 4, frame1, 10).unwrap();
        let gif_bytes = session.finish().unwrap();

        let mut dec = gif::DecodeOptions::new()
            .read_info(Cursor::new(&gif_bytes))
            .unwrap();
        let global_palette = dec.global_palette().map(|p| p.to_vec());

        // Composite helper honoring GIF disposal methods and transparency index.
        let mut canvas = vec![[0u8; 4]; 16];
        let composite_frame = |canvas: &mut [[u8; 4]], frame: &gif::Frame<'_>| {
            let palette = frame
                .palette
                .as_deref()
                .or(global_palette.as_deref())
                .expect("palette present");
            for (idx, &color_idx) in frame.buffer.iter().enumerate() {
                if frame.transparent == Some(color_idx) {
                    continue;
                }
                let p = usize::from(color_idx) * 3;
                canvas[idx] = [palette[p], palette[p + 1], palette[p + 2], 255];
            }
        };

        let f0 = dec.read_next_frame().unwrap().expect("frame 0").clone();
        assert_eq!(f0.transparent, None);
        assert_eq!(f0.dispose, DisposalMethod::Background);
        composite_frame(&mut canvas, &f0);
        assert!(canvas.iter().all(|&px| px == [255, 0, 0, 255]));
        if f0.dispose == DisposalMethod::Background {
            canvas.fill([0, 0, 0, 0]);
        }

        let f1 = dec.read_next_frame().unwrap().expect("frame 1").clone();
        assert!(f1.transparent.is_some());
        assert_eq!(f1.dispose, DisposalMethod::Background);
        composite_frame(&mut canvas, &f1);
        for y in 0..4usize {
            for x in 0..4usize {
                let px = canvas[y * 4 + x];
                if x < 2 {
                    assert_eq!(px, [0, 0, 255, 255], "opaque pixel ({x}, {y})");
                } else {
                    assert_eq!(px, [0, 0, 0, 0], "transparent pixel ({x}, {y}) ghosted");
                }
            }
        }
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
        let frame = dec.read_next_frame().unwrap().expect("alpha frame");
        assert_eq!(frame.dispose, DisposalMethod::Background);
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

        // Export size cap rejected mid-write on frame 1 and poisons session
        let mut tiny_cap = GifExportSession::new(UgoiraLimits {
            max_export_bytes: 32,
            ..UgoiraLimits::default()
        })
        .unwrap();
        assert_eq!(
            tiny_cap.add_rgba_frame(16, 16, solid_rgba(16, 16, [255, 128, 64, 255]), 8),
            Err(MediaError::ExportSizeExceeded)
        );
        assert!(tiny_cap.is_disposed());
        assert_eq!(tiny_cap.finish(), Err(MediaError::Disposed));

        // Mid-stream ExportSizeExceeded on frame 2 poisons session so neither
        // subsequent add_rgba_frame nor finish succeeds or returns EmptyGif.
        let mut probe = GifExportSession::new(UgoiraLimits::default()).unwrap();
        probe
            .add_rgba_frame(16, 16, solid_rgba(16, 16, [255, 0, 0, 255]), 8)
            .unwrap();
        let one_frame_len = probe.finish().unwrap().len();
        let mut mid_stream = GifExportSession::new(UgoiraLimits {
            max_export_bytes: one_frame_len as u64,
            ..UgoiraLimits::default()
        })
        .unwrap();
        mid_stream
            .add_rgba_frame(16, 16, solid_rgba(16, 16, [255, 0, 0, 255]), 8)
            .unwrap();
        assert_eq!(
            mid_stream.add_rgba_frame(16, 16, solid_rgba(16, 16, [0, 255, 0, 255]), 8),
            Err(MediaError::ExportSizeExceeded)
        );
        assert!(mid_stream.is_disposed());
        assert_eq!(
            mid_stream.add_rgba_frame(16, 16, solid_rgba(16, 16, [0, 0, 255, 255]), 8),
            Err(MediaError::Disposed)
        );
        assert_eq!(mid_stream.finish(), Err(MediaError::Disposed));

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

    #[test]
    fn decodes_adobe_app14_rgb_jpeg() {
        let base_jpg =
            encode_jpeg_rgba(16, 16, &solid_rgba(16, 16, [180, 90, 45, 255]), 95).unwrap();
        // Splice an Adobe APP14 marker (transform=0 -> 3-component RGB in zune-jpeg)
        // right after SOI (0xFF 0xD8).
        let app14: [u8; 16] = [
            0xFF, 0xEE, 0x00, 0x0E, b'A', b'd', b'o', b'b', b'e', 0x00, 0x00, 0x64, 0x00, 0x00,
            0x00, 0x00,
        ];
        let mut rgb_jpg = Vec::with_capacity(base_jpg.len() + app14.len());
        rgb_jpg.extend_from_slice(&base_jpg[..2]);
        rgb_jpg.extend_from_slice(&app14);
        rgb_jpg.extend_from_slice(&base_jpg[2..]);

        let decoded = decode_frame_to_rgba(&rgb_jpg, &UgoiraLimits::default()).unwrap();
        assert_eq!((decoded.width, decoded.height), (16, 16));
        assert_eq!(decoded.rgba.len(), 16 * 16 * 4);
        assert_eq!(decoded.rgba[3], 255);
    }
}
