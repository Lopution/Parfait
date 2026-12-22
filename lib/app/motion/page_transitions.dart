import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../core/platform/app_root_pipeline_owner.dart';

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
/// content in a [RoutePopSnapshot] through [transition], so the transform
/// (the slide) moves the captured texture when the route leaves the stage. Pages stay
/// live while they animate: tickers are never paused by the transition
/// itself (the Overlay still stops a fully covered route's tickers).
class FuncTransitionGuard extends StatelessWidget {
  const FuncTransitionGuard({
    super.key,
    required this.animation,
    required this.secondaryAnimation,
    required this.transition,
    required this.child,
  });

  final Animation<double> animation;
  final Animation<double> secondaryAnimation;

  /// The route's visual transition, applied around the snapshot.
  final Widget Function(Widget child) transition;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return transition(
      RoutePopSnapshot(
        animation: animation,
        secondaryAnimation: secondaryAnimation,
        child: child,
      ),
    );
  }
}

/// Keeps the exiting route's subtree frozen into a capped-DPR raster texture
/// while popping so Impeller moves a single textured quad instead of
/// re-rasterizing the departing widget tree every frame:
///
/// - entering (own [animation] forward): always live — icons, bookmark
///   state and image fades keep updating during the push;
/// - exiting (own [animation] reverse): one capped-DPR texture captured one
///   frame after pop starts (after Hero placeholder swap lands);
/// - covered ([secondaryAnimation] forward) and revealed ([secondaryAnimation]
///   reverse): live inside its [RepaintBoundary], so a push or pop pays at
///   most one cheap snapshot instead of two full-screen captures.
///
/// The live subtree stays mounted throughout.
class RoutePopSnapshot extends StatefulWidget {
  const RoutePopSnapshot({
    super.key,
    required this.animation,
    required this.secondaryAnimation,
    required this.child,
  });

  /// This route's own transition — animates while it enters or pops.
  final Animation<double> animation;

  /// The animation of the route stacked above — animates while that route
  /// covers or reveals this page.
  final Animation<double> secondaryAnimation;
  final Widget child;

  @override
  State<RoutePopSnapshot> createState() => _RoutePopSnapshotState();
}

class _RoutePopSnapshotState extends State<RoutePopSnapshot> {
  final _controller = SnapshotController();

  VoidCallback? _releaseSemantics;
  bool _captureScheduled = false;
  int _captureToken = 0;

  bool get _animating =>
      widget.animation.isAnimating || widget.secondaryAnimation.isAnimating;

  bool get _popping =>
      widget.animation.isAnimating &&
      widget.animation.status == AnimationStatus.reverse;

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
    _controller.dispose();
    super.dispose();
  }

  void _sync([AnimationStatus? _]) {
    _holdSemantics(_animating);
    if (!_popping) {
      _captureScheduled = false;
      _captureToken++;
      _controller.allowSnapshotting = false;
      return;
    }
    if (_controller.allowSnapshotting || _captureScheduled) return;
    // Defer snapshotting by one frame for the exiting route so HeroController's
    // post-frame placeholder swap lands first (no double image).
    _captureScheduled = true;
    final token = ++_captureToken;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (token != _captureToken) return;
      _captureScheduled = false;
      if (mounted && _popping) {
        _controller
          ..clear()
          ..allowSnapshotting = true;
      }
    });
  }

  void _holdSemantics(bool active) {
    if (active) {
      _releaseSemantics ??= AppRootPipelineOwner.holdSemantics();
      return;
    }
    _releaseSemantics?.call();
    _releaseSemantics = null;
  }

  @override
  Widget build(BuildContext context) => CappedSnapshotWidget(
    controller: _controller,
    child: RepaintBoundary(child: widget.child),
  );
}

/// Captures its child via `toImageSync` capped at `1.5x` DPR without altering
/// descendant [MediaQuery] DPR (~7x fewer pixels on 4x screens).
class CappedSnapshotWidget extends SingleChildRenderObjectWidget {
  const CappedSnapshotWidget({
    super.key,
    required this.controller,
    required super.child,
  });

  final SnapshotController controller;

  static double _capDpr(BuildContext context) =>
      math.min(MediaQuery.devicePixelRatioOf(context), 1.5);

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCappedSnapshot(controller, _capDpr(context));

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderCappedSnapshot).update(
        controller,
        _capDpr(context),
      );
}

class _RenderCappedSnapshot extends RenderProxyBox {
  _RenderCappedSnapshot(this._controller, this._dpr);

  SnapshotController _controller;
  double _dpr;
  ui.Image? _raster;
  Size _rasterSize = Size.zero;
  bool _disabled = false;

  void update(SnapshotController controller, double dpr) {
    final swapped = !identical(_controller, controller);
    if (swapped) {
      if (attached) _controller.removeListener(_onChange);
      _controller = controller;
      if (attached) _controller.addListener(_onChange);
    }
    if (swapped || _dpr != dpr) {
      _dpr = dpr;
      _onChange();
    }
  }

  void _clear() {
    _raster?.dispose();
    _raster = null;
    _rasterSize = Size.zero;
  }

  void _onChange() {
    _disabled = false;
    _clear();
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _controller.addListener(_onChange);
  }

  @override
  void detach() {
    _disabled = false;
    _controller.removeListener(_onChange);
    _clear();
    super.detach();
  }

  @override
  void dispose() {
    _controller.removeListener(_onChange);
    _clear();
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (size.isEmpty || !_controller.allowSnapshotting || _disabled) {
      _clear();
      if (!size.isEmpty) super.paint(context, offset);
      return;
    }
    final expectedSize = size * _dpr;
    if (_raster != null && _rasterSize != expectedSize) _clear();
    var image = _raster;
    if (image == null) {
      final layer = OffsetLayer();
      try {
        final ctx = PaintingContext(layer, Offset.zero & size);
        super.paint(ctx, Offset.zero);
        // Matches Flutter's RenderSnapshotWidget before calling toImageSync.
        // ignore: invalid_use_of_protected_member
        ctx.stopRecordingIfNeeded();
        image = _raster = layer.supportsRasterization()
            ? layer.toImageSync(Offset.zero & size, pixelRatio: _dpr)
            : null;
        _rasterSize = image == null ? Size.zero : size * _dpr;
      } finally {
        layer.dispose();
      }
      if (image == null) {
        _disabled = true;
        return super.paint(context, offset);
      }
    }
    context.canvas.drawImageRect(
      image,
      Offset.zero & _rasterSize,
      offset & size,
      Paint()..filterQuality = FilterQuality.low,
    );
  }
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
    final primaryOffset = Tween(
      begin: Offset(rtl ? -1 : 1, 0),
      end: Offset.zero,
    );
    final secondaryOffset = Tween(
      begin: Offset.zero,
      end: Offset(rtl ? _parallaxFraction : -_parallaxFraction, 0),
    );
    Widget inner = child;
    final canvasProgress = aboveCanvasProgress;
    if (canvasProgress != null && !reduceMotion) {
      inner = ValueListenableBuilder<double>(
        valueListenable: canvasProgress,
        child: inner,
        builder: (context, progress, body) {
          final p = progress.clamp(0.0, 1.0);
          final active = p > 0.001 && p < 0.999;
          final scale = active
              ? _canvasBgRestScale +
                    _canvasBgScaleDelta *
                        Curves.easeOut.transform(
                          (p / _canvasBgScaleSettleProgress).clamp(0.0, 1.0),
                        )
              : 1.0;
          final dimAlpha = active ? _maxDimOpacity * (1.0 - p) : 0.0;
          // Keep widget hierarchy invariant across all progress values so
          // ModalRoute's GlobalKey subtree, RoutePopSnapshot, and
          // _IosEdgeBackDetector are never reparented mid-drag.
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
    }
    // Secondary parallax + 15% dim scrim while covered by a pushed route.
    // Keep FractionalTranslation + Stack structure invariant so frame 1 of
    // push and the final frame of pop never reparent the underlying route.
    return SlideTransition(
      position: primaryRouteAnimation.drive(primaryOffset),
      child: AnimatedBuilder(
        animation: secondaryRouteAnimation,
        child: inner,
        builder: (context, body) {
          final t = secondaryRouteAnimation.value.clamp(0.0, 1.0);
          final active = t > 0.001;
          return FractionalTranslation(
            translation: active ? secondaryOffset.transform(t) : Offset.zero,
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
