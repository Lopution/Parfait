import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import '../../core/platform/app_root_pipeline_owner.dart';
import '../ui/glass/liquid_glass_layers.dart' show LiquidGlassCaptureBoundary;

/// A route transition's curve that turns around where it is: over a whole
/// opening it is [curve] and over a whole leave [reverseCurve], but a leave
/// that cuts an opening short (or the other way round) runs the rest of
/// the way from the value it had reached, on the other direction's curve,
/// over what the route has left to run. `CurvedAnimation` keeps the curve
/// it started with, so a push cut short by back played the push curve
/// backwards: the slide, steep at its start, crept back and then left the
/// screen at full speed.
///
/// It follows [route]'s direction and maps only that animation's values;
/// it lives as long as [route].
class TurnCurve extends Curve {
  TurnCurve(this.route, {required this.curve, Curve? reverseCurve})
    : reverseCurve = reverseCurve ?? curve.flipped,
      _run = _Run(route.status) {
    route.addStatusListener(_onStatus);
  }

  /// [route] run through a new [TurnCurve].
  static Animation<double> drive(
    Animation<double> route, {
    required Curve curve,
    Curve? reverseCurve,
  }) => route.drive(
    CurveTween(
      curve: TurnCurve(route, curve: curve, reverseCurve: reverseCurve),
    ),
  );

  final Animation<double> route;
  final Curve curve;
  final Curve reverseCurve;

  /// Curves are immutable; the run this one is on changes with [route].
  final _Run _run;

  void _onStatus(AnimationStatus status) {
    final previous = _run.status;
    if (status.isAnimating && previous.isAnimating && status != previous) {
      final t = route.value;
      _run.turn(status, t, _valueOn(previous, t));
    } else {
      _run.start(status);
    }
  }

  double _valueOn(AnimationStatus direction, double t) {
    final _Run(:fromT, :fromValue) = _run;
    return switch (direction) {
      AnimationStatus.forward when fromT < 1 =>
        fromValue +
            (1 - fromValue) *
                curve.transform(((t - fromT) / (1 - fromT)).clamp(0.0, 1.0)),
      AnimationStatus.reverse when fromT > 0 =>
        fromValue * reverseCurve.transform((t / fromT).clamp(0.0, 1.0)),
      _ => t,
    };
  }

  @override
  double transformInternal(double t) => _valueOn(_run.status, t);
}

/// The way a [TurnCurve]'s route runs, and the route value and curve value
/// the run began at: an end, unless it turned another run around.
class _Run {
  _Run(this.status) {
    start(status);
  }

  AnimationStatus status;
  double fromT = 0;
  double fromValue = 0;

  void start(AnimationStatus status) {
    this.status = status;
    if (status.isAnimating) {
      fromT = fromValue = status == AnimationStatus.forward ? 0 : 1;
    }
  }

  void turn(AnimationStatus status, double t, double value) {
    this.status = status;
    fromT = t;
    fromValue = value;
  }
}

/// Transition-window guard shared by every route transition: wraps the route
/// content in a [RoutePopSnapshot] through [transition], keeping the leaving
/// subtree composited inside a `RepaintBoundary` without synchronous readbacks. Pages stay
/// live while they animate: tickers are never paused by the transition
/// itself (the Overlay still stops a fully covered route's tickers).
class FuncTransitionGuard extends StatelessWidget {
  const FuncTransitionGuard({
    super.key,
    required this.animation,
    required this.secondaryAnimation,
    required this.transition,
    this.isolateGlassCapture = false,
    required this.child,
  });

  final Animation<double> animation;
  final Animation<double> secondaryAnimation;

  /// The route's visual transition, applied around the snapshot.
  final Widget Function(Widget child) transition;

  /// Scopes glass backdrop capture to this opaque route's local layer so
  /// route slides reuse cached glass atlases across all transition frames.
  final bool isolateGlassCapture;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return transition(
      RoutePopSnapshot(
        animation: animation,
        secondaryAnimation: secondaryAnimation,
        isolateGlassCapture: isolateGlassCapture,
        child: child,
      ),
    );
  }
}

/// Holds platform semantics flushes during route transitions and isolates the
/// route subtree inside a [RepaintBoundary] so the slide transform translates
/// the existing composited layer without synchronous `toImageSync` stalls on
/// Impeller (`DoMakeRasterSnapshot` blocked the UI thread for >150 ms).
class RoutePopSnapshot extends StatefulWidget {
  const RoutePopSnapshot({
    super.key,
    required this.animation,
    required this.secondaryAnimation,
    this.isolateGlassCapture = false,
    required this.child,
  });

  /// This route's own transition — animates while it enters or pops.
  final Animation<double> animation;

  /// The animation of the route stacked above — animates while that route
  /// covers or reveals this page.
  final Animation<double> secondaryAnimation;
  final bool isolateGlassCapture;
  final Widget child;

  @override
  State<RoutePopSnapshot> createState() => _RoutePopSnapshotState();
}

class _RoutePopSnapshotState extends State<RoutePopSnapshot> {
  VoidCallback? _releaseSemantics;

  bool get _animating =>
      widget.animation.isAnimating || widget.secondaryAnimation.isAnimating;

  @override
  void initState() {
    super.initState();
    widget.animation.addStatusListener(_sync);
    widget.secondaryAnimation.addStatusListener(_sync);
    _sync();
  }

  void _rebind(Animation<double> prev, Animation<double> next) {
    if (identical(prev, next)) return;
    prev.removeStatusListener(_sync);
    next.addStatusListener(_sync);
  }

  @override
  void didUpdateWidget(RoutePopSnapshot oldWidget) {
    super.didUpdateWidget(oldWidget);
    _rebind(oldWidget.animation, widget.animation);
    _rebind(oldWidget.secondaryAnimation, widget.secondaryAnimation);
    _sync();
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_sync);
    widget.secondaryAnimation.removeStatusListener(_sync);
    _holdSemantics(false);
    super.dispose();
  }

  void _sync([AnimationStatus? _]) => _holdSemantics(_animating);

  void _holdSemantics(bool active) {
    if (active) {
      _releaseSemantics ??= AppRootPipelineOwner.holdSemantics();
      return;
    }
    _releaseSemantics?.call();
    _releaseSemantics = null;
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: LiquidGlassCaptureBoundary(
      enabled: widget.isolateGlassCapture,
      child: widget.child,
    ),
  );
}

/// Snaps a fractional axis offset to integer physical pixels via floor so
/// Impeller keeps sliding CJK glyphs in one subpixel bucket without opening a
/// 1px seam between adjacent positive/negative half-pixel pages.
double snapFractionalAxis(double fraction, double axisPx) =>
    fraction == 0.0 || axisPx <= 0 || !axisPx.isFinite
    ? fraction
    : (fraction * axisPx).floorToDouble() / axisPx;

/// Wraps an [Animation<Offset>] without allocating listeners, snapping active
/// axes to integer physical pixels (`widthPx` / `heightPx`).
class PixelSnappedOffsetAnimation extends Animation<Offset>
    with AnimationWithParentMixin<Offset> {
  PixelSnappedOffsetAnimation(
    this.parent, {
    this.widthPx = 0,
    this.heightPx = 0,
  });

  @override
  final Animation<Offset> parent;
  final double widthPx, heightPx;

  @override
  Offset get value => switch (parent.value) {
    Offset.zero => Offset.zero,
    final raw => Offset(
      snapFractionalAxis(raw.dx, widthPx),
      snapFractionalAxis(raw.dy, heightPx),
    ),
  };
}

/// Mobile route push/pop transition shared by both Android and iOS (`0`
/// `cupertino_ui` / `material_ui` dependencies):
///
/// * Entering/exiting route slides across `[+1.0W, 0]` on the caller's
///   decelerating route curve (switching to linear 1:1 tracking while an
///   interactive drag runs).
/// * Covered route underneath translates `-0.30W` with a pure `ColoredBox`
///   `15%` dim veil (zero `BackdropFilter` / `saveLayer`).
/// * When a shared-element detail/viewer route above is dragged to dismiss
///   ([aboveCanvasProgress]), the revealed background scales smoothly up by
///   `8.6%` (`0.914 -> 1.0`) while lifting its `15%` dim scrim.
class ParfaitMobileRouteTransition extends StatelessWidget {
  const ParfaitMobileRouteTransition({
    super.key,
    required this.primaryRouteAnimation,
    required this.secondaryRouteAnimation,
    this.aboveCanvasProgress,
    this.reduceMotion = false,
    required this.child,
  });

  final Animation<double> primaryRouteAnimation;
  final Animation<double> secondaryRouteAnimation;
  final ValueListenable<double>? aboveCanvasProgress;
  final bool reduceMotion;
  final Widget child;

  static const double _parallaxFraction = 0.30;
  static const double _maxDimOpacity = 0.15;
  static const double _canvasBgRestScale = 0.914;
  static const double _canvasBgScaleDelta = 0.086;
  static const double _canvasBgScaleSettleProgress = 0.35;

  static Widget _dimScrim(double alpha) => Positioned.fill(
    child: IgnorePointer(
      child: ColoredBox(color: Color.fromRGBO(0, 0, 0, alpha)),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.maybeOf(context) == TextDirection.rtl;
    final widthPx =
        MediaQuery.sizeOf(context).width *
        MediaQuery.devicePixelRatioOf(context);
    final primaryOffset = Tween(
      begin: Offset(rtl ? -1 : 1, 0),
      end: Offset.zero,
    );
    final secondaryOffset = Tween(
      begin: Offset.zero,
      end: Offset(rtl ? _parallaxFraction : -_parallaxFraction, 0),
    );
    // Keep the canvas-drag Transform.scale + Stack wrapper mounted
    // unconditionally (driven by kAlwaysDismissedAnimation when idle or under
    // reduced motion) so pushing/popping a shared-element route above never
    // flips the widget hierarchy and reparents ModalRoute's GlobalKey subtree.
    final activeCanvasProgress = !reduceMotion ? aboveCanvasProgress : null;
    final Widget inner = AnimatedBuilder(
      animation: activeCanvasProgress ?? kAlwaysDismissedAnimation,
      child: child,
      builder: (context, body) {
        final p = (activeCanvasProgress?.value ?? 0.0).clamp(0.0, 1.0);
        final active = p > 0.001 && p < 0.999;
        final scale = active
            ? _canvasBgRestScale +
                  _canvasBgScaleDelta *
                      Curves.easeOut.transform(
                        (p / _canvasBgScaleSettleProgress).clamp(0.0, 1.0),
                      )
            : 1.0;
        final dimAlpha = active ? _maxDimOpacity * (1.0 - p) : 0.0;
        return Transform.scale(
          scale: (1.0 - scale).abs() > 0.0005 ? scale : 1.0,
          alignment: Alignment.center,
          child: Stack(
            fit: StackFit.passthrough,
            children: [body!, if (dimAlpha > 0.002) _dimScrim(dimAlpha)],
          ),
        );
      },
    );
    // Secondary parallax + 15% dim scrim while covered by a pushed route.
    // Keep FractionalTranslation + Stack structure invariant so frame 1 of
    // push and the final frame of pop never reparent the underlying route.
    return SlideTransition(
      position: PixelSnappedOffsetAnimation(
        primaryRouteAnimation.drive(primaryOffset),
        widthPx: widthPx,
      ),
      child: AnimatedBuilder(
        animation: secondaryRouteAnimation,
        child: inner,
        builder: (context, body) {
          final t = secondaryRouteAnimation.value.clamp(0.0, 1.0);
          final active = t > 0.001;
          final raw = active ? secondaryOffset.transform(t) : Offset.zero;
          return FractionalTranslation(
            translation: active
                ? Offset(snapFractionalAxis(raw.dx, widthPx), 0)
                : Offset.zero,
            transformHitTests: false,
            child: Stack(
              fit: StackFit.passthrough,
              children: [body!, if (active) _dimScrim(_maxDimOpacity * t)],
            ),
          );
        },
      ),
    );
  }
}
