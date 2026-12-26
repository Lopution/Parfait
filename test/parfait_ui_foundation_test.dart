import 'dart:async';

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kMiddleMouseButton, kPressTimeout;
import 'package:flutter/rendering.dart';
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
import 'package:parfait/app/widgets/middle_click_region.dart';
import 'package:parfait/app/widgets/scroll_edge_fade.dart';
import 'package:parfait/app/widgets/settings/settings_group.dart';
import 'package:parfait/core/settings/app_settings.dart';

import 'helpers/card_world.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/localized_app.dart';
import 'helpers/prompt_host.dart';
import 'helpers/view_size.dart';

Widget _lightApp(Widget home, {TransitionBuilder? builder}) => localizedApp(
  theme: replicaTheme(Brightness.light),
  builder: builder,
  home: home,
);

Map<String, int> _offscreen(WidgetTester tester) =>
    _countOffscreenLayers(tester.binding.renderViews.first.debugLayer!);

void main() {
  test(
    'ParfaitColorEngine enforces WCAG AA & tinted chroma cap across full matrix',
    () {
      final modes = [
        (brightness: Brightness.light, pureBlack: false),
        (brightness: Brightness.dark, pureBlack: false),
        (brightness: Brightness.dark, pureBlack: true),
      ];
      void expectRatio(Color fg, Color bg, double min, String r) => expect(
        ParfaitColorEngine.contrastRatio(fg, bg),
        greaterThanOrEqualTo(min),
        reason: r,
      );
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
            expectRatio(tokens.onAccent, tokens.accentFill, 4.6, '$tag fill');
            for (final s in [tokens.surfaces, tokens.elevatedSurfaces]) {
              for (final bg in [s.pageGallery, s.pageGrouped, s.group]) {
                expectRatio(tokens.accentText, bg, 4.6, '$tag text contrast');
                expectRatio(tokens.accentGraphic, bg, 3.1, '$tag graphic');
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
            for (final p in [
              tokens.networkProbeSuccess,
              tokens.networkProbeWarning,
              tokens.networkProbeError,
              tokens.networkProbeEch,
              tokens.networkProbeNoSni,
              tokens.networkProbeNeutral,
            ]) {
              expectRatio(p.foreground, p.background, 4.5, '$tag probe badge');
            }
          }
        }
      }
      // Scheme A token ladder & ui.dart exports.
      const r6 = BorderRadius.all(Radius.circular(6));
      expect((ParfaitShape.badge, ParfaitShape.cover), (r6, r6));
      expect(
        ParfaitShape.coverCompact,
        const BorderRadius.all(Radius.circular(4)),
      );
      expect(ParfaitShape.artwork, const BorderRadius.all(Radius.circular(12)));
      final s = (
        ParfaitSpacing.lgPlus,
        ParfaitSpacing.xl,
        ParfaitSpacing.xxl,
        ParfaitSpacing.xxxl,
        ParfaitSpacing.dialogPadding,
      );
      expect(s, (20, 24, 32, 48, const EdgeInsets.all(24)));
      final base = ParfaitThemeData.resolve(brightness: Brightness.light);
      expect(base.typography.bodyMedium.tabular.fontFeatures, isNotEmpty);
      expect(
        parfaitThemeForCustomSurface(
          base: base,
          brightness: Brightness.dark,
          background: const Color(0xFF101010),
          foreground: const Color(0xFFEEEEEE),
          secondary: const Color(0xFFAAAAAA),
        ).brightness,
        Brightness.dark,
      );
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

    // Light host with non-Sakura custom palette & pureBlack preference carries
    // them into ParfaitThemeScope.dark instead of resetting to Sakura default.
    ParfaitThemeData? customDark;
    await tester.pumpWidget(
      localizedApp(
        theme: replicaTheme(
          Brightness.light,
          pureBlack: true,
          appearance: const ThemeAppearanceSettings(
            accentPalette: AccentPalette.custom,
            customAccentArgb: 0xFF1E88E5,
            colorStyle: ThemeColorStyle.tinted,
          ),
        ),
        home: Builder(
          builder: (context) => ParfaitThemeScope.dark(
            context: context,
            child: Builder(
              builder: (innerContext) {
                customDark = ParfaitTheme.of(innerContext);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(customDark!.accentPalette, AccentPalette.custom);
    expect(customDark!.customAccentArgb, 0xFF1E88E5);
    expect(customDark!.colorStyle, ThemeColorStyle.tinted);
    expect(customDark!.pureBlack, isTrue);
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
      expect(find.text('Search'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(ParfaitTextField),
          matching: find.byType(FadeTransition),
        ),
        findsNothing,
      );
      await tester.enterText(find.byType(EditableText), 'pixiv');
      await tester.pump();
      expect(find.text('Search'), findsNothing);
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

      final offscreen = _offscreen(tester);
      expect(offscreen['shaderMask'] ?? 0, 0);
      expect(offscreen['saveLayerClip'] ?? 0, 0);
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

      focus.unfocus();
      await tester.pumpWidget(
        WindowEnvironmentOverride(
          targetPlatform: TargetPlatform.android,
          child: localizedApp(
            theme: replicaTheme(Brightness.light),
            home: Builder(
              builder: (c) => ParfaitPageSearchBar.shortcutHost(
                context: c,
                focusNode: focus,
                controller: controller,
                child: const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final f = find.descendant(
        of: find.byType(Actions),
        matching: find.byType(Focus),
      );
      expect(tester.widget<Focus>(f.first).autofocus, isFalse);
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
      final offscreen = _offscreen(tester);
      expect(offscreen['backdrop'] ?? 0, 0);
      expect(offscreen['saveLayerClip'] ?? 0, 0);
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

      Rect sheetRect() => tester.getRect(
        find
            .descendant(
              of: find.byType(ParfaitSheet),
              matching: find.byType(ClipRSuperellipse),
            )
            .first,
      );
      final sheetState = tester.state<ParfaitSheetState>(
        find.byType(ParfaitSheet),
      );
      expect(sheetState.expandProgress, 0.0);
      final floatingRect = sheetRect();
      expect(floatingRect.left, greaterThan(0));
      expect(floatingRect.right, lessThan(390));

      sheetState.setExpanded(true);
      await tester.pumpAndSettle();
      expect(sheetState.expandProgress, closeTo(1.0, 0.01));
      final dockedRect = sheetRect();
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
    'LiquidGlassSurface honors none/standard tiers, LayerCensus budgets, reduceMotion, suppression, and legacy ultra fallback',
    (tester) async {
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

      for (final (mode, reduceMotion, suppressed, glassMatcher, checkClip) in [
        (GlassMaterialMode.none, false, false, equals(0), true),
        (
          GlassMaterialMode.standard,
          false,
          false,
          inInclusiveRange(1, 3),
          true,
        ),
        (GlassMaterialMode.standard, true, false, inInclusiveRange(1, 3), true),
        (GlassMaterialMode.standard, false, true, equals(0), false),
      ]) {
        await tester.pumpWidget(
          harness(
            mode: mode,
            reduceMotion: reduceMotion,
            suppressed: suppressed,
          ),
        );
        await tester.pump();
        final counts = _offscreen(tester);
        // Zero BackdropFilterLayer across all modes prevents Impeller's
        // full-screen 4x MSAA offscreen readback.
        expect(counts['backdrop'] ?? 0, 0);
        expect(counts['glassPane'] ?? 0, glassMatcher);
        if (checkClip) expect(counts['saveLayerClip'] ?? 0, 0);
      }

      // Legacy 'ultra' preferences and backups map smoothly to standard frost.
      expect(
        GlassMaterialMode.tryFromName('ultra'),
        GlassMaterialMode.standard,
      );
      final persisted = AppSettings.fromJson({
        ...AppSettings.defaults().toJson(),
        'autoHideFloatingChrome': false,
        'glassMaterialMode': 'ultra',
      });
      expect(persisted.autoHideFloatingChrome, isFalse);
      expect(persisted.appearance.glassMode, GlassMaterialMode.standard);

      // Switching modes / suppression never remounts children, standard -> none
      // downgrades cleanly, no static sheen gradient is rendered, and outer
      // shadows stay on the analytical BoxDecoration fast path.
      var mounts = 0;
      late BuildContext glassCtx;
      Widget mountedHarness(
        GlassMaterialMode mode, {
        bool suppressed = false,
      }) => localizedApp(
        theme: replicaTheme(Brightness.light),
        home: GlassScope(
          mode: mode,
          child: LiquidGlassHost(
            child: LiquidGlassSuppressionScope(
              suppressed: suppressed,
              child: Builder(
                builder: (c) {
                  glassCtx = c;
                  return LiquidGlassSurface(
                    borderRadius: ParfaitShape.pill,
                    child: _MountCounter(
                      () => mounts++,
                      const SizedBox(width: 240, height: 56),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      bool hasGlassSheen() => tester
          .widgetList<DecoratedBox>(
            find.descendant(
              of: find.byType(LiquidGlassSurface),
              matching: find.byType(DecoratedBox),
            ),
          )
          .any(
            (b) =>
                b.decoration is ShapeDecoration &&
                (b.decoration as ShapeDecoration).gradient != null,
          );
      await tester.pumpWidget(mountedHarness(GlassMaterialMode.none));
      await tester.pumpWidget(mountedHarness(GlassMaterialMode.standard));
      await tester.pump();
      final activeCounts = _offscreen(tester);
      expect(activeCounts['backdrop'] ?? 0, 0);
      expect(activeCounts['glassPane'] ?? 0, 1);
      expect(hasGlassSheen(), isFalse);
      final shadowDecorations = tester
          .widgetList<DecoratedBox>(
            find.descendant(
              of: find.byType(LiquidGlassSurface),
              matching: find.byType(DecoratedBox),
            ),
          )
          .map((box) => box.decoration)
          .whereType<BoxDecoration>()
          .where((d) => d.boxShadow != null && d.boxShadow!.isNotEmpty)
          .toList();
      expect(shadowDecorations, hasLength(1));
      expect(shadowDecorations.single.borderRadius, ParfaitShape.pill);
      expect(
        LiquidGlassSurface.resolveEffectiveMode(glassCtx),
        GlassMaterialMode.standard,
      );
      await tester.pumpWidget(
        mountedHarness(GlassMaterialMode.standard, suppressed: true),
      );
      expect(
        LiquidGlassSurface.resolveEffectiveMode(glassCtx),
        GlassMaterialMode.none,
      );
      expect(mounts, 1);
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
                  floatingBorderRadius: ParfaitShape.pill,
                  floatingShadows: ParfaitElevation.floatingLight,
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

      await tester.pumpWidget(buildHarness(GlassMaterialMode.none));
      await tester.pump();
      final noneCapture = LiftableBar.captureFloatingIn(
        [ModalRoute.of(barContext)!],
        const Rect.fromLTWH(0, 500, 800, 100),
        1.0,
      );
      expect(noneCapture, isNotNull);
      expect(noneCapture!.rect.height, greaterThan(56));
      noneCapture.image.dispose();

      await tester.pumpWidget(buildHarness(GlassMaterialMode.standard));
      await tester.pump();
      final glassRoute = ModalRoute.of(barContext)!;
      expect(
        LiftableBar.captureFloatingIn(
          [glassRoute],
          const Rect.fromLTWH(0, 500, 800, 100),
          1.0,
        ),
        isNull,
      );
      final capsule = LiftableBar.describeFloatingIn([glassRoute]);
      expect(capsule, isNotNull);
      expect(capsule!.rect.size, const Size(240, 56));
      expect(capsule.borderRadius, ParfaitShape.pill);
      expect(capsule.shadows, ParfaitElevation.floatingLight);
    },
  );

  testWidgets(
    'ParfaitScaffold, TabBarView, Menu, Glass, TopBar, Tappable, TextField, and Switch handle regressions',
    (tester) async {
      setViewSize(tester, const Size(390, 844));
      late BuildContext hostCtx;
      Widget host(
        Widget home, {
        double kb = 0,
        Size size = const Size(390, 844),
      }) => MediaQuery(
        data: MediaQueryData(
          size: size,
          viewInsets: EdgeInsets.only(bottom: kb),
        ),
        child: localizedApp(theme: replicaTheme(Brightness.light), home: home),
      );

      // 1. ParfaitScaffold: keyboard keeps body mounted & lifts bottomNavigationBar with no gap.
      final mounts = [0, 0, 0, 0];
      Widget counted(int i, Widget child) =>
          _MountCounter(() => mounts[i]++, child);
      Widget scaffold(double kb, {required bool extended}) => host(
        ParfaitScaffold(
          extendBodyBehindAppBar: extended,
          appBar: extended ? null : const ParfaitTopBar(title: Text('T')),
          body: counted(0, const SizedBox.expand(key: Key('sb'))),
          bottomNavigationBar: extended
              ? null
              : const SizedBox(
                  key: Key('sbar'),
                  height: 56,
                  child: Text('Save'),
                ),
        ),
        kb: kb,
      );
      await tester.pumpWidget(scaffold(0, extended: true));
      await tester.pumpWidget(scaffold(300, extended: true));
      await tester.pumpWidget(scaffold(0, extended: true));
      expect(mounts[0], 1);
      await tester.pumpWidget(scaffold(300, extended: false));
      final barRect = tester.getRect(find.byKey(const Key('sbar')));
      expect(barRect.bottom, closeTo(544, 1));
      expect(
        barRect.top,
        closeTo(tester.getRect(find.byKey(const Key('sb'))).bottom, 1),
      );

      // 2. ParfaitTabBarView reconciles rapid taps & ParfaitMenu touch-scroll ignores lift.
      final tc = ParfaitTabController(length: 3, vsync: const TestVSync());
      addTearDown(tc.dispose);
      var tcNotifications = 0;
      tc.addListener(() => tcNotifications++);
      tc.offset = 0.4;
      expect(tc.animation!.value, closeTo(0.4, 1e-6));
      expect(
        tcNotifications,
        0,
        reason:
            'live swipe offset must drive animation without rebuilding cells',
      );
      tc.offset = 0.0;
      expect(tcNotifications, 0);
      var middleBuilt = 0;
      await tester.pumpWidget(
        host(
          ParfaitScaffold(
            appBar: ParfaitTopBar(
              bottom: ParfaitTabBar(
                controller: tc,
                labels: const ['A', 'B', 'C'],
              ),
            ),
            body: Builder(
              builder: (c) {
                hostCtx = c;
                return ParfaitTabBarView(
                  controller: tc,
                  children: [
                    const Text('P0'),
                    Builder(
                      builder: (_) {
                        middleBuilt++;
                        return const Text('P1');
                      },
                    ),
                    const Text('P2'),
                  ],
                );
              },
            ),
          ),
          size: const Size(360, 320),
        ),
      );
      await tester.tap(find.text('C'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        middleBuilt,
        0,
        reason: 'jumping non-adjacent tabs must not mount intermediate tabs',
      );
      await tester.tap(find.text('B'));
      await tester.pumpAndSettle();
      expect(tc.index, 1);
      expect(find.text('P1'), findsOneWidget);
      int? picked;
      unawaited(
        showParfaitMenu<int>(
          context: hostCtx,
          anchorRect: const Rect.fromLTWH(20, 20, 40, 40),
          items: [
            for (var i = 0; i < 12; i++)
              ParfaitMenuItem<int>(value: i, label: 'Item $i'),
          ],
        ).then((v) => picked = v),
      );
      await tester.pumpAndSettle();
      final g = await tester.startGesture(
        tester.getCenter(find.byType(SingleChildScrollView)),
        kind: PointerDeviceKind.touch,
      );
      await g.moveBy(const Offset(0, -120));
      await tester.pump();
      await g.up();
      await tester.pumpAndSettle();
      expect(picked, isNull);
      Navigator.of(hostCtx).pop();
      await tester.pumpAndSettle();

      // 3. Glass/TopBar/Tappable child preservation, TextField initialValue, Switch veto.
      final immersion = ValueNotifier<double>(0.5);
      addTearDown(immersion.dispose);
      Widget controls(GlassMaterialMode glass, bool enabled, String? err) =>
          host(
            GlassScope(
              mode: glass,
              child: ParfaitScaffold(
                appBar: ParfaitTopBar(
                  immersion: immersion,
                  title: counted(1, const Text('Title')),
                ),
                body: Column(
                  children: [
                    LiquidGlassSurface(
                      borderRadius: ParfaitShape.pill,
                      child: counted(2, const SizedBox(width: 80, height: 32)),
                    ),
                    ParfaitTappable(
                      enabled: enabled,
                      scaleOnPress: true,
                      onTap: enabled ? () {} : null,
                      child: counted(3, const Text('Tap')),
                    ),
                    ParfaitTextField(initialValue: 'seeded', errorText: err),
                    ParfaitSwitch(value: false, onChanged: (_) {}),
                  ],
                ),
              ),
            ),
          );
      await tester.pumpWidget(controls(GlassMaterialMode.none, true, null));
      expect(find.text('seeded'), findsOneWidget);
      immersion.value = 1.0;
      await tester.pumpWidget(
        controls(GlassMaterialMode.standard, false, 'bad'),
      );
      expect(mounts.sublist(1), [1, 1, 1]);
      expect(find.text('seeded'), findsOneWidget);
      await tester.drag(find.byType(ParfaitSwitch), const Offset(40, 0));
      await tester.pumpAndSettle();
      expect(
        tester.widget<ParfaitSwitch>(find.byType(ParfaitSwitch)).value,
        isFalse,
      );
    },
  );

  testWidgets(
    'borderless text field is transparent, floating search syncs keyboard inset, and menu anchor respects scroll/disabled',
    (tester) async {
      // 1. Borderless ParfaitTextField defaults to transparent fill.
      final searchCtrl = TextEditingController(text: 'abc');
      final searchFocus = FocusNode();
      addTearDown(searchCtrl.dispose);
      addTearDown(searchFocus.dispose);
      double? reportedInset;
      double? inlineTopBarHeight;
      await tester.pumpWidget(
        _lightApp(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(390, 800),
              viewInsets: EdgeInsets.only(bottom: 260),
            ),
            child: ParfaitScaffold(
              resizeToAvoidBottomInset: false,
              appBar: const ParfaitTopBar(
                largeTitle: true,
                automaticallyImplyLeading: false,
                title: Text('Me'),
              ),
              floatingSearchBar: ParfaitPageSearchBar(
                controller: searchCtrl,
                focusNode: searchFocus,
              ),
              body: Builder(
                builder: (context) {
                  reportedInset = BottomInsetScope.of(context);
                  inlineTopBarHeight = ParfaitScaffoldScope.topBarHeightOf(
                    context,
                  );
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Keyboard inset (260) is forwarded into BottomInsetScope while
      // resizeToAvoidBottomInset is false, and inline large title reports 56dp.
      expect(reportedInset, greaterThanOrEqualTo(320));
      expect(inlineTopBarHeight, 56.0);
      final fieldShell = tester.widget<AnimatedContainer>(
        find.descendant(
          of: find.byType(ParfaitTextField),
          matching: find.byType(AnimatedContainer),
        ),
      );
      expect((fieldShell.decoration! as ShapeDecoration).color!.a, 0.0);
      // Floating search bar relies on its own capsule shadow with no extra
      // full-width LinearGradient scrim band above it.
      final searchGradients = tester
          .widgetList<DecoratedBox>(find.byType(DecoratedBox))
          .where(
            (box) =>
                box.decoration is BoxDecoration &&
                (box.decoration as BoxDecoration).gradient is LinearGradient,
          );
      expect(searchGradients, isEmpty);

      // 1b. SettingsGroup insets dividers symmetrically on both left and right,
      // and LiquidGlassSurface clips in `none` mode too.
      await tester.pumpWidget(
        localizedApp(
          theme: replicaTheme(Brightness.dark),
          home: ParfaitScaffold(
            body: ListView(
              children: const [
                SettingsGroup(
                  children: [
                    ParfaitRow(title: Text('SG-1')),
                    ParfaitRow(title: Text('SG-2')),
                  ],
                ),
                LiquidGlassSurface(
                  borderRadius: ParfaitShape.pill,
                  child: SizedBox(width: 120, height: 48),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final sgCardRect = tester.getRect(find.byType(SettingsCard));
      final sgDividerRect = tester.getRect(
        find.descendant(
          of: find.byType(SettingsGroup),
          matching: find.byType(ColoredBox),
        ),
      );
      expect(
        sgDividerRect.left - sgCardRect.left,
        closeTo(ParfaitSpacing.lg, 0.1),
      );
      expect(
        sgCardRect.right - sgDividerRect.right,
        closeTo(ParfaitSpacing.lg, 0.1),
      );
      expect(
        find.descendant(
          of: find.byType(LiquidGlassSurface),
          matching: find.byType(ClipRSuperellipse),
        ),
        findsOneWidget,
      );

      // 2. Disabled / scroll-safe ParfaitMenuAnchor never opens on downward drag.
      var opened = 0;
      await tester.pumpWidget(
        _lightApp(
          ParfaitScaffold(
            body: ListView(
              children: [
                ParfaitMenuAnchor<int>(
                  enabled: true,
                  enableDragOpen: false,
                  items: const [ParfaitMenuItem(value: 1, label: 'One')],
                  onSelected: (_, _) => opened++,
                  builder: (_, open, _) => ParfaitRow(
                    title: const Text('ScrollSafeRow'),
                    onTap: open,
                  ),
                ),
                ParfaitMenuAnchor<int>(
                  enabled: false,
                  items: const [ParfaitMenuItem(value: 2, label: 'Two')],
                  onSelected: (_, _) => opened++,
                  builder: (_, open, _) => ParfaitRow(
                    enabled: false,
                    title: const Text('DisabledRow'),
                    onTap: open,
                  ),
                ),
                const SizedBox(height: 1200),
              ],
            ),
          ),
        ),
      );
      await tester.drag(find.text('ScrollSafeRow'), const Offset(0, 40));
      await tester.pumpAndSettle();
      expect(find.text('One'), findsNothing);
      await tester.drag(find.text('DisabledRow'), const Offset(0, 40));
      await tester.pumpAndSettle();
      expect(find.text('Two'), findsNothing);
      expect(opened, 0);
    },
  );

  testWidgets(
    'scroll-safe menu press-holds to slide-select, non-scrollable menu highlights on down, and MiddleClickRegion checks release bounds',
    (tester) async {
      setViewSize(tester, const Size(390, 844));
      String? chosen;
      var middleClicks = 0;
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      await tester.pumpWidget(
        _lightApp(
          ParfaitScaffold(
            body: ListView(
              controller: scrollController,
              children: [
                ParfaitMenuAnchor<String>(
                  enableDragOpen: false,
                  edge: ParfaitMenuEdge.start,
                  items: const [
                    ParfaitMenuItem(value: 'a', label: 'Alpha'),
                    ParfaitMenuItem(value: 'b', label: 'Beta'),
                  ],
                  onSelected: (_, v) => chosen = v,
                  builder: (_, open, _) =>
                      ParfaitRow(title: const Text('HoldRow'), onTap: open),
                ),
                MiddleClickRegion(
                  onMiddleClick: () => middleClicks++,
                  child: const SizedBox(
                    key: Key('mid'),
                    width: 120,
                    height: 60,
                  ),
                ),
                const SizedBox(height: 1200),
              ],
            ),
          ),
        ),
      );
      final colors = ParfaitTheme.colorsOf(
        tester.element(find.text('HoldRow')),
      );

      // 1. Stationary press-hold opens enableDragOpen: false menu; slide onto Beta locks ListView scroll.
      final hold = await tester.startGesture(
        tester.getCenter(find.text('HoldRow')),
        kind: PointerDeviceKind.touch,
      );
      await tester.pump(kPressTimeout * 2 + const Duration(milliseconds: 20));
      await tester.pumpAndSettle();
      expect(find.text('Beta'), findsOneWidget);
      await hold.moveTo(tester.getCenter(find.text('Beta')));
      await tester.pump();
      expect(chosen, isNull);
      expect(scrollController.offset, 0.0);
      await hold.up();
      await tester.pumpAndSettle();
      expect(chosen, 'b');
      expect(scrollController.offset, 0.0);

      // 2. Lifting outside all rows dismisses without selecting.
      chosen = null;
      final miss = await tester.startGesture(
        tester.getCenter(find.text('HoldRow')),
        kind: PointerDeviceKind.touch,
      );
      await tester.pump(kPressTimeout * 2 + const Duration(milliseconds: 20));
      await tester.pumpAndSettle();
      expect(find.text('Alpha'), findsOneWidget);
      await miss.moveTo(const Offset(360, 800));
      await miss.up();
      await tester.pumpAndSettle();
      expect(find.text('Alpha'), findsNothing);
      expect(chosen, isNull);

      // 3. Non-scrollable menu highlights immediately on touch down with pressOverlay and slides to select.
      await tester.tap(find.text('HoldRow'));
      await tester.pumpAndSettle();
      final slide = await tester.startGesture(
        tester.getCenter(find.text('Alpha')),
        kind: PointerDeviceKind.touch,
      );
      await tester.pump();
      final alphaBox = tester.widget<DecoratedBox>(
        find
            .ancestor(
              of: find.text('Alpha'),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      expect(
        (alphaBox.decoration as ShapeDecoration).color,
        colors.pressOverlay,
      );
      await slide.moveTo(tester.getCenter(find.text('Beta')));
      await tester.pump();
      await slide.up();
      await tester.pumpAndSettle();
      expect(chosen, 'b');

      // 4. MiddleClickRegion fires on inside release and cancels outside bounds.
      final midCenter = tester.getCenter(find.byKey(const Key('mid')));
      final inside = await tester.startGesture(
        midCenter,
        kind: PointerDeviceKind.mouse,
        buttons: kMiddleMouseButton,
      );
      await inside.up();
      expect(middleClicks, 1);
      final outside = await tester.startGesture(
        midCenter,
        kind: PointerDeviceKind.mouse,
        buttons: kMiddleMouseButton,
      );
      await outside.moveBy(const Offset(200, 200));
      await outside.up();
      expect(middleClicks, 1);
    },
  );

  testWidgets(
    'ParfaitTopBar keeps 48dp height with hysteresis reveal and resets on shrink/toggle',
    (tester) async {
      final topScroll = ScrollController();
      final itemCount = ValueNotifier<int>(40);
      final largeTitle = ValueNotifier<bool>(true);
      addTearDown(() {
        topScroll.dispose();
        itemCount.dispose();
        largeTitle.dispose();
      });
      await tester.pumpWidget(
        _lightApp(
          ValueListenableBuilder<bool>(
            valueListenable: largeTitle,
            builder: (_, isLarge, _) => ParfaitScaffold(
              appBar: ParfaitTopBar(
                largeTitle: isLarge,
                leading: const ParfaitBackButton(),
                title: const Text('Settings'),
              ),
              body: ScrollEdgeFade(
                axis: Axis.vertical,
                child: ValueListenableBuilder<int>(
                  valueListenable: itemCount,
                  builder: (_, count, _) => ListView.builder(
                    controller: topScroll,
                    itemCount: count,
                    itemExtent: 60,
                    itemBuilder: (_, i) => Text('Row $i'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      DirectAnimatedOpacity titleFade() => tester.widget<DirectAnimatedOpacity>(
        find.ancestor(
          of: find.text('Settings'),
          matching: find.byType(DirectAnimatedOpacity),
        ),
      );
      expect(tester.getSize(find.byType(ParfaitTopBar)).height, 48.0);
      final fade = tester.state<ScrollEdgeFadeState>(
        find.byType(ScrollEdgeFade),
      );
      expect((fade.fadeStrengths, titleFade().opacity), ((0.0, 1.0), 0.0));
      topScroll.jumpTo(24.0);
      await tester.pumpAndSettle();
      expect(titleFade().opacity, 0.0);
      topScroll.jumpTo(40.0);
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(ParfaitTopBar)).height, 48.0);
      expect(titleFade().opacity, 1.0);
      topScroll.jumpTo(24.0);
      await tester.pumpAndSettle();
      expect(titleFade().opacity, 1.0); // stays revealed in hysteresis band
      itemCount.value = 2;
      await tester.pumpAndSettle();
      expect((fade.fadeStrengths, titleFade().opacity), ((0.0, 0.0), 0.0));
      itemCount.value = 40;
      await tester.pumpAndSettle();
      topScroll.jumpTo(40.0);
      await tester.pumpAndSettle();
      largeTitle.value = false;
      await tester.pumpAndSettle();
      expect(find.byType(DirectAnimatedOpacity), findsNothing);
    },
  );
}

class _MountCounter extends StatefulWidget {
  const _MountCounter(this.onMount, this.child);
  final VoidCallback onMount;
  final Widget child;
  @override
  State<_MountCounter> createState() => _MountCounterState();
}

class _MountCounterState extends State<_MountCounter> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

Map<String, int> _countOffscreenLayers(Layer root) {
  final counts = <String, int>{};
  void visit(Layer layer) {
    final kind = switch (layer) {
      BackdropFilterLayer() => 'backdrop',
      LiquidGlassPaneLayer() => 'glassPane',
      ShaderMaskLayer() => 'shaderMask',
      ClipRectLayer(clipBehavior: Clip.antiAliasWithSaveLayer) ||
      ClipRRectLayer(clipBehavior: Clip.antiAliasWithSaveLayer) ||
      ClipRSuperellipseLayer(clipBehavior: Clip.antiAliasWithSaveLayer) ||
      ClipPathLayer(
        clipBehavior: Clip.antiAliasWithSaveLayer,
      ) => 'saveLayerClip',
      _ => null,
    };
    if (kind != null) counts[kind] = (counts[kind] ?? 0) + 1;
    if (layer is ContainerLayer) {
      for (var c = layer.firstChild; c != null; c = c.nextSibling) {
        visit(c);
      }
    }
  }

  visit(root);
  return counts;
}
