import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:parfait_native/parfait_native.dart' as native;

import '../download/download_sink.dart';
import '../network/native_runtime_gate.dart';
import 'ugoira_limits.dart';
import 'ugoira_repository.dart';
import 'ugoira_zip.dart';

/// Encoder boundary kept independent from the task lifecycle so tests can
/// verify cancellation/terminal semantics without creating native images.
abstract interface class UgoiraGifEncoder {
  Future<void> addFrame(ui.Image image, {required Duration delay});

  Future<List<int>> finish();

  Future<void> dispose();
}

/// Bounded, frame-at-a-time native GIF encoder backed by `parfait-core::media`
/// on Rust's blocking pool (zero Dart worker isolate, zero UI-isolate decode
/// for JPEG/PNG frames, bounded output buffer).
class NativeUgoiraGifEncoder implements UgoiraGifEncoder {
  NativeUgoiraGifEncoder({required this.limits});

  final UgoiraLimits limits;
  native.NativeGifEncoder? _encoder;
  int? _width;
  int? _height;
  var _frameCount = 0;
  var _finished = false;
  var _disposed = false;

  Future<native.NativeGifEncoder> _ensureEncoder() async {
    if (_disposed) throw StateError('GIF encoder is disposed');
    if (_finished) throw StateError('GIF encoder is finished');
    final existing = _encoder;
    if (existing != null) return existing;
    await (NativeRuntimeGate.ready ?? native.ParfaitNative.init());
    if (_disposed) throw StateError('GIF encoder is disposed');
    if (_finished) throw StateError('GIF encoder is finished');
    final created =
        runNativeFfiSync<native.NativeGifEncoder, native.MediaFfiError>(
          () => native.mediaGifEncoderNew(limits: toNativeUgoiraLimits(limits)),
          _mapMediaError,
        );
    _encoder = created;
    return created;
  }

  @override
  Future<void> addFrame(ui.Image image, {required Duration delay}) async {
    if (_disposed) throw StateError('GIF encoder is disposed');
    if (_finished) throw StateError('GIF encoder is finished');
    if (image.width <= 0 || image.height <= 0) {
      throw const FormatException('GIF frame has invalid dimensions');
    }
    if (image.width > limits.maxFrameDimension ||
        image.height > limits.maxFrameDimension) {
      throw const FormatException('GIF frame dimensions exceed limit');
    }
    final width = _width;
    final height = _height;
    if (width != null && (width != image.width || height != image.height)) {
      throw const FormatException('GIF frames have inconsistent dimensions');
    }
    if (_frameCount >= limits.maxFrameCount) {
      throw const FormatException('GIF frame count exceeds limit');
    }
    if (image.width * image.height > limits.maxFramePixels ||
        image.width * image.height > limits.maxDecodedWindowBytes ~/ 4) {
      throw const FormatException('GIF frame pixels exceed limit');
    }
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) throw const FormatException('frame pixels unavailable');
    final pixels = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    final encoder = await _ensureEncoder();
    await _runMediaAsync(
      () => native.mediaGifAddRgbaFrame(
        encoder: encoder,
        width: image.width,
        height: image.height,
        rgba: pixels,
        delayCs: _centiseconds(delay),
      ),
    );
    _width = image.width;
    _height = image.height;
    _frameCount++;
  }

  /// Reads frame [index] straight from [asset]'s native archive in Rust (zero
  /// frame bytes across FFI), falling back to platform `ui.Image` decode only
  /// for rare WebP/GIF source frames.
  Future<void> addArchiveFrame(
    UgoiraAsset asset,
    int index, {
    required Duration delay,
  }) async {
    if (_disposed) throw StateError('GIF encoder is disposed');
    if (_finished) throw StateError('GIF encoder is finished');
    if (_frameCount >= limits.maxFrameCount) {
      throw const FormatException('GIF frame count exceeds limit');
    }
    final encoder = await _ensureEncoder();
    try {
      await native.mediaGifAddArchiveFrame(
        encoder: encoder,
        archive: asset.index.nativeHandle,
        index: index,
        delayCs: _centiseconds(delay),
      );
      _frameCount++;
    } on native.MediaFfiError catch (error) {
      if (error.kind == native.MediaFfiErrorKind.unsupportedEncodedFormat) {
        if (_disposed) throw StateError('GIF encoder is disposed');
        ui.Image? image;
        try {
          image = await asset.decodeFrame(index);
          await addFrame(image, delay: delay);
        } finally {
          image?.dispose();
        }
        return;
      }
      throw _mapMediaError(error);
    }
  }

  /// Decodes and quantizes one encoded JPEG/PNG frame directly on Rust's
  /// blocking pool without UI-isolate `ui.Image` decode or `toByteData`.
  Future<void> addEncodedFrame(
    Uint8List encodedBytes, {
    required Duration delay,
  }) async {
    if (_disposed) throw StateError('GIF encoder is disposed');
    if (_finished) throw StateError('GIF encoder is finished');
    if (_frameCount >= limits.maxFrameCount) {
      throw const FormatException('GIF frame count exceeds limit');
    }
    final encoder = await _ensureEncoder();
    await _runMediaAsync(
      () => native.mediaGifAddEncodedFrame(
        encoder: encoder,
        bytes: encodedBytes,
        delayCs: _centiseconds(delay),
      ),
    );
    _frameCount++;
  }

  @override
  Future<List<int>> finish() async {
    if (_disposed) throw StateError('GIF encoder is disposed');
    if (_finished) throw StateError('GIF encoder is finished');
    _finished = true;
    if (_frameCount == 0) {
      throw const FormatException('cannot export an empty GIF');
    }
    final encoder = _encoder;
    if (encoder == null) {
      throw const FormatException('cannot export an empty GIF');
    }
    final bytes = await _runMediaAsync(
      () => native.mediaGifFinish(encoder: encoder),
    );
    if (bytes.length > limits.maxExportBytes) {
      throw const FormatException('GIF output exceeds limit');
    }
    return bytes;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final encoder = _encoder;
    _encoder = null;
    if (encoder != null && !encoder.isDisposed) {
      await native.mediaGifDispose(encoder: encoder);
      encoder.dispose();
    }
  }

  static int _centiseconds(Duration delay) {
    final milliseconds = delay.inMilliseconds;
    return ((milliseconds + 5) ~/ 10).clamp(1, 65535);
  }
}

Future<T> _runMediaAsync<T>(Future<T> Function() fn) =>
    runNativeFfiAsync<T, native.MediaFfiError>(fn, _mapMediaError);

Object _mapMediaError(native.MediaFfiError error) => switch (error.kind) {
  native.MediaFfiErrorKind.disposed ||
  native.MediaFfiErrorKind.finished => StateError(error.message),
  native.MediaFfiErrorKind.indexOutOfBounds => RangeError(error.message),
  native.MediaFfiErrorKind.archive => UgoiraArchiveException(error.message),
  native.MediaFfiErrorKind.format ||
  native.MediaFfiErrorKind.unsupportedEncodedFormat => FormatException(
    error.message,
  ),
};

/// Encodes frame [index] from [asset] into [encoder], preferring the zero-copy
/// native archive path when [encoder] is [NativeUgoiraGifEncoder].
Future<void> encodeUgoiraAssetFrame({
  required UgoiraGifEncoder encoder,
  required UgoiraAsset asset,
  required int index,
  required Future<void> Function(Future<void> operation) runCancelable,
}) async {
  final delay = Duration(milliseconds: asset.metadata.delayForIndex(index));
  if (encoder is NativeUgoiraGifEncoder) {
    await runCancelable(encoder.addArchiveFrame(asset, index, delay: delay));
    return;
  }
  ui.Image? image;
  try {
    image = await asset.decodeFrame(index);
    await runCancelable(encoder.addFrame(image, delay: delay));
  } finally {
    image?.dispose();
  }
}

/// Validates [output] against [maxExportBytes] and streams it to [sink] in
/// bounded 64 KiB chunks, calling [beforeChunk] before each write.
Future<void> writeUgoiraGifOutput({
  required List<int> output,
  required int maxExportBytes,
  required DownloadSink sink,
  required void Function() beforeChunk,
}) async {
  if (output.length > maxExportBytes) {
    throw const FormatException('GIF output exceeds limit');
  }
  final outputBytes = output is Uint8List ? output : Uint8List.fromList(output);
  for (var offset = 0; offset < outputBytes.length; offset += 64 * 1024) {
    beforeChunk();
    final end = (offset + 64 * 1024).clamp(0, outputBytes.length);
    await sink.write(Uint8List.sublistView(outputBytes, offset, end));
  }
}
