//! Streaming and buffered HTTP `gzip`/`deflate` response decoding backed by
//! `parfait-core`'s pure-Rust `flate2` (zero `tower-http` / `async-compression`).

use std::io::{self, Read, Write};
use std::mem;

use flate2::read::{MultiGzDecoder as ReadGzDecoder, ZlibDecoder as ReadZlibDecoder};
use flate2::write::{MultiGzDecoder as WriteGzDecoder, ZlibDecoder as WriteZlibDecoder};
use http::HeaderMap;

use crate::error::TransportError;

/// Default maximum decompressed bytes emitted by a single [`StreamingDecoder::push`]
/// or [`StreamingDecoder::finish`] call (protects against single-chunk gzip bombs
/// while never capping total length of legitimate streaming downloads/originals).
pub(crate) const DEFAULT_MAX_STREAM_PUSH_BYTES: usize = 8 * 1024 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum ResponseEncoding {
    Identity,
    Gzip,
    Deflate,
}

impl ResponseEncoding {
    pub(crate) fn from_headers(headers: &HeaderMap) -> Self {
        let Some(raw) = headers.get(http::header::CONTENT_ENCODING) else {
            return Self::Identity;
        };
        let Ok(val) = raw.to_str() else {
            return Self::Identity;
        };
        match val.trim().to_ascii_lowercase().as_str() {
            "gzip" | "x-gzip" => Self::Gzip,
            "deflate" => Self::Deflate,
            _ => Self::Identity,
        }
    }

    pub(crate) const fn is_compressed(self) -> bool {
        !matches!(self, Self::Identity)
    }
}

pub(crate) fn decode_buffered(
    encoding: ResponseEncoding,
    raw: &[u8],
    max_decoded_bytes: usize,
) -> Result<Vec<u8>, TransportError> {
    if raw.is_empty() {
        return Ok(Vec::new());
    }
    if !encoding.is_compressed() {
        if raw.len() > max_decoded_bytes {
            return Err(TransportError::Protocol(format!(
                "response body exceeded {max_decoded_bytes} byte limit"
            )));
        }
        return Ok(raw.to_vec());
    }
    let take_limit = (max_decoded_bytes as u64).saturating_add(1);
    let mut out = Vec::new();
    match encoding {
        ResponseEncoding::Identity => Ok(raw.to_vec()),
        ResponseEncoding::Gzip => {
            let mut decoder = ReadGzDecoder::new(raw).take(take_limit);
            decoder
                .read_to_end(&mut out)
                .map_err(|e| TransportError::Protocol(format!("gzip decode failed: {e}")))?;
            if out.len() > max_decoded_bytes {
                return Err(TransportError::Protocol(format!(
                    "decompressed gzip response exceeded {max_decoded_bytes} byte limit"
                )));
            }
            Ok(out)
        }
        ResponseEncoding::Deflate => {
            let mut decoder = ReadZlibDecoder::new(raw).take(take_limit);
            decoder
                .read_to_end(&mut out)
                .map_err(|e| TransportError::Protocol(format!("deflate decode failed: {e}")))?;
            if out.len() > max_decoded_bytes {
                return Err(TransportError::Protocol(format!(
                    "decompressed deflate response exceeded {max_decoded_bytes} byte limit"
                )));
            }
            Ok(out)
        }
    }
}

/// Sink enforcing both a per-`push()` byte ceiling (stopping gzip bombs inside a
/// single HTTP frame) and an optional total decompressed byte ceiling.
pub(crate) struct BoundedWriter {
    buf: Vec<u8>,
    push_written: usize,
    max_push_bytes: usize,
    total_written: usize,
    max_total_bytes: Option<usize>,
}

impl BoundedWriter {
    fn new(max_push_bytes: usize, max_total_bytes: Option<usize>) -> Self {
        Self {
            buf: Vec::new(),
            push_written: 0,
            max_push_bytes,
            total_written: 0,
            max_total_bytes,
        }
    }

    fn reset_push(&mut self) {
        self.push_written = 0;
    }

    fn take_chunk(&mut self) -> Vec<u8> {
        mem::take(&mut self.buf)
    }

    fn into_vec(self) -> Vec<u8> {
        self.buf
    }
}

impl Write for BoundedWriter {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        let next_push = self.push_written.checked_add(data.len()).ok_or_else(|| {
            io::Error::new(io::ErrorKind::InvalidData, "decompressed chunk overflow")
        })?;
        if next_push > self.max_push_bytes {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                format!(
                    "decompressed chunk exceeded {} byte per-push limit",
                    self.max_push_bytes
                ),
            ));
        }
        let next_total = self.total_written.checked_add(data.len()).ok_or_else(|| {
            io::Error::new(io::ErrorKind::InvalidData, "decompressed total overflow")
        })?;
        if let Some(cap) = self.max_total_bytes {
            if next_total > cap {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    format!("decompressed stream exceeded {cap} byte total limit"),
                ));
            }
        }
        self.buf.extend_from_slice(data);
        self.push_written = next_push;
        self.total_written = next_total;
        Ok(data.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

pub(crate) enum StreamingDecoder {
    Identity {
        total_written: usize,
        max_total_bytes: Option<usize>,
    },
    Gzip(WriteGzDecoder<BoundedWriter>),
    Deflate(WriteZlibDecoder<BoundedWriter>),
}

impl StreamingDecoder {
    #[cfg_attr(not(test), allow(dead_code))]
    pub(crate) fn new(encoding: ResponseEncoding) -> Self {
        Self::with_limits(encoding, DEFAULT_MAX_STREAM_PUSH_BYTES, None)
    }

    pub(crate) fn with_limits(
        encoding: ResponseEncoding,
        max_push_bytes: usize,
        max_total_bytes: Option<usize>,
    ) -> Self {
        match encoding {
            ResponseEncoding::Identity => Self::Identity {
                total_written: 0,
                max_total_bytes,
            },
            ResponseEncoding::Gzip => Self::Gzip(WriteGzDecoder::new(BoundedWriter::new(
                max_push_bytes,
                max_total_bytes,
            ))),
            ResponseEncoding::Deflate => Self::Deflate(WriteZlibDecoder::new(BoundedWriter::new(
                max_push_bytes,
                max_total_bytes,
            ))),
        }
    }

    pub(crate) fn push(&mut self, chunk: &[u8]) -> Result<Vec<u8>, TransportError> {
        if chunk.is_empty() {
            return Ok(Vec::new());
        }
        match self {
            Self::Identity {
                total_written,
                max_total_bytes,
            } => {
                let next_total = total_written.saturating_add(chunk.len());
                if let Some(cap) = *max_total_bytes {
                    if next_total > cap {
                        return Err(TransportError::Protocol(format!(
                            "response stream exceeded {cap} byte total limit"
                        )));
                    }
                }
                *total_written = next_total;
                Ok(chunk.to_vec())
            }
            Self::Gzip(dec) => {
                dec.get_mut().reset_push();
                dec.write_all(chunk)
                    .map_err(|e| TransportError::Protocol(format!("gzip stream failed: {e}")))?;
                Ok(dec.get_mut().take_chunk())
            }
            Self::Deflate(dec) => {
                dec.get_mut().reset_push();
                dec.write_all(chunk)
                    .map_err(|e| TransportError::Protocol(format!("deflate stream failed: {e}")))?;
                Ok(dec.get_mut().take_chunk())
            }
        }
    }

    pub(crate) fn finish(self) -> Result<Vec<u8>, TransportError> {
        match self {
            Self::Identity { .. } => Ok(Vec::new()),
            Self::Gzip(mut dec) => {
                dec.get_mut().reset_push();
                dec.finish()
                    .map(BoundedWriter::into_vec)
                    .map_err(|e| TransportError::Protocol(format!("gzip finish failed: {e}")))
            }
            Self::Deflate(mut dec) => {
                dec.get_mut().reset_push();
                dec.finish()
                    .map(BoundedWriter::into_vec)
                    .map_err(|e| TransportError::Protocol(format!("deflate finish failed: {e}")))
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use flate2::write::{GzEncoder, ZlibEncoder};
    use flate2::Compression;

    #[test]
    fn decodes_buffered_and_chunked_gzip() {
        let payload = b"hello parfait-net gzip streaming payload!".repeat(64);
        let mut enc = GzEncoder::new(Vec::new(), Compression::default());
        enc.write_all(&payload).unwrap();
        let compressed = enc.finish().unwrap();

        assert_eq!(
            decode_buffered(ResponseEncoding::Gzip, &compressed, payload.len()).unwrap(),
            payload
        );

        let mut stream_dec = StreamingDecoder::new(ResponseEncoding::Gzip);
        let mut assembled = Vec::new();
        for piece in compressed.chunks(7) {
            assembled.extend_from_slice(&stream_dec.push(piece).unwrap());
        }
        assembled.extend_from_slice(&stream_dec.finish().unwrap());
        assert_eq!(assembled, payload);

        // Multi-member concatenated gzip must decode all members completely.
        let mut multi = compressed.clone();
        multi.extend_from_slice(&compressed);
        let mut expected_multi = payload.clone();
        expected_multi.extend_from_slice(&payload);
        assert_eq!(
            decode_buffered(ResponseEncoding::Gzip, &multi, expected_multi.len()).unwrap(),
            expected_multi
        );
        let mut multi_stream = StreamingDecoder::new(ResponseEncoding::Gzip);
        let mut multi_out = Vec::new();
        for piece in multi.chunks(11) {
            multi_out.extend_from_slice(&multi_stream.push(piece).unwrap());
        }
        multi_out.extend_from_slice(&multi_stream.finish().unwrap());
        assert_eq!(multi_out, expected_multi);
    }

    #[test]
    fn rejects_buffered_gzip_and_deflate_bombs_at_cap() {
        let bomb_plain = vec![b'A'; 128 * 1024];

        let mut gz_enc = GzEncoder::new(Vec::new(), Compression::best());
        gz_enc.write_all(&bomb_plain).unwrap();
        let gz_bomb = gz_enc.finish().unwrap();
        assert!(gz_bomb.len() < 2048);

        let err = decode_buffered(ResponseEncoding::Gzip, &gz_bomb, 4096).unwrap_err();
        assert!(matches!(err, TransportError::Protocol(msg) if msg.contains("exceeded")));

        let mut zlib_enc = ZlibEncoder::new(Vec::new(), Compression::best());
        zlib_enc.write_all(&bomb_plain).unwrap();
        let zlib_bomb = zlib_enc.finish().unwrap();
        assert!(zlib_bomb.len() < 2048);

        let err = decode_buffered(ResponseEncoding::Deflate, &zlib_bomb, 4096).unwrap_err();
        assert!(matches!(err, TransportError::Protocol(msg) if msg.contains("exceeded")));
    }

    #[test]
    fn streaming_decoder_enforces_per_push_and_optional_total_caps() {
        // 1. Single-chunk gzip bomb exceeds per-push cap even with total_limit = None.
        let bomb_plain = vec![0u8; 64 * 1024];
        let mut enc = GzEncoder::new(Vec::new(), Compression::best());
        enc.write_all(&bomb_plain).unwrap();
        let gz_bomb = enc.finish().unwrap();

        let mut push_capped = StreamingDecoder::with_limits(ResponseEncoding::Gzip, 4096, None);
        let err = push_capped.push(&gz_bomb).unwrap_err();
        assert!(matches!(err, TransportError::Protocol(msg) if msg.contains("per-push limit")));

        // 2. Multi-chunk stream larger than per-push cap succeeds when total_limit = None
        //    (e.g., streaming /img-original/ downloads > 16 MiB) as long as each push fits.
        let mut member = GzEncoder::new(Vec::new(), Compression::default());
        member.write_all(&[b'x'; 2048]).unwrap();
        let member_bytes = member.finish().unwrap();

        let mut unlimited_total = StreamingDecoder::with_limits(ResponseEncoding::Gzip, 4096, None);
        let mut out_len = 0usize;
        for _ in 0..5 {
            out_len += unlimited_total.push(&member_bytes).unwrap().len();
        }
        out_len += unlimited_total.finish().unwrap().len();
        assert_eq!(out_len, 5 * 2048);

        // 3. Same multi-chunk stream fails when optional total_limit is exceeded.
        let mut total_capped =
            StreamingDecoder::with_limits(ResponseEncoding::Gzip, 4096, Some(5000));
        let mut total_err = None;
        for _ in 0..5 {
            if let Err(err) = total_capped.push(&member_bytes) {
                total_err = Some(err);
                break;
            }
        }
        assert!(matches!(
            total_err,
            Some(TransportError::Protocol(msg)) if msg.contains("total limit")
        ));
    }
}
