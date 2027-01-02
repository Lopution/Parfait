import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/motion/app_overlays.dart';
import 'package:parfait/app/motion/motion_tokens.dart';
import 'package:parfait/app/motion/scroll_hide.dart';
import 'package:parfait/app/navigation/func_page.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/tab_swipe_switcher.dart';
import 'package:parfait/core/settings/settings_enums.dart';
import 'package:parfait/core/settings/theme_appearance_settings.dart';
import 'package:parfait/features/illust/detail/widgets/detail_action_bar.dart';

import 'helpers/detail_world.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/layer_contract.dart';
import 'helpers/localized_app.dart';
import 'helpers/prompt_host.dart';

void _setDprView(WidgetTester tester, Size logicalSize, double dpr) {
  tester.view
    ..physicalSize = logicalSize * dpr
    ..devicePixelRatio = dpr;
  addTearDown(tester.view.reset);
}

void main() {
  tearDown(LiquidGlassDebug.reset);

  testWidgets(
    'DetailActionBar sliding over static backdrop reuses held glass with zero atlas recaptures',
    (tester) async {
      _setDprView(tester, const Size(360, 780), 3.5);
      await tester.runAsync(LiquidGlassProgram.warmUp);

      final (container, _, _) = await makeWorld();
      final visibility = AnimationController(
        vsync: tester,
        duration: const Duration(milliseconds: 240),
        value: 1.0,
      );
      addTearDown(visibility.dispose);
      final entity = parseIllust(illustJson(101));

      // Keep the backdrop strictly static (no scrolling ListView behind the
      // glass) so adding hold + steadyFrost in Wave 1 drops atlasRecordersDelta
      // to 0 instead of recapturing scrolled pixels.
      await tester.pumpWidget(
        localizedApp(
          container: container,
          builder: promptHostBuilder,
          home: ParfaitTheme(
            data: ParfaitThemeData.resolve(brightness: Brightness.light),
            child: MotionScope(
              reduce: false,
              speed: AnimationSpeed.normal,
              child: GlassScope(
                mode: GlassMaterialMode.standard,
                child: LiquidGlassHost(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      const ColoredBox(color: Color(0xFF2B5B84)),
                      Align(
                        alignment: Alignment.bottomCenter,
                        child: DetailActionBar(
                          entity: entity,
                          visibility: visibility,
                          onDownload: () {},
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
      await tester.pump();
      expect(visibility.value, 1.0);
      final recordersBefore = LiquidGlassDebug.atlasRecorders;

      for (final next in const [0.85, 0.6, 0.35]) {
        visibility.value = next;
        await tester.pump();
      }

      final recordersDelta = LiquidGlassDebug.atlasRecorders - recordersBefore;
      expect(
        recordersDelta,
        0,
        reason:
            'Held sliding DetailActionBar should reuse glass atlas over a '
            'static backdrop (got atlasRecordersDelta=$recordersDelta)',
      );

      // Hiding (visibility == 0) stops offscreen glass capture; sliding back
      // to 1.0 and down again still reuses the held glass cleanly.
      visibility.value = 0.0;
      await tester.pump();
      expect(LiquidGlassDebug.heldCaptures, 0);
      visibility.value = 1.0;
      await tester.pump();
      await tester.pump();
      final afterReturn = LiquidGlassDebug.atlasRecorders;
      for (final next in const [0.8, 0.5]) {
        visibility.value = next;
        await tester.pump();
      }
      expect(LiquidGlassDebug.atlasRecorders - afterReturn, 0);
    },
  );

  testWidgets(
    'TabSlideStack stays physical-pixel snapped mid-transition at dpr=3.5',
    (tester) async {
      _setDprView(tester, const Size(360, 780), 3.5);
      final controller = ParfaitTabController(length: 2, vsync: tester);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        localizedApp(
          home: TabSwipeSwitcher(
            tabController: controller,
            child: TabSlideStack(
              controller: controller,
              children: const [
                SizedBox.expand(child: Text('Tab one')),
                SizedBox.expand(child: Text('Tab two')),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      final stackScope = find.byType(TabSlideStack);
      final baseline = captureParagraphPositions(tester, scope: stackScope);

      controller.offset = 0.37;
      await tester.pump();
      final unsnapped = findUnsnappedTranslationDeltas(
        tester,
        dpr: 3.5,
        scope: stackScope,
        baseline: baseline,
      );
      expect(
        unsnapped,
        isEmpty,
        reason: 'TabSlideStack emitted unsnapped slide offsets: $unsnapped',
      );
    },
  );

  testWidgets(
    'ScrollHiddenChrome stays physical-pixel snapped mid-slide at dpr=3.5',
    (tester) async {
      _setDprView(tester, const Size(360, 780), 3.5);
      final visibility = AnimationController(vsync: tester, value: 1.0);
      addTearDown(visibility.dispose);

      await tester.pumpWidget(
        localizedApp(
          home: Align(
            alignment: Alignment.bottomCenter,
            child: ScrollHiddenChrome(
              visibility: visibility,
              child: const RepaintBoundary(
                child: SizedBox(
                  width: 200,
                  height: 56,
                  child: Text('Bottom bar'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final chromeScope = find.byType(ScrollHiddenChrome);
      final baseline = captureParagraphPositions(tester, scope: chromeScope);

      visibility.value = 0.37;
      await tester.pump();
      final unsnapped = findUnsnappedTranslationDeltas(
        tester,
        dpr: 3.5,
        scope: chromeScope,
        baseline: baseline,
      );
      expect(
        unsnapped,
        isEmpty,
        reason:
            'ScrollHiddenChrome emitted unsnapped slide offsets: $unsnapped',
      );
    },
  );

  testWidgets(
    'pushing and popping ParfaitSheet preserves underlying route Element identity and layout count',
    (tester) async {
      var layouts = 0;
      final navKey = GlobalKey<NavigatorState>();
      late BuildContext routeContext;
      const underlyingKey = ValueKey('underlying');

      await tester.pumpWidget(
        localizedApp(
          home: ParfaitTheme(
            data: ParfaitThemeData.resolve(brightness: Brightness.light),
            child: MotionScope(
              reduce: false,
              speed: AnimationSpeed.normal,
              child: Builder(
                builder: (context) => Navigator(
                  key: navKey,
                  onGenerateRoute: (_) => FuncPage<void>(
                    transitionDuration: const Duration(milliseconds: 200),
                    reverseTransitionDuration: const Duration(
                      milliseconds: 200,
                    ),
                    child: LayoutCountProbe(
                      onLayout: () => layouts++,
                      child: Builder(
                        builder: (ctx) {
                          routeContext = ctx;
                          return const SizedBox.expand(
                            key: underlyingKey,
                            child: Text('Underlying route'),
                          );
                        },
                      ),
                    ),
                  ).createRoute(context),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final initialElement = tester.element(find.byKey(underlyingKey));
      expect(layouts, 1);

      // Push the sheet onto `navKey` (not the outer MaterialApp navigator) so
      // `navKey.currentState!.pop()` dismisses the sheet cleanly.
      unawaited(
        showAppBottomSheet<void>(
          context: routeContext,
          builder: (_) =>
              const SizedBox(height: 180, child: Text('Sheet body')),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();
      expect(
        identical(tester.element(find.byKey(underlyingKey)), initialElement),
        isTrue,
      );
      expect(layouts, 1);

      navKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(
        identical(tester.element(find.byKey(underlyingKey)), initialElement),
        isTrue,
      );
      expect(layouts, 1);
    },
  );
}
