//! Streaming and buffered HTTP `gzip`/`deflate` response decoding backed by
//! `parfait-core`'s pure-Rust `flate2` (zero `tower-http` / `async-compression`).

use std::io::{Read, Write};
use std::mem;

use flate2::read::{MultiGzDecoder as ReadGzDecoder, ZlibDecoder as ReadZlibDecoder};
use flate2::write::{MultiGzDecoder as WriteGzDecoder, ZlibDecoder as WriteZlibDecoder};
use http::HeaderMap;

use crate::error::TransportError;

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
) -> Result<Vec<u8>, TransportError> {
    if raw.is_empty() || !encoding.is_compressed() {
        return Ok(raw.to_vec());
    }
    let mut out = Vec::new();
    match encoding {
        ResponseEncoding::Identity => Ok(raw.to_vec()),
        ResponseEncoding::Gzip => {
            let mut decoder = ReadGzDecoder::new(raw);
            decoder
                .read_to_end(&mut out)
                .map_err(|e| TransportError::Protocol(format!("gzip decode failed: {e}")))?;
            Ok(out)
        }
        ResponseEncoding::Deflate => {
            let mut decoder = ReadZlibDecoder::new(raw);
            decoder
                .read_to_end(&mut out)
                .map_err(|e| TransportError::Protocol(format!("deflate decode failed: {e}")))?;
            Ok(out)
        }
    }
}

pub(crate) enum StreamingDecoder {
    Identity,
    Gzip(WriteGzDecoder<Vec<u8>>),
    Deflate(WriteZlibDecoder<Vec<u8>>),
}

impl StreamingDecoder {
    pub(crate) fn new(encoding: ResponseEncoding) -> Self {
        match encoding {
            ResponseEncoding::Identity => Self::Identity,
            ResponseEncoding::Gzip => Self::Gzip(WriteGzDecoder::new(Vec::new())),
            ResponseEncoding::Deflate => Self::Deflate(WriteZlibDecoder::new(Vec::new())),
        }
    }

    pub(crate) fn push(&mut self, chunk: &[u8]) -> Result<Vec<u8>, TransportError> {
        if chunk.is_empty() {
            return Ok(Vec::new());
        }
        match self {
            Self::Identity => Ok(chunk.to_vec()),
            Self::Gzip(dec) => {
                dec.write_all(chunk)
                    .map_err(|e| TransportError::Protocol(format!("gzip stream failed: {e}")))?;
                Ok(mem::take(dec.get_mut()))
            }
            Self::Deflate(dec) => {
                dec.write_all(chunk)
                    .map_err(|e| TransportError::Protocol(format!("deflate stream failed: {e}")))?;
                Ok(mem::take(dec.get_mut()))
            }
        }
    }

    pub(crate) fn finish(self) -> Result<Vec<u8>, TransportError> {
        match self {
            Self::Identity => Ok(Vec::new()),
            Self::Gzip(dec) => dec
                .finish()
                .map_err(|e| TransportError::Protocol(format!("gzip finish failed: {e}"))),
            Self::Deflate(dec) => dec
                .finish()
                .map_err(|e| TransportError::Protocol(format!("deflate finish failed: {e}"))),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use flate2::write::GzEncoder;
    use flate2::Compression;

    #[test]
    fn decodes_buffered_and_chunked_gzip() {
        let payload = b"hello parfait-net gzip streaming payload!".repeat(64);
        let mut enc = GzEncoder::new(Vec::new(), Compression::default());
        enc.write_all(&payload).unwrap();
        let compressed = enc.finish().unwrap();

        assert_eq!(
            decode_buffered(ResponseEncoding::Gzip, &compressed).unwrap(),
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
            decode_buffered(ResponseEncoding::Gzip, &multi).unwrap(),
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
}
