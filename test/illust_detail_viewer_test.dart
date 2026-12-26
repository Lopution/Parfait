import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/icons/app_icons.dart';
import 'package:parfait/app/icons/ui_icons.dart';
import 'package:parfait/app/navigation/viewer_session.dart';
import 'package:parfait/app/pixiv_image.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/author_row.dart';
import 'package:parfait/app/widgets/author_summary.dart';
import 'package:parfait/app/widgets/feed/feed_states.dart';
import 'package:parfait/core/download/download_providers.dart';
import 'package:parfait/core/download/download_task.dart';
import 'package:parfait/core/platform/app_root_pipeline_owner.dart';
import 'package:parfait/features/illust/viewer/image_viewer_page.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'helpers/app_root_binding.dart';
import 'helpers/detail_world.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/image_network.dart';
import 'helpers/localized_app.dart';
import 'helpers/parfait_finders.dart';
import 'helpers/prompt_host.dart';
import 'helpers/view_size.dart';
import 'helpers/waits.dart';

double _scale(WidgetTester tester) => tester
    .widget<InteractiveViewer>(find.byType(InteractiveViewer))
    .transformationController!
    .value
    .getMaxScaleOnAxis();

Future<void> _doubleTapPage(WidgetTester tester) async {
  await tester.tap(find.byType(PageView));
  await tester.pump(const Duration(milliseconds: 80));
  await tester.tap(find.byType(PageView));
  await tester.pumpAndSettle();
}

void main() {
  AppRootTestBinding();
  VisibilityDetectorController.instance.updateInterval = Duration.zero;

  group('ImageViewerPage (R3)', () {
    setUp(debugResetViewerSession);

    const twoPages = [
      'https://i.pximg.net/1/original.jpg',
      'https://i.pximg.net/2/original.jpg',
    ];

    Future<void> pumpViewer(
      WidgetTester tester, {
      List<String> urls = twoPages,
      int initialPage = 0,
      bool loading = false,
    }) async {
      await tester.pumpWidget(
        withStalledImages(
          localizedApp(
            builder: promptHostBuilder,
            home: ImageViewerPage(
              urls: urls,
              initialPage: initialPage,
              loading: loading,
            ),
          ),
        ),
      );
      await tester.pump();
    }

    Future<ProviderContainer> pumpWorldViewer(
      WidgetTester tester, {
      List<String>? requestLog,
      int userId = 99,
    }) async {
      final (container, _, _) = await makeWorld(requestLog: requestLog);
      final entity = parseIllust(
        illustJson(42, pageCount: 2, withMetaPages: true, userId: userId),
      );
      await tester.pumpWidget(
        localizedApp(
          container: container,
          builder: promptHostBuilder,
          home: ImageViewerPage(urls: twoPages, entity: entity),
        ),
      );
      await tester.pump();
      return container;
    }

    Future<void> pumpPushedViewer(
      WidgetTester tester, {
      List<String> urls = const ['https://i.pximg.net/1/original.jpg'],
    }) async {
      await tester.pumpWidget(
        withStalledImages(
          localizedApp(
            builder: promptHostBuilder,
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ImageViewerPage(urls: urls),
                    ),
                  ),
                  child: const Text('open-viewer'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open-viewer'));
      await tester.pumpAndSettle();
    }

    testWidgets(
      'scrubbing jumps to the target page without building crossed pages',
      (tester) async {
        await pumpViewer(
          tester,
          urls: [
            for (var i = 0; i < 5; i++) 'https://i.pximg.net/$i/original.jpg',
          ],
        );
        expect(find.byKey(const ValueKey('viewer-page-2')), findsNothing);

        final scrubber = find.byKey(const Key('viewer-page-scrubber'));
        expect(scrubber, findsOneWidget);
        final gesture = await tester.startGesture(tester.getCenter(scrubber));
        await gesture.moveBy(const Offset(0, 30));
        await tester.pump();
        await gesture.moveBy(const Offset(320, 0));
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();

        expect(find.text('5 / 5'), findsOneWidget);
        expect(find.byKey(const ValueKey('viewer-page-2')), findsNothing);
      },
    );

    testWidgets('pages that arrive late open on the page asked for; the '
        'wait keeps the way out', (tester) async {
      for (final urls in [const <String>[], twoPages.sublist(0, 1)]) {
        await pumpViewer(tester, urls: urls, initialPage: 1, loading: true);
        expect(find.byType(FeedLoading), findsOneWidget);
        expect(find.byType(ParfaitBackButton), findsOneWidget);
        expect(find.byKey(const Key('viewer-page-counter')), findsNothing);
      }
      await pumpViewer(tester, initialPage: 1);
      await tester.pumpAndSettle();
      expect(find.text('2 / 2'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('viewer-page-1')).hitTestable(),
        findsOneWidget,
      );
    });

    testWidgets('a light app keeps the viewer and its info dark; a turned '
        'phone gets the handled sheet, a tablet the side sheet', (
      tester,
    ) async {
      bool dark(Finder finder) =>
          ParfaitTheme.of(tester.element(finder)).isDark;
      Future<void> openInfo(Size size, {int userId = 99}) async {
        setViewSize(tester, size);
        await pumpWorldViewer(tester, userId: userId);
        await tester.tap(find.byIcon(AppIcons.info));
        await tester.pumpAndSettle();
      }

      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await openInfo(const Size(844, 390));
      expect(dark(find.byType(PageView)), isTrue);
      expect(find.byKey(const Key('viewer-info-panel')), findsNothing);
      expect(
        tester.widget<ParfaitSheet>(find.byType(ParfaitSheet)).showDragHandle,
        isTrue,
      );
      expect(dark(find.byIcon(AppIcons.externalLink)), isTrue);
      tester.platformDispatcher.clearTextScaleFactorTestValue();

      await openInfo(const Size(700, 1000));
      expect(find.byType(ParfaitSheet), findsNothing);
      expect(dark(find.byIcon(AppIcons.externalLink)), isTrue);

      await openInfo(const Size(1000, 700), userId: 0);
      final panel = find.byKey(const Key('viewer-info-panel'));
      expect(panel, findsOneWidget);
      expect(
        find.descendant(of: panel, matching: find.byType(AuthorRow)),
        findsNothing,
      );
      expect(
        find.descendant(of: panel, matching: find.byType(AuthorSummary)),
        findsOneWidget,
      );
    });

    testWidgets('the save icon tracks the live download state (manager events '
        'subscription)', (tester) async {
      final container = await pumpWorldViewer(tester);
      await tester.tap(find.byIcon(AppIcons.save));
      await tester.pump();

      final manager = container.read(downloadManagerProvider);
      await pumpUntil(
        tester,
        () => manager.tasks.every((t) => t.status == DownloadStatus.succeeded),
        frames: 30,
      );
      expect(manager.tasks.single.status, DownloadStatus.succeeded);
      await tester.pump();
      expect(find.byIcon(UiIcons.checkCircle), findsOneWidget);
      expect(
        tester
            .widget<ParfaitTappable>(
              find
                  .ancestor(
                    of: find.byIcon(UiIcons.checkCircle),
                    matching: find.byType(ParfaitTappable),
                  )
                  .first,
            )
            .onTap,
        isNull,
      );
    });

    testWidgets(
      'explicit exits pop imperatively even while zoomed (Esc + back button)',
      (tester) async {
        await pumpPushedViewer(tester);
        expect(find.byType(ImageViewerPage), findsOneWidget);
        await _doubleTapPage(tester);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(ImageViewerPage), findsNothing);
        expect(find.text('open-viewer'), findsOneWidget);
      },
    );

    testWidgets('a page decodes a preview until zoomed, then the whole file', (
      tester,
    ) async {
      await pumpViewer(tester, urls: [twoPages.first]);
      PixivImage page() => tester.widget<PixivImage>(find.byType(PixivImage));
      final preview = ImageViewerPage.previewDecodeWidth(
        tester.element(find.byType(PageView)),
      );
      expect(page().memCacheWidth, preview);
      expect(page().transitionKey, isNotNull);

      final zoom = tester
          .widget<InteractiveViewer>(find.byType(InteractiveViewer))
          .transformationController!;
      for (final (scale, width) in [
        (1.4, preview),
        (ImageViewerPage.fullDecodeScale, null),
        (1.0, null),
      ]) {
        zoom.value = Matrix4.diagonal3Values(scale, scale, 1);
        await tester.pump();
        expect(page().memCacheWidth, width, reason: 'at $scale');
      }
    });

    testWidgets(
      'viewer skips duplicate full decode until zoom exceeds preview',
      (tester) async {
        final (container, _, _) = await makeWorld();
        PixivImage page() => tester.widget<PixivImage>(find.byType(PixivImage));
        Future<void> pumpEntity(int w, int h) async {
          final entity = parseIllust(illustJson(77, width: w, height: h));
          await tester.pumpWidget(
            localizedApp(
              container: container,
              builder: promptHostBuilder,
              home: ImageViewerPage(
                key: ValueKey((w, h)),
                urls: [twoPages.first],
                entity: entity,
              ),
            ),
          );
          await tester.pump();
        }

        await pumpEntity(1200, 1800);
        final preview = ImageViewerPage.previewDecodeWidth(
          tester.element(find.byType(PageView)),
        );
        var zoom = tester
            .widget<InteractiveViewer>(find.byType(InteractiveViewer))
            .transformationController!;
        zoom.value = Matrix4.diagonal3Values(2.5, 2.5, 1);
        await tester.pump();
        expect(page().memCacheWidth, preview);

        await pumpEntity(2600, 3600);
        zoom = tester
            .widget<InteractiveViewer>(find.byType(InteractiveViewer))
            .transformationController!;
        zoom.value = Matrix4.diagonal3Values(1.5, 1.5, 1);
        await tester.pump();
        expect(page().memCacheWidth, preview);
        zoom.value = Matrix4.diagonal3Values(2.0, 2.0, 1);
        await tester.pump();
        expect(page().memCacheWidth, isNull);
      },
    );

    testWidgets('system back while zoomed resets to fit and keeps the route', (
      tester,
    ) async {
      await pumpPushedViewer(tester);
      await _doubleTapPage(tester);
      expect(_scale(tester), greaterThan(1.0));

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(_scale(tester), closeTo(1.0, 0.01));
      expect(find.byType(ImageViewerPage), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ImageViewerPage), findsNothing);
    });

    testWidgets('accessibleNavigation pins ImageViewerPage chrome open', (
      tester,
    ) async {
      viewerSessionChromeVisible = false;
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(accessibleNavigation: true);
      addTearDown(() {
        viewerSessionChromeVisible = true;
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
      });
      await tester.pumpWidget(
        localizedApp(
          overrides: const [],
          home: const ImageViewerPage(
            urls: ['https://i.pximg.net/img-master/img/1_p0.jpg'],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('1 / 1'), findsOneWidget);
    });

    testWidgets('Ctrl+S saves active page and B toggles bookmark', (
      tester,
    ) async {
      final log = <String>[];
      final container = await pumpWorldViewer(tester, requestLog: log);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(container.read(downloadManagerProvider).tasks, hasLength(1));

      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.pumpAndSettle();
      expect(log, contains('/v2/illust/bookmark/add'));
    });

    testWidgets('viewer pages announce a per-page image and chrome controls', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        await pumpViewer(tester, urls: twoPages);
        expect(find.bySemanticsLabel('第 1 页，共 2 页'), findsOneWidget);
        expect(
          tester.getSemantics(find.bySemanticsLabel('第 1 页，共 2 页')),
          isSemantics(isImage: true),
        );
        expect(
          tester.getSemantics(findTooltip('跳转到页码')),
          isSemantics(isButton: true, hasTapAction: true),
        );
        expect(
          tester.getSemantics(findTooltip('适应屏幕')),
          isSemantics(isButton: true, hasTapAction: true),
        );
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('reports page turns through reportViewerPage', (tester) async {
      final reported = <(int, int)>[];
      void listener(int id, int page) => reported.add((id, page));
      addViewerPageListener(listener);
      addTearDown(() => removeViewerPageListener(listener));

      await pumpWorldViewer(tester);
      await tester.fling(find.byType(PageView), const Offset(-500, 0), 1200);
      await tester.pumpAndSettle();

      expect(reported, contains((42, 1)));
    });

    testWidgets('1.01x pinch drift does not lock pager swipe', (tester) async {
      await pumpViewer(tester, urls: twoPages);
      final zoom = tester
          .widget<InteractiveViewer>(find.byType(InteractiveViewer))
          .transformationController!;
      zoom.value = Matrix4.diagonal3Values(1.01, 1.01, 1);
      await tester.pump();

      final pager = tester.widget<PageView>(find.byType(PageView));
      expect(pager.physics, isNot(isA<NeverScrollableScrollPhysics>()));
      await tester.fling(find.byType(PageView), const Offset(-500, 0), 1200);
      await tester.pumpAndSettle();
      expect(find.text('2 / 2'), findsOneWidget);
    });

    testWidgets(
      'upward dismiss fades scrim and HUD faster without shrinking scrim',
      (tester) async {
        await pumpPushedViewer(tester);
        final scrimBox = find.byWidgetPredicate(
          (w) =>
              w is ColoredBox &&
              w.color.r == 0 &&
              w.color.g == 0 &&
              w.color.b == 0 &&
              w.color.a > 0,
        );
        expect(scrimBox, findsOneWidget);
        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(PageView)),
        );
        await gesture.moveBy(const Offset(0, -24));
        await gesture.moveBy(const Offset(0, -68));
        await tester.pump();

        final hudOpacity = find
            .ancestor(
              of: find.byKey(const Key('viewer-page-counter')),
              matching: find.byType(DirectOpacity),
            )
            .evaluate()
            .map((e) => (e.widget as DirectOpacity).opacity)
            .reduce((a, b) => a < b ? a : b);
        final scrimOpacity = tester.widget<ColoredBox>(scrimBox).color.a;
        expect(scrimOpacity, lessThan(1.0));
        expect(hudOpacity, lessThan(scrimOpacity));
        expect(tester.getSize(scrimBox), const Size(800, 600));
        await gesture.up();
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'InteractiveViewer pan/zoom holds semantics and releases on end and dispose',
      (tester) async {
        await pumpViewer(tester, urls: [twoPages.first]);
        expect(AppRootPipelineOwner.isMotionActive, isFalse);

        final viewer = tester.widget<InteractiveViewer>(
          find.byType(InteractiveViewer),
        );
        viewer.onInteractionStart!(ScaleStartDetails());
        viewer.onInteractionStart!(ScaleStartDetails());
        expect(AppRootPipelineOwner.isMotionActive, isTrue);

        viewer.onInteractionEnd!(ScaleEndDetails());
        await tester.binding.delayed(kSemanticsPushInterval * 2);
        await tester.pump();
        expect(AppRootPipelineOwner.isMotionActive, isFalse);

        viewer.onInteractionStart!(ScaleStartDetails());
        expect(AppRootPipelineOwner.isMotionActive, isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.binding.delayed(kSemanticsPushInterval * 2);
        await tester.pump();
        expect(AppRootPipelineOwner.isMotionActive, isFalse);
      },
    );
  });
}
