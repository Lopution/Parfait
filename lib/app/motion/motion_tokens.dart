import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

import '../../core/settings/app_settings.dart';

/// Single source for every UI animation duration and curve. Data-level
/// durations (debounce, frame scheduling, download throttling) do not belong
/// here. Read every duration through [resolve] so the animation speed and
/// the reduced-motion gate apply.
abstract final class MotionTokens {
  /// The mobile page push/pop transition: a critically-damped `0.30s` spring
  /// with high initial launch velocity (`v0 = 9.0`), both ways.
  static const pageTransition = Duration(milliseconds: 300);

  /// Critically-damped `0.30s` spring curve with `v0 = 9.0` initial launch
  /// velocity for mobile route push/pop transitions.
  static final routeSpringCurve = SpringCurve(
    SpringDescription.withDampingRatio(mass: 1, stiffness: 400, ratio: 1.0),
    initialVelocity: 9.0,
  );

  /// Lightweight desktop page transition (fade + subtle horizontal slide).
  static const desktopPageTransition = Duration(milliseconds: 150);

  /// The viewer's slide away when a drag dismisses it.
  static const pageCurve = Curves.easeInOutCubic;

  /// The shared-element transition (a card into its detail, a detail
  /// image into the viewer), both ways: M3's long1. The Hero flies on
  /// [spatialCurve], turning with the route (`illustHeroCurve`).
  static const sharedElement = Duration(milliseconds: 450);

  /// A shared-element page with a background (the detail): opening, the
  /// background covers the page below first and the content fades in on
  /// it, so the image lands on a shown page; leaving, the content goes
  /// first and the background after, so the page below is whole when the
  /// image lands on its card. All read the route value, which runs 1 → 0
  /// when leaving.
  static const sharedElementBackdropIn = Interval(
    0,
    0.3,
    curve: Curves.easeOut,
  );
  static const sharedElementBackdropOut = Interval(
    0.2,
    0.65,
    curve: Curves.easeIn,
  );
  static const sharedElementContentIn = Interval(
    0.3,
    0.8,
    curve: Curves.easeInOut,
  );
  static const sharedElementContentOut = Interval(
    0.65,
    1,
    curve: Curves.easeInOut,
  );

  /// A shared-element page without a background (the viewer's dark stage)
  /// fades whole over the first part of either direction: opening, so the
  /// image lands on a shown page; leaving, so the page goes with the image
  /// rather than after it.
  static const sharedElementFadeIn = Interval(0, 0.6, curve: Curves.easeInOut);
  static const sharedElementFadeOut = Interval(0.4, 1, curve: Curves.easeInOut);

  /// A small element's state fade: a page counter, a progress ring, a
  /// prompt's exit. M3 short3; effects run shorter than movement.
  static const stateFade = Duration(milliseconds: 150);
  static const stateFadeCurve = Curves.easeOut;

  /// A surface moving in place: a tab settling, a page turn, a zoom, a
  /// scroll to an anchor. M3 medium2. The curve starts a little earlier
  /// than `Curves.fastOutSlowIn` and lands the same way (user choice).
  static const spatial = Duration(milliseconds: 300);
  static const spatialCurve = Cubic(0.3, 0, 0.2, 1);

  /// The detail band's ambient light rising out of a landed image (11-05):
  /// M3 medium2 on the standard decelerate easing, out of the image and
  /// settling.
  static const ambientRise = Duration(milliseconds: 300);
  static const ambientRiseCurve = Cubic(0, 0, 0, 1);

  /// A scroll back to the top takes [spatial] for a short way and grows
  /// with the distance to this at a screen; see [scrollToTop].
  static const scrollToTopLong = Duration(milliseconds: 500);

  /// The scroll back to the top of a list at [pixels] in a viewport
  /// [viewport] tall, on [spatialCurve]. Farther than a screen the list
  /// first jumps to a screen from the top ([start]): the way a long list
  /// scrolls home in a moment without a blur of every row in between.
  static ({double start, Duration duration}) scrollToTop(
    double pixels,
    double viewport,
  ) {
    final start = math.min(pixels, viewport);
    final share = viewport > 0 ? start / viewport : 1.0;
    return (
      start: start,
      duration: spatial + (scrollToTopLong - spatial) * share,
    );
  }

  /// The light/dark and palette cross-fade over the whole screen. M3
  /// medium2: a large area of colour changes, longer than a state fade.
  static const themeChange = Duration(milliseconds: 300);
  static const themeChangeCurve = Curves.easeInOut;

  /// A bottom sheet's exit: Material's 200 ms, shorter than its entrance.
  static const sheetExit = Duration(milliseconds: 200);

  /// Prompt entrance — Compose M3 `SnackbarHost`: a 150ms linear fade with
  /// a 0.8→1 fast-out-slow-in scale. The exit reverses both over [fast]
  /// rather than Compose's 75ms fade, which read as no animation on device.
  static const promptEnter = Duration(milliseconds: 150);
  static const promptEnterScale = 0.8;
  static const promptScaleCurve = Curves.fastOutSlowIn;

  /// Card press feedback: rest scale while pressed (the motion is the
  /// [MotionSpring.spatialFast] spring).
  static const pressScale = 0.97;

  /// Pill press feedback (tags, chips): tighter than a card's, they are
  /// small targets.
  static const pillPressScale = 0.96;

  /// Alert/confirm dialog presentation.
  static const dialog = Duration(milliseconds: 220);

  /// Home branch switch: the pages slide side by side toward the chosen
  /// destination. The emphasized curve starts gently, so the frame that
  /// builds a first-visited branch hardly moves.
  static const branchSwitch = Duration(milliseconds: 300);
  static const branchSwitchCurve = Curves.easeInOutCubicEmphasized;

  /// Chrome showing and hiding: bars hidden on scroll (the shell's bottom
  /// bar, the detail action bar), the immersive top bar, the viewer's and
  /// the novel reader's bars, a filter summary, and the short pull down
  /// to the refresh trigger, which moves about as far. Shaft's capsule: a 200 ms slide plus fade both ways on
  /// Android's default AccelerateDecelerate interpolator.
  static const chrome = Duration(milliseconds: 200);
  static const chromeCurve = Curves.easeInOutSine;

  /// SmoothWheelScroll's per-wheel animated scroll duration.
  static const wheelScroll = Duration(milliseconds: 240);

  /// First-load skeleton shimmer: one shared sweep per skeleton tree.
  static const shimmer = Duration(milliseconds: 1400);

  /// Image load transition: the placeholder dissolves, linearly, off the
  /// image already painted beneath it — Glide's default crossfade (300 ms,
  /// placeholder kept opaque under the incoming image) as Shaft uses it.
  /// Over an opaque image the two layer orders composite identically.
  static const imageFade = Duration(milliseconds: 300);
  static const imageFadeCurve = Curves.linear;

  /// Pull-to-refresh: the indicator shrinks away once the refresh
  /// completes; the list retracts right after.
  static const refreshIndicatorExit = Duration(milliseconds: 200);

  /// Pull-to-refresh: continuous rotation period of [SakuraRefreshIndicator]
  /// while a refresh is in flight.
  static const refreshSpin = Duration(milliseconds: 900);

  /// Continuous morph-and-rotate cycle of the indeterminate [AppSpinner].
  static const morphLoaderPeriod = Duration(milliseconds: 2800);

  /// The particle burst around a heart that was just added.
  static const bookmarkBurst = Duration(milliseconds: 450);

  /// A setting opened from the settings search: how long its row stays
  /// marked before the mark fades. A dwell, not an animation — it holds
  /// under reduced motion too, so the row is still found.
  static const settingHighlightHold = Duration(milliseconds: 1200);

  /// The fade that clears that mark.
  static const settingHighlightFade = Duration(milliseconds: 600);

  /// Whether motion should play. Three sources, one gate: the platform's
  /// `disableAnimations` (a11y) OR the platform's `reduceMotion`
  /// (iOS "Reduce Motion" does NOT raise `disableAnimations` — reading only
  /// MediaQuery misses it) OR the in-app reduce-motion setting. Any one
  /// collapses decorative motion; none drops the state it communicates.
  static bool enabled(BuildContext context) =>
      _enabled(context, reduce: MotionScope.maybeOf(context) ?? false);

  static bool _enabled(BuildContext context, {required bool reduce}) {
    // The aspect getter: depending on the whole MediaQuery rebuilt every
    // card and image whenever any field changed (insets, the platform's
    // accessibleNavigation flag).
    final disabled = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final platformReduce =
        View.maybeOf(
          context,
        )?.platformDispatcher.accessibilityFeatures.reduceMotion ??
        false;
    return !disabled && !reduce && !platformReduce;
  }

  /// Every UI animation length goes through here: [base] scaled by the
  /// animation speed, or zero when the reduced-motion gate is closed.
  /// Reduced motion must remove the flight, never the state it
  /// communicates.
  static Duration resolve(BuildContext context, Duration base) => resolveWith(
    context,
    base,
    reduce: MotionScope.maybeOf(context) ?? false,
    speed: MotionScope.speedOf(context),
  );

  /// [resolve] for the few callers above [MotionScope] (the MaterialApp
  /// theme animation), which pass the settings in.
  static Duration resolveWith(
    BuildContext context,
    Duration base, {
    required bool reduce,
    required AnimationSpeed speed,
  }) => _enabled(context, reduce: reduce) ? base * speed.factor : Duration.zero;

  /// [token] as a physical spring at the current animation speed, or null
  /// when the reduced-motion gate is closed (callers jump to the end
  /// value). Stretching time by f is the same spring with stiffness / f²
  /// at an unchanged damping ratio.
  static SpringDescription? spring(BuildContext context, MotionSpring token) {
    if (!enabled(context)) return null;
    return _springAt(token, MotionScope.speedOf(context));
  }

  static SpringDescription _springAt(MotionSpring token, AnimationSpeed speed) {
    final f = speed.factor;
    return SpringDescription.withDampingRatio(
      mass: 1,
      stiffness: token.stiffness / (f * f),
      ratio: token.dampingRatio,
    );
  }

  /// [token] as a duration plus curve, for APIs that only take those
  /// (bottom sheets, AnimatedSize). The duration is the spring's settle
  /// time at the current speed; zero when the gate is closed.
  static (Duration, Curve) springCurve(
    BuildContext context,
    MotionSpring token,
  ) {
    if (!enabled(context)) return (Duration.zero, Curves.linear);
    final speed = MotionScope.speedOf(context);
    final curve = _springCurves[(token, speed)] ??= SpringCurve(
      _springAt(token, speed),
    );
    return (curve.settleDuration, curve);
  }

  /// One curve per token and speed: building a [SpringCurve] searches its
  /// settle time step by step, and per-card widgets ask in every build.
  static final _springCurves = <(MotionSpring, AnimationSpeed), SpringCurve>{};
}

/// Material 3 spring tokens as (damping ratio, stiffness), mass 1, from
/// androidx `StandardMotionTokens` / `ExpressiveMotionTokens`. Spatial
/// springs move position, scale and size; effects springs fade opacity
/// and colour. Only tokens with a caller are listed. Read them through
/// [MotionTokens.spring] or [MotionTokens.springCurve].
enum MotionSpring {
  /// Settles in ~225 ms: press, expand/collapse, removal collapse.
  spatialFast(0.9, 1400),

  /// Settles in ~320 ms: bottom sheet.
  spatialDefault(0.9, 700),

  /// Settles in ~150 ms: state fades, selection check marks, the bottom
  /// bar's selected tint.
  effectsFast(1.0, 3800),

  /// Underdamped (~9% overshoot, ~390 ms): the bookmark heart pop.
  expressiveSpatialFast(0.6, 800),

  /// Elastic dock press & overdrag bounce (whole-dock swell and settle).
  dockPress(0.6, 360),

  /// Critically-damped mobile route push/pop spring (`v0 = 9.0` via
  /// [MotionTokens.routeSpringCurve]).
  routePush(1.0, 400),

  /// Soft underdamped jelly wobble coupled to sliding-lens velocity & braking.
  dockJelly(0.42, 140);

  const MotionSpring(this.dampingRatio, this.stiffness);

  final double dampingRatio;
  final double stiffness;
}

/// A 0 → 1 spring normalised onto [0, 1] time: t = 1 is the settle time,
/// the earliest moment the spring is within 0.001 of 1 and nearly still.
/// `transform(1)` is exactly 1 (the [Curve] contract), so an animation ending
/// on this curve never stops a pixel short.
class SpringCurve extends Curve {
  SpringCurve(SpringDescription description, {double initialVelocity = 0})
    : _simulation = SpringSimulation(
        description,
        0,
        1,
        initialVelocity,
        // Velocity tolerance in units of the natural frequency: a spring
        // stretched in time by f then settles exactly f times later.
        tolerance: Tolerance(
          distance: _distanceTolerance,
          velocity:
              _distanceTolerance *
              math.sqrt(description.stiffness / description.mass),
        ),
      ) {
    _settleSeconds = _findSettle(_simulation);
  }

  static const _distanceTolerance = 0.001;

  /// Search step and ceiling for the settle time.
  static const _step = 0.001;
  static const _maxSeconds = 10.0;

  final SpringSimulation _simulation;
  late final double _settleSeconds;

  Duration get settleDuration =>
      Duration(microseconds: (_settleSeconds * 1e6).round());

  static double _findSettle(SpringSimulation simulation) {
    for (var t = _step; t < _maxSeconds; t += _step) {
      if (simulation.isDone(t)) return t;
    }
    return _maxSeconds;
  }

  @override
  double transformInternal(double t) => _simulation.x(t * _settleSeconds);
}

/// Follows the ambient [TickerMode] without depending on it.
///
/// Route transitions and branch switches flip [TickerMode] for a whole
/// page. Each `TickerMode.valuesOf` dependent then rebuilds in that frame,
/// and on a feed that means every card and image at once: the layout
/// spikes at transition start and end. A state that only needs to react to
/// the flip mixes this in, reads [tickersEnabled] and overrides
/// [didChangeTickerMode], rebuilding only if its output actually changes.
mixin TickerModeWatch<T extends StatefulWidget> on State<T> {
  ValueListenable<TickerModeData>? _tickerMode;

  bool get tickersEnabled =>
      (_tickerMode ?? TickerMode.getValuesNotifier(context)).value.enabled;

  /// Called when the ambient mode flips, possibly mid-build of an
  /// ancestor; a `setState` here is allowed.
  @protected
  void didChangeTickerMode(bool enabled) {}

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _watchTickerMode();
  }

  @override
  void activate() {
    super.activate();
    // Reparented under a different TickerMode.
    _watchTickerMode();
  }

  @override
  void dispose() {
    _tickerMode?.removeListener(_onTickerMode);
    _tickerMode = null;
    super.dispose();
  }

  void _watchTickerMode() {
    final notifier = TickerMode.getValuesNotifier(context);
    if (identical(notifier, _tickerMode)) return;
    _tickerMode?.removeListener(_onTickerMode);
    _tickerMode = notifier..addListener(_onTickerMode);
    _onTickerMode();
  }

  /// The mode last reported; forceFrames changes are not reported.
  bool? _reportedEnabled;

  void _onTickerMode() {
    final enabled = _tickerMode!.value.enabled;
    final previous = _reportedEnabled;
    _reportedEnabled = enabled;
    if (previous != null && previous != enabled) didChangeTickerMode(enabled);
  }
}

/// Gives a repeated part of a page (a feed card, a card row, a detail
/// section) its own [TickerMode] notifier, following the ambient mode.
///
/// Every ticker, implicit animation and [TickerModeWatch] on a route
/// otherwise listens to the route's one notifier, and each one removed at
/// unmount searches and shifts that whole list: closing a detail page
/// spent 3–5 ms of its last frame there, and each card leaving a fling
/// paid its share. A nested [TickerMode] follows its ancestor through an
/// inherited dependency, so the listeners below it stay in a short list.
class TickerPartition extends TickerMode {
  const TickerPartition({super.key, required super.child})
    : super(enabled: true);
}

/// Programmatic page turn (keyboard, tap zones): slides over the resolved
/// [MotionTokens.spatial], or jumps when the motion gate is closed — a scroll
/// animation asserts a non-zero duration.
void turnPage(BuildContext context, PageController controller, int page) {
  final duration = MotionTokens.resolve(context, MotionTokens.spatial);
  if (duration > Duration.zero) {
    controller.animateToPage(
      page,
      duration: duration,
      curve: MotionTokens.spatialCurve,
    );
  } else {
    controller.jumpToPage(page);
  }
}

/// Publishes the in-app motion settings (reduce motion, animation speed,
/// press feedback) to the widget subtree. Mounted once at the app root (MaterialApp.builder);
/// tests can wrap any subtree directly. The platform half of the gate stays
/// on `MediaQuery.disableAnimations`.
class MotionScope extends InheritedWidget {
  const MotionScope({
    super.key,
    required this.reduce,
    this.speed = AnimationSpeed.normal,
    this.pressFeedback = true,
    required super.child,
  });

  final bool reduce;

  /// Multiplier applied by [MotionTokens.resolve].
  final AnimationSpeed speed;

  /// Whether cards scale down while pressed (`PressScale`).
  final bool pressFeedback;

  static bool? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MotionScope>()?.reduce;

  /// The scoped animation speed; outside a scope (a bare MaterialApp in
  /// tests) the normal tier applies.
  static AnimationSpeed speedOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MotionScope>()?.speed ??
      AnimationSpeed.normal;

  /// The scoped press-feedback switch; on outside a scope.
  static bool pressFeedbackOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<MotionScope>()
          ?.pressFeedback ??
      true;

  @override
  bool updateShouldNotify(MotionScope oldWidget) =>
      reduce != oldWidget.reduce ||
      speed != oldWidget.speed ||
      pressFeedback != oldWidget.pressFeedback;
}
