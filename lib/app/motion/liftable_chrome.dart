import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

Rect? _screenRect(BuildContext context) {
  if (!context.mounted) return null;
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return null;
  return MatrixUtils.transformRect(
    box.getTransformTo(null),
    Offset.zero & box.size,
  );
}

/// Holds off a bar's shadow while its page's bars are lifted over a Hero flight.
class LiftableShadow extends StatefulWidget {
  const LiftableShadow({
    super.key,
    required this.shadows,
    this.visible = true,
    this.child,
  });

  final List<BoxShadow> shadows;
  final bool visible;
  final Widget? child;

  static const _floatUnit = 1 << 16;
  static const _countMask = _floatUnit - 1;

  static final _byRoute = Expando<Set<_LiftableShadowState>>();
  static final _lifted = ValueNotifier<Map<Route<dynamic>, int>>(const {});

  static List<({Rect rect, List<BoxShadow> shadows})> castOn(
    Route<dynamic> route,
  ) => [
    for (final state in _byRoute[route] ?? const <_LiftableShadowState>{})
      if (state.widget.visible && state.widget.shadows.isNotEmpty)
        if (_screenRect(state.context) case final rect?)
          (rect: rect, shadows: state.widget.shadows),
  ];

  static bool heldOff(Route<dynamic>? route, {bool floating = false}) {
    final packed = route == null ? null : _lifted.value[route];
    if (packed == null) return false;
    return !floating || (packed >> 16) > 0;
  }

  static VoidCallback lift(Route<dynamic> route, {bool floating = false}) {
    final cur = _lifted.value[route] ?? 0;
    final count = (cur & _countMask) + 1;
    final floatCount = (cur >> 16) + (floating ? 1 : 0);
    _lifted.value = {..._lifted.value, route: (floatCount << 16) | count};
    var released = false;
    return () {
      if (released) return;
      released = true;
      final next = {..._lifted.value};
      final cur = next[route] ?? 0;
      final left = (cur & _countMask) - 1;
      if (left > 0) {
        final floatLeft = math.max(0, (cur >> 16) - (floating ? 1 : 0));
        next[route] = (floatLeft << 16) | left;
      } else {
        next.remove(route);
      }
      _lifted.value = next;
    };
  }

  @override
  State<LiftableShadow> createState() => _LiftableShadowState();
}

class _LiftableShadowState extends State<LiftableShadow> {
  Route<dynamic>? _route;

  @visibleForTesting
  bool get debugCasting =>
      widget.visible &&
      !(context.findRenderObject()! as _RenderLiftableShadow)._paintedHeldOff;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (identical(route, _route)) return;
    _unregister();
    _route = route;
    if (route != null) (LiftableShadow._byRoute[route] ??= {}).add(this);
  }

  void _unregister() {
    if (_route case final route?) LiftableShadow._byRoute[route]?.remove(this);
  }

  @override
  void dispose() {
    _unregister();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _LiftableShadowBox(
    shadows: widget.shadows,
    route: _route,
    child: widget.child,
  );
}

/// Paints the shadow unless its page's bars are lifted. A flight lifts
/// them while the overlay builds, so the shadow follows by repainting, not
/// rebuilding.
class _LiftableShadowBox extends SingleChildRenderObjectWidget {
  const _LiftableShadowBox({
    required this.shadows,
    required this.route,
    super.child,
  });

  final List<BoxShadow> shadows;
  final Route<dynamic>? route;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLiftableShadow(shadows, route);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderLiftableShadow renderObject,
  ) {
    renderObject
      ..shadows = shadows
      ..route = route;
  }
}

class _RenderLiftableShadow extends RenderProxyBox {
  _RenderLiftableShadow(this._shadows, this._route);

  List<BoxShadow> _shadows;
  set shadows(List<BoxShadow> value) {
    if (listEquals(value, _shadows)) return;
    _shadows = value;
    markNeedsPaint();
  }

  Route<dynamic>? _route;
  set route(Route<dynamic>? value) {
    if (identical(value, _route)) return;
    _route = value;
    markNeedsPaint();
  }

  /// Whether the last paint held the shadow off.
  bool _paintedHeldOff = false;

  void _onLifted() {
    if (LiftableShadow.heldOff(_route) == _paintedHeldOff) return;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    LiftableShadow._lifted.addListener(_onLifted);
  }

  @override
  void detach() {
    LiftableShadow._lifted.removeListener(_onLifted);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    _paintedHeldOff = LiftableShadow.heldOff(_route);
    if (!_paintedHeldOff) {
      // As BoxDecoration casts it; the child covers the part under itself.
      final rect = offset & size;
      for (final shadow in _shadows) {
        context.canvas.drawRect(
          rect.shift(shadow.offset).inflate(shadow.spreadRadius),
          shadow.toPaint(),
        );
      }
    }
    super.paint(context, offset);
  }
}

/// Marks a bar whose lifted copy stands in during a Hero flight. When
/// [floating] is true, its own [RepaintBoundary] is captured with transparent
/// corners instead of slicing an opaque screen strip.
class LiftableBar extends StatefulWidget {
  const LiftableBar({super.key, this.floating = false, required this.child});

  final bool floating;
  final Widget child;

  static final _byRoute = Expando<Set<_LiftableBarState>>();

  static Iterable<Rect> onRoute(Route<dynamic> route) => [
    for (final state in _byRoute[route] ?? const <_LiftableBarState>{})
      ?_screenRect(state.context),
  ];

  static bool hasFloating(List<Route<dynamic>> routes) => routes.any(
    (r) => (_byRoute[r] ?? const <_LiftableBarState>{}).any(
      (s) => s.widget.floating,
    ),
  );

  static bool _containsBackdropFilter(Layer? root) {
    if (root == null) return false;
    if (root is BackdropFilterLayer) return true;
    if (root is ContainerLayer) {
      for (
        var child = root.firstChild;
        child != null;
        child = child.nextSibling
      ) {
        if (_containsBackdropFilter(child)) return true;
      }
    }
    return false;
  }

  static ({Rect rect, ui.Image image})? captureFloatingIn(
    List<Route<dynamic>> routes,
    Rect band,
    double pixelRatio,
  ) {
    for (final route in routes) {
      for (final state in _byRoute[route] ?? const <_LiftableBarState>{}) {
        if (!state.widget.floating) continue;
        final ro = state._boundaryKey.currentContext?.findRenderObject();
        if (ro is! RenderRepaintBoundary || !ro.attached || !ro.hasSize) {
          continue;
        }
        if (ro.size.width < 1 || ro.size.height < 1) continue;
        // ignore: invalid_use_of_protected_member
        final layer = ro.layer;
        if (layer is! OffsetLayer) continue;
        // Isolated RepaintBoundary capture of an active BackdropFilterLayer
        // has no backdrop behind it and would paint black edges; fall back to
        // the composited screen-band capture in _LiftedBars instead.
        if (_containsBackdropFilter(layer)) continue;
        try {
          final image = layer.toImageSync(
            Offset.zero & ro.size,
            pixelRatio: pixelRatio,
          );
          final rect = Rect.fromLTWH(
            band.left,
            band.bottom - ro.size.height,
            ro.size.width,
            ro.size.height,
          );
          return (rect: rect, image: image);
        } catch (_) {
          continue;
        }
      }
    }
    return null;
  }

  @override
  State<LiftableBar> createState() => _LiftableBarState();
}

class _LiftableBarState extends State<LiftableBar> {
  final _boundaryKey = GlobalKey();
  Route<dynamic>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (identical(route, _route)) return;
    _unregister();
    _route = route;
    if (route != null) (LiftableBar._byRoute[route] ??= {}).add(this);
  }

  void _unregister() {
    if (_route case final route?) LiftableBar._byRoute[route]?.remove(this);
  }

  @override
  void dispose() {
    _unregister();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final child = widget.floating
        ? RepaintBoundary(key: _boundaryKey, child: widget.child)
        : widget.child;
    return _LiftableBarBox(
      route: _route,
      floating: widget.floating,
      child: child,
    );
  }
}

/// Paints the bar unless its page's bars are lifted; follows a lift by
/// repainting, as [_RenderLiftableShadow] does.
class _LiftableBarBox extends SingleChildRenderObjectWidget {
  const _LiftableBarBox({
    required this.route,
    required this.floating,
    super.child,
  });

  final Route<dynamic>? route;
  final bool floating;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLiftableBar(route, floating: floating);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderLiftableBar renderObject,
  ) {
    renderObject
      ..route = route
      ..floating = floating;
  }
}

class _RenderLiftableBar extends RenderProxyBox {
  _RenderLiftableBar(this._route, {required bool floating})
    : _floating = floating;

  Route<dynamic>? _route;
  set route(Route<dynamic>? value) {
    if (identical(value, _route)) return;
    _route = value;
    markNeedsPaint();
  }

  bool _floating;
  set floating(bool value) {
    if (value == _floating) return;
    _floating = value;
    markNeedsPaint();
  }

  /// Whether the last paint left the bar out, for tests.
  @visibleForTesting
  bool get debugLiftedOut => _paintedLifted;
  bool _paintedLifted = false;

  void _onLifted() {
    if (LiftableShadow.heldOff(_route, floating: _floating) == _paintedLifted) {
      return;
    }
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    LiftableShadow._lifted.addListener(_onLifted);
  }

  @override
  void detach() {
    LiftableShadow._lifted.removeListener(_onLifted);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    _paintedLifted = LiftableShadow.heldOff(_route, floating: _floating);
    if (!_paintedLifted) super.paint(context, offset);
  }
}
