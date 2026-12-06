import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/image_network.dart';
import 'package:parfait/app/motion/motion_tokens.dart';
import 'package:parfait/app/pixiv_image.dart';
import 'package:parfait/app/widgets/pixiv_image_surface.dart';
import 'package:parfait/core/image/image_worker.dart';
import 'package:parfait/core/image/image_worker_providers.dart';
import 'package:parfait/core/image/jpeg_edge_safe_resize_image.dart';
import 'helpers/localized_app.dart';

/// These tests look at how an image is set up; nothing loads.
late ImageWorker _worker;

Widget _host(Widget child) => localizedApp(
  overrides: [imageWorkerProvider.overrideWithValue(_worker)],
  body: child,
);

/// The layout width the image on screen was given.
double? _layoutWidthOf(WidgetTester tester) =>
    tester.getSize(find.byType(PixivImageSurface)).width;

/// The fades of the image on screen. The fade is the contract here; it
/// only becomes visible once a frame loads.
(Duration? fadeIn, Duration? fadeOut) _fadesOf(WidgetTester tester) {
  final image = tester.widget<PixivImageSurface>(
    find.byType(PixivImageSurface),
  );
  return (Duration.zero, image.fadeOutDuration);
}

/// Slot and fade policy must not depend on the kind of image: an original
/// file (fetched in ranges, decoded uncapped) or a capped one.
const _kinds = [
  ('original', 'https://i.pximg.net/img-original', null),
  ('capped', 'https://i.pximg.net/img-master', 300),
];

void main() {
  setUp(() => _worker = stalledImageWorker());
  test('decodeWidthFor: decodes at the physical display width', () {
    // The decode target is layout x DPR — capping it at 1.5x *logical* pixels
    // decoded high-DPR devices at half resolution and upscaled them (the
    // blurry/jagged thumbnail regression).
    expect(PixivImage.decodeWidthFor(200, devicePixelRatio: 1), 200);
    expect(PixivImage.decodeWidthFor(200, devicePixelRatio: 2), 400);
    expect(PixivImage.decodeWidthFor(200, devicePixelRatio: 3), 600);
    // Tiny boxes never decode below 1px.
    expect(PixivImage.decodeWidthFor(0.1, devicePixelRatio: 2), 1);
  });

  test('feedDecodeWidthFor quantizes widths above 64px into 64px buckets', () {
    expect(PixivImage.feedDecodeWidthFor(48, devicePixelRatio: 1), 48);
    expect(PixivImage.feedDecodeWidthFor(64, devicePixelRatio: 1), 64);
    expect(PixivImage.feedDecodeWidthFor(65, devicePixelRatio: 1), 128);
    expect(PixivImage.feedDecodeWidthFor(200, devicePixelRatio: 1), 256);
    expect(PixivImage.feedDecodeWidthFor(215, devicePixelRatio: 1), 256);
    expect(PixivImage.feedDecodeWidthFor(256, devicePixelRatio: 1), 256);
    expect(PixivImage.feedDecodeWidthFor(257, devicePixelRatio: 1), 320);
    expect(PixivImage.feedDecodeWidthFor(200, devicePixelRatio: 2), 448);
  });

  testWidgets(
    'loose-constrained detail fills the bounded width, not intrinsic size',
    (tester) async {
      // The detail Stack gives children loose constraints: without an
      // explicit width the Image sized itself to decoded pixels, so a
      // card-width hero decode landed small with blank space beside it.
      await tester.pumpWidget(
        _host(
          const SizedBox(
            width: 320,
            child: Stack(
              children: [PixivImage(url: 'https://i.pximg.net/test.jpg')],
            ),
          ),
        ),
      );
      await tester.pump();

      expect(_layoutWidthOf(tester), 320);
    },
  );

  testWidgets('a shrunk JPEG decodes clear of its edge padding', (
    tester,
  ) async {
    ImageProvider decoded() =>
        tester.widget<PixivImageSurface>(find.byType(PixivImageSurface)).image;
    await tester.pumpWidget(
      _host(PixivImage.feed('https://i.pximg.net/a.jpg', layoutWidth: 90)),
    );
    expect(decoded(), isA<JpegEdgeSafeResizeImage>());
    await tester.pumpWidget(
      _host(PixivImage.feed('https://i.pximg.net/a.png', layoutWidth: 90)),
    );
    expect(decoded(), isNot(isA<JpegEdgeSafeResizeImage>()));
  });

  testWidgets('quality handoff keeps an old decoded frame placeholder', (
    tester,
  ) async {
    const key = 'pixiv-image-transition-test';
    await tester.pumpWidget(
      _host(
        PixivImage(
          key: const ValueKey(key),
          url: 'https://i.pximg.net/old.jpg',
          transitionKey: key,
          memCacheWidth: 300,
        ),
      ),
    );
    await tester.pump();
    await tester.pumpWidget(
      _host(
        PixivImage(
          key: const ValueKey(key),
          url: 'https://i.pximg.net/new.jpg',
          transitionKey: key,
          memCacheWidth: 900,
        ),
      ),
    );
    await tester.pump();

    final image = tester.widget<PixivImageSurface>(
      find.byType(PixivImageSurface),
    );
    expect(image.gaplessPlayback, isTrue);
    // A URL swap on a live element is a slot hand-off regardless of
    // whether the previous frame resolved — Glide replaces instantly on a
    // live target and never replays the load transition.
    expect(image.fadeOutDuration, Duration.zero);
    expect(_fadesOf(tester), (Duration.zero, Duration.zero));
  });

  for (final (kind, base, width) in _kinds) {
    group(kind, () {
      testWidgets('a recycled slot swapping to another work never '
          'crossfades', (tester) async {
        // Feed lists reuse card elements by position; pull-to-refresh can
        // land a different work on the same element. The swap must be
        // instant — fading work B in over retained work A reads as a
        // cross-work dissolve on every refreshed slot.
        await tester.pumpWidget(
          _host(PixivImage(url: '$base/work-a.jpg', memCacheWidth: width)),
        );
        await tester.pump();
        await tester.pumpWidget(
          _host(PixivImage(url: '$base/work-b.jpg', memCacheWidth: width)),
        );
        await tester.pump();

        expect(_fadesOf(tester), (Duration.zero, Duration.zero));
      });

      testWidgets('the same URL on a reused slot keeps the cold-load fade', (
        tester,
      ) async {
        // Same work re-landing on the same element (e.g. the identical feed
        // after refresh) is not a hand-off: nothing changed visually, so
        // the ordinary fade policy still applies.
        for (var i = 0; i < 2; i++) {
          await tester.pumpWidget(
            _host(PixivImage(url: '$base/work-a.jpg', memCacheWidth: width)),
          );
          await tester.pump();
        }

        // Glide's crossfade: the image paints at once and the placeholder
        // dissolves off it, so no frame shows the page through both.
        expect(_fadesOf(tester), (Duration.zero, MotionTokens.imageFade));
      });
    });
  }

  group('ticker mode flips', () {
    /// [image] under a TickerMode driven by [tickers]; the image widget is
    /// const, so only the image's own reaction can rebuild it.
    Widget frozenBy(ValueNotifier<bool> tickers, Widget image) => _host(
      ValueListenableBuilder<bool>(
        valueListenable: tickers,
        builder: (_, enabled, child) =>
            TickerMode(enabled: enabled, child: child!),
        child: image,
      ),
    );

    PixivImageSurface image(WidgetTester tester) =>
        tester.widget<PixivImageSurface>(find.byType(PixivImageSurface));

    testWidgets('a cold load in flight disarms and rearms its fade', (
      tester,
    ) async {
      final tickers = ValueNotifier(true);
      addTearDown(tickers.dispose);
      await tester.pumpWidget(
        frozenBy(
          tickers,
          const PixivImage(url: 'https://i.pximg.net/cold-flip.jpg'),
        ),
      );
      expect(image(tester).fadeOutDuration, MotionTokens.imageFade);

      // A transition starts: the snapshot must not bake a half fade.
      tickers.value = false;
      await tester.pump();
      expect(image(tester).fadeOutDuration, Duration.zero);

      tickers.value = true;
      await tester.pump();
      expect(image(tester).fadeOutDuration, MotionTokens.imageFade);
    });
  });

  testWidgets('an image on screen holds its URL in the image demand', (
    tester,
  ) async {
    const a = 'https://i.pximg.net/hold-a.jpg';
    const b = 'https://i.pximg.net/hold-b.jpg';
    Widget images(List<String> urls) => _host(
      Column(
        children: [
          for (final url in urls)
            SizedBox(height: 50, child: PixivImage(url: url)),
        ],
      ),
    );
    await tester.pumpWidget(images([a, a]));
    final demand = _worker.demand;
    expect(demand.debugHolds(a), 2);

    // The second slot switches work: its hold moves with it.
    await tester.pumpWidget(images([a, b]));
    expect(demand.debugHolds(a), 1);
    expect(demand.debugHolds(b), 1);

    await tester.pumpWidget(images([]));
    expect(demand.debugHolds(a), 0);
    expect(demand.debugHolds(b), 0);
    // Just released: still wanted for the grace period.
    expect(demand.wants(b), isTrue);
  });

  testWidgets('a worker image holds its URL in the worker\'s demand', (
    tester,
  ) async {
    const url = 'https://i.pximg.net/hold-worker.jpg';
    Widget images(int count) => _host(
      Column(
        children: [
          for (var i = 0; i < count; i++)
            const SizedBox(
              height: 50,
              child: PixivImage(url: url, memCacheWidth: 300),
            ),
        ],
      ),
    );
    await tester.pumpWidget(images(2));
    expect(_worker.demand.debugHolds(url), 2);

    await tester.pumpWidget(images(0));
    expect(_worker.demand.debugHolds(url), 0);
  });

  testWidgets(
    'feed honors explicit decodeWidth and tracks ambient display DPR without viewInsets rebuilds',
    (tester) async {
      var dpr = 1.0;
      var insets = EdgeInsets.zero;
      late StateSetter updateMetrics;
      const feeds = Column(
        children: [
          SizedBox(
            width: 200,
            height: 200,
            child: PixivImage.feed(
              'https://i.pximg.net/img-master/img/1_p0_master1200.jpg',
              layoutWidth: 200,
            ),
          ),
          SizedBox(
            width: 200,
            height: 200,
            child: PixivImage.feed(
              'https://i.pximg.net/img-master/img/2_p0_master1200.jpg',
              layoutWidth: 200,
              decodeWidth: 333,
            ),
          ),
        ],
      );

      await tester.pumpWidget(
        _host(
          StatefulBuilder(
            builder: (context, setState) {
              updateMetrics = setState;
              return MediaQuery(
                data: MediaQueryData(
                  size: const Size(400, 800),
                  devicePixelRatio: dpr,
                  viewInsets: insets,
                ),
                child: feeds,
              );
            },
          ),
        ),
      );

      int decodeWidthAt(int index) =>
          (tester
                      .widget<PixivImageSurface>(
                        find.byType(PixivImageSurface).at(index),
                      )
                      .image
                  as ResizeImage)
              .width!;

      expect(decodeWidthAt(0), 200);
      expect(decodeWidthAt(1), 333);
      final beforeInsets = tester.widget<PixivImageSurface>(
        find.byType(PixivImageSurface).at(0),
      );

      updateMetrics(() => insets = const EdgeInsets.only(bottom: 300));
      await tester.pump();
      expect(
        identical(
          tester.widget<PixivImageSurface>(
            find.byType(PixivImageSurface).at(0),
          ),
          beforeInsets,
        ),
        isTrue,
      );

      updateMetrics(() => dpr = 2.0);
      await tester.pump();
      expect(decodeWidthAt(0), 400);
      expect(decodeWidthAt(1), 333);

      updateMetrics(() => dpr = 1.0);
      await tester.pump();
      expect(decodeWidthAt(0), 200);
      expect(decodeWidthAt(1), 333);
    },
  );
}
