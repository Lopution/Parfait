import 'dart:io';
import 'dart:typed_data';

/// The PNG signature and an RGBA IHDR chunk of [width]×[height] with a zero
/// CRC: enough for the readers that sniff a format and its size.
Uint8List pngHeader(int width, int height) => Uint8List.fromList([
  ...const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
  ..._be32(13),
  ...'IHDR'.codeUnits,
  ..._be32(width),
  ..._be32(height),
  ...const [8, 6, 0, 0, 0, 0, 0, 0, 0],
]);

/// A valid, decodable solid-color RGB PNG of [width]×[height].
Uint8List solidPng(int width, int height, {int r = 0, int g = 0, int b = 0}) {
  final stride = 1 + width * 3;
  final raw = Uint8List(height * stride);
  for (var x = 0; x < width; x++) {
    raw[1 + x * 3] = r;
    raw[2 + x * 3] = g;
    raw[3 + x * 3] = b;
  }
  // PNG Up filter (2) with zero deltas repeats row 0 across rows 1..height-1.
  for (var y = 1; y < height; y++) {
    raw[y * stride] = 2;
  }
  final ihdr = <int>[..._be32(width), ..._be32(height), 8, 2, 0, 0, 0];
  return Uint8List.fromList([
    ...const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
    ..._pngChunk('IHDR', ihdr),
    ..._pngChunk('IDAT', zlib.encode(raw)),
    ..._pngChunk('IEND', const []),
  ]);
}

/// A RIFF/WEBP (VP8 lossy) header the input validator accepts: it reads the
/// 9d 01 2a start code at offset 26 and LE16 dimensions at 30 and 32.
Uint8List webpHeader(int width, int height) => Uint8List.fromList([
  ...'RIFF'.codeUnits,
  ...const [14, 0, 0, 0],
  ...'WEBPVP8 '.codeUnits,
  ...const [14, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x9d, 0x01, 0x2a, 0],
  ...[width & 0xff, (width >> 8) & 0xff],
  ...[height & 0xff, (height >> 8) & 0xff],
]);

List<int> _pngChunk(String type, List<int> data) {
  final typeBytes = type.codeUnits;
  return [
    ..._be32(data.length),
    ...typeBytes,
    ...data,
    ..._be32(_crc32(typeBytes, data)),
  ];
}

int _crc32(List<int> type, List<int> data) {
  var crc = 0xffffffff;
  void feed(List<int> bytes) {
    for (final byte in bytes) {
      crc ^= byte;
      for (var bit = 0; bit < 8; bit++) {
        crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xedb88320 : crc >>> 1;
      }
    }
  }

  feed(type);
  feed(data);
  return crc ^ 0xffffffff;
}

List<int> _be32(int value) =>
    (ByteData(4)..setUint32(0, value)).buffer.asUint8List();
