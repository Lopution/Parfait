import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/motion/state_fade.dart';
import 'package:parfait/app/motion/swipe_paging.dart';
import 'package:parfait/app/navigation/route_animation.dart';
import 'package:parfait/app/scroll_behavior.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/feed/feed_grid.dart';
import 'package:parfait/app/widgets/tab_swipe_switcher.dart';
import 'package:parfait/core/platform/app_root_pipeline_owner.dart';
import 'package:parfait/core/settings/theme_appearance_settings.dart';

import 'helpers/localized_app.dart';

/// The app's binding swaps in [AppRootPipelineOwner]; this one does the same
/// on top of the test binding.
class _AppRootBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  PipelineOwner createRootPipelineOwner() => AppRootPipelineOwner();
}

/// Frame timestamps of the semantics updates the view sent to the platform.
List<Duration> _recordPushes(WidgetTester tester) {
  final pushes = <Duration>[];
  tester.binding.renderViews.first.owner!.semanticsOwner!.addListener(
    () => pushes.add(tester.binding.currentSystemFrameTimeStamp),
  );
  return pushes;
}

SemanticsData? _scrollData(WidgetTester tester) {
  SemanticsData? found;
  bool visit(SemanticsNode node) {
    final data = node.getSemanticsData();
    if (data.scrollPosition != null) {
      found = data;
    } else {
      node.visitChildren(visit);
    }
    return found == null;
  }

  visit(
    tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!,
  );
  return found;
}

Widget _rows({ScrollController? controller}) => ListView.builder(
  controller: controller,
  physics: const AlwaysScrollableScrollPhysics(),
  itemCount: 200,
  itemBuilder: (_, index) => SizedBox(height: 80, child: Text('row $index')),
);

Future<void> _flingFor(WidgetTester tester, int frames) async {
  await tester.fling(find.text('row 2'), const Offset(0, -400), 2500);
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 8));
  }
}

void main() {
  _AppRootBinding();

  testWidgets('a scrolling feed pushes semantics at most once per interval '
      'and the last state arrives once it stops', (tester) async {
    final handle = tester.ensureSemantics();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              controller: controller,
              scrollCacheExtent: kFeedCacheExtent,
              slivers: [
                IllustFeedGrid(
                  itemCount: 300,
                  itemBuilder: (context, index) => SizedBox(
                    height: 160.0 + index % 3 * 60,
                    child: TextButton(
                      onPressed: () {},
                      child: Text('work $index'),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final pushes = _recordPushes(tester);

    await tester.fling(
      find.byType(CustomScrollView),
      const Offset(0, -400),
      2500,
    );
    var frames = 0;
    for (; frames < 90; frames++) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    // ~720ms of frames, all while the fling runs.
    expect(controller.position.isScrollingNotifier.value, isTrue);
    expect(pushes.length, greaterThanOrEqualTo(2));
    expect(pushes.length, lessThan(frames ~/ 12));
    for (var i = 1; i < pushes.length; i++) {
      expect(
        pushes[i] - pushes[i - 1],
        greaterThanOrEqualTo(kSemanticsPushInterval),
      );
    }

    await tester.pumpAndSettle(kSemanticsPushInterval);
    await tester.binding.delayed(kSemanticsPushInterval * 2);
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(controller.offset, greaterThan(1000));
    expect(_scrollData(tester)!.scrollPosition, controller.offset);
    final firstVisible = find
        .textContaining('work ')
        .hitTestable(at: Alignment.topCenter)
        .first;
    expect(
      find.semantics.byLabel(tester.widget<Text>(firstVisible).data!),
      findsOne,
    );
    handle.dispose();
  });

  testWidgets('a list unmounted mid-fling releases its hold', (tester) async {
    final handle = tester.ensureSemantics();
    final controller = ScrollController();
    final swapped = ValueNotifier(false);
    final label = ValueNotifier('a');
    addTearDown(controller.dispose);
    addTearDown(swapped.dispose);
    addTearDown(label.dispose);
    await tester.pumpWidget(
      localizedApp(
        scrollBehavior: const FuncScrollBehavior(),
        body: ListenableBuilder(
          listenable: Listenable.merge([swapped, label]),
          builder: (context, _) => Column(
            children: [
              Text(label.value),
              Expanded(
                child: swapped.value
                    ? const SizedBox()
                    : _rows(controller: controller),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.binding.delayed(kSemanticsPushInterval);
    final start = tester.binding.clock.now();
    final pushes = _recordPushes(tester);
    await _flingFor(tester, 20);
    expect(controller.position.isScrollingNotifier.value, isTrue);
    expect(pushes, isEmpty);

    swapped.value = true;
    await tester.pump();
    label.value = 'b';
    await tester.pump(const Duration(milliseconds: 16));
    await tester.binding.delayed(kSemanticsPushInterval);
    await tester.pump();
    // Inside the hold limit: only a released hold lets 'b' out.
    expect(
      tester.binding.clock.now().difference(start),
      lessThan(kSemanticsHoldLimit),
    );
    expect(find.semantics.byLabel('b'), findsOne);
    await tester.binding.delayed(kSemanticsPushInterval);
    handle.dispose();
  });

  testWidgets(
    'active motion keeps LiquidGlassSurface backdrop mounted and StateFade animating',
    (tester) async {
      int glassPaneLayers() {
        var count = 0;
        var engineBackdrops = 0;
        void visit(Layer layer) {
          if (layer is LiquidGlassPaneLayer) count++;
          if (layer is BackdropFilterLayer) engineBackdrops++;
          if (layer is ContainerLayer) {
            for (var c = layer.firstChild; c != null; c = c.nextSibling) {
              visit(c);
            }
          }
        }

        visit(tester.binding.renderViews.first.debugLayer!);
        expect(engineBackdrops, 0);
        return count;
      }

      double fadeOpacity(String label) {
        final fade = tester.widget<DirectFadeTransition>(
          find
              .ancestor(
                of: find.text(label),
                matching: find.byType(DirectFadeTransition),
              )
              .first,
        );
        return fade.opacity.value;
      }

      Widget harness(String label) => localizedApp(
        body: ParfaitTheme(
          data: ParfaitThemeData.resolve(brightness: Brightness.light),
          child: GlassScope(
            mode: GlassMaterialMode.standard,
            child: LiquidGlassHost(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const LiquidGlassSurface(
                    borderRadius: ParfaitShape.pill,
                    child: SizedBox(width: 240, height: 56),
                  ),
                  StateFade(kind: label, child: Text(label)),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.pumpWidget(harness('skeleton'));
      await tester.pump();
      expect(glassPaneLayers(), 1);

      // Motion active: LiquidGlassPaneLayer stays mounted and StateFade still animates.
      final hold = AppRootPipelineOwner.holdSemantics();
      addTearDown(hold);
      expect(AppRootPipelineOwner.isMotionActive, isTrue);
      await tester.pumpWidget(harness('content'));
      await tester.pump();
      expect(glassPaneLayers(), 1);
      final before = fadeOpacity('content');
      expect(before, inExclusiveRange(0, 1));
      await tester.pump(const Duration(milliseconds: 32));
      expect(fadeOpacity('content'), greaterThan(before));

      hold();
      await tester.binding.delayed(kSemanticsPushInterval * 2);
      await tester.pumpAndSettle();
      expect(glassPaneLayers(), 1);
      expect(fadeOpacity('content'), 1.0);

      // Starting motion mid-fade keeps StateFade animating instead of snapping to 1.
      await tester.pumpWidget(harness('loaded'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final midBefore = fadeOpacity('loaded');
      expect(midBefore, inExclusiveRange(0, 1));
      final midHold = AppRootPipelineOwner.holdSemantics();
      addTearDown(midHold);
      expect(AppRootPipelineOwner.isMotionActive, isTrue);
      await tester.pump(const Duration(milliseconds: 32));
      expect(glassPaneLayers(), 1);
      final midAfter = fadeOpacity('loaded');
      expect(midAfter, greaterThan(midBefore));
      expect(midAfter, lessThan(1.0));
      midHold();
      await tester.binding.delayed(kSemanticsPushInterval * 2);
      await tester.pumpAndSettle();
      expect(fadeOpacity('loaded'), 1.0);
    },
  );

  testWidgets(
    'tab switch hold tracks ticker mute/resume and owner dispose clears active holds',
    (tester) async {
      final controller = ParfaitTabController(length: 2, vsync: tester);
      try {
        Widget buildHost({required bool tickers}) => localizedApp(
          body: TickerMode(
            enabled: tickers,
            child: TabSwipeSwitcher(
              tabController: controller,
              child: const SizedBox(width: 200, height: 200),
            ),
          ),
        );

        await tester.pumpWidget(buildHost(tickers: true));
        expect(AppRootPipelineOwner.isMotionActive, isFalse);

        controller.animateTo(1, duration: const Duration(seconds: 2));
        await tester.pump();
        expect(AppRootPipelineOwner.isMotionActive, isTrue);

        // Muting tickers releases the hold; resuming mid-animation restores it.
        await tester.pumpWidget(buildHost(tickers: false));
        await tester.binding.delayed(kSemanticsPushInterval * 2);
        await tester.pump();
        expect(AppRootPipelineOwner.isMotionActive, isFalse);

        await tester.pumpWidget(buildHost(tickers: true));
        await tester.pump();
        expect(controller.indexIsChanging, isTrue);
        expect(AppRootPipelineOwner.isMotionActive, isTrue);

        // Unmounting mid-transition releases cleanly.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.binding.delayed(kSemanticsPushInterval * 2);
        await tester.pump();
        expect(AppRootPipelineOwner.isMotionActive, isFalse);
      } finally {
        controller.dispose();
      }

      // Disposing an owner with an active hold resets motion and keeps late release idempotent.
      final owner = AppRootPipelineOwner();
      final release = owner.hold();
      expect(owner.motionActive, isTrue);
      owner.dispose();
      expect(owner.motionActive, isFalse);
      release();
      expect(owner.motionActive, isFalse);
    },
  );

  testWidgets(
    'RouteAnimationScope transition keeps LiquidGlassSurface live while snapping StateFade',
    (tester) async {
      int glassPaneLayers() {
        var count = 0;
        var engineBackdrops = 0;
        void visit(Layer layer) {
          if (layer is LiquidGlassPaneLayer) count++;
          if (layer is BackdropFilterLayer) engineBackdrops++;
          if (layer is ContainerLayer) {
            for (var c = layer.firstChild; c != null; c = c.nextSibling) {
              visit(c);
            }
          }
        }

        visit(tester.binding.renderViews.first.debugLayer!);
        expect(engineBackdrops, 0);
        return count;
      }

      final routeAnim = AnimationController(
        vsync: tester,
        duration: const Duration(milliseconds: 300),
      );
      addTearDown(routeAnim.dispose);

      Widget harness(String label) => localizedApp(
        body: ParfaitTheme(
          data: ParfaitThemeData.resolve(brightness: Brightness.light),
          child: RouteAnimationScope(
            animation: routeAnim,
            child: GlassScope(
              mode: GlassMaterialMode.standard,
              child: LiquidGlassHost(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const LiquidGlassSurface(
                      borderRadius: ParfaitShape.pill,
                      child: SizedBox(width: 240, height: 56),
                    ),
                    StateFade(kind: label, child: Text(label)),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      routeAnim.forward();
      await tester.pumpWidget(harness('skeleton'));
      await tester.pump(const Duration(milliseconds: 50));
      // Live glass stays mounted across route flights (no opaque degradation).
      expect(glassPaneLayers(), 1);

      // Kind change mid-route-flight still snaps StateFade directly to 1.0.
      await tester.pumpWidget(harness('content'));
      await tester.pump();
      final fade = tester.widget<DirectFadeTransition>(
        find
            .ancestor(
              of: find.text('content'),
              matching: find.byType(DirectFadeTransition),
            )
            .first,
      );
      expect(fade.opacity.value, 1.0);
      expect(glassPaneLayers(), 1);

      await tester.pumpAndSettle();
      expect(routeAnim.status, AnimationStatus.completed);
      expect(glassPaneLayers(), 1);
      await tester.binding.delayed(kSemanticsPushInterval);
    },
  );

  testWidgets(
    'ParfaitScaffold reuses an ambient BackdropGroup and otherwise mounts its own LiquidGlassHost',
    (tester) async {
      BackdropKey? ancestorKey;
      BackdropKey? nestedKey;
      BackdropKey? standaloneKey;

      await tester.pumpWidget(
        localizedApp(
          home: LiquidGlassHost(
            child: Builder(
              builder: (context) {
                ancestorKey = BackdropGroup.of(context)?.backdropKey;
                return ParfaitScaffold(
                  body: Builder(
                    builder: (context) {
                      nestedKey = BackdropGroup.of(context)?.backdropKey;
                      return const SizedBox.shrink();
                    },
                  ),
                );
              },
            ),
          ),
        ),
      );
      expect(ancestorKey, isNotNull);
      expect(identical(nestedKey, ancestorKey), isTrue);
      expect(find.byType(LiquidGlassHost), findsOneWidget);

      await tester.pumpWidget(
        localizedApp(
          home: ParfaitScaffold(
            body: Builder(
              builder: (context) {
                standaloneKey = BackdropGroup.of(context)?.backdropKey;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      expect(standaloneKey, isNotNull);
      expect(identical(standaloneKey, ancestorKey), isFalse);
      expect(find.byType(LiquidGlassHost), findsOneWidget);
      await tester.binding.delayed(kSemanticsPushInterval);
    },
  );

  testWidgets(
    'SwipePaging balances isPaging, snaps StateFade, and prepares one tab',
    (tester) async {
      final prepared = <int>[];
      final kind = ValueNotifier('skeleton');
      final controller = ParfaitTabController(
        length: 3,
        initialIndex: 1,
        vsync: tester,
      );
      addTearDown(() {
        kind.dispose();
        controller.dispose();
      });
      await tester.pumpWidget(
        ProviderScope(
          child: localizedApp(
            body: SizedBox(
              width: 400,
              height: 400,
              child: TabSwipeSwitcher(
                tabController: controller,
                prepareTab: (i) {
                  prepared.add(i);
                  return false;
                },
                child: ColoredBox(
                  color: Colors.transparent,
                  child: Center(
                    child: ValueListenableBuilder(
                      valueListenable: kind,
                      builder: (_, v, _) => StateFade(kind: v, child: Text(v)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(SwipePaging.isPaging, isFalse);
      prepared.clear();
      final center = tester.getCenter(find.byType(TabSwipeSwitcher));
      final drag = await tester.startGesture(center);
      await drag.moveBy(const Offset(-30, 0));
      await drag.moveBy(const Offset(-30, 0));
      await tester.pump();
      expect(SwipePaging.isPaging, isTrue);
      expect(prepared.toSet(), {2});
      kind.value = 'content';
      await tester.pump();
      expect(
        tester
            .widget<DirectFadeTransition>(
              find
                  .ancestor(
                    of: find.text('content'),
                    matching: find.byType(DirectFadeTransition),
                  )
                  .first,
            )
            .opacity
            .value,
        1,
      );
      await drag.up();
      await tester.pumpAndSettle();
      expect(SwipePaging.isPaging, isFalse);

      // Unmounting mid-drag releases the active pager count cleanly.
      final drag2 = await tester.startGesture(center);
      await drag2.moveBy(const Offset(-30, 0));
      await drag2.moveBy(const Offset(-30, 0));
      await tester.pump();
      expect(SwipePaging.isPaging, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      await drag2.up();
      expect(SwipePaging.isPaging, isFalse);
      await tester.binding.delayed(kSemanticsPushInterval);
    },
  );

  testWidgets(
    'LiquidGlassHost captures downscaled local backdrop and skips recapture on unrelated repaints',
    (tester) async {
      var unrelatedTick = 0;
      final backdropShift = ValueNotifier<double>(0.0);
      addTearDown(backdropShift.dispose);
      Widget buildScene() => localizedApp(
        body: ParfaitTheme(
          data: ParfaitThemeData.resolve(brightness: Brightness.light),
          child: GlassScope(
            mode: GlassMaterialMode.standard,
            child: LiquidGlassHost(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned(
                    left: 0,
                    top: 0,
                    width: 100,
                    height: 40,
                    child: RepaintBoundary(child: Text('tick-$unrelatedTick')),
                  ),
                  ValueListenableBuilder<double>(
                    valueListenable: backdropShift,
                    builder: (_, shift, child) => Positioned(
                      left: 20,
                      top: 400 + shift,
                      width: 300,
                      height: 120,
                      child: child!,
                    ),
                    child: const RepaintBoundary(
                      child: ColoredBox(color: Color(0xFF4488FF)),
                    ),
                  ),
                  const Positioned(
                    left: 40,
                    top: 420,
                    width: 240,
                    height: 56,
                    child: LiquidGlassSurface(
                      borderRadius: ParfaitShape.pill,
                      child: SizedBox.expand(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      LiquidGlassPaneLayer findPane() {
        LiquidGlassPaneLayer? found;
        void visit(Layer layer) {
          if (layer is LiquidGlassPaneLayer) found = layer;
          if (layer is ContainerLayer) {
            for (var c = layer.firstChild; c != null; c = c.nextSibling) {
              visit(c);
            }
          }
        }

        visit(tester.binding.renderViews.first.debugLayer!);
        return found!;
      }

      await tester.runAsync(LiquidGlassProgram.warmUp);
      expect(LiquidGlassProgram.current, isNotNull);

      await tester.pumpWidget(buildScene());
      await tester.pump();
      final pane = findPane();
      final captureSize = pane.debugCaptureSize;
      expect(captureSize, isNotNull);
      expect(captureSize!.width, lessThan(260));
      expect(captureSize.height, lessThan(120));
      final firstId = pane.debugCaptureId;
      expect(firstId, isNotNull);

      // Unrelated repaint outside the glass capture rect reuses cached capture.
      unrelatedTick = 1;
      await tester.pumpWidget(buildScene());
      await tester.pump();
      expect(pane.debugCaptureId, firstId);

      // Moving content behind the glass pane invalidates and recaptures.
      backdropShift.value = 12;
      await tester.pump();
      expect(pane.debugCaptureId, greaterThan(firstId!));

      // At 120Hz (8ms) during active motion, frosted captures pace to ~60Hz
      // and snap exact as soon as motion settles.
      final hold = AppRootPipelineOwner.holdSemantics();
      late int resumedId;
      try {
        backdropShift.value = 20;
        await tester.pump(const Duration(milliseconds: 16));
        final pacedBaseId = pane.debugCaptureId!;

        backdropShift.value = 28;
        await tester.pump(const Duration(milliseconds: 8));
        expect(pane.debugCaptureId, pacedBaseId);

        backdropShift.value = 36;
        await tester.pump(const Duration(milliseconds: 8));
        resumedId = pane.debugCaptureId!;
        expect(resumedId, greaterThan(pacedBaseId));

        // End motion on a skipped frame; settle listener forces exact recapture.
        backdropShift.value = 44;
        await tester.pump(const Duration(milliseconds: 8));
        expect(pane.debugCaptureId, resumedId);
      } finally {
        hold();
      }
      await tester.binding.delayed(kSemanticsPushInterval * 2);
      await tester.pump();
      expect(pane.debugCaptureId, greaterThan(resumedId));

      // Unblurred lenses (blur == 0) never skip frames during 120Hz motion.
      final dark = ParfaitThemeData.resolve(brightness: Brightness.dark).colors;
      final lensShift = ValueNotifier<double>(0.0);
      addTearDown(lensShift.dispose);
      await tester.pumpWidget(
        localizedApp(
          body: LiquidGlassHost(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ValueListenableBuilder<double>(
                  valueListenable: lensShift,
                  builder: (_, shift, child) => Positioned(
                    left: 20,
                    top: 200 + shift,
                    width: 200,
                    height: 100,
                    child: child!,
                  ),
                  child: const ColoredBox(color: Color(0xFF4488FF)),
                ),
                Positioned(
                  left: 40,
                  top: 220,
                  width: 120,
                  height: 48,
                  child: LiquidGlass(
                    style: LiquidGlassStyle.lens(dark),
                    child: const SizedBox.expand(),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      final holdLens = AppRootPipelineOwner.holdSemantics();
      try {
        await tester.pump(const Duration(milliseconds: 16));
        final lensPane = findPane();
        final lensId1 = lensPane.debugCaptureId!;
        lensShift.value = 10;
        await tester.pump(const Duration(milliseconds: 8));
        expect(lensPane.debugCaptureId, greaterThan(lensId1));
      } finally {
        holdLens();
      }
      await tester.binding.delayed(kSemanticsPushInterval * 2);
    },
  );
}
