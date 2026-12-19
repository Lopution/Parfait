import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Persistent-ticker spring driver: retargeting on every 60–120Hz pointer
/// event re-anchors the simulation without restarting the ticker (avoiding
/// `AnimationController.animateWith`'s `t = 0` freeze during continuous drags)
/// while computing frame-rate-independent analytical acceleration.
class DockSpringDriver extends ChangeNotifier {
  DockSpringDriver(TickerProvider vsync, this._value) : _target = _value {
    _ticker = vsync.createTicker(_onTick);
  }

  static const _rest = 1e-3;
  late final Ticker _ticker;
  double _value;
  double _target;
  SpringSimulation? _simulation;
  SpringDescription? _spring;
  double _nowSec = 0;
  double _startSec = 0;

  double get value => _value;
  double get target => _simulation == null ? _value : _target;
  double get velocity => _simulation?.dx(_nowSec - _startSec) ?? 0;

  double get acceleration {
    final s = _spring;
    if (_simulation == null || s == null) return 0;
    return (s.stiffness * (_target - _value) - s.damping * velocity) / s.mass;
  }

  void jumpTo(double next) {
    _simulation = null;
    _spring = null;
    _ticker.stop();
    _value = next;
    _target = next;
    notifyListeners();
  }

  void springTo(double next, SpringDescription? spring) {
    if (spring == null) {
      jumpTo(next);
      return;
    }
    final v = velocity;
    _simulation = SpringSimulation(
      spring,
      _value,
      next,
      v,
      tolerance: Tolerance(
        distance: _rest,
        velocity: _rest * math.sqrt(spring.stiffness / spring.mass),
      ),
    );
    _spring = spring;
    _target = next;
    if (_ticker.isActive) {
      _startSec = _nowSec;
      return;
    }
    _nowSec = _startSec = 0;
    _ticker.start();
  }

  void _onTick(Duration elapsed) {
    _nowSec = elapsed.inMicroseconds / Duration.microsecondsPerSecond;
    final sim = _simulation;
    if (sim == null) {
      _ticker.stop();
      return;
    }
    final dt = _nowSec - _startSec;
    if (sim.isDone(dt)) {
      _value = _target;
      _simulation = null;
      _spring = null;
      _ticker.stop();
    } else {
      _value = sim.x(dt);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }
}

/// Smooth asymptotic rubber-band curve (never hard-clips on overdrag).
double dockAsymptoticRubberBand(double overshoot, double limit) {
  if (overshoot == 0 || limit <= 0) return 0;
  final pull = 1 - 1 / (overshoot.abs() * 0.55 / limit + 1);
  return limit * pull * overshoot.sign;
}

double dockSaturate(double value) => 1 - 2 / (math.exp(2 * value) + 1);

/// Finger-origin soft radial touch light wash painted under the dock track.
class DockTouchGlowPainter extends CustomPainter {
  const DockTouchGlowPainter({
    required this.center,
    required this.strength,
    required this.dark,
  });

  final Offset center;
  final double strength;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = math.max(size.height * 1.15, 64.0);
    final peakAlpha = (dark ? 0.15 : 0.10) * strength;
    final paint = Paint()
      ..shader = ui.Gradient.radial(center, radius, [
        dark
            ? Color.from(alpha: peakAlpha, red: 1, green: 1, blue: 1)
            : Color.from(alpha: peakAlpha, red: 0, green: 0, blue: 0),
        const Color(0x00000000),
      ]);
    canvas.drawRect(Offset.zero & size, paint);
  }

  @override
  bool shouldRepaint(covariant DockTouchGlowPainter oldDelegate) =>
      oldDelegate.center != center ||
      oldDelegate.strength != strength ||
      oldDelegate.dark != dark;
}

/// Paints a single row of bottom-bar destinations in two optical passes while
/// the user actively scrubs the sliding lens across tabs:
/// - **Outside [lensRect]**: the neutral resting icons/labels at `1.0x`.
/// - **Inside [lensRect]**: the exact region covered by the sliding stadium
///   pill, tinted live in [activeColor] (`BlendMode.srcIn`) at `1.0x`.
///
/// Keeping both passes at `1.0x` avoids continuous fractional CJK glyph scaling
/// that would otherwise thrash Impeller's glyph atlas every frame.
class DockLensComposite extends SingleChildRenderObjectWidget {
  const DockLensComposite({
    super.key,
    required this.showLens,
    required this.lensRect,
    required this.activeColor,
    required super.child,
  });

  final bool showLens;
  final Rect lensRect;
  final Color activeColor;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderDockLensComposite(showLens, lensRect, activeColor);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderDockLensComposite).update(
        showLens,
        lensRect,
        activeColor,
      );
}

class _RenderDockLensComposite extends RenderProxyBox {
  _RenderDockLensComposite(this._showLens, this._lensRect, this._activeColor);

  final _outsideClip = LayerHandle<ClipPathLayer>();
  final _insideClip = LayerHandle<ClipRRectLayer>();
  final _tint = LayerHandle<ColorFilterLayer>();

  Size? _cachedSize;
  Rect? _cachedLens, _cachedOuterBounds;
  RRect? _cachedLensRRect;
  Path? _cachedOutsidePath;
  bool _showLens;
  Rect _lensRect;
  Color _activeColor;

  void update(bool showLens, Rect lensRect, Color activeColor) {
    final compositingChanged = showLens != _showLens;
    if (!compositingChanged &&
        lensRect == _lensRect &&
        activeColor == _activeColor) {
      return;
    }
    _showLens = showLens;
    _lensRect = lensRect;
    _activeColor = activeColor;
    if (compositingChanged) markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _showLens;

  void _clearLayers() {
    _outsideClip.layer = null;
    _insideClip.layer = null;
    _tint.layer = null;
  }

  @override
  void dispose() {
    _clearLayers();
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final lens = _lensRect;
    if (!_showLens || size.isEmpty || lens.width <= 0 || lens.height <= 0) {
      _clearLayers();
      super.paint(context, offset);
      return;
    }
    if (_cachedSize != size || _cachedLens != lens) {
      _cachedSize = size;
      _cachedLens = lens;
      final lensRRect = RRect.fromRectXY(
        lens,
        lens.height / 2,
        lens.height / 2,
      );
      final outer = Rect.fromLTWH(
        -size.width,
        -size.height,
        size.width * 3,
        size.height * 3,
      );
      _cachedLensRRect = lensRRect;
      _cachedOuterBounds = outer;
      _cachedOutsidePath = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(outer)
        ..addRRect(lensRRect);
    }
    _outsideClip.layer = context.pushClipPath(
      true,
      offset,
      _cachedOuterBounds!,
      _cachedOutsidePath!,
      super.paint,
      oldLayer: _outsideClip.layer,
    );
    final filter = ColorFilter.mode(_activeColor, BlendMode.srcIn);
    _insideClip.layer = context.pushClipRRect(
      true,
      offset,
      lens,
      _cachedLensRRect!,
      (ctx, off) => _tint.layer = ctx.pushColorFilter(
        Offset.zero,
        filter,
        (ctx2, _) => super.paint(ctx2, off),
        oldLayer: _tint.layer,
      ),
      oldLayer: _insideClip.layer,
    );
  }
}
