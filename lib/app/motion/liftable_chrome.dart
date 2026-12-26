import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../navigation/route_animation.dart';
import '../ui/glass/liquid_glass_layers.dart'
    show LiquidGlassFadeLayer, LiquidGlassPaneLayer;
import '../ui/tokens/parfait_shape.dart';

export 'hero_chrome.dart' show HeroChrome;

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

mixin _RouteRegisteredState<W extends StatefulWidget, S extends State<W>>
    on State<W> {
  Route<dynamic>? _route;

  Expando<Set<S>> get routeRegistry;

  bool get bypassRouteRegistration => false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = bypassRouteRegistration
        ? null
        : RouteAnimationScope.routeOf(context);
    if (identical(route, _route)) return;
    _unregister();
    _route = route;
    if (route != null) (routeRegistry[route] ??= {}).add(this as S);
  }

  void _unregister() {
    if (_route case final route?) routeRegistry[route]?.remove(this);
  }

  @override
  void dispose() {
    _unregister();
    super.dispose();
  }
}

mixin _LiftedRenderMixin on RenderProxyBox {
  Route<dynamic>? _route;
  set route(Route<dynamic>? value) {
    if (identical(value, _route)) return;
    _route = value;
    markNeedsPaint();
  }

  bool get floatingLift => false;
  bool _paintedHeldOff = false;

  void _onLifted() {
    if (LiftableShadow.heldOff(_route, floating: floatingLift) ==
        _paintedHeldOff) {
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
}

class _LiftableShadowState extends State<LiftableShadow>
    with _RouteRegisteredState<LiftableShadow, _LiftableShadowState> {
  @override
  Expando<Set<_LiftableShadowState>> get routeRegistry =>
      LiftableShadow._byRoute;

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

class _RenderLiftableShadow extends RenderProxyBox with _LiftedRenderMixin {
  _RenderLiftableShadow(this._shadows, Route<dynamic>? route) {
    _route = route;
  }

  List<BoxShadow> _shadows;
  set shadows(List<BoxShadow> value) {
    if (listEquals(value, _shadows)) return;
    _shadows = value;
    markNeedsPaint();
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
/// [floating] is true, its own [RepaintBoundary] (or live [floatingBuilder]
/// copy when GPU liquid glass is active, or its exact capsule bounds clipped to
/// [floatingBorderRadius] as fallback) stands in so artwork glides cleanly
/// behind the rounded capsule instead of being sliced by an opaque strip.
class LiftableBar extends StatefulWidget {
  const LiftableBar({
    super.key,
    this.floating = false,
    this.floatingBorderRadius,
    this.floatingShadows = const <BoxShadow>[],
    this.floatingBuilder,
    required this.child,
  });

  final bool floating;
  final BorderRadius? floatingBorderRadius;
  final List<BoxShadow> floatingShadows;

  /// Optional lightweight inert builder mounted live inside `_HeroShuttleFrame`
  /// when glass is active so floating glass bars refract live artwork and
  /// backdrop throughout both Push and Pop with zero `toImageSync` snapshot.
  final WidgetBuilder? floatingBuilder;
  final Widget child;

  /// Prevents descendant [LiftableBar] widgets (such as a lifted floating copy
  /// mounted inside a Hero overlay) from registering with route lift state or
  /// hiding themselves while the flight runs.
  static Widget bypass({required Widget child}) =>
      _LiftableBarBypassScope(child: child);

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
    if (root is BackdropFilterLayer || root is LiquidGlassPaneLayer) {
      return true;
    }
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

  static EdgeInsets _shadowOutset(List<BoxShadow> shadows) {
    var left = 0.0;
    var top = 0.0;
    var right = 0.0;
    var bottom = 0.0;
    for (final shadow in shadows) {
      final reach = math.max(
        0.0,
        shadow.blurRadius * 2.0 + shadow.spreadRadius,
      );
      left = math.max(left, math.max(0.0, reach - shadow.offset.dx));
      top = math.max(top, math.max(0.0, reach - shadow.offset.dy));
      right = math.max(right, math.max(0.0, reach + shadow.offset.dx));
      bottom = math.max(bottom, math.max(0.0, reach + shadow.offset.dy));
    }
    return EdgeInsets.fromLTRB(left, top, right, bottom);
  }

  static bool _isHiddenBar(RenderObject ro) {
    for (RenderObject? node = ro.parent; node != null; node = node.parent) {
      if (node is RenderOffstage && node.offstage) return true;
      if (node is RenderOpacity && node.opacity == 0.0) return true;
      if (node is RenderAnimatedOpacity && node.opacity.value == 0.0) {
        return true;
      }
    }
    return false;
  }

  static Iterable<
    ({_LiftableBarState state, RenderRepaintBoundary ro, Rect rect})
  >
  _floatingBarsOf(List<Route<dynamic>> routes) sync* {
    for (final route in routes) {
      for (final state in _byRoute[route] ?? const <_LiftableBarState>{}) {
        if (!state.widget.floating) continue;
        final ro = state._boundaryKey.currentContext?.findRenderObject();
        if (ro is! RenderRepaintBoundary ||
            !ro.attached ||
            !ro.hasSize ||
            ro.size.width < 1 ||
            ro.size.height < 1 ||
            _isHiddenBar(ro)) {
          continue;
        }
        final rect = MatrixUtils.transformRect(
          ro.getTransformTo(null),
          Offset.zero & ro.size,
        );
        yield (state: state, ro: ro, rect: rect);
      }
    }
  }

  /// Screen-space bounds and live [floatingBuilder] of the active visible
  /// floating bar on [routes], used to mount a live-glass copy above the Hero
  /// shuttle. Returns null when the bar is hidden or scrolled off [screenSize].
  static ({Rect rect, WidgetBuilder builder})? describeFloatingLiveIn(
    List<Route<dynamic>> routes, {
    required Size screenSize,
  }) {
    final screen = Offset.zero & screenSize;
    for (final bar in _floatingBarsOf(routes)) {
      final builder = bar.state.widget.floatingBuilder;
      if (builder == null) continue;
      final visible = bar.rect.intersect(screen);
      if (visible.width < 1 || visible.height < 1) continue;
      return (rect: bar.rect, builder: builder);
    }
    return null;
  }

  /// Screen-space geometry and decoration metadata of the active floating bar
  /// on [routes], used when active `BackdropFilterLayer` glass must be sampled
  /// from the already-composited screen layer and clipped to the capsule shape.
  static ({Rect rect, BorderRadius? borderRadius, List<BoxShadow> shadows})?
  describeFloatingIn(List<Route<dynamic>> routes) {
    for (final bar in _floatingBarsOf(routes)) {
      return (
        rect: bar.rect,
        borderRadius: bar.state.widget.floatingBorderRadius,
        shadows: bar.state.widget.floatingShadows,
      );
    }
    return null;
  }

  /// Captures the active floating bar on [routes] either from its own isolated
  /// [RepaintBoundary] (with shadow outset) or, when GPU glass
  /// (`BackdropFilterLayer`) is active, from the already-composited screen
  /// layer clipped to its superellipse capsule bounds.
  static ({
    Rect rect,
    ui.Image image,
    List<BoxShadow> shadows,
    BorderRadius? clipBorderRadius,
    double slideDistance,
  })?
  captureFloatingLifted({
    required List<Route<dynamic>> routes,
    required Rect band,
    required Size screenSize,
    required double dpr,
    required ui.Image Function(Rect screenRect) captureScreenRect,
  }) {
    final isolated = captureFloatingIn(
      routes,
      band,
      dpr,
      screenSize: screenSize,
    );
    if (isolated != null) {
      return (
        rect: isolated.rect,
        image: isolated.image,
        shadows: const <BoxShadow>[],
        clipBorderRadius: null,
        slideDistance: math.max(
          isolated.rect.height,
          band.bottom - isolated.rect.top,
        ),
      );
    }
    final capsule = describeFloatingIn(routes);
    if (capsule == null) return null;
    final visible = capsule.rect.intersect(Offset.zero & screenSize);
    if (visible.width < 1 || visible.height < 1) return null;
    final baseRadius = capsule.borderRadius ?? ParfaitShape.pill;
    final effectiveRadius = visible.bottom < capsule.rect.bottom - 0.5
        ? BorderRadius.only(
            topLeft: baseRadius.topLeft,
            topRight: baseRadius.topRight,
          )
        : baseRadius;
    return (
      rect: visible,
      image: captureScreenRect(visible),
      shadows: capsule.shadows,
      clipBorderRadius: effectiveRadius,
      slideDistance: math.max(visible.height, band.bottom - visible.top),
    );
  }

  /// Paints a screen-sampled floating glass capsule clipped to [clipRadius]
  /// with its normal ambient [shadows] scaled by [alpha].
  static void paintClippedFloating(
    Canvas canvas, {
    required ui.Image image,
    required Rect local,
    required BorderRadius clipRadius,
    required List<BoxShadow> shadows,
    required double alpha,
  }) {
    final rrect = clipRadius.toRRect(local);
    for (final shadow in shadows) {
      final faded = shadow.copyWith(
        color: shadow.color.withValues(alpha: shadow.color.a * alpha),
      );
      canvas.drawRRect(
        rrect.shift(faded.offset).inflate(faded.spreadRadius),
        faded.toPaint(),
      );
    }
    final src = Rect.fromLTWH(
      0,
      0,
      image.width.toDouble(),
      image.height.toDouble(),
    );
    final paint = Paint()
      ..filterQuality = FilterQuality.low
      ..color = Color.fromRGBO(0, 0, 0, alpha);
    canvas
      ..save()
      ..clipRSuperellipse(clipRadius.toRSuperellipse(local))
      ..drawImageRect(image, src, local, paint)
      ..restore();
  }

  static ({Rect rect, ui.Image image})? captureFloatingIn(
    List<Route<dynamic>> routes,
    Rect band,
    double pixelRatio, {
    Size? screenSize,
  }) {
    final screen = screenSize == null ? null : Offset.zero & screenSize;
    for (final (:state, :ro, :rect) in _floatingBarsOf(routes)) {
      if (screen != null) {
        final visible = rect.intersect(screen);
        if (visible.width < 1 || visible.height < 1) continue;
      }
      // Read the already-composited layer directly without triggering repaint.
      // ignore: invalid_use_of_protected_member
      final layer = ro.layer;
      if (layer is! OffsetLayer || _containsBackdropFilter(layer)) continue;
      try {
        final pad = _shadowOutset(state.widget.floatingShadows);
        final localBounds = Rect.fromLTRB(
          -pad.left,
          -pad.top,
          ro.size.width + pad.right,
          ro.size.height + pad.bottom,
        );
        return (
          rect: Rect.fromLTRB(
            rect.left - pad.left,
            rect.top - pad.top,
            rect.right + pad.right,
            rect.bottom + pad.bottom,
          ),
          image: layer.toImageSync(localBounds, pixelRatio: pixelRatio),
        );
      } catch (_) {}
    }
    return null;
  }

  @override
  State<LiftableBar> createState() => _LiftableBarState();
}

class _LiftableBarState extends State<LiftableBar>
    with _RouteRegisteredState<LiftableBar, _LiftableBarState> {
  final _boundaryKey = GlobalKey();

  @override
  Expando<Set<_LiftableBarState>> get routeRegistry => LiftableBar._byRoute;

  @override
  bool get bypassRouteRegistration =>
      _LiftableBarBypassScope.isActiveOf(context);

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

class _RenderLiftableBar extends RenderProxyBox with _LiftedRenderMixin {
  _RenderLiftableBar(Route<dynamic>? route, {required bool floating})
    : _floating = floating {
    _route = route;
  }

  bool _floating;
  set floating(bool value) {
    if (value == _floating) return;
    _floating = value;
    markNeedsPaint();
  }

  @override
  bool get floatingLift => _floating;

  @override
  void paint(PaintingContext context, Offset offset) {
    _paintedHeldOff = LiftableShadow.heldOff(_route, floating: _floating);
    if (!_paintedHeldOff) super.paint(context, offset);
  }
}

class _LiftableBarBypassScope extends InheritedWidget {
  const _LiftableBarBypassScope({required super.child});

  static bool isActiveOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_LiftableBarBypassScope>() !=
      null;

  @override
  bool updateShouldNotify(_LiftableBarBypassScope oldWidget) => false;
}

/// Live floating-bar overlay widget mounted inside `_HeroShuttleFrame` above
/// the flying Hero artwork so floating glass bars refract live backdrop and
/// artwork throughout both Push and Pop with zero bitmap snapshot.
class LiftedFloatingGlass extends SingleChildRenderObjectWidget {
  const LiftedFloatingGlass({
    super.key,
    required this.rect,
    required this.slideDistance,
    required this.shown,
    required super.child,
  });

  final Rect rect;
  final double slideDistance;
  final double shown;

  @override
  RenderLiftedFloatingGlass createRenderObject(BuildContext context) =>
      RenderLiftedFloatingGlass(
        rect: rect,
        slideDistance: slideDistance,
        shown: shown,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderLiftedFloatingGlass renderObject,
  ) {
    renderObject
      ..rect = rect
      ..slideDistance = slideDistance
      ..shown = shown;
  }
}

class RenderLiftedFloatingGlass extends RenderProxyBox {
  RenderLiftedFloatingGlass({
    required Rect rect,
    required double slideDistance,
    required double shown,
  }) : _rect = rect,
       _slideDistance = slideDistance,
       _shown = shown;

  final _transform = LayerHandle<TransformLayer>();
  final _fade = LayerHandle<LiquidGlassFadeLayer>();

  Rect _rect;
  set rect(Rect value) {
    if (value == _rect) return;
    final sizeChanged = value.size != _rect.size;
    _rect = value;
    if (sizeChanged) {
      markNeedsLayout();
    } else {
      markNeedsPaint();
    }
  }

  double _slideDistance;
  set slideDistance(double value) {
    if (value == _slideDistance) return;
    _slideDistance = value;
    markNeedsPaint();
  }

  double _shown;
  set shown(double value) {
    if (value == _shown) return;
    _shown = value;
    markNeedsPaint();
  }

  /// Syncs [shown] from `_RenderHeroShuttle.paint` before `context.paintChild`.
  void setShownForPaint(double value) => _shown = value;

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  void performLayout() {
    size = constraints.biggest;
    child?.layout(BoxConstraints.tight(_rect.size), parentUsesSize: false);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) => false;

  @override
  void dispose() {
    _transform.layer = null;
    _fade.layer = null;
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final c = child;
    final shown = _shown.clamp(0.0, 1.0);
    final alpha = ui.Color.getAlphaFromOpacity(shown * shown);
    if (c == null || _rect.isEmpty || alpha <= 0) {
      _transform.layer = null;
      _fade.layer = null;
      return;
    }
    final screenOrigin = localToGlobal(Offset.zero);
    final dx = _rect.left - screenOrigin.dx;
    final dy = _rect.top - screenOrigin.dy + (1 - shown) * _slideDistance;
    _transform.layer = context.pushTransform(
      true,
      offset,
      Matrix4.translationValues(dx, dy, 0),
      (ctx, innerOffset) {
        if (alpha >= 255) {
          _fade.layer = null;
          ctx.paintChild(c, innerOffset);
          return;
        }
        final layer = _fade.layer ??= LiquidGlassFadeLayer();
        layer
          ..alpha = alpha
          ..offset = innerOffset;
        ctx.pushLayer(
          layer,
          (fadeCtx, fadeOffset) => fadeCtx.paintChild(c, fadeOffset),
          Offset.zero,
        );
      },
      oldLayer: _transform.layer,
    );
    _applyFlightHold(_transform.layer, shown);
  }

  /// Holds the lifted glass slot across `[restTop, restTop + slideDistance]`
  /// throughout Push and Pop so translating the floating dock vertically
  /// reuses one atlas while keeping live FlClash glass refraction.
  void _applyFlightHold(Layer? root, double shown) {
    if (root == null) return;
    if (root is LiquidGlassPaneLayer) {
      root
        ..hold = Rect.fromLTRB(
          root.rect.left,
          root.rect.top - (1 - shown) * _slideDistance - 0.5,
          root.rect.right,
          root.rect.bottom + shown * _slideDistance + 0.5,
        )
        ..steadyFrost = true;
      return;
    }
    if (root is ContainerLayer) {
      for (
        var child = root.firstChild;
        child != null;
        child = child.nextSibling
      ) {
        _applyFlightHold(child, shown);
      }
    }
  }
}

/// Paints over covered non-liftable bars while a card flight lifts them.
class HeroBarsCover extends LeafRenderObjectWidget {
  const HeroBarsCover({super.key, required this.route, required this.color});
  final Route<dynamic> route;
  final Color color;

  static final _covered = ValueNotifier<Map<Route<dynamic>, List<Rect>>>(
    const {},
  );

  static void cover(Route<dynamic> route, List<Rect> rects) =>
      _covered.value = {..._covered.value, route: rects};

  static void uncover(Route<dynamic> route) {
    if (!_covered.value.containsKey(route)) return;
    _covered.value = {
      for (final MapEntry(:key, :value) in _covered.value.entries)
        if (key != route) key: value,
    };
  }

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHeroBarsCover(route, color);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderHeroBarsCover)
      ..route = route
      ..color = color;
  }
}

class _RenderHeroBarsCover extends RenderBox {
  _RenderHeroBarsCover(this._route, this._color);

  Route<dynamic> _route;
  set route(Route<dynamic> value) {
    if (identical(value, _route)) return;
    _route = value;
    markNeedsPaint();
  }

  Color _color;
  set color(Color value) {
    if (value == _color) return;
    _color = value;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    HeroBarsCover._covered.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    HeroBarsCover._covered.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      constraints.biggest;

  @override
  void paint(PaintingContext context, Offset offset) {
    final rects = HeroBarsCover._covered.value[_route] ?? const <Rect>[];
    if (rects.isEmpty) return;
    final toLocal = offset - localToGlobal(Offset.zero);
    final paint = Paint()..color = _color;
    for (final rect in rects) {
      context.canvas.drawRect(rect.shift(toLocal), paint);
    }
  }
}
