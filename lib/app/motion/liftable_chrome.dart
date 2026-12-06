import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../navigation/route_animation.dart';
import '../ui/tokens/parfait_shape.dart';
import 'motion_tokens.dart';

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
    final route = RouteAnimationScope.routeOf(context);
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
/// [floating] is true, its own [RepaintBoundary] (or its exact capsule bounds
/// clipped to [floatingBorderRadius] when GPU glass is active) is captured so
/// artwork glides cleanly behind the rounded capsule instead of being sliced
/// by a full-width opaque strip.
class LiftableBar extends StatefulWidget {
  const LiftableBar({
    super.key,
    this.floating = false,
    this.floatingBorderRadius,
    this.floatingShadows = const <BoxShadow>[],
    required this.child,
  });

  final bool floating;
  final BorderRadius? floatingBorderRadius;
  final List<BoxShadow> floatingShadows;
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

  /// Screen-space geometry and decoration metadata of the active floating bar
  /// on [routes], used when active `BackdropFilterLayer` glass must be sampled
  /// from the already-composited screen layer and clipped to the capsule shape.
  static ({Rect rect, BorderRadius? borderRadius, List<BoxShadow> shadows})?
  describeFloatingIn(List<Route<dynamic>> routes) {
    for (final route in routes) {
      for (final state in _byRoute[route] ?? const <_LiftableBarState>{}) {
        if (!state.widget.floating) continue;
        final ro = state._boundaryKey.currentContext?.findRenderObject();
        if (ro is! RenderRepaintBoundary || !ro.attached || !ro.hasSize) {
          continue;
        }
        if (ro.size.width < 1 || ro.size.height < 1) continue;
        final rect = MatrixUtils.transformRect(
          ro.getTransformTo(null),
          Offset.zero & ro.size,
        );
        return (
          rect: rect,
          borderRadius: state.widget.floatingBorderRadius,
          shadows: state.widget.floatingShadows,
        );
      }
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
    final isolated = captureFloatingIn(routes, band, dpr);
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
        // RenderRepaintBoundary.layer is @protected; read the already-composited
        // layer directly so bar capture never triggers a repaint.
        // ignore: invalid_use_of_protected_member
        final layer = ro.layer;
        if (layer is! OffsetLayer) continue;
        // Isolated RepaintBoundary capture of an active BackdropFilterLayer
        // has no backdrop behind it and would paint black edges; fall back to
        // the clipped capsule screen capture in _LiftedBars instead.
        if (_containsBackdropFilter(layer)) continue;
        try {
          final pad = _shadowOutset(state.widget.floatingShadows);
          final localBounds = Rect.fromLTRB(
            -pad.left,
            -pad.top,
            ro.size.width + pad.right,
            ro.size.height + pad.bottom,
          );
          final image = layer.toImageSync(localBounds, pixelRatio: pixelRatio);
          final surfaceRect = MatrixUtils.transformRect(
            ro.getTransformTo(null),
            Offset.zero & ro.size,
          );
          final rect = Rect.fromLTRB(
            surfaceRect.left - pad.left,
            surfaceRect.top - pad.top,
            surfaceRect.right + pad.right,
            surfaceRect.bottom + pad.bottom,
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
    final route = RouteAnimationScope.routeOf(context);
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

  @visibleForTesting
  List<Rect> get debugLastPaintedRects => _lastPainted;
  List<Rect> _lastPainted = const [];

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
    _lastPainted = rects;
    if (rects.isEmpty) return;
    final toLocal = offset - localToGlobal(Offset.zero);
    final paint = Paint()..color = _color;
    for (final rect in rects) {
      context.canvas.drawRect(rect.shift(toLocal), paint);
    }
  }
}

/// Chrome drawn over a Hero image: a card's badges, the detail page's top
/// bar, page counter and action bar. While a flight runs, chrome overlapping
/// either endpoint hides and fades back once the image lands.
///
/// Allocates its [AnimationController] lazily on first hold so idle feed cards
/// carry zero live animation controllers.
class HeroChrome extends StatefulWidget {
  const HeroChrome({super.key, this.holdable, required this.child});

  final Widget child;
  final bool Function()? holdable;

  static final _byRoute = Expando<Set<_HeroChromeState>>();

  /// Holds every eligible [HeroChrome] on [route] overlapping [rect] and
  /// returns release callbacks for each newly held instance.
  static List<VoidCallback> holdOver(
    Route<dynamic>? route,
    Rect? rect,
    Set<Object> held,
  ) {
    if (route == null || rect == null) return const [];
    final releases = <VoidCallback>[];
    for (final chrome in _byRoute[route] ?? const <_HeroChromeState>{}) {
      if (!chrome.mounted ||
          held.contains(chrome) ||
          !(chrome.widget.holdable?.call() ?? true) ||
          !chrome._over(rect)) {
        continue;
      }
      chrome._hold();
      held.add(chrome);
      releases.add(chrome._release);
    }
    return releases;
  }

  @override
  State<HeroChrome> createState() => _HeroChromeState();
}

class _HeroChromeState extends State<HeroChrome>
    with SingleTickerProviderStateMixin {
  final _proxy = ProxyAnimation(kAlwaysCompleteAnimation);
  AnimationController? _shown;
  CurvedAnimation? _opacity;
  Duration _fadeDuration = Duration.zero;
  Route<dynamic>? _route;
  int _holds = 0;

  AnimationController _ensureShown() {
    if (_shown case final s?) return s;
    final s = AnimationController(
      vsync: this,
      value: 1,
      duration: _fadeDuration,
    );
    _shown = s;
    final curve = CurvedAnimation(
      parent: s,
      curve: MotionTokens.stateFadeCurve,
    );
    _opacity = curve;
    _proxy.parent = curve;
    return s;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _shown?.duration = _fadeDuration = MotionTokens.resolve(
      context,
      MotionTokens.stateFade,
    );
    final route = RouteAnimationScope.routeOf(context);
    if (route == _route) return;
    _unregister();
    _route = route;
    _register();
  }

  void _register() {
    if (_route case final r?) (HeroChrome._byRoute[r] ??= {}).add(this);
  }

  void _unregister() {
    if (_route case final r?) HeroChrome._byRoute[r]?.remove(this);
  }

  @override
  void activate() {
    super.activate();
    _register();
  }

  @override
  void deactivate() {
    _unregister();
    super.deactivate();
  }

  bool _over(Rect rect) {
    if (!mounted) return false;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    return MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    ).overlaps(rect);
  }

  void _hold() {
    _holds++;
    _ensureShown().value = 0;
  }

  void _release() {
    if (--_holds == 0 && mounted) _shown?.forward();
  }

  @override
  void dispose() {
    _unregister();
    _proxy.parent = null;
    _opacity?.dispose();
    _shown?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FadeTransition(opacity: _proxy, child: widget.child);
}
