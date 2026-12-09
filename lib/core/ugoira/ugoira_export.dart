import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:parfait_native/parfait_native.dart' as native;

import '../download/download_destination.dart';
import '../download/download_manager.dart' show classifyDownloadFailure;
import '../download/download_request.dart';
import '../download/download_recovery.dart';
import '../download/download_sink.dart';
import '../download/download_transport.dart';
import '../log.dart';
import '../logging/crash_log.dart';
import '../network/rhttp_gate.dart';
import 'ugoira_limits.dart';
import 'ugoira_repository.dart';
import 'ugoira_recovery.dart';
import 'ugoira_zip.dart';

enum UgoiraExportStatus {
  queued,
  running,
  finalizing,
  succeeded,
  failed,
  canceled,
}

class UgoiraExportSnapshot {
  const UgoiraExportSnapshot({
    required this.status,
    required this.processedFrames,
    required this.totalFrames,
    this.uri,
    this.error,
    this.failureKind,
  });

  const UgoiraExportSnapshot.queued(int totalFrames)
    : this(
        status: UgoiraExportStatus.queued,
        processedFrames: 0,
        totalFrames: totalFrames,
      );

  final UgoiraExportStatus status;
  final int processedFrames;
  final int totalFrames;
  final Uri? uri;
  final String? error;

  /// Why a failed export failed, classified as a download's failure is.
  final DownloadFailureKind? failureKind;

  double get progress => totalFrames == 0 ? 0 : processedFrames / totalFrames;
}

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
class ImagePackageUgoiraGifEncoder implements UgoiraGifEncoder {
  ImagePackageUgoiraGifEncoder({required this.limits});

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
    await (RhttpGate.ready ?? native.ParfaitNative.init());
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

/// Post-process job for one Ugoira asset. It owns the pending output and emits
/// exactly one terminal status. Cancelling aborts only its own MediaStore
/// item; it never touches another download or job.
class UgoiraExportJob {
  UgoiraExportJob({
    required UgoiraAsset asset,
    required DownloadSinkFactory sinkFactory,
    UgoiraGifEncoder Function(UgoiraLimits limits)? encoderFactory,
    DownloadSubmissionContext? submissionContext,
    DownloadSubmissionContext? Function()? submissionContextProvider,
    DownloadRecoveryStore? recoveryStore,
    String? jobId,
  }) : _asset = asset,
       _sinkFactory = sinkFactory,
       _encoderFactory =
           encoderFactory ??
           ((limits) => ImagePackageUgoiraGifEncoder(limits: limits)),
       _submissionContext = submissionContext,
       _submissionContextProvider = submissionContextProvider,
       _recoveryStore = recoveryStore,
       _jobId = jobId ?? 'ugoira_export_${asset.illustId}_${_nextExportId++}',
       _submission = _makeSubmission(
         asset,
         jobId ?? 'ugoira_export_${asset.illustId}_${_nextExportId - 1}',
         submissionContext,
       ),
       _snapshot = UgoiraExportSnapshot.queued(asset.frameCount);

  final UgoiraAsset _asset;
  final DownloadSinkFactory _sinkFactory;
  final UgoiraGifEncoder Function(UgoiraLimits limits) _encoderFactory;
  final DownloadSubmissionContext? _submissionContext;
  final DownloadSubmissionContext? Function()? _submissionContextProvider;
  final DownloadRecoveryStore? _recoveryStore;
  final String _jobId;
  final DownloadSubmissionSnapshot _submission;
  final _cancelToken = DownloadCancelToken();
  final _events = StreamController<UgoiraExportSnapshot>.broadcast();
  UgoiraExportSnapshot _snapshot;
  Future<UgoiraExportSnapshot>? _future;
  bool _terminal = false;
  bool _cleanupStarted = false;

  DownloadSubmissionSnapshot get submission => _submission;

  DownloadOutputOwner get outputOwner => DownloadOutputOwner(
    ownerId: '$kUgoiraOutputOwnerPrefix$_jobId',
    jobId: _jobId,
    accountId: _submission.accountId,
  );

  UgoiraExportSnapshot get snapshot => _snapshot;

  Stream<UgoiraExportSnapshot> get events => _events.stream;

  Future<UgoiraExportSnapshot> start() => _future ??= _run();

  void cancel() {
    if (_terminal) return;
    _cancelToken.cancel();
  }

  Future<void> dispose() async {
    cancel();
    final future = _future;
    if (future != null) await future;
    await _events.close();
  }

  Future<UgoiraExportSnapshot> _run() async {
    DownloadSink? sink;
    UgoiraGifEncoder? encoder;
    try {
      _emit(
        UgoiraExportSnapshot(
          status: UgoiraExportStatus.running,
          processedFrames: 0,
          totalFrames: _asset.frameCount,
        ),
      );
      await _persistCurrent();
      _checkCanceled();
      _checkOwner();
      sink = await _beginSink();
      await _persistCurrent(pendingOutputId: _pendingOutputId(sink));
      encoder = _encoderFactory(_asset.limits);
      for (var index = 0; index < _asset.frameCount; index++) {
        _checkCanceled();
        _checkOwner();
        await encodeUgoiraAssetFrame(
          encoder: encoder,
          asset: _asset,
          index: index,
          runCancelable: _awaitCancelable,
        );
        _checkCanceled();
        _emit(
          UgoiraExportSnapshot(
            status: UgoiraExportStatus.running,
            processedFrames: index + 1,
            totalFrames: _asset.frameCount,
          ),
        );
        await Future<void>.delayed(Duration.zero);
      }
      final output = await _awaitCancelable(encoder.finish());
      await writeUgoiraGifOutput(
        output: output,
        maxExportBytes: _asset.limits.maxExportBytes,
        sink: sink,
        beforeChunk: () {
          _checkCanceled();
          _checkOwner();
        },
      );
      _checkCanceled();
      _checkOwner();
      _emit(
        UgoiraExportSnapshot(
          status: UgoiraExportStatus.finalizing,
          processedFrames: _asset.frameCount,
          totalFrames: _asset.frameCount,
        ),
      );
      await _persistCurrent(pendingOutputId: _pendingOutputId(sink));
      final uri = Uri.parse(await sink.finalize());
      final succeeded = UgoiraExportSnapshot(
        status: UgoiraExportStatus.succeeded,
        processedFrames: _asset.frameCount,
        totalFrames: _asset.frameCount,
        uri: uri,
      );
      _emitTerminal(succeeded);
      await _persistBestEffort(value: succeeded, pendingOutputId: null);
    } on _UgoiraExportCanceledException {
      await _finishInterrupted(sink, encoder, UgoiraExportStatus.canceled);
    } catch (error) {
      await _finishInterrupted(
        sink,
        encoder,
        UgoiraExportStatus.failed,
        error: error.toString(),
        failureKind: error is UgoiraExportOwnershipException
            ? DownloadFailureKind.ownership
            : classifyDownloadFailure(error),
      );
    }
    await encoder?.dispose();
    return _snapshot;
  }

  Future<void> _finishInterrupted(
    DownloadSink? sink,
    UgoiraGifEncoder? encoder,
    UgoiraExportStatus status, {
    String? error,
    DownloadFailureKind? failureKind,
  }) async {
    final pendingOutputId = _pendingOutputId(sink);
    await encoder?.dispose();
    await _abort(sink);
    _emitTerminal(
      UgoiraExportSnapshot(
        status: status,
        processedFrames: _snapshot.processedFrames,
        totalFrames: _asset.frameCount,
        error: error,
        failureKind: failureKind,
      ),
    );
    await _persistBestEffort(pendingOutputId: pendingOutputId);
  }

  Future<T> _awaitCancelable<T>(Future<T> operation) {
    return Future.any<T>([
      operation,
      _cancelToken.whenCancel.then<T>(
        (_) => throw const _UgoiraExportCanceledException(),
      ),
    ]);
  }

  void _checkCanceled() {
    if (_cancelToken.isCancelled) throw const _UgoiraExportCanceledException();
  }

  Future<void> _abort(DownloadSink? sink) async {
    if (_cleanupStarted || sink == null) return;
    _cleanupStarted = true;
    try {
      await sink.abort();
    } catch (_) {
      // Sink cleanup is isolated from the terminal failure. The sink contract
      // and platform bridge own their own pending-row recovery.
    }
  }

  int? _pendingOutputId(DownloadSink? sink) {
    if (sink == null || sink is! DownloadSinkOutputMetadata) return null;
    return (sink as DownloadSinkOutputMetadata).pendingOutputId;
  }

  Future<void> _persistCurrent({int? pendingOutputId}) async {
    final store = _recoveryStore;
    if (store == null) return;
    await store.upsert(
      DownloadRecoveryRecord(
        jobId: _jobId,
        dedupeKey: 'ugoira/$_jobId',
        snapshot: _submission,
        owner: outputOwner,
        status: _durableStatus(_snapshot.status),
        pendingMediaStoreId: pendingOutputId,
        finalUri: _snapshot.uri?.toString(),
        error: _snapshot.error,
        failureKind: _snapshot.failureKind,
      ),
    );
  }

  Future<void> _persistBestEffort({
    UgoiraExportSnapshot? value,
    int? pendingOutputId,
  }) async {
    if (value != null) _snapshot = value;
    try {
      await _persistCurrent(pendingOutputId: pendingOutputId);
    } on Object catch (error) {
      log('ugoira recovery persistence failed: ${CrashLog.describe(error)}');
    }
  }

  static DownloadStatus _durableStatus(UgoiraExportStatus status) {
    return switch (status) {
      UgoiraExportStatus.queued => DownloadStatus.queued,
      UgoiraExportStatus.running => DownloadStatus.running,
      UgoiraExportStatus.finalizing => DownloadStatus.finalizing,
      UgoiraExportStatus.succeeded => DownloadStatus.succeeded,
      UgoiraExportStatus.failed => DownloadStatus.failed,
      UgoiraExportStatus.canceled => DownloadStatus.canceled,
    };
  }

  Future<DownloadSink> _beginSink() {
    final request = _submission.request;
    final factory = _sinkFactory;
    if (factory is OwnedDownloadSinkFactory) {
      return (factory as OwnedDownloadSinkFactory).beginOwned(
        request,
        _submission.displayName,
        outputOwner,
        destination: _submission.destination,
      );
    }
    return factory.begin(
      request,
      _submission.displayName,
      destination: _submission.destination,
    );
  }

  void _checkOwner() {
    if (!_submission.isOwned) return;
    // A provider is authoritative once supplied. In particular, a provider
    // returning null after logout must not fall back to the context captured
    // when the export was submitted.
    final provider = _submissionContextProvider;
    final current = provider == null ? _submissionContext : provider();
    if (current == null ||
        current.accountId != _submission.accountId ||
        // C4: destination identity (not a raw path) is the stable boundary;
        // a credential refresh does not orphan an export.
        current.destination.identity != _submission.destination.identity) {
      throw const UgoiraExportOwnershipException();
    }
  }

  void _emit(UgoiraExportSnapshot value) {
    if (_terminal) return;
    _snapshot = value;
    if (!_events.isClosed) _events.add(value);
  }

  void _emitTerminal(UgoiraExportSnapshot value) {
    if (_terminal) return;
    _snapshot = value;
    _terminal = true;
    if (!_events.isClosed) _events.add(value);
  }
}

/// Encodes frame [index] from [asset] into [encoder], preferring the zero-copy
/// native archive path when [encoder] is [ImagePackageUgoiraGifEncoder].
Future<void> encodeUgoiraAssetFrame({
  required UgoiraGifEncoder encoder,
  required UgoiraAsset asset,
  required int index,
  required Future<void> Function(Future<void> operation) runCancelable,
}) async {
  final delay = Duration(milliseconds: asset.metadata.delayForIndex(index));
  if (encoder is ImagePackageUgoiraGifEncoder) {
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

class _UgoiraExportCanceledException implements Exception {
  const _UgoiraExportCanceledException();
}

class UgoiraExportOwnershipException implements Exception {
  const UgoiraExportOwnershipException();
}

var _nextExportId = 0;

DownloadSubmissionSnapshot _makeSubmission(
  UgoiraAsset asset,
  String jobId,
  DownloadSubmissionContext? context,
) {
  final request = DownloadRequest(
    illustId: asset.illustId,
    pageIndex: 0,
    url: Uri.parse(
      'https://i.pximg.net/img-ugoira-export/${asset.illustId}.gif',
    ),
    target: DownloadTarget.ugoiraGif,
  );
  return DownloadSubmissionSnapshot(
    snapshotId: 'submission_$jobId',
    jobId: jobId,
    groupId: null,
    request: request,
    accountId: context?.accountId,
    submittedAt: DateTime.now().toUtc(),
    destination: context?.destination ?? DownloadDestination.builtin,
  );
}
