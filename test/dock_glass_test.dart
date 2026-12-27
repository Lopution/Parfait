import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_color_utilities/material_color_utilities.dart'
    show Hct;
import 'package:parfait/app/icons/app_icons.dart';
import 'package:parfait/app/motion/motion_tokens.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/func_bottom_nav.dart';
import 'package:parfait/app/widgets/func_bottom_nav_lens.dart';
import 'package:parfait/app/widgets/func_bottom_nav_surface.dart';
import 'package:parfait/core/settings/theme_appearance_settings.dart';

import 'helpers/localized_app.dart';
import 'helpers/view_size.dart';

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

const _destinations = [
  FuncBottomNavDestination(
    icon: AppIcons.home,
    selectedIcon: AppIcons.homeFilled,
    label: 'Home',
  ),
  FuncBottomNavDestination(
    icon: AppIcons.ranking,
    selectedIcon: AppIcons.rankingFilled,
    label: 'Rank',
  ),
  FuncBottomNavDestination(
    icon: AppIcons.newWorks,
    selectedIcon: AppIcons.newWorksFilled,
    label: 'New',
  ),
  FuncBottomNavDestination(
    icon: AppIcons.search,
    selectedIcon: AppIcons.searchFilled,
    label: 'Search',
  ),
];

Widget _dockHarness({
  required Brightness brightness,
  required GlassMaterialMode glassMode,
  bool reduceMotion = false,
  ValueChanged<int>? onSelected,
}) => localizedApp(
  home: ParfaitTheme(
    data: ParfaitThemeData.resolve(brightness: brightness),
    child: MotionScope(
      reduce: reduceMotion,
      child: GlassScope(
        mode: glassMode,
        child: BottomBarStyleScope(
          floatingBottomBar: true,
          child: LiquidGlassHost(
            enabled: glassMode != GlassMaterialMode.none,
            child: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: Color(0xFF2B5B84)),
                Align(
                  alignment: Alignment.bottomCenter,
                  child: FuncBottomNav(
                    destinations: _destinations,
                    selectedIndex: 0,
                    onSelected: onSelected ?? (_) {},
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  ),
);

void main() {
  tearDown(LiquidGlassDebug.reset);

  test('dockRestingPlatterColor uses FlClash HCT clamped chroma, tone 90/4, and 0.85 alpha', () {
    for (final palette in const [
      AccentPalette.sakura,
      AccentPalette.azure,
      AccentPalette.monochrome,
    ]) {
      for (final brightness in Brightness.values) {
        final colors = ParfaitThemeData.resolve(
          brightness: brightness,
          accentPalette: palette,
        ).colors;
        final platter = dockRestingPlatterColor(colors);
        final hct = Hct.fromInt(platter.toARGB32());
        expect(platter.a, closeTo(0.85, 1e-2));
        expect(
          hct.tone,
          closeTo(brightness == Brightness.dark ? 4.0 : 90.0, 2.5),
        );
        expect(
          hct.chroma,
          palette == AccentPalette.monochrome
              ? lessThan(4.0)
              : inInclusiveRange(0.5, 19.0),
        );
      }
    }
  });

  testWidgets(
    'standard glass dock renders pill with zero shadow, level-1 LensGlass, shader glow, uniform ElasticPress, overdrag stretch, and 1.33x dark-lit strip',
    (tester) async {
      await tester.runAsync(LiquidGlassProgram.warmUp);
      setViewSize(tester, const Size(390, 844));
      await tester.pumpWidget(
        _dockHarness(
          brightness: Brightness.dark,
          glassMode: GlassMaterialMode.standard,
        ),
      );
      await tester.pump();

      final darkColors = ParfaitThemeData.resolve(brightness: Brightness.dark)
          .colors;
      final glassSurface = tester.widget<LiquidGlassSurface>(
        find.byType(LiquidGlassSurface),
      );
      expect(glassSurface.shadows, ParfaitElevation.none);
      expect(glassSurface.style, LiquidGlassStyle.pill(darkColors));
      expect(_layersOf<LiquidGlassLayer>(tester), hasLength(1));
      expect(_layersOf<BackdropFilterLayer>(tester), isEmpty);
      expect(find.byType(LensGlass), findsOneWidget);

      final dockRect = tester.getRect(find.byType(FuncBottomNavDock));
      final press = await tester.startGesture(
        Offset(dockRect.left + 40, dockRect.center.dy),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));

      final layersMid = _layersOf<LiquidGlassLayer>(tester);
      expect(layersMid, hasLength(2));
      expect(LiquidGlassDebug.lastCapture!.panes.map((p) => p.level).toList(), [
        0,
        1,
      ]);
      expect(layersMid.first.glow.strength, greaterThan(0));
      expect(layersMid.first.glow.wash, closeTo(0.7, 1e-6));
      expect(
        tester
            .widgetList<CustomPaint>(find.byType(CustomPaint))
            .where((cp) => cp.painter is DockTouchGlowPainter),
        isEmpty,
      );
      final expectedLit = LensContent.litColor(
        darkColors.accentText,
        brightness: LiquidGlassStyle.lensContent(darkColors).brightness,
      );
      final iconsMid = tester.widgetList<Icon>(find.byType(Icon)).toList();
      expect(iconsMid.length, _destinations.length * 2);
      expect(iconsMid.last.color, expectedLit);

      // Uniform ElasticPress swell holds scaleX == scaleY before overdrag.
      final pressTransforms = _layersOf<TransformLayer>(tester)
          .where((l) => l.transform != null && l.transform!.storage[0] > 1.0);
      expect(pressTransforms, isNotEmpty);
      final pm = pressTransforms.last.transform!.storage;
      expect(pm[0], closeTo(pm[5], 1e-6));

      // Overdrag past right edge stretches horizontally via TransformLayer.
      await press.moveTo(Offset(dockRect.right + 80, dockRect.center.dy));
      await tester.pump(const Duration(milliseconds: 32));
      await tester.pump(const Duration(milliseconds: 32));
      final sm = _layersOf<TransformLayer>(tester)
          .where((l) => l.transform != null && l.transform!.storage[0] > 1.0)
          .last
          .transform!;
      expect(sm.storage[0], greaterThan(sm.storage[5]));
      final dockSurface = tester.widget<FuncBottomNavSurface>(
        find.byType(FuncBottomNavSurface),
      );
      expect(dockSurface.stretch!.value, greaterThan(0));
      expect(
        MatrixUtils.transformPoint(sm, dockRect.center).dx,
        greaterThan(dockRect.center.dx),
      );

      await press.up();
      await tester.pumpAndSettle();
      expect(_layersOf<LiquidGlassLayer>(tester), hasLength(1));
      expect(
        _layersOf<LiquidGlassLayer>(tester).single.glow,
        LiquidGlassGlow.none,
      );

      // Opaque mode preserves elevation shadows and zero LiquidGlassLayer.
      await tester.pumpWidget(
        _dockHarness(
          brightness: Brightness.light,
          glassMode: GlassMaterialMode.none,
        ),
      );
      await tester.pump();
      expect(_layersOf<LiquidGlassLayer>(tester), isEmpty);
      expect(
        tester
            .widget<LiquidGlassSurface>(find.byType(LiquidGlassSurface))
            .shadows,
        ParfaitElevation.floatingLight,
      );
    },
  );

  testWidgets(
    'reduced motion keeps dock calm and medium floating bar uses ElasticPress',
    (tester) async {
      setViewSize(tester, const Size(390, 844));
      var selected = 0;
      await tester.pumpWidget(
        _dockHarness(
          brightness: Brightness.light,
          glassMode: GlassMaterialMode.standard,
          reduceMotion: true,
          onSelected: (i) => selected = i,
        ),
      );
      await tester.pump();
      final dockRect = tester.getRect(find.byType(FuncBottomNavDock));
      await tester.tapAt(Offset(dockRect.right - 30, dockRect.center.dy));
      await tester.pumpAndSettle();
      expect(selected, _destinations.length - 1);
      final surface = tester.widget<FuncBottomNavSurface>(
        find.byType(FuncBottomNavSurface),
      );
      expect((surface.swell?.value, surface.stretch?.value), (0.0, 0.0));

      setViewSize(tester, const Size(720, 844));
      await tester.pumpWidget(
        _dockHarness(
          brightness: Brightness.light,
          glassMode: GlassMaterialMode.standard,
        ),
      );
      await tester.pump();
      expect(find.byType(ElasticPress), findsOneWidget);
      expect(_layersOf<LiquidGlassLayer>(tester), hasLength(1));
    },
  );

  testWidgets(
    'quick tap on FuncBottomNavDock lets swell reach snap threshold before settling back to 0',
    (tester) async {
      setViewSize(tester, const Size(390, 844));
      await tester.pumpWidget(
        _dockHarness(
          brightness: Brightness.light,
          glassMode: GlassMaterialMode.standard,
        ),
      );
      await tester.pump();

      final dockRect = tester.getRect(find.byType(FuncBottomNavDock));
      final surface = tester.widget<FuncBottomNavSurface>(
        find.byType(FuncBottomNavSurface),
      );
      final swell = surface.swell!;
      expect(swell.value, 0.0);

      final gesture = await tester.startGesture(
        Offset(dockRect.left + 40, dockRect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 16));
      final atRelease = swell.value;
      expect(atRelease, lessThan(0.975));
      await gesture.up();

      var peakAfterRelease = atRelease;
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (swell.value > peakAfterRelease) {
          peakAfterRelease = swell.value;
        }
      }
      expect(peakAfterRelease, greaterThanOrEqualTo(0.975));

      await tester.pumpAndSettle();
      expect(swell.value, closeTo(0.0, 1e-3));

      // Guard against zero-size snapshot rasterization crashes on collapsed frames.
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            child: SizedBox.shrink(
              child: DockLensComposite(
                showLens: true,
                lensRect: Rect.fromLTWH(0, 0, 80, 40),
                magnify: 1.12,
                activeChild: Text('A'),
                child: Text('A'),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );
}
