import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart' show PointerDeviceKind, kPressTimeout;
import 'package:flutter/rendering.dart' show OpacityLayer, ScrollDirection;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:parfait/app/haptics/app_haptics.dart';
import 'package:parfait/app/haptics/haptics_driver.dart';
import 'package:parfait/app/motion/drag_to_dismiss.dart';
import 'package:parfait/app/motion/motion_tokens.dart';
import 'package:parfait/app/motion/press_scale.dart';
import 'package:parfait/app/motion/removal.dart';
import 'package:parfait/app/motion/reveal.dart';
import 'package:parfait/app/motion/scroll_hide.dart';
import 'package:parfait/app/motion/spring_size.dart';
import 'package:parfait/app/motion/state_fade.dart';
import 'package:parfait/app/motion/state_icon_switcher.dart';
import 'package:parfait/app/motion/still_work.dart';
import 'package:parfait/app/motion/theme_cross_fade.dart';
import 'package:parfait/app/ui/theme/material_host_adapter.dart';
import 'package:parfait/app/ui/controls/parfait_spinner.dart';
import 'package:parfait/app/ui/controls/parfait_slider.dart';
import 'package:parfait/app/ui/controls/parfait_switch.dart';
import 'package:parfait/app/ui/primitives/parfait_surface.dart';
import 'package:parfait/app/icons/app_icons.dart';
import 'package:parfait/app/widgets/fit_label.dart';
import 'package:parfait/app/widgets/func_bottom_nav_surface.dart';
import 'package:parfait/app/widgets/skeleton/func_skeleton.dart';
import 'package:parfait/app/widgets/smooth_wheel_scroll.dart';
import 'package:parfait/core/settings/app_settings.dart';

import 'helpers/recording_haptics.dart';
import 'helpers/touch.dart';

Widget _wrap(
  Widget child, {
  bool reduce = false,
  bool platformDisable = false,
  AnimationSpeed speed = AnimationSpeed.normal,
}) {
  final app = MaterialApp(
    theme: replicaTheme(Brightness.light),
    home: MotionScope(
      reduce: reduce,
      speed: speed,
      child: Scaffold(body: child),
    ),
  );
  if (!platformDisable) return app;
  return MediaQuery(
    data: const MediaQueryData(disableAnimations: true),
    child: app,
  );
}

/// The rendered press scale: PressScale drives a [ScaleTransition] from its
/// own spring controller. 1.0 when the wrapper renders no transition.
double _pressScale(WidgetTester tester) {
  final transition = find.descendant(
    of: find.byType(PressScale),
    matching: find.byType(ScaleTransition),
  );
  if (transition.evaluate().isEmpty) return 1;
  return tester.widget<ScaleTransition>(transition).scale.value;
}

void main() {
  testWidgets('the motion gate collapses every token; the speed scales them', (
    tester,
  ) async {
    const off = Duration.zero;
    // The spring at normal speed: its settle time and stiffness.
    (Duration, double)? normal;
    Future<void> check(
      String name,
      Duration expected, {
      bool reduce = false,
      bool platformDisable = false,
      bool iosReduce = false,
      AnimationSpeed speed = AnimationSpeed.normal,
    }) async {
      if (iosReduce) {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(reduceMotion: true);
      }
      late Duration duration;
      late Duration springDuration;
      SpringDescription? spring;
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) {
              duration = MotionTokens.resolve(context, MotionTokens.spatial);
              (springDuration, _) = MotionTokens.springCurve(
                context,
                MotionSpring.spatialDefault,
              );
              spring = MotionTokens.spring(context, MotionSpring.spatialFast);
              return const SizedBox.shrink();
            },
          ),
          reduce: reduce,
          platformDisable: platformDisable,
          speed: speed,
        ),
      );
      tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
      expect(duration, expected, reason: name);
      expect(spring == null, expected == off, reason: name);
      if (expected == off) {
        expect(springDuration, off, reason: name);
        return;
      }
      // A speed f times slower stretches a spring f times in time: it
      // settles f times later, at 1/f² the stiffness.
      final f = expected.inMicroseconds / MotionTokens.spatial.inMicroseconds;
      final (normalSettle, normalStiffness) = normal ??= (
        springDuration,
        spring!.stiffness,
      );
      expect(
        springDuration.inMicroseconds / normalSettle.inMicroseconds,
        closeTo(f, 0.01),
        reason: name,
      );
      expect(
        normalStiffness / spring!.stiffness,
        closeTo(f * f, 1e-4),
        reason: name,
      );
    }

    await check('plays', MotionTokens.spatial);
    await check(
      'slow',
      MotionTokens.spatial * (450 / 350),
      speed: AnimationSpeed.slow,
    );
    await check(
      'fast',
      MotionTokens.spatial * (250 / 350),
      speed: AnimationSpeed.fast,
    );
    await check(
      'the in-app setting wins over the speed',
      off,
      reduce: true,
      speed: AnimationSpeed.slow,
    );
    await check('platform disableAnimations', off, platformDisable: true);
    // iOS "Reduce Motion" sets reduceMotion without disableAnimations: read
    // on its own, or those users get full animation.
    await check('platform reduceMotion', off, iosReduce: true);
  });

  test('a spring curve starts at 0 and ends exactly at 1', () {
    for (final token in MotionSpring.values) {
      final curve = SpringCurve(
        SpringDescription.withDampingRatio(
          mass: 1,
          stiffness: token.stiffness,
          ratio: token.dampingRatio,
        ),
      );
      expect(curve.transform(0), 0, reason: token.name);
      expect(curve.transform(1), 1, reason: token.name);
      // Within the settle tolerance just before the end.
      expect(curve.transform(0.999), closeTo(1, 0.002), reason: token.name);
    }
  });

  group('PressScale', () {
    testWidgets('pointer down springs to pressScale, up springs back', (
      tester,
    ) async {
      // The child must be hit-testable: a bare SizedBox/ColoredBox is not
      // (hitTestSelf returns false), so the Listener never sees the pointer.
      // Real callers are always opaque card content — Text stands in here.
      await tester.pumpWidget(
        _wrap(const PressScale(child: Text('card content'))),
      );
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(PressScale)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final mid = _pressScale(tester);
      expect(mid, lessThan(1));
      expect(mid, greaterThan(MotionTokens.pressScale));
      await tester.pumpAndSettle();
      expect(_pressScale(tester), MotionTokens.pressScale);

      await gesture.up();
      await tester.pumpAndSettle();
      // Exactly 1 at rest: a near-1 scale keeps a non-identity transform.
      expect(_pressScale(tester), 1);
    });

    testWidgets('a release after the press removed the widget is ignored', (
      tester,
    ) async {
      // A long press that swaps the list it was in disposes the pressed
      // widget while the finger is still down; the up event still reaches
      // the old Listener.
      await tester.pumpWidget(
        _wrap(const PressScale(child: Text('card content'))),
      );
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(PressScale)),
      );
      await tester.pump();
      await tester.pumpWidget(_wrap(const Text('another list')));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('the press-feedback setting turns the scale off', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MotionScope(
            reduce: false,
            pressFeedback: false,
            child: const Scaffold(
              body: PressScale(child: Text('card content')),
            ),
          ),
        ),
      );
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(PressScale)),
      );
      await tester.pumpAndSettle();
      expect(_pressScale(tester), 1);
      await gesture.up();
    });

    Widget scrollingCard() => _wrap(
      ListView(
        children: [
          const PressScale(
            // Opaque + tall: stays hit-testable and mounted after the
            // drag scrolls it partway up the viewport.
            child: ColoredBox(
              color: Colors.white,
              child: SizedBox(height: 100, child: Text('card content')),
            ),
          ),
          for (var i = 0; i < 40; i++)
            SizedBox(height: 60, child: Text('row $i')),
        ],
      ),
    );

    testWidgets('inside a scrollable a swipe never shows the press', (
      tester,
    ) async {
      setDeviceTouchSlop(tester);
      await tester.pumpWidget(scrollingCard());
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(PressScale)),
      );
      await tester.pump(kPressTimeout ~/ 2);
      expect(_pressScale(tester), 1.0);

      // The drag claims the pointer before the deadline, past the device's
      // slop: the pending press is dropped, not shown late.
      await gesture.moveBy(const Offset(0, -12));
      await tester.pump(kPressTimeout);
      expect(_pressScale(tester), 1.0);
      await gesture.up();
    });

    testWidgets('a scroll takeover releases the pressed scale', (tester) async {
      setDeviceTouchSlop(tester);
      await tester.pumpWidget(scrollingCard());
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(PressScale)),
      );
      // A held finger presses once the deadline passes.
      await tester.pump(kPressTimeout);
      await tester.pump(const Duration(milliseconds: 300));
      expect(_pressScale(tester), closeTo(MotionTokens.pressScale, 1e-3));

      // The drag becomes a scroll: the ListView's recognizer claims the
      // pointer past the device's slop and the press springs back while
      // the finger is still down.
      await gesture.moveBy(const Offset(0, -12));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(_pressScale(tester), closeTo(1, 1e-3));
      await gesture.up();
    });
  });

  group('StateIconSwitcher', () {
    Widget switcher(bool selected) => StateIconSwitcher(
      value: selected,
      child: Icon(selected ? Icons.check_circle : Icons.circle_outlined),
    );

    /// Scale and opacity wrapped around the icon drawn for [icon].
    (double, double) entering(WidgetTester tester, IconData icon) {
      final scale = tester.widget<ScaleTransition>(
        find
            .ancestor(
              of: find.byIcon(icon),
              matching: find.byType(ScaleTransition),
            )
            .first,
      );
      final fade = tester.widget<FadeTransition>(
        find
            .ancestor(
              of: find.byIcon(icon),
              matching: find.byType(FadeTransition),
            )
            .first,
      );
      return (scale.scale.value, fade.opacity.value);
    }

    testWidgets('the first build and a same-state rebuild show it at rest', (
      tester,
    ) async {
      await tester.pumpWidget(_wrap(switcher(true)));
      expect(entering(tester, Icons.check_circle), (1.0, 1.0));
      await tester.pumpWidget(_wrap(switcher(true)));
      await tester.pump(const Duration(milliseconds: 40));
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      expect(entering(tester, Icons.check_circle), (1.0, 1.0));
    });

    testWidgets('a swap pops the new icon past its size and back', (
      tester,
    ) async {
      await tester.pumpWidget(_wrap(switcher(false)));
      await tester.pumpWidget(_wrap(switcher(true)));
      var peak = 0.0;
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final (scale, opacity) = entering(tester, Icons.check_circle);
        if (scale > peak) peak = scale;
        // The fade lands well before the pop does.
        if (i == 12) expect(opacity, 1.0);
      }
      expect(peak, greaterThan(1.05));
      expect(find.byIcon(Icons.circle_outlined), findsNothing);
      expect(entering(tester, Icons.check_circle), (1.0, 1.0));
    });

    testWidgets('reduced motion swaps at once', (tester) async {
      await tester.pumpWidget(_wrap(switcher(false), reduce: true));
      await tester.pumpWidget(_wrap(switcher(true), reduce: true));
      await tester.pump();
      expect(find.byIcon(Icons.circle_outlined), findsNothing);
      expect(entering(tester, Icons.check_circle), (1.0, 1.0));
    });
  });

  group('Removable', () {
    Widget list(
      RemovalController controller,
      List<String> ids, {
      RemovalStyle style = RemovalStyle.row,
      bool reduce = false,
    }) => _wrap(
      RemovalScope(
        controller: controller,
        child: ListView(
          children: [
            for (final id in ids)
              Removable(
                id: id,
                style: style,
                child: SizedBox(height: 50, child: Text(id)),
              ),
          ],
        ),
      ),
      reduce: reduce,
    );

    double opacity(WidgetTester tester, String id) => tester
        .widget<FadeTransition>(
          find
              .ancestor(
                of: find.text(id),
                matching: find.byType(FadeTransition),
              )
              .first,
        )
        .opacity
        .value;

    testWidgets('a row collapses and fades before the commit, and the '
        'exit future waits for it', (tester) async {
      final controller = RemovalController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(list(controller, ['a', 'b']));
      final bTop = tester.getTopLeft(find.text('b')).dy;

      var done = false;
      unawaited(controller.playExit(['a']).then((_) => done = true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(done, isFalse);
      expect(tester.getTopLeft(find.text('b')).dy, lessThan(bTop));
      expect(opacity(tester, 'a'), inExclusiveRange(0, 1));

      // spatialFast settles in ~225 ms.
      await tester.pump(const Duration(milliseconds: 200));
      expect(done, isTrue);
      expect(tester.getTopLeft(find.text('b')).dy, bTop - 50);
      expect(opacity(tester, 'b'), 1);
    });

    testWidgets('leaving lists rows from exit start until restore or '
        'disposal', (tester) async {
      final controller = RemovalController();
      addTearDown(controller.dispose);
      var notified = 0;
      controller.leaving.addListener(() => notified++);
      await tester.pumpWidget(list(controller, ['a', 'b']));
      expect(controller.leaving.value, isEmpty);

      // Only rows on screen: an off-screen id has nothing to reshape and
      // would never be unregistered.
      unawaited(controller.playExit(['a', 'gone']));
      expect(controller.leaving.value, {'a'});
      expect(notified, 1);
      await tester.pumpAndSettle();

      controller.restore(['a']);
      expect(controller.leaving.value, isEmpty);
      expect(notified, 2);
      await tester.pumpAndSettle();

      // The commit drops 'b': it is forgotten as it unregisters, without a
      // notification in the middle of finalizing the tree.
      unawaited(controller.playExit(['b']));
      await tester.pumpAndSettle();
      expect(controller.leaving.value, {'b'});
      await tester.pumpWidget(list(controller, ['a']));
      expect(tester.takeException(), isNull);
      expect(controller.leaving.value, isEmpty);
      expect(notified, 3);
    });

    testWidgets('restore brings a row back after a failed commit', (
      tester,
    ) async {
      final controller = RemovalController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(list(controller, ['a', 'b']));
      final bTop = tester.getTopLeft(find.text('b')).dy;
      unawaited(controller.playExit(['a']));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('b')).dy, bTop - 50);

      controller.restore(['a']);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('b')).dy, bTop);
      expect(opacity(tester, 'a'), 1);
    });

    testWidgets('reduced motion and ids off screen complete at once', (
      tester,
    ) async {
      final controller = RemovalController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(list(controller, ['a', 'b'], reduce: true));
      final bTop = tester.getTopLeft(find.text('b')).dy;

      var done = false;
      unawaited(controller.playExit(['a', 'gone']).then((_) => done = true));
      await tester.pump();
      expect(done, isTrue);
      expect(tester.getTopLeft(find.text('b')).dy, bTop - 50);
    });

    testWidgets('a recycled slot showing another id starts present', (
      tester,
    ) async {
      final controller = RemovalController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(list(controller, ['a', 'b']));
      unawaited(controller.playExit(['a']));
      await tester.pumpAndSettle();

      // The commit drops 'a': its unkeyed slot now shows 'b'.
      await tester.pumpWidget(list(controller, ['b']));
      expect(opacity(tester, 'b'), 1);
      expect(tester.getSize(find.text('b')).height, 50);
    });

    testWidgets('a row disposed mid-exit does not leave the exit hanging', (
      tester,
    ) async {
      final controller = RemovalController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(list(controller, ['a', 'b']));
      var done = false;
      unawaited(controller.playExit(['a']).then((_) => done = true));
      await tester.pump(const Duration(milliseconds: 60));

      await tester.pumpWidget(_wrap(const SizedBox.shrink()));
      await tester.pump();
      expect(done, isTrue);
    });

    Widget inserted(
      RemovalController controller, {
      bool reduce = false,
    }) => _wrap(
      RemovalScope(
        controller: controller,
        // A Column: a lazy list counts the zero-height first frame offstage.
        child: Column(
          children: const [
            Removable(
              id: 'new',
              animateIn: true,
              child: SizedBox(height: 50, child: Text('new')),
            ),
            SizedBox(height: 50, child: Text('below')),
          ],
        ),
      ),
      reduce: reduce,
    );

    testWidgets('an inserted row grows in and fades from zero', (tester) async {
      await tester.pumpWidget(inserted(RemovalController()));
      final belowTop = tester.getTopLeft(find.text('below')).dy;
      expect(opacity(tester, 'new'), 0);

      await tester.pump(const Duration(milliseconds: 60));
      expect(opacity(tester, 'new'), inExclusiveRange(0, 1));
      expect(tester.getTopLeft(find.text('below')).dy, greaterThan(belowTop));

      await tester.pumpAndSettle();
      expect(opacity(tester, 'new'), 1);
      expect(tester.getTopLeft(find.text('below')).dy, belowTop + 50);
    });
  });

  group('StateFade', () {
    Widget faded(Object kind, {bool reduce = false}) => _wrap(
      StateFade(kind: kind, child: Text('$kind')),
      reduce: reduce,
    );

    double opacity(WidgetTester tester, String text) => tester
        .widget<FadeTransition>(
          find
              .ancestor(
                of: find.text(text),
                matching: find.byType(FadeTransition),
              )
              .first,
        )
        .opacity
        .value;

    testWidgets('the first build and a same-kind rebuild show it at once', (
      tester,
    ) async {
      await tester.pumpWidget(faded('content'));
      expect(opacity(tester, 'content'), 1);
      await tester.pumpWidget(faded('content'));
      expect(opacity(tester, 'content'), 1);
    });

    testWidgets('onMount fades in on the first build', (tester) async {
      await tester.pumpWidget(
        _wrap(const StateFade.onMount(child: Text('empty'))),
      );
      expect(opacity(tester, 'empty'), 1 / 255);
      await tester.pumpAndSettle();
      expect(opacity(tester, 'empty'), 1);
    });

    testWidgets('a new state paints in its first frame and fades after it', (
      tester,
    ) async {
      await tester.pumpWidget(faded('skeleton'));
      await tester.pumpWidget(faded('content'));
      // Alpha 1 of 255, the lowest that paints.
      expect(
        tester.layers.whereType<OpacityLayer>().map((layer) => layer.alpha),
        contains(1),
      );
      // The fade's clock starts after that frame, however long it took.
      await tester.pump(const Duration(milliseconds: 100));
      expect(opacity(tester, 'content'), 1 / 255);
      await tester.pump(const Duration(milliseconds: 16));
      expect(opacity(tester, 'content'), inExclusiveRange(1 / 255, 1));
    });

    testWidgets('reduced motion and frozen tickers show the state at once', (
      tester,
    ) async {
      await tester.pumpWidget(faded('skeleton', reduce: true));
      await tester.pumpWidget(faded('content', reduce: true));
      expect(opacity(tester, 'content'), 1);

      await tester.pumpWidget(
        _wrap(
          const TickerMode(
            enabled: false,
            child: StateFade.onMount(child: Text('error')),
          ),
        ),
      );
      expect(opacity(tester, 'error'), 1);
    });
  });

  testWidgets('a ticker partition mutes with its ancestor', (tester) async {
    late ValueListenable<TickerModeData> card;
    Widget build({required bool enabled}) => TickerMode(
      enabled: enabled,
      child: TickerPartition(
        child: Builder(
          builder: (context) {
            card = TickerMode.getValuesNotifier(context);
            return const SizedBox();
          },
        ),
      ),
    );

    await tester.pumpWidget(build(enabled: true));
    expect(card.value.enabled, isTrue);
    await tester.pumpWidget(build(enabled: false));
    expect(card.value.enabled, isFalse);
  });

  testWidgets('work ahead waits for a running animation to end', (
    tester,
  ) async {
    var ended = false;
    bool? endedAtWork;
    await tester.pumpWidget(
      MaterialApp(
        home: Column(
          children: [
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(milliseconds: 300),
              onEnd: () => ended = true,
              builder: (_, value, _) =>
                  Opacity(opacity: value, child: const Text('in')),
            ),
            _StillPieces(pieces: 1, onPiece: () => endedAtWork = ended),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(endedAtWork, isTrue);
  });

  testWidgets('work ahead behind a looping indicator waits once a run, '
      'not once a piece', (tester) async {
    var done = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Column(
          children: [
            const CircularProgressIndicator(),
            _StillPieces(pieces: 5, onPiece: () => done++),
          ],
        ),
      ),
    );
    var frames = 0;
    while (done < 5 && frames < 400) {
      await tester.pump(const Duration(milliseconds: 16));
      frames++;
    }
    expect(done, 5);
    expect(frames, lessThan(StillWork.maxAnimationFrames + 5 * 3));
  });

  group('SpringSize', () {
    Widget section(bool open, {bool reduce = false}) => _wrap(
      Column(
        children: [
          SpringSize(
            child: open
                ? const SizedBox(height: 100, width: 10)
                : const SizedBox.shrink(),
          ),
          const Text('below'),
        ],
      ),
      reduce: reduce,
    );

    testWidgets('opening and closing animate the height', (tester) async {
      await tester.pumpWidget(section(false));
      final closedTop = tester.getTopLeft(find.text('below')).dy;

      await tester.pumpWidget(section(true));
      await tester.pump(const Duration(milliseconds: 60));
      expect(
        tester.getTopLeft(find.text('below')).dy,
        inExclusiveRange(closedTop, closedTop + 100),
      );
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('below')).dy, closedTop + 100);

      await tester.pumpWidget(section(false));
      await tester.pump(const Duration(milliseconds: 60));
      expect(
        tester.getTopLeft(find.text('below')).dy,
        inExclusiveRange(closedTop, closedTop + 100),
      );
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('below')).dy, closedTop);
    });

    testWidgets('reduced motion resizes at once', (tester) async {
      await tester.pumpWidget(section(false, reduce: true));
      final closedTop = tester.getTopLeft(find.text('below')).dy;
      await tester.pumpWidget(section(true, reduce: true));
      await tester.pump();
      expect(tester.getTopLeft(find.text('below')).dy, closedTop + 100);
    });
  });

  group('Reveal', () {
    Widget note(bool shown, {bool reduce = false}) =>
        _wrap(Reveal(child: shown ? const Text('note') : null), reduce: reduce);

    double opacity(WidgetTester tester) => tester
        .widget<FadeTransition>(
          find.descendant(
            of: find.byType(Reveal),
            matching: find.byType(FadeTransition),
          ),
        )
        .opacity
        .value;

    testWidgets('fades in, and fades out before the block leaves', (
      tester,
    ) async {
      await tester.pumpWidget(note(false));
      expect(find.text('note'), findsNothing);

      await tester.pumpWidget(note(true));
      await tester.pump(const Duration(milliseconds: 30));
      expect(opacity(tester), inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(opacity(tester), 1);

      await tester.pumpWidget(note(false));
      await tester.pump(const Duration(milliseconds: 30));
      expect(opacity(tester), inExclusiveRange(0, 1));
      // Its callbacks are stale: a leaving block takes no taps.
      expect(find.text('note').hitTestable(), findsNothing);
      await tester.pumpAndSettle();
      expect(find.text('note'), findsNothing);
    });

    testWidgets('reduced motion hides at once', (tester) async {
      await tester.pumpWidget(note(true, reduce: true));
      await tester.pumpWidget(note(false, reduce: true));
      expect(find.text('note'), findsNothing);
    });
  });

  group('DragToDismiss', () {
    double dragOffset(WidgetTester tester) {
      // The outer Transform is the translate; the inner one is the scale.
      final transform = tester.widget<Transform>(
        find
            .descendant(
              of: find.byType(DragToDismiss),
              matching: find.byType(Transform),
            )
            .first,
      );
      return transform.transform.getTranslation().y;
    }

    /// A short downward pull released with a decayed velocity: below both
    /// dismissDistance and dismissVelocity, so the surface cancels back.
    Future<void> dragDownAndRelease(WidgetTester tester) async {
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(DragToDismiss)),
      );
      await gesture.moveBy(const Offset(0, 80));
      await tester.pump();
      // Let the release velocity decay under dismissVelocity so the drag
      // returns instead of dismissing.
      await tester.pump(const Duration(milliseconds: 300));
      await gesture.up();
    }

    testWidgets('crossing the dismiss distance is felt both ways', (
      tester,
    ) async {
      final haptics = recordHaptics();
      await tester.pumpWidget(
        _wrap(
          DragToDismiss(
            onDismissed: () {},
            child: const SizedBox.expand(child: Text('viewer')),
          ),
        ),
      );
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(DragToDismiss)),
      );
      // Past the touch slop, still under the 160 distance.
      await gesture.moveBy(const Offset(0, 100));
      await tester.pump();
      expect(haptics.played, isEmpty);
      await gesture.moveBy(const Offset(0, 100));
      await tester.pump();
      expect(haptics.roles, [HapticRole.thresholdOn]);
      // Moving further past it stays quiet.
      await gesture.moveBy(const Offset(0, 40));
      await tester.pump();
      expect(haptics.roles, [HapticRole.thresholdOn]);

      // The throttle reads the wall clock; let the light lane re-arm.
      await tester.runAsync(
        () => Future<void>.delayed(AppHaptics.lightInterval),
      );
      await gesture.moveBy(const Offset(0, -120));
      await tester.pump();
      expect(haptics.roles, [HapticRole.thresholdOn, HapticRole.thresholdOff]);
      await tester.pump(const Duration(milliseconds: 300));
      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('the return spring starts at the release velocity', (
      tester,
    ) async {
      var dismissed = false;
      await tester.pumpWidget(
        _wrap(
          DragToDismiss(
            onDismissed: () => dismissed = true,
            child: const SizedBox.expand(child: Text('viewer')),
          ),
        ),
      );

      /// Offset 16 ms into the return from a release at 80.
      Future<double> returnAfterRelease() async {
        await tester.pump();
        expect(dragOffset(tester), 80);
        await tester.pump(const Duration(milliseconds: 16));
        final offset = dragOffset(tester);
        await tester.pumpAndSettle();
        expect(dragOffset(tester), 0);
        return offset;
      }

      // Still release: the velocity decays before the finger lifts.
      await dragDownAndRelease(tester);
      final still = await returnAfterRelease();

      // A steady ~500 px/s downward pull: under the 1000 px/s dismiss
      // velocity and the 160 dismiss distance, so the surface returns —
      // but the spring starts with the finger's downward speed.
      final gesture = await tester.createGesture();
      await gesture.down(tester.getCenter(find.byType(DragToDismiss)));
      for (var i = 1; i <= 8; i++) {
        await gesture.moveBy(
          const Offset(0, 10),
          timeStamp: Duration(milliseconds: 20 * i),
        );
        await tester.pump();
      }
      await gesture.up(timeStamp: const Duration(milliseconds: 170));
      final moving = await returnAfterRelease();

      expect(moving, greaterThan(still + 4));
      expect(dismissed, isFalse);
    });

    testWidgets('reduced motion lands the canceled drag without a flight', (
      tester,
    ) async {
      var dismissed = false;
      await tester.pumpWidget(
        _wrap(
          DragToDismiss(
            onDismissed: () => dismissed = true,
            child: const SizedBox.expand(child: Text('viewer')),
          ),
          reduce: true,
        ),
      );
      await dragDownAndRelease(tester);
      await tester.pump();
      expect(dragOffset(tester), 0);
      expect(dismissed, isFalse);
    });
  });

  testWidgets(
    'Pointer mode skips PressScale 100ms delay and SmoothWheelScroll jumps instantly',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PressScale(child: Text('card content')),
            ),
          ),
        ),
      );
      double currentScale() {
        final transition = find.descendant(
          of: find.byType(PressScale),
          matching: find.byType(ScaleTransition),
        );
        if (transition.evaluate().isEmpty) return 1.0;
        return tester.widget<ScaleTransition>(transition).scale.value;
      }

      expect(currentScale(), 1.0);
      final pressTarget = tester.getCenter(find.byType(PressScale));
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.down(pressTarget));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(currentScale(), lessThan(1.0));
      await tester.sendEventToBinding(mouse.up());
      await tester.pumpAndSettle();
      expect(currentScale(), closeTo(1.0, 0.001));

      final touch = TestPointer(2, PointerDeviceKind.touch);
      await tester.sendEventToBinding(touch.down(pressTarget));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(currentScale(), 1.0);
      await tester.pump(kPressTimeout);
      await tester.pump(const Duration(milliseconds: 50));
      expect(currentScale(), lessThan(1.0));
      await tester.sendEventToBinding(touch.up());
      await tester.pumpAndSettle();

      final wheelController = ScrollController();
      addTearDown(wheelController.dispose);
      await tester.pumpWidget(
        MotionScope(
          reduce: true,
          child: MaterialApp(
            home: Scaffold(
              body: SmoothWheelScroll(
                controller: wheelController,
                builder: (_, c, p) => ListView.builder(
                  controller: c,
                  physics: p,
                  itemCount: 100,
                  itemBuilder: (_, i) =>
                      SizedBox(height: 40, child: Text('$i')),
                ),
              ),
            ),
          ),
        ),
      );
      final wheelPtr = TestPointer(3, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(wheelPtr.hover(const Offset(200, 200)));
      await tester.pump();
      await tester.sendEventToBinding(wheelPtr.scroll(const Offset(0, 160)));
      await tester.pump();
      expect(wheelController.offset, closeTo(160, 0.5));
    },
  );

  testWidgets(
    'FuncSkeleton owns one shimmer root, passes nested roots through, and stays static under reduced motion',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        Widget tree({required bool reduce}) => _wrap(
          reduce: reduce,
          const FuncSkeleton(
            label: 'Outer loading',
            child: FuncSkeleton(
              label: 'Nested loading',
              child: SkeletonBone(width: 80, height: 16),
            ),
          ),
        );

        await tester.pumpWidget(tree(reduce: false));
        expect(tester.binding.hasScheduledFrame, isTrue);
        expect(find.byType(SkeletonBone), findsOneWidget);
        expect(find.byType(ShaderMask), findsNothing);
        expect(find.bySemanticsLabel('Outer loading'), findsOneWidget);
        expect(find.bySemanticsLabel('Nested loading'), findsNothing);

        await tester.pumpWidget(tree(reduce: true));
        await tester.pumpAndSettle();
        expect(tester.binding.hasScheduledFrame, isFalse);
        expect(find.bySemanticsLabel('Outer loading'), findsOneWidget);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets('ThemeCrossFade switches cleanly and disposes snapshot', (
    tester,
  ) async {
    Widget build(Brightness b) => Directionality(
      textDirection: TextDirection.ltr,
      child: ThemeCrossFade(
        themeKey: b,
        duration: MotionTokens.themeChange,
        curve: MotionTokens.themeChangeCurve,
        child: ColoredBox(
          color: b == Brightness.light ? Colors.white : Colors.black,
          child: const SizedBox.square(dimension: 120),
        ),
      ),
    );
    await tester.pumpWidget(build(Brightness.light));
    await tester.pumpWidget(build(Brightness.dark));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(find.byType(ThemeCrossFade), findsOneWidget);
  });

  testWidgets(
    'ParfaitSwitch supports tap, slide, semantics toggled, and keyboard Space',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        var value = false;
        await tester.pumpWidget(
          _wrap(
            StatefulBuilder(
              builder: (context, setState) => Center(
                child: ParfaitSwitch(
                  value: value,
                  onChanged: (next) => setState(() => value = next),
                ),
              ),
            ),
          ),
        );
        expect(
          tester.getSemantics(find.byType(ParfaitSwitch)),
          matchesSemantics(
            hasTapAction: true,
            hasEnabledState: true,
            isEnabled: true,
            hasToggledState: true,
            isToggled: false,
          ),
        );
        await tester.tap(find.byType(ParfaitSwitch));
        await tester.pumpAndSettle();
        expect(value, isTrue);
        expect(
          tester.getSemantics(find.byType(ParfaitSwitch)),
          matchesSemantics(
            hasTapAction: true,
            hasEnabledState: true,
            isEnabled: true,
            hasToggledState: true,
            isToggled: true,
          ),
        );

        await tester.drag(find.byType(ParfaitSwitch), const Offset(-40, 0));
        await tester.pumpAndSettle();
        expect(value, isFalse);

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();
        expect(value, isTrue);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'ParfaitSlider seeks on tap/drag and plays discrete tick haptics',
    (tester) async {
      final haptics = recordHaptics();
      var value = 1.0;
      double? ended;
      await tester.pumpWidget(
        _wrap(
          StatefulBuilder(
            builder: (context, setState) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 240,
                  child: ParfaitSlider(
                    key: const Key('labeled-slider'),
                    value: value,
                    min: 1,
                    max: 5,
                    divisions: 4,
                    label: '${value.round()}',
                    onChanged: (next) => setState(() => value = next),
                    onChangeEnd: (v) => ended = v,
                  ),
                ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: ParfaitSlider(value: 0.5, onChanged: (_) {}),
                ),
              ],
            ),
          ),
        ),
      );
      final rect = tester.getRect(find.byKey(const Key('labeled-slider')));
      final g = await tester.startGesture(
        Offset(rect.left + 16, rect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 50));
      await g.moveBy(Offset(rect.width - 32, 0));
      await tester.pump(const Duration(milliseconds: 50));
      // Bubble stays compact pill-sized and visible across horizontal drag.
      final bubble = find.descendant(
        of: find.byType(CompositedTransformFollower),
        matching: find.byType(ParfaitSurface),
      );
      expect(bubble, findsOneWidget);
      expect(tester.getSize(bubble).width, lessThan(120));
      expect(tester.getSize(bubble).height, lessThan(60));
      await g.up();
      await tester.pumpAndSettle();
      expect(value, 5.0);
      expect(ended, 5.0);
      expect(haptics.roles, contains(HapticRole.tick));
    },
  );

  testWidgets(
    'ParfaitSpinner renders morphing shape for indeterminate >= 18dp',
    (tester) async {
      await tester.pumpWidget(
        _wrap(const Center(child: ParfaitSpinner(size: 24))),
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(
        find.descendant(
          of: find.byType(ParfaitSpinner),
          matching: find.byType(CustomPaint),
        ),
        findsOneWidget,
      );

      await tester.pumpWidget(
        _wrap(const Center(child: ParfaitSpinner(size: 24, value: 0.4))),
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      final spinner = tester.widget<ParfaitSpinner>(
        find.byType(ParfaitSpinner),
      );
      expect(spinner.value, 0.4);
    },
  );

  testWidgets('FuncBottomNavDock lens tracks finger live during 120Hz drag', (
    tester,
  ) async {
    var selected = 0;
    var calls = 0;
    await tester.pumpWidget(
      _wrap(
        Center(
          child: SizedBox(
            width: 350,
            child: FuncBottomNavDock(
              floating: true,
              height: 60,
              count: 5,
              selectedIndex: selected,
              onSelected: (i) {
                selected = i;
                calls++;
              },
              itemBuilder: (i, highlighted, _) => FuncBottomNavItem(
                icon: AppIcons.home,
                selectedIcon: AppIcons.homeFilled,
                label: 'T$i',
                selected: highlighted,
                ambientStyle: const TextStyle(),
                labelFit: LabelFit.none,
                onTap: () {},
              ),
            ),
          ),
        ),
      ),
    );
    final dockRect = tester.getRect(find.byType(FuncBottomNavDock));
    final lensFinder = find.byKey(const ValueKey('nav-sliding-lens'));
    final startX = tester.getCenter(lensFinder).dx;

    final gesture = await tester.startGesture(
      Offset(dockRect.left + 35, dockRect.center.dy),
    );
    await tester.pump(const Duration(milliseconds: 8));
    // Touching down keeps w600 weight instead of snapping down to w500.
    expect(
      tester.widget<Text>(find.text('T0')).style?.fontWeight,
      FontWeight.w600,
    );
    // Stream 20 continuous 8ms (120Hz) pointer moves across the dock.
    for (var i = 0; i < 20; i++) {
      await gesture.moveBy(const Offset(12, 0));
      await tester.pump(const Duration(milliseconds: 8));
    }
    // Lens must already have tracked well past half the dock before pointer up,
    // flipping the scrubbed-over tab's icon to filled and keeping w600 live.
    final midDragX = tester.getCenter(lensFinder).dx;
    expect(midDragX - startX, greaterThan(160));
    expect(
      tester.widget<Icon>(find.byType(Icon).at(3)).icon,
      AppIcons.homeFilled,
    );
    expect(
      tester.widget<Text>(find.text('T3')).style?.fontWeight,
      FontWeight.w600,
    );

    await gesture.up();
    await tester.pumpAndSettle();
    expect(selected, greaterThanOrEqualTo(3));

    // Upward vertical swipe cancels before horizontal drag locks.
    calls = 0;
    final swipeUp = await tester.startGesture(
      Offset(dockRect.left + 105, dockRect.center.dy),
    );
    await tester.pump(const Duration(milliseconds: 8));
    await swipeUp.moveBy(const Offset(0, -24));
    await tester.pump(const Duration(milliseconds: 8));
    await swipeUp.up();
    await tester.pumpAndSettle();
    expect(calls, 0);
  });

  testWidgets(
    'FuncBottomNavDock holds committed slot across delayed selection and null index, and separates ~25deg cancel from ~20deg scrub',
    (tester) async {
      int? selected = 0;
      var calls = 0;
      var scrubbed = false;
      int? pendingTarget;
      StateSetter? setDockState;

      Widget buildDock() => _wrap(
        StatefulBuilder(
          builder: (context, setState) {
            setDockState = setState;
            return Center(
              child: SizedBox(
                width: 350,
                child: FuncBottomNavDock(
                  floating: true,
                  height: 60,
                  count: 5,
                  selectedIndex: selected,
                  onSelected: (_) => calls++,
                  onLensScrub: (v) {
                    if (v != null) scrubbed = true;
                  },
                  onLensScrubEnd: (target) {
                    pendingTarget = target;
                    return target != null;
                  },
                  itemBuilder: (i, highlighted, _) => FuncBottomNavItem(
                    icon: AppIcons.home,
                    selectedIcon: AppIcons.homeFilled,
                    label: 'T$i',
                    selected: highlighted,
                    ambientStyle: const TextStyle(),
                    labelFit: LabelFit.none,
                    onTap: () {},
                  ),
                ),
              ),
            );
          },
        ),
      );

      await tester.pumpWidget(buildDock());
      final dockRect = tester.getRect(find.byType(FuncBottomNavDock));
      final lensFinder = find.byKey(const ValueKey('nav-sliding-lens'));

      // (a) Delayed selectedIndex update after onLensScrubEnd returns true keeps
      // committed tab filled + w600 right after release while old index is passed.
      final scrub = await tester.startGesture(
        Offset(dockRect.left + 35, dockRect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 8));
      for (var i = 0; i < 16; i++) {
        await scrub.moveBy(const Offset(13, 0));
        await tester.pump(const Duration(milliseconds: 8));
      }
      await scrub.up();
      await tester.pump(const Duration(milliseconds: 8));
      final target = pendingTarget!;
      expect(target, greaterThanOrEqualTo(3));
      expect(selected, 0);
      expect(
        tester.widget<Icon>(find.byType(Icon).at(target)).icon,
        AppIcons.homeFilled,
      );
      expect(
        tester.widget<Text>(find.text('T$target')).style?.fontWeight,
        FontWeight.w600,
      );
      expect(lensFinder, findsOneWidget);
      setDockState!(() => selected = target);
      await tester.pumpAndSettle();
      expect(
        tester.widget<Icon>(find.byType(Icon).at(target)).icon,
        AppIcons.homeFilled,
      );

      // (b) selectedIndex == null press+release keeps lens visible without flashing off.
      setDockState!(() => selected = null);
      await tester.pumpAndSettle();
      expect(lensFinder, findsNothing);
      calls = 0;
      final nullTap = await tester.startGesture(
        Offset(dockRect.left + 105, dockRect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 8));
      expect(lensFinder, findsOneWidget);
      await nullTap.up();
      await tester.pump(const Duration(milliseconds: 8));
      expect(lensFinder, findsOneWidget);
      expect(calls, 1);
      await tester.pumpAndSettle();
      expect(lensFinder, findsNothing);

      // (c) ~25deg diagonal upward swipe cancels without scrubbing or selecting.
      setDockState!(() => selected = 1);
      await tester.pumpAndSettle();
      calls = 0;
      scrubbed = false;
      final diagCancel = await tester.startGesture(
        Offset(dockRect.left + 105, dockRect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 8));
      for (var i = 0; i < 6; i++) {
        await diagCancel.moveBy(const Offset(2, -4.5));
        await tester.pump(const Duration(milliseconds: 8));
      }
      await diagCancel.up();
      await tester.pumpAndSettle();
      expect(calls, 0);
      expect(scrubbed, isFalse);

      // (d) ~20deg diagonal horizontal drag still engages scrubbing cleanly.
      scrubbed = false;
      final diagScrub = await tester.startGesture(
        Offset(dockRect.left + 35, dockRect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 8));
      for (var i = 0; i < 6; i++) {
        await diagScrub.moveBy(const Offset(6, -2.2));
        await tester.pump(const Duration(milliseconds: 8));
      }
      expect(scrubbed, isTrue);
      await diagScrub.up();
      await tester.pumpAndSettle();
    },
  );

  group('ScrollHideTracker', () {
    FixedScrollMetrics metrics(double pixels, {double max = 1000}) =>
        FixedScrollMetrics(
          minScrollExtent: 0,
          maxScrollExtent: max,
          pixels: pixels,
          viewportDimension: 600,
          axisDirection: AxisDirection.down,
          devicePixelRatio: 1,
        );

    testWidgets(
      'bouncing top pull-down, near-top settle, short range, and zero-delta synthesis',
      (tester) async {
        await tester.pumpWidget(
          const Row(
            textDirection: TextDirection.ltr,
            children: [
              SizedBox(key: Key('a')),
              SizedBox(key: Key('b')),
            ],
          ),
        );
        final ctxA = tester.element(find.byKey(const Key('a')));
        final ctxB = tester.element(find.byKey(const Key('b')));
        final vis = AnimationController(vsync: const TestVSync(), value: 0);
        addTearDown(vis.dispose);
        final tracker = ScrollHideTracker();
        const travel = 94.0;
        final drag = DragUpdateDetails(globalPosition: Offset.zero);
        bool? user(ScrollDirection dir, double px, {double max = 1000}) =>
            tracker.update(
              UserScrollNotification(
                metrics: metrics(px, max: max),
                context: ctxA,
                direction: dir,
              ),
              vis,
              travel: travel,
            );
        bool? step(
          double px,
          double delta, {
          DragUpdateDetails? d,
          BuildContext? c,
        }) => tracker.update(
          ScrollUpdateNotification(
            metrics: metrics(px),
            context: c ?? ctxA,
            scrollDelta: delta,
            dragDetails: d,
          ),
          vis,
          travel: travel,
        );

        // 1. Bouncing top pull-down (pixels < 0, no OverscrollNotification).
        expect(user(ScrollDirection.forward, 0), isFalse);
        expect(step(-12, -12, d: drag), isFalse);

        // 2. Near-top upward drag (< travel/2) settling at top stays shown.
        vis.value = 0;
        user(ScrollDirection.idle, 30);
        user(ScrollDirection.forward, 30);
        step(0, -30);
        expect(vis.value, lessThan(0.5));
        expect(user(ScrollDirection.idle, 0), isFalse);

        // 3. Short list (0 < max < travel/2) reveals on upward scroll.
        vis.value = 0;
        expect(user(ScrollDirection.forward, 25, max: 30), isFalse);

        // 4. Bottom bounce spring-back (dragDetails == null) stays hidden.
        vis.value = 0;
        user(ScrollDirection.idle, 1000);
        user(ScrollDirection.reverse, 1000);
        expect(step(1000, -20), isNull);
        expect(vis.value, 0);

        // 5. Synthetic zero-delta announceTabScroll does not cancel active drag.
        vis.value = 0;
        user(ScrollDirection.idle, 400);
        user(ScrollDirection.forward, 400);
        step(0, 0, c: ctxB);
        step(340, -60, d: drag);
        expect(vis.value, closeTo(60 / travel, 1e-6));

        // 6. Live dragDetails still reveals even after context switch/reset
        // without a fresh UserScrollNotification, and ScrollEnd settles mid-way.
        tracker.reset();
        vis.value = 0;
        step(360, -40, d: drag, c: ctxB);
        expect(vis.value, closeTo(40 / travel, 1e-6));
        expect(
          tracker.update(
            ScrollEndNotification(metrics: metrics(360), context: ctxB),
            vis,
            travel: travel,
          ),
          isTrue,
        );
      },
    );
  });
}

/// [pieces] pieces of work ahead, one per still frame.
class _StillPieces extends StatefulWidget {
  const _StillPieces({required this.pieces, required this.onPiece});

  final int pieces;
  final VoidCallback onPiece;

  @override
  State<_StillPieces> createState() => _StillPiecesState();
}

class _StillPiecesState extends State<_StillPieces> with StillWork {
  var _left = 0;

  @override
  bool get stillWorkWaitsForImages => false;

  @override
  void initState() {
    super.initState();
    _left = widget.pieces;
    scheduleStillWork();
  }

  @override
  bool runStillWork() {
    if (_left == 0) return false;
    _left--;
    widget.onPiece();
    return true;
  }

  @override
  Widget build(BuildContext context) => const SizedBox();
}
