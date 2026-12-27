import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:material_color_utilities/material_color_utilities.dart'
    show Hct;

import '../../core/settings/theme_appearance_settings.dart';
import '../ui/glass/liquid_glass_surface.dart' show LiquidGlassSurface;
import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_color_engine.dart';
import '../ui/tokens/parfait_shape.dart';
import 'func_bottom_nav.dart' show BottomBarStyleScope;

/// Persistent-ticker spring driver: retargeting on every 60–120Hz pointer
/// event re-anchors the simulation without restarting the ticker (avoiding
/// `AnimationController.animateWith`'s `t = 0` freeze during continuous drags)
/// while computing frame-rate-independent analytical acceleration.
class DockSpringDriver extends ChangeNotifier
    implements ValueListenable<double> {
  DockSpringDriver(TickerProvider vsync, this._value, {this.rest = 1e-3})
    : _target = _value {
    _ticker = vsync.createTicker(_onTick);
  }

  final double rest;
  late final Ticker _ticker;
  double _value;
  double _target;
  SpringSimulation? _simulation;
  SpringDescription? _spring;
  double _nowSec = 0;
  double _startSec = 0;

  @override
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
        distance: rest,
        velocity: rest * math.sqrt(spring.stiffness / spring.mass),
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

final _dockPlatterCache = <(Brightness, int), Color>{};

/// FlClash-faithful HCT resting capsule platter color: active accent hue with
/// secondary-range clamped chroma (`<= 18.0`), tone `90` in light mode and
/// tone `4` in dark mode, at `85%` alpha.
Color dockRestingPlatterColor(ParfaitColorTokens colors) {
  final accentArgb = colors.accentText.toARGB32();
  final key = (colors.brightness, accentArgb);
  if (_dockPlatterCache.length > 16) {
    _dockPlatterCache.clear();
  }
  return _dockPlatterCache.putIfAbsent(key, () {
    final accent = Hct.fromInt(accentArgb);
    final tone = colors.brightness == Brightness.dark ? 4.0 : 90.0;
    final chroma = math.min(accent.chroma, 18.0);
    return Color(Hct.from(accent.hue, chroma, tone).toInt())
        .withValues(alpha: 0.85);
  });
}

/// Soft drop shadow cast outside the lifted clear [LensGlass] at full lift.
BoxShadow dockLensShadow(ParfaitColorTokens colors) {
  final strength = colors.brightness == Brightness.dark ? 3.0 : 1.0;
  return BoxShadow(
    color: const Color(0xFF000000).withValues(alpha: 0.055 * strength),
    blurRadius: 5,
    offset: const Offset(0, 8),
  );
}

/// Ambient brightness multiplier published into [DockLensComposite.activeChild]
/// so `FuncBottomNavItem` bakes `LensContent.litColor` (`1.33x` dark boost)
/// directly into the cached magnified strip bitmap.
class DockLensLightScope extends InheritedWidget {
  const DockLensLightScope({
    super.key,
    required this.brightness,
    required super.child,
  });

  final double brightness;

  static double brightnessOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<DockLensLightScope>()
          ?.brightness ??
      1.0;

  @override
  bool updateShouldNotify(DockLensLightScope oldWidget) =>
      brightness != oldWidget.brightness;
}

enum DockLensSlot { resting, active }

/// Dual-layer optical lens compositor for [FuncBottomNavDock]:
/// - **At rest (`showLens == false` or `activeChild == null`)**: paints only
///   [child] directly with zero extra clip or offscreen layers.
/// - **While lifted/gliding (`showLens == true` and `activeChild != null`)**:
///   clips [child] (all destinations unselected/outlined) strictly **outside**
///   [lensRect], and clips [activeChild] (all destinations selected/filled in
///   accent color) strictly **inside** [lensRect]'s superellipse, optically
///   magnifying it by [magnify] (`1.0 .. 1.14x`) via a single cached offscreen
///   strip bitmap (zero Impeller CJK glyph-atlas churn, zero icon morphology
///   pop outside the sliding lens).
class DockLensComposite
    extends SlottedMultiChildRenderObjectWidget<DockLensSlot, RenderBox> {
  const DockLensComposite({
    super.key,
    required this.showLens,
    required this.lensRect,
    this.magnify = 1.0,
    this.contentVersion = 0,
    required this.child,
    this.activeChild,
  });

  final bool showLens;
  final Rect lensRect;
  final double magnify;
  final int contentVersion;
  final Widget child;
  final Widget? activeChild;

  @override
  Iterable<DockLensSlot> get slots => DockLensSlot.values;

  @override
  Widget? childForSlot(DockLensSlot slot) => switch (slot) {
    DockLensSlot.resting => child,
    DockLensSlot.active => showLens ? activeChild : null,
  };

  @override
  SlottedContainerRenderObjectMixin<DockLensSlot, RenderBox> createRenderObject(
    BuildContext context,
  ) => _RenderDockLensComposite(
    showLens,
    lensRect,
    magnify,
    contentVersion,
    MediaQuery.devicePixelRatioOf(context),
  );

  @override
  void updateRenderObject(
    BuildContext context,
    SlottedContainerRenderObjectMixin<DockLensSlot, RenderBox> renderObject,
  ) => (renderObject as _RenderDockLensComposite).update(
    showLens,
    lensRect,
    magnify,
    contentVersion,
    MediaQuery.devicePixelRatioOf(context),
  );
}

class _RenderDockLensComposite extends RenderBox
    with SlottedContainerRenderObjectMixin<DockLensSlot, RenderBox> {
  _RenderDockLensComposite(
    this._showLens,
    this._lensRect,
    this._magnify,
    this._contentVersion,
    this._dpr,
  );

  final _outsideClip = LayerHandle<ClipPathLayer>();
  final _insideClip = LayerHandle<ClipRSuperellipseLayer>();

  Size? _cachedSize;
  Rect? _cachedLens, _cachedOuterBounds;
  RSuperellipse? _cachedLensShape;
  Path? _cachedOutsidePath;

  final _strips = <bool, (Object, ui.Image)>{};
  bool _stripDisabled = false;

  bool _showLens;
  Rect _lensRect;
  double _magnify;
  int _contentVersion;
  double _dpr;

  RenderBox? get _resting => childForSlot(DockLensSlot.resting);
  RenderBox? get _active => childForSlot(DockLensSlot.active);

  @override
  Iterable<RenderBox> get children => [?_resting, ?_active];

  void update(
    bool showLens,
    Rect lensRect,
    double magnify,
    int contentVersion,
    double dpr,
  ) {
    final compositingChanged = showLens != _showLens;
    final stripInvalid = contentVersion != _contentVersion || dpr != _dpr;
    if (!compositingChanged &&
        lensRect == _lensRect &&
        magnify == _magnify &&
        !stripInvalid) {
      return;
    }
    _showLens = showLens;
    _lensRect = lensRect;
    _magnify = magnify;
    _contentVersion = contentVersion;
    _dpr = dpr;
    if (stripInvalid) _clearStrips();
    if (compositingChanged) markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _showLens && _active != null;

  @override
  double computeMinIntrinsicWidth(double height) =>
      _resting?.getMinIntrinsicWidth(height) ?? 0;

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _resting?.getMaxIntrinsicWidth(height) ?? 0;

  @override
  double computeMinIntrinsicHeight(double width) =>
      _resting?.getMinIntrinsicHeight(width) ?? 0;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      _resting?.getMaxIntrinsicHeight(width) ?? 0;

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      _resting?.getDryLayout(constraints) ?? constraints.smallest;

  @override
  void performLayout() {
    final resting = _resting;
    if (resting != null) {
      resting.layout(constraints, parentUsesSize: true);
      size = resting.size;
    } else {
      size = constraints.smallest;
    }
    _active?.layout(BoxConstraints.tight(size));
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      _resting?.hitTest(result, position: position) ?? false;

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    final resting = _resting;
    if (resting != null) visitor(resting);
  }

  void _clearStrips() {
    for (final (_, img) in _strips.values) {
      img.dispose();
    }
    _strips.clear();
    _stripDisabled = false;
  }

  void _clearLayers() {
    _outsideClip.layer = null;
    _insideClip.layer = null;
  }

  @override
  void detach() {
    _clearStrips();
    super.detach();
  }

  @override
  void dispose() {
    _clearLayers();
    _clearStrips();
    super.dispose();
  }

  (ui.Image, double)? _ensureStrip(bool resting, RenderBox child) {
    if (_stripDisabled || size.isEmpty) return null;
    final dpr = _dpr.clamp(1.0, 2.0);
    final key = (size, dpr, _contentVersion);
    if (_strips[resting] case (final k, final img) when k == key) {
      return (img, dpr);
    }
    _strips.remove(resting)?.$2.dispose();
    final layer = OffsetLayer();
    try {
      final ctx = PaintingContext(layer, Offset.zero & size);
      ctx.paintChild(child, Offset.zero);
      // Matches Flutter's RenderSnapshotWidget before calling toImageSync.
      // ignore: invalid_use_of_protected_member
      ctx.stopRecordingIfNeeded();
      if (!layer.supportsRasterization()) {
        _stripDisabled = true;
        return null;
      }
      final img = layer.toImageSync(Offset.zero & size, pixelRatio: dpr);
      _strips[resting] = (key, img);
      return (img, dpr);
    } finally {
      layer.dispose();
    }
  }

  void _drawStrip(Canvas canvas, ui.Image strip, double dpr, Offset offset) =>
      canvas.drawImageRect(
        strip,
        Rect.fromLTWH(
          0,
          0,
          math.min(strip.width.toDouble(), size.width * dpr),
          math.min(strip.height.toDouble(), size.height * dpr),
        ),
        offset & size,
        Paint()..filterQuality = FilterQuality.medium,
      );

  @override
  void paint(PaintingContext context, Offset offset) {
    final resting = _resting;
    final active = _active;
    final lens = _lensRect;
    if (size.isEmpty) {
      _clearLayers();
      return;
    }
    if (!_showLens || active == null || lens.width <= 0 || lens.height <= 0) {
      _clearLayers();
      if (resting != null) context.paintChild(resting, offset);
      return;
    }
    if (_cachedSize != size || _cachedLens != lens) {
      _cachedSize = size;
      _cachedLens = lens;
      final halfHeight = lens.height * 0.5;
      final lensShape = RSuperellipse.fromRectXY(lens, halfHeight, halfHeight);
      final outer = Rect.fromLTWH(
        -size.width,
        -size.height,
        size.width * 3,
        size.height * 3,
      );
      _cachedLensShape = lensShape;
      _cachedOuterBounds = outer;
      _cachedOutsidePath = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(outer)
        ..addRSuperellipse(lensShape);
    }
    if (resting != null) {
      final restingCaptured = _ensureStrip(true, resting);
      _outsideClip.layer = context.pushClipPath(
        needsCompositing,
        offset,
        _cachedOuterBounds!,
        _cachedOutsidePath!,
        (ctx, off) => restingCaptured != null
            ? _drawStrip(
                ctx.canvas,
                restingCaptured.$1,
                restingCaptured.$2,
                off,
              )
            : ctx.paintChild(resting, off),
        oldLayer: _outsideClip.layer,
      );
    } else {
      _outsideClip.layer = null;
    }

    final magnify = _magnify.clamp(1.0, 1.25);
    final captured = _ensureStrip(false, active);
    _insideClip.layer = context.pushClipRSuperellipse(
      needsCompositing,
      offset,
      lens,
      _cachedLensShape!,
      (innerContext, innerOffset) {
        if (captured != null) {
          final (strip, captureDpr) = captured;
          final canvas = innerContext.canvas;
          final pivot = innerOffset + lens.center;
          canvas.save();
          canvas.translate(pivot.dx, pivot.dy);
          canvas.scale(magnify, magnify);
          canvas.translate(-pivot.dx, -pivot.dy);
          _drawStrip(canvas, strip, captureDpr, innerOffset);
          canvas.restore();
          return;
        }
        innerContext.paintChild(active, innerOffset);
      },
      oldLayer: _insideClip.layer,
    );
  }
}

/// Resting selected capsule decoration (glass mode uses FlClash HCT accented
/// platter fading out into `LensGlass`; solid mode uses neutral elevation pill).
ShapeDecoration navLensDecoration(
  BuildContext context, {
  double lift = 0,
  double opacity = 1,
  bool? glass,
}) {
  final theme = ParfaitTheme.of(context);
  final dark = theme.isDark;
  final isGlass =
      glass ??
      (BottomBarStyleScope.floatingOf(context) &&
          LiquidGlassSurface.resolveEffectiveMode(context) !=
              GlassMaterialMode.none);
  final t = lift.clamp(0.0, 1.0);
  final alpha = opacity.clamp(0.0, 1.0);
  if (isGlass) {
    final platter = dockRestingPlatterColor(theme.colors);
    return ShapeDecoration(
      color: platter.withValues(alpha: platter.a * (1 - t) * alpha),
      shape: ParfaitShape.superellipse(ParfaitShape.pill),
    );
  }
  Color scaleAlpha(Color c) =>
      alpha >= 1 ? c : c.withValues(alpha: c.a * alpha);

  final resting = dark ? const Color(0x1AFFFFFF) : const Color(0x12000000);
  final restingRim = dark ? const Color(0x22FFFFFF) : const Color(0x14000000);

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
            color: const Color(0xFF000000)
                .withValues(alpha: (dark ? 0.32 : 0.12) * t * alpha),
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
    shape: ParfaitShape.superellipse(ParfaitShape.pill, side: side),
    shadows: shadows,
  );
}
