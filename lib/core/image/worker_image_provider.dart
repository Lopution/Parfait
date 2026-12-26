import 'dart:async';
import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'image_worker.dart';
import 'jpeg_edge_safe_resize_image.dart';

/// An [ImageProvider] whose bytes come from the background image worker:
/// it resolves the worker's committed file path and hands it to the engine
/// via `ImmutableBuffer.fromFilePath`, so Dart never touches image bytes
/// and decode stays exactly where `FileImage` puts it.
///
/// The cache key is [url] and [maxDecodePixels], priority outside it: a
/// background preload and the visible resolve share one pending stream, and
/// priority changes are scheduling events (the demand `hold` → `promoteUrl`
/// signal), not new identities.
class WorkerImageProvider extends ImageProvider<WorkerImageProvider> {
  WorkerImageProvider(
    this.worker,
    this.url, {
    this.priority = ImageFetchPriority.foreground,
    this.urgent = false,
    this.maxDecodePixels,
    this.isWanted,
  });

  final ImageFetcher worker;
  final String url;

  /// The lane this resolve prefers; not part of the key. When a
  /// lower-priority stream is already pending, the visible holder promotes
  /// the worker fetch instead of starting a second stream.
  final ImageFetchPriority priority;

  /// Prioritizes this foreground decode ahead of ordinary feed thumbnails
  /// in the local decode gate (outside [==]/[hashCode]).
  final bool urgent;

  /// Optional decoded pixel cap for unresized viewer decodes (`ResizeImage`
  /// asserts `getTargetSize == null`, so resized providers cap in
  /// [BoundedResizeImage] and leave this `null`).
  final int? maxDecodePixels;

  /// Optional demand check for background prefetches (outside [==]/[hashCode]).
  final bool Function()? isWanted;

  _DecodeLane get _decodeLane {
    if (priority == ImageFetchPriority.background) {
      return _DecodeLane.background;
    }
    if (urgent || maxDecodePixels != null) {
      return _DecodeLane.urgent;
    }
    return _DecodeLane.foreground;
  }

  void _throwIfDropped() {
    if (priority == ImageFetchPriority.background &&
        isWanted?.call() == false) {
      throw ImageFetchDropped(url);
    }
  }

  @override
  Future<WorkerImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    WorkerImageProvider key,
    ImageDecoderCallback decode,
  ) {
    final session = _DecodeSession();
    return _WorkerImageStreamCompleter(
      codec: _loadAsync(decode, session),
      scale: 1.0,
      onDispose: session.dispose,
      debugLabel: url,
      informationCollector: () => [
        DiagnosticsProperty<String>('URL', url),
        DiagnosticsProperty<String>('priority', priority.name),
      ],
    );
  }

  Future<ui.Codec> _loadAsync(
    ImageDecoderCallback decode,
    _DecodeSession session,
  ) async {
    final result = await worker.fetch(url, priority: priority);
    if (session.disposed) return _never();
    final lane = _decodeLane;
    final release = await _headerGate.acquire(
      lane,
      isCanceled: () => session.disposed,
    );
    // The file may be evicted between the worker's commit and this read —
    // a rare LRU race; it surfaces as an ordinary image error, which the
    // widget layer retries through the same path as a failed fetch.
    ui.Codec? codec;
    try {
      if (!session.disposed) {
        _throwIfDropped();
        final buffer = await ui.ImmutableBuffer.fromFilePath(result.file.path);
        if (session.disposed) {
          buffer.dispose();
        } else {
          final cap = maxDecodePixels;
          codec = await decode(
            buffer,
            getTargetSize: cap == null
                ? null
                : (w, h) =>
                      ui.TargetImageSize(width: cappedDecodeWidth(w, h, cap)),
          );
        }
      }
    } on Object catch (error) {
      if (error is ImageFetchDropped) rethrow;
      if (session.disposed) return _never();
      _discard();
      rethrow;
    } finally {
      release();
    }
    if (codec == null) return _never();
    if (session.disposed) {
      codec.dispose();
      return _never();
    }
    return _GatedCodec(codec, lane, _discard, _throwIfDropped);
  }

  /// Bytes that do not decode (a 200 carrying an error page, a body cut
  /// short) would answer that retry from the disk cache forever.
  void _discard() => worker.discard(url);

  @override
  bool operator ==(Object other) =>
      other is WorkerImageProvider &&
      other.url == url &&
      other.maxDecodePixels == maxDecodePixels;

  @override
  int get hashCode => Object.hash(url, maxDecodePixels);

  @override
  String toString() => 'WorkerImageProvider("$url")';
}

Future<T> _never<T>() => Completer<T>().future;

class _DecodeSession {
  bool disposed = false;
  void dispose() => disposed = true;
}

class _WorkerImageStreamCompleter extends MultiFrameImageStreamCompleter {
  _WorkerImageStreamCompleter({
    required super.codec,
    required super.scale,
    required this.onDispose,
    super.debugLabel,
    super.informationCollector,
  });

  final VoidCallback onDispose;

  @override
  void onDisposed() {
    onDispose();
    super.onDisposed();
  }
}

enum _DecodeLane { urgent, foreground, background }

typedef _GateWaiter = ({
  Completer<VoidCallback> completer,
  bool Function()? isCanceled,
});

void _noopRelease() {}

/// Bounds simultaneous disk-hit header opens or frame GPU decodes so scrolling
/// back through a cached feed does not burst 15–30 decodes onto a single
/// frame, while waking viewer/urgent requests ahead of feed thumbnails and
/// foreground requests ahead of background preloads (IMG-07).
class _DecodeGate {
  _DecodeGate(this.maxConcurrent);

  final int maxConcurrent;
  int _active = 0;
  final Queue<_GateWaiter> _urgent = Queue();
  final Queue<_GateWaiter> _foreground = Queue();
  final Queue<_GateWaiter> _background = Queue();

  Future<VoidCallback> acquire(
    _DecodeLane lane, {
    bool Function()? isCanceled,
  }) {
    if (isCanceled?.call() == true) {
      return SynchronousFuture(_noopRelease);
    }
    if (_active < maxConcurrent) {
      _active++;
      return SynchronousFuture(_makeRelease());
    }
    final completer = Completer<VoidCallback>();
    final queue = switch (lane) {
      _DecodeLane.urgent => _urgent,
      _DecodeLane.foreground => _foreground,
      _DecodeLane.background => _background,
    };
    queue.addLast((completer: completer, isCanceled: isCanceled));
    return completer.future;
  }

  VoidCallback _makeRelease() {
    var released = false;
    return () {
      if (released) return;
      released = true;
      _handoff();
    };
  }

  _GateWaiter? _popNext() {
    if (_urgent.isNotEmpty) return _urgent.removeFirst();
    if (_foreground.isNotEmpty) return _foreground.removeFirst();
    if (_background.isNotEmpty) return _background.removeFirst();
    return null;
  }

  void _handoff() {
    while (true) {
      final next = _popNext();
      if (next == null) {
        _active--;
        return;
      }
      if (next.isCanceled?.call() == true) {
        next.completer.complete(_noopRelease);
        continue;
      }
      next.completer.complete(_makeRelease());
      return;
    }
  }
}

/// Lightweight file-map + codec-header gate so 2 slow `getNextFrame()` pixel
/// decodes never stall file opens or viewer header inspection.
final _headerGate = _DecodeGate(4);

/// Heavy pixel-decompression gate capping simultaneous `getNextFrame()` runs.
final _frameGate = _DecodeGate(2);

/// [_codec], gating frame decode inside a local `try/finally` so a permit can
/// never leak across stream eviction or disposal, and calling [_onFailure]
/// when a frame fails to decode: a file whose header parses but whose pixels
/// are broken fails only there.
class _GatedCodec implements ui.Codec {
  _GatedCodec(this._codec, this._lane, this._onFailure, this._beforeDecode);

  final ui.Codec _codec;
  final _DecodeLane _lane;
  final VoidCallback _onFailure;
  final VoidCallback _beforeDecode;
  bool _disposed = false;

  @override
  int get frameCount => _codec.frameCount;

  @override
  int get repetitionCount => _codec.repetitionCount;

  @override
  Future<ui.FrameInfo> getNextFrame() async {
    if (_disposed) return _never();
    final release = await _frameGate.acquire(
      _lane,
      isCanceled: () => _disposed,
    );
    ui.FrameInfo? frame;
    try {
      if (!_disposed) {
        _beforeDecode();
        frame = await _codec.getNextFrame();
      }
    } on Object catch (error) {
      if (error is ImageFetchDropped) rethrow;
      if (_disposed) return _never();
      _onFailure();
      rethrow;
    } finally {
      release();
    }
    if (frame == null) return _never();
    if (_disposed) {
      frame.image.dispose();
      return _never();
    }
    return frame;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _codec.dispose();
  }
}
