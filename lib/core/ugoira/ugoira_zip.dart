import 'dart:io';
import 'dart:typed_data';

import 'package:parfait_native/parfait_native.dart' as native;

import '../network/rhttp_gate.dart';
import 'ugoira_limits.dart';
import 'ugoira_metadata.dart';

/// Strict ZIP/index failure. It is intentionally separate from image decode
/// failures so the UI can report archive corruption and unsupported frames
/// distinctly.
class UgoiraArchiveException implements Exception {
  const UgoiraArchiveException(this.message);

  final String message;

  @override
  String toString() => 'UgoiraArchiveException: $message';
}

/// A central-directory entry whose local header and data range were checked.
class UgoiraZipEntry {
  const UgoiraZipEntry({
    required this.name,
    required this.compressionMethod,
    required this.flags,
    required this.crc32,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.localHeaderOffset,
    required this.dataOffset,
  });

  factory UgoiraZipEntry._fromNative(native.UgoiraZipEntryDto dto) =>
      UgoiraZipEntry(
        name: dto.name,
        compressionMethod: dto.compressionMethod,
        flags: dto.flags,
        crc32: dto.crc32,
        compressedSize: dto.compressedSize.toInt(),
        uncompressedSize: dto.uncompressedSize.toInt(),
        localHeaderOffset: dto.localHeaderOffset.toInt(),
        dataOffset: dto.dataOffset.toInt(),
      );

  final String name;
  final int compressionMethod;
  final int flags;
  final int crc32;
  final int compressedSize;
  final int uncompressedSize;
  final int localHeaderOffset;
  final int dataOffset;
}

enum UgoiraImageFormat { jpeg, png, gif, webp }

/// Image dimensions found from a bounded format header, before a Flutter
/// codec is created and before native pixel memory can be allocated.
class UgoiraFrameHeader {
  const UgoiraFrameHeader({
    required this.format,
    required this.width,
    required this.height,
  });

  factory UgoiraFrameHeader._fromNative(native.UgoiraFrameHeaderDto dto) =>
      UgoiraFrameHeader(
        format: switch (dto.format) {
          native.UgoiraImageFormatDto.jpeg => UgoiraImageFormat.jpeg,
          native.UgoiraImageFormatDto.png => UgoiraImageFormat.png,
          native.UgoiraImageFormatDto.gif => UgoiraImageFormat.gif,
          native.UgoiraImageFormatDto.webp => UgoiraImageFormat.webp,
        },
        width: dto.width,
        height: dto.height,
      );

  final UgoiraImageFormat format;
  final int width;
  final int height;

  int get pixelCount => width * height;

  void validate(UgoiraLimits limits) {
    _runNativeSync(
      () => native.ugoiraValidateFrameHeader(
        header: native.UgoiraFrameHeaderDto(
          format: switch (format) {
            UgoiraImageFormat.jpeg => native.UgoiraImageFormatDto.jpeg,
            UgoiraImageFormat.png => native.UgoiraImageFormatDto.png,
            UgoiraImageFormat.gif => native.UgoiraImageFormatDto.gif,
            UgoiraImageFormat.webp => native.UgoiraImageFormatDto.webp,
          },
          width: width,
          height: height,
        ),
        limits: _toNativeLimits(limits),
      ),
    );
  }

  static UgoiraFrameHeader parse(List<int> bytes) {
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final dto = _runNativeSync(
      () => native.ugoiraParseFrameHeader(bytes: data),
    );
    return UgoiraFrameHeader._fromNative(dto);
  }
}

/// A safe, random-access index over a disk-backed or in-memory Ugoira ZIP,
/// backed by `parfait-core::ugoira` over the unified Rust FFI runtime.
class SafeZipIndex {
  SafeZipIndex._({
    required native.NativeUgoiraArchive handle,
    required this.metadata,
    required this.limits,
    required List<UgoiraZipEntry> entries,
  }) : _handle = handle,
       entries = List.unmodifiable(entries);

  final native.NativeUgoiraArchive _handle;
  final UgoiraMetadata metadata;
  final UgoiraLimits limits;
  final List<UgoiraZipEntry> entries;
  bool _closed = false;

  /// Test/debug constructor. Production uses [open] so the archive never
  /// needs to be retained as one in-memory byte array.
  static SafeZipIndex fromBytes(
    List<int> bytes, {
    required UgoiraMetadata metadata,
    UgoiraLimits limits = const UgoiraLimits(),
  }) {
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final expectedFrames = [for (final frame in metadata.frames) frame.file];
    final handle = _runNativeSync(
      () => native.ugoiraOpenBytesSync(
        bytes: data,
        expectedFrames: expectedFrames,
        limits: _toNativeLimits(limits),
      ),
    );
    return _wrapHandle(handle, metadata: metadata, limits: limits);
  }

  /// Opens and validates ZIP metadata/local headers on Rust's blocking pool.
  static Future<SafeZipIndex> open(
    File file, {
    required UgoiraMetadata metadata,
    UgoiraLimits limits = const UgoiraLimits(),
  }) async {
    await _ensureNativeReady();
    final expectedFrames = [for (final frame in metadata.frames) frame.file];
    final handle = await _runNativeAsync(
      () => native.ugoiraOpenFile(
        path: file.path,
        expectedFrames: expectedFrames,
        limits: _toNativeLimits(limits),
      ),
    );
    return _wrapHandle(handle, metadata: metadata, limits: limits);
  }

  static SafeZipIndex _wrapHandle(
    native.NativeUgoiraArchive handle, {
    required UgoiraMetadata metadata,
    required UgoiraLimits limits,
  }) {
    final rawEntries = native.ugoiraArchiveEntries(archive: handle);
    return SafeZipIndex._(
      handle: handle,
      metadata: metadata,
      limits: limits,
      entries: [for (final dto in rawEntries) UgoiraZipEntry._fromNative(dto)],
    );
  }

  Future<List<int>> readFrameBytes(int index) async {
    _ensureOpen();
    if (index < 0 || index >= entries.length) {
      throw RangeError.index(index, entries, 'index');
    }
    return _runNativeAsync(
      () => native.ugoiraReadFrameBytes(archive: _handle, index: index),
    );
  }

  Future<UgoiraFrameHeader> inspectFrame(int index) async {
    _ensureOpen();
    if (index < 0 || index >= entries.length) {
      throw RangeError.index(index, entries, 'index');
    }
    final dto = await _runNativeAsync(
      () => native.ugoiraInspectFrame(archive: _handle, index: index),
    );
    return UgoiraFrameHeader._fromNative(dto);
  }

  Future<void> dispose() async {
    if (_closed) return;
    _closed = true;
    if (!_handle.isDisposed) {
      native.ugoiraDisposeArchive(archive: _handle);
      _handle.dispose();
    }
  }

  /// Raw deflate in chunks while failing as soon as output passes
  /// [declaredSize]: a forged entry stops there instead of inflating
  /// unboundedly before the size check.
  static Uint8List inflateCapped(Uint8List compressed, int declaredSize) {
    if (declaredSize < 0) {
      throw const UgoiraArchiveException('entry size does not match metadata');
    }
    return _runNativeSync(
      () => native.ugoiraInflateCapped(
        compressed: compressed,
        declaredSize: BigInt.from(declaredSize),
      ),
    );
  }

  void _ensureOpen() {
    if (_closed) throw StateError('ugoira archive is disposed');
  }
}

Future<void> _ensureNativeReady() async {
  final ready = RhttpGate.ready;
  if (ready != null) {
    await ready;
  }
  await native.ParfaitNative.init();
}

native.UgoiraLimitsDto _toNativeLimits(UgoiraLimits limits) =>
    native.UgoiraLimitsDto(
      maxArchiveCompressedBytes: BigInt.from(limits.maxArchiveCompressedBytes),
      maxArchiveUncompressedBytes: BigInt.from(
        limits.maxArchiveUncompressedBytes,
      ),
      maxEntryCount: limits.maxEntryCount,
      maxFrameCount: limits.maxFrameCount,
      maxCentralDirectoryBytes: BigInt.from(limits.maxCentralDirectoryBytes),
      maxCompressionRatio: limits.maxCompressionRatio,
      maxFrameUncompressedBytes: BigInt.from(limits.maxFrameUncompressedBytes),
      maxFrameDimension: limits.maxFrameDimension,
      maxFramePixels: BigInt.from(limits.maxFramePixels),
      maxDecodedWindowBytes: BigInt.from(limits.maxDecodedWindowBytes),
      maxExportBytes: BigInt.from(limits.maxExportBytes),
    );

T _runNativeSync<T>(T Function() fn) {
  try {
    return fn();
  } on native.UgoiraFfiError catch (error) {
    throw _mapNativeError(error);
  }
}

Future<T> _runNativeAsync<T>(Future<T> Function() fn) async {
  try {
    return await fn();
  } on native.UgoiraFfiError catch (error) {
    throw _mapNativeError(error);
  }
}

Object _mapNativeError(native.UgoiraFfiError error) => switch (error.kind) {
  native.UgoiraFfiErrorKind.disposed => StateError(error.message),
  native.UgoiraFfiErrorKind.indexOutOfBounds => RangeError(error.message),
  native.UgoiraFfiErrorKind.archive => UgoiraArchiveException(error.message),
};
