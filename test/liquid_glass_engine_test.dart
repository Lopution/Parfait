import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:parfait/app/app.dart' show AppChrome;
import 'package:parfait/app/motion/motion_tokens.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/core/settings/appearance_providers.dart';

import 'helpers/localized_app.dart';

void _visitLayers(Layer root, void Function(Layer layer) visitor) {
  visitor(root);
  if (root is ContainerLayer) {
    for (
      var child = root.firstChild;
      child != null;
      child = child.nextSibling
    ) {
      _visitLayers(child, visitor);
    }
  }
}

List<T> _layersOf<T extends Layer>(WidgetTester tester) {
  final found = <T>[];
  _visitLayers(tester.binding.renderViews.first.debugLayer!, (layer) {
    if (layer is T) found.add(layer);
  });
  return found;
}

void main() {
  tearDown(LiquidGlassDebug.reset);

  test(
    'LiquidGlassStyle.toStandard, uCurves geometry, and liquidGlassInner fast path',
    () {
      final light = ParfaitThemeData.resolve(
        brightness: Brightness.light,
      ).colors;
      final dark = ParfaitThemeData.resolve(brightness: Brightness.dark).colors;

      final pillStd = LiquidGlassStyle.pill(light).toStandard();
      expect(pillStd.haze, 0);
      expect(pillStd.hazeBlur, 0);
      expect(pillStd.blur, 15.6);
      expect(pillStd.dispersion, 0);

      final lensStd = LiquidGlassStyle.lens(dark).toStandard();
      expect(lensStd.dispersion, 0);
      expect(lensStd.refraction, lessThan(0));
      expect(lensStd.brightness, 1.33);
      expect(lensStd.rimBlur, 1.5);
      expect(lensStd.endShade, 0.045);

      expect(darkGlassTint(dark), isNot(dark.surfaces.group));
      expect(glassMenuShadows(dark).single.blurRadius, 29);

      final curves = liquidGlassCornerCurves(
        const Size(240, 56),
        ParfaitShape.card,
      );
      expect(curves, hasLength(48));
      expect(curves.first, greaterThanOrEqualTo(2.0));
      expect(superellipseOctant(100, 0).n, 0);

      final regular = LiquidGlassStyle.regular(light);
      final inner = liquidGlassInner(
        const Rect.fromLTWH(0, 0, 200, 120),
        16,
        const Size(200, 120),
        regular,
        shine: false,
      );
      expect(inner.isEmpty, isFalse);
      expect(
        liquidGlassInner(
          const Rect.fromLTWH(0, 0, 200, 120),
          16,
          const Size(200, 120),
          lensStd,
          shine: false,
        ),
        Rect.zero,
      );
    },
  );

  testWidgets(
    'LiquidGlassHost handles multi-level capture, LiquidGlassGroup exclusion, hold/steadyFrost, stale cleanup, and enabled bypass',
    (tester) async {
      await tester.runAsync(LiquidGlassProgram.warmUp);
      expect(LiquidGlassProgram.current, isNotNull);
      final colors = ParfaitThemeData.resolve(
        brightness: Brightness.light,
      ).colors;
      final style = LiquidGlassStyle.regular(colors);
      final groupToken = Object();

      Widget buildTwoPanes({
        required bool grouped,
        bool enabled = true,
        bool showSecond = true,
        double secondShift = 0,
        Rect? hold,
        bool steadyFrost = false,
      }) {
        Widget pane(double top, {Rect? holdRect}) => Positioned(
          left: 40,
          top: top,
          width: 120,
          height: 48,
          child: LiquidGlass(
            style: style,
            hold: holdRect,
            steadyFrost: steadyFrost,
            child: const SizedBox.expand(),
          ),
        );
        final content = Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Color(0xFF3366AA)),
            pane(80),
            if (showSecond) pane(90 + secondShift, holdRect: hold),
          ],
        );
        return localizedApp(
          home: LiquidGlassHost(
            enabled: enabled,
            child: grouped
                ? LiquidGlassGroup(shared: groupToken, child: content)
                : content,
          ),
        );
      }

      await tester.pumpWidget(buildTwoPanes(grouped: false));
      await tester.pump();
      expect(LiquidGlassDebug.lastCapture!.panes.map((p) => p.level).toList(), [
        0,
        1,
      ]);
      expect(LiquidGlassDebug.heldCaptures, 2);

      // Grouping keeps overlapping panes on level 0.
      await tester.pumpWidget(buildTwoPanes(grouped: true));
      await tester.pump();
      expect(LiquidGlassDebug.lastCapture!.panes.map((p) => p.level).toList(), [
        0,
        0,
      ]);

      // Hold + steadyFrost reuses the same slot across small movements.
      const holdRect = Rect.fromLTWH(-12, -12, 144, 72);
      await tester.pumpWidget(
        buildTwoPanes(grouped: true, hold: holdRect, steadyFrost: true),
      );
      await tester.pump();
      final heldSlot = LiquidGlassDebug.lastCapture!.panes[1].slot;
      await tester.pumpWidget(
        buildTwoPanes(
          grouped: true,
          secondShift: 4,
          hold: holdRect,
          steadyFrost: true,
        ),
      );
      await tester.pump();
      expect(LiquidGlassDebug.lastCapture!.panes[1].slot, heldSlot);

      // Hiding the second pane drops its retained capture cleanly.
      await tester.pumpWidget(buildTwoPanes(grouped: true, showSecond: false));
      await tester.pump();
      expect(LiquidGlassDebug.heldCaptures, 1);

      // Disabling the host pushes zero LiquidGlassHostLayer and skips captures.
      final capturesBefore = LiquidGlassDebug.captures;
      await tester.pumpWidget(buildTwoPanes(grouped: false, enabled: false));
      await tester.pump();
      expect(_layersOf<LiquidGlassHostLayer>(tester), isEmpty);
      expect(LiquidGlassDebug.captures, capturesBefore);
    },
  );

  testWidgets(
    'LiquidGlassFade keeps zero rest OpacityLayer and remains transparent to LiquidGlassHost',
    (tester) async {
      final opacity = AnimationController(vsync: tester, value: 1.0);
      addTearDown(opacity.dispose);
      final colors = ParfaitThemeData.resolve(
        brightness: Brightness.light,
      ).colors;

      await tester.pumpWidget(
        localizedApp(
          home: LiquidGlassHost(
            child: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: Color(0xFF225588)),
                Center(
                  child: LiquidGlassFade(
                    opacity: opacity,
                    child: SizedBox(
                      width: 140,
                      height: 48,
                      child: LiquidGlass(
                        style: LiquidGlassStyle.regular(colors),
                        child: const Text('FadeGlass'),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(_layersOf<LiquidGlassFadeLayer>(tester), isEmpty);
      expect(_layersOf<LiquidGlassLayer>(tester), hasLength(1));

      // Intermediate alpha pushes LiquidGlassFadeLayer while keeping backdrop capture live.
      opacity.value = 0.5;
      await tester.pump();
      final fadeLayers = _layersOf<LiquidGlassFadeLayer>(tester);
      expect(fadeLayers, hasLength(1));
      expect(LiquidGlassDebug.lastCapture!.panes, hasLength(1));
      expect(
        _layersOf<LiquidGlassLayer>(tester).single.debugCaptureId,
        isNotNull,
      );

      // Zero alpha paints nothing and drops the fade layer.
      opacity.value = 0.0;
      await tester.pump();
      expect(_layersOf<LiquidGlassFadeLayer>(tester), isEmpty);
      expect(_layersOf<LiquidGlassLayer>(tester), isEmpty);
    },
  );

  testWidgets(
    'ElasticPress clamps uniform scale <= 0.25, honors reduced motion, and LensGlass mounts with LensContent.litColor',
    (tester) async {
      expect(ElasticPress.growthOf(20), closeTo(0.25, 1e-9));
      expect(ElasticPress.growthOf(200), closeTo(16 / 200, 1e-9));

      Widget pressHarness({required bool reduce}) => localizedApp(
        home: MotionScope(
          reduce: reduce,
          child: const Center(
            child: ElasticPress(
              child: RepaintBoundary(
                child: SizedBox(
                  key: Key('press-target'),
                  width: 160,
                  height: 52,
                  child: ColoredBox(color: Color(0xFF334455)),
                ),
              ),
            ),
          ),
        ),
      );

      List<TransformLayer> pressTransforms() {
        final rootLayer = tester.binding.renderViews.first.debugLayer;
        return _layersOf<TransformLayer>(tester)
            .where(
              (l) =>
                  !identical(l, rootLayer) &&
                  l.transform != null &&
                  l.transform!.storage[0] > 1.0,
            )
            .toList();
      }

      await tester.pumpWidget(pressHarness(reduce: false));
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(ElasticPress)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final swollen = pressTransforms();
      expect(swollen, isNotEmpty);
      final scaleX = swollen.last.transform!.storage[0];
      final scaleY = swollen.last.transform!.storage[5];
      expect(scaleX, greaterThan(1.0));
      expect(scaleX, lessThanOrEqualTo(1.25));
      expect(scaleX, closeTo(scaleY, 1e-6));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(pressTransforms(), isEmpty);

      // Reduced motion suppresses press swell cleanly.
      await tester.pumpWidget(pressHarness(reduce: true));
      final reducedGesture = await tester.startGesture(
        tester.getCenter(find.byType(ElasticPress)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(pressTransforms(), isEmpty);
      await reducedGesture.up();
      await tester.pumpAndSettle();

      // LensGlass mounts on its own capture level above a pill and LensContent.litColor boosts dark color.
      final darkTheme = ParfaitThemeData.resolve(brightness: Brightness.dark);
      await tester.pumpWidget(
        localizedApp(
          home: ParfaitTheme(
            data: darkTheme,
            child: LiquidGlassHost(
              child: LiquidGlassGroup(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Center(
                      child: SizedBox(
                        width: 240,
                        height: 60,
                        child: LiquidGlass(
                          style: LiquidGlassStyle.pill(darkTheme.colors),
                          child: const SizedBox.expand(),
                        ),
                      ),
                    ),
                    Center(
                      child: SizedBox(
                        width: 84,
                        height: 52,
                        child: LensGlass(
                          lift: 1.0,
                          fill: const Color(0x88333333),
                          shadow: const BoxShadow(
                            color: Color(0x33000000),
                            blurRadius: 5,
                            offset: Offset(0, 8),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(LiquidGlassDebug.lastCapture!.panes.map((p) => p.level).toList(), [
        0,
        1,
      ]);
      final litDark = LensContent.litColor(
        const Color(0xFF606060),
        brightness: LiquidGlassStyle.lensContent(darkTheme.colors).brightness,
      );
      expect(litDark.r, greaterThan(const Color(0xFF606060).r));
    },
  );

  testWidgets(
    'LiquidGlassHost.hasAncestor ignores bare BackdropGroup and _place skips single-axis zero-scale transforms',
    (tester) async {
      bool? underBareBackdropGroup;
      await tester.pumpWidget(
        localizedApp(
          home: BackdropGroup(
            child: Builder(
              builder: (context) {
                underBareBackdropGroup = LiquidGlassHost.hasAncestor(context);
                return const ParfaitScaffold(body: SizedBox.shrink());
              },
            ),
          ),
        ),
      );
      expect(underBareBackdropGroup, isFalse);
      expect(find.byType(LiquidGlassHost), findsOneWidget);

      final colors = ParfaitThemeData.resolve(
        brightness: Brightness.light,
      ).colors;
      final zeroDiagonalShear = Matrix4.identity()
        ..setEntry(0, 0, 0.0)
        ..setEntry(0, 1, 1.0);
      await tester.pumpWidget(
        localizedApp(
          home: LiquidGlassHost(
            child: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: Color(0xFF335577)),
                Center(
                  child: Transform(
                    transform: Matrix4.diagonal3Values(0.0, 1.0, 1.0),
                    child: SizedBox(
                      width: 120,
                      height: 48,
                      child: LiquidGlass(
                        style: LiquidGlassStyle.regular(colors),
                        child: const SizedBox.expand(),
                      ),
                    ),
                  ),
                ),
                Center(
                  child: Transform(
                    transform: zeroDiagonalShear,
                    child: SizedBox(
                      width: 120,
                      height: 48,
                      child: LiquidGlass(
                        style: LiquidGlassStyle.regular(colors),
                        child: const SizedBox.expand(),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(LiquidGlassDebug.lastCapture!.panes, isEmpty);
      for (final pane in _layersOf<LiquidGlassLayer>(tester)) {
        expect(pane.debugCaptureId, isNull);
      }
    },
  );

  testWidgets(
    'AppChrome mounts one root LiquidGlassHost reused by ParfaitScaffold without duplicates',
    (tester) async {
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const ParfaitScaffold(
              body: Center(
                child: LiquidGlassSurface(
                  borderRadius: ParfaitShape.pill,
                  child: SizedBox(width: 120, height: 44),
                ),
              ),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        localizedRouterApp(
          router,
          overrides: [
            glassMaterialModeProvider.overrideWithValue(
              GlassMaterialMode.standard,
            ),
          ],
          builder: (_, child) => AppChrome(
            settings: AppSettings.defaults(),
            router: router,
            child: child!,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(LiquidGlassHost), findsOneWidget);
      expect(_layersOf<LiquidGlassHostLayer>(tester), hasLength(1));
      expect(_layersOf<LiquidGlassLayer>(tester), hasLength(1));
    },
  );
}
