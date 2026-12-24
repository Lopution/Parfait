import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../navigation/route_animation.dart';
import 'motion_tokens.dart';

/// Chrome drawn over a Hero image: a card's badges, the detail page's top
/// bar, page counter and action bar. While a flight runs, chrome overlapping
/// either endpoint hides and fades back once the image lands.
///
/// Allocates its [AnimationController] lazily on first hold and paints with
/// zero [OpacityLayer] at rest (`opacity == 1.0`).
class HeroChrome extends StatefulWidget {
  const HeroChrome({super.key, this.holdable, required this.child});

  final Widget child;
  final bool Function()? holdable;

  static final _byRoute = Expando<Set<_HeroChromeState>>();

  /// Holds every eligible [HeroChrome] on [route] overlapping [rect] and
  /// returns release callbacks for each newly held instance.
  ///
  /// When [checked] is provided, chromes already measured against [rect] during
  /// the same flight are skipped on subsequent frames instead of recomputing
  /// `getTransformTo(null)` at 120Hz.
  static List<VoidCallback> holdOver(
    Route<dynamic>? route,
    Rect? rect,
    Set<Object> held, {
    Set<Object>? checked,
  }) {
    if (route == null || rect == null) return const [];
    final releases = <VoidCallback>[];
    for (final chrome in _byRoute[route] ?? const <_HeroChromeState>{}) {
      if (!chrome.mounted ||
          held.contains(chrome) ||
          (checked != null && checked.contains(chrome))) {
        continue;
      }
      final box = chrome.context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      checked?.add(chrome);
      if (!(chrome.widget.holdable?.call() ?? true)) continue;
      final overlaps = MatrixUtils.transformRect(
        box.getTransformTo(null),
        Offset.zero & box.size,
      ).overlaps(rect);
      if (!overlaps) continue;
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
      DirectFadeTransition(opacity: _proxy, child: widget.child);
}

/// Zero-rest-layer animated opacity: paints [child] directly with zero
/// [OpacityLayer] and zero `RepaintBoundary` split at rest (`opacity == 1.0`),
/// skips painting while hidden (`opacity == 0.0`), and pushes a pooled
/// `OpacityLayer` only during `0 < opacity < 1`.
class DirectFadeTransition extends SingleChildRenderObjectWidget {
  const DirectFadeTransition({
    super.key,
    required this.opacity,
    this.alwaysIncludeSemantics = false,
    required super.child,
  });

  final Animation<double> opacity;
  final bool alwaysIncludeSemantics;

  /// Drop-in [AnimatedSwitcher.transitionBuilder] using [DirectFadeTransition].
  static Widget builder(Widget child, Animation<double> animation) =>
      DirectFadeTransition(
        key: ValueKey<Key?>(child.key),
        opacity: animation,
        child: child,
      );

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderDirectOpacity(
    animation: opacity,
    alwaysIncludeSemantics: alwaysIncludeSemantics,
  );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderDirectOpacity)
      ..animation = opacity
      ..alwaysIncludeSemantics = alwaysIncludeSemantics;
  }
}

/// Zero-rest-layer static opacity counterpart to [DirectFadeTransition].
class DirectOpacity extends SingleChildRenderObjectWidget {
  const DirectOpacity({
    super.key,
    required this.opacity,
    this.alwaysIncludeSemantics = false,
    required super.child,
  });

  final double opacity;
  final bool alwaysIncludeSemantics;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderDirectOpacity(
    staticOpacity: opacity,
    alwaysIncludeSemantics: alwaysIncludeSemantics,
  );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderDirectOpacity)
      ..staticOpacity = opacity
      ..alwaysIncludeSemantics = alwaysIncludeSemantics;
  }
}

class _RenderDirectOpacity extends RenderProxyBox {
  _RenderDirectOpacity({
    Animation<double>? animation,
    double staticOpacity = 1.0,
    required bool alwaysIncludeSemantics,
  }) : _animation = animation,
       _staticOpacity = staticOpacity,
       _alwaysIncludeSemantics = alwaysIncludeSemantics {
    _alpha = _computeAlpha();
  }

  late final VoidCallback _updateOpacityCb = _updateOpacity;
  Animation<double>? _animation;
  double _staticOpacity;
  bool _alwaysIncludeSemantics;
  int _alpha = 255;

  set animation(Animation<double>? value) {
    if (identical(_animation, value)) return;
    if (attached) _animation?.removeListener(_updateOpacityCb);
    _animation = value;
    if (attached) _animation?.addListener(_updateOpacityCb);
    _updateOpacity();
  }

  set staticOpacity(double value) {
    if (_staticOpacity == value && _animation == null) return;
    _staticOpacity = value;
    _updateOpacity();
  }

  set alwaysIncludeSemantics(bool value) {
    if (_alwaysIncludeSemantics == value) return;
    _alwaysIncludeSemantics = value;
    markNeedsSemanticsUpdate();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _animation?.addListener(_updateOpacityCb);
    _updateOpacity();
  }

  @override
  void detach() {
    _animation?.removeListener(_updateOpacityCb);
    super.detach();
  }

  int _computeAlpha() {
    final value = (_animation?.value ?? _staticOpacity).clamp(0.0, 1.0);
    return ui.Color.getAlphaFromOpacity(value);
  }

  void _updateOpacity() {
    final next = _computeAlpha();
    if (next == _alpha) return;
    final prev = _alpha;
    _alpha = next;
    if ((prev == 0 || prev == 255) != (next == 0 || next == 255)) {
      markNeedsCompositingBitsUpdate();
    }
    if ((prev == 0) != (next == 0) && !_alwaysIncludeSemantics) {
      markNeedsSemanticsUpdate();
    }
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing =>
      child != null && _alpha > 0 && _alpha < 255;

  @override
  bool paintsChild(RenderObject child) => _alpha > 0;

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_alpha != 0 || _alwaysIncludeSemantics) {
      super.visitChildrenForSemantics(visitor);
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null || _alpha == 0) {
      layer = null;
    } else if (_alpha == 255) {
      layer = null;
      context.paintChild(child, offset);
    } else {
      layer = context.pushOpacity(
        offset,
        _alpha,
        super.paint,
        oldLayer: layer as OpacityLayer?,
      );
    }
  }
}
