import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../core/settings/theme_appearance_settings.dart'
    show GlassMaterialMode;
import '../navigation/route_animation.dart';
import '../ui/glass/liquid_glass_layers.dart'
    show LiquidGlassFadeLayer, LiquidGlassSuppressionScope;
import '../ui/theme/glass_scope.dart';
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

  static int registryRevision = 0;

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

  static bool allSizedChecked(Route<dynamic>? route, Set<Object> checked) =>
      route == null ||
      (_byRoute[route] ?? const <_HeroChromeState>{}).every(
        (c) => !c.mounted || checked.contains(c),
      );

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
    _fadeDuration = MotionTokens.resolve(context, MotionTokens.stateFade);
    _shown?.duration = _fadeDuration;
    final route = RouteAnimationScope.routeOf(context);
    if (route == _route) return;
    _unregister();
    _route = route;
    _register();
  }

  void _register() {
    if (_route case final r?) {
      (HeroChrome._byRoute[r] ??= {}).add(this);
      HeroChrome.registryRevision++;
    }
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
  Widget build(BuildContext context) {
    final glassActive =
        GlassScope.of(context) != GlassMaterialMode.none &&
        !LiquidGlassSuppressionScope.isSuppressedOf(context);
    return DirectFadeTransition(
      opacity: _proxy,
      alwaysIncludeSemantics: true,
      glassTransparent: glassActive,
      child: widget.child,
    );
  }
}

/// Zero-rest-layer animated opacity: paints [child] directly with zero
/// [OpacityLayer] and zero `RepaintBoundary` split at rest (`opacity == 1.0`),
/// skips painting while hidden (`opacity == 0.0`), and pushes a pooled
/// [OpacityLayer] (or transparent [LiquidGlassFadeLayer] when
/// [glassTransparent] is true so descendant liquid glass keeps live
/// refraction throughout the fade) only during `0 < opacity < 1`.
class DirectFadeTransition extends SingleChildRenderObjectWidget {
  const DirectFadeTransition({
    super.key,
    required this.opacity,
    this.alwaysIncludeSemantics = false,
    this.glassTransparent = false,
    required super.child,
  });

  final Animation<double> opacity;
  final bool alwaysIncludeSemantics;
  final bool glassTransparent;

  /// Drop-in [AnimatedSwitcher.transitionBuilder] using [DirectFadeTransition].
  static Widget builder(Widget child, Animation<double> animation) =>
      DirectFadeTransition(
        key: ValueKey<Key?>(child.key),
        opacity: animation,
        child: child,
      );

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderDirectOpacity()
        ..animation = opacity
        ..alwaysIncludeSemantics = alwaysIncludeSemantics
        ..glassTransparent = glassTransparent;

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderDirectOpacity)
        ..animation = opacity
        ..alwaysIncludeSemantics = alwaysIncludeSemantics
        ..glassTransparent = glassTransparent;
}

/// Zero-rest-layer implicit opacity animation counterpart to [AnimatedOpacity].
class DirectAnimatedOpacity extends ImplicitlyAnimatedWidget {
  const DirectAnimatedOpacity({
    super.key,
    required this.opacity,
    this.alwaysIncludeSemantics = false,
    required super.duration,
    super.curve,
    super.onEnd,
    required this.child,
  });

  final double opacity;
  final bool alwaysIncludeSemantics;
  final Widget child;

  @override
  ImplicitlyAnimatedWidgetState<DirectAnimatedOpacity> createState() =>
      _DirectAnimatedOpacityState();
}

class _DirectAnimatedOpacityState
    extends ImplicitlyAnimatedWidgetState<DirectAnimatedOpacity> {
  Tween<double>? _opacity;
  late Animation<double> _opacityAnimation;

  @override
  void forEachTween(TweenVisitor<dynamic> visitor) {
    _opacity =
        visitor(
              _opacity,
              widget.opacity,
              (v) => Tween<double>(begin: v as double),
            )
            as Tween<double>?;
  }

  @override
  void didUpdateTweens() => _opacityAnimation = animation.drive(_opacity!);

  @override
  Widget build(BuildContext context) => DirectFadeTransition(
    opacity: _opacityAnimation,
    alwaysIncludeSemantics: widget.alwaysIncludeSemantics,
    child: widget.child,
  );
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
  RenderObject createRenderObject(BuildContext context) =>
      _RenderDirectOpacity()
        ..staticOpacity = opacity
        ..alwaysIncludeSemantics = alwaysIncludeSemantics;

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderDirectOpacity)
        ..staticOpacity = opacity
        ..alwaysIncludeSemantics = alwaysIncludeSemantics;
}

/// Zero-rest-layer animated sliver opacity counterpart to [DirectFadeTransition].
class DirectSliverFadeTransition extends SingleChildRenderObjectWidget {
  const DirectSliverFadeTransition({
    super.key,
    required this.opacity,
    this.alwaysIncludeSemantics = false,
    required Widget sliver,
  }) : super(child: sliver);

  final Animation<double> opacity;
  final bool alwaysIncludeSemantics;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderDirectSliverOpacity()
        ..animation = opacity
        ..alwaysIncludeSemantics = alwaysIncludeSemantics;

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderDirectSliverOpacity)
        ..animation = opacity
        ..alwaysIncludeSemantics = alwaysIncludeSemantics;
}

mixin _DirectOpacityMixin<T extends RenderObject>
    on RenderObjectWithChildMixin<T> {
  late final VoidCallback _updateOpacityCb = _updateOpacity;
  final _fadeLayer = LayerHandle<LiquidGlassFadeLayer>();
  Animation<double>? _animation;
  double _staticOpacity = 1.0;
  bool _alwaysIncludeSemantics = false;
  bool _glassTransparent = false;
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

  set glassTransparent(bool value) {
    if (_glassTransparent == value) return;
    _glassTransparent = value;
    if (!value) _fadeLayer.layer = null;
    markNeedsPaint();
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

  @override
  void dispose() {
    _fadeLayer.layer = null;
    super.dispose();
  }

  void _updateOpacity() {
    final next = ui.Color.getAlphaFromOpacity(
      (_animation?.value ?? _staticOpacity).clamp(0.0, 1.0),
    );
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

  void _paintOpacity(PaintingContext context, Offset offset, T? target) {
    if (target == null || _alpha == 0) {
      layer = null;
      _fadeLayer.layer = null;
    } else if (_alpha == 255) {
      layer = null;
      _fadeLayer.layer = null;
      context.paintChild(target, offset);
    } else if (_glassTransparent) {
      layer = null;
      final fade = _fadeLayer.layer ??= LiquidGlassFadeLayer();
      fade
        ..alpha = _alpha
        ..offset = offset;
      context.pushLayer(fade, (c, o) => c.paintChild(target, o), Offset.zero);
    } else {
      _fadeLayer.layer = null;
      layer = context.pushOpacity(
        offset,
        _alpha,
        (c, o) => c.paintChild(target, o),
        oldLayer: layer as OpacityLayer?,
      );
    }
  }
}

class _RenderDirectOpacity extends RenderProxyBox
    with _DirectOpacityMixin<RenderBox> {
  @override
  void paint(PaintingContext context, Offset offset) =>
      _paintOpacity(context, offset, child);
}

class _RenderDirectSliverOpacity extends RenderProxySliver
    with _DirectOpacityMixin<RenderSliver> {
  @override
  void paint(PaintingContext context, Offset offset) {
    final c = child;
    _paintOpacity(
      context,
      offset,
      c != null && (c.geometry?.visible ?? false) ? c : null,
    );
  }
}
