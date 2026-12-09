@Tags(['socket'])
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:parfait_native/parfait_native.dart' as native;

import 'helpers/image_network.dart';
import 'helpers/waits.dart';

final _dropped = throwsA(
  pipelineError(native.ImagePipelineErrorKindDto.dropped),
);

class _Submitted {
  _Submitted(this.future, this.cancel);
  final Future<native.ImageFetchOutcomeDto> future;
  final Completer<void> cancel;
  void drop() {
    if (!cancel.isCompleted) cancel.complete();
  }
}

class _SchedulerHarness {
  _SchedulerHarness(this.server, this.pipeline, [this.hedgeServer]);
  final LoopbackGateServer server;
  final native.NativeImagePipeline pipeline;
  final LoopbackGateServer? hedgeServer;

  _Submitted fg(String path) => _submit(path, true);
  _Submitted bg(String path) => _submit(path, false);

  _Submitted _submit(String path, bool foreground) {
    final cancel = Completer<void>();
    return _Submitted(
      native.ParfaitImagePipelineBridge.fetch(
        pipeline: pipeline,
        url: server.url(path),
        foreground: foreground,
        whenCancel: cancel.future,
      ),
      cancel,
    );
  }
}

Future<_SchedulerHarness> _open({
  int fg = 8,
  int bg = 2,
  int graceMs = 200,
  int? stallMs,
  bool sendInitialByte = false,
  int? initialContentLength,
  bool withHedge = false,
}) async {
  final server = LoopbackGateServer(
    await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    sendInitialByte: sendInitialByte,
    initialContentLength: initialContentLength,
  );
  final hedgeServer = withHedge
      ? LoopbackGateServer(
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
        )
      : null;
  final (_, pipeline) = openTestNativePipeline(
    testTempDir('parfait-sched-'),
    overrides: {
      'foregroundSlots': fg,
      'backgroundSlots': bg,
      'cancelGraceMs': graceMs,
      'bodyTimeoutMs': ?stallMs,
      'headersTimeoutMs': ?stallMs,
      'devLoopbackOrigin': server.origin,
      'devLoopbackHedgeOrigin': ?hedgeServer?.origin,
    },
  );
  return _SchedulerHarness(server, pipeline, hedgeServer);
}

void main() {
  test('requests for the same URL share one flight and one result', () async {
    final h = await _open();
    final a = h.bg('/a.jpg'), b = h.bg('/a.jpg');
    await pollUntil(() => h.server.started.length == 1);
    expect(h.server.started, ['/a.jpg']);
    await h.server.finish('/a.jpg', [9, 8, 7]);
    final (ra, rb) = await (a.future, b.future).wait;
    expect(await File(ra.path).readAsBytes(), [9, 8, 7]);
    expect(await File(rb.path).readAsBytes(), [9, 8, 7]);
    expect(h.server.started, ['/a.jpg']);
  });

  test('lane caps hold; a finished transfer admits the next waiter', () async {
    final h = await _open(fg: 2, bg: 1);
    final f1 = h.fg('/f1.jpg'), f2 = h.fg('/f2.jpg'), f3 = h.fg('/f3.jpg');
    final b1 = h.bg('/b1.jpg'), b2 = h.bg('/b2.jpg');
    await pollUntil(
      () =>
          h.server.started.length == 3 && pipelineStats(h.pipeline).queued == 2,
    );
    expect(h.server.started, containsAll(['/f1.jpg', '/f2.jpg', '/b1.jpg']));
    expect(pipelineStats(h.pipeline).inFlight, 3);
    expect(pipelineStats(h.pipeline).queued, 2);

    await h.server.finish('/b1.jpg');
    await b1.future;
    await pollUntil(() => h.server.started.contains('/b2.jpg'));
    expect(h.server.started.last, '/b2.jpg');

    await h.server.finish('/f1.jpg');
    await f1.future;
    await pollUntil(() => h.server.started.contains('/f3.jpg'));
    expect(h.server.started.last, '/f3.jpg');

    for (final p in ['/f2.jpg', '/f3.jpg', '/b2.jpg']) {
      await h.server.finish(p);
    }
    await (f2.future, f3.future, b2.future).wait;
    expect(pipelineStats(h.pipeline).inFlight, 0);
  });

  test('a foreground interest promotes a queued background fetch', () async {
    final h = await _open(fg: 1, bg: 1);
    final bg = h.bg('/bg.jpg'), fg = h.fg('/fg.jpg');
    await pollUntil(() => h.server.started.length == 2);
    final queued = h.bg('/warm.jpg');
    await pollUntil(() => pipelineStats(h.pipeline).queued == 1);
    expect(h.server.started, isNot(contains('/warm.jpg')));

    final bg2 = h.bg('/bg2.jpg'), visible = h.fg('/warm.jpg');
    await pollUntil(() => pipelineStats(h.pipeline).queued == 2);
    expect(h.server.started, isNot(contains('/warm.jpg')));

    await h.server.finish('/fg.jpg');
    await fg.future;
    await pollUntil(() => h.server.started.contains('/warm.jpg'));
    expect(h.server.started.last, '/warm.jpg');

    await h.server.finish('/warm.jpg');
    final (rq, rv) = await (queued.future, visible.future).wait;
    expect(rq.bytes, rv.bytes);
    expect(h.server.started, isNot(contains('/bg2.jpg')));

    await h.server.finish('/bg.jpg');
    await bg.future;
    await pollUntil(() => h.server.started.contains('/bg2.jpg'));
    expect(h.server.started.last, '/bg2.jpg');
    await h.server.finish('/bg2.jpg');
    await bg2.future;
  });

  test('a cancelled queued request drops after the grace window', () async {
    final h = await _open(fg: 1, bg: 1, graceMs: 180);
    final fg = h.fg('/fg.jpg'), bg = h.bg('/bg.jpg');
    await pollUntil(() => h.server.started.length == 2);
    final dead = h.bg('/warm.jpg');
    await pollUntil(() => pipelineStats(h.pipeline).queued == 1);

    dead.drop();
    await expectLater(dead.future, _dropped);
    expect(pipelineStats(h.pipeline).queued, 1);

    await pollUntil(() => pipelineStats(h.pipeline).queued == 0);
    expect(pipelineStats(h.pipeline).queued, 0);
    expect(h.server.started, isNot(contains('/warm.jpg')));

    final next = h.bg('/next.jpg');
    await pollUntil(() => pipelineStats(h.pipeline).queued == 1);
    expect(pipelineStats(h.pipeline).queued, 1);
    await h.server.finish('/bg.jpg');
    await bg.future;
    await pollUntil(() => h.server.started.contains('/next.jpg'));
    expect(h.server.started.last, '/next.jpg');
    await h.server.finish('/fg.jpg');
    await h.server.finish('/next.jpg');
    await (fg.future, next.future).wait;
  });

  test('a request re-submitted inside the grace keeps its place', () async {
    final h = await _open(fg: 1, bg: 1, graceMs: 350);
    final bg = h.bg('/bg.jpg');
    await pollUntil(() => h.server.started.length == 1);
    final gone = h.bg('/warm.jpg');
    await pollUntil(() => pipelineStats(h.pipeline).queued == 1);
    final after = h.bg('/after.jpg');
    await pollUntil(() => pipelineStats(h.pipeline).queued == 2);

    gone.drop();
    await expectLater(gone.future, _dropped);

    final reborn = h.bg('/warm.jpg');
    await Future<void>.delayed(const Duration(milliseconds: 420));
    expect(pipelineStats(h.pipeline).queued, 2);

    await h.server.finish('/bg.jpg');
    await bg.future;
    await pollUntil(() => h.server.started.contains('/warm.jpg'));
    expect(h.server.started.last, '/warm.jpg');
    await h.server.finish('/warm.jpg', [4, 5, 6]);
    expect(await File((await reborn.future).path).readAsBytes(), [4, 5, 6]);
    await pollUntil(() => h.server.started.contains('/after.jpg'));
    await h.server.finish('/after.jpg');
    await after.future;
  });

  test(
    'a transfer already streaming is never interrupted by a cancel',
    () async {
      final h = await _open(fg: 1, bg: 1);
      final streaming = h.fg('/fg.jpg');
      await pollUntil(() => h.server.started.length == 1);
      expect(h.server.started, ['/fg.jpg']);

      streaming.drop();
      await expectLater(streaming.future, _dropped);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(pipelineStats(h.pipeline).inFlight, 1);
      await h.server.finish('/fg.jpg', [1, 2, 3]);
      await pollUntil(() => pipelineStats(h.pipeline).inFlight == 0);
      expect(pipelineStats(h.pipeline).inFlight, 0);
      expect(
        (await pipelineAsync(h.pipeline, 'peek_cached', {
          'url': h.server.url('/fg.jpg'),
        }))['bytes'],
        3,
      );
    },
  );

  for (final (name, leaveFirst) in [
    ('stalls, then nobody wants it', false),
    ('loses its last interest, then stalls', true),
  ]) {
    test(
      'a streaming transfer that $name stops and admits the next waiter',
      () async {
        final h = await _open(
          fg: 1,
          bg: 1,
          stallMs: 140,
          sendInitialByte: true,
        );
        final first = h.fg('/a.jpg');
        await pollUntil(() => h.server.started.length == 1);
        final second = h.fg('/b.jpg');
        await pollUntil(() => pipelineStats(h.pipeline).queued == 1);

        if (!leaveFirst) {
          await Future<void>.delayed(const Duration(milliseconds: 220));
        }
        expect(h.server.started, ['/a.jpg']);
        first.drop();
        await expectLater(first.future, _dropped);
        if (leaveFirst) expect(h.server.started, ['/a.jpg']);

        await pollUntil(() => h.server.started.contains('/b.jpg'));
        expect(h.server.started, ['/a.jpg', '/b.jpg']);

        final again = h.fg('/a.jpg');
        await h.server.finish('/b.jpg', [2]);
        await second.future;
        await pollUntil(() => h.server.started.length == 3);
        expect(h.server.started, ['/a.jpg', '/b.jpg', '/a.jpg']);
        await h.server.finish('/a.jpg', [3]);
        await again.future;
        expect(pipelineStats(h.pipeline).inFlight, 0);
      },
    );
  }

  test('a stall that moved on again lets the transfer run on', () async {
    final h = await _open(
      fg: 1,
      bg: 1,
      stallMs: 160,
      sendInitialByte: true,
      initialContentLength: 3,
    );
    final url = h.server.url('/a.jpg');
    final progress = <int>[];
    final sub = native
        .imagePipelineProgressStream(pipeline: h.pipeline)
        .listen((e) => progress.add(e.received.toInt()));
    addTearDown(() async {
      native.imagePipelineDispose(pipeline: h.pipeline);
      await sub.cancel();
    });
    pipelineSync(h.pipeline, 'watch_url', {'url': url, 'watching': true});
    final req = h.fg('/a.jpg');
    await pollUntil(() => progress.contains(1));
    await Future<void>.delayed(const Duration(milliseconds: 220));
    await h.server.latest('/a.jpg').send([2]);
    await pollUntil(() => progress.contains(2));

    req.drop();
    await expectLater(req.future, _dropped);
    expect(pipelineStats(h.pipeline).inFlight, 1);
    await h.server.finish('/a.jpg', [3]);
    await pollUntil(() => pipelineStats(h.pipeline).inFlight == 0);
    expect(
      (await pipelineAsync(h.pipeline, 'peek_cached', {'url': url}))['bytes'],
      3,
    );
  });

  test(
    'a foreground request joining a streaming flight is seen by it',
    () async {
      final h = await _open(
        fg: 2,
        bg: 1,
        stallMs: 120,
        sendInitialByte: true,
        withHedge: true,
      );
      final bg = h.bg('/a.jpg');
      await pollUntil(() => h.server.started.length == 1);
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(h.hedgeServer!.started, isEmpty);

      final fg = h.fg('/a.jpg');
      await pollUntil(() => h.hedgeServer!.started.contains('/a.jpg'));
      expect(h.hedgeServer!.started, ['/a.jpg']);

      await h.hedgeServer!.finish('/a.jpg', [7, 8]);
      final (rbg, rfg) = await (bg.future, fg.future).wait;
      expect(rbg.hedgeWon, isTrue);
      expect(rfg.hedgeWon, isTrue);
      expect(await File(rfg.path).readAsBytes(), [7, 8]);
    },
  );

  test('an original nobody wants stops; one still shared runs on', () async {
    final h = await _open(sendInitialByte: true);
    const path = '/img-original/big_p0.png';
    final c1 = h.fg(path), c2 = h.fg(path);
    await pollUntil(() => h.server.started.length == 1);

    c1.drop();
    await expectLater(c1.future, _dropped);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(pipelineStats(h.pipeline).inFlight, 1);

    c2.drop();
    await expectLater(c2.future, _dropped);
    await pollUntil(() => pipelineStats(h.pipeline).inFlight == 0);
    expect(pipelineStats(h.pipeline).inFlight, 0);

    final back = h.fg(path);
    await pollUntil(() => h.server.started.length == 2);
    expect(h.server.started, [path, path]);
    await h.server.finish(path, [2, 3, 4]);
    expect(await File((await back.future).path).readAsBytes(), [1, 2, 3, 4]);
    expect(pipelineStats(h.pipeline).inFlight, 0);
  });

  test('a cancel after the result is a no-op', () async {
    final h = await _open();
    final done = h.fg('/a.jpg');
    await pollUntil(() => h.server.started.length == 1);
    await h.server.finish('/a.jpg', [5, 6]);
    expect(await File((await done.future).path).readAsBytes(), [5, 6]);
    done.drop();
    expect(pipelineStats(h.pipeline).inFlight, 0);

    await pipelineAsync(h.pipeline, 'evict_url', {
      'url': h.server.url('/a.jpg'),
    });
    final next = h.fg('/a.jpg');
    await pollUntil(() => h.server.started.length == 2);
    expect(h.server.started, ['/a.jpg', '/a.jpg']);
    await h.server.finish('/a.jpg', [7, 8]);
    await next.future;
  });

  test('an execute error reaches every interest on the flight', () async {
    final h = await _open();
    final a = h.fg('/x.jpg'), b = h.fg('/x.jpg');
    await pollUntil(() => h.server.started.length == 1);
    final m = throwsA(
      pipelineError(
        native.ImagePipelineErrorKindDto.httpStatus,
        statusCode: 500,
      ),
    );
    final both = Future.wait([
      expectLater(a.future, m),
      expectLater(b.future, m),
    ]);
    await h.server.fail('/x.jpg', status: 500);
    await both;
    expect(pipelineStats(h.pipeline).inFlight, 0);
  });

  test('a queued fetch nobody wants is dropped at its turn', () async {
    final h = await _open(fg: 1, bg: 1, graceMs: 5000);
    final bg = h.bg('/bg.jpg');
    await pollUntil(() => h.server.started.length == 1);
    final dead = h.bg('/warm.jpg');
    await pollUntil(() => pipelineStats(h.pipeline).queued == 1);

    dead.drop();
    await expectLater(dead.future, _dropped);
    await h.server.finish('/bg.jpg');
    await bg.future;
    final next = h.bg('/next.jpg');
    await pollUntil(() => h.server.started.contains('/next.jpg'));
    expect(h.server.started, isNot(contains('/warm.jpg')));
    expect(h.server.started.last, '/next.jpg');
    await h.server.finish('/next.jpg');
    await next.future;
  });
}
