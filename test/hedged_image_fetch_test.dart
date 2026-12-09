@Tags(['socket'])
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:parfait_native/parfait_native.dart' as native;

import 'helpers/image_network.dart';
import 'helpers/waits.dart';

class _HedgeHarness {
  _HedgeHarness(this.primary, this.hedge, this.pipeline, this.progress);

  final LoopbackGateServer primary;
  final LoopbackGateServer hedge;
  final native.NativeImagePipeline pipeline;
  final List<(int, int?)> progress;

  Future<native.ImageFetchOutcomeDto> fetch(
    String path, {
    bool foreground = true,
    Completer<void>? cancel,
  }) => native.ParfaitImagePipelineBridge.fetch(
    pipeline: pipeline,
    url: primary.url(path),
    foreground: foreground,
    whenCancel: cancel?.future,
  );

  void watch(String path) => pipelineSync(pipeline, 'watch_url', {
    'url': primary.url(path),
    'watching': true,
  });
}

Future<_HedgeHarness> _open({
  int maxHedges = 3,
  Duration headersTimeout = const Duration(milliseconds: 220),
  Duration bodyTimeout = const Duration(milliseconds: 160),
  int? maxHedgeBytes,
}) async {
  final primary = LoopbackGateServer(
    await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
  );
  final hedge = LoopbackGateServer(
    await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
  );

  final (_, pipeline) = openTestNativePipeline(
    testTempDir('parfait-hedge-'),
    overrides: {
      'maxHedges': maxHedges,
      'headersTimeoutMs': headersTimeout.inMilliseconds,
      'bodyTimeoutMs': bodyTimeout.inMilliseconds,
      'maxHedgeBytes': ?maxHedgeBytes,
      'devLoopbackOrigin': primary.origin,
      'devLoopbackHedgeOrigin': hedge.origin,
    },
  );
  final progress = <(int, int?)>[];
  final sub = native
      .imagePipelineProgressStream(pipeline: pipeline)
      .listen((e) => progress.add((e.received.toInt(), e.total?.toInt())));
  addTearDown(() async {
    native.imagePipelineDispose(pipeline: pipeline);
    await sub.cancel();
  });
  return _HedgeHarness(primary, hedge, pipeline, progress);
}

void main() {
  test('a send stalled after its first bytes is sent again elsewhere at '
      '2 s; the second whole body is stored once', () async {
    final h = await _open();
    final future = h.fetch('/a.jpg');
    await pollUntil(() => h.primary.requests['/a.jpg']?.isNotEmpty ?? false);
    final first = h.primary.latest('/a.jpg');
    await first.answer(length: 4);
    await first.send([1, 2]);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(h.hedge.started, isEmpty);

    await pollUntil(() => h.hedge.requests['/a.jpg']?.isNotEmpty ?? false);
    final second = h.hedge.latest('/a.jpg');
    await second.answer(length: 4);
    await second.send([1, 2, 3, 4]);
    await second.finish();

    final outcome = await future;
    expect(outcome.hedgeLaunched, isTrue);
    expect(outcome.hedgeWon, isTrue);
    expect(outcome.route, 'other');
    expect(await File(outcome.path).readAsBytes(), [1, 2, 3, 4]);
    expect(pipelineStats(h.pipeline).entryCount, 1);
    expect(pipelineStats(h.pipeline).hedgesInUse, 0);
  });

  test('the first send finishing stops the hedge', () async {
    final h = await _open();
    final future = h.fetch('/a.jpg');
    await pollUntil(() => h.primary.requests['/a.jpg']?.isNotEmpty ?? false);
    final first = h.primary.latest('/a.jpg');
    await first.answer(length: 4);
    await first.send([1, 2]);

    await pollUntil(() => h.hedge.requests['/a.jpg']?.isNotEmpty ?? false);
    final second = h.hedge.latest('/a.jpg');
    await second.answer(length: 4);
    await second.send([1]);

    await first.send([3, 4]);
    await first.finish();
    final outcome = await future;
    expect(outcome.hedgeLaunched, isTrue);
    expect(outcome.hedgeWon, isFalse);
    expect(await File(outcome.path).readAsBytes(), [1, 2, 3, 4]);
    expect(pipelineStats(h.pipeline).entryCount, 1);
    expect(pipelineStats(h.pipeline).hedgesInUse, 0);
  });

  for (final (name, headersAt, hedged) in [
    ('headers at 2.4 s are in time', 80, false),
    ('no headers after 2.5 s send it again', 300, true),
  ]) {
    test(name, () async {
      final h = await _open(
        headersTimeout: const Duration(milliseconds: 220),
        bodyTimeout: const Duration(milliseconds: 220),
      );
      final future = h.fetch('/a.jpg');
      await pollUntil(() => h.primary.requests['/a.jpg']?.isNotEmpty ?? false);
      await Future<void>.delayed(Duration(milliseconds: headersAt));
      final first = h.primary.latest('/a.jpg');
      await first.answer(length: 4);
      await first.send([1, 2, 3, 4]);
      await first.finish();

      final outcome = await future;
      expect(await File(outcome.path).readAsBytes(), [1, 2, 3, 4]);
      expect(outcome.hedgeLaunched, hedged);
      expect(h.hedge.started.length, hedged ? 1 : 0);
    });
  }

  test('a fourth image stalled at once is not sent again', () async {
    final h = await _open(maxHedges: 3);
    final urls = ['/a.jpg', '/b.jpg', '/c.jpg', '/d.jpg'];
    final futures = [for (final u in urls) h.fetch(u)];
    await pollUntil(() => h.primary.started.length == 4);
    for (final u in urls) {
      await h.primary.latest(u).answer(length: 4);
    }
    await pollUntil(() => h.hedge.started.length == 3);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(h.hedge.started.length, 3);
    expect(pipelineStats(h.pipeline).hedgesInUse, 3);

    for (final u in urls) {
      final req = h.primary.latest(u);
      await req.send([1, 2, 3, 4]);
      await req.finish();
    }
    await Future.wait(futures);
    expect(pipelineStats(h.pipeline).hedgesInUse, 0);
  });

  test(
    'a prefetch is sent again only once a visible request joins it',
    () async {
      final h = await _open();
      final bg = h.fetch('/a.jpg', foreground: false);
      await pollUntil(() => h.primary.requests['/a.jpg']?.isNotEmpty ?? false);
      await h.primary.latest('/a.jpg').answer(length: 4);
      await Future<void>.delayed(const Duration(milliseconds: 260));
      expect(h.hedge.started, isEmpty);

      final fg = h.fetch('/a.jpg', foreground: true);
      await pollUntil(() => h.hedge.requests['/a.jpg']?.isNotEmpty ?? false);
      expect(h.hedge.started, ['/a.jpg']);

      final second = h.hedge.latest('/a.jpg');
      await second.answer(length: 4);
      await second.send([1, 2, 3, 4]);
      await second.finish();
      final (rbg, rfg) = await (bg, fg).wait;
      expect(rbg.hedgeWon, isTrue);
      expect(rfg.hedgeWon, isTrue);
    },
  );

  for (final (name, outcome)
      in <(String, Future<void> Function(GatedHttpRequest))>[
        ('finds no other route', (hedge) => hedge.abortSocket()),
        (
          'answers 503',
          (hedge) async {
            await hedge.answer(status: 503, length: 0);
            await hedge.finish();
          },
        ),
        (
          'would hold too much',
          (hedge) async {
            await hedge.answer(length: 128);
            await hedge.send(List<int>.filled(128, 7));
            await hedge.finish();
          },
        ),
      ]) {
    test('a hedge that $name ends alone', () async {
      final h = await _open(maxHedgeBytes: 64);
      final future = h.fetch('/a.jpg');
      await pollUntil(() => h.primary.requests['/a.jpg']?.isNotEmpty ?? false);
      final first = h.primary.latest('/a.jpg');
      await first.answer(length: 4);
      await first.send([1, 2]);

      await pollUntil(() => h.hedge.requests['/a.jpg']?.isNotEmpty ?? false);
      await outcome(h.hedge.latest('/a.jpg'));
      await pollUntil(() => pipelineStats(h.pipeline).hedgesInUse == 0);
      expect(pipelineStats(h.pipeline).hedgesInUse, 0);

      await first.send([3, 4]);
      await first.finish();
      expect(await File((await future).path).readAsBytes(), [1, 2, 3, 4]);
    });
  }

  test('both sends failing fail with the first one\'s error', () async {
    final h = await _open(headersTimeout: const Duration(milliseconds: 160));
    final future = h.fetch('/a.jpg');
    await pollUntil(() => h.primary.requests['/a.jpg']?.isNotEmpty ?? false);
    final first = h.primary.latest('/a.jpg');
    await first.answer(status: 404, length: null);
    await pollUntil(() => h.hedge.requests['/a.jpg']?.isNotEmpty ?? false);
    expect(h.hedge.started, ['/a.jpg']);

    await h.hedge.latest('/a.jpg').abortSocket();
    await first.finish();
    await expectLater(
      future,
      throwsA(
        pipelineError(
          native.ImagePipelineErrorKindDto.httpStatus,
          statusCode: 404,
        ),
      ),
    );
  });

  test('progress follows the further of the two sends', () async {
    final h = await _open(bodyTimeout: const Duration(milliseconds: 150));
    h.watch('/a.jpg');
    final future = h.fetch('/a.jpg');
    await pollUntil(() => h.primary.requests['/a.jpg']?.isNotEmpty ?? false);
    final first = h.primary.latest('/a.jpg');
    await first.answer(length: 4);
    await first.send([1]);
    await pollUntil(() => h.progress.isNotEmpty);

    await pollUntil(() => h.hedge.requests['/a.jpg']?.isNotEmpty ?? false);
    final second = h.hedge.latest('/a.jpg');
    await second.answer(length: 4);
    await second.send([1]);
    await second.send([2, 3]);
    await pollUntil(() => h.progress.length >= 2);
    expect(h.progress, [(1, 4), (3, 4)]);

    await second.send([4]);
    await second.finish();
    await future;
  });

  test('a stalled image nobody wants is given up', () async {
    final h = await _open(bodyTimeout: const Duration(milliseconds: 140));
    final cancel = Completer<void>();
    final future = h.fetch('/a.jpg', cancel: cancel);
    await pollUntil(() => h.primary.requests['/a.jpg']?.isNotEmpty ?? false);
    final first = h.primary.latest('/a.jpg');
    await first.answer(length: 4);
    await first.send([1]);

    cancel.complete();
    await expectLater(
      future,
      throwsA(pipelineError(native.ImagePipelineErrorKindDto.dropped)),
    );
    expect(pipelineStats(h.pipeline).inFlight, 1);

    await pollUntil(() => pipelineStats(h.pipeline).inFlight == 0);
    expect(h.hedge.started, isEmpty);
    expect(pipelineStats(h.pipeline).inFlight, 0);
  });

  test(
    'lazy monotonic timer resets across chunk bursts and stalls on time',
    () async {
      final h = await _open(bodyTimeout: const Duration(milliseconds: 180));
      final future = h.fetch('/a.jpg');
      await pollUntil(() => h.primary.requests['/a.jpg']?.isNotEmpty ?? false);
      final first = h.primary.latest('/a.jpg');
      await first.answer(length: null);

      final burstDone = Completer<void>();
      var sent = 0;
      Timer.periodic(const Duration(milliseconds: 65), (timer) {
        if (sent >= 6) {
          timer.cancel();
          if (!burstDone.isCompleted) burstDone.complete();
          return;
        }
        unawaited(first.send([sent++]));
      });
      await burstDone.future;
      expect(h.hedge.started, isEmpty);

      await pollUntil(() => h.hedge.requests['/a.jpg']?.isNotEmpty ?? false);
      expect(h.hedge.started, ['/a.jpg']);

      final second = h.hedge.latest('/a.jpg');
      await second.answer(length: 4);
      await second.send([1, 2, 3, 4]);
      await second.finish();
      await future;
    },
  );
}
