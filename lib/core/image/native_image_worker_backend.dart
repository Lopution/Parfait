import 'dart:async';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:parfait_native/parfait_native.dart' as native;

import '../network/compat/image_route_discovery.dart';
import '../network/compat/image_route_scores.dart';
import '../network/compat/network_contracts.dart';
import '../network/compat/network_policy.dart';
import '../network/compat/proven_origins.dart';
import 'image_demand.dart';
import 'image_worker.dart';

/// Production [ImageWorkerBackend] backed directly by Rust's
/// `ParfaitImagePipeline` over the single shared process-wide
/// `Arc<ParfaitNetworkPolicy>` (`NET-12`) — zero Dart worker isolate, zero
/// `SendPort` protocol, and zero duplicate policy/resolver/pool state.
class NativeImageWorkerBackend implements ImageWorkerBackend {
  NativeImageWorkerBackend._({
    required NetworkAccessPolicy Function() policyReader,
    required NetworkAccessPolicy activePolicy,
    required ImageWorkerConfig config,
    required String cacheDir,
    required this.demand,
    required native.NativeImagePipeline pipeline,
    required bool requireLiveTransport,
  }) : _policyReader = policyReader,
       _activePolicy = activePolicy,
       _lastPolicyRevision = activePolicy.revision.value,
       _config = config,
       _cacheDir = cacheDir,
       _pipeline = pipeline,
       _requireLiveTransport = requireLiveTransport {
    _attachProgressStream();
    _kickDeferredScanIfNeeded(_pipeline, config);
    demand.onMaybeUnwanted = _onMaybeUnwanted;
  }

  /// Creates and attaches a live [NativeImageWorkerBackend] sharing the
  /// underlying `Arc<ParfaitNetworkPolicy>` from [policyReader].
  static NativeImageWorkerBackend start({
    required NetworkAccessPolicy Function() policyReader,
    required ImageWorkerConfig config,
    required String cacheDir,
    required ImageDemand demand,
    bool requireLiveTransport = true,
  }) {
    final policy = policyReader();
    final pipeline = native.ParfaitImagePipelineBridge.create(
      policy: policy.nativeHandle,
      config: config.toNativeConfigJson(cacheDir),
    );
    return NativeImageWorkerBackend._(
      policyReader: policyReader,
      activePolicy: policy,
      config: config,
      cacheDir: cacheDir,
      demand: demand,
      pipeline: pipeline,
      requireLiveTransport: requireLiveTransport,
    );
  }

  final NetworkAccessPolicy Function() _policyReader;
  NetworkAccessPolicy _activePolicy;
  int _lastPolicyRevision;
  ImageWorkerConfig _config;
  final String _cacheDir;
  final ImageDemand demand;
  final bool _requireLiveTransport;

  native.NativeImagePipeline _pipeline;
  StreamSubscription<native.ImageProgressDto>? _progressSub;

  final _pending = <int, _PendingFetch>{};
  final _idsByUrl = <String, Set<int>>{};
  final _rechecks = <String, Timer>{};
  final _watchedUrls = <String>{};
  var _nextId = 1;
  Object? _dead;

  @override
  void Function(String host, String address)? onFastRouteLearned;
  @override
  void Function(String identity, String group, String kind)? onRouteKindLearned;
  @override
  void Function(String host)? onRouteExhausted;
  @override
  void Function(String identity, ImageRouteSample sample)? onImageRouteSample;
  @override
  void Function(String identity, String candidate, bool served)?
  onImageRouteRanges;
  @override
  void Function(String identity, ImageRouteDiscovery discovery)?
  onRouteDiscovery;
  @override
  void Function(ProvenOrigins origins)? onOriginsProven;
  @override
  void Function(String url, int received, int? total)? onProgress;
  @override
  void Function(Object error)? onDied;

  @override
  bool get isDead => _dead != null;

  /// Exposes the underlying native pipeline handle for direct testing.
  @visibleForTesting
  native.NativeImagePipeline get nativeHandle => _pipeline;

  @visibleForTesting
  int get pendingCount => _pending.length;

  @visibleForTesting
  ImageWorkerConfig get currentConfig => _config;

  void _kickDeferredScanIfNeeded(
    native.NativeImagePipeline pipeline,
    ImageWorkerConfig config,
  ) {
    if (!config.deferredCacheScan) return;
    unawaited(
      native.ParfaitImagePipelineBridge.controlAsync(
        pipeline,
        'wait_cache_ready',
      ).then<void>((_) {}, onError: (_) {}),
    );
  }

  void _attachProgressStream() {
    _progressSub = native
        .imagePipelineProgressStream(pipeline: _pipeline)
        .listen(
          (event) {
            onProgress?.call(
              event.url,
              event.received.toInt(),
              event.total?.toInt(),
            );
          },
          onError: (Object _) {},
          cancelOnError: false,
        );
  }

  void _ensureLiveAllowed() {
    if (!_requireLiveTransport) return;
    if (_config.devLoopbackOrigin != null) return;
    if (!native.ParfaitTransport.isLiveEnabled) {
      throw StateError('ParfaitTransport.init() has not been called');
    }
  }

  @override
  Future<FetchResult> fetch(
    String url, {
    required ImageFetchPriority priority,
  }) async {
    final dead = _dead;
    if (dead != null) throw dead;

    // Guard live outbound network fetches when `ParfaitTransport.init()` has
    // not been called (e.g. FakeAsync widget tests), while still answering
    // local disk hits cleanly.
    if (_requireLiveTransport &&
        _config.devLoopbackOrigin == null &&
        !native.ParfaitTransport.isLiveEnabled) {
      final hit = await _peekCachedEntry(url);
      if (hit != null) {
        return FetchResult(_nextId++, File(hit.$1), hit.$2);
      }
      throw FetchFailure(
        _nextId++,
        'ParfaitTransport.init() has not been called',
      );
    }

    final id = _nextId++;
    final cancel = Completer<void>();
    final completer = Completer<FetchResult>();
    final entry = _PendingFetch(url: url, cancel: cancel, completer: completer);
    _pending[id] = entry;
    (_idsByUrl[url] ??= {}).add(id);

    unawaited(_runFetch(id, entry, priority == ImageFetchPriority.foreground));
    return completer.future;
  }

  Future<void> _runFetch(
    int id,
    _PendingFetch entry,
    bool foreground, {
    bool retriedOnRebuild = false,
  }) async {
    if (entry.cancel.isCompleted) return;
    final pipeline = _pipeline;
    try {
      final outcome = await native.ParfaitImagePipelineBridge.fetch(
        pipeline: pipeline,
        url: entry.url,
        foreground: foreground,
        isCancelled: entry.cancel.isCompleted,
        whenCancel: entry.cancel.future,
      );
      _drainSideEffects(pipeline);
      if (_dead == null &&
          identical(pipeline, _pipeline) &&
          _config.devLoopbackOrigin == null &&
          native.ParfaitTransport.isLiveEnabled) {
        _controlSyncSafe(pipeline, 'on_idle');
      }
      _finish(
        id,
        (pending) => pending.completer.complete(
          FetchResult(id, File(outcome.path), outcome.bytes.toInt()),
        ),
      );
    } on native.ImagePipelineFfiError catch (error) {
      _drainSideEffects(pipeline);
      if (error.kind == native.ImagePipelineErrorKindDto.disposed &&
          !retriedOnRebuild &&
          _dead == null &&
          !identical(pipeline, _pipeline) &&
          !entry.cancel.isCompleted &&
          _pending.containsKey(id)) {
        return _runFetch(id, entry, foreground, retriedOnRebuild: true);
      }
      _finish(id, (pending) {
        switch (error.kind) {
          case native.ImagePipelineErrorKindDto.dropped:
            pending.completer.completeError(ImageFetchDropped(pending.url));
          case native.ImagePipelineErrorKindDto.disposed:
            pending.completer.completeError(
              _dead ?? const ImageWorkerUnavailable('disposed'),
            );
          case native.ImagePipelineErrorKindDto.httpStatus:
            pending.completer.completeError(
              FetchFailure(id, error.message, statusCode: error.statusCode),
            );
          case native.ImagePipelineErrorKindDto.localNetworkBlocked:
            pending.completer.completeError(
              FetchFailure(id, 'local network blocked: ${error.message}'),
            );
          case native.ImagePipelineErrorKindDto.invalidConfig:
          case native.ImagePipelineErrorKindDto.cache:
          case native.ImagePipelineErrorKindDto.destinationNotAllowed:
          case native.ImagePipelineErrorKindDto.transport:
            pending.completer.completeError(FetchFailure(id, error.message));
        }
      });
    } on Object catch (error) {
      _finish(
        id,
        (pending) =>
            pending.completer.completeError(FetchFailure(id, '$error')),
      );
    }
  }

  void _finish(int id, void Function(_PendingFetch entry) complete) {
    final entry = _pending.remove(id);
    if (entry == null) return;
    final ids = _idsByUrl[entry.url];
    ids?.remove(id);
    if (ids != null && ids.isEmpty) _idsByUrl.remove(entry.url);
    if (!entry.completer.isCompleted) {
      complete(entry);
    }
  }

  @override
  void cancelUrl(String url) {
    final ids = _idsByUrl.remove(url);
    if (ids == null) return;
    for (final id in ids) {
      final entry = _pending.remove(id);
      if (entry == null) continue;
      if (!entry.cancel.isCompleted) entry.cancel.complete();
      if (!entry.completer.isCompleted) {
        entry.completer.completeError(ImageFetchDropped(url));
      }
    }
  }

  @override
  void promoteUrl(String url) {
    if (_dead != null) return;
    if (_idsByUrl.containsKey(url)) {
      _controlSyncSafe(_pipeline, 'promote_url', {'url': url});
    }
  }

  @override
  void watchProgress(String url, {required bool watching}) {
    if (watching) {
      _watchedUrls.add(url);
    } else {
      _watchedUrls.remove(url);
    }
    if (_dead != null) return;
    _controlSyncSafe(_pipeline, 'watch_url', {
      'url': url,
      'watching': watching,
    });
  }

  @override
  void discard(String url) {
    if (_dead != null) return;
    unawaited(
      native.ParfaitImagePipelineBridge.controlAsync(_pipeline, 'evict_url', {
        'url': url,
      }).then<void>((_) {}, onError: (_) {}),
    );
  }

  @override
  Future<ImageWorkerStatus> status() async {
    final dead = _dead;
    if (dead != null) throw dead;
    await native.ParfaitImagePipelineBridge.controlAsync(
      _pipeline,
      'wait_cache_ready',
    );
    if (_dead case final err?) throw err;
    final res = native.ParfaitImagePipelineBridge.controlSync(
      _pipeline,
      'cache_stats',
    );
    return ImageWorkerStatus(
      inFlight: (res['inFlight'] as num).toInt(),
      queued: (res['queued'] as num).toInt(),
      diskEntries: (res['entryCount'] as num).toInt(),
      diskBytes: (res['totalBytes'] as num).toInt(),
      diskMaxBytes: (res['maxBytes'] as num).toInt(),
    );
  }

  @override
  Future<ImageWorkerRoutes> routeSnapshot() async {
    final dead = _dead;
    if (dead != null) throw dead;
    final res = native.ParfaitImagePipelineBridge.controlSync(
      _pipeline,
      'route_snapshot',
    );
    final rawHosts = (res['hosts'] as Map? ?? const {}).cast<String, Object?>();
    final rawImages = res['images'] as List? ?? const [];
    return (
      hosts: {
        for (final MapEntry(:key, :value) in rawHosts.entries)
          key: NetworkRouteKind.values.byName(value! as String),
      },
      images: [
        for (final item in rawImages)
          ImageRouteStanding.fromJson((item as Map).cast<String, Object?>()),
      ],
    );
  }

  @override
  Future<File?> cachedFile(String url) async {
    final dead = _dead;
    if (dead != null) throw dead;
    final hit = await _peekCachedEntry(url);
    return hit == null ? null : File(hit.$1);
  }

  Future<(String, int)?> _peekCachedEntry(String url) async {
    final res = await native.ParfaitImagePipelineBridge.controlAsync(
      _pipeline,
      'peek_cached',
      {'url': url, 'awaitMtime': false},
    );
    final path = res['path'] as String?;
    final bytes = (res['bytes'] as num?)?.toInt();
    if (path == null || bytes == null) return null;
    return (path, bytes);
  }

  @override
  void applyConfig(ImageWorkerConfig config) {
    if (_dead != null) return;
    final previous = _config;
    _config = config;
    final latestPolicy = _policyReader();
    final needsRebuild =
        !identical(latestPolicy, _activePolicy) ||
        config.devLoopbackOrigin != previous.devLoopbackOrigin ||
        config.devLoopbackHedgeOrigin != previous.devLoopbackHedgeOrigin;
    if (needsRebuild) {
      _rebuildPipeline(latestPolicy, config);
      return;
    }

    _controlSyncSafe(_pipeline, 'set_image_mirror', {
      'mirrorSource': config.effectiveMirrorSource,
    });
    _controlSyncSafe(_pipeline, 'set_bootstrap_no_sni', {
      'enabled': config.bootstrapNoSniEnabled,
    });
    if (config.routeDiscovery case final disc?) {
      _controlSyncSafe(_pipeline, 'reseed_discovery', {
        'networkIdentity': config.networkIdentity,
        'discovery': disc.toJson(),
      });
    }
    if (config.provenOrigins case final origins?) {
      _controlSyncSafe(_pipeline, 'reseed_proven_origins', {
        'origins': origins.toJson(),
      });
    }
    final latestRev = latestPolicy.revision.value;
    if (config.networkIdentity != previous.networkIdentity ||
        latestRev != _lastPolicyRevision) {
      _lastPolicyRevision = latestRev;
      _controlSyncSafe(_pipeline, 'sync_network_revision');
    }
    _drainSideEffects(_pipeline);
  }

  void _rebuildPipeline(
    NetworkAccessPolicy nextPolicy,
    ImageWorkerConfig config,
  ) {
    final oldPipeline = _pipeline;
    final oldSub = _progressSub;
    _progressSub = null;
    final nextPipeline = native.ParfaitImagePipelineBridge.create(
      policy: nextPolicy.nativeHandle,
      config: config.toNativeConfigJson(_cacheDir),
    );
    _activePolicy = nextPolicy;
    _lastPolicyRevision = nextPolicy.revision.value;
    _pipeline = nextPipeline;
    _attachProgressStream();
    _kickDeferredScanIfNeeded(_pipeline, config);
    for (final url in _watchedUrls) {
      _controlSyncSafe(_pipeline, 'watch_url', {'url': url, 'watching': true});
    }
    _drainSideEffects(oldPipeline);
    native.imagePipelineDispose(pipeline: oldPipeline);
    if (oldSub != null) unawaited(oldSub.cancel());
  }

  /// Explicitly drains any accumulated Rust side-effects into the registered
  /// main-isolate persistence callbacks (`NET-12`).
  void drainSideEffects() {
    if (_dead == null) _drainSideEffects(_pipeline);
  }

  /// Advances or synchronizes the active network identity on the pipeline.
  void notifyNetworkChanged(
    String networkIdentity, {
    bool bindIfInitial = true,
  }) {
    if (_dead != null) return;
    final res = _controlSyncSafe(_pipeline, 'on_network_changed', {
      'networkIdentity': networkIdentity,
      'bindIfInitial': bindIfInitial,
    });
    final rev = (res?['revisionValue'] as num?)?.toInt();
    if (rev != null) _lastPolicyRevision = rev;
    _drainSideEffects(_pipeline);
  }

  /// Nudges Rust idle front-discovery and origin-refresh work when live
  /// transport is active.
  void notifyIdle() {
    if (_dead != null) return;
    _ensureLiveAllowed();
    _controlSyncSafe(_pipeline, 'on_idle');
    _drainSideEffects(_pipeline);
  }

  void _drainSideEffects(native.NativeImagePipeline pipeline) {
    try {
      final res = native.ParfaitImagePipelineBridge.controlSync(
        pipeline,
        'drain_side_effects',
      );
      final effects = res['effects'] as List? ?? const [];
      for (final raw in effects) {
        if (raw is! Map) continue;
        switch (raw['kind']) {
          case 'learnedFastRoute':
            onFastRouteLearned?.call(
              raw['host'] as String,
              raw['address'] as String,
            );
          case 'learnedGroupKind':
            onRouteKindLearned?.call(
              raw['networkIdentity'] as String,
              raw['group'] as String,
              raw['routeKind'] as String,
            );
          case 'imageSample':
            onImageRouteSample?.call(
              raw['networkIdentity'] as String,
              ImageRouteSample.fromJson(
                (raw['sample'] as Map).cast<String, Object?>(),
              ),
            );
          case 'imageRangeNote':
            onImageRouteRanges?.call(
              raw['networkIdentity'] as String,
              raw['candidate'] as String,
              raw['served'] as bool,
            );
          case 'imageHostExhausted':
            onRouteExhausted?.call(raw['host'] as String);
          case 'routeDiscoveryUpdated':
            onRouteDiscovery?.call(
              raw['networkIdentity'] as String,
              ImageRouteDiscovery.fromJson(raw['discovery']),
            );
          case 'provenOriginsUpdated':
            final origins = ProvenOrigins.fromJson(raw['origins']);
            if (origins != null) onOriginsProven?.call(origins);
        }
      }
    } on Object {
      // Ignore drain errors on an already-disposed pipeline.
    }
  }

  Map<String, Object?>? _controlSyncSafe(
    native.NativeImagePipeline pipeline,
    String op, [
    Map<String, Object?>? args,
  ]) {
    try {
      return native.ParfaitImagePipelineBridge.controlSync(pipeline, op, args);
    } on Object {
      // Disposed pipeline ignores late control calls.
      return null;
    }
  }

  void _onMaybeUnwanted(String url) {
    if (!_idsByUrl.containsKey(url)) return;
    if (!demand.wants(url)) {
      cancelUrl(url);
      return;
    }
    _rechecks[url] ??= Timer(releaseGrace, () {
      _rechecks.remove(url);
      if (!demand.wants(url)) cancelUrl(url);
    });
  }

  void _cancelRechecks() {
    for (final timer in _rechecks.values) {
      timer.cancel();
    }
    _rechecks.clear();
  }

  @override
  Future<void> dispose() async {
    if (_dead != null) return;
    final dead = _dead = const ImageWorkerUnavailable('disposed');
    _cancelRechecks();
    for (final entry in _pending.values) {
      if (!entry.cancel.isCompleted) entry.cancel.complete();
      if (!entry.completer.isCompleted) entry.completer.completeError(dead);
    }
    _pending.clear();
    _idsByUrl.clear();
    if (identical(demand.onMaybeUnwanted, _onMaybeUnwanted)) {
      demand.onMaybeUnwanted = null;
    }
    _drainSideEffects(_pipeline);
    // Explicitly does NOT dispose `_activePolicy`, which is shared process-wide.
    native.imagePipelineDispose(pipeline: _pipeline);
    await _progressSub?.cancel();
    _progressSub = null;
  }
}

class _PendingFetch {
  _PendingFetch({
    required this.url,
    required this.cancel,
    required this.completer,
  });

  final String url;
  final Completer<void> cancel;
  final Completer<FetchResult> completer;
}
