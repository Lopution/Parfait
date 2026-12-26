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
  /// Creates and attaches a live [NativeImageWorkerBackend] sharing the
  /// underlying `Arc<ParfaitNetworkPolicy>` from [policyReader].
  NativeImageWorkerBackend.start({
    required NetworkAccessPolicy Function() policyReader,
    required ImageWorkerConfig config,
    required String cacheDir,
    required this.demand,
    bool requireLiveTransport = true,
  }) : _policyReader = policyReader,
       _activePolicy = policyReader(),
       _config = config,
       _cacheDir = cacheDir,
       _requireLiveTransport = requireLiveTransport {
    _lastPolicyRevision = _activePolicy.revision.value;
    _pipeline = native.ParfaitImagePipelineBridge.create(
      policy: _activePolicy.nativeHandle,
      config: _config.toNativeConfigJson(_cacheDir),
    );
    _attachProgressStream();
    if (_config.deferredCacheScan) _asyncOp('wait_cache_ready');
    demand.onMaybeUnwanted = _onMaybeUnwanted;
  }

  final NetworkAccessPolicy Function() _policyReader;
  NetworkAccessPolicy _activePolicy;
  late int _lastPolicyRevision;
  ImageWorkerConfig _config;
  final String _cacheDir;
  final ImageDemand demand;
  final bool _requireLiveTransport;

  late native.NativeImagePipeline _pipeline;
  StreamSubscription<native.ImageProgressDto>? _progressSub;

  final _pending = <int, _PendingFetch>{};
  final _idsByUrl = <String, Set<int>>{};
  final _rechecks = <String, Timer>{};
  final _watchedUrls = <String>{};
  var _nextId = 1;
  var _hadNetworkActivitySinceIdle = false;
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

  bool get _liveBlocked =>
      _requireLiveTransport &&
      _config.devLoopbackOrigin == null &&
      !native.ParfaitTransport.isLiveEnabled;

  void _checkAlive() {
    if (_dead case final dead?) throw dead;
  }

  void _attachProgressStream() {
    _progressSub = native
        .imagePipelineProgressStream(pipeline: _pipeline)
        .listen(
          (e) => onProgress?.call(e.url, e.received.toInt(), e.total?.toInt()),
          onError: (Object _) {},
          cancelOnError: false,
        );
  }

  @override
  Future<FetchResult> fetch(
    String url, {
    required ImageFetchPriority priority,
  }) async {
    _checkAlive();
    if (_liveBlocked) {
      final hit = await _peekCachedEntry(url);
      if (hit != null) return FetchResult(_nextId++, File(hit.$1), hit.$2);
      throw FetchFailure(
        _nextId++,
        'ParfaitTransport.init() has not been called',
      );
    }

    final id = _nextId++;
    final completer = Completer<FetchResult>();
    final entry = (url: url, cancel: Completer<void>(), completer: completer);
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
      if (!outcome.fromCache) {
        _hadNetworkActivitySinceIdle = true;
        unawaited(_scheduleSideEffectDrain(pipeline));
      }
      _finish(
        id,
        (pending) => pending.completer.complete(
          FetchResult(id, File(outcome.path), outcome.bytes.toInt()),
        ),
      );
    } on native.ImagePipelineFfiError catch (error) {
      _hadNetworkActivitySinceIdle = true;
      unawaited(_scheduleSideEffectDrain(pipeline));
      if (error.kind == native.ImagePipelineErrorKindDto.disposed &&
          !retriedOnRebuild &&
          _dead == null &&
          !entry.cancel.isCompleted &&
          _pending.containsKey(id)) {
        if (identical(pipeline, _pipeline)) {
          try {
            syncPolicy();
          } on Object {
            // Fall through to `_finish` below so the fetch fails cleanly
            // instead of leaving its completer unresolved.
          }
        }
        if (!identical(pipeline, _pipeline)) {
          return _runFetch(id, entry, foreground, retriedOnRebuild: true);
        }
      }
      _finish(
        id,
        (pending) => pending.completer.completeError(switch (error.kind) {
          native.ImagePipelineErrorKindDto.dropped => ImageFetchDropped(
            pending.url,
          ),
          native.ImagePipelineErrorKindDto.disposed =>
            _dead ?? const ImageWorkerUnavailable('disposed'),
          native.ImagePipelineErrorKindDto.httpStatus => FetchFailure(
            id,
            error.message,
            statusCode: error.statusCode,
          ),
          native.ImagePipelineErrorKindDto.localNetworkBlocked =>
            LocalNetworkBlocked(error.message),
          _ => FetchFailure(id, error.message),
        }),
      );
    } on Object catch (error) {
      _finish(
        id,
        (pending) =>
            pending.completer.completeError(FetchFailure(id, '$error')),
      );
    }
  }

  void _notifyIdleIfDrained() {
    if (_pending.isEmpty &&
        _hadNetworkActivitySinceIdle &&
        _dead == null &&
        _config.devLoopbackOrigin == null &&
        native.ParfaitTransport.isLiveEnabled) {
      _hadNetworkActivitySinceIdle = false;
      _asyncOp('on_idle');
    }
  }

  void _finish(int id, void Function(_PendingFetch entry) complete) {
    final entry = _pending.remove(id);
    if (entry == null) return;
    final ids = _idsByUrl[entry.url];
    if (ids != null && (ids..remove(id)).isEmpty) _idsByUrl.remove(entry.url);
    _notifyIdleIfDrained();
    if (!entry.completer.isCompleted) complete(entry);
  }

  @override
  void cancelUrl(String url) {
    final ids = _idsByUrl.remove(url);
    if (ids == null) return;
    var removedAny = false;
    for (final id in ids) {
      final entry = _pending.remove(id);
      if (entry == null) continue;
      removedAny = true;
      if (!entry.cancel.isCompleted) entry.cancel.complete();
      if (!entry.completer.isCompleted) {
        entry.completer.completeError(ImageFetchDropped(url));
      }
    }
    if (removedAny) {
      _hadNetworkActivitySinceIdle = true;
      _notifyIdleIfDrained();
    }
  }

  @override
  void promoteUrl(String url) {
    if (_dead == null && _idsByUrl.containsKey(url)) {
      _sync('promote_url', {'url': url});
    }
  }

  @override
  void watchProgress(String url, {required bool watching}) {
    watching ? _watchedUrls.add(url) : _watchedUrls.remove(url);
    if (_dead == null) _sync('watch_url', {'url': url, 'watching': watching});
  }

  @override
  void discard(String url) {
    if (_dead == null) _asyncOp('evict_url', {'url': url});
  }

  @override
  Future<ImageWorkerStatus> status() async {
    _checkAlive();
    await native.ParfaitImagePipelineBridge.controlAsync(
      _pipeline,
      'wait_cache_ready',
    );
    _checkAlive();
    final res = native.ParfaitImagePipelineBridge.controlSync(
      _pipeline,
      'cache_stats',
    );
    int n(String k) => (res[k] as num).toInt();
    return ImageWorkerStatus(
      inFlight: n('inFlight'),
      queued: n('queued'),
      diskEntries: n('entryCount'),
      diskBytes: n('totalBytes'),
      diskMaxBytes: n('maxBytes'),
    );
  }

  @override
  Future<ImageWorkerRoutes> routeSnapshot() async {
    _checkAlive();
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
    _checkAlive();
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
    final latestPolicy = _policyReader();
    final needsRebuild =
        !identical(latestPolicy, _activePolicy) ||
        config.devLoopbackOrigin != previous.devLoopbackOrigin ||
        config.devLoopbackHedgeOrigin != previous.devLoopbackHedgeOrigin;
    if (needsRebuild) {
      _rebuildPipeline(latestPolicy, config);
      return;
    }
    _config = config;

    var syncedAny = false;
    if (config.effectiveMirrorSource != previous.effectiveMirrorSource) {
      _sync('set_image_mirror', {'mirrorSource': config.effectiveMirrorSource});
      syncedAny = true;
    }
    if (config.bootstrapNoSniEnabled != previous.bootstrapNoSniEnabled) {
      _sync('set_bootstrap_no_sni', {'enabled': config.bootstrapNoSniEnabled});
      syncedAny = true;
    }
    if (config.routeDiscovery case final disc?) {
      final prevDisc = previous.routeDiscovery;
      if (config.networkIdentity != previous.networkIdentity ||
          prevDisc == null ||
          !_sameDiscovery(disc, prevDisc)) {
        _sync('reseed_discovery', {
          'networkIdentity': config.networkIdentity,
          'discovery': disc.toJson(),
        });
        syncedAny = true;
      }
    }
    if (config.provenOrigins case final origins?) {
      final prevOrigins = previous.provenOrigins;
      if (prevOrigins == null || !_sameProvenOrigins(origins, prevOrigins)) {
        _sync('reseed_proven_origins', {'origins': origins.toJson()});
        syncedAny = true;
      }
    }
    final latestRev = latestPolicy.revision.value;
    if (config.networkIdentity != previous.networkIdentity ||
        latestRev != _lastPolicyRevision) {
      _lastPolicyRevision = latestRev;
      _sync('sync_network_revision');
      syncedAny = true;
    }
    if (syncedAny) _drainSideEffects(_pipeline);
  }

  static bool _sameDiscovery(ImageRouteDiscovery a, ImageRouteDiscovery b) {
    if (identical(a, b)) return true;
    if (a.lastRunAt != b.lastRunAt ||
        a.fruitless != b.fruitless ||
        a.fronts.length != b.fronts.length ||
        a.rejected.length != b.rejected.length ||
        a.colos.length != b.colos.length) {
      return false;
    }
    for (var i = 0; i < a.fronts.length; i++) {
      final af = a.fronts[i];
      final bf = b.fronts[i];
      if (af.address != bf.address ||
          af.at != bf.at ||
          af.worseSince != bf.worseSince) {
        return false;
      }
    }
    for (final MapEntry(:key, :value) in a.rejected.entries) {
      if (b.rejected[key] != value) return false;
    }
    for (final MapEntry(:key, :value) in a.colos.entries) {
      final other = b.colos[key];
      if (other == null || other.colo != value.colo || other.at != value.at) {
        return false;
      }
    }
    return true;
  }

  static bool _sameProvenOrigins(ProvenOrigins a, ProvenOrigins b) {
    if (identical(a, b)) return true;
    if (a.refreshedAt != b.refreshedAt ||
        a.addresses.length != b.addresses.length) {
      return false;
    }
    for (var i = 0; i < a.addresses.length; i++) {
      if (a.addresses[i] != b.addresses[i]) return false;
    }
    return true;
  }

  Map<String, Object?>? _sync(String op, [Map<String, Object?>? args]) =>
      _controlSyncSafe(_pipeline, op, args);

  /// Synchronously rebuilds the pipeline when the shared [NetworkAccessPolicy]
  /// instance has been replaced, closing the window before async [applyConfig].
  void syncPolicy() {
    if (_dead != null) return;
    final latest = _policyReader();
    if (!identical(latest, _activePolicy)) _rebuildPipeline(latest, _config);
  }

  void _rebuildPipeline(
    NetworkAccessPolicy nextPolicy,
    ImageWorkerConfig config,
  ) {
    final oldPipeline = _pipeline;
    final oldSub = _progressSub;
    _pipeline = native.ParfaitImagePipelineBridge.rebuildWithPolicy(
      old: oldPipeline,
      policy: nextPolicy.nativeHandle,
      config: config.toNativeConfigJson(_cacheDir),
    );
    _activePolicy = nextPolicy;
    _lastPolicyRevision = nextPolicy.revision.value;
    _config = config;
    _attachProgressStream();
    if (config.deferredCacheScan) _asyncOp('wait_cache_ready');
    for (final url in _watchedUrls) {
      _sync('watch_url', {'url': url, 'watching': true});
    }
    _drainSideEffects(oldPipeline);
    native.imagePipelineDispose(pipeline: oldPipeline);
    unawaited(oldSub?.cancel());
  }

  /// Advances or synchronizes the active network identity on the pipeline.
  void notifyNetworkChanged(
    String networkIdentity, {
    bool bindIfInitial = true,
  }) {
    if (_dead != null) return;
    final res = _sync('on_network_changed', {
      'networkIdentity': networkIdentity,
      'bindIfInitial': bindIfInitial,
    });
    if ((res?['revisionValue'] as num?)?.toInt() case final rev?) {
      _lastPolicyRevision = rev;
    }
    _drainSideEffects(_pipeline);
  }

  bool _drainingEffects = false;
  bool _drainQueued = false;

  Future<void> _scheduleSideEffectDrain(
    native.NativeImagePipeline target,
  ) async {
    if (_drainingEffects) {
      _drainQueued = true;
      return;
    }
    _drainingEffects = true;
    try {
      for (var current = target; ; current = _pipeline) {
        _drainQueued = false;
        try {
          _applySideEffects(
            await native.ParfaitImagePipelineBridge.controlAsync(
              current,
              'drain_side_effects',
            ),
          );
        } on Object catch (error) {
          _reportControlError('drain_side_effects', error);
        }
        if (!_drainQueued || _dead != null) break;
      }
    } finally {
      _drainingEffects = false;
    }
  }

  void _drainSideEffects(native.NativeImagePipeline pipeline) {
    if (_controlSyncSafe(pipeline, 'drain_side_effects') case final res?) {
      _applySideEffects(res);
    }
  }

  void _applySideEffects(Map<String, Object?> res) {
    for (final raw in res['effects'] as List? ?? const []) {
      if (raw is! Map) continue;
      String s(String k) => raw[k] as String;
      final id = raw['networkIdentity'] as String?;
      switch (raw['kind']) {
        case 'learnedFastRoute':
          onFastRouteLearned?.call(s('host'), s('address'));
        case 'learnedGroupKind':
          onRouteKindLearned?.call(id!, s('group'), s('routeKind'));
        case 'imageSample':
          onImageRouteSample?.call(
            id!,
            ImageRouteSample.fromJson((raw['sample'] as Map).cast()),
          );
        case 'imageRangeNote':
          onImageRouteRanges?.call(id!, s('candidate'), raw['served'] as bool);
        case 'imageHostExhausted':
          onRouteExhausted?.call(s('host'));
        case 'routeDiscoveryUpdated':
          onRouteDiscovery?.call(
            id!,
            ImageRouteDiscovery.fromJson(raw['discovery']),
          );
        case 'provenOriginsUpdated':
          if (ProvenOrigins.fromJson(raw['origins']) case final o?) {
            onOriginsProven?.call(o);
          }
      }
    }
  }

  void _asyncOp(String op, [Map<String, Object?>? args]) => unawaited(
    native.ParfaitImagePipelineBridge.controlAsync(
      _pipeline,
      op,
      args,
    ).then<void>((_) {}, onError: (Object e) => _reportControlError(op, e)),
  );

  Map<String, Object?>? _controlSyncSafe(
    native.NativeImagePipeline pipeline,
    String op, [
    Map<String, Object?>? args,
  ]) {
    try {
      return native.ParfaitImagePipelineBridge.controlSync(pipeline, op, args);
    } on Object catch (e) {
      _reportControlError(op, e);
      return null;
    }
  }

  static void _reportControlError(String op, Object error) {
    assert(
      error is native.ImagePipelineFfiError &&
          error.kind == native.ImagePipelineErrorKindDto.disposed,
      'Unexpected image pipeline control error ($op): $error',
    );
  }

  void _onMaybeUnwanted(String url) {
    if (!_idsByUrl.containsKey(url)) return;
    if (!demand.wants(url)) return cancelUrl(url);
    _rechecks[url] ??= Timer(releaseGrace, () {
      _rechecks.remove(url);
      if (!demand.wants(url)) cancelUrl(url);
    });
  }

  @override
  Future<void> dispose() async {
    if (_dead != null) return;
    final dead = _dead = const ImageWorkerUnavailable('disposed');
    for (final timer in _rechecks.values) {
      timer.cancel();
    }
    _rechecks.clear();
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

typedef _PendingFetch = ({
  String url,
  Completer<void> cancel,
  Completer<FetchResult> completer,
});
