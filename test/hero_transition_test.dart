import 'dart:async';

import 'package:flutter/rendering.dart'
    show ClipRectLayer, ContainerLayer, Layer, OffsetLayer, TransformLayer;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/icons/app_icons.dart';
import 'package:parfait/app/motion/hero_transition.dart';
import 'package:parfait/app/motion/scroll_hide.dart' show ScrollHiddenChrome;
import 'package:parfait/app/navigation/func_page.dart';
import 'package:parfait/app/navigation/home_shell_metrics.dart';
import 'package:parfait/app/navigation/route_extras.dart';
import 'package:parfait/app/pixiv_image.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/ui/theme/material_host_adapter.dart';
import 'package:parfait/app/widgets/app_top_bar.dart';
import 'package:parfait/app/widgets/func_bottom_nav.dart';
import 'package:parfait/core/entity/illust_store.dart';
import 'package:parfait/core/image/image_worker_providers.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/core/settings/settings_controller.dart';
import 'package:parfait/features/illust/detail/widgets/page_image.dart';
import 'package:parfait/features/illust/viewer/image_viewer_page.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'helpers/connectivity_channels.dart';
import 'helpers/detail_world.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/image_network.dart';
import 'helpers/localized_app.dart';
import 'helpers/pixiv_router.dart';
import 'helpers/view_size.dart';
import 'helpers/waits.dart';

void main() {
  // Every test that builds an image creates the network factory, which
  // listens to connectivity. Unanswered, a cancel's reply lands in a later
  // test's real async as an exception.
  setUp(answerConnectivityChannels);

  Future<({BuildContext root, NavigatorState nav, Route<void> firstRoute})>
  pumpHeroNavigator(WidgetTester tester, {required Widget firstChild}) async {
    setViewSize(tester, const Size(400, 800));
    late BuildContext root;
    late Route<void> firstRoute;
    final heroes = HeroController();
    addTearDown(heroes.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            root = context;
            return Navigator(
              observers: [heroes],
              onGenerateRoute: (_) => firstRoute = FuncPage<void>(
                child: firstChild,
              ).createRoute(root),
            );
          },
        ),
      ),
    );
    final nav = tester.state<NavigatorState>(find.byType(Navigator).last);
    return (root: root, nav: nav, firstRoute: firstRoute);
  }

  // A root page (the viewer) pairs its Hero with the top page of every
  // branch: the same work open in a branch out of sight shared the tag,
  // and the image flew to where that branch had it.
  testWidgets('the viewer pairs only with the branch on screen', (
    tester,
  ) async {
    setViewSize(tester, const Size(390, 844));
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
    final (container, _, _) = await makeWorld();
    final entity = parseIllust(illustJson(42));
    container.read(illustStoreProvider).mergeAll([entity]);
    final router = pixivRouter('/settings');
    await tester.pumpWidget(localizedRouterApp(router, container: container));
    await tester.pump();
    for (final branch in ['/settings', '/recommended']) {
      router.go(branch);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      unawaited(
        router.push<void>(
          '$branch/illust/42',
          extra: IllustRouteExtra(entity: entity, heroScope: 'feed'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.tap(find.byType(DetailPageImage).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull, reason: 'one Hero per tag');
    expect(find.byKey(const ValueKey('illust-hero-shuttle')), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsOneWidget);
  });

  testWidgets(
    'detail page fetches large image once after Hero flight settles',
    (tester) async {
      setViewSize(tester, const Size(390, 844));
      final entity = parseIllust(illustJson(7, width: 400, height: 2000));
      final large = entity.imageUrls.large;
      final copy = entity.previewUrl(PreviewQuality.large);
      final client = HeldBodyClient(
        respond: (request) =>
            {_topSquareUrl, copy, large}.contains('${request.url}')
            ? http.StreamedResponse(
                Stream.value(onePixelPng),
                200,
                request: request,
              )
            : null,
      );
      final (container, _, _) = await makeWorld(
        extraOverrides: [
          imageWorkerProvider.overrideWithValue(
            inProcessImageWorker(() => client),
          ),
          previewQualityProvider.overrideWithValue(PreviewQuality.large),
        ],
      );
      final tag = illustHeroTag('feed', 7);
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        localizedApp(
          container: container,
          navigatorKey: navigatorKey,
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox.square(
              dimension: 180,
              child: Hero(
                tag: tag,
                createRectTween: illustHeroRectTween,
                flightShuttleBuilder: illustHeroFlightShuttleBuilder,
                child: IllustHeroCardFrame(
                  cropAspect: entity.pageAspectRatioAt(0),
                  topSquare: true,
                  child: const ColoredBox(color: Colors.red),
                ),
              ),
            ),
          ),
        ),
      );
      var warmed = false;
      unawaited(
        PixivImage.preload(
          navigatorKey.currentContext!,
          large,
          memCacheWidth: PixivImage.screenDecodeWidthOf(
            navigatorKey.currentContext!,
            listen: false,
          ),
          priority: ImageFetchPriority.foreground,
        ).then((_) => warmed = true),
      );
      await pumpIoUntil(tester, () => warmed);
      unawaited(
        navigatorKey.currentState!.push(
          FuncPage<void>(
            sharedElement: true,
            child: SingleChildScrollView(
              child: DetailPageImage(
                entity: entity,
                index: 0,
                heroTag: tag,
                heroScope: 'feed',
                heroImageUrl: _topSquareUrl,
                heroImageDecodeWidth: 540,
                detailUrl: large,
                downloadMode: false,
                selected: false,
                onToggleSelect: () {},
                onLongPress: () {},
              ),
            ),
          ).createRoute(navigatorKey.currentContext!),
        ),
      );
      await tester.pumpAndSettle();
      expect(client.urls.where((url) => url == large), hasLength(1));
      await unmountPastReleaseGrace(tester);
    },
  );

  testWidgets('Hero flight ignores deactivated endpoints without throwing', (
    tester,
  ) async {
    final host = await pumpHeroNavigator(
      tester,
      firstChild: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: _hero('deactivated-hero', width: 120, height: 120),
        ),
      ),
    );
    unawaited(
      host.nav.push(
        FuncPage<void>(
          sharedElement: true,
          child: Scaffold(
            body: Align(
              alignment: Alignment.center,
              child: _hero('deactivated-hero', width: 320, height: 320),
            ),
          ),
        ).createRoute(host.root),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('illust-hero-shuttle')), findsOneWidget);

    // Deactivate the source route mid-flight so _LiftedEndpoints sees !mounted.
    host.nav.removeRoute(host.firstRoute);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('illust-hero-shuttle')), findsNothing);
  });

  testWidgets(
    'IllustHeroCardFrame renders a borderless clip with its configured radius',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: replicaTheme(Brightness.light),
          home: const IllustHeroCardFrame(
            borderRadius: ParfaitShape.cover,
            child: ColoredBox(color: Colors.red),
          ),
        ),
      );
      expect(find.byType(DecoratedBox), findsNothing);
      final clip = tester.widget<ClipRSuperellipse>(
        find.byType(ClipRSuperellipse),
      );
      expect(clip.borderRadius, ParfaitShape.cover);
    },
  );

  testWidgets(
    'AppTopBar.resolvedHeight matches Android, compact iOS, and embedded bars',
    (tester) async {
      const bar = AppTopBar(title: Text('T'));
      double? measured;
      Future<double> probe(
        TargetPlatform platform, {
        bool embedded = false,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            themeAnimationDuration: Duration.zero,
            theme: replicaTheme(Brightness.light).copyWith(platform: platform),
            home: EmbeddedHeaderScope(
              active: embedded,
              child: Builder(
                builder: (context) {
                  measured = bar.resolvedHeight(context);
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );
        return measured!;
      }

      expect(await probe(TargetPlatform.android), 48.0);
      expect(await probe(TargetPlatform.iOS), 48.0);
      expect(
        await probe(TargetPlatform.windows, embedded: true),
        kDesktopPageHeaderHeight,
      );
    },
  );

  test(
    'illustHeroRectTween matches MaterialRectCenterArcTween circular arc math',
    () {
      // Case 1: deltaX < deltaY (tall diagonal: circle center horizontally
      // aligned with end, sweep <= 90 degrees).
      final card = Rect.fromCenter(
        center: const Offset(100, 600),
        width: 170,
        height: 220,
      );
      final detail = Rect.fromCenter(
        center: const Offset(195, 260),
        width: 390,
        height: 500,
      );
      final tallArc = illustHeroRectTween(card, detail);
      expect(tallArc.lerp(0.0), card);
      expect(tallArc.lerp(1.0), detail);
      final d = detail.center - card.center;
      final expectedRadius = d.distance * d.distance / (2.0 * d.dx.abs());
      final expectedCircleCenter = Offset(
        detail.center.dx - expectedRadius,
        detail.center.dy,
      );
      for (final t in const [0.0, 0.25, 0.5, 0.75, 1.0]) {
        final r = tallArc.lerp(t)!;
        expect(
          (r.center - expectedCircleCenter).distance,
          closeTo(expectedRadius, 1e-6),
        );
        expect(r.width, closeTo(170 + (390 - 170) * t, 1e-6));
        expect(r.height, closeTo(220 + (500 - 220) * t, 1e-6));
      }

      // Case 2: deltaX >= deltaY (wide diagonal: circle center vertically
      // aligned with begin).
      final wideA = Rect.fromCenter(
        center: const Offset(60, 200),
        width: 120,
        height: 120,
      );
      final wideB = Rect.fromCenter(
        center: const Offset(360, 320),
        width: 240,
        height: 240,
      );
      final wideArc = illustHeroRectTween(wideA, wideB);
      final wd = wideB.center - wideA.center;
      final wideRadius = wd.distance * wd.distance / (2.0 * wd.dy.abs());
      final wideCircleCenter = Offset(
        wideA.center.dx,
        wideA.center.dy + wideRadius,
      );
      for (final t in const [0.0, 0.25, 0.5, 0.75, 1.0]) {
        final r = wideArc.lerp(t)!;
        expect(
          (r.center - wideCircleCenter).distance,
          closeTo(wideRadius, 1e-6),
        );
      }

      // Case 3: Pure vertical motion stays linear (within 2dp on-axis threshold).
      final vertical = illustHeroRectTween(
        Rect.fromCenter(
          center: const Offset(200, 600),
          width: 100,
          height: 100,
        ),
        Rect.fromCenter(
          center: const Offset(200, 200),
          width: 300,
          height: 300,
        ),
      );
      expect(vertical.lerp(0.5)!.center, const Offset(200, 400));
    },
  );

  testWidgets(
    'Hero shuttle clip aligns to global screen rect at non-zero offset',
    (tester) async {
      setViewSize(tester, const Size(390, 844));
      final host = await pumpHeroNavigator(
        tester,
        firstChild: Scaffold(
          body: Padding(
            padding: const EdgeInsets.only(left: 120, top: 180),
            child: _hero('clip-offset', width: 100, height: 100),
          ),
        ),
      );
      unawaited(
        host.nav.push(
          FuncPage<void>(
            sharedElement: true,
            child: Scaffold(
              body: Padding(
                padding: const EdgeInsets.only(left: 60, top: 200),
                child: _hero('clip-offset', width: 220, height: 220),
              ),
            ),
          ).createRoute(host.root),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final shuttle = find.byKey(const ValueKey('illust-hero-shuttle'));
      expect(shuttle, findsOneWidget);
      final globalOrigin = tester
          .renderObject<RenderBox>(shuttle)
          .localToGlobal(Offset.zero);
      expect(globalOrigin.dx, greaterThan(0));
      expect(globalOrigin.dy, greaterThan(0));

      final viewSize = tester.view.physicalSize / tester.view.devicePixelRatio;
      final globalClips = <Rect>[];
      void collect(Layer layer, Offset origin) {
        final next = layer is OffsetLayer ? origin + layer.offset : origin;
        if (layer is ClipRectLayer && layer.clipRect != null) {
          final r = layer.clipRect!.shift(origin);
          if (r.height > 0 && r.height < viewSize.height) globalClips.add(r);
        }
        if (layer is ContainerLayer) {
          for (var c = layer.firstChild; c != null; c = c.nextSibling) {
            collect(c, next);
          }
        }
      }

      collect(tester.binding.renderViews.first.debugLayer!, Offset.zero);
      expect(globalClips, isNotEmpty);
      expect(globalClips.first.left, closeTo(0, 0.01));
      expect(globalClips.first.top, closeTo(0, 0.01));
      expect(globalClips.first.right, closeTo(viewSize.width, 0.01));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'HeroChrome fades glass chrome via LiquidGlassFadeLayer with zero rest OpacityLayer',
    (tester) async {
      addTearDown(LiquidGlassDebug.reset);
      late BuildContext chromeCtx;
      await tester.pumpWidget(
        localizedApp(
          home: GlassScope(
            mode: GlassMaterialMode.standard,
            child: LiquidGlassHost(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  const ColoredBox(color: Color(0xFF224466)),
                  Center(
                    child: HeroChrome(
                      child: Builder(
                        builder: (context) {
                          chromeCtx = context;
                          return const SizedBox(
                            width: 140,
                            height: 48,
                            child: LiquidGlassSurface(
                              borderRadius: ParfaitShape.pill,
                              child: SizedBox.expand(),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(_layersOf<LiquidGlassFadeLayer>(tester), isEmpty);
      expect(
        _layersOf<LiquidGlassLayer>(tester).single.debugCaptureId,
        isNotNull,
      );

      final releases = HeroChrome.holdOver(
        ModalRoute.of(chromeCtx),
        const Rect.fromLTWH(0, 0, 800, 800),
        <Object>{},
      );
      expect(releases, hasLength(1));
      await tester.pump();
      expect(_layersOf<LiquidGlassFadeLayer>(tester), isEmpty);
      expect(_layersOf<LiquidGlassLayer>(tester), isEmpty);

      releases.single();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(_layersOf<LiquidGlassFadeLayer>(tester), hasLength(1));
      expect(
        _layersOf<LiquidGlassLayer>(tester).single.debugCaptureId,
        isNotNull,
      );

      await tester.pumpAndSettle();
      expect(_layersOf<LiquidGlassFadeLayer>(tester), isEmpty);
      expect(
        _layersOf<LiquidGlassLayer>(tester).single.debugCaptureId,
        isNotNull,
      );
    },
  );

  testWidgets(
    'Hero Push and Pop lift floating glass FuncBottomNav live with zero stale Pop bitmap',
    (tester) async {
      setViewSize(tester, const Size(390, 844));
      final heroes = HeroController();
      final extent = ValueNotifier<double>(70);
      addTearDown(heroes.dispose);
      addTearDown(extent.dispose);
      addTearDown(LiquidGlassDebug.reset);

      var suppressInPlace = false;
      StateSetter? setHomeState;
      late BuildContext root;
      const destinations = [
        FuncBottomNavDestination(
          icon: AppIcons.home,
          selectedIcon: AppIcons.homeFilled,
          label: 'Home',
        ),
        FuncBottomNavDestination(
          icon: AppIcons.search,
          selectedIcon: AppIcons.searchFilled,
          label: 'Search',
        ),
      ];
      await tester.pumpWidget(
        localizedApp(
          home: GlassScope(
            mode: GlassMaterialMode.standard,
            child: BottomBarStyleScope(
              floatingBottomBar: true,
              child: LiquidGlassHost(
                child: HomeShellChrome(
                  bottomBarExtent: 70,
                  bottomBarVisibleExtent: extent,
                  bottomBarVisibility: kAlwaysCompleteAnimation,
                  onBranchRootScroll: (_) => false,
                  child: Builder(
                    builder: (context) {
                      root = context;
                      return Navigator(
                        observers: [heroes],
                        onGenerateRoute: (_) => FuncPage<void>(
                          child: StatefulBuilder(
                            builder: (_, setState) {
                              setHomeState = setState;
                              return Stack(
                                fit: StackFit.expand,
                                children: [
                                  const ColoredBox(color: Color(0xFF335577)),
                                  SingleChildScrollView(
                                    child: Padding(
                                      padding: const EdgeInsets.only(top: 120),
                                      child: SizedBox(
                                        width: 160,
                                        height: 200,
                                        child: Hero(
                                          tag: 'live-glass-hero',
                                          flightShuttleBuilder:
                                              illustHeroFlightShuttleBuilder,
                                          child: const IllustHeroCardFrame(
                                            child: ColoredBox(
                                              color: Color(0xFFDD4455),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  Align(
                                    alignment: Alignment.bottomCenter,
                                    child: LiquidGlassSuppressionScope(
                                      suppressed: suppressInPlace,
                                      child: FuncBottomNav(
                                        destinations: destinations,
                                        selectedIndex: 0,
                                        onSelected: (_) {},
                                        inert: suppressInPlace,
                                      ),
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                        ).createRoute(root),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(_layersOf<LiquidGlassLayer>(tester), hasLength(1));

      const liftedKey = ValueKey('hero-lifted-floating-glass');
      void expectLiveFlight() {
        expect(find.byKey(liftedKey), findsOneWidget);
        expect(_layersOf<LiquidGlassFadeLayer>(tester), hasLength(1));
        expect(_layersOf<TransformLayer>(tester), isNotEmpty);
        final panes = _layersOf<LiquidGlassLayer>(tester);
        expect(panes, hasLength(1));
        expect(panes.single.debugCaptureId, isNotNull);
      }

      final nav = tester.state<NavigatorState>(find.byType(Navigator).last);
      unawaited(
        nav.push(
          FuncPage<void>(
            sharedElement: true,
            child: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: Color(0xFF1A2230)),
                Align(
                  alignment: Alignment.topCenter,
                  child: SizedBox(
                    width: 390,
                    height: 420,
                    child: Hero(
                      tag: 'live-glass-hero',
                      flightShuttleBuilder: illustHeroFlightShuttleBuilder,
                      child: const ColoredBox(color: Color(0xFFDD4455)),
                    ),
                  ),
                ),
              ],
            ),
          ).createRoute(root),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expectLiveFlight();
      final firstFadeLayer = _layersOf<LiquidGlassFadeLayer>(tester).single;
      await tester.pump(const Duration(milliseconds: 32));
      expect(
        identical(
          _layersOf<LiquidGlassFadeLayer>(tester).single,
          firstFadeLayer,
        ),
        isTrue,
        reason:
            'RenderLiftedFloatingGlass reuses its cached LiquidGlassFadeLayer',
      );
      await tester.pumpAndSettle();
      expect(find.byKey(liftedKey), findsNothing);

      // Covered BranchRootScaffold (suppressed inert bar) still lifts live glass on Pop.
      setHomeState!(() => suppressInPlace = true);
      await tester.pump();
      nav.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      expectLiveFlight();
      await tester.pumpAndSettle();
      expect(find.byKey(liftedKey), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Hero flight does not lift a scroll-hidden or off-screen floating LiftableBar',
    (tester) async {
      setViewSize(tester, const Size(390, 844));
      final heroes = HeroController();
      final extent = ValueNotifier<double>(70);
      addTearDown(heroes.dispose);
      addTearDown(extent.dispose);
      addTearDown(LiquidGlassDebug.reset);

      late BuildContext root;
      late Route<dynamic> homeRoute;
      const destinations = [
        FuncBottomNavDestination(
          icon: AppIcons.home,
          selectedIcon: AppIcons.homeFilled,
          label: 'Home',
        ),
        FuncBottomNavDestination(
          icon: AppIcons.search,
          selectedIcon: AppIcons.searchFilled,
          label: 'Search',
        ),
      ];
      await tester.pumpWidget(
        localizedApp(
          home: GlassScope(
            mode: GlassMaterialMode.standard,
            child: BottomBarStyleScope(
              floatingBottomBar: true,
              child: LiquidGlassHost(
                child: HomeShellChrome(
                  bottomBarExtent: 70,
                  bottomBarVisibleExtent: extent,
                  bottomBarVisibility: kAlwaysDismissedAnimation,
                  onBranchRootScroll: (_) => false,
                  child: Builder(
                    builder: (context) {
                      root = context;
                      return Navigator(
                        observers: [heroes],
                        onGenerateRoute: (_) => homeRoute = FuncPage<void>(
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              const ColoredBox(color: Color(0xFF335577)),
                              SingleChildScrollView(
                                child: Padding(
                                  padding: const EdgeInsets.only(top: 120),
                                  child: SizedBox(
                                    width: 160,
                                    height: 200,
                                    child: Hero(
                                      tag: 'hidden-bar-hero',
                                      flightShuttleBuilder:
                                          illustHeroFlightShuttleBuilder,
                                      child: const IllustHeroCardFrame(
                                        child: ColoredBox(
                                          color: Color(0xFFDD4455),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              Align(
                                alignment: Alignment.bottomCenter,
                                child: ScrollHiddenChrome(
                                  visibility: kAlwaysDismissedAnimation,
                                  child: FuncBottomNav(
                                    destinations: destinations,
                                    selectedIndex: 0,
                                    onSelected: (_) {},
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ).createRoute(root),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        LiftableBar.describeFloatingLiveIn([
          homeRoute,
        ], screenSize: const Size(390, 844)),
        isNull,
      );

      final nav = tester.state<NavigatorState>(find.byType(Navigator).last);
      unawaited(
        nav.push(
          FuncPage<void>(
            sharedElement: true,
            child: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: Color(0xFF1A2230)),
                Align(
                  alignment: Alignment.topCenter,
                  child: SizedBox(
                    width: 390,
                    height: 420,
                    child: Hero(
                      tag: 'hidden-bar-hero',
                      flightShuttleBuilder: illustHeroFlightShuttleBuilder,
                      child: const ColoredBox(color: Color(0xFFDD4455)),
                    ),
                  ),
                ),
              ],
            ),
          ).createRoute(root),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byKey(const ValueKey('illust-hero-shuttle')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('hero-lifted-floating-glass')),
        findsNothing,
      );
      await tester.pumpAndSettle();

      // An offscreen floating LiftableBar (even without ScrollHiddenChrome
      // Visibility) is also filtered out by screenSize intersection.
      late BuildContext offscreenCtx;
      await tester.pumpWidget(
        localizedApp(
          home: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: 0,
                top: 900,
                width: 240,
                height: 56,
                child: LiftableBar(
                  floating: true,
                  floatingBuilder: (_) =>
                      const SizedBox(width: 240, height: 56),
                  child: Builder(
                    builder: (context) {
                      offscreenCtx = context;
                      return const SizedBox(width: 240, height: 56);
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(
        LiftableBar.describeFloatingLiveIn([
          ModalRoute.of(offscreenCtx)!,
        ], screenSize: const Size(390, 844)),
        isNull,
      );
      expect(tester.takeException(), isNull);
    },
  );
}

List<T> _layersOf<T extends Layer>(WidgetTester tester) {
  final found = <T>[];
  void walk(Layer layer) {
    if (layer is T) found.add(layer);
    if (layer is ContainerLayer) {
      for (var c = layer.firstChild; c != null; c = c.nextSibling) {
        walk(c);
      }
    }
  }

  walk(tester.binding.renderViews.first.debugLayer!);
  return found;
}

/// A red Hero flying with the production shuttle builder.
Hero _hero(Object tag, {double? width, double? height}) => Hero(
  tag: tag,
  flightShuttleBuilder: illustHeroFlightShuttleBuilder,
  child: ColoredBox(
    color: Colors.red,
    child: SizedBox(width: width, height: height),
  ),
);

const _topSquareUrl =
    'https://i.pximg.net/c/540x540_70/img-master/img/7_p0_square1200.jpg';
