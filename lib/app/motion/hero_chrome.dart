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
      _HeroChromeOpacity(opacity: _proxy, child: widget.child);
}

/// Paints [child] with zero [OpacityLayer] at rest (`opacity == 1.0`), skips
/// painting entirely while hidden (`opacity == 0.0`), and pushes a pooled
/// `OpacityLayer` only during the brief Hero fade-back.
class _HeroChromeOpacity extends SingleChildRenderObjectWidget {
  const _HeroChromeOpacity({required this.opacity, required super.child});

  final Animation<double> opacity;

  @override
  _RenderHeroChromeOpacity createRenderObject(BuildContext context) =>
      _RenderHeroChromeOpacity(opacity: opacity);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderHeroChromeOpacity renderObject,
  ) {
    renderObject.opacity = opacity;
  }
}

class _RenderHeroChromeOpacity extends RenderProxyBox {
  _RenderHeroChromeOpacity({required Animation<double> opacity})
    : _opacity = opacity;

  late final VoidCallback _updateOpacityCb = _updateOpacity;
  Animation<double> _opacity;
  int _alpha = 255;

  set opacity(Animation<double> value) {
    if (identical(_opacity, value)) return;
    if (attached) _opacity.removeListener(_updateOpacityCb);
    _opacity = value;
    if (attached) _opacity.addListener(_updateOpacityCb);
    _updateOpacity();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _opacity.addListener(_updateOpacityCb);
    _updateOpacity();
  }

  @override
  void detach() {
    _opacity.removeListener(_updateOpacityCb);
    super.detach();
  }

  void _updateOpacity() {
    final next = ui.Color.getAlphaFromOpacity(_opacity.value.clamp(0.0, 1.0));
    if (next == _alpha) return;
    final needsCompositingChanged =
        (_alpha > 0 && _alpha < 255) != (next > 0 && next < 255);
    _alpha = next;
    if (needsCompositingChanged) markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _alpha > 0 && _alpha < 255;

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null || _alpha == 0) {
      layer = null;
      return;
    }
    if (_alpha == 255) {
      layer = null;
      context.paintChild(child, offset);
      return;
    }
    layer = context.pushOpacity(
      offset,
      _alpha,
      super.paint,
      oldLayer: layer as OpacityLayer?,
    );
  }
}
