@Tags(['socket'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';
import 'package:parfait/core/image/image_worker_client.dart';
import 'package:parfait/core/image/image_worker_host.dart';
import 'package:parfait/core/image/image_worker_protocol.dart';
import 'package:parfait/core/image/lane_permit_gate.dart';
import 'package:parfait/core/image/worker_image_provider.dart';
import 'package:parfait/core/logging/crash_log.dart';
import 'package:parfait/core/image/image_demand.dart';
import 'package:parfait/core/network/compat/network_contracts.dart';

import 'helpers/image_network.dart';
import 'helpers/waits.dart';
import 'helpers/worker_entries.dart';

/// An in-process worker host wired to a client through the real protocol.
class _Harness {
  late final ImageWorkerHost host;
  late final ImageWorkerClient client;
  final demand = ImageDemand();
  final Directory dir = testTempDir('parfait-client-');
  PngServer? server;

  Future<void> start({http.Client Function()? fetchClient}) async {
    final inbox = ReceivePort();
    host = ImageWorkerHost(
      mainSendPort: inbox.sendPort,
      config: testImageWorkerConfig,
      cacheDir: dir.path,
      transportInit: () async {},
      fetchClient: fetchClient ?? IOClient.new,
    );
    unawaited(host.run());
    client = await ImageWorkerClient.attach(inbox, demand: demand);
  }

  Future<FetchResult> fetch(
    String url, {
    ImageFetchPriority priority = ImageFetchPriority.foreground,
  }) => client.fetch(url, priority: priority);

  Future<void> stop() async {
    await server?.stop();
    await client.dispose();
    await host.close();
  }
}

/// A started harness whose worker fetches from a live local [PngServer].
Future<_Harness> _served() async {
  final harness = _Harness();
  addTearDown(harness.stop);
  harness.server = PngServer(
    await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
  );
  await harness.start();
  return harness;
}

Future<ImageWorkerClient> _startEntry(
  String prefix,
  void Function(Map<String, Object?>) entry, {
  Directory? dir,
}) async {
  final cacheDir = dir ?? testTempDir(prefix);
  final client = await ImageWorkerClient.start(
    config: testImageWorkerConfig,
    cacheDir: cacheDir.path,
    demand: ImageDemand(),
    entry: entry,
  );
  addTearDown(client.dispose);
  return client;
}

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
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    unawaited(
      server.forEach((request) async {
        request.response.statusCode = 404;
        await request.response.close();
      }),
    );
    final harness = _Harness();
    addTearDown(harness.stop);
    await harness.start();

    await expectLater(
      harness.fetch('http://127.0.0.1:${server.port}/gone.jpg'),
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

    for (var i = 0; i < 8; i++) {
      unawaited(harness.fetch(server.url('/hold/$i.jpg')));
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(server.hits.length, 8);

    final queuedUrl = server.url('/img/queued.jpg');
    final queued = harness.fetch(queuedUrl);
    harness.client.cancelUrl(queuedUrl);
    await expectLater(queued, throwsA(isA<ImageFetchDropped>()));
    server.release();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(server.hits.containsKey('/img/queued.jpg'), isFalse);
  });

  test('a released URL is cancelled once the release grace elapses', () async {
    final harness = await _served();
    final server = harness.server!;

    final url = server.url('/hold/released.jpg');
    harness.demand.hold(url);
    final pending = harness.fetch(url);
    await Future<void>.delayed(const Duration(milliseconds: 200));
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
    expect(harness.client.pendingCount, 0);
  });

  test(
    'a queued request dies when its URL leaves the prefetch window',
    () async {
      final harness = await _served();
      final server = harness.server!;

      // Occupy both background slots so the prefetch request queues.
      final held = [
        for (var i = 0; i < 2; i++)
          harness.fetch(
            server.url('/hold/bg$i.jpg'),
            priority: ImageFetchPriority.background,
          ),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 300));

      final queuedUrl = server.url('/img/prefetch.jpg');
      harness.demand.setPrefetchWindow(harness, {queuedUrl});
      final queued = harness.fetch(
        queuedUrl,
        priority: ImageFetchPriority.background,
      );

      // The window moves on — the queued prefetch is cancelled at once.
      harness.demand.setPrefetchWindow(harness, {server.url('/img/next.jpg')});
      await expectLater(queued, throwsA(isA<ImageFetchDropped>()));
      server.release();
      await Future.wait(held);
      await Future<void>.delayed(const Duration(milliseconds: 300));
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
          harness.fetch(
            server.url('/hold/bg$i.jpg'),
            priority: ImageFetchPriority.background,
          ),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final warmUrl = server.url('/img/warm.jpg');
      final queued = harness.fetch(
        warmUrl,
        priority: ImageFetchPriority.background,
      );
      // Every foreground slot is occupied too — nothing frees on its own.
      final foreground = [
        for (var i = 0; i < 8; i++) harness.fetch(server.url('/hold/fg$i.jpg')),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(server.hits.length, 10);
      expect(server.hits.containsKey('/img/warm.jpg'), isFalse);

      harness.client.promoteUrl(warmUrl);
      // Releasing ONE foreground hold admits the promoted waiter — while the
      // background lane stays full. Without promotion the warm fetch would
      // still be waiting on a background slot.
      server.releasePath('/hold/fg0.jpg');
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(server.hits['/img/warm.jpg'], 1);

      server.release();
      await Future.wait([...background, ...foreground]);
      final warm = await queued.timeout(const Duration(seconds: 5));
      expect(warm.bytes, onePixelPng.length);
    },
  );

  test('a worker that exits during init fails the start at once', () async {
    final started = DateTime.now();
    await expectLater(
      _startEntry('parfait-client-exit-', exitAtOnceWorkerEntry),
      throwsA(isA<ImageWorkerUnavailable>()),
    );
    // Well inside the 15 s ready timeout: the exit itself failed it.
    expect(DateTime.now().difference(started), lessThan(_exitBound));
  });

  test('dispose fails the requests still pending', () async {
    final harness = _Harness();
    // The network never answers.
    await harness.start(
      fetchClient: () => MockClient((_) => Completer<http.Response>().future),
    );
    addTearDown(harness.host.close);
    final pending = harness.fetch('https://i.pximg.net/a.jpg');
    final status = harness.client.status();
    final failures = [
      expectLater(pending, throwsA(isA<ImageWorkerUnavailable>())),
      expectLater(status, throwsA(isA<ImageWorkerUnavailable>())),
    ];
    await harness.client.dispose();
    await Future.wait(failures);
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
    final client = await _startEntry(
      'parfait-client-throws-',
      readyThenThrowWorkerEntry,
      dir: dir,
    );
    final died = Completer<Object>();
    client.onDied = died.complete;
    client
        .fetch(
          'https://i.pximg.net/a.jpg',
          priority: ImageFetchPriority.foreground,
        )
        .ignore();
    await died.future.timeout(_exitBound);
    await CrashLog.pending;
    final text = log.readAsStringSync();
    expect(text, contains('escaped the host'));
    expect(text, contains('worker_entries.dart'));
  });

  test('a worker that dies fails pending and later requests loudly', () async {
    final client = await _startEntry(
      'parfait-client-dies-',
      readyThenExitWorkerEntry,
    );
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

  testWidgets('the provider resolves a worker-fetched file into an image', (
    tester,
  ) async {
    final image = (await tester.runAsync<ui.Image>(() async {
      final harness = await _served();
      final provider = WorkerImageProvider(
        harness.client,
        harness.server!.url('/img/p0.jpg'),
        priority: ImageFetchPriority.foreground,
      );
      return firstFrame(provider).timeout(const Duration(seconds: 10));
    }))!;
    expect((image.width, image.height), (1, 1));
  });
}

/// Upper bound for an isolate exit to reach the client.
const _exitBound = Duration(seconds: 5);
