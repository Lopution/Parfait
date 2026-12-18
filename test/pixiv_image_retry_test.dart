import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderScope;
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/pixiv_image.dart';
import 'package:parfait/core/image/image_worker.dart';
import 'package:parfait/core/image/image_worker_providers.dart';
import 'package:parfait/core/network/network_restore_signal.dart';

import 'helpers/image_network.dart';
import 'helpers/localized_app.dart';
import 'helpers/waits.dart';
import 'package:parfait/app/icons/app_icons.dart';
import 'package:parfait/app/icons/ui_icons.dart';

/// One URL per kind of image: an uncapped decode is recorded app-wide, and
/// a capped request for a URL with one paints that instead.
const _cappedUrl = 'https://i.pximg.net/img-master/retry-capped.jpg';
const _originalUrl = 'https://i.pximg.net/img-original/retry-original.png';
const _blurredUrl = 'https://i.pximg.net/img-master/retry-blurred.jpg';

/// What the network does on one attempt.
/// What the network does on one attempt; [garbage] is a 200 whose body is
/// no image, as a portal's error page, and [cut] an image body cut short:
/// its header decodes, its pixels do not.
enum _Outcome { transient, notFound, localNetwork, garbage, cut, image }

/// The worker's network behind one script. The retry policy above it is
/// the same for a capped image, an original fetched in ranges (the script
/// answers a range request with the whole file) and a blurred image, whose
/// sharp source keeps its error in the cache, so every test runs on each.
class _Pipeline {
  _Pipeline(this.name, this.image);

  final String name;
  final PixivImage image;
  _Outcome Function(int attempt) script = (_) => _Outcome.image;
  var requests = 0;

  List<Override> overrides() {
    final worker = inProcessImageWorker(
      () => MockClient((_) async {
        requests++;
        return switch (script(requests)) {
          _Outcome.transient => throw const SocketException('connection reset'),
          _Outcome.notFound => http.Response('', 404),
          _Outcome.localNetwork => throw const LocalNetworkBlocked('nas.local'),
          _Outcome.garbage => http.Response('<html>busy</html>', 200),
          _Outcome.cut => http.Response.bytes(onePixelPng.sublist(0, 45), 200),
          _Outcome.image => http.Response.bytes(onePixelPng, 200),
        };
      }),
    );
    return [imageWorkerProvider.overrideWithValue(worker)];
  }
}

Future<void> _pump(
  WidgetTester tester,
  _Pipeline pipeline, {
  double size = 200,
}) async {
  await tester.pumpWidget(
    localizedApp(
      overrides: pipeline.overrides(),
      locale: const Locale('zh'),
      home: Center(
        child: SizedBox.square(dimension: size, child: pipeline.image),
      ),
    ),
  );
  await _awaitRequests(tester, pipeline, 1);
}

/// Waits on real IO until [pipeline] has served at least [expected] requests
/// and the widget tree finishes handling the reply.
Future<void> _awaitRequests(
  WidgetTester tester,
  _Pipeline pipeline,
  int expected,
) async {
  await pumpIoUntil(tester, () => pipeline.requests >= expected);
  // Let the worker reply and UI error/placeholder state land.
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  }
}

bool _painted(WidgetTester tester) => tester
    .widgetList<RawImage>(find.byType(RawImage))
    .any((image) => image.image != null);

void main() {
  // Each test resolves the same URL; a decoded or errored entry left in the
  // image cache would answer without asking the network.
  setUp(
    () => PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages(),
  );

  for (final pipeline in <_Pipeline Function()>[
    () => _Pipeline(
      'capped',
      const PixivImage(url: _cappedUrl, memCacheWidth: 200),
    ),
    () => _Pipeline('original', const PixivImage(url: _originalUrl)),
    () => _Pipeline(
      'blurred',
      const PixivImage(url: _blurredUrl, memCacheWidth: 200, blur: 10),
    ),
  ]) {
    group(pipeline().name, () {
      // A stall the retry fixed flashed a broken icon first.
      testWidgets('a transient failure retries after 1 s and 3 s, looking '
          'like it loads, then shows the image', (tester) async {
        final network = pipeline()
          ..script = (attempt) =>
              attempt < 3 ? _Outcome.transient : _Outcome.image;
        await _pump(tester, network);
        expect(network.requests, 1);
        expect(find.byIcon(AppIcons.illustBroken), findsNothing);
        expect(find.byIcon(UiIcons.refresh), findsNothing);

        await tester.pump(const Duration(milliseconds: 900));
        expect(network.requests, 1);
        await tester.pump(const Duration(milliseconds: 100));
        await _awaitRequests(tester, network, 2);
        expect(network.requests, 2);
        expect(find.byIcon(AppIcons.illustBroken), findsNothing);

        await tester.pump(const Duration(seconds: 3));
        await pumpIoUntil(tester, () => _painted(tester));
        expect(network.requests, 3);
        expect(_painted(tester), isTrue);
        expect(find.byIcon(AppIcons.illustBroken), findsNothing);
      });

      testWidgets('bytes that do not decode are downloaded again', (
        tester,
      ) async {
        final network = pipeline()
          ..script = (attempt) => switch (attempt) {
            1 => _Outcome.garbage,
            2 => _Outcome.cut,
            _ => _Outcome.image,
          };
        await _pump(tester, network);
        // Frames of 100 ms carry the 1 s and 3 s backoffs.
        await pumpIoUntil(
          tester,
          () => _painted(tester),
          step: const Duration(milliseconds: 100),
          rounds: 200,
        );
        expect(network.requests, 3, reason: 'not answered from the disk');
      });

      testWidgets('three failed retries end in a manual retry button', (
        tester,
      ) async {
        final network = pipeline()..script = (_) => _Outcome.transient;
        await _pump(tester, network);
        var expected = 1;
        for (final wait in const [1, 3, 8]) {
          await tester.pump(Duration(seconds: wait));
          await _awaitRequests(tester, network, ++expected);
        }
        expect(network.requests, 4);
        await tester.pump(const Duration(seconds: 30));
        expect(network.requests, 4);
        await pumpIoUntil(
          tester,
          () => find.byTooltip('重新加载图片').evaluate().isNotEmpty,
        );
        expect(find.byTooltip('重新加载图片'), findsOneWidget);
      });

      testWidgets('a missing image is asked for once; the button asks again', (
        tester,
      ) async {
        final network = pipeline()..script = (_) => _Outcome.notFound;
        await _pump(tester, network);
        await pumpIoUntil(
          tester,
          () => find.byIcon(UiIcons.refresh).evaluate().isNotEmpty,
        );
        await tester.pump(const Duration(seconds: 30));
        expect(network.requests, 1);

        await tester.tap(find.byIcon(UiIcons.refresh));
        await _awaitRequests(tester, network, 2);
        expect(network.requests, 2);
      });

      testWidgets('a compact <48dp slot stays tappable with retry semantics', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        try {
          final network = pipeline()..script = (_) => _Outcome.notFound;
          await _pump(tester, network, size: 32);
          await pumpIoUntil(
            tester,
            () => find.byIcon(AppIcons.illustBroken).evaluate().isNotEmpty,
          );
          expect(find.bySemanticsLabel('重新加载图片'), findsOneWidget);
          await tester.tap(find.byIcon(AppIcons.illustBroken));
          await _awaitRequests(tester, network, 2);
          expect(network.requests, 2);
        } finally {
          semantics.dispose();
        }
      });

      testWidgets('a pending retry dies with the widget', (tester) async {
        final network = pipeline()..script = (_) => _Outcome.transient;
        await _pump(tester, network);
        expect(network.requests, 1);
        await tester.pumpWidget(const SizedBox());
        // flutter_test fails the test if the backoff timer is still pending.
        expect(network.requests, 1);
      });
    });
  }

  // HCI 9: a regained network may fix what losing it broke; a missing
  // image stays missing.
  for (final (outcome, reloads) in [
    (_Outcome.transient, true),
    (_Outcome.notFound, false),
    (_Outcome.localNetwork, false),
  ]) {
    testWidgets('a regained network reloads a failed image: ${outcome.name}', (
      tester,
    ) async {
      final network =
          _Pipeline(
              'capped',
              const PixivImage(url: _cappedUrl, memCacheWidth: 200),
            )
            ..script = (attempt) => switch (outcome) {
              _Outcome.transient when attempt > 5 => _Outcome.image,
              _ => outcome,
            };
      await _pump(tester, network);
      var expected = 1;
      for (final wait in const [1, 3, 8]) {
        await tester.pump(Duration(seconds: wait));
        if (outcome == _Outcome.transient) {
          await _awaitRequests(tester, network, ++expected);
        }
      }
      await pumpIoUntil(
        tester,
        () => find.byIcon(UiIcons.refresh).evaluate().isNotEmpty,
      );
      final asked = network.requests;
      ProviderScope.containerOf(
          tester.element(find.byType(PixivImage)),
        ).read(networkRestoreSignalProvider.notifier)
        ..observe(offlineNetworkIdentity)
        ..observe('wifi');
      if (reloads) {
        await _awaitRequests(tester, network, asked + 1);
      } else {
        for (var i = 0; i < 4; i++) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump();
        }
      }
      expect(network.requests, asked + (reloads ? 1 : 0));
      if (!reloads) return;
      // The retries start over: the failed reload tries again on its own.
      await tester.pump(const Duration(seconds: 1));
      await pumpIoUntil(tester, () => _painted(tester));
      expect(network.requests, 6);
    });
  }
}
