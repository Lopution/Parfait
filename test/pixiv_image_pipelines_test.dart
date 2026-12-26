import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show OpacityLayer;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/motion/hero_chrome.dart' show DirectFadeTransition;
import 'package:parfait/app/person_avatar.dart';
import 'package:parfait/app/pixiv_image.dart';
import 'package:parfait/core/entity/illust_entity.dart';
import 'package:parfait/core/image/image_worker_providers.dart';
import 'package:parfait/core/image/worker_image_provider.dart';

import 'helpers/image_network.dart';
import 'helpers/waits.dart';

/// One scope as the app has it: the worker serves a PNG for every URL but
/// original files, whose transfer never ends.
class _World {
  final workerUrls = <String>[];
  late final worker = inProcessImageWorker(
    () => MockClient((request) {
      workerUrls.add('${request.url}');
      return request.url.path.contains('/img-original/')
          ? Completer<http.Response>().future
          : Future.value(http.Response.bytes(onePixelPng, 200));
    }),
  );

  Widget host(Widget child, {bool fresh = false}) => ProviderScope(
    overrides: [imageWorkerProvider.overrideWithValue(worker)],
    child: MaterialApp(
      home: Center(
        child: SizedBox.square(
          dimension: 200,
          child: fresh ? KeyedSubtree(key: UniqueKey(), child: child) : child,
        ),
      ),
    ),
  );
}

void _clearImageCache() => PaintingBinding.instance.imageCache
  ..clear()
  ..clearLiveImages();

ValueNotifier<ImageLoadProgress> _idleProgress() {
  final progress = ValueNotifier(const ImageLoadProgress.idle());
  addTearDown(progress.dispose);
  return progress;
}

bool _painted(WidgetTester tester) => tester
    .widgetList<RawImage>(find.byType(RawImage))
    .any((image) => image.image != null);

void main() {
  setUp(_clearImageCache);

  testWidgets('a card frame stands in while the original loads', (
    tester,
  ) async {
    // The card → viewer Hero: the card decoded at its width, the viewer
    // shows the original file uncapped — another decode, another fetch.
    // The card's frame must cover the viewer slot until that one lands.
    const card = 'https://i.pximg.net/img-master/hand-off_square.jpg';
    const original = 'https://i.pximg.net/img-original/hand-off_p0.png';
    final world = _World();
    await tester.pumpWidget(
      world.host(
        const PixivImage(
          url: card,
          memCacheWidth: 200,
          transitionKey: 'hand-off',
        ),
      ),
    );
    await pumpIoUntil(tester, () => _painted(tester));
    expect(world.workerUrls, [card]);

    final progress = _idleProgress();
    // A fresh element, as on the viewer route.
    await tester.pumpWidget(
      world.host(
        PixivImage(
          url: original,
          transitionKey: 'hand-off',
          progress: progress,
        ),
        fresh: true,
      ),
    );
    await pumpIoUntil(tester, () => world.workerUrls.contains(original));
    expect(_painted(tester), isTrue, reason: 'the card frame stands in');
    expect(world.workerUrls, [
      card,
      original,
    ], reason: 'the stand-in is not refetched');
    await unmountPastReleaseGrace(tester);
  });

  testWidgets('a blurred image never paints a sharp frame in its place', (
    tester,
  ) async {
    // The hand-off above with the target blurred: the sharp card frame in
    // its history would show the muted work until the blur lands.
    const card = 'https://i.pximg.net/img-master/muted_square.jpg';
    const original = 'https://i.pximg.net/img-original/muted_p0.png';
    final world = _World();
    await tester.pumpWidget(
      world.host(
        const PixivImage(url: card, memCacheWidth: 200, transitionKey: 'm'),
      ),
    );
    await pumpIoUntil(tester, () => _painted(tester));
    await tester.pumpWidget(
      world.host(
        const PixivImage(
          url: original,
          memCacheWidth: 200,
          transitionKey: 'm',
          blur: 10,
        ),
        fresh: true,
      ),
    );
    await pumpIoUntil(tester, () => world.workerUrls.contains(original));
    expect(_painted(tester), isFalse, reason: 'nothing stands in');
    await unmountPastReleaseGrace(tester);
  });

  testWidgets('a detail image with progress decodes the card\'s file on the '
      'worker', (tester) async {
    // The detail page shows the card's URL uncapped, with a progress ring.
    // Both decodes are the worker's: the file the card downloaded is read
    // from disk, nothing is fetched again and the ring never shows.
    const url = 'https://i.pximg.net/img-master/shared_master.jpg';
    final world = _World();
    await tester.pumpWidget(
      world.host(
        const PixivImage(url: url, memCacheWidth: 200, transitionKey: 'same'),
      ),
    );
    await pumpIoUntil(tester, () => _painted(tester));

    final progress = _idleProgress();
    final reports = <ImageLoadProgress>[];
    progress.addListener(() => reports.add(progress.value));
    await tester.pumpWidget(
      world.host(
        PixivImage(url: url, transitionKey: 'same', progress: progress),
        fresh: true,
      ),
    );
    expect(_painted(tester), isTrue, reason: 'the card frame stands in');
    final uncapped = WorkerImageProvider(
      world.worker,
      url,
      maxDecodePixels: 24000000,
    );
    await pumpIoUntil(
      tester,
      () =>
          PaintingBinding.instance.imageCache.statusForKey(uncapped).keepAlive,
    );
    expect(world.workerUrls, [url]);
    expect(reports.where((report) => report.loading), isEmpty);
  });

  testWidgets('a lower tier the card decoded underlays the original without '
      'a fetch', (tester) async {
    // A viewer page with no Hero history paints the best lower tier of the
    // same page while its own tier loads. The card decoded that tier at the
    // card's width: the underlay must be that decode, not an uncapped one
    // that would download the file again.
    const medium = 'https://i.pximg.net/img-master/underlay_medium.jpg';
    const original = 'https://i.pximg.net/img-original/underlay_p0.png';
    final world = _World();
    await tester.pumpWidget(
      world.host(
        const PixivImage(
          url: medium,
          memCacheWidth: 200,
          tierKey: 'underlay:0',
          tier: IllustImageTier.medium,
        ),
      ),
    );
    await pumpIoUntil(tester, () => _painted(tester));

    final progress = _idleProgress();
    await tester.pumpWidget(
      world.host(
        PixivImage(
          url: original,
          tierKey: 'underlay:0',
          tier: IllustImageTier.original,
          progress: progress,
        ),
        fresh: true,
      ),
    );
    await pumpIoUntil(tester, () => world.workerUrls.contains(original));
    expect(_painted(tester), isTrue, reason: 'the medium tier underlays');
    expect(world.workerUrls, [medium, original]);
    await unmountPastReleaseGrace(tester);
  });

  testWidgets('a wider decode paints a narrower request at once', (
    tester,
  ) async {
    // The viewer decodes a page twice the screen wide; the detail page
    // asking for it at screen width must not drop to its placeholder.
    const url = 'https://i.pximg.net/img-master/wider_master.jpg';
    final world = _World();
    for (final (width, painted) in [(400, false), (200, true), (800, false)]) {
      await tester.pumpWidget(
        world.host(PixivImage(url: url, memCacheWidth: width), fresh: true),
      );
      expect(_painted(tester), painted, reason: 'width $width');
      await pumpIoUntil(tester, () => _painted(tester));
    }
    await unmountPastReleaseGrace(tester);
  });

  testWidgets('a preload lands on the entry of the widget that will show '
      'it', (tester) async {
    const preview = 'https://i.pximg.net/img-master/preload_square.jpg';
    const detail = 'https://i.pximg.net/img-master/preload_master.jpg';
    const original = 'https://i.pximg.net/img-original/preload_p0.png';
    final world = _World();
    await tester.pumpWidget(world.host(const SizedBox()));
    final context = tester.element(find.byType(SizedBox).last);

    final results = <ImagePreloadResult>[];
    for (final (url, width) in [(preview, 200), (detail, null)]) {
      unawaited(
        PixivImage.preload(
          context,
          url,
          memCacheWidth: width,
        ).then(results.add),
      );
    }
    // An original file loads on the worker too, as the widget would load it.
    unawaited(PixivImage.preload(context, original, memCacheWidth: 200));
    await pumpIoUntil(
      tester,
      () => results.length == 2 && world.workerUrls.contains(original),
    );
    expect(results, everyElement(ImagePreloadResult.decoded));
    expect(world.workerUrls, unorderedEquals([preview, detail, original]));

    // The warmed entry is the one the widget resolves: its first frame is
    // the image, with no placeholder and no second fetch.
    await tester.pumpWidget(
      world.host(const PixivImage(url: preview, memCacheWidth: 200)),
    );
    expect(_painted(tester), isTrue);
    expect(world.workerUrls, unorderedEquals([preview, detail, original]));
    await unmountPastReleaseGrace(tester);
  });

  testWidgets('settled PixivImage leaves zero FadeTransition and zero extra '
      'RepaintBoundary', (tester) async {
    const url = 'https://i.pximg.net/img-master/steady_surface.jpg';
    final world = _World();
    await tester.pumpWidget(
      world.host(const PixivImage(url: url, memCacheWidth: 200)),
    );
    await pumpIoUntil(tester, () => _painted(tester));
    await tester.pumpAndSettle();

    for (final type in const [FadeTransition, RepaintBoundary, Stack]) {
      expect(
        find.descendant(
          of: find.byType(PixivImage),
          matching: find.byType(type),
        ),
        findsNothing,
      );
    }
    await unmountPastReleaseGrace(tester);
  });

  testWidgets('evicted wider decode does not force uncapped re-decode for a '
      'narrower request', (tester) async {
    const url = 'https://i.pximg.net/img-master/evicted_wider.jpg';
    final world = _World();
    await tester.pumpWidget(world.host(const PixivImage(url: url)));
    await pumpIoUntil(tester, () => _painted(tester));

    // Unmount and evict Flutter's imageCache while keeping decode history.
    await unmountPastReleaseGrace(tester);
    _clearImageCache();

    await tester.pumpWidget(
      world.host(const PixivImage(url: url, memCacheWidth: 200), fresh: true),
    );
    await pumpIoUntil(tester, () => _painted(tester));

    // Only the narrower resized entry should be populated — not the evicted
    // uncapped key.
    final uncapped = WorkerImageProvider(
      world.worker,
      url,
      maxDecodePixels: 24000000,
    );
    expect(
      PaintingBinding.instance.imageCache.statusForKey(uncapped).tracked,
      isFalse,
    );
    await unmountPastReleaseGrace(tester);
  });

  testWidgets('clearing imageCache during pending decodes does not leak '
      'decode-gate permits', (tester) async {
    final gates = <Completer<http.Response>>[];
    final worker = inProcessImageWorker(
      () => MockClient((request) {
        if (request.url.path.contains('/evict_')) {
          final gate = Completer<http.Response>();
          gates.add(gate);
          return gate.future;
        }
        return Future.value(http.Response.bytes(onePixelPng, 200));
      }),
    );

    Widget host(Widget child) => ProviderScope(
      overrides: [imageWorkerProvider.overrideWithValue(worker)],
      child: MaterialApp(home: Center(child: child)),
    );

    // Queue 6 pending decodes (> 4-slot decode gate), then clear imageCache
    // while their completers are still pending before completing fetches.
    await tester.pumpWidget(
      host(
        Row(
          children: [
            for (var i = 0; i < 6; i++)
              SizedBox.square(
                dimension: 20,
                child: PixivImage(
                  url: 'https://i.pximg.net/img-master/evict_$i.jpg',
                ),
              ),
          ],
        ),
      ),
    );
    await pumpIoUntil(tester, () => gates.length == 6);
    _clearImageCache();
    for (final gate in gates) {
      gate.complete(http.Response.bytes(onePixelPng, 200));
    }
    await tester.pump();

    // A fresh image must still acquire a decode-gate slot and paint cleanly.
    await tester.pumpWidget(
      host(
        const SizedBox.square(
          dimension: 60,
          child: PixivImage(
            url: 'https://i.pximg.net/img-master/after_evict.jpg',
          ),
        ),
      ),
    );
    await pumpIoUntil(tester, () => _painted(tester));
    expect(_painted(tester), isTrue);
    await unmountPastReleaseGrace(tester);
  });

  test('disposing a gated codec mid-frame disposes the late ui.Image '
      'and keeps the cached file on disk', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    for (final failOnDispose in [false, true]) {
      final url =
          'https://i.pximg.net/img-master/gated_dispose_$failOnDispose.png';
      var fetches = 0;
      final worker = inProcessImageWorker(
        () => MockClient((request) {
          fetches++;
          return Future.value(http.Response.bytes(onePixelPng, 200));
        }),
      );
      final frameGate = Completer<ui.FrameInfo>();
      final codec = _DeferredFrameCodec(frameGate);
      final provider = WorkerImageProvider(worker, url);
      final stream = provider.loadImage(provider, (
        buffer, {
        getTargetSize,
      }) async {
        buffer.dispose();
        return codec;
      });
      final listener = ImageStreamListener((_, _) {});
      stream.addListener(listener);
      await pollUntil(() => codec.requested);

      // Evict / remove the last listener so _WorkerImageStreamCompleter disposes
      // _GatedCodec while getNextFrame() is still in flight.
      stream.removeListener(listener);
      expect(codec.disposed, isTrue);

      ui.Image? lateImage;
      if (failOnDispose) {
        frameGate.completeError(StateError('aborted on dispose'));
      } else {
        final realCodec = await ui.instantiateImageCodec(
          Uint8List.fromList(onePixelPng),
        );
        final realFrame = await realCodec.getNextFrame();
        realCodec.dispose();
        lateImage = realFrame.image;
        frameGate.complete(realFrame);
      }
      await pumpEventQueue();

      if (lateImage != null) {
        expect(lateImage.debugDisposed, isTrue);
      }
      // Cached file must still be served from disk without a second fetch.
      await worker.fetch(url, priority: ImageFetchPriority.foreground);
      expect(fetches, 1);
    }
  });

  test('decode gate splits header open from frame decode and prioritizes '
      'urgent viewer decodes over foreground and background', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final worker = inProcessImageWorker(
      () => MockClient(
        (_) => Future.value(http.Response.bytes(onePixelPng, 200)),
      ),
    );
    final realCodec = await ui.instantiateImageCodec(
      Uint8List.fromList(onePixelPng),
    );
    final realFrame = await realCodec.getNextFrame();
    realCodec.dispose();

    final frameOrder = <String>[];
    final activeGates = <Completer<ui.FrameInfo>>[];
    final codecs = <String, _DeferredFrameCodec>{};
    final streams = <(ImageStreamCompleter, ImageStreamListener)>[];
    final headersOpened = <String>[];

    void start(
      String label, {
      ImageFetchPriority priority = ImageFetchPriority.foreground,
      int? maxDecodePixels,
    }) {
      final gate = Completer<ui.FrameInfo>();
      activeGates.add(gate);
      final codec = _DeferredFrameCodec(
        gate,
        onRequest: () => frameOrder.add(label),
      );
      codecs[label] = codec;
      final provider = WorkerImageProvider(
        worker,
        'https://i.pximg.net/img-master/gate_$label.png',
        priority: priority,
        maxDecodePixels: maxDecodePixels,
      );
      final stream = provider.loadImage(provider, (
        buffer, {
        getTargetSize,
      }) async {
        headersOpened.add(label);
        buffer.dispose();
        return codec;
      });
      final listener = ImageStreamListener((info, _) => info.dispose());
      stream.addListener(listener);
      streams.add((stream, listener));
    }

    try {
      // Fill both frame-decode slots.
      start('slot0');
      start('slot1');
      await pollUntil(() => frameOrder.length == 2);

      // Queue background, normal foreground, and urgent viewer decodes while
      // both frame-decode slots are busy. Header decode must not be blocked.
      start('bg', priority: ImageFetchPriority.background);
      start('fg', priority: ImageFetchPriority.foreground);
      start(
        'viewer',
        priority: ImageFetchPriority.foreground,
        maxDecodePixels: 24000000,
      );
      await pollUntil(() => headersOpened.length == 5);
      expect(frameOrder, ['slot0', 'slot1']);

      // Release slots one by one: viewer -> fg -> bg.
      for (var i = 0; i < 2; i++) {
        activeGates[i].complete(_FakeFrameInfo(realFrame.image.clone()));
      }
      await pollUntil(() => frameOrder.length == 4);
      expect(frameOrder.sublist(2), ['viewer', 'fg']);

      for (final label in ['viewer', 'fg']) {
        codecs[label]!.gate.complete(_FakeFrameInfo(realFrame.image.clone()));
      }
      await pollUntil(() => frameOrder.length == 5);
      expect(frameOrder.last, 'bg');
      codecs['bg']!.gate.complete(_FakeFrameInfo(realFrame.image.clone()));
      await pumpEventQueue();
    } finally {
      for (final (stream, listener) in streams) {
        stream.removeListener(listener);
      }
      realFrame.image.dispose();
    }
  });

  testWidgets(
    'cold solid, avatar icon, and aspect-ratio detail fades allocate zero '
    'OpacityLayer and exclude placeholders from semantics',
    (tester) async {
      final gate = Completer<http.Response>();
      final worker = inProcessImageWorker(() => MockClient((_) => gate.future));
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [imageWorkerProvider.overrideWithValue(worker)],
            child: const MaterialApp(
              home: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 200,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      PixivImage.detail(
                        'https://i.pximg.net/img-master/cold_ratio.jpg',
                        placeholderAspectRatio: 2.0,
                      ),
                      PersonAvatar(
                        imageUrl:
                            'https://i.pximg.net/img-master/cold_avatar.jpg',
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          tester.getSize(find.byType(PixivImage).first).height,
          closeTo(100, 0.5),
        );
        expect(
          find.descendant(
            of: find.byType(PixivImage),
            matching: find.byType(ExcludeSemantics),
          ),
          findsWidgets,
        );
        final opacityLayersBefore = tester.layers
            .whereType<OpacityLayer>()
            .length;

        gate.complete(http.Response.bytes(onePixelPng, 200));
        await pumpIoUntil(tester, () => _painted(tester));
        await tester.pump(const Duration(milliseconds: 80));

        expect(find.byType(DirectFadeTransition), findsNothing);
        expect(
          find.descendant(
            of: find.byType(PixivImage),
            matching: find.byType(RepaintBoundary),
          ),
          findsNothing,
        );
        expect(
          tester.layers.whereType<OpacityLayer>().length,
          opacityLayersBefore,
        );
        await tester.pumpAndSettle();
      } finally {
        await unmountPastReleaseGrace(tester);
        semantics.dispose();
      }
    },
  );
}

class _FakeFrameInfo implements ui.FrameInfo {
  _FakeFrameInfo(this.image);

  @override
  final ui.Image image;

  @override
  Duration get duration => Duration.zero;
}

class _DeferredFrameCodec implements ui.Codec {
  _DeferredFrameCodec(this.gate, {this.onRequest});

  final Completer<ui.FrameInfo> gate;
  final VoidCallback? onRequest;
  bool requested = false;
  bool disposed = false;

  @override
  int get frameCount => 1;

  @override
  int get repetitionCount => 0;

  @override
  Future<ui.FrameInfo> getNextFrame() {
    requested = true;
    onRequest?.call();
    return gate.future;
  }

  @override
  void dispose() => disposed = true;
}
