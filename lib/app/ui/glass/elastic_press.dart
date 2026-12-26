import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../motion/motion_tokens.dart';

const double _pressGrowth = 1 / 8;
const double _maxPressGrowth = 16;
const double _liftSnap = 0.975;
const double _hoverSwell = 0.4;
const double _pullLimit = 7 / 32;
const double _pullStretch = 0.5;

double _rubberBand(double overshoot, double limit) {
  if (limit <= 0) {
    return 0;
  }
  final pull = 1 - 1 / (overshoot.abs() * 0.55 / limit + 1);
  return limit * pull * overshoot.sign;
}

/// Grows under a press and stretches after a dragging finger, springing back
/// on release, as iOS 27's glass controls and tab bar do.
///
/// The transform is paint-only (`TransformLayer`): layout, hit testing, and
/// anchored overlays see the child at rest. Under reduced motion or disabled
/// press feedback, the surface stays calm without scaling.
class ElasticPress extends StatefulWidget {
  const ElasticPress({
    super.key,
    this.enabled = true,
    this.pullPastEdges = false,
    this.maxGrowth = _maxPressGrowth,
    this.maxPull,
    this.panelOf,
    required this.child,
  });

  final bool enabled;
  final bool pullPastEdges;
  final double maxGrowth;
  final double? maxPull;

  /// Where the pressed panel lies in this box when the box is larger.
  final Rect Function(RenderBox box)? panelOf;

  final Widget child;

  static ElasticPressHandle? maybeOf(BuildContext context) =>
      context.findAncestorStateOfType<_ElasticPressState>();

  /// Uniform scale increment for a panel whose longest side is [side],
  /// capped at `0.25` (25%) and `maxGrowth / side`.
  static double growthOf(double side, {double maxGrowth = _maxPressGrowth}) {
    if (side <= 0) {
      return 0;
    }
    return math.min(_pressGrowth * 2, maxGrowth / side);
  }

  /// Where [box] paints under enclosing [ElasticPress]es, in its coordinates.
  static Rect paintBoundsOf(RenderBox box) {
    final bounds = Offset.zero & box.size;
    var painted = Matrix4.identity();
    RenderObject from = box;
    for (var node = box.parent; node != null; node = node.parent) {
      if (node is _RenderPressTransform && node.hasSize) {
        painted = node._transform.multiplied(
          from.getTransformTo(node).multiplied(painted),
        );
        from = node;
      }
    }
    final rest = Matrix4.tryInvert(box.getTransformTo(from));
    if (identical(from, box) || rest == null) {
      return bounds;
    }
    return MatrixUtils.transformRect(rest.multiplied(painted), bounds);
  }

  /// Registers [onMove] on enclosing [ElasticPress] transforms until the
  /// returned disposer is invoked.
  static VoidCallback followPresses(RenderObject box, VoidCallback onMove) {
    final presses = [
      for (var node = box.parent; node != null; node = node.parent)
        if (node is _RenderPressTransform) node,
    ];
    for (final press in presses) {
      press._followers.add(onMove);
    }
    return () {
      for (final press in presses) {
        press._followers.remove(onMove);
      }
    };
  }

  /// Current press lift (excluding hover) of the nearest enclosing press.
  static double liftOf(RenderBox box) {
    for (var node = box.parent; node != null; node = node.parent) {
      if (node is _RenderPressTransform) {
        return node._press;
      }
    }
    return 0;
  }

  @override
  State<ElasticPress> createState() => _ElasticPressState();
}

/// Drives an [ElasticPress] programmatically at global coordinates.
abstract interface class ElasticPressHandle {
  void press(Offset position);

  void drag(Offset position);

  void release();

  void hover(bool entered);
}

class _ElasticPressState extends State<ElasticPress>
    with TickerProviderStateMixin
    implements ElasticPressHandle {
  late final _ElasticSpring _lift = _ElasticSpring(this, 0);
  late final _ElasticSpring _hover = _ElasticSpring(this, 0);
  late final _ElasticSpring _pullX = _ElasticSpring(this, 0);
  late final _ElasticSpring _pullY = _ElasticSpring(this, 0);
  late final Listenable _motion = Listenable.merge([
    _lift,
    _hover,
    _pullX,
    _pullY,
  ]);
  int? _pointer;
  var _hovers = 0;
  Offset _origin = Offset.zero;
  bool _releasing = false;
  bool _motionEnabled = true;

  bool get _active =>
      widget.enabled && _motionEnabled && MotionScope.pressFeedbackOf(context);

  @override
  void initState() {
    super.initState();
    _lift.addListener(_settle);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motionEnabled = MotionTokens.enabled(context);
    if (!_active) {
      _resetImmediate();
    }
  }

  @override
  void didUpdateWidget(ElasticPress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) {
      _resetImmediate();
    }
  }

  void _resetImmediate() {
    _pointer = null;
    _releasing = false;
    _lift.jumpTo(0);
    _hover.jumpTo(0);
    _pullX.jumpTo(0);
    _pullY.jumpTo(0);
  }

  @override
  void dispose() {
    _lift.removeListener(_settle);
    _lift.dispose();
    _hover.dispose();
    _pullX.dispose();
    _pullY.dispose();
    super.dispose();
  }

  void _swell(Offset origin) {
    final spring = MotionTokens.spring(context, MotionSpring.dockPress);
    if (spring == null || !MotionScope.pressFeedbackOf(context)) {
      _resetImmediate();
      return;
    }
    _origin = origin;
    _releasing = false;
    _lift.springTo(1, spring);
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (!widget.enabled ||
        _pointer != null ||
        event.buttons & kPrimaryButton == 0) {
      return;
    }
    _pointer = event.pointer;
    _swell(event.localPosition);
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (!mounted || event.pointer != _pointer) {
      return;
    }
    _pullToward(event.localPosition);
  }

  void _pullToward(Offset position) {
    final spring = MotionTokens.spring(context, MotionSpring.dockTrack);
    if (spring == null || !MotionScope.pressFeedbackOf(context)) {
      return;
    }
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) {
      return;
    }
    final panel =
        widget.panelOf?.call(renderObject) ?? Offset.zero & renderObject.size;
    final limit = widget.maxPull ?? panel.shortestSide * _pullLimit;
    final pull = widget.pullPastEdges
        ? position -
              Offset(
                position.dx.clamp(panel.left, panel.right),
                position.dy.clamp(panel.top, panel.bottom),
              )
        : position - _origin;
    _pullX.springTo(_rubberBand(pull.dx, limit), spring);
    _pullY.springTo(_rubberBand(pull.dy, limit), spring);
  }

  void _handlePointerEnd(PointerEvent event) {
    if (!mounted || event.pointer != _pointer) {
      return;
    }
    _release();
  }

  void _release() {
    _pointer = null;
    final spring = MotionTokens.spring(context, MotionSpring.dockPress);
    if (spring == null) {
      _resetImmediate();
      return;
    }
    _pullX.springTo(0, spring);
    _pullY.springTo(0, spring);
    _releasing = true;
    _settle();
  }

  void _settle() {
    if (!_releasing || _lift.value < _liftSnap) {
      return;
    }
    _releasing = false;
    final spring = MotionTokens.spring(context, MotionSpring.dockPress);
    if (spring == null) {
      _lift.jumpTo(0);
    } else {
      _lift.springTo(0, spring);
    }
  }

  Offset _localOf(Offset position) {
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) {
      return Offset.zero;
    }
    return renderObject.globalToLocal(position);
  }

  @override
  void press(Offset position) {
    if (!widget.enabled || !mounted) {
      return;
    }
    _swell(_localOf(position));
  }

  @override
  void drag(Offset position) {
    if (!mounted) {
      return;
    }
    _pullToward(_localOf(position));
  }

  @override
  void release() {
    if (!mounted) {
      return;
    }
    _release();
  }

  @override
  void hover(bool entered) {
    if (!mounted) {
      return;
    }
    _hovers = math.max(0, _hovers + (entered ? 1 : -1));
    final spring = MotionTokens.spring(context, MotionSpring.dockTravel);
    if (spring == null || !MotionScope.pressFeedbackOf(context)) {
      _hover.jumpTo(0);
      return;
    }
    _hover.springTo(widget.enabled && _hovers > 0 ? _hoverSwell : 0, spring);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _motion,
      builder: (_, child) => _PressTransform(
        lift: _lift.value + (1 - _lift.value) * _hover.value,
        press: _lift.value,
        pull: Offset(_pullX.value, _pullY.value),
        maxGrowth: widget.maxGrowth,
        panelOf: widget.panelOf,
        child: child,
      ),
      child: Listener(
        onPointerDown: _handlePointerDown,
        onPointerMove: _handlePointerMove,
        onPointerUp: _handlePointerEnd,
        onPointerCancel: _handlePointerEnd,
        child: widget.child,
      ),
    );
  }
}

/// Lifts the enclosing [ElasticPress] partway while a pointer hovers over
/// [child], matching iPadOS pointer lift.
class ElasticHover extends StatefulWidget {
  const ElasticHover({super.key, required this.child});

  final Widget child;

  @override
  State<ElasticHover> createState() => _ElasticHoverState();
}

class _ElasticHoverState extends State<ElasticHover> {
  ElasticPressHandle? _entered;

  void _handleEnter(PointerEnterEvent event) {
    if (_entered != null) {
      return;
    }
    _entered = ElasticPress.maybeOf(context)?..hover(true);
  }

  void _handleExit(PointerExitEvent event) => _leave();

  void _leave() {
    _entered?.hover(false);
    _entered = null;
  }

  @override
  void dispose() {
    _leave();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      opaque: false,
      onEnter: _handleEnter,
      onExit: _handleExit,
      child: widget.child,
    );
  }
}

class _PressTransform extends SingleChildRenderObjectWidget {
  const _PressTransform({
    required this.lift,
    double? press,
    required this.pull,
    this.maxGrowth = _maxPressGrowth,
    this.panelOf,
    super.child,
  }) : press = press ?? lift;

  final double lift;
  final double press;
  final Offset pull;
  final double maxGrowth;
  final Rect Function(RenderBox box)? panelOf;

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderPressTransform(lift: lift, press: press, pull: pull)
      ..maxGrowth = maxGrowth
      ..panelOf = panelOf;
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPressTransform renderObject,
  ) {
    renderObject
      ..lift = lift
      ..press = press
      ..pull = pull
      ..maxGrowth = maxGrowth
      ..panelOf = panelOf;
  }
}

class _RenderPressTransform extends RenderProxyBox {
  _RenderPressTransform({
    required double lift,
    required double press,
    required Offset pull,
  }) : _lift = lift,
       _press = press,
       _pull = pull;

  double _lift;
  double _press;
  Offset _pull;
  double maxGrowth = _maxPressGrowth;
  Rect Function(RenderBox box)? panelOf;
  final _followers = <VoidCallback>[];

  set lift(double value) {
    if (value == _lift) {
      return;
    }
    _lift = value;
    _moved();
  }

  set press(double value) {
    if (value == _press) {
      return;
    }
    _press = value;
    _moved();
  }

  set pull(Offset value) {
    if (value == _pull) {
      return;
    }
    _pull = value;
    _moved();
  }

  void _moved() {
    markNeedsPaint();
    for (final follower in _followers) {
      follower();
    }
  }

  Matrix4 get _transform {
    final panel = panelOf?.call(this) ?? Offset.zero & size;
    final swell =
        1 +
        _lift * ElasticPress.growthOf(panel.longestSide, maxGrowth: maxGrowth);
    final width = panel.width > 0 ? panel.width : 1.0;
    final height = panel.height > 0 ? panel.height : 1.0;
    final scaleX = swell * (1 + _pull.dx.abs() / width * _pullStretch);
    final scaleY = swell * (1 + _pull.dy.abs() / height * _pullStretch);
    final center = panel.center;
    return Matrix4.diagonal3Values(scaleX, scaleY, 1)..setTranslationRaw(
      center.dx * (1 - scaleX) + _pull.dx,
      center.dy * (1 - scaleY) + _pull.dy,
      0,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null || size.isEmpty || (_lift == 0 && _pull == Offset.zero)) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    layer = context.pushTransform(
      needsCompositing,
      offset,
      _transform,
      super.paint,
      oldLayer: layer is TransformLayer ? layer as TransformLayer? : null,
    );
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final bounds = Offset.zero & size;
    if (bounds.contains(position) || (_lift == 0 && _pull == Offset.zero)) {
      return super.hitTest(result, position: position);
    }
    if (!MatrixUtils.transformRect(_transform, bounds).contains(position)) {
      return false;
    }
    return super.hitTest(
      result,
      position: Offset(
        clampDouble(position.dx, 0, size.width - precisionErrorTolerance),
        clampDouble(position.dy, 0, size.height - precisionErrorTolerance),
      ),
    );
  }
}

/// Ticker-driven continuous retargeting spring preserving velocity on move.
class _ElasticSpring extends ChangeNotifier implements ValueListenable<double> {
  _ElasticSpring(TickerProvider vsync, this._value) {
    _ticker = vsync.createTicker(_tick);
  }

  static const double _rest = 1e-3;

  late final Ticker _ticker;
  double _value;
  double _target = 0;
  SpringSimulation? _simulation;
  double _now = 0;
  double _start = 0;

  @override
  double get value => _value;

  double get _velocity => _simulation?.dx(_now - _start) ?? 0;

  void springTo(double target, SpringDescription spring) {
    _simulation = SpringSimulation(
      spring,
      _value,
      target,
      _velocity,
      snapToEnd: true,
      tolerance: Tolerance(
        distance: _rest,
        velocity: _rest * math.sqrt(spring.stiffness / spring.mass),
      ),
    );
    _target = target;
    if (_ticker.isActive) {
      _start = _now;
      return;
    }
    _now = _start = 0;
    _ticker.start();
  }

  void jumpTo(double value) {
    _simulation = null;
    if (_ticker.isActive) {
      _ticker.stop();
    }
    if (_value == value) {
      return;
    }
    _value = value;
    notifyListeners();
  }

  void _tick(Duration elapsed) {
    _now = elapsed.inMicroseconds / Duration.microsecondsPerSecond;
    final simulation = _simulation;
    if (simulation == null) {
      _ticker.stop();
      return;
    }
    final time = _now - _start;
    if (simulation.isDone(time)) {
      _value = _target;
      _simulation = null;
      _ticker.stop();
    } else {
      _value = simulation.x(time);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }
}
