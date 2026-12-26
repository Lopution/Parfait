import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_color_utilities/material_color_utilities.dart'
    show Hct;

import 'package:parfait/app/motion/app_overlays.dart';
import 'package:parfait/app/motion/motion_tokens.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/func_bottom_nav_lens.dart'
    show dockRestingPlatterColor;
import 'package:parfait/app/widgets/offline_status_pill.dart';
import 'package:parfait/app/widgets/settings/theme_studio_preview.dart';
import 'package:parfait/core/actionqueue/action_bootstrap.dart';
import 'package:parfait/core/network/network_restore_signal.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/features/illust/detail/widgets/detail_action_bar.dart';
import 'package:parfait/features/settings/settings_page_scaffold.dart';

import 'helpers/detail_world.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/localized_app.dart';

Widget _glassHost({
  required Widget child,
  GlassMaterialMode mode = GlassMaterialMode.standard,
  Brightness brightness = Brightness.light,
  ProviderContainer? container,
}) => localizedApp(
  container: container,
  home: ParfaitTheme(
    data: ParfaitThemeData.resolve(brightness: brightness),
    child: GlassScope(
      mode: mode,
      child: LiquidGlassHost(child: Center(child: child)),
    ),
  ),
);

Rect _layerRectToHost(LiquidGlassLayer layer, Rect local) {
  final chain = <Layer>[];
  for (Layer? cur = layer.parent; cur != null; cur = cur.parent) {
    chain.add(cur);
  }
  final m = Matrix4.identity();
  for (final cur in chain.reversed) {
    switch (cur) {
      case TransformLayer(:final transform?):
        m.multiply(transform);
      case OffsetLayer(:final offset):
        m.multiply(Matrix4.translationValues(offset.dx, offset.dy, 0));
      default:
        break;
    }
  }
  return MatrixUtils.transformRect(m, local);
}

void main() {
  testWidgets(
    'DetailActionBar switches between live pill glass and opaque fallback',
    (tester) async {
      final (container, _, _) = await makeWorld();
      final entity = parseIllust(illustJson(42));
      final colors = ParfaitThemeData.resolve(
        brightness: Brightness.light,
      ).colors;

      await tester.pumpWidget(
        _glassHost(
          container: container,
          child: DetailActionBar(
            entity: entity,
            visibility: kAlwaysCompleteAnimation,
            onDownload: () {},
          ),
        ),
      );
      final glass = tester.widget<LiquidGlassSurface>(
        find.descendant(
          of: find.byType(DetailActionBar),
          matching: find.byType(LiquidGlassSurface),
        ),
      );
      expect(glass.modeOverride, isNull);
      expect(glass.style, LiquidGlassStyle.pill(colors));
      expect(glass.shadows, ParfaitElevation.none);
      expect(
        tester
            .widget<ElasticPress>(
              find.descendant(
                of: find.byType(DetailActionBar),
                matching: find.byType(ElasticPress),
              ),
            )
            .enabled,
        isTrue,
      );

      final g = await tester.startGesture(
        tester.getCenter(find.byType(DetailActionBar)),
        buttons: kPrimaryButton,
      );
      await tester.pump();
      expect(
        tester
            .widget<LiquidGlassSurface>(
              find.descendant(
                of: find.byType(DetailActionBar),
                matching: find.byType(LiquidGlassSurface),
              ),
            )
            .pressed,
        isTrue,
      );
      await g.up();
      await tester.pumpAndSettle();

      await tester.pumpWidget(
        _glassHost(
          container: container,
          mode: GlassMaterialMode.none,
          child: DetailActionBar(
            entity: entity,
            visibility: kAlwaysCompleteAnimation,
            onDownload: () {},
          ),
        ),
      );
      expect(
        tester
            .widget<LiquidGlassSurface>(
              find.descendant(
                of: find.byType(DetailActionBar),
                matching: find.byType(LiquidGlassSurface),
              ),
            )
            .shadows,
        ParfaitElevation.floatingLight,
      );
    },
  );

  testWidgets(
    'ParfaitPageSearchBar uses pill glass and settings scrim hides in glass',
    (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      final colors = ParfaitThemeData.resolve(
        brightness: Brightness.light,
      ).colors;

      await tester.pumpWidget(
        _glassHost(
          child: settingsBottomSearchScrimBody(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: ParfaitPageSearchBar(controller: controller),
            ),
          ),
        ),
      );
      final pill = tester.widget<LiquidGlassSurface>(
        find.byType(LiquidGlassSurface),
      );
      expect(pill.style, LiquidGlassStyle.pill(colors));
      expect(pill.shadows, ParfaitElevation.none);
      expect(find.byType(ElasticPress), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is DecoratedBox &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).gradient != null,
        ),
        findsNothing,
      );

      await tester.pumpWidget(
        _glassHost(
          mode: GlassMaterialMode.none,
          child: settingsBottomSearchScrimBody(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: ParfaitPageSearchBar(controller: controller),
            ),
          ),
        ),
      );
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is DecoratedBox &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).gradient != null,
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'floating buttons use regular glass, ElasticPress, and LiquidGlassGroup',
    (tester) async {
      final colors = ParfaitThemeData.resolve(
        brightness: Brightness.light,
      ).colors;
      await tester.pumpWidget(
        _glassHost(
          child: ParfaitTonalButtonGroup(
            floating: true,
            children: [
              ParfaitButton.iconCircle(
                icon: const IconData(0xe000),
                tooltip: 'One',
                floating: true,
                onPressed: () {},
              ),
              ParfaitButton.iconCircle(
                icon: const IconData(0xe001),
                tooltip: 'Two',
                onPressed: () {},
              ),
            ],
          ),
        ),
      );
      expect(find.byType(LiquidGlassGroup), findsOneWidget);
      expect(find.byType(LiquidGlassSurface), findsOneWidget);
      final glass = tester.widget<LiquidGlassSurface>(
        find.byType(LiquidGlassSurface).first,
      );
      expect(glass.style, LiquidGlassStyle.regular(colors));
      expect(glass.shadows, ParfaitElevation.none);
      for (final tappable in tester.widgetList<ParfaitTappable>(
        find.byType(ParfaitTappable),
      )) {
        expect(tappable.scaleOnPress, isFalse);
        expect(tappable.highlightColor, const Color(0x00000000));
      }
      final groupPress = await tester.startGesture(
        tester.getCenter(find.byType(ParfaitTonalButtonGroup)),
        buttons: kPrimaryButton,
      );
      await tester.pump();
      expect(
        tester
            .widget<LiquidGlassSurface>(find.byType(LiquidGlassSurface))
            .pressed,
        isTrue,
      );
      await groupPress.up();
      await tester.pumpAndSettle();

      // Standalone floating glass iconCircle: ElasticPress wraps the full 48dp
      // hit area, suppresses pressOverlay, and reacts to outer 4dp ring taps.
      var standaloneTaps = 0;
      await tester.pumpWidget(
        _glassHost(
          child: ParfaitButton.iconCircle(
            icon: const IconData(0xe000),
            tooltip: 'Solo',
            floating: true,
            diameter: 40,
            onPressed: () => standaloneTaps++,
          ),
        ),
      );
      final soloTappable = tester.widget<ParfaitTappable>(
        find.byType(ParfaitTappable),
      );
      expect(soloTappable.scaleOnPress, isFalse);
      expect(soloTappable.highlightColor, const Color(0x00000000));
      expect(
        find.ancestor(
          of: find.byType(ParfaitTappable),
          matching: find.byType(ElasticPress),
        ),
        findsOneWidget,
      );
      final outerRingPoint =
          tester.getTopLeft(find.byType(ParfaitTappable)) + const Offset(2, 24);
      final ringPress = await tester.startGesture(
        outerRingPoint,
        buttons: kPrimaryButton,
      );
      await tester.pump();
      expect(
        tester
            .widget<LiquidGlassSurface>(find.byType(LiquidGlassSurface))
            .pressed,
        isTrue,
      );
      await ringPress.up();
      await tester.pumpAndSettle();
      expect(standaloneTaps, 1);

      await tester.pumpWidget(
        _glassHost(
          mode: GlassMaterialMode.none,
          child: ParfaitTonalButtonGroup(
            floating: true,
            children: [
              ParfaitButton.iconCircle(
                icon: const IconData(0xe000),
                tooltip: 'One',
                floating: true,
                onPressed: () {},
              ),
            ],
          ),
        ),
      );
      expect(find.byType(LiquidGlassGroup), findsNothing);
      expect(
        tester
            .widget<ParfaitTappable>(find.byType(ParfaitTappable).first)
            .scaleOnPress,
        isTrue,
      );
    },
  );

  testWidgets('OfflineStatusPill routes through banner LiquidGlassSurface', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        actionQueuePendingCountProvider.overrideWith((_) => Stream.value(2)),
      ],
    );
    addTearDown(container.dispose);
    container
        .read(networkRestoreSignalProvider.notifier)
        .observe(offlineNetworkIdentity);
    final colors = ParfaitThemeData.resolve(
      brightness: Brightness.light,
    ).colors;

    await tester.pumpWidget(
      _glassHost(
        container: container,
        child: const OfflineStatusPill(currentBranch: 0),
      ),
    );
    await tester.pumpAndSettle();
    final surface = tester.widget<LiquidGlassSurface>(
      find.descendant(
        of: find.byType(OfflineStatusPill),
        matching: find.byType(LiquidGlassSurface),
      ),
    );
    expect(surface.style, LiquidGlassStyle.banner(colors));
  });

  testWidgets('ParfaitMenu uses menu glass, rim, hold, and LiquidGlassFade', (
    tester,
  ) async {
    final colors = ParfaitThemeData.resolve(
      brightness: Brightness.light,
    ).colors;
    await tester.pumpWidget(
      _glassHost(
        child: Builder(
          builder: (context) => ParfaitButton.primary(
            onPressed: () => showParfaitMenu<String>(
              context: context,
              anchorRect: const Rect.fromLTWH(20, 20, 40, 40),
              minWidth: 100,
              items: const [
                ParfaitMenuItem(
                  value: 'a',
                  label: 'Very Long Menu Label Option Alpha',
                ),
                ParfaitMenuItem(value: 'b', label: 'Beta'),
              ],
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.byType(LiquidGlassFade), findsOneWidget);
    final frame0Layer = tester.layers.whereType<LiquidGlassLayer>().last;
    expect(frame0Layer.style, LiquidGlassStyle.menu(colors));
    expect(frame0Layer.steadyFrost, isTrue);
    expect(frame0Layer.hold, isNotNull);
    final frame0HoldHost = _layerRectToHost(frame0Layer, frame0Layer.hold!);
    await tester.pump(const Duration(milliseconds: 44));
    expect(find.byType(LiquidGlassFade), findsOneWidget);
    await tester.pumpAndSettle();
    final settledLayer = tester.layers.whereType<LiquidGlassLayer>().last;
    final settledHost = _layerRectToHost(settledLayer, settledLayer.rect);
    expect(settledHost.width, greaterThan(100));
    expect(frame0HoldHost.left, lessThanOrEqualTo(settledHost.left + 0.5));
    expect(frame0HoldHost.top, lessThanOrEqualTo(settledHost.top + 0.5));
    expect(frame0HoldHost.right, greaterThanOrEqualTo(settledHost.right - 0.5));
    expect(
      frame0HoldHost.bottom,
      greaterThanOrEqualTo(settledHost.bottom - 0.5),
    );
  });

  testWidgets(
    'ParfaitDialog glass route uses alert glass, LiquidGlassVeil, LiquidGlassFade, and suppresses button scaleOnPress',
    (tester) async {
      await tester.pumpWidget(
        _glassHost(
          brightness: Brightness.dark,
          child: Builder(
            builder: (context) => ParfaitButton.primary(
              onPressed: () => showAppDialog<void>(
                context: context,
                builder: (_) => ParfaitDialog(
                  title: const Text('Glass'),
                  actions: [
                    ParfaitButton.primary(
                      onPressed: () {},
                      child: const Text('Confirm'),
                    ),
                  ],
                ),
              ),
              child: const Text('Launch'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Launch'));
      await tester.pump();
      await tester.pump();
      final frame0Scale = tester
          .widget<ScaleTransition>(
            find
                .ancestor(
                  of: find.byType(ParfaitDialog),
                  matching: find.byType(ScaleTransition),
                )
                .first,
          )
          .scale
          .value;
      expect(frame0Scale, closeTo(1.2, 0.01));
      await tester.pump(const Duration(milliseconds: 16));
      final frame0Layer = tester.layers.whereType<LiquidGlassLayer>().last;
      expect(frame0Layer.hold, isNotNull);
      final frame0HoldHost = _layerRectToHost(frame0Layer, frame0Layer.hold!);
      await tester.pump(const Duration(milliseconds: 44));
      expect(find.byType(LiquidGlassFade), findsOneWidget);
      final veil = tester.widget<LiquidGlassVeil>(find.byType(LiquidGlassVeil));
      expect(veil.color.value?.a, greaterThan(0));
      final dialogElastic = find.descendant(
        of: find.byType(ParfaitDialog),
        matching: find.byType(ElasticPress),
      );
      expect(dialogElastic, findsOneWidget);
      final confirmTappable = tester.widget<ParfaitTappable>(
        find.descendant(
          of: find.widgetWithText(ParfaitButton, 'Confirm'),
          matching: find.byType(ParfaitTappable),
        ),
      );
      expect(confirmTappable.scaleOnPress, isFalse);
      await tester.pumpAndSettle();
      final settledLayer = tester.layers.whereType<LiquidGlassLayer>().last;
      final settledHost = _layerRectToHost(settledLayer, settledLayer.rect);
      expect(frame0HoldHost.left, lessThanOrEqualTo(settledHost.left + 0.5));
      expect(frame0HoldHost.top, lessThanOrEqualTo(settledHost.top + 0.5));
      expect(
        frame0HoldHost.right,
        greaterThanOrEqualTo(settledHost.right - 0.5),
      );
      expect(
        frame0HoldHost.bottom,
        greaterThanOrEqualTo(settledHost.bottom - 0.5),
      );
      expect(veil.color.value?.a, closeTo(0.48, 0.01));
    },
  );

  testWidgets(
    'ParfaitSwitch lifts thumb into LensGlass, tracks 1:1 glass drag, handles refused tap, and disposes timer cleanly',
    (tester) async {
      var value = false;
      await tester.pumpWidget(
        _glassHost(
          child: StatefulBuilder(
            builder: (_, setState) => ParfaitSwitch(
              value: value,
              onChanged: (next) => setState(() => value = next),
            ),
          ),
        ),
      );
      expect(
        tester.getSize(find.byType(ParfaitSwitch)).width,
        greaterThanOrEqualTo(56),
      );
      final trackStack = tester.widget<Stack>(
        find
            .descendant(
              of: find.byType(ParfaitSwitch),
              matching: find.byType(Stack),
            )
            .first,
      );
      expect(trackStack.clipBehavior, Clip.none);

      // 1:1 glass drag travel (20dp full travel, not 13dp opaque travel).
      final drag = await tester.startGesture(
        tester.getCenter(find.byType(ParfaitSwitch)),
      );
      await drag.moveBy(const Offset(20, 0));
      await tester.pump();
      final afterStart = tester.getCenter(find.byType(LensGlass));
      final step = afterStart.dx > 400 ? -10.0 : 10.0;
      await drag.moveBy(Offset(step, 0));
      await tester.pump();
      final midCenter = tester.getCenter(find.byType(LensGlass));
      expect(midCenter.dx - afterStart.dx, closeTo(step, 0.5));
      await drag.moveBy(const Offset(-30, 0));
      await drag.up();
      await tester.pumpAndSettle();
      expect(value, isFalse);

      await tester.tap(find.byType(ParfaitSwitch));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(LensGlass), findsOneWidget);
      expect(
        tester.widget<LensGlass>(find.byType(LensGlass)).lift,
        greaterThan(0),
      );
      // Dispose mid-hold to ensure timer is cancelled with no leak/assertion.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(MotionTokens.chrome);

      // Controlled parent refusing value change drops tap-lift promptly.
      await tester.pumpWidget(
        _glassHost(child: ParfaitSwitch(value: false, onChanged: (_) {})),
      );
      await tester.tap(find.byType(ParfaitSwitch));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(
        tester.widget<LensGlass>(find.byType(LensGlass)).lift,
        closeTo(0.0, 0.05),
      );

      await tester.pumpWidget(
        _glassHost(
          mode: GlassMaterialMode.none,
          child: ParfaitSwitch(value: false, onChanged: (_) {}),
        ),
      );
      expect(find.byType(LensGlass), findsNothing);
    },
  );

  testWidgets(
    'ThemeStudioPhonePreview renders FlClash glass presets and HCT dock platter',
    (tester) async {
      final lightTheme = ParfaitThemeData.resolve(brightness: Brightness.light);
      const appearance = ThemeAppearanceSettings(
        glassMode: GlassMaterialMode.standard,
      );
      await tester.pumpWidget(
        _glassHost(
          child: ThemeStudioPhonePreview(
            appearance: appearance,
            themeCode: AppSettings.lightTheme,
            pureBlackDarkMode: false,
            floatingBottomBar: true,
          ),
        ),
      );
      final surfaces = tester
          .widgetList<LiquidGlassSurface>(find.byType(LiquidGlassSurface))
          .toList();
      expect(
        surfaces.any(
          (s) => s.style == LiquidGlassStyle.pill(lightTheme.colors),
        ),
        isTrue,
      );
      expect(
        surfaces.any(
          (s) => s.style == LiquidGlassStyle.regular(lightTheme.colors),
        ),
        isTrue,
      );
      final selectedTab = tester.widget<DecoratedBox>(
        find.descendant(
          of: find.byKey(const ValueKey('theme-studio-preview-tab-0')),
          matching: find.byWidgetPredicate(
            (w) =>
                w is DecoratedBox &&
                w.decoration is BoxDecoration &&
                (w.decoration as BoxDecoration).color != null,
          ),
        ),
      );
      final color = (selectedTab.decoration as BoxDecoration).color!;
      expect(color, dockRestingPlatterColor(lightTheme.colors));
      final hct = Hct.fromInt(color.toARGB32());
      expect(color.a, closeTo(0.85, 0.01));
      expect(hct.chroma, lessThanOrEqualTo(18.5));
      expect(hct.tone, closeTo(90.0, 1.5));

      await tester.tap(
        find.byKey(const ValueKey('theme-studio-preview-tab-1')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byType(LiquidGlassFade), findsWidgets);
      await tester.pumpAndSettle();
    },
  );
}
