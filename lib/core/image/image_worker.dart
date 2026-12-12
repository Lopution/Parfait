import 'dart:async';
import 'dart:io' show File;

import 'package:flutter/foundation.dart';

import '../logging/crash_log.dart';
import '../network/compat/image_route_discovery.dart';
import '../network/compat/image_route_scores.dart';
import '../network/compat/network_contracts.dart';
import '../network/compat/proven_origins.dart';
import 'image_demand.dart';

export '../network/local_network_address.dart' show LocalNetworkBlocked;
export 'image_demand.dart' show ImageFetchDropped, ImageFetchPriority;

/// Directory name inside the app's temp folder for the content-addressed
/// Rust image cache (`parfait_images_v2`).
const imageCacheDirectoryName = 'parfait_images_v2';

/// Default disk cache byte budget (`256 MiB`).
const defaultImageCacheMaxBytes = 256 * 1024 * 1024;

/// Configuration passed into an [ImageWorkerBackend] on start and on live
/// mirror/network updates.
class ImageWorkerConfig {
  const ImageWorkerConfig({
    required this.imageSource,
    this.autoWinnerHost,
    required this.mode,
    required this.networkIdentity,
    required this.echFrontHost,
    this.dohEndpoints = const [],
    this.bootstrapNoSniEnabled = true,
    this.localNetworkBlockedHosts = const {},
    this.routeDiscovery,
    this.provenOrigins,
    this.devLoopbackOrigin,
    this.devLoopbackHedgeOrigin,
    this.maxCacheBytes = defaultImageCacheMaxBytes,
    this.deferredCacheScan = true,
    this.foregroundSlots,
    this.backgroundSlots,
    this.cancelGrace,
    this.maxHedges,
    this.headersTimeout,
    this.bodyTimeout,
    this.maxHedgeBytes,
    this.continuedStall,
    this.continuedHeadersStall,
    this.continuedMaxContinuations,
    this.initialClockMs,
  });

  final String imageSource;
  final String? autoWinnerHost;
  final String mode;
  final String networkIdentity;
  final String echFrontHost;
  final List<String> dohEndpoints;
  final bool bootstrapNoSniEnabled;
  final Set<String> localNetworkBlockedHosts;
  final ImageRouteDiscovery? routeDiscovery;
  final ProvenOrigins? provenOrigins;
  final String? devLoopbackOrigin;
  final String? devLoopbackHedgeOrigin;
  final int maxCacheBytes;
  final bool deferredCacheScan;
  final int? foregroundSlots;
  final int? backgroundSlots;
  final Duration? cancelGrace;
  final int? maxHedges;
  final Duration? headersTimeout;
  final Duration? bodyTimeout;
  final int? maxHedgeBytes;
  final Duration? continuedStall;
  final Duration? continuedHeadersStall;
  final int? continuedMaxContinuations;
  final int? initialClockMs;

  /// Effective mirror host/prefix passed to Rust's `ImageMirrorSpec`.
  String? get effectiveMirrorSource {
    if (imageSource == 'auto') return autoWinnerHost;
    return imageSource;
  }

  static int? _nonNegativeMs(Duration? d) =>
      d == null ? null : (d.inMilliseconds < 0 ? 0 : d.inMilliseconds);

  Map<String, Object?> toNativeConfigJson(String cacheDir) => {
    'cacheDir': cacheDir,
    'maxCacheBytes': maxCacheBytes,
    'deferredCacheScan': deferredCacheScan,
    'foregroundSlots': ?foregroundSlots,
    'backgroundSlots': ?backgroundSlots,
    'cancelGraceMs': ?_nonNegativeMs(cancelGrace),
    'maxHedges': ?maxHedges,
    'headersTimeoutMs': ?_nonNegativeMs(headersTimeout),
    'bodyTimeoutMs': ?_nonNegativeMs(bodyTimeout),
    'maxHedgeBytes': ?maxHedgeBytes,
    'continuedStallMs': ?_nonNegativeMs(continuedStall),
    'continuedHeadersStallMs': ?_nonNegativeMs(continuedHeadersStall),
    'continuedMaxContinuations': ?continuedMaxContinuations,
    'imageMirror': ?effectiveMirrorSource,
    'echFrontHost': echFrontHost,
    'bootstrapNoSniEnabled': bootstrapNoSniEnabled,
    'initialDiscovery': ?routeDiscovery?.toJson(),
    'initialProvenOrigins': ?provenOrigins?.toJson(),
    'initialClockMs': ?initialClockMs,
    'devLoopbackOrigin': ?devLoopbackOrigin,
    'devLoopbackHedgeOrigin': ?devLoopbackHedgeOrigin,
  };
}

/// What the shared policy routes by: the route kind by host, and Pixiv's
/// image route candidates.
typedef ImageWorkerRoutes = ({
  Map<String, NetworkRouteKind> hosts,
  List<ImageRouteStanding> images,
});

/// Completed image fetch: committed file path and byte length on disk.
class FetchResult {
  const FetchResult(this.id, this.file, this.bytes);

  final int id;
  final File file;
  final int bytes;
}

/// The image pipeline cannot serve requests: it failed to start, died, or was
/// disposed. Requests fail loudly; there is no fallback pipeline.
class ImageWorkerUnavailable implements Exception {
  const ImageWorkerUnavailable(this.reason);

  final String reason;

  @override
  String toString() => 'ImageWorkerUnavailable: $reason';
}

/// Minimal fetch contract consumed by `WorkerImageProvider`.
abstract interface class ImageFetcher {
  Future<FetchResult> fetch(String url, {required ImageFetchPriority priority});

  /// Drops [url]'s file from the disk cache so the next fetch re-downloads it.
  void discard(String url);
}

/// Point-in-time snapshot of the image pipeline's queue and disk cache.
class ImageWorkerStatus {
  const ImageWorkerStatus({
    required this.inFlight,
    required this.queued,
    required this.diskEntries,
    required this.diskBytes,
    required this.diskMaxBytes,
  });

  final int inFlight;
  final int queued;
  final int diskEntries;
  final int diskBytes;
  final int diskMaxBytes;
}

/// Image fetch failure. [statusCode] is set for non-200 HTTP responses so the
/// UI can distinguish a permanent 404 from a retryable transport failure.
class FetchFailure implements Exception {
  const FetchFailure(this.id, this.message, {this.statusCode});

  final int id;
  final String message;
  final int? statusCode;

  bool get isPermanent => statusCode == 404;

  @override
  String toString() => statusCode == null
      ? 'FetchFailure($id): $message'
      : 'FetchFailure($id, $statusCode): $message';
}

/// Live backend driven by [ImageWorker] (in production:
/// `NativeImageWorkerBackend` over Rust `ParfaitImagePipeline` sharing one
/// process-wide `Arc<ParfaitNetworkPolicy>`).
abstract interface class ImageWorkerBackend implements ImageFetcher {
  bool get isDead;

  void Function(String host, String address)? onFastRouteLearned;
  void Function(String identity, String group, String kind)? onRouteKindLearned;
  void Function(String host)? onRouteExhausted;
  void Function(String identity, ImageRouteSample sample)? onImageRouteSample;
  void Function(String identity, String candidate, bool served)?
  onImageRouteRanges;
  void Function(String identity, ImageRouteDiscovery discovery)?
  onRouteDiscovery;
  void Function(ProvenOrigins origins)? onOriginsProven;
  void Function(String url, int received, int? total)? onProgress;
  void Function(Object error)? onDied;

  void cancelUrl(String url);
  void promoteUrl(String url);
  void watchProgress(String url, {required bool watching});
  Future<ImageWorkerStatus> status();
  Future<ImageWorkerRoutes> routeSnapshot();
  Future<File?> cachedFile(String url);
  void applyConfig(ImageWorkerConfig config);
  Future<void> dispose();
}

/// Starts a backend for [config] wired to [demand].
typedef ImageWorkerStarter =
    Future<ImageWorkerBackend> Function(
      ImageWorkerConfig config,
      ImageDemand demand,
    );

/// The app's image pipeline facade: one handle that lives as long as the app
/// and delegates image caching, scheduling, stall-hedging, range continuation,
/// and route discovery to Rust `ParfaitImagePipeline` over the shared
/// process-wide `Arc<ParfaitNetworkPolicy>` (`NET-12`).
class ImageWorker implements ImageFetcher {
  ImageWorker({
    required ImageWorkerStarter start,
    required Future<ImageWorkerConfig> Function() config,
    this.maxStarts = defaultMaxStarts,
  }) : _start = start,
       _config = config {
    demand.onHeld = (url) => _live?.promoteUrl(url);
  }

  static const defaultMaxStarts = 3;

  final ImageWorkerStarter _start;
  final Future<ImageWorkerConfig> Function() _config;
  final int maxStarts;

  /// Holders and prefetch windows driving cancel and foreground promotion.
  final demand = ImageDemand();

  void Function(String host, String address)? onFastRouteLearned;
  void Function(String identity, String group, String kind)? onRouteKindLearned;
  void Function(String host)? onRouteExhausted;
  void Function(String identity, ImageRouteSample sample)? onImageRouteSample;
  void Function(String identity, String candidate, bool served)?
  onImageRouteRanges;
  void Function(String identity, ImageRouteDiscovery discovery)?
  onRouteDiscovery;
  void Function(ProvenOrigins origins)? onOriginsProven;

  final _progressListeners = <String, Set<ImageProgressListener>>{};

  Future<ImageWorkerBackend>? _client;
  ImageWorkerBackend? _live;
  var _starts = 0;
  Object? _lastFailure;
  var _disposed = false;

  int get starts => _starts;
  ImageWorkerBackend? get live => _live;

  ImageWorkerState get state {
    if (_disposed) return ImageWorkerState.disposed;
    if (_live != null) return ImageWorkerState.running;
    if (_client != null) return ImageWorkerState.starting;
    if (_starts >= maxStarts) return ImageWorkerState.gaveUp;
    return _starts == 0 ? ImageWorkerState.idle : ImageWorkerState.stopped;
  }

  /// Diagnostics snapshot for the probe page. Never starts a cold backend.
  Future<ImageWorkerSnapshot> snapshot() async {
    final client = _live;
    ImageWorkerStatus? status;
    Object? statusFailure;
    if (client != null) {
      try {
        status = await client.status().timeout(statusTimeout);
      } on Object catch (error) {
        statusFailure = error;
      }
    }
    return ImageWorkerSnapshot(
      state: state,
      starts: _starts,
      maxStarts: maxStarts,
      lastFailure: statusFailure ?? _lastFailure,
      status: status,
    );
  }

  static const statusTimeout = Duration(seconds: 2);

  /// Route snapshot from the running backend; never starts a cold backend.
  Future<ImageWorkerRoutes> routeSnapshot() async {
    final client = _live;
    if (client == null) {
      return (
        hosts: const <String, NetworkRouteKind>{},
        images: const <ImageRouteStanding>[],
      );
    }
    return client.routeSnapshot().timeout(statusTimeout);
  }

  /// On-screen foreground fetches currently awaiting completion (`StillWork`).
  ValueListenable<int> get foregroundLoads => _foregroundLoads;
  final _foregroundLoads = ValueNotifier(0);

  @override
  Future<FetchResult> fetch(
    String url, {
    required ImageFetchPriority priority,
  }) async {
    if (priority != ImageFetchPriority.foreground || _disposed) {
      return (await _ready()).fetch(url, priority: priority);
    }
    _foregroundLoads.value++;
    try {
      return await (await _ready()).fetch(url, priority: priority);
    } finally {
      if (!_disposed) _foregroundLoads.value--;
    }
  }

  @override
  void discard(String url) => _live?.discard(url);

  /// Returns [url]'s cached file on disk or null on a miss; never fetches.
  Future<File?> cachedFile(String url) async {
    final client = await _ready();
    return client.cachedFile(url);
  }

  /// Subscribes [listener] to download progress for [url] until cancelled
  /// (`IMG-02`). Disk hits report nothing.
  void Function() watchProgress(String url, ImageProgressListener listener) {
    final listeners = _progressListeners.putIfAbsent(url, () => {});
    if (listeners.isEmpty) _live?.watchProgress(url, watching: true);
    listeners.add(listener);
    return () {
      final listeners = _progressListeners[url];
      if (listeners == null || !listeners.remove(listener)) return;
      if (listeners.isNotEmpty) return;
      _progressListeners.remove(url);
      _live?.watchProgress(url, watching: false);
    };
  }

  void _reportProgress(String url, int received, int? total) {
    final listeners = _progressListeners[url];
    if (listeners == null) return;
    for (final listener in List.of(listeners)) {
      listener(received, total);
    }
  }

  /// Pushes updated settings/policy/mirror state to the live backend.
  Future<void> configChanged() async {
    final client = _live;
    if (client == null) return;
    final config = await _config();
    if (identical(client, _live)) client.applyConfig(config);
  }

  /// Pre-initializes the native image pipeline off the first-image critical path.
  Future<void> warmUp() => _ready().then<void>((_) {}, onError: (_) {});

  Future<ImageWorkerBackend> _ready() {
    if (_disposed) {
      return Future.error(const ImageWorkerUnavailable('disposed'));
    }
    final current = _client;
    if (current != null) return current;
    if (_starts >= maxStarts) {
      return Future.error(
        ImageWorkerUnavailable('gave up after $_starts starts: $_lastFailure'),
      );
    }
    _starts++;
    return _client = _launch();
  }

  Future<ImageWorkerBackend> _launch() async {
    final ImageWorkerBackend client;
    try {
      client = await _start(await _config(), demand);
    } on Object catch (error, stack) {
      _lastFailure = error;
      _client = null;
      CrashLog.record(error, stack);
      throw error is ImageWorkerUnavailable
          ? error
          : ImageWorkerUnavailable('start failed: $error');
    }
    if (_disposed) {
      await client.dispose();
      throw const ImageWorkerUnavailable('disposed');
    }
    client
      ..onFastRouteLearned = onFastRouteLearned
      ..onRouteKindLearned = onRouteKindLearned
      ..onRouteExhausted = onRouteExhausted
      ..onImageRouteSample = onImageRouteSample
      ..onImageRouteRanges = onImageRouteRanges
      ..onRouteDiscovery = onRouteDiscovery
      ..onOriginsProven = onOriginsProven
      ..onProgress = _reportProgress
      ..onDied = (error) {
        _lastFailure = error;
        if (!identical(_live, client)) return;
        _live = null;
        _client = null;
      };
    _live = client;
    for (final url in _progressListeners.keys) {
      client.watchProgress(url, watching: true);
    }
    return client;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _foregroundLoads.dispose();
    final live = _live;
    _client = null;
    _live = null;
    await live?.dispose();
  }
}

/// Bytes of an image received so far; [total] is null when unknown.
typedef ImageProgressListener = void Function(int received, int? total);

enum ImageWorkerState { idle, starting, running, stopped, gaveUp, disposed }

/// The worker's state with its queue and disk usage when running.
class ImageWorkerSnapshot {
  const ImageWorkerSnapshot({
    required this.state,
    required this.starts,
    required this.maxStarts,
    this.lastFailure,
    this.status,
  });

  final ImageWorkerState state;
  final int starts;
  final int maxStarts;
  final Object? lastFailure;
  final ImageWorkerStatus? status;

  String describe() {
    final lines = ['image worker: ${state.name}, starts $starts/$maxStarts'];
    if (status case final status?) {
      lines
        ..add('  in flight ${status.inFlight}, queued ${status.queued}')
        ..add(
          '  disk ${status.diskEntries} files, '
          '${_megabytes(status.diskBytes)} / '
          '${_megabytes(status.diskMaxBytes)} MB',
        );
    }
    if (lastFailure case final failure?) lines.add('  last failure: $failure');
    return '${lines.join('\n')}\n';
  }

  static String _megabytes(int bytes) =>
      (bytes / (1024 * 1024)).toStringAsFixed(1);
}
