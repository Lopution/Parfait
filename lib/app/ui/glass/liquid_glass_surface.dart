import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../../core/settings/theme_appearance_settings.dart';
import '../../motion/motion_tokens.dart';
import '../../motion/scroll_hide.dart';
import '../../navigation/route_animation.dart';
import '../theme/glass_scope.dart';
import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';

const _liquidGlassShaderAsset = 'shaders/liquid_glass.frag';

/// Live touch glow coordinates & strength passed directly to the glass shader.
typedef LiquidGlassGlow = ({Offset center, double strength});

/// Zero-intensity touch glow sentinel.
const LiquidGlassGlow kNoGlassGlow = (center: Offset.zero, strength: 0.0);

typedef _OpticalParams = ({
  Color tint,
  double refractionDepthDp,
  double bevelDp,
  double blurRadiusDp,
  double saturation,
  double dispersionDp,
  double rimHighlight,
  double contrastBoost,
  double hairlineAlpha,
  double brightness,
});

/// Optical parameter bundle for single-pass [LiquidGlassSurface] rendering.
@immutable
class LiquidGlassOpticalStyle {
  const LiquidGlassOpticalStyle._(this._p);

  /// Crystal-clear high-saturation floating dock glass (strong rim refraction
  /// and adaptive contrast thickening over clashing backgrounds).
  factory LiquidGlassOpticalStyle.dock({required bool dark}) =>
      LiquidGlassOpticalStyle._((
        tint: dark ? const Color(0x751B1B1F) : const Color(0x8CF8F8FA),
        refractionDepthDp: 38.0,
        bevelDp: 19.0,
        blurRadiusDp: 9.5,
        saturation: dark ? 1.95 : 2.05,
        dispersionDp: dark ? 1.8 : 1.6,
        rimHighlight: dark ? 0.34 : 0.50,
        contrastBoost: dark ? -0.38 : 0.40,
        hairlineAlpha: dark ? 0.18 : 0.28,
        brightness: 1.0,
      ));

  /// Compact floating capsule glass (top-bar buttons, pills, search bars).
  factory LiquidGlassOpticalStyle.capsule({required bool dark}) =>
      LiquidGlassOpticalStyle._((
        tint: dark ? const Color(0x881C1C20) : const Color(0x99F9F9FB),
        refractionDepthDp: 24.0,
        bevelDp: 14.0,
        blurRadiusDp: 8.5,
        saturation: dark ? 1.85 : 1.95,
        dispersionDp: dark ? 1.2 : 1.1,
        rimHighlight: dark ? 0.30 : 0.44,
        contrastBoost: dark ? -0.36 : 0.38,
        hairlineAlpha: dark ? 0.18 : 0.26,
        brightness: 1.0,
      ));

  /// Clear convex glass drop used by the lifted bottom-dock lens: negative
  /// refraction bends outward with crisp bezel RGB dispersion and zero fog.
  factory LiquidGlassOpticalStyle.raisedLens({
    required bool dark,
    double lift = 1.0,
  }) {
    final t = lift.clamp(0.0, 1.0);
    return LiquidGlassOpticalStyle._((
      tint: const Color(0x00000000),
      refractionDepthDp: -5.5 * t,
      bevelDp: 7.0,
      blurRadiusDp: 0.0,
      saturation: 1.0 + 0.12 * t,
      dispersionDp: 5.2 * t,
      rimHighlight: (dark ? 0.36 : 0.62) * t,
      contrastBoost: 0.0,
      hairlineAlpha: (dark ? 0.24 : 0.38) * t,
      brightness: dark ? 1.0 + 0.22 * t : 1.0,
    ));
  }

  final _OpticalParams _p;

  @override
  bool operator ==(Object other) =>
      other is LiquidGlassOpticalStyle && _p == other._p;

  @override
  int get hashCode => _p.hashCode;
}

typedef _BackdropSpec = (
  bool,
  ui.FragmentProgram?,
  double,
  double,
  bool,
  BackdropKey?,
  (Size, Size?, EdgeInsets)?,
  LiquidGlassOpticalStyle,
);

/// Suppresses GPU translucency in a subtree during texture-snapshot captures
/// (`HomeBranchStack` outgoing branch `SnapshotWidget`).
class LiquidGlassSuppressionScope extends InheritedWidget {
  const LiquidGlassSuppressionScope({
    super.key,
    required this.suppressed,
    required super.child,
  });

  final bool suppressed;

  static bool isSuppressedOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<LiquidGlassSuppressionScope>()
          ?.suppressed ??
      false;

  @override
  bool updateShouldNotify(LiquidGlassSuppressionScope oldWidget) =>
      oldWidget.suppressed != suppressed;
}

/// Shared [BackdropGroup] host batching sibling floating glass capsules.
class LiquidGlassHost extends StatefulWidget {
  const LiquidGlassHost({super.key, required this.child});
  final Widget child;

  @override
  State<LiquidGlassHost> createState() => _LiquidGlassHostState();
}

class _LiquidGlassHostState extends State<LiquidGlassHost> {
  final _backdropKey = BackdropKey();

  @override
  Widget build(BuildContext context) =>
      BackdropGroup(backdropKey: _backdropKey, child: widget.child);
}

/// GPU-native single-pass floating chrome capsule (`M4`).
///
/// Uses one unified [_LiquidGlassBackdrop] `RenderProxyBox` across `none`,
/// `standard` (`ImageFilter.blur` with shared `BackdropKey`), and `ultra`
/// (single-pass `ImageFilter.shader` combining dual-ring blur, saturation,
/// adaptive contrast, thick-rim superellipse refraction, dispersion, catchlight,
/// outer hairline, and touch glow) — zero nested `BackdropFilterLayer`s.
class LiquidGlassSurface extends StatefulWidget {
  const LiquidGlassSurface({
    super.key,
    required this.borderRadius,
    required this.child,
    this.opaqueColor,
    this.borderSide,
    this.shadows,
    this.modeOverride,
    this.opticalStyle,
    this.glow,
    this.repaint,
    this.cutoutShadow = false,
    this.clipBehavior = Clip.antiAlias,
  });

  final BorderRadius borderRadius;
  final Widget child;
  final Color? opaqueColor;
  final BorderSide? borderSide;
  final List<BoxShadow>? shadows;
  final GlassMaterialMode? modeOverride;
  final LiquidGlassOpticalStyle? opticalStyle;
  final ValueListenable<LiquidGlassGlow>? glow;

  /// Optional external animation signal (e.g. dock swell or overdrag pull)
  /// repaints transformed screen bounds across `RepaintBoundary` ancestors.
  final Listenable? repaint;

  /// When `true` (transparent raised lenses), casts [shadows] strictly outside
  /// the glass outline so shadows never tint the clear glass interior.
  final bool cutoutShadow;
  final Clip clipBehavior;

  static ui.FragmentProgram? _cachedProgram;
  static Future<ui.FragmentProgram?>? _programLoading;
  static bool _programFailed = false;

  static Future<ui.FragmentProgram?> _ensureProgram() {
    if (_cachedProgram != null || _programFailed) {
      return Future.value(_cachedProgram);
    }
    return _programLoading ??=
        ui.FragmentProgram.fromAsset(_liquidGlassShaderAsset).then(
          (p) => _cachedProgram = p,
          onError: (Object _) {
            _programFailed = true;
            return null;
          },
        );
  }

  /// Pre-compiles `shaders/liquid_glass.frag` off the interaction path.
  static Future<void> warmUpShader() async {
    if (ui.ImageFilter.isShaderFilterSupported) await _ensureProgram();
  }

  /// Resolves `ultra -> standard -> none` after suppression, `reduceMotion`
  /// (static `standard` frost), and Impeller shader capability checks.
  static GlassMaterialMode resolveEffectiveMode(
    BuildContext context, {
    GlassMaterialMode? modeOverride,
    bool? shaderFilterSupportedOverride,
  }) {
    final requested = modeOverride ?? GlassScope.of(context);
    if (requested == GlassMaterialMode.none ||
        LiquidGlassSuppressionScope.isSuppressedOf(context)) {
      return GlassMaterialMode.none;
    }
    if (MotionTokens.resolve(context, MotionTokens.chrome) == Duration.zero) {
      return GlassMaterialMode.standard;
    }
    if (requested == GlassMaterialMode.ultra &&
        (shaderFilterSupportedOverride ??
            ui.ImageFilter.isShaderFilterSupported)) {
      return GlassMaterialMode.ultra;
    }
    return GlassMaterialMode.standard;
  }

  @override
  State<LiquidGlassSurface> createState() => _LiquidGlassSurfaceState();
}

class _LiquidGlassSurfaceState extends State<LiquidGlassSurface> {
  ui.FragmentProgram? _program = LiquidGlassSurface._cachedProgram;
  bool _loadingShader = false;
  Animation<double>? _routeAnimation;
  bool _routeTransitioning = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextAnim = RouteAnimationScope.maybeAnimationOf(context);
    if (!identical(nextAnim, _routeAnimation)) {
      _routeAnimation?.removeStatusListener(_onRouteStatus);
      _routeAnimation = nextAnim;
      nextAnim?.addStatusListener(_onRouteStatus);
    }
    _routeTransitioning =
        nextAnim != null && nextAnim.status != AnimationStatus.completed;
  }

  void _onRouteStatus(AnimationStatus status) {
    final next = status != AnimationStatus.completed;
    if (next != _routeTransitioning && mounted) {
      setState(() => _routeTransitioning = next);
    }
  }

  void _maybeLoadShader(GlassMaterialMode mode) {
    if (mode != GlassMaterialMode.ultra || _program != null || _loadingShader) {
      return;
    }
    _loadingShader = true;
    unawaited(
      LiquidGlassSurface._ensureProgram().then((loaded) {
        _loadingShader = false;
        if (mounted && loaded != null) setState(() => _program = loaded);
      }),
    );
  }

  @override
  void dispose() {
    _routeAnimation?.removeStatusListener(_onRouteStatus);
    _routeAnimation = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final dark = theme.isDark;
    final opaque = widget.opaqueColor ?? colors.surfaces.floating;
    final shadows =
        widget.shadows ??
        (dark ? ParfaitElevation.floatingDark : ParfaitElevation.floatingLight);
    final resolvedMode = LiquidGlassSurface.resolveEffectiveMode(
      context,
      modeOverride: widget.modeOverride,
    );
    _maybeLoadShader(resolvedMode);
    // Defer fresh GPU backdrop allocation while this route itself is actively
    // pushing/popping or Hero-measuring; scrolling never flips this flag.
    final holdingGlass =
        _routeTransitioning && resolvedMode != GlassMaterialMode.none;
    final mode = holdingGlass ? GlassMaterialMode.none : resolvedMode;
    final isGlass = mode != GlassMaterialMode.none;
    final isUltra = mode == GlassMaterialMode.ultra;
    final program = isUltra && ui.ImageFilter.isShaderFilterSupported
        ? _program
        : null;
    final optical =
        widget.opticalStyle ?? LiquidGlassOpticalStyle.capsule(dark: dark);
    final shaderActive = isGlass && program != null;
    final side =
        widget.borderSide ??
        BorderSide(color: colors.specularBorder, width: 0.75);
    // When holding glass during route push/pop, keep a frosted-approximate
    // translucent tint so settling never snaps from 100% solid to glass.
    final fallbackFill = widget.cutoutShadow || optical._p.tint.a <= 0.001
        ? const Color(0x00000000)
        : holdingGlass
        ? opaque.withValues(alpha: dark ? 0.78 : 0.84)
        : isGlass
        ? opaque.withValues(alpha: dark ? 0.68 : 0.72)
        : opaque;
    final radius = math.max(
      widget.borderRadius.topLeft.x,
      widget.borderRadius.topLeft.y,
    );
    final scrollPosition = shaderActive
        ? Scrollable.maybeOf(context)?.position
        : null;
    final chromeMotion = shaderActive
        ? ScrollChromeMotionScope.maybeOf(context)
        : null;
    final dpr = shaderActive ? MediaQuery.devicePixelRatioOf(context) : 1.0;
    final viewportKey = shaderActive
        ? (
            MediaQuery.sizeOf(context),
            View.maybeOf(context)?.physicalSize,
            MediaQuery.viewInsetsOf(context),
          )
        : null;
    final backdropKey = isGlass && !shaderActive
        ? BackdropGroup.of(context)?.backdropKey
        : null;

    // Keep identical DecoratedBox wrappers mounted across none/standard/ultra
    // so shader load or route-transition settlement never remounts [child].
    final innerContent = DecoratedBox(
      decoration: ShapeDecoration(
        color: shaderActive ? const Color(0x00000000) : fallbackFill,
        shape: ParfaitShape.superellipse(widget.borderRadius),
      ),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: ParfaitShape.superellipse(
            widget.borderRadius,
            side: shaderActive ? BorderSide.none : side,
          ),
        ),
        child: widget.child,
      ),
    );

    final repaints = <Listenable>[
      if (shaderActive && scrollPosition != null) scrollPosition,
      if (shaderActive && widget.repaint != null) widget.repaint!,
      if (shaderActive && chromeMotion != null) chromeMotion,
    ];
    final Widget surface = ClipRSuperellipse(
      borderRadius: widget.borderRadius,
      clipBehavior: isGlass && widget.clipBehavior == Clip.none
          ? Clip.antiAlias
          : widget.clipBehavior,
      child: _LiquidGlassBackdrop(
        glowListenable: shaderActive ? widget.glow : null,
        repaints: repaints,
        spec: (
          isGlass,
          program,
          radius,
          dpr,
          dark,
          backdropKey,
          viewportKey,
          optical,
        ),
        child: innerContent,
      ),
    );

    if (shadows.isEmpty) return surface;
    if (widget.cutoutShadow) {
      return CustomPaint(
        painter: _CutoutShadowPainter(
          borderRadius: widget.borderRadius,
          shadows: shadows,
        ),
        child: surface,
      );
    }
    // Analytical RRect Gaussian blur fast path on Impeller (0 offscreen masks).
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: widget.borderRadius,
        boxShadow: shadows,
      ),
      child: surface,
    );
  }
}

class _CutoutShadowPainter extends CustomPainter {
  const _CutoutShadowPainter({
    required this.borderRadius,
    required this.shadows,
  });

  final BorderRadius borderRadius;
  final List<BoxShadow> shadows;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || shadows.isEmpty) return;
    final rect = Offset.zero & size;
    final shape = borderRadius.toRSuperellipse(rect);
    final clip = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(rect.inflate(48))
      ..addRSuperellipse(shape);
    canvas.save();
    canvas.clipPath(clip);
    for (final s in shadows) {
      canvas.drawRSuperellipse(
        shape.shift(s.offset).inflate(s.spreadRadius),
        s.toPaint(),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _CutoutShadowPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      !listEquals(oldDelegate.shadows, shadows);
}

class _LiquidGlassBackdrop extends SingleChildRenderObjectWidget {
  const _LiquidGlassBackdrop({
    required this.spec,
    required this.glowListenable,
    required this.repaints,
    required super.child,
  });
  final _BackdropSpec spec;
  final ValueListenable<LiquidGlassGlow>? glowListenable;
  final List<Listenable> repaints;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLiquidGlassBackdrop(spec, glowListenable, repaints);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderLiquidGlassBackdrop renderObject,
  ) {
    renderObject
      ..spec = spec
      ..glowListenable = glowListenable
      ..repaints = repaints;
  }
}

class _RenderLiquidGlassBackdrop extends RenderProxyBox {
  _RenderLiquidGlassBackdrop(this._spec, this._glowListenable, this._repaints)
    : _shader = _spec.$2?.fragmentShader();

  static final ui.ImageFilter _standardBlur = ui.ImageFilter.blur(
    sigmaX: 12,
    sigmaY: 12,
    tileMode: ui.TileMode.clamp,
  );

  _BackdropSpec _spec;
  ValueListenable<LiquidGlassGlow>? _glowListenable;
  List<Listenable> _repaints;
  ui.FragmentShader? _shader;
  ui.ImageFilter? _cachedFilter;
  Object? _cachedKey;

  set glowListenable(ValueListenable<LiquidGlassGlow>? next) {
    if (identical(_glowListenable, next)) return;
    if (attached) {
      _glowListenable?.removeListener(markNeedsPaint);
      next?.addListener(markNeedsPaint);
    }
    _glowListenable = next;
    markNeedsPaint();
  }

  set repaints(List<Listenable> next) {
    if (listEquals(_repaints, next)) return;
    if (attached) {
      for (final l in _repaints) {
        l.removeListener(markNeedsPaint);
      }
      for (final l in next) {
        l.addListener(markNeedsPaint);
      }
    }
    _repaints = next;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _glowListenable?.addListener(markNeedsPaint);
    for (final l in _repaints) {
      l.addListener(markNeedsPaint);
    }
  }

  @override
  void detach() {
    _glowListenable?.removeListener(markNeedsPaint);
    for (final l in _repaints) {
      l.removeListener(markNeedsPaint);
    }
    super.detach();
  }

  set spec(_BackdropSpec next) {
    if (_spec == next) return;
    if (_spec.$1 != next.$1) markNeedsCompositingBitsUpdate();
    if (!identical(_spec.$2, next.$2)) {
      _shader?.dispose();
      _shader = next.$2?.fragmentShader();
      _cachedFilter = null;
      _cachedKey = null;
    }
    _spec = next;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _spec.$1 && child != null;

  ui.ImageFilter _resolveShaderFilter(ui.FragmentShader shader) {
    final dpr = _spec.$4 > 0 ? _spec.$4 : 1.0;
    final rect = MatrixUtils.transformRect(
      getTransformTo(null),
      Offset.zero & size,
    );
    final l = (rect.left * dpr).roundToDouble();
    final t = (rect.top * dpr).roundToDouble();
    final w = math.max(1.0, (rect.width * dpr).roundToDouble());
    final h = math.max(1.0, (rect.height * dpr).roundToDouble());
    final sx = size.width > 0 ? rect.width / size.width : 1.0;
    final sy = size.height > 0 ? rect.height / size.height : 1.0;
    final r = math
        .min(_spec.$3 * math.min(sx, sy) * dpr, math.min(w, h) * 0.5)
        .roundToDouble();
    final physicalView = _spec.$7?.$2;
    final logicalView = _spec.$7?.$1 ?? Size.zero;
    final hasPhysical = physicalView != null && !physicalView.isEmpty;
    final vw = math.max(
      1.0,
      (hasPhysical ? physicalView.width : logicalView.width * dpr)
          .roundToDouble(),
    );
    final vh = math.max(
      1.0,
      (hasPhysical ? physicalView.height : logicalView.height * dpr)
          .roundToDouble(),
    );
    final style = _spec.$8._p;
    final glow = _glowListenable?.value ?? kNoGlassGlow;
    final gx = (glow.center.dx * sx * dpr).roundToDouble();
    final gy = (glow.center.dy * sy * dpr).roundToDouble();
    final signedGlow = glow.strength.clamp(0.0, 1.0) * (_spec.$5 ? 1.0 : -1.0);
    final key = (l, t, w, h, r, dpr, vw, vh, style, gx, gy, signedGlow);
    if (_cachedFilter != null && _cachedKey == key) return _cachedFilter!;
    // Slots 0..1 are u_size (auto-supplied by Impeller ImageFilter.shader).
    shader
      ..setFloat(2, l)
      ..setFloat(3, t)
      ..setFloat(4, w)
      ..setFloat(5, h)
      ..setFloat(6, r)
      ..setFloat(7, dpr)
      ..setFloat(8, vw)
      ..setFloat(9, vh)
      ..setFloat(10, style.tint.r)
      ..setFloat(11, style.tint.g)
      ..setFloat(12, style.tint.b)
      ..setFloat(13, style.tint.a)
      ..setFloat(14, style.refractionDepthDp)
      ..setFloat(15, style.bevelDp)
      ..setFloat(16, style.blurRadiusDp)
      ..setFloat(17, style.saturation)
      ..setFloat(18, style.dispersionDp)
      ..setFloat(19, style.rimHighlight)
      ..setFloat(20, style.contrastBoost)
      ..setFloat(21, style.hairlineAlpha)
      ..setFloat(22, gx)
      ..setFloat(23, gy)
      ..setFloat(24, signedGlow)
      ..setFloat(25, style.brightness);
    _cachedKey = key;
    return _cachedFilter = ui.ImageFilter.shader(shader);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_spec.$1 || child == null) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    assert(needsCompositing);
    final shader = _shader;
    final backdropLayer = layer is BackdropFilterLayer
        ? layer! as BackdropFilterLayer
        : BackdropFilterLayer();
    backdropLayer
      ..filter = shader == null ? _standardBlur : _resolveShaderFilter(shader)
      ..blendMode = BlendMode.srcOver
      ..backdropKey = shader == null ? _spec.$6 : null;
    layer = backdropLayer;
    context.pushLayer(backdropLayer, super.paint, offset);
  }

  @override
  void dispose() {
    _glowListenable?.removeListener(markNeedsPaint);
    for (final l in _repaints) {
      l.removeListener(markNeedsPaint);
    }
    _glowListenable = null;
    _repaints = const [];
    _cachedFilter = null;
    _cachedKey = null;
    _shader?.dispose();
    _shader = null;
    super.dispose();
  }
}
