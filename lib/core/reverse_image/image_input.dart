import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../image/image_header_bytes.dart';

/// The two supported entry points intentionally share one prepared-file
/// contract before a provider can see any image data.
enum ReverseImageInputSource { picker, androidSend }

enum ReverseImageFormat { png, jpeg, gif, webp }

/// Conservative limits for an untrusted image. Header parsing is bounded and
/// never decodes the complete image on the UI isolate.
///
/// These bound what is accepted at all; anything above the upload size is
/// scaled down before it leaves the device (`ReverseImageDownscale`).
abstract final class ReverseImageInputLimits {
  static const maxEncodedBytes = 32 * 1024 * 1024;
  static const maxHeaderBytes = 64 * 1024;

  /// JPEG segments walked looking for the frame header; real files reach
  /// it within a few dozen.
  static const maxJpegSegments = 512;
  static const maxDimension = 12288;
  static const maxDecodedPixels = 64 * 1024 * 1024;
}

/// Metadata received from the Android picker or ACTION_SEND bridge. The
/// content URI is opaque and is copied only by the platform adapter.
@immutable
class ReverseImageInputReference {
  const ReverseImageInputReference({
    required this.contentUri,
    required this.mimeType,
    required this.sizeBytes,
    required this.hasReadUriPermission,
    required this.source,
  });

  final String contentUri;
  final String mimeType;
  final int sizeBytes;
  final bool hasReadUriPermission;
  final ReverseImageInputSource source;
}

enum ReverseImageInputFailureCode {
  invalidReference,
  missingReadPermission,
  invalidMimeType,
  empty,
  oversized,
  unreadable,
  unsupportedFormat,
  malformedFormat,
  mimeMismatch,
  dimensionsTooLarge,
  pixelBudgetExceeded,
  closed,
  cleanupFailed,
}

/// Input errors deliberately contain no path, URI, image bytes or provider
/// response. They are safe to surface in a snackbar and bounded diagnostics.
class ReverseImageInputException implements Exception {
  const ReverseImageInputException(this.code, this.message);

  final ReverseImageInputFailureCode code;
  final String message;

  @override
  String toString() => 'ReverseImageInputException($code, $message)';
}

@immutable
class ReverseImageInputInfo {
  const ReverseImageInputInfo({
    required this.path,
    required this.source,
    required this.mimeType,
    required this.sizeBytes,
    required this.format,
    required this.width,
    required this.height,
  });

  final String path;
  final ReverseImageInputSource source;
  final String mimeType;
  final int sizeBytes;
  final ReverseImageFormat format;
  final int width;
  final int height;
}

/// One temporary file owned by one reverse-image flow. The delete callback is
/// injected so the Android adapter can enforce its private cache boundary and
/// tests can assert exactly-once cleanup.
class OwnedReverseImageInput {
  OwnedReverseImageInput._(this.info, this._delete);

  final ReverseImageInputInfo info;
  final Future<void> Function(String path) _delete;
  bool _disposed = false;

  static Future<OwnedReverseImageInput> open({
    required String path,
    required ReverseImageInputSource source,
    required String mimeType,
    required Future<void> Function(String path) delete,
  }) async {
    try {
      final info = await ReverseImageInputValidator.validateFile(
        path: path,
        source: source,
        mimeType: mimeType,
      );
      return OwnedReverseImageInput._(info, delete);
    } on ReverseImageInputException {
      try {
        await delete(path);
      } on Object {
        throw const ReverseImageInputException(
          ReverseImageInputFailureCode.cleanupFailed,
          'temporary image cleanup failed',
        );
      }
      rethrow;
    }
  }

  /// Opens a streaming read only while this owned input is alive.
  Stream<List<int>> openRead() {
    if (_disposed) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.closed,
        'temporary image is closed',
      );
    }
    return File(info.path).openRead();
  }

  /// Exactly-once cleanup. A cleanup error remains visible to the caller; it
  /// is never converted into a successful search result.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    try {
      await _delete(info.path);
    } on Object {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.cleanupFailed,
        'temporary image cleanup failed',
      );
    }
  }
}

abstract final class ReverseImageInputValidator {
  static final _windowsDrivePath = RegExp(r'^[A-Za-z]:[\\/]');

  static void validateReference(
    ReverseImageInputReference reference, {
    bool allowLocalPickerPath = false,
  }) {
    final raw = allowLocalPickerPath
        ? reference.contentUri.trim()
        : reference.contentUri;
    final uri = Uri.tryParse(raw);
    final isAndroidContentUri =
        uri != null &&
        uri.scheme == 'content' &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty &&
        !uri.hasPort &&
        (allowLocalPickerPath ? uri.fragment.isEmpty : !uri.hasFragment);
    final isLocalPickerPath =
        allowLocalPickerPath &&
        reference.source == ReverseImageInputSource.picker &&
        raw.isNotEmpty &&
        (_windowsDrivePath.hasMatch(raw) ||
            uri == null ||
            uri.scheme.isEmpty ||
            uri.scheme == 'file');
    if (!isAndroidContentUri && !isLocalPickerPath) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.invalidReference,
        'selected image reference is invalid',
      );
    }
    if (!reference.hasReadUriPermission) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.missingReadPermission,
        'selected image permission is no longer available',
      );
    }
    final mime = reference.mimeType.trim().toLowerCase();
    if (!isSupportedMime(mime)) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.invalidMimeType,
        'image MIME type is not supported',
      );
    }
    if (reference.sizeBytes <= 0) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.empty,
        'selected image is empty',
      );
    }
    if (reference.sizeBytes > ReverseImageInputLimits.maxEncodedBytes) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.oversized,
        'selected image exceeds the size limit',
      );
    }
  }

  static Future<ReverseImageInputInfo> validateFile({
    required String path,
    required ReverseImageInputSource source,
    required String mimeType,
  }) async {
    final normalizedMime = mimeType.trim().toLowerCase();
    if (!isSupportedMime(normalizedMime)) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.invalidMimeType,
        'image MIME type is not supported',
      );
    }

    final file = File(path);
    FileStat stat;
    try {
      stat = await file.stat();
    } on FileSystemException {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.unreadable,
        'selected image is not readable',
      );
    }
    if (stat.type != FileSystemEntityType.file) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.unreadable,
        'selected image is not a regular file',
      );
    }
    if (stat.size <= 0) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.empty,
        'selected image is empty',
      );
    }
    if (stat.size > ReverseImageInputLimits.maxEncodedBytes) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.oversized,
        'selected image exceeds the size limit',
      );
    }

    final header = await _readHeader(file);
    final parsed = _ImageHeaderParser.isJpeg(header)
        ? await _readJpegHeader(file)
        : _ImageHeaderParser.parse(header);
    if (!_mimeMatches(normalizedMime, parsed.format)) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.mimeMismatch,
        'declared image MIME does not match its bytes',
      );
    }
    if (parsed.width > ReverseImageInputLimits.maxDimension ||
        parsed.height > ReverseImageInputLimits.maxDimension) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.dimensionsTooLarge,
        'image dimensions exceed the limit',
      );
    }
    final pixels = parsed.width * parsed.height;
    if (pixels > ReverseImageInputLimits.maxDecodedPixels) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.pixelBudgetExceeded,
        'image pixel budget is too large',
      );
    }
    return ReverseImageInputInfo(
      path: path,
      source: source,
      mimeType: normalizedMime,
      sizeBytes: stat.size,
      format: parsed.format,
      width: parsed.width,
      height: parsed.height,
    );
  }

  static bool isSupportedMime(String mime) => const {
    'image/png',
    'image/jpeg',
    'image/gif',
    'image/webp',
  }.contains(mime);

  static bool _mimeMatches(String mime, ReverseImageFormat format) =>
      switch (format) {
        ReverseImageFormat.png => mime == 'image/png',
        ReverseImageFormat.jpeg => mime == 'image/jpeg',
        ReverseImageFormat.gif => mime == 'image/gif',
        ReverseImageFormat.webp => mime == 'image/webp',
      };

  static Future<Uint8List> _readHeader(File file) async {
    final builder = BytesBuilder(copy: false);
    try {
      await for (final chunk in file.openRead(
        0,
        ReverseImageInputLimits.maxHeaderBytes,
      )) {
        builder.add(chunk);
        if (builder.length >= ReverseImageInputLimits.maxHeaderBytes) break;
      }
    } on FileSystemException {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.unreadable,
        'selected image could not be read',
      );
    }
    return builder.takeBytes();
  }

  /// The JPEG frame header, found by walking the file's segments: each
  /// marker and length is read and the body skipped, so EXIF, XMP or ICC
  /// data of any size cannot push the frame out of reach.
  static Future<_ImageHeader> _readJpegHeader(File file) async {
    RandomAccessFile? input;
    try {
      input = await file.open();
      var offset = 2;
      for (var i = 0; i < ReverseImageInputLimits.maxJpegSegments; i++) {
        await input.setPosition(offset);
        final segment = await input.read(_ImageHeaderParser.jpegSegmentHead);
        final (next, header) = _ImageHeaderParser.jpegSegment(segment, offset);
        if (header != null) return header;
        if (next == null) break;
        offset = next;
      }
    } on FileSystemException {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.unreadable,
        'selected image could not be read',
      );
    } finally {
      await input?.close();
    }
    throw const ReverseImageInputException(
      ReverseImageInputFailureCode.malformedFormat,
      'JPEG dimensions are missing',
    );
  }
}

class _ImageHeader {
  const _ImageHeader(this.format, this.width, this.height);

  final ReverseImageFormat format;
  final int width;
  final int height;
}

abstract final class _ImageHeaderParser {
  static _ImageHeader parse(Uint8List bytes) {
    if (bytesHavePrefix(bytes, kPngMagic)) {
      return _parsePng(bytes);
    }
    if (bytesMatchAsciiAt(bytes, 0, 'GIF87a') ||
        bytesMatchAsciiAt(bytes, 0, 'GIF89a')) {
      return _parseGif(bytes);
    }
    if (bytesMatchAsciiAt(bytes, 0, 'RIFF') &&
        bytesMatchAsciiAt(bytes, 8, 'WEBP')) {
      return _parseWebp(bytes);
    }
    throw const ReverseImageInputException(
      ReverseImageInputFailureCode.unsupportedFormat,
      'image format is not supported',
    );
  }

  static _ImageHeader _parsePng(Uint8List bytes) {
    if (bytes.length < 24 ||
        readUint32Be(bytes, 8) != 13 ||
        !bytesMatchAsciiAt(bytes, 12, 'IHDR')) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.malformedFormat,
        'PNG header is malformed',
      );
    }
    final width = readUint32Be(bytes, 16);
    final height = readUint32Be(bytes, 20);
    if (width <= 0 || height <= 0) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.malformedFormat,
        'PNG dimensions are invalid',
      );
    }
    return _ImageHeader(ReverseImageFormat.png, width, height);
  }

  static _ImageHeader _parseGif(Uint8List bytes) {
    if (bytes.length < 10) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.malformedFormat,
        'GIF header is malformed',
      );
    }
    final width = readUint16Le(bytes, 6);
    final height = readUint16Le(bytes, 8);
    if (width <= 0 || height <= 0) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.malformedFormat,
        'GIF dimensions are invalid',
      );
    }
    return _ImageHeader(ReverseImageFormat.gif, width, height);
  }

  static bool isJpeg(Uint8List bytes) =>
      bytesHavePrefix(bytes, const [0xff, 0xd8]);

  /// Bytes read at each JPEG segment: marker, length and, for a frame
  /// header, precision, height and width.
  static const jpegSegmentHead = 9;

  /// One step of the JPEG walk over [head], the [jpegSegmentHead] bytes at
  /// [offset]: the frame's size once found, else the next segment's
  /// offset, or neither when the walk ends without one.
  static (int?, _ImageHeader?) jpegSegment(Uint8List head, int offset) {
    if (head.length < 2) return (null, null);
    if (head[0] != 0xff) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.malformedFormat,
        'JPEG marker is malformed',
      );
    }
    final marker = head[1];
    // A fill byte, then markers without a length.
    if (marker == 0xff) return (offset + 1, null);
    if (marker == 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
      return (offset + 2, null);
    }
    if (marker == 0xd9 || marker == 0xda || head.length < 4) {
      return (null, null);
    }
    final length = readUint16Be(head, 2);
    if (length < 2) return (null, null);
    if (!isJpegStartOfFrameMarker(marker)) return (offset + 2 + length, null);
    if (length < 7 || head.length < jpegSegmentHead) return (null, null);
    final height = readUint16Be(head, 5);
    final width = readUint16Be(head, 7);
    if (width <= 0 || height <= 0) return (null, null);
    return (null, _ImageHeader(ReverseImageFormat.jpeg, width, height));
  }

  static _ImageHeader _parseWebp(Uint8List bytes) {
    if (bytes.length < 30) {
      throw const ReverseImageInputException(
        ReverseImageInputFailureCode.malformedFormat,
        'WebP header is malformed',
      );
    }
    if (bytesMatchAsciiAt(bytes, 12, 'VP8X')) {
      final width = 1 + readUint24Le(bytes, 24);
      final height = 1 + readUint24Le(bytes, 27);
      return _ImageHeader(ReverseImageFormat.webp, width, height);
    }
    if (bytesMatchAsciiAt(bytes, 12, 'VP8 ')) {
      if (bytes.length < 34 ||
          bytes[26] != 0x9d ||
          bytes[27] != 0x01 ||
          bytes[28] != 0x2a) {
        throw const ReverseImageInputException(
          ReverseImageInputFailureCode.malformedFormat,
          'lossy WebP header is malformed',
        );
      }
      final width = readUint16Le(bytes, 30) & 0x3fff;
      final height = readUint16Le(bytes, 32) & 0x3fff;
      if (width <= 0 || height <= 0) {
        throw const ReverseImageInputException(
          ReverseImageInputFailureCode.malformedFormat,
          'WebP dimensions are invalid',
        );
      }
      return _ImageHeader(ReverseImageFormat.webp, width, height);
    }
    if (bytesMatchAsciiAt(bytes, 12, 'VP8L')) {
      if (bytes.length < 25 || bytes[20] != 0x2f) {
        throw const ReverseImageInputException(
          ReverseImageInputFailureCode.malformedFormat,
          'lossless WebP header is malformed',
        );
      }
      final width = 1 + ((bytes[21] | (bytes[22] << 8)) & 0x3fff);
      final height =
          1 +
          (((bytes[22] >> 6) | (bytes[23] << 2) | (bytes[24] << 10)) & 0x3fff);
      return _ImageHeader(ReverseImageFormat.webp, width, height);
    }
    throw const ReverseImageInputException(
      ReverseImageInputFailureCode.unsupportedFormat,
      'WebP variant is not supported',
    );
  }
}
