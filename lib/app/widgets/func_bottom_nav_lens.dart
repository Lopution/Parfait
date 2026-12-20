import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../core/settings/theme_appearance_settings.dart';
import '../ui/glass/liquid_glass_surface.dart';
import '../ui/theme/glass_scope.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_shape.dart';
import 'func_bottom_nav.dart' show BottomBarStyleScope;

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

/// Finger-origin soft radial touch light wash painted under the dock track
/// when the single-pass `ultra` shader glow is inactive.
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
/// the user actively presses or scrubs the sliding lens across tabs:
/// - **Outside [lensRect]**: the neutral resting icons/labels at `1.0x`.
/// - **Inside [lensRect]**: the exact region covered by the sliding stadium
///   pill, tinted live in [activeColor] (`BlendMode.srcIn`) and optically
///   magnified by [magnify] (`1.0 .. 1.14x`) using a single cached strip
///   bitmap so continuous 120Hz magnification never thrashes Impeller's CJK
///   glyph atlas.
class DockLensComposite extends SingleChildRenderObjectWidget {
  const DockLensComposite({
    super.key,
    required this.showLens,
    required this.lensRect,
    required this.activeColor,
    this.magnify = 1.0,
    this.contentVersion = 0,
    required super.child,
  });

  final bool showLens;
  final Rect lensRect;
  final Color activeColor;
  final double magnify;
  final int contentVersion;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderDockLensComposite(
        showLens,
        lensRect,
        activeColor,
        magnify,
        contentVersion,
        MediaQuery.devicePixelRatioOf(context),
      );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderDockLensComposite).update(
        showLens,
        lensRect,
        activeColor,
        magnify,
        contentVersion,
        MediaQuery.devicePixelRatioOf(context),
      );
}

class _RenderDockLensComposite extends RenderProxyBox {
  _RenderDockLensComposite(
    this._showLens,
    this._lensRect,
    this._activeColor,
    this._magnify,
    this._contentVersion,
    this._dpr,
  );

  final _outsideClip = LayerHandle<ClipPathLayer>();
  final _insideClip = LayerHandle<ClipRRectLayer>();
  final _tint = LayerHandle<ColorFilterLayer>();

  Size? _cachedSize;
  Rect? _cachedLens, _cachedOuterBounds;
  RRect? _cachedLensRRect;
  Path? _cachedOutsidePath;

  ui.Image? _cachedStrip;
  Size _cachedStripSize = Size.zero;
  double _cachedStripDpr = 0;
  int _cachedStripVersion = -1;

  bool _showLens;
  Rect _lensRect;
  Color _activeColor;
  double _magnify;
  int _contentVersion;
  double _dpr;

  void update(
    bool showLens,
    Rect lensRect,
    Color activeColor,
    double magnify,
    int contentVersion,
    double dpr,
  ) {
    final compositingChanged = showLens != _showLens;
    final stripInvalid =
        !showLens || contentVersion != _contentVersion || dpr != _dpr;
    if (!compositingChanged &&
        lensRect == _lensRect &&
        activeColor == _activeColor &&
        magnify == _magnify &&
        !stripInvalid) {
      return;
    }
    _showLens = showLens;
    _lensRect = lensRect;
    _activeColor = activeColor;
    _magnify = magnify;
    _contentVersion = contentVersion;
    _dpr = dpr;
    if (stripInvalid) _clearStrip();
    if (compositingChanged) markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _showLens;

  void _clearStrip() {
    _cachedStrip?.dispose();
    _cachedStrip = null;
    _cachedStripSize = Size.zero;
    _cachedStripDpr = 0;
    _cachedStripVersion = -1;
  }

  void _clearLayers() {
    _outsideClip.layer = null;
    _insideClip.layer = null;
    _tint.layer = null;
    _clearStrip();
  }

  @override
  void detach() {
    _clearStrip();
    super.detach();
  }

  @override
  void dispose() {
    _clearLayers();
    super.dispose();
  }

  ui.Image? _ensureStripSnapshot() {
    final captureDpr = _dpr.clamp(1.0, 2.5);
    if (_cachedStrip != null &&
        _cachedStripSize == size &&
        _cachedStripDpr == captureDpr &&
        _cachedStripVersion == _contentVersion) {
      return _cachedStrip;
    }
    _clearStrip();
    final layer = OffsetLayer();
    try {
      final ctx = PaintingContext(layer, Offset.zero & size);
      super.paint(ctx, Offset.zero);
      // Matches Flutter's RenderSnapshotWidget before calling toImageSync.
      // ignore: invalid_use_of_protected_member
      ctx.stopRecordingIfNeeded();
      final image = layer.supportsRasterization()
          ? layer.toImageSync(Offset.zero & size, pixelRatio: captureDpr)
          : null;
      if (image != null) {
        _cachedStrip = image;
        _cachedStripSize = size;
        _cachedStripDpr = captureDpr;
        _cachedStripVersion = _contentVersion;
      }
      return image;
    } finally {
      layer.dispose();
    }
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
    final magnify = _magnify.clamp(1.0, 1.25);
    if (magnify <= 1.002) _clearStrip();
    final ui.Image? strip = magnify > 1.002 ? _ensureStripSnapshot() : null;
    if (strip != null) {
      // Clear unused ColorFilterLayer when drawing the magnified strip bitmap.
      _tint.layer = null;
      _insideClip.layer = context.pushClipRRect(
        true,
        offset,
        lens,
        _cachedLensRRect!,
        (innerContext, innerOffset) {
          final canvas = innerContext.canvas;
          final pivot = innerOffset + lens.center;
          final src = Rect.fromLTWH(
            0,
            0,
            strip.width.toDouble(),
            strip.height.toDouble(),
          );
          final dst = innerOffset & size;
          canvas.save();
          canvas.translate(pivot.dx, pivot.dy);
          canvas.scale(magnify, magnify);
          canvas.translate(-pivot.dx, -pivot.dy);
          canvas.drawImageRect(
            strip,
            src,
            dst,
            Paint()
              ..filterQuality = FilterQuality.medium
              ..colorFilter = filter,
          );
          canvas.restore();
        },
        oldLayer: _insideClip.layer,
      );
      return;
    }

    _insideClip.layer = context.pushClipRRect(
      true,
      offset,
      lens,
      _cachedLensRRect!,
      (innerContext, innerOffset) {
        _tint.layer = innerContext.pushColorFilter(
          innerOffset,
          filter,
          super.paint,
          oldLayer: _tint.layer,
        );
      },
      oldLayer: _insideClip.layer,
    );
  }
}

/// Neutral full-cell sliding pill platter / lifted lens decoration.
/// Never uses a pink accent fill.
///
/// Under glass mode (`isGlass == true`), the resting neutral platter dissolves
/// cleanly (`1 - lift`) into the clear convex glass droplet as the lens lifts.
ShapeDecoration navLensDecoration(
  BuildContext context, {
  double lift = 0,
  double opacity = 1,
  bool? glass,
}) {
  final dark = ParfaitTheme.of(context).isDark;
  final isGlass =
      glass ??
      (BottomBarStyleScope.floatingOf(context) &&
          GlassScope.of(context) != GlassMaterialMode.none);
  final t = lift.clamp(0.0, 1.0);
  final alpha = opacity.clamp(0.0, 1.0);
  Color scaleAlpha(Color c) =>
      alpha >= 1 ? c : c.withValues(alpha: c.a * alpha);

  final resting = dark
      ? (isGlass ? const Color(0x24FFFFFF) : const Color(0x1AFFFFFF))
      : (isGlass ? const Color(0x16000000) : const Color(0x12000000));
  final restingRim = dark ? const Color(0x22FFFFFF) : const Color(0x14000000);

  if (isGlass) {
    final platterOpacity = (1.0 - t) * alpha;
    if (platterOpacity <= 0.005) {
      return const ShapeDecoration(shape: StadiumBorder());
    }
    return ShapeDecoration(
      color: resting.withValues(alpha: resting.a * platterOpacity),
      shape: StadiumBorder(
        side: BorderSide(
          color: restingRim.withValues(alpha: restingRim.a * platterOpacity),
          width: 0.75,
        ),
      ),
    );
  }

  Color lerpPremul(Color a, Color b) {
    final outA = ui.lerpDouble(a.a, b.a, t)!;
    if (outA <= 0) return const Color(0x00000000);
    return scaleAlpha(
      Color.from(
        alpha: outA,
        red: ui.lerpDouble(a.r * a.a, b.r * b.a, t)! / outA,
        green: ui.lerpDouble(a.g * a.a, b.g * b.a, t)! / outA,
        blue: ui.lerpDouble(a.b * a.a, b.b * b.a, t)! / outA,
      ),
    );
  }

  final liftedTop = dark ? const Color(0x3DFFFFFF) : const Color(0xE8FFFFFF);
  final liftedBottom = dark ? const Color(0x1FFFFFFF) : const Color(0xC8FFFFFF);
  final top = lerpPremul(resting, liftedTop);
  final bottom = lerpPremul(resting, liftedBottom);
  final useGradient = t > 0.01;
  final liftedRim = dark ? const Color(0x42FFFFFF) : const Color(0x22000000);
  final side = alpha > 0.01
      ? BorderSide(
          color: lerpPremul(restingRim, liftedRim),
          width: ui.lerpDouble(0.75, 0.9, t)!,
        )
      : BorderSide.none;
  final shadows = t > 0.01 && alpha > 0.01
      ? [
          BoxShadow(
            color: const Color(
              0xFF000000,
            ).withValues(alpha: (dark ? 0.32 : 0.12) * t * alpha),
            blurRadius: 12 * t,
            offset: Offset(0, 3 * t),
          ),
        ]
      : null;

  return ShapeDecoration(
    color: useGradient ? null : top,
    gradient: useGradient
        ? LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [top, bottom],
          )
        : null,
    shape: StadiumBorder(side: side),
    shadows: shadows,
  );
}

/// Clear convex glass drop painted over the lifted dock lens slot.
class RaisedDockGlassLens extends StatelessWidget {
  const RaisedDockGlassLens({
    super.key,
    required this.dark,
    required this.lift,
    required this.ultra,
  });

  final bool dark;
  final double lift;
  final bool ultra;

  @override
  Widget build(BuildContext context) {
    final t = lift.clamp(0.0, 1.0);
    final shadow = BoxShadow(
      color: Color.from(
        alpha: (dark ? 0.24 : 0.08) * t,
        red: 0,
        green: 0,
        blue: 0,
      ),
      blurRadius: 8 * t,
      offset: Offset(0, 5 * t),
    );
    if (ultra) {
      return LiquidGlassSurface(
        borderRadius: ParfaitShape.pill,
        opticalStyle: LiquidGlassOpticalStyle.raisedLens(dark: dark, lift: t),
        cutoutShadow: true,
        shadows: [shadow],
        child: const SizedBox.expand(),
      );
    }
    return DecoratedBox(
      decoration: ShapeDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.from(
              alpha: (dark ? 0.16 : 0.34) * t,
              red: 1,
              green: 1,
              blue: 1,
            ),
            Color.from(
              alpha: (dark ? 0.04 : 0.08) * t,
              red: 1,
              green: 1,
              blue: 1,
            ),
          ],
        ),
        shape: StadiumBorder(
          side: BorderSide(
            color: Color.from(
              alpha: (dark ? 0.34 : 0.22) * t,
              red: dark ? 1 : 0,
              green: dark ? 1 : 0,
              blue: dark ? 1 : 0,
            ),
            width: 0.9,
          ),
        ),
      ),
      child: const SizedBox.expand(),
    );
  }
}
