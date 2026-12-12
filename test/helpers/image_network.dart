import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:parfait/core/image/image_demand.dart';
import 'package:parfait/core/image/image_worker.dart';
import 'package:parfait/core/image/image_worker_providers.dart';
import 'package:parfait/core/image/native_image_worker_backend.dart';
import 'package:parfait/core/network/compat/image_route_discovery.dart';
import 'package:parfait/core/network/compat/image_route_score_store.dart';
import 'package:parfait/core/network/compat/image_route_scores.dart';
import 'package:parfait/core/network/compat/network_contracts.dart';
import 'package:parfait/core/network/compat/network_policy.dart';
import 'package:parfait/core/network/compat/proven_origins.dart';
import 'package:parfait_native/parfait_native.dart' as native;

import 'waits.dart';

class HeldBodyClient extends http.BaseClient {
  HeldBodyClient({this.respond});
  final http.StreamedResponse? Function(http.BaseRequest request)? respond;
  final requests = <http.BaseRequest>[];
  final bodies = <StreamController<List<int>>>[];
  List<String> get urls => [for (final r in requests) r.url.toString()];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    if (respond?.call(request) case final canned?) return canned;
    final body = StreamController<List<int>>();
    bodies.add(body);
    return http.StreamedResponse(body.stream, 200, request: request);
  }

  Future<void> closeAll() async {
    for (final b in List.of(bodies)) {
      if (!b.isClosed) await b.close();
    }
  }
}

Uint8List patternBytes(int size) =>
    Uint8List.fromList([for (var i = 0; i < size; i++) i * 31 % 251]);

Future<void> unmountPastReleaseGrace(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(releaseGrace);
}

final onePixelPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

String serveStatus(HttpServer s, int status) {
  addTearDown(() => s.close(force: true));
  unawaited(s.forEach((r) => (r.response..statusCode = status).close()));
  return 'http://127.0.0.1:${s.port}';
}

class PngServer {
  PngServer(this.inner, {bool autoStop = false}) {
    if (autoStop) addTearDown(stop);
    inner.autoCompress = false;
    unawaited(
      inner.forEach((req) async {
        final path = req.uri.path;
        hits[path] = (hits[path] ?? 0) + 1;
        referers.add(req.headers.value('referer') ?? '');
        targetHosts.add(req.headers.value('x-parfait-target-host'));
        if (path.contains('/hold/')) {
          _held[path] = req.response;
          return;
        }
        await _answer(req.response);
      }),
    );
  }

  final HttpServer inner;
  final hits = <String, int>{};
  final referers = <String>[];
  final targetHosts = <String?>[];
  final _held = <String, HttpResponse>{};
  String get origin => 'http://127.0.0.1:${inner.port}';
  String url(String path) => '$origin$path';
  void releasePath(String path) => unawaited(_answer(_held.remove(path)!));
  void release() {
    for (final r in _held.values) {
      unawaited(_answer(r));
    }
    _held.clear();
  }

  Future<void> stop() async {
    release();
    await inner.close(force: true);
  }

  Future<void> _answer(HttpResponse r) =>
      (r
            ..contentLength = onePixelPng.length
            ..add(onePixelPng))
          .close();
}

class GatedHttpRequest {
  GatedHttpRequest(this.path, this._res);
  final String path;
  final HttpResponse _res;
  final _done = Completer<void>();
  var _headersSent = false;
  var _closed = false;
  Future<void> get done => _done.future;

  Future<void> answer({int status = 200, int? length = 4}) async {
    if (_headersSent || _closed) return;
    _headersSent = true;
    _res.statusCode = status;
    if (length != null) {
      _res.contentLength = length;
    } else {
      _res.headers.chunkedTransferEncoding = true;
    }
    await _safe(_res.flush);
  }

  Future<void> send(List<int> bytes) =>
      _closed ? Future.value() : _safe(() => (_res..add(bytes)).flush());

  Future<void> finish([List<int>? tail]) async {
    if (_closed) return;
    _closed = true;
    await _safe(() {
      if (tail != null) {
        if (!_headersSent) {
          _res
            ..statusCode = 200
            ..contentLength = tail.length;
        }
        _res.add(tail);
      }
      return _res.close();
    });
    if (!_done.isCompleted) _done.complete();
  }

  Future<void> abortSocket() async {
    if (_closed) return;
    _closed = true;
    await _safe(
      () async => (await _res.detachSocket(writeHeaders: false)).destroy(),
    );
    if (!_done.isCompleted) _done.complete();
  }

  static Future<void> _safe(Future<void> Function() fn) async {
    try {
      await fn();
    } on Object {
      // Loopback peer may close before flush/close completes.
    }
  }
}

class LoopbackGateServer {
  LoopbackGateServer(
    this.inner, {
    this.sendInitialByte = false,
    this.initialContentLength,
  }) {
    addTearDown(close);
    inner.autoCompress = false;
    unawaited(
      inner.forEach((request) async {
        request.response.bufferOutput = false;
        final req = GatedHttpRequest(request.uri.path, request.response);
        (requests[req.path] ??= []).add(req);
        started.add(req.path);
        if (sendInitialByte) {
          await req.answer(length: initialContentLength);
          await req.send(const [1]);
        }
        await req.done;
      }),
    );
  }

  final HttpServer inner;
  final bool sendInitialByte;
  final int? initialContentLength;
  final requests = <String, List<GatedHttpRequest>>{};
  final started = <String>[];
  String get origin => 'http://127.0.0.1:${inner.port}';
  String url(String path) => '$origin$path';
  GatedHttpRequest latest(String path) => requests[path]!.last;

  Future<void> finish(String path, [List<int> body = const [1, 2, 3, 4]]) =>
      _pop(path).finish(body);

  Future<void> fail(String path, {int status = 500}) async {
    final req = _pop(path);
    await req.answer(status: status, length: 0);
    await req.finish();
  }

  GatedHttpRequest _pop(String path) {
    final list = requests[path]!;
    final req = list.removeLast();
    if (list.isEmpty) requests.remove(path);
    return req;
  }

  Future<void> close() async {
    for (final list in requests.values) {
      for (final req in list) {
        await req.finish();
      }
    }
    requests.clear();
    await inner.close(force: true);
  }
}

NetworkAccessPolicy _testPolicy(
  ImageWorkerConfig c,
  NetworkMode mode, [
  ImageRouteScoreStore? scoreStore,
]) => NetworkAccessPolicy(
  mode: mode,
  revision: NetworkRevision(0, networkIdentity: c.networkIdentity),
  dohEndpoints: c.dohEndpoints,
  echFrontHost: c.echFrontHost,
  bootstrapNoSniEnabled: c.bootstrapNoSniEnabled,
  imageRouteScoreStore: scoreStore,
);

/// Shared harness driving a real [NativeImageWorkerBackend] over one
/// [NetworkAccessPolicy] for client/host integration tests.
class NativeWorkerHarness {
  NativeWorkerHarness({
    Directory? dir,
    ImageWorkerConfig config = testImageWorkerConfig,
    NetworkMode mode = NetworkMode.directOnly,
    ImageRouteScoreStore? scoreStore,
    this.server,
  }) : dir = dir ?? testTempDir('parfait-worker-') {
    policy = _testPolicy(config, mode, scoreStore);
    backend = NativeImageWorkerBackend.start(
      policyReader: () => policy,
      config: config,
      cacheDir: this.dir.path,
      demand: demand,
      requireLiveTransport: false,
    )..onProgress = (u, r, t) => progress.add((u, r, t));
    addTearDown(stop);
  }

  factory NativeWorkerHarness.served(HttpServer inner) {
    final server = PngServer(inner);
    return NativeWorkerHarness(
      config: testWorkerConfig(loopback: server.origin),
      server: server,
    );
  }

  final Directory dir;
  final demand = ImageDemand();
  late final NetworkAccessPolicy policy;
  late final NativeImageWorkerBackend backend;
  final PngServer? server;
  final progress = <(String, int, int?)>[];

  Future<FetchResult> fetch(
    String url, {
    ImageFetchPriority priority = ImageFetchPriority.foreground,
  }) => backend.fetch(url, priority: priority);

  Future<FetchResult> get(String url, {bool bg = false}) => fetch(
    url,
    priority: bg
        ? ImageFetchPriority.background
        : ImageFetchPriority.foreground,
  );

  List<(String, int, int?)> takeProgress() {
    final copy = List.of(progress);
    progress.clear();
    return copy;
  }

  Future<void> stop() async {
    await server?.stop();
    await backend.dispose();
    await policy.dispose();
  }
}

ImageWorkerConfig testWorkerConfig({
  String mode = 'directOnly',
  String network = 'test-net',
  List<String> doh = const [],
  Set<String> blocked = const {},
  String? loopback,
  int? clockMs,
}) => ImageWorkerConfig(
  imageSource: 'i.pximg.net',
  mode: mode,
  networkIdentity: network,
  echFrontHost: 'cloudflare-ech.com',
  dohEndpoints: doh,
  bootstrapNoSniEnabled: true,
  localNetworkBlockedHosts: blocked,
  deferredCacheScan: false,
  devLoopbackOrigin: loopback,
  initialClockMs: clockMs,
);

const testImageWorkerConfig = ImageWorkerConfig(
  imageSource: 'i.pximg.net',
  mode: 'directOnly',
  networkIdentity: 'test-net',
  echFrontHost: 'cloudflare-ech.com',
  dohEndpoints: [],
  bootstrapNoSniEnabled: true,
  deferredCacheScan: false,
);

(NetworkAccessPolicy, native.NativeImagePipeline) openTestNativePipeline(
  Directory dir, {
  ImageWorkerConfig config = testImageWorkerConfig,
  NetworkMode mode = NetworkMode.directOnly,
  Map<String, Object?> overrides = const {},
}) {
  final policy = _testPolicy(config, mode);
  final pipeline = native.ParfaitImagePipelineBridge.create(
    policy: policy.nativeHandle,
    config: {...config.toNativeConfigJson(dir.path), ...overrides},
  );
  addTearDown(() {
    native.imagePipelineDispose(pipeline: pipeline);
    unawaited(policy.dispose());
  });
  return (policy, pipeline);
}

Map<String, Object?> pipelineSync(
  native.NativeImagePipeline p,
  String op, [
  Map<String, Object?>? args,
]) => native.ParfaitImagePipelineBridge.controlSync(p, op, args);

Future<Map<String, Object?>> pipelineAsync(
  native.NativeImagePipeline p,
  String op, [
  Map<String, Object?>? args,
]) => native.ParfaitImagePipelineBridge.controlAsync(p, op, args);

({int entryCount, int totalBytes, int inFlight, int queued, int hedgesInUse})
pipelineStats(native.NativeImagePipeline p) {
  final r = pipelineSync(p, 'cache_stats');
  int i(String k) => (r[k]! as num).toInt();
  return (
    entryCount: i('entryCount'),
    totalBytes: i('totalBytes'),
    inFlight: i('inFlight'),
    queued: i('queued'),
    hedgesInUse: i('hedgesInUse'),
  );
}

TypeMatcher<native.ImagePipelineFfiError> pipelineError(
  native.ImagePipelineErrorKindDto kind, {
  int? statusCode,
}) {
  final m = isA<native.ImagePipelineFfiError>().having(
    (e) => e.kind,
    'kind',
    kind,
  );
  return statusCode == null
      ? m
      : m.having((e) => e.statusCode, 'statusCode', statusCode);
}

abstract class _TestBackendBase implements ImageWorkerBackend {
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
  Object? _dead;
  @override
  bool get isDead => _dead != null;
  @override
  void cancelUrl(String url) {}
  @override
  void promoteUrl(String url) {}
  @override
  void watchProgress(String url, {required bool watching}) {}
  @override
  void discard(String url) {}
  @override
  void applyConfig(ImageWorkerConfig config) {}
  @override
  Future<ImageWorkerStatus> status() => _dead != null
      ? Future.error(_dead!)
      : Future.value(
          const ImageWorkerStatus(
            inFlight: 0,
            queued: 0,
            diskEntries: 0,
            diskBytes: 0,
            diskMaxBytes: defaultImageCacheMaxBytes,
          ),
        );
  @override
  Future<ImageWorkerRoutes> routeSnapshot() => _dead != null
      ? Future.error(_dead!)
      : Future.value((
          hosts: const <String, NetworkRouteKind>{},
          images: const <ImageRouteStanding>[],
        ));
  @override
  Future<File?> cachedFile(String url) =>
      _dead != null ? Future.error(_dead!) : Future.value(null);
  @override
  Future<void> dispose() async =>
      _dead ??= const ImageWorkerUnavailable('disposed');
}

class _HttpClientImageBackend extends _TestBackendBase {
  _HttpClientImageBackend(
    this.client,
    this.demand,
    this.dir,
    this.config, {
    this.dieOnFirstFetch = false,
    this.onConfigApplied,
  }) {
    demand.onMaybeUnwanted = _onMaybeUnwanted;
  }

  final http.Client client;
  final ImageDemand demand;
  final Directory dir;
  ImageWorkerConfig config;
  final bool dieOnFirstFetch;
  final void Function(ImageWorkerConfig config)? onConfigApplied;
  final _active = [0, 0];
  final _queues = [Queue<_QueuedFlight>(), Queue<_QueuedFlight>()];
  final _flights = <String, _QueuedFlight>{};
  final _cache = <String, (File, int)>{};
  final _rechecks = <String, Timer>{};
  final _watched = <String>{};
  var _nextId = 1;

  @override
  Future<FetchResult> fetch(
    String url, {
    required ImageFetchPriority priority,
  }) async {
    if (_dead case final dead?) throw dead;
    if (dieOnFirstFetch) {
      const dead = ImageWorkerUnavailable('backend exited');
      _dead = dead;
      onDied?.call(dead);
      throw dead;
    }
    final id = _nextId++;
    if (_cache[url] case final hit? when hit.$1.existsSync()) {
      return FetchResult(id, hit.$1, hit.$2);
    }
    final c = Completer<FetchResult>();
    if (_flights[url] case final existing?) {
      existing.waiters.add((id, c));
      if (priority == ImageFetchPriority.foreground &&
          !existing.streaming &&
          !existing.fg) {
        promoteUrl(url);
      }
      return c.future;
    }
    final f = _QueuedFlight(url, priority == ImageFetchPriority.foreground)
      ..waiters.add((id, c));
    _flights[url] = f;
    _admit(f);
    return c.future;
  }

  void _admit(_QueuedFlight f) {
    final lane = f.fg ? 0 : 1;
    if (_active[lane] < (f.fg ? 8 : 2)) {
      _active[lane]++;
      unawaited(_run(f, lane));
    } else {
      _queues[lane].add(f);
    }
  }

  Future<void> _run(_QueuedFlight f, int lane) async {
    f.streaming = true;
    try {
      final resp = await client.send(http.Request('GET', Uri.parse(f.url)));
      if (resp.statusCode != 200) {
        await resp.stream.drain<void>();
        throw FetchFailure(
          f.waiters.first.$1,
          'HTTP ${resp.statusCode}',
          statusCode: resp.statusCode,
        );
      }
      final b = BytesBuilder(copy: false);
      await for (final chunk in resp.stream) {
        b.add(chunk);
        if (_watched.contains(f.url)) {
          onProgress?.call(f.url, b.length, resp.contentLength);
        }
      }
      final data = b.takeBytes();
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final file = File('${dir.path}/img_${f.url.hashCode & 0x7fffffff}.bin')
        ..writeAsBytesSync(data);
      _cache[f.url] = (file, data.length);
      _finish(f, (id, c) => c.complete(FetchResult(id, file, data.length)));
    } on Object catch (e) {
      _finish(
        f,
        (id, c) => c.completeError(
          e is FetchFailure || e is LocalNetworkBlocked
              ? e
              : FetchFailure(id, '$e'),
        ),
      );
    } finally {
      _flights.remove(f.url);
      final q = _queues[lane];
      while (q.isNotEmpty && q.first.dropped) {
        q.removeFirst();
      }
      if (q.isNotEmpty) {
        unawaited(_run(q.removeFirst(), lane));
      } else {
        _active[lane]--;
      }
    }
  }

  void _finish(
    _QueuedFlight f,
    void Function(int id, Completer<FetchResult> c) fn,
  ) {
    for (final (id, c) in List.of(f.waiters)) {
      if (!c.isCompleted) fn(id, c);
    }
    f.waiters.clear();
  }

  @override
  void cancelUrl(String url) {
    final f = _flights[url];
    if (f == null) return;
    _finish(f, (_, c) => c.completeError(ImageFetchDropped(url)));
    if (!f.streaming) {
      f.dropped = true;
      _flights.remove(url);
      _queues[0].remove(f);
      _queues[1].remove(f);
    }
  }

  @override
  void promoteUrl(String url) {
    final f = _flights[url];
    if (f != null && !f.streaming && !f.fg && _queues[1].remove(f)) {
      f.fg = true;
      _admit(f);
    }
  }

  @override
  void watchProgress(String url, {required bool watching}) =>
      watching ? _watched.add(url) : _watched.remove(url);

  @override
  void discard(String url) {
    final e = _cache.remove(url);
    if (e != null && e.$1.existsSync()) e.$1.deleteSync();
  }

  @override
  Future<ImageWorkerStatus> status() async => _dead != null
      ? Future.error(_dead!)
      : ImageWorkerStatus(
          inFlight: _active[0] + _active[1],
          queued: _queues[0].length + _queues[1].length,
          diskEntries: _cache.length,
          diskBytes: _cache.values.fold(0, (s, e) => s + e.$2),
          diskMaxBytes: config.maxCacheBytes,
        );

  @override
  Future<File?> cachedFile(String url) async {
    if (_dead case final dead?) throw dead;
    final hit = _cache[url];
    return hit != null && hit.$1.existsSync() ? hit.$1 : null;
  }

  @override
  void applyConfig(ImageWorkerConfig next) {
    config = next;
    onConfigApplied?.call(next);
  }

  void _onMaybeUnwanted(String url) {
    if (_flights[url]?.waiters.isEmpty ?? true) return;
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
    for (final t in _rechecks.values) {
      t.cancel();
    }
    for (final f in List.of(_flights.values)) {
      _finish(f, (_, c) => c.completeError(dead));
    }
    _rechecks.clear();
    _queues[0].clear();
    _queues[1].clear();
    _flights.clear();
    if (identical(demand.onMaybeUnwanted, _onMaybeUnwanted)) {
      demand.onMaybeUnwanted = null;
    }
    client.close();
  }
}

class _QueuedFlight {
  _QueuedFlight(this.url, this.fg);
  final String url;
  bool fg;
  var streaming = false;
  var dropped = false;
  final waiters = <(int, Completer<FetchResult>)>[];
}

ImageWorkerBackend inProcessImageBackend({
  required Directory dir,
  required ImageWorkerConfig config,
  required ImageDemand demand,
  required http.Client Function() fetchClient,
  bool dieOnFirstFetch = false,
  void Function(ImageWorkerConfig config)? onConfigApplied,
}) => _HttpClientImageBackend(
  fetchClient(),
  demand,
  dir,
  config,
  dieOnFirstFetch: dieOnFirstFetch,
  onConfigApplied: onConfigApplied,
);

ImageWorker inProcessImageWorker(http.Client Function() fetchClient) {
  final dir = Directory.systemTemp.createTempSync('parfait-worker-');
  final worker = ImageWorker(
    config: () async => testImageWorkerConfig,
    start: (config, demand) async => inProcessImageBackend(
      dir: dir,
      config: config,
      demand: demand,
      fetchClient: fetchClient,
    ),
  );
  addTearDown(() {
    unawaited(worker.dispose());
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return worker;
}

class _RouteReportBackend extends _TestBackendBase {
  _RouteReportBackend(this.routes, this.images);
  final Map<String, NetworkRouteKind> routes;
  final List<ImageRouteStanding> images;
  @override
  Future<FetchResult> fetch(
    String url, {
    required ImageFetchPriority priority,
  }) => _dead != null ? Future.error(_dead!) : Completer<FetchResult>().future;
  @override
  Future<ImageWorkerRoutes> routeSnapshot() => _dead != null
      ? Future.error(_dead!)
      : Future.value((hosts: routes, images: images));
}

Future<ImageWorkerBackend> scriptedImageWorkerClient(
  ImageDemand demand, {
  Map<String, String> routes = const {},
  List<ImageRouteStanding> images = const [],
}) async => _RouteReportBackend({
  for (final e in routes.entries)
    e.key: NetworkRouteKind.values.byName(e.value),
}, images);

const testImageRouteStandings = [
  ImageRouteStanding(
    cloudflare: 2,
    colo: 'HKG',
    cost: 0.84,
    failureShare: 0.1,
    inUse: true,
  ),
  ImageRouteStanding(cost: 3, failureShare: 0.5, inUse: false),
];

Future<ImageWorker> routedImageWorker(
  WidgetTester tester, {
  Map<String, String> routes = const {'i.pixiv.re': 'noSni'},
}) async {
  final worker = ImageWorker(
    start: (_, demand) => scriptedImageWorkerClient(
      demand,
      routes: routes,
      images: testImageRouteStandings,
    ),
    config: () async => testImageWorkerConfig,
  );
  await tester.runAsync(
    () => worker.cachedFile('https://i.pximg.net/img-master/a.jpg'),
  );
  addTearDown(() => tester.runAsync(worker.dispose));
  return worker;
}

ImageWorker stalledImageWorker() {
  final worker = ImageWorker(
    start: (_, _) => Completer<ImageWorkerBackend>().future,
    config: () async => testImageWorkerConfig,
  );
  addTearDown(worker.dispose);
  return worker;
}

Widget withStalledImages(Widget child) => ProviderScope(
  overrides: [imageWorkerProvider.overrideWithValue(stalledImageWorker())],
  child: child,
);

Future<ui.Image> firstFrame(ImageProvider provider) {
  ImageInfo? frame;
  addTearDown(() => frame?.dispose());
  final done = Completer<ui.Image>();
  final stream = provider.resolve(ImageConfiguration.empty);
  late final ImageStreamListener listener;
  listener = ImageStreamListener((info, _) {
    stream.removeListener(listener);
    frame = info;
    done.complete(info.image);
  }, onError: done.completeError);
  stream.addListener(listener);
  return done.future;
}
