@Tags(['socket'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/core/errors/error_category.dart';
import 'package:parfait/core/image/image_demand.dart';
import 'package:parfait/core/image/image_worker.dart';
import 'package:parfait/core/image/native_image_worker_backend.dart';
import 'package:parfait/core/network/compat/image_route_score_store.dart';
import 'package:parfait/core/network/compat/image_route_scores.dart';
import 'package:parfait/core/network/compat/network_contracts.dart';
import 'package:parfait/core/network/compat/network_policy.dart';
import 'package:parfait/core/network/pixiv_headers.dart';
import 'package:parfait/core/settings/preference_keys.dart';
import 'package:parfait_native/parfait_native.dart' as native;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';

import 'helpers/image_network.dart';
import 'helpers/test_preferences.dart';
import 'helpers/waits.dart';

const _cfg = testWorkerConfig;
const _start = NativeWorkerHarness.new;
Future<HttpServer> _bind() => HttpServer.bind(InternetAddress.loopbackIPv4, 0);
Future<NativeWorkerHarness> _served() async =>
    NativeWorkerHarness.served(await _bind());

class _LoopbackRangeServer {
  _LoopbackRangeServer(
    this.inner,
    this.files, {
    this.honorRange = true,
    this.holdFirst = false,
    this.failOnceAt,
    this.firstChunkBytes,
    this.onBeforeChunk,
  }) {
    inner.autoCompress = false;
    unawaited(inner.forEach(_handle));
  }

  final HttpServer inner;
  final Map<String, Uint8List> files;
  final bool honorRange;
  bool holdFirst;
  int? failOnceAt;
  final int? firstChunkBytes;
  final Future<void> Function(String path, int chunkIndex)? onBeforeChunk;
  final ranges = <String?>[];
  final referers = <String?>[];
  final ifRanges = <String?>[];
  final targetHosts = <String?>[];
  final _held = <Completer<void>>[];

  static const _chunk = 64 * 1024;
  static final _rangePattern = RegExp(r'^bytes=(\d+)-(\d*)$');
  String get origin => 'http://127.0.0.1:${inner.port}';

  Future<void> _handle(HttpRequest req) async {
    final res = req.response..bufferOutput = false;
    ranges.add(req.headers.value('range'));
    referers.add(req.headers.value('referer'));
    ifRanges.add(req.headers.value('if-range'));
    targetHosts.add(req.headers.value('x-parfait-target-host'));

    var path = req.uri.path;
    if (path.startsWith('/__pixiv__/')) {
      final rest = path.substring('/__pixiv__/'.length);
      path = rest.contains('/') ? rest.substring(rest.indexOf('/')) : '/';
    }
    final data = files[path];
    if (data == null) {
      res.statusCode = 404;
      await res.close();
      return;
    }

    final m = _rangePattern.firstMatch(req.headers.value('range') ?? '');
    final Uint8List payload;
    if (!honorRange || m == null) {
      res
        ..statusCode = 200
        ..contentLength = data.length
        ..headers.set('etag', '"v1"');
      payload = data;
    } else {
      final start = int.parse(m.group(1)!);
      final end = m.group(2)!;
      final last = end.isEmpty
          ? data.length - 1
          : math.min(int.parse(end), data.length - 1);
      payload = Uint8List.sublistView(data, start, last + 1);
      res
        ..statusCode = 206
        ..contentLength = payload.length
        ..headers.set('content-range', 'bytes $start-$last/${data.length}')
        ..headers.set('etag', '"v1"');
    }

    if (failOnceAt case final cut? when cut < payload.length) {
      failOnceAt = null;
      final socket = await res.detachSocket();
      socket.add(Uint8List.sublistView(payload, 0, cut));
      await socket.flush();
      socket.destroy();
      return;
    }
    if (holdFirst) {
      holdFirst = false;
      final gate = Completer<void>();
      _held.add(gate);
      try {
        res.add(Uint8List.sublistView(payload, 0, 1024));
        await res.flush();
        await gate.future;
        res.add(Uint8List.sublistView(payload, 1024));
        await res.close();
      } on Object {
        // Peer cancelled stream mid-transfer.
      }
      return;
    }
    try {
      var i = 0;
      if (firstChunkBytes case final first? when first < payload.length) {
        if (onBeforeChunk != null) await onBeforeChunk!(path, 0);
        res.add(Uint8List.sublistView(payload, 0, first));
        await res.flush();
        i = first;
      }
      for (var idx = 1; i < payload.length; i += _chunk, idx++) {
        if (onBeforeChunk != null) await onBeforeChunk!(path, idx);
        res.add(
          Uint8List.sublistView(
            payload,
            i,
            math.min(i + _chunk, payload.length),
          ),
        );
        await res.flush();
      }
      await res.close();
    } on Object {
      // Peer closed connection early.
    }
  }

  Future<void> stop() async {
    for (final g in List.of(_held)) {
      if (!g.isCompleted) g.complete();
    }
    _held.clear();
    await inner.close(force: true);
  }
}

void main() {
  test('init failure reports initError instead of pretending ready', () {
    final blocker = File('${testTempDir('parfait-worker-bad-').path}/not-a-dir')
      ..createSync();
    final policy = NetworkAccessPolicy(
      mode: NetworkMode.directOnly,
      revision: const NetworkRevision(0, networkIdentity: 'test-net'),
      dohEndpoints: const [],
    );
    addTearDown(policy.dispose);
    expect(
      () => NativeImageWorkerBackend.start(
        policyReader: () => policy,
        config: testImageWorkerConfig,
        cacheDir: blocker.path,
        demand: ImageDemand(),
        requireLiveTransport: false,
      ),
      throwsA(pipelineError(native.ImagePipelineErrorKindDto.cache)),
    );
  });

  test('a fetch streams the body to disk and replies with the path', () async {
    final h = await _served();
    final r = await h.get(h.server!.url('/img/one.jpg'));
    expect(r.id, greaterThan(0));
    expect(r.bytes, onePixelPng.length);
    expect(await r.file.readAsBytes(), onePixelPng);
    expect(h.server!.referers.single, PixivHeaders.image()['Referer']);
  });

  test('a second fetch of the same URL is served from disk', () async {
    final h = await _served();
    final url = h.server!.url('/img/two.jpg');
    expect((await h.get(url)).bytes, onePixelPng.length);
    expect(await (await h.get(url)).file.readAsBytes(), onePixelPng);
    expect(h.server!.hits['/img/two.jpg'], 1);
  });

  test('a disk hit answers while every lane is busy', () async {
    final h = await _served();
    final server = h.server!;
    final url = server.url('/img/cached.jpg');
    expect((await h.get(url)).bytes, onePixelPng.length);
    final held = [
      for (var i = 0; i < 10; i++) h.get(server.url('/hold/$i.jpg')),
    ];
    await pollUntil(
      () => server.hits.keys.where((p) => p.startsWith('/hold/')).length == 8,
    );
    expect(server.hits.keys.where((p) => p.startsWith('/hold/')), hasLength(8));

    expect(
      (await h.get(url).timeout(const Duration(seconds: 2))).bytes,
      onePixelPng.length,
    );
    expect(server.hits['/img/cached.jpg'], 1);
    for (var i = 0; i < 10; i++) {
      h.backend.cancelUrl(server.url('/hold/$i.jpg'));
    }
    for (final f in held) {
      f.ignore();
    }
    server.release();
  });

  test(
    'a malformed message is reported and the worker keeps serving',
    () async {
      final h = await _served();
      expect(
        () => pipelineSync(h.backend.nativeHandle, 'bogus'),
        throwsA(
          pipelineError(
            native.ImagePipelineErrorKindDto.invalidConfig,
          ).having((e) => e.message, 'message', contains('bogus')),
        ),
      );
      expect(
        (await h.get(h.server!.url('/img/after.jpg'))).bytes,
        onePixelPng.length,
      );
    },
  );

  test('a non-200 becomes a failure carrying the status code', () async {
    final origin = serveStatus(await _bind(), 403);
    final h = _start(config: _cfg(loopback: origin));
    await expectLater(
      h.get('$origin/forbidden.jpg'),
      throwsA(
        isA<FetchFailure>().having((f) => f.statusCode, 'statusCode', 403),
      ),
    );
  });

  for (final (name, change) in [
    ('a fetch the network changed under is sent once more', true),
    ('a fetch failing on the same network fails at once', false),
  ]) {
    test(name, () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0)
        ..autoCompress = false;
      addTearDown(() => server.close(force: true));
      var requests = 0;
      final breakGate = Completer<void>();
      unawaited(
        server.forEach((req) async {
          requests++;
          if (requests == 1) {
            req.response
              ..statusCode = 200
              ..contentLength = onePixelPng.length;
            final socket = await req.response.detachSocket();
            socket.add(const [1]);
            await socket.flush();
            await breakGate.future;
            socket.destroy();
            return;
          }
          await (req.response
                ..statusCode = 200
                ..contentLength = onePixelPng.length
                ..add(onePixelPng))
              .close();
        }),
      );
      final h = _start(
        config: _cfg(loopback: 'http://127.0.0.1:${server.port}'),
      );
      final pending = h.get('https://i.pximg.net/img-master/switch.jpg');
      await pollUntil(() => requests == 1);
      if (change) h.backend.notifyNetworkChanged('other-net');
      await h.backend.routeSnapshot();
      breakGate.complete();
      if (change) {
        expect(await (await pending).file.readAsBytes(), onePixelPng);
      } else {
        await expectLater(pending, throwsA(isA<FetchFailure>()));
      }
      expect(requests, change ? 2 : 1);
    });
  }

  test('a prefetch reaches the network as one', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final backgroundFlags = <bool>[];
    unawaited(
      server.forEach((req) async {
        backgroundFlags.add(
          req.headers.value('x-parfait-background') == 'true',
        );
        await (req.response
              ..statusCode = 200
              ..contentLength = 1
              ..add(const [1]))
            .close();
      }),
    );
    final h = _start(config: _cfg(loopback: 'http://127.0.0.1:${server.port}'));
    await h.get('https://i.pximg.net/img-master/prefetch.jpg', bg: true);
    await h.get('https://i.pximg.net/img-master/visible.jpg');
    expect(backgroundFlags, [true, false]);
  });

  test(
    'route samples go back to the main isolate under their network',
    () async {
      installPreferencesForTest(InMemorySharedPreferencesAsync.empty());
      final store = ImageRouteScoreStore(preferences: SharedPreferencesAsync());
      final h = _start(
        config: _cfg(mode: 'automatic', network: 'home'),
        mode: NetworkMode.automatic,
        scoreStore: store,
      );
      h.policy.recordImageRouteSample(
        'home',
        ImageRouteSample(
          'origin',
          0.6,
          failed: false,
          at: DateTime(2026, 11, 4),
        ),
      );
      h.backend.notifyNetworkChanged('cafe');
      h.policy.recordImageRouteSample(
        'cafe',
        ImageRouteSample(
          'origin',
          1.4,
          failed: false,
          at: DateTime(2026, 11, 4),
        ),
      );
      await store.flush();

      final homeScores = await store.scoresFor('home');
      final cafeScores = await store.scoresFor('cafe');
      expect(homeScores.keys, ['origin']);
      expect(homeScores['origin']!.weight, closeTo(1.0, 0.01));
      expect(homeScores['origin']!.failureShare, 0);
      expect(cafeScores.keys, ['origin']);
      expect(cafeScores['origin']!.weight, closeTo(1.0, 0.01));
      expect(cafeScores['origin']!.failureShare, 0);
      expect(homeScores['origin']!.cost, lessThan(cafeScores['origin']!.cost));
    },
  );

  test('a cancelled queued fetch never reaches the network', () async {
    final h = await _served();
    final server = h.server!;
    final held = [
      for (var i = 0; i < 8; i++) h.get(server.url('/hold/$i.jpg')),
    ];
    await pollUntil(() => server.hits.length == 8);
    expect(server.hits.length, 8);

    final queuedUrl = server.url('/img/queued.jpg');
    final queued = h.get(queuedUrl);
    h.backend.cancelUrl(queuedUrl);
    await expectLater(queued, throwsA(isA<ImageFetchDropped>()));
    server.release();
    final results = await Future.wait(held);
    expect(server.hits.containsKey('/img/queued.jpg'), isFalse);
    expect(results.map((r) => r.bytes), everyElement(onePixelPng.length));
  });

  test('progress goes out for watched URLs only, a tenth at a time', () async {
    const chunk = 64 * 1024, size = 10 * chunk;
    const watched = 'https://i.pximg.net/img-master/watched.jpg';
    const unwatched = 'https://i.pximg.net/img-master/unwatched.jpg';
    const dropped = 'https://i.pximg.net/img-master/dropped.jpg';
    late NativeWorkerHarness h;
    final rangeServer = _LoopbackRangeServer(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      {
        '/img-master/watched.jpg': patternBytes(size),
        '/img-master/unwatched.jpg': patternBytes(size),
        '/img-master/dropped.jpg': patternBytes(size),
      },
      honorRange: false,
      firstChunkBytes: 1024,
      onBeforeChunk: (path, chunkIndex) async {
        if (path != '/img-master/watched.jpg') return;
        if (chunkIndex > 0) {
          await pollUntil(() => h.progress.length >= chunkIndex);
          pipelineSync(h.backend.nativeHandle, 'advance_clock_ms', {
            'deltaMs': 1000,
          });
        }
      },
    );
    addTearDown(rangeServer.stop);
    h = _start(
      config: _cfg(
        loopback: rangeServer.origin,
        clockMs: DateTime.utc(2026, 10, 7).millisecondsSinceEpoch,
      ),
    );
    h.backend
      ..watchProgress(watched, watching: true)
      ..watchProgress(dropped, watching: true)
      ..watchProgress(dropped, watching: false);
    final results = await Future.wait([
      for (final u in [watched, unwatched, dropped]) h.get(u),
    ]);
    expect(results.map((r) => r.bytes), everyElement(size));
    await pollUntil(() => h.progress.length >= 10);
    final progress = h.takeProgress();
    expect([for (final p in progress) p.$1], everyElement(watched));
    expect([for (final p in progress) p.$2 * 10 ~/ size].take(10), [
      for (var i = 0; i < 10; i++) i,
    ]);
    expect([for (final p in progress) p.$3], everyElement(size));
    expect((await h.get(watched)).bytes, size);
    expect(h.takeProgress(), isEmpty);
  });

  group('an original file', () {
    const original = 'https://i.pximg.net/img-original/big_p0.png';
    const path = '/img-original/big_p0.png';
    const size = 3 * (1 << 20) + 12345;

    Future<(NativeWorkerHarness, _LoopbackRangeServer)> started(
      Map<String, Uint8List> files, {
      bool honorRange = true,
      int? failOnceAt,
    }) async {
      final server = _LoopbackRangeServer(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
        files,
        honorRange: honorRange,
        failOnceAt: failOnceAt,
      );
      addTearDown(server.stop);
      return (_start(config: _cfg(loopback: server.origin)), server);
    }

    test(
      'arrives whole on one range request, its progress against the whole length',
      () async {
        final bytes = patternBytes(size);
        final (h, server) = await started({path: bytes});
        h.backend.watchProgress(original, watching: true);
        final r = await h.get(original);
        expect(r.bytes, size);
        expect(await r.file.readAsBytes(), bytes);
        expect(server.ranges, ['bytes=0-']);
        expect(server.referers, everyElement(PixivHeaders.image()['Referer']));
        expect(server.targetHosts, ['i.pximg.net']);
        await pollUntil(() => h.progress.isNotEmpty);
        final progress = h.takeProgress();
        expect(progress, isNotEmpty);
        expect(progress.map((p) => p.$3), everyElement(size));
        expect(progress.last.$2, lessThanOrEqualTo(size));
      },
    );

    test(
      'a dropped connection continues from its received byte on the same route, asking If-Range',
      () async {
        final bytes = patternBytes(size);
        final (h, server) = await started({path: bytes}, failOnceAt: 1 << 20);
        h.backend.watchProgress(original, watching: true);
        expect(await (await h.get(original)).file.readAsBytes(), bytes);
        expect(server.ranges, ['bytes=0-', 'bytes=${1 << 20}-']);
        expect(server.ifRanges.last, '"v1"');
        expect(server.targetHosts, ['i.pximg.net', 'i.pximg.net']);
      },
    );

    test('a server that ignores Range sends the whole file at once', () async {
      final bytes = patternBytes(size);
      final (h, server) = await started({path: bytes}, honorRange: false);
      expect(await (await h.get(original)).file.readAsBytes(), bytes);
      expect(server.ranges, hasLength(1));
    });

    test('a missing file fails with its status', () async {
      final (h, _) = await started(const {});
      await expectLater(
        h.get(original),
        throwsA(
          isA<FetchFailure>().having((f) => f.statusCode, 'statusCode', 404),
        ),
      );
    });
  });

  test(
    'an original nobody wants stops, and asking again starts afresh',
    () async {
      const original = 'https://i.pximg.net/img-original/big_p0.png';
      final bytes = patternBytes(1 << 20);
      final server = _LoopbackRangeServer(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
        {'/img-original/big_p0.png': bytes},
        holdFirst: true,
      );
      addTearDown(server.stop);
      final h = _start(config: _cfg(loopback: server.origin));

      final first = h.get(original);
      await pollUntil(
        () => server.ranges.length == 1 && h.dir.listSync().isNotEmpty,
      );
      h.backend.cancelUrl(original);
      await expectLater(first, throwsA(isA<ImageFetchDropped>()));
      await pollUntil(
        () => pipelineStats(h.backend.nativeHandle).inFlight == 0,
      );
      await pollUntil(() => h.dir.listSync().isEmpty);

      expect(await (await h.get(original)).file.readAsBytes(), bytes);
      expect(server.ranges, ['bytes=0-', 'bytes=0-']);
    },
  );

  test('a lookup answers from disk and never fetches', () async {
    final h = await _served();
    final url = h.server!.url('/img/cached.jpg');
    expect(await h.backend.cachedFile(url), isNull);
    expect(h.server!.hits, isEmpty);
    final fetched = await h.get(url);
    expect((await h.backend.cachedFile(url))?.path, fetched.file.path);
    expect(h.server!.hits['/img/cached.jpg'], 1);
  });

  test('a route request answers the policy\'s routes', () async {
    expect((await _start().backend.routeSnapshot()).hosts, isEmpty);
  });

  test(
    'a worker scores its image routes from its config, network by network',
    () async {
      Map<String, Object> scored(double cost) => {
        'origin': ImageRouteScore(
          cost: cost,
          weight: ImageRouteScores.maxWeight,
          failureShare: 0.5,
          at: DateTime.now(),
        ).toJson(),
      };
      installMemoryPreferences({
        PreferenceKeys.imageRouteScores: jsonEncode({
          'home': scored(0.5),
          'cafe': scored(4),
        }),
      });
      final h = _start(
        config: _cfg(mode: 'automatic', network: 'home'),
        mode: NetworkMode.automatic,
        scoreStore: ImageRouteScoreStore(preferences: SharedPreferencesAsync()),
      );
      await pumpEventQueue();
      final home = (await h.backend.routeSnapshot()).images.single;
      expect(home.cloudflare, isNull);
      expect(home.cost, closeTo(0.5, 0.01));
      expect(home.failureShare, closeTo(0.5, 0.01));

      h.policy.advanceNetworkRevision(networkIdentity: 'cafe');
      await pumpEventQueue();
      expect(
        (await h.backend.routeSnapshot()).images.single.cost,
        closeTo(4, 0.01),
      );
    },
  );

  test(
    'watch, progress, lookup, route and config messages survive the wire',
    () async {
      final h = _start(
        config: _cfg(mode: 'automatic', network: 'home'),
        mode: NetworkMode.automatic,
      );
      for (final watching in [true, false]) {
        expect(
          pipelineSync(h.backend.nativeHandle, 'watch_url', {
            'url': 'https://i.pximg.net/u.jpg',
            'watching': watching,
          })['ok'],
          isTrue,
        );
      }
      expect(
        (await pipelineAsync(h.backend.nativeHandle, 'peek_cached', {
          'url': 'https://i.pximg.net/u.jpg',
        }))['path'],
        isNull,
      );
      final routes = pipelineSync(h.backend.nativeHandle, 'route_snapshot');
      expect(routes['hosts'], isA<Map<Object?, Object?>>());
      expect(routes['images'], isA<List<Object?>>());
      expect(
        pipelineSync(h.backend.nativeHandle, 'set_image_mirror', {
          'mirrorSource': 'i.pixiv.re',
        })['extraHosts'],
        containsAll(['i.pixiv.re', 's.pixiv.re']),
      );
      final score = ImageRouteScore(
        cost: 0.5,
        weight: 3,
        failureShare: 0,
        at: DateTime(2026, 11, 4),
        servesRanges: false,
      );
      expect(
        ImageRouteScore.fromJson(score.toJson())!.toJson(),
        score.toJson(),
      );
      final standing = ImageRouteStanding.fromJson(const {
        'cloudflare': 2,
        'colo': 'HKG',
        'cost': 0.84,
        'failureShare': 0.1,
        'inUse': true,
      });
      expect(
        (standing.cloudflare, standing.colo, standing.inUse),
        (2, 'HKG', true),
      );
      const loopbackPort = 8080;
      final loopbackUrl = 'http://127.0.0.1:$loopbackPort';
      final cfgJson = _cfg(
        mode: 'automatic',
        network: 'home',
        loopback: loopbackUrl,
      ).toNativeConfigJson(h.dir.path);
      expect(
        (cfgJson['cacheDir'], cfgJson['devLoopbackOrigin']),
        (h.dir.path, loopbackUrl),
      );
    },
  );

  group('ImageProgressThrottle', () {
    late native.NativeImagePipeline pipeline;
    late int nowMs;
    setUp(() {
      pipeline = openTestNativePipeline(testTempDir('parfait-throttle-')).$2;
      nowMs = DateTime.utc(2026, 10, 7).millisecondsSinceEpoch;
    });
    List<bool> eval(List<(int, int?, int)> steps) {
      var t = nowMs;
      return (pipelineSync(pipeline, 'progress_throttle_eval', {
                'events': [
                  for (final (r, tot, d) in steps) [r, tot, t += d],
                ],
              })['reports']!
              as List)
          .cast<bool>();
    }

    test('the first bytes report at once, short of a tenth', () {
      expect(eval([(1, 1000, 0)]), [true]);
    });
    test('a further report needs a new tenth and the interval', () {
      expect(
        eval([
          (50, 1000, 0),
          (99, 1000, 500),
          (100, 1000, 0),
          (250, 1000, 50),
          (260, 1000, 50),
        ]),
        [true, false, true, false, true],
      );
    });
    test('a jump over several tenths reports once', () {
      expect(
        eval([
          (10, 1000, 0),
          (900, 1000, 100),
          (990, 1000, 100),
          (1000, 1000, 0),
        ]),
        [true, true, false, true],
      );
    });
    test('without a total only the first bytes report', () {
      expect(eval([(10, null, 0), (1 << 20, null, 1000)]), [true, false]);
    });
  });

  test(
    'devLoopbackOrigin routes fetches to loopback and rebuilds policy on mode switch',
    () async {
      final s1 = PngServer(await _bind(), autoStop: true);
      final s2 = PngServer(await _bind(), autoStop: true);
      const doh = ['https://dns.example/dns-query'];
      const blocked = {'i.pximg.net'};
      NetworkAccessPolicy mkPol(NetworkMode m) {
        final p = NetworkAccessPolicy(
          mode: m,
          revision: const NetworkRevision(0, networkIdentity: 'test-net'),
          dohEndpoints: doh,
          localNetworkBlockedHosts: blocked,
        );
        addTearDown(p.dispose);
        return p;
      }

      var active = mkPol(NetworkMode.automatic);
      final backend = NativeImageWorkerBackend.start(
        policyReader: () => active,
        config: _cfg(
          mode: 'auto',
          doh: doh,
          blocked: blocked,
          loopback: s1.origin,
        ),
        cacheDir: testTempDir('parfait-loopback-').path,
        demand: ImageDemand(),
        requireLiveTransport: false,
      );
      addTearDown(backend.dispose);

      Future<FetchResult> fetch(String u) =>
          backend.fetch(u, priority: ImageFetchPriority.foreground);
      expect(
        (await fetch(
          'https://i.pximg.net/img-master/img/loopback_1.png',
        )).bytes,
        onePixelPng.length,
      );
      expect(s1.targetHosts, ['i.pximg.net']);

      const holdPath = '/__pixiv__/i.pximg.net/hold/rebuild.png';
      final midFlight = fetch('https://i.pximg.net/hold/rebuild.png');
      await pollUntil(() => s1.hits[holdPath] == 1);
      backend.applyConfig(_cfg(mode: 'auto', doh: doh, loopback: s2.origin));
      await pollUntil(() => s2.hits[holdPath] == 1);
      s2.release();
      expect((await midFlight).bytes, onePixelPng.length);
      expect(s2.targetHosts, ['i.pximg.net']);

      expect(
        (await fetch(
          'https://i.pximg.net/img-master/img/loopback_2.png',
        )).bytes,
        onePixelPng.length,
      );
      expect(s2.targetHosts, ['i.pximg.net', 'i.pximg.net']);

      active = mkPol(NetworkMode.directOnly);
      backend.applyConfig(_cfg(mode: 'directOnly', doh: doh, blocked: blocked));
      Object? blockedErr;
      try {
        await fetch('https://i.pximg.net/img-master/img/blocked_live.png');
      } on Object catch (e) {
        blockedErr = e;
      }
      expect(
        blockedErr,
        isA<LocalNetworkBlocked>().having((e) => e.host, 'host', 'i.pximg.net'),
      );
      expect(categorizeError(blockedErr!), ErrorCategory.localNetwork);
      expect(s1.targetHosts, hasLength(2));
      expect(s2.targetHosts, hasLength(2));
    },
  );

  test(
    'sync policy dispose before applyConfig rebuilds with shared cache and retries once',
    () async {
      const blocked = {'i.pximg.net'};
      NetworkAccessPolicy mkPol({Set<String> blockedHosts = const {}}) {
        final p = NetworkAccessPolicy(
          mode: NetworkMode.directOnly,
          revision: const NetworkRevision(0, networkIdentity: 'test-net'),
          dohEndpoints: const [],
          localNetworkBlockedHosts: blockedHosts,
        );
        addTearDown(p.dispose);
        return p;
      }

      var active = mkPol();
      final backend = NativeImageWorkerBackend.start(
        policyReader: () => active,
        config: _cfg(mode: 'directOnly', doh: const []),
        cacheDir: testTempDir('parfait-sync-dispose-').path,
        demand: ImageDemand(),
        requireLiveTransport: false,
      );
      addTearDown(backend.dispose);

      // Synchronous policy replacement (ref.listen path) rebuilds immediately.
      final firstHandle = backend.nativeHandle;
      final pol2 = mkPol();
      active = pol2;
      backend.syncPolicy();
      final secondHandle = backend.nativeHandle;
      expect(identical(secondHandle, firstHandle), isFalse);

      // Sync-dispose before applyConfig/syncPolicy: _runFetch rebuilds onto pol3
      // and retries once instead of failing with ImageWorkerUnavailable.
      active = mkPol(blockedHosts: blocked);
      await pol2.dispose();
      await expectLater(
        backend.fetch(
          'https://i.pximg.net/img-master/img/after_sync_dispose.png',
          priority: ImageFetchPriority.foreground,
        ),
        throwsA(
          isA<LocalNetworkBlocked>().having(
            (e) => e.host,
            'host',
            'i.pximg.net',
          ),
        ),
      );
      expect(identical(backend.nativeHandle, secondHandle), isFalse);
      final thirdHandle = backend.nativeHandle;
      // Atomic rebuild: invalid config fails before mutating active handle/policy.
      active = mkPol();
      expect(
        () => backend.applyConfig(
          _cfg(mode: 'directOnly', doh: const [], loopback: 'https://bad.host'),
        ),
        throwsA(pipelineError(native.ImagePipelineErrorKindDto.invalidConfig)),
      );
      expect(identical(backend.nativeHandle, thirdHandle), isTrue);
      backend.syncPolicy();
      expect(identical(backend.nativeHandle, thirdHandle), isFalse);
    },
  );
}
