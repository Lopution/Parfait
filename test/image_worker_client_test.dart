@Tags(['socket'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parfait/core/image/image_demand.dart';
import 'package:parfait/core/image/image_worker.dart';
import 'package:parfait/core/image/native_image_worker_backend.dart';
import 'package:parfait/core/image/worker_image_provider.dart';
import 'package:parfait/core/logging/crash_log.dart';
import 'package:parfait/core/network/compat/network_contracts.dart';
import 'package:parfait/core/network/compat/network_policy.dart';

import 'helpers/image_network.dart';
import 'helpers/waits.dart';

Future<HttpServer> _bind() => HttpServer.bind(InternetAddress.loopbackIPv4, 0);
Future<NativeWorkerHarness> _served() async =>
    NativeWorkerHarness.served(await _bind());

void main() {
  // The folded testWidgets case below initializes TestWidgetsFlutterBinding,
  // which installs a mock HttpOverrides answering 400 for everything. Reset it
  // per case so real loopback HttpServer tests connect normally.
  HttpOverrides? previousOverrides;
  setUp(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });
  tearDown(() => HttpOverrides.global = previousOverrides);

  test('a fetch returns the committed file path and bytes', () async {
    final harness = await _served();
    final server = harness.server!;

    final result = await harness.fetch(server.url('/img/a.jpg'));
    expect(await result.file.readAsBytes(), onePixelPng);
    expect(result.bytes, onePixelPng.length);
    expect(server.hits['/img/a.jpg'], 1);
  });

  test('concurrent requests for one URL share a single network hit', () async {
    final harness = await _served();
    final server = harness.server!;

    final url = server.url('/img/dup.jpg');
    final results = await Future.wait([harness.fetch(url), harness.fetch(url)]);
    expect(server.hits['/img/dup.jpg'], 1);
    expect(results[0].bytes, onePixelPng.length);
    expect(results[1].bytes, onePixelPng.length);
  });

  test('an HTTP error surfaces as FetchFailure with its status', () async {
    final origin = serveStatus(await _bind(), 404);
    final harness = NativeWorkerHarness(
      config: testWorkerConfig(loopback: origin),
    );

    await expectLater(
      harness.fetch('$origin/gone.jpg'),
      throwsA(
        isA<FetchFailure>()
            .having((f) => f.statusCode, 'statusCode', 404)
            .having((f) => f.isPermanent, 'isPermanent', isTrue),
      ),
    );
  });

  test('cancelUrl drops a queued request and completes it dropped', () async {
    final harness = await _served();
    final server = harness.server!;

    final held = [
      for (var i = 0; i < 8; i++) harness.fetch(server.url('/hold/$i.jpg')),
    ];
    await pollUntil(() => server.hits.length == 8);
    expect(server.hits.length, 8);

    final queuedUrl = server.url('/img/queued.jpg');
    final queued = harness.fetch(queuedUrl);
    harness.backend.cancelUrl(queuedUrl);
    await expectLater(queued, throwsA(isA<ImageFetchDropped>()));
    server.release();
    await Future.wait(held);
    expect(server.hits.containsKey('/img/queued.jpg'), isFalse);
  });

  test('a released URL is cancelled once the release grace elapses', () async {
    final harness = await _served();
    final server = harness.server!;

    final url = server.url('/hold/released.jpg');
    harness.demand.hold(url);
    final pending = harness.fetch(url);
    await pollUntil(() => server.hits['/hold/released.jpg'] == 1);
    expect(server.hits['/hold/released.jpg'], 1);

    // While it is streaming the release does nothing — the transfer still
    // lands in the disk cache for the next visit.
    harness.demand.release(url);
    server.release();
    await pending;
    await Future<void>.delayed(
      releaseGrace + const Duration(milliseconds: 100),
    );
    // No cancel raced the completed request.
    expect(harness.backend.pendingCount, 0);
  });

  test(
    'a queued request dies when its URL leaves the prefetch window',
    () async {
      final harness = await _served();
      final server = harness.server!;

      // Occupy both background slots so the prefetch request queues.
      final held = [
        for (var i = 0; i < 2; i++)
          harness.get(server.url('/hold/bg$i.jpg'), bg: true),
      ];
      await pollUntil(() => server.hits.length == 2);

      final queuedUrl = server.url('/img/prefetch.jpg');
      harness.demand.setPrefetchWindow(harness, {queuedUrl});
      final queued = harness.get(queuedUrl, bg: true);

      // The window moves on — the queued prefetch is cancelled at once.
      harness.demand.setPrefetchWindow(harness, {server.url('/img/next.jpg')});
      await expectLater(queued, throwsA(isA<ImageFetchDropped>()));
      server.release();
      await Future.wait(held);
      expect(server.hits.containsKey('/img/prefetch.jpg'), isFalse);
    },
  );

  test(
    'promoteUrl lifts a queued background fetch onto the foreground',
    () async {
      final harness = await _served();
      final server = harness.server!;

      // Both background slots occupied; the warm fetch queues behind them.
      final background = [
        for (var i = 0; i < 2; i++)
          harness.get(server.url('/hold/bg$i.jpg'), bg: true),
      ];
      await pollUntil(() => server.hits.length == 2);
      final warmUrl = server.url('/img/warm.jpg');
      final queued = harness.get(warmUrl, bg: true);
      // Every foreground slot is occupied too — nothing frees on its own.
      final foreground = [
        for (var i = 0; i < 8; i++) harness.fetch(server.url('/hold/fg$i.jpg')),
      ];
      await pollUntil(() => server.hits.length == 10);
      expect(server.hits.length, 10);
      expect(server.hits.containsKey('/img/warm.jpg'), isFalse);

      harness.backend.promoteUrl(warmUrl);
      // Releasing ONE foreground hold admits the promoted waiter — while the
      // background lane stays full. Without promotion the warm fetch would
      // still be waiting on a background slot.
      server.releasePath('/hold/fg0.jpg');
      await pollUntil(() => server.hits['/img/warm.jpg'] == 1);
      expect(server.hits['/img/warm.jpg'], 1);

      server.release();
      await Future.wait([...background, ...foreground]);
      final warm = await queued.timeout(const Duration(seconds: 5));
      expect(warm.bytes, onePixelPng.length);
    },
  );

  test('a worker that exits during init fails the start at once', () async {
    final started = DateTime.now();
    final dir = testTempDir('parfait-client-exit-');
    final blocker = File('${dir.path}/not-a-dir')..createSync();
    final policy = NetworkAccessPolicy(
      mode: NetworkMode.directOnly,
      revision: const NetworkRevision(0, networkIdentity: 'test-net'),
      dohEndpoints: const [],
    );
    addTearDown(policy.dispose);
    final worker = ImageWorker(
      config: () async => testImageWorkerConfig,
      start: (config, demand) async => NativeImageWorkerBackend.start(
        policyReader: () => policy,
        config: config,
        cacheDir: blocker.path,
        demand: demand,
        requireLiveTransport: false,
      ),
    );
    addTearDown(worker.dispose);

    await expectLater(
      worker.fetch(
        'https://i.pximg.net/a.jpg',
        priority: ImageFetchPriority.foreground,
      ),
      throwsA(isA<ImageWorkerUnavailable>()),
    );
    expect(DateTime.now().difference(started), lessThan(_exitBound));
  });

  test('dispose fails the requests still pending', () async {
    final harness = await _served();
    final server = harness.server!;
    final pending = harness.fetch(server.url('/hold/never.jpg'));
    await pollUntil(() => server.hits['/hold/never.jpg'] == 1);
    final pendingFailure = expectLater(
      pending,
      throwsA(isA<ImageWorkerUnavailable>()),
    );
    await harness.backend.dispose();
    final statusFailure = expectLater(
      harness.backend.status(),
      throwsA(isA<ImageWorkerUnavailable>()),
    );
    await Future.wait([pendingFailure, statusFailure]);
  });

  test('route snapshots arrive as route kinds by host', () async {
    final client = await scriptedImageWorkerClient(
      ImageDemand(),
      routes: {'i.pixiv.re': 'noSni', 'i.pixiv.cat': 'direct'},
    );
    addTearDown(client.dispose);

    expect((await client.routeSnapshot()).hosts, {
      'i.pixiv.re': NetworkRouteKind.noSni,
      'i.pixiv.cat': NetworkRouteKind.direct,
    });
  });

  test('a disposed client fails route questions at once', () async {
    final client = await scriptedImageWorkerClient(ImageDemand());
    await client.dispose();

    await expectLater(
      client.routeSnapshot(),
      throwsA(isA<ImageWorkerUnavailable>()),
    );
  });

  test('an error that escapes the worker is logged with its stack', () async {
    final dir = testTempDir('parfait-client-throws-');
    final log = File('${dir.path}/crash.log');
    CrashLog.useFile(log);
    addTearDown(() => CrashLog.useFile(null));
    final worker = ImageWorker(
      config: () async => testImageWorkerConfig,
      start: (_, _) async => throw StateError('escaped the host'),
    );
    addTearDown(worker.dispose);

    await expectLater(
      worker.fetch(
        'https://i.pximg.net/a.jpg',
        priority: ImageFetchPriority.foreground,
      ),
      throwsA(isA<ImageWorkerUnavailable>()),
    );
    await CrashLog.pending;
    final text = log.readAsStringSync();
    expect(text, contains('escaped the host'));
    expect(text, contains('image_worker_client_test.dart'));
  });

  test('a worker that dies fails pending and later requests loudly', () async {
    final dir = testTempDir('parfait-client-dies-');
    final client = inProcessImageBackend(
      dir: dir,
      config: testImageWorkerConfig,
      demand: ImageDemand(),
      dieOnFirstFetch: true,
      fetchClient: () =>
          MockClient((_) async => http.Response.bytes(onePixelPng, 200)),
    );
    addTearDown(client.dispose);
    final died = Completer<Object>();
    client.onDied = died.complete;

    final pending = client.fetch(
      'https://i.pximg.net/a.jpg',
      priority: ImageFetchPriority.foreground,
    );
    await expectLater(pending, throwsA(isA<ImageWorkerUnavailable>()));
    expect(
      await died.future.timeout(_exitBound),
      isA<ImageWorkerUnavailable>(),
    );
    expect(client.isDead, isTrue);
    await expectLater(
      client.fetch(
        'https://i.pximg.net/b.jpg',
        priority: ImageFetchPriority.foreground,
      ),
      throwsA(isA<ImageWorkerUnavailable>()),
    );
  });

  test('WorkerImageProvider equality includes maxDecodePixels', () async {
    final harness = await _served();
    const u = 'https://i.pximg.net/img-original/a.png';
    final a = WorkerImageProvider(
      harness.backend,
      u,
      priority: ImageFetchPriority.foreground,
      maxDecodePixels: 4096,
    );
    final b = WorkerImageProvider(
      harness.backend,
      u,
      priority: ImageFetchPriority.background,
      maxDecodePixels: 4096,
    );
    final c = WorkerImageProvider(harness.backend, u, maxDecodePixels: 8192);
    final d = WorkerImageProvider(harness.backend, u);
    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(a, isNot(c));
    expect(a, isNot(d));
  });

  testWidgets('the provider resolves a worker-fetched file into an image', (
    tester,
  ) async {
    final image = (await tester.runAsync<ui.Image>(() async {
      final harness = await _served();
      final provider = WorkerImageProvider(
        harness.backend,
        harness.server!.url('/img/p0.jpg'),
        priority: ImageFetchPriority.foreground,
      );
      return firstFrame(provider).timeout(const Duration(seconds: 10));
    }))!;
    expect((image.width, image.height), (1, 1));
  });
}

const _exitBound = Duration(seconds: 5);
