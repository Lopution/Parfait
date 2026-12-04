import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderViewport, ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_color_utilities/material_color_utilities.dart'
    show Hct;

import 'package:parfait/app/layout/deferred_cache_scroll_view.dart';
import 'package:parfait/app/layout/keyboard_inset_hold.dart';
import 'package:parfait/app/layout/window_layout_spec.dart';
import 'package:parfait/app/motion/app_overlays.dart';
import 'package:parfait/app/motion/liftable_chrome.dart';
import 'package:parfait/app/navigation/route_animation.dart';
import 'package:parfait/app/scroll_behavior.dart';
import 'package:parfait/app/ui/theme/material_host_adapter.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/app_snack_bar.dart';
import 'package:parfait/app/widgets/card_actions/card_action_sheet.dart';
import 'package:parfait/app/widgets/card_actions/ios_card_context_menu.dart';
import 'package:parfait/app/widgets/scroll_edge_fade.dart';
import 'package:parfait/core/debug/frame_probe.dart';
import 'package:parfait/core/settings/app_settings.dart';

import 'helpers/card_world.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/localized_app.dart';
import 'helpers/prompt_host.dart';
import 'helpers/view_size.dart';

void main() {
  test(
    'ParfaitColorEngine enforces WCAG AA & tinted chroma cap across full matrix',
    () {
      final modes = [
        (brightness: Brightness.light, pureBlack: false),
        (brightness: Brightness.dark, pureBlack: false),
        (brightness: Brightness.dark, pureBlack: true),
      ];
      for (final palette in ParfaitPaletteSeeds.presets) {
        for (final style in ThemeColorStyle.values) {
          for (final mode in modes) {
            final tokens = ParfaitColorEngine.resolve(
              brightness: mode.brightness,
              pureBlack: mode.pureBlack,
              accentPalette: palette,
              colorStyle: style,
            );
            final tag = '$palette/$style/${mode.brightness}/${mode.pureBlack}';
            expect(
              ParfaitColorEngine.contrastRatio(
                tokens.onAccent,
                tokens.accentFill,
              ),
              greaterThanOrEqualTo(4.6),
              reason: '$tag fill contrast',
            );
            for (final surfaceSet in [
              tokens.surfaces,
              tokens.elevatedSurfaces,
            ]) {
              for (final bg in [
                surfaceSet.pageGallery,
                surfaceSet.pageGrouped,
                surfaceSet.group,
              ]) {
                expect(
                  ParfaitColorEngine.contrastRatio(tokens.accentText, bg),
                  greaterThanOrEqualTo(4.6),
                  reason: '$tag text contrast',
                );
                expect(
                  ParfaitColorEngine.contrastRatio(tokens.accentGraphic, bg),
                  greaterThanOrEqualTo(3.1),
                  reason: '$tag graphic contrast',
                );
                if (style == ThemeColorStyle.tinted) {
                  expect(
                    Hct.fromInt(bg.toARGB32()).chroma,
                    lessThanOrEqualTo(kParfaitTintedSurfaceMaxChroma),
                    reason: '$tag tinted surface chroma',
                  );
                }
              }
            }
            if (mode.brightness == Brightness.dark) {
              expect(
                tokens.elevatedSurfaces.group.computeLuminance(),
                greaterThan(tokens.surfaces.group.computeLuminance()),
                reason: '$tag dark elevated +1 lift',
              );
            }
          }
        }
      }
    },
  );

  test(
    'ThemeAppearanceSettings round-trips through JSON and defaults cleanly on legacy payloads',
    () {
      const custom = ThemeAppearanceSettings(
        accentPalette: AccentPalette.custom,
        customAccentArgb: 0xFF3388FF,
        colorStyle: ThemeColorStyle.tinted,
        glassMode: GlassMaterialMode.standard,
        tabTransition: TabTransitionStyle.fade,
      );
      final decoded = ThemeAppearanceSettings.fromJson(custom.toJsonFields());
      expect(decoded, custom);
      expect(
        ThemeAppearanceSettings.fromJson(const <String, dynamic>{}),
        ThemeAppearanceSettings.defaults,
      );

      final settings = AppSettings.defaults().copyWith(appearance: custom);
      final persisted = AppSettings.fromJson(settings.toJson());
      expect(persisted.appearance, custom);
      final legacy = AppSettings.fromJson(
        Map<String, dynamic>.of(settings.toJson())
          ..remove('accentPalette')
          ..remove('customAccentArgb')
          ..remove('themeColorStyle')
          ..remove('glassMaterialMode')
          ..remove('tabTransitionStyle'),
      );
      expect(legacy.appearance, ThemeAppearanceSettings.defaults);
    },
  );

  testWidgets('ParfaitThemeScope synchronizes dark subtree inside light host', (
    tester,
  ) async {
    Brightness? outerBrightness;
    Brightness? innerBrightness;
    await tester.pumpWidget(
      localizedApp(
        theme: replicaTheme(Brightness.light),
        home: Builder(
          builder: (context) {
            outerBrightness = ParfaitTheme.of(context).brightness;
            return ParfaitThemeScope.dark(
              context: context,
              child: Builder(
                builder: (innerContext) {
                  innerBrightness = ParfaitTheme.of(innerContext).brightness;
                  return const SizedBox.shrink();
                },
              ),
            );
          },
        ),
      ),
    );
    expect(outerBrightness, Brightness.light);
    expect(innerBrightness, Brightness.dark);
  });

  testWidgets(
    'ParfaitTextField renders without Scaffold and resolves ProcessText labels',
    (tester) async {
      late List<ParfaitContextMenuAction> resolved;
      await tester.pumpWidget(
        localizedApp(
          theme: replicaTheme(Brightness.light),
          home: SizedBox(
            width: 320,
            child: Builder(
              builder: (context) {
                resolved = resolveParfaitContextMenuActions(context, [
                  ContextMenuButtonItem(
                    type: ContextMenuButtonType.copy,
                    onPressed: () {},
                  ),
                  ContextMenuButtonItem(
                    type: ContextMenuButtonType.custom,
                    label: 'Translate',
                    onPressed: () {},
                  ),
                ]);
                return SizedBox(
                  width: 320,
                  height: 240,
                  child: Stack(
                    children: [
                      const Positioned(
                        left: 0,
                        right: 0,
                        top: 0,
                        child: ParfaitTextField(
                          labelText: 'Tag',
                          hintText: 'Search',
                        ),
                      ),
                      Positioned.fill(
                        child: ParfaitContextMenuBar(
                          primaryAnchor: const Offset(160, 120),
                          preferVertical: false,
                          actions: resolved,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      );
      expect(find.byType(ParfaitTextField), findsOneWidget);
      expect(resolved.length, 2);
      expect(resolved.first.label, isNotEmpty);
      expect(resolved.last.label, 'Translate');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Desktop PromptHost stacks up to 3 banners when stack: true', (
    tester,
  ) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      WindowEnvironmentOverride(
        targetPlatform: TargetPlatform.linux,
        child: localizedApp(
          theme: replicaTheme(Brightness.light),
          builder: promptHostBuilder,
          home: Builder(
            builder: (context) {
              ctx = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    for (var i = 1; i <= 4; i++) {
      showAppSnackBar(
        ctx,
        'Banner $i',
        kind: PromptKind.success,
        stack: true,
        duration: const Duration(seconds: 30),
      );
    }
    await tester.pumpAndSettle();
    expect(find.text('Banner 1'), findsNothing);
    expect(find.text('Banner 2'), findsOneWidget);
    expect(find.text('Banner 3'), findsOneWidget);
    expect(find.text('Banner 4'), findsOneWidget);
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'ParfaitScaffold top fade scrim, tab bar, and ScrollEdgeFade emit zero ShaderMaskLayer',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        localizedApp(
          theme: replicaTheme(Brightness.light),
          home: DefaultParfaitTabController(
            length: 4,
            child: ParfaitScaffold(
              extendBodyBehindAppBar: true,
              topFadeScrim: true,
              appBar: const ParfaitTopBar(
                title: Text('Gallery'),
                bottom: ParfaitTabBar(
                  labels: ['Recommended', 'Illustrations', 'Manga', 'Novels'],
                ),
              ),
              body: ScrollEdgeFade(
                axis: Axis.vertical,
                initialAfter: true,
                child: ListView.builder(
                  controller: scroll,
                  itemCount: 40,
                  itemBuilder: (_, i) =>
                      SizedBox(height: 60, child: Text('Item $i')),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      scroll.jumpTo(120);
      await tester.pumpAndSettle();

      final rootLayer = tester.binding.renderViews.first.debugLayer!;
      final census = LayerCensus.ofLayer(rootLayer);
      expect(census.offscreen['shaderMask'] ?? 0, 0);
      expect(census.offscreen['saveLayerClip'] ?? 0, 0);
    },
  );

  testWidgets(
    'ParfaitScaffold exposes topBarExtensionOf and handles iOS status-bar tap-to-top',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      double reportedExtension = -1;
      await tester.pumpWidget(
        WindowEnvironmentOverride(
          targetPlatform: TargetPlatform.iOS,
          child: MediaQuery(
            data: const MediaQueryData(padding: EdgeInsets.only(top: 44)),
            child: localizedApp(
              theme: replicaTheme(Brightness.light),
              home: PrimaryScrollController(
                controller: scroll,
                automaticallyInheritForPlatforms: const {},
                child: DefaultParfaitTabController(
                  length: 2,
                  child: ParfaitScaffold(
                    appBar: const ParfaitTopBar(
                      title: Text('Feed'),
                      bottom: ParfaitTabBar(labels: ['One', 'Two']),
                    ),
                    body: Builder(
                      builder: (context) {
                        reportedExtension =
                            ParfaitScaffoldScope.topBarExtensionOf(context);
                        return ListView.builder(
                          controller: scroll,
                          itemCount: 50,
                          itemBuilder: (_, i) =>
                              SizedBox(height: 64, child: Text('Row $i')),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(reportedExtension, ParfaitTabBar.height);

      scroll.jumpTo(400);
      await tester.pump();
      expect(scroll.offset, 400);

      await tester.tapAt(const Offset(100, 12));
      await tester.pumpAndSettle();
      expect(scroll.offset, 0);
    },
  );

  testWidgets(
    'ParfaitPageSearchBar springs clear button on focus/text and supports Ctrl+F select-all',
    (tester) async {
      final controller = TextEditingController(text: 'sakura');
      final focus = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);
      await tester.pumpWidget(
        WindowEnvironmentOverride(
          targetPlatform: TargetPlatform.linux,
          child: localizedApp(
            theme: replicaTheme(Brightness.light),
            home: Builder(
              builder: (context) => ParfaitPageSearchBar.shortcutHost(
                context: context,
                focusNode: focus,
                controller: controller,
                child: ParfaitScaffold(
                  body: const Center(child: Text('Body')),
                  floatingSearchBar: ParfaitPageSearchBar(
                    controller: controller,
                    focusNode: focus,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ParfaitPageSearchBar), findsOneWidget);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isTrue);
      expect(controller.selection.baseOffset, 0);
      expect(controller.selection.extentOffset, 'sakura'.length);
    },
  );

  test('AndroidDragPhysics keeps zero dead-zone and bounded linear carry', () {
    const physics = AndroidDragPhysics(parent: FuncScrollPhysics());
    expect(physics.dragStartDistanceMotionThreshold, isNull);
    expect(physics.carriedMomentum(0), 0);
    expect(physics.carriedMomentum(1000), closeTo(350, 0.01));
    expect(physics.carriedMomentum(10000), 1800);
    expect(physics.carriedMomentum(-10000), -1800);
  });

  testWidgets(
    'ParfaitCardContextMenu opens on Android with zero live BackdropFilter layers',
    (tester) async {
      setViewSize(tester, const Size(360, 780));
      final (container, _, _) = await makeCardWorld();
      final entity = parseIllust(illustJson(42));
      await tester.pumpWidget(
        WindowEnvironmentOverride(
          targetPlatform: TargetPlatform.android,
          child: localizedApp(
            container: container,
            theme: replicaTheme(Brightness.light),
            body: Builder(
              builder: (context) => ParfaitButton.primary(
                onPressed: () => showCardActionSheet(context, entity),
                child: const Text('OpenPreview'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OpenPreview'));
      await tester.pumpAndSettle();

      expect(find.byType(ParfaitCardContextMenu), findsOneWidget);
      final rootLayer = tester.binding.renderViews.first.debugLayer!;
      final census = LayerCensus.ofLayer(rootLayer);
      expect(census.offscreen['backdrop'] ?? 0, 0);
      expect(census.offscreen['saveLayerClip'] ?? 0, 0);
    },
  );

  testWidgets(
    'ParfaitSheet morphs between floating island and edge-docked detent',
    (tester) async {
      setViewSize(tester, const Size(390, 844));
      await tester.pumpWidget(
        localizedApp(
          theme: replicaTheme(Brightness.dark),
          body: Builder(
            builder: (context) => ParfaitButton.primary(
              onPressed: () => showAppBottomSheet<void>(
                context: context,
                showDragHandle: true,
                builder: (_) => ListView.builder(
                  itemCount: 30,
                  itemBuilder: (_, i) =>
                      SizedBox(height: 48, child: Text('Sheet item $i')),
                ),
              ),
              child: const Text('OpenSheet'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OpenSheet'));
      await tester.pumpAndSettle();

      final sheetState = tester.state<ParfaitSheetState>(
        find.byType(ParfaitSheet),
      );
      expect(sheetState.expandProgress, 0.0);
      final floatingRect = tester.getRect(
        find
            .descendant(
              of: find.byType(ParfaitSheet),
              matching: find.byType(ClipRSuperellipse),
            )
            .first,
      );
      expect(floatingRect.left, greaterThan(0));
      expect(floatingRect.right, lessThan(390));

      sheetState.setExpanded(true);
      await tester.pumpAndSettle();
      expect(sheetState.expandProgress, closeTo(1.0, 0.01));
      final dockedRect = tester.getRect(
        find
            .descendant(
              of: find.byType(ParfaitSheet),
              matching: find.byType(ClipRSuperellipse),
            )
            .first,
      );
      expect(dockedRect.left, closeTo(0, 0.5));
      expect(dockedRect.right, closeTo(390, 0.5));
    },
  );

  testWidgets(
    'ParfaitMenu supports keyboard selection and fires callback after retract settles',
    (tester) async {
      String? chosen;
      var menuVisibleOnCallback = false;
      await tester.pumpWidget(
        localizedApp(
          theme: replicaTheme(Brightness.light),
          body: Center(
            child: ParfaitMenuAnchor<String>(
              items: const [
                ParfaitMenuItem(value: 'first', label: 'First'),
                ParfaitMenuItem(value: 'second', label: 'Second'),
              ],
              onSelected: (_, value) {
                menuVisibleOnCallback = find
                    .text('Second')
                    .evaluate()
                    .isNotEmpty;
                chosen = value;
              },
              builder: (_, open, _) => ParfaitButton.primary(
                onPressed: open,
                child: const Text('MenuTrigger'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('MenuTrigger'));
      await tester.pumpAndSettle();
      expect(find.text('First'), findsOneWidget);
      expect(find.text('Second'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      // Immediately after Enter while retract runs, callback has not fired yet.
      await tester.pump();
      expect(chosen, isNull);
      await tester.pumpAndSettle();
      expect(chosen, 'second');
      expect(menuVisibleOnCallback, isFalse);
    },
  );

  testWidgets(
    'DeferredCacheExtent waits for RouteAnimationScope settlement and KeyboardInsetHold freezes covered viewInsets',
    (tester) async {
      final routeAnim = AnimationController(
        vsync: tester,
        duration: const Duration(milliseconds: 300),
      );
      final coverAnim = AnimationController(
        vsync: tester,
        duration: const Duration(milliseconds: 300),
      );
      addTearDown(routeAnim.dispose);
      addTearDown(coverAnim.dispose);

      var observedInset = -1.0;
      Widget buildScene(double keyboardInset) => MediaQuery(
        data: MediaQueryData(
          size: const Size(390, 844),
          viewInsets: EdgeInsets.only(bottom: keyboardInset),
        ),
        child: localizedApp(
          theme: replicaTheme(Brightness.light),
          home: RouteAnimationScope(
            animation: routeAnim,
            child: KeyboardInsetHold(
              secondaryAnimation: coverAnim,
              child: Builder(
                builder: (context) {
                  observedInset = MediaQuery.viewInsetsOf(context).bottom;
                  return DeferredCacheScrollView(
                    scrollCacheExtent: const ScrollCacheExtent.pixels(500),
                    slivers: [
                      SliverList.builder(
                        itemCount: 20,
                        itemBuilder: (_, i) =>
                            SizedBox(height: 80, child: Text('Row $i')),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );

      routeAnim.forward();
      await tester.pumpWidget(buildScene(0));
      await tester.pump(const Duration(milliseconds: 50));
      final viewport = tester.renderObject<RenderViewport>(
        find.byType(Viewport),
      );
      expect(viewport.scrollCacheExtent, const ScrollCacheExtent.pixels(0));

      // Once the route push settles, cacheExtent expands to 500px.
      await tester.pumpAndSettle();
      expect(viewport.scrollCacheExtent, const ScrollCacheExtent.pixels(500));

      // Covering the route freezes viewInsets when IME opens on foreground.
      coverAnim.value = 1.0;
      await tester.pumpWidget(buildScene(300));
      await tester.pump();
      expect(observedInset, 0.0);
    },
  );

  testWidgets(
    'LiquidGlassSurface honors none/standard/ultra tiers, LayerCensus budgets, reduceMotion, suppression, and compiles shader',
    (tester) async {
      // Verify the clean-room GLSL fragment shader compiles & bundles cleanly.
      final program = await ui.FragmentProgram.fromAsset(
        'shaders/liquid_glass.frag',
      );
      expect(program, isNotNull);

      Widget harness({
        required GlassMaterialMode mode,
        bool reduceMotion = false,
        bool suppressed = false,
      }) => MediaQuery(
        data: MediaQueryData(
          size: const Size(390, 844),
          disableAnimations: reduceMotion,
        ),
        child: localizedApp(
          theme: replicaTheme(Brightness.light),
          home: GlassScope(
            mode: mode,
            child: LiquidGlassHost(
              child: LiquidGlassSuppressionScope(
                suppressed: suppressed,
                child: const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      LiquidGlassSurface(
                        borderRadius: ParfaitShape.pill,
                        child: SizedBox(width: 240, height: 56),
                      ),
                      SizedBox(height: 16),
                      LiquidGlassSurface(
                        borderRadius: ParfaitShape.pill,
                        child: SizedBox(width: 120, height: 48),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      LayerCensus readCensus() =>
          LayerCensus.ofLayer(tester.binding.renderViews.first.debugLayer!);

      // Default `none`: zero BackdropFilterLayer, zero saveLayerClip.
      await tester.pumpWidget(harness(mode: GlassMaterialMode.none));
      await tester.pump();
      final noneCensus = readCensus();
      expect(noneCensus.offscreen['backdrop'] ?? 0, 0);
      expect(noneCensus.offscreen['saveLayerClip'] ?? 0, 0);

      // `standard`: grouped BackdropFilter, <= 3 backdrop layers, zero saveLayerClip.
      await tester.pumpWidget(harness(mode: GlassMaterialMode.standard));
      await tester.pump();
      final stdCensus = readCensus();
      expect(stdCensus.offscreen['backdrop'] ?? 0, inInclusiveRange(1, 3));
      expect(stdCensus.offscreen['saveLayerClip'] ?? 0, 0);

      // `ultra` on test Skia backend falls back cleanly to `standard` (never throws).
      await tester.pumpWidget(harness(mode: GlassMaterialMode.ultra));
      await tester.pump();
      final ultraFallbackCensus = readCensus();
      expect(
        ultraFallbackCensus.offscreen['backdrop'] ?? 0,
        inInclusiveRange(1, 3),
      );
      expect(ultraFallbackCensus.offscreen['saveLayerClip'] ?? 0, 0);

      // `reduceMotion` forces `none` -> zero backdrop layers.
      await tester.pumpWidget(
        harness(mode: GlassMaterialMode.standard, reduceMotion: true),
      );
      await tester.pump();
      final reducedCensus = readCensus();
      expect(reducedCensus.offscreen['backdrop'] ?? 0, 0);

      // `LiquidGlassSuppressionScope` (SnapshotWidget) forces `none`.
      await tester.pumpWidget(
        harness(mode: GlassMaterialMode.standard, suppressed: true),
      );
      await tester.pump();
      final suppressedCensus = readCensus();
      expect(suppressedCensus.offscreen['backdrop'] ?? 0, 0);
    },
  );

  testWidgets(
    'LiftableBar.captureFloatingIn skips isolated BackdropFilterLayer capture under active glass',
    (tester) async {
      late BuildContext barContext;
      Widget buildHarness(GlassMaterialMode mode) => localizedApp(
        home: ParfaitTheme(
          data: ParfaitThemeData.resolve(brightness: Brightness.light),
          child: GlassScope(
            mode: mode,
            child: LiquidGlassHost(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: LiftableBar(
                  floating: true,
                  child: Builder(
                    builder: (context) {
                      barContext = context;
                      return const SizedBox(
                        width: 240,
                        height: 56,
                        child: LiquidGlassSurface(
                          borderRadius: ParfaitShape.pill,
                          child: SizedBox.expand(),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      // Default `none`: isolated floating RepaintBoundary captures cleanly.
      await tester.pumpWidget(buildHarness(GlassMaterialMode.none));
      await tester.pump();
      final noneRoute = ModalRoute.of(barContext)!;
      final noneCapture = LiftableBar.captureFloatingIn(
        [noneRoute],
        const Rect.fromLTWH(0, 500, 800, 100),
        1.0,
      );
      expect(noneCapture, isNotNull);
      noneCapture?.image.dispose();

      // Active `standard` glass: isolated capture returns null so Hero flights
      // fall back to composited screen bands with zero black-edge artifacts.
      await tester.pumpWidget(buildHarness(GlassMaterialMode.standard));
      await tester.pump();
      final glassRoute = ModalRoute.of(barContext)!;
      final glassCapture = LiftableBar.captureFloatingIn(
        [glassRoute],
        const Rect.fromLTWH(0, 500, 800, 100),
        1.0,
      );
      expect(glassCapture, isNull);
    },
  );

  test(
    'DesktopTranslucencyPolicy guards focus loss, reduceTransparency, OS support, and Windows maximize corners',
    () {
      final macActive = DesktopTranslucencyPolicy.resolve(
        platform: TargetPlatform.macOS,
        isActive: true,
        isMaximized: false,
        reduceTransparency: false,
      );
      expect(macActive.useNativeTranslucency, isTrue);
      expect(macActive.useRoundedWindowCorners, isFalse);

      // Focus loss & reduceTransparency force opaque fallback.
      expect(
        DesktopTranslucencyPolicy.resolve(
          platform: TargetPlatform.macOS,
          isActive: false,
          isMaximized: false,
          reduceTransparency: false,
        ).useNativeTranslucency,
        isFalse,
      );
      expect(
        DesktopTranslucencyPolicy.resolve(
          platform: TargetPlatform.windows,
          isActive: true,
          isMaximized: false,
          reduceTransparency: true,
        ).useNativeTranslucency,
        isFalse,
      );
      // Linux stays opaque.
      expect(
        DesktopTranslucencyPolicy.resolve(
          platform: TargetPlatform.linux,
          isActive: true,
          isMaximized: false,
          reduceTransparency: false,
        ).useNativeTranslucency,
        isFalse,
      );
      // Windows 11 toggles rounded corners off when maximized and restores them.
      expect(
        DesktopTranslucencyPolicy.resolve(
          platform: TargetPlatform.windows,
          isActive: true,
          isMaximized: false,
          reduceTransparency: false,
        ).useRoundedWindowCorners,
        isTrue,
      );
      expect(
        DesktopTranslucencyPolicy.resolve(
          platform: TargetPlatform.windows,
          isActive: true,
          isMaximized: true,
          reduceTransparency: false,
        ).useRoundedWindowCorners,
        isFalse,
      );
    },
  );
}
