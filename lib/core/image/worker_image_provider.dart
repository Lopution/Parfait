import 'dart:async';
import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'image_worker_protocol.dart';
import 'lane_permit_gate.dart';

/// An [ImageProvider] whose bytes come from the background image worker:
/// it resolves the worker's committed file path and hands it to the engine
/// via `ImmutableBuffer.fromFilePath`, so Dart never touches image bytes
/// and decode stays exactly where `FileImage` puts it.
///
/// The cache key is [url] alone, priority outside it: a background
/// preload and the visible resolve share one pending stream, and priority
/// changes are scheduling events (the demand `hold` → `promoteUrl`
/// signal), not new identities.
class WorkerImageProvider extends ImageProvider<WorkerImageProvider> {
  WorkerImageProvider(
    this.worker,
    this.url, {
    this.priority = ImageFetchPriority.foreground,
  });

  final ImageFetcher worker;
  final String url;

  /// The lane this resolve prefers; not part of the key. When a
  /// lower-priority stream is already pending, the visible holder promotes
  /// the worker fetch instead of starting a second stream.
  final ImageFetchPriority priority;

  @override
  Future<WorkerImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture(this);
  }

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
    if (session.disposed) return Completer<ui.Codec>().future;
    final release = await _decodeGate.acquire(priority);
    // The file may be evicted between the worker's commit and this read —
    // a rare LRU race; it surfaces as an ordinary image error, which the
    // widget layer retries through the same path as a failed fetch.
    ui.Codec? codec;
    try {
      if (!session.disposed) {
        final buffer = await ui.ImmutableBuffer.fromFilePath(result.file.path);
        if (session.disposed) {
          buffer.dispose();
        } else {
          codec = await decode(buffer);
        }
      }
    } on Object {
      if (session.disposed) return Completer<ui.Codec>().future;
      _discard();
      rethrow;
    } finally {
      release();
    }
    if (codec == null) return Completer<ui.Codec>().future;
    if (session.disposed) {
      codec.dispose();
      return Completer<ui.Codec>().future;
    }
    return _GatedCodec(codec, priority, _discard);
  }

  /// Bytes that do not decode (a 200 carrying an error page, a body cut
  /// short) would answer that retry from the disk cache forever.
  void _discard() => worker.discard(url);

  @override
  bool operator ==(Object other) =>
      other is WorkerImageProvider && other.url == url;

  @override
  int get hashCode => url.hashCode;

  @override
  String toString() => 'WorkerImageProvider("$url")';
}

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

/// Bounds simultaneous disk-hit buffer reads and frame GPU decodes so
/// scrolling back through a cached feed does not burst 15–30 decodes onto a
/// single frame, while always waking foreground requests ahead of background
/// preloads (IMG-07).
class _DecodeGate {
  _DecodeGate(this.maxConcurrent);

  final int maxConcurrent;
  int _active = 0;
  final Queue<Completer<void>> _foreground = Queue();
  final Queue<Completer<void>> _background = Queue();

  Future<VoidCallback> acquire(ImageFetchPriority priority) async {
    if (_active >= maxConcurrent) {
      final waiter = Completer<void>();
      (priority == ImageFetchPriority.foreground ? _foreground : _background)
          .addLast(waiter);
      await waiter.future;
    } else {
      _active++;
    }
    var released = false;
    return () {
      if (released) return;
      released = true;
      if (_foreground.isNotEmpty) {
        _foreground.removeFirst().complete();
      } else if (_background.isNotEmpty) {
        _background.removeFirst().complete();
      } else {
        _active--;
      }
    };
  }
}

final _decodeGate = _DecodeGate(4);

/// [_codec], gating frame decode inside a local `try/finally` so a permit can
/// never leak across stream eviction or disposal, and calling [_onFailure]
/// when a frame fails to decode: a file whose header parses but whose pixels
/// are broken fails only there.
class _GatedCodec implements ui.Codec {
  _GatedCodec(this._codec, this._priority, this._onFailure);

  final ui.Codec _codec;
  final ImageFetchPriority _priority;
  final VoidCallback _onFailure;
  bool _disposed = false;

  @override
  int get frameCount => _codec.frameCount;

  @override
  int get repetitionCount => _codec.repetitionCount;

  @override
  Future<ui.FrameInfo> getNextFrame() async {
    if (_disposed) return Completer<ui.FrameInfo>().future;
    final release = await _decodeGate.acquire(_priority);
    ui.FrameInfo? frame;
    try {
      if (!_disposed) {
        frame = await _codec.getNextFrame();
      }
    } on Object {
      if (_disposed) return Completer<ui.FrameInfo>().future;
      _onFailure();
      rethrow;
    } finally {
      release();
    }
    if (frame == null) return Completer<ui.FrameInfo>().future;
    if (_disposed) {
      frame.image.dispose();
      return Completer<ui.FrameInfo>().future;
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
