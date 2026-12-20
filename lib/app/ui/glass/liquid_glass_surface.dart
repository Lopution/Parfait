import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../../core/settings/theme_appearance_settings.dart';
import '../../motion/motion_tokens.dart';
import '../../navigation/route_animation.dart';
import '../theme/glass_scope.dart';
import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';

const _liquidGlassShaderAsset = 'shaders/liquid_glass.frag';

/// Optical parameter bundle for single-pass [LiquidGlassSurface] rendering.
@immutable
class LiquidGlassOpticalStyle {
  const LiquidGlassOpticalStyle({
    required this.tint,
    required this.refractionDepthDp,
    required this.bevelDp,
    required this.blurRadiusDp,
    required this.saturation,
    required this.dispersionDp,
    required this.rimHighlight,
    required this.contrastBoost,
    required this.hairlineAlpha,
    this.brightness = 1.0,
  });

  /// Crystal-clear high-saturation floating dock glass (strong rim refraction
  /// and adaptive contrast thickening over clashing backgrounds).
  factory LiquidGlassOpticalStyle.dock({required bool dark}) => dark
      ? const LiquidGlassOpticalStyle(
          tint: Color(0x751B1B1F),
          refractionDepthDp: 38.0,
          bevelDp: 19.0,
          blurRadiusDp: 9.5,
          saturation: 1.95,
          dispersionDp: 1.8,
          rimHighlight: 0.34,
          contrastBoost: -0.38,
          hairlineAlpha: 0.18,
        )
      : const LiquidGlassOpticalStyle(
          tint: Color(0x8CF8F8FA),
          refractionDepthDp: 38.0,
          bevelDp: 19.0,
          blurRadiusDp: 9.5,
          saturation: 2.05,
          dispersionDp: 1.6,
          rimHighlight: 0.50,
          contrastBoost: 0.40,
          hairlineAlpha: 0.28,
        );

  /// Compact floating capsule glass (top-bar buttons, pills, search bars).
  factory LiquidGlassOpticalStyle.capsule({required bool dark}) => dark
      ? const LiquidGlassOpticalStyle(
          tint: Color(0x881C1C20),
          refractionDepthDp: 24.0,
          bevelDp: 14.0,
          blurRadiusDp: 8.5,
          saturation: 1.85,
          dispersionDp: 1.2,
          rimHighlight: 0.30,
          contrastBoost: -0.36,
          hairlineAlpha: 0.18,
        )
      : const LiquidGlassOpticalStyle(
          tint: Color(0x99F9F9FB),
          refractionDepthDp: 24.0,
          bevelDp: 14.0,
          blurRadiusDp: 8.5,
          saturation: 1.95,
          dispersionDp: 1.1,
          rimHighlight: 0.44,
          contrastBoost: 0.38,
          hairlineAlpha: 0.26,
        );

  /// Clear convex glass drop used by the lifted bottom-dock lens: negative
  /// refraction bends outward with crisp bezel RGB dispersion and zero fog.
  factory LiquidGlassOpticalStyle.raisedLens({
    required bool dark,
    double lift = 1.0,
  }) {
    final t = lift.clamp(0.0, 1.0);
    return LiquidGlassOpticalStyle(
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
    );
  }

  final Color tint;
  final double refractionDepthDp;
  final double bevelDp;
  final double blurRadiusDp;
  final double saturation;
  final double dispersionDp;
  final double rimHighlight;
  final double contrastBoost;
  final double hairlineAlpha;
  final double brightness;

  @override
  bool operator ==(Object other) =>
      other is LiquidGlassOpticalStyle &&
      tint == other.tint &&
      refractionDepthDp == other.refractionDepthDp &&
      bevelDp == other.bevelDp &&
      blurRadiusDp == other.blurRadiusDp &&
      saturation == other.saturation &&
      dispersionDp == other.dispersionDp &&
      rimHighlight == other.rimHighlight &&
      contrastBoost == other.contrastBoost &&
      hairlineAlpha == other.hairlineAlpha &&
      brightness == other.brightness;

  @override
  int get hashCode => Object.hash(
    tint,
    refractionDepthDp,
    bevelDp,
    blurRadiusDp,
    saturation,
    dispersionDp,
    rimHighlight,
    contrastBoost,
    hairlineAlpha,
    brightness,
  );
}

/// Live touch glow coordinates & strength passed directly to the glass shader.
@immutable
class LiquidGlassGlow {
  const LiquidGlassGlow({this.center = Offset.zero, this.strength = 0.0});

  static const none = LiquidGlassGlow();

  final Offset center;
  final double strength;

  @override
  bool operator ==(Object other) =>
      other is LiquidGlassGlow &&
      center == other.center &&
      strength == other.strength;

  @override
  int get hashCode => Object.hash(center, strength);
}

typedef _BackdropSpec = (
  bool,
  ui.FragmentProgram?,
  double,
  double,
  bool,
  BackdropKey?,
  (Size, EdgeInsets)?,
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
/// (single-pass `ImageFilter.shader` combining golden-angle blur, saturation,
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
  Route<dynamic>? _route;
  bool _routeTransitioning = false;

  void _syncRouteHold(BuildContext context) {
    final (nextAnim, nextRoute) = RouteAnimationScope.peekOf(context);
    if (!identical(nextAnim, _routeAnimation)) {
      _routeAnimation?.removeStatusListener(_onRouteStatus);
      _routeAnimation = nextAnim;
      nextAnim?.addStatusListener(_onRouteStatus);
    }
    _route = nextRoute;
    _routeTransitioning = _computeRouteTransitioning();
  }

  bool _computeRouteTransitioning() {
    final route = _route;
    if (route is ModalRoute<dynamic> && route.offstage) return true;
    final status = _routeAnimation?.status;
    return status == AnimationStatus.forward ||
        status == AnimationStatus.reverse;
  }

  void _onRouteStatus(AnimationStatus _) {
    final next = _computeRouteTransitioning();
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
    _route = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _syncRouteHold(context);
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
    // Defer fresh GPU backdrop allocation while this route itself is actively
    // pushing/popping or Hero-measuring; scrolling never flips this flag.
    final mode = _routeTransitioning ? GlassMaterialMode.none : resolvedMode;
    final isGlass = mode != GlassMaterialMode.none;
    _maybeLoadShader(mode);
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
    // When the single-pass optical shader is live, tint, contrast boost, and
    // specular rim paint directly inside the shader (avoid double-tinting).
    final fallbackFill = !isGlass
        ? (widget.cutoutShadow ? const Color(0x00000000) : opaque)
        : optical.tint.a <= 0.001
        ? const Color(0x00000000)
        : opaque.withValues(alpha: dark ? 0.68 : 0.72);
    final radius = math.max(
      widget.borderRadius.topLeft.x,
      widget.borderRadius.topLeft.y,
    );
    final scrollPosition = shaderActive
        ? Scrollable.maybeOf(context)?.position
        : null;
    final dpr = shaderActive ? MediaQuery.devicePixelRatioOf(context) : 1.0;
    final viewportKey = shaderActive
        ? (MediaQuery.sizeOf(context), MediaQuery.viewInsetsOf(context))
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

    final Widget surface = ClipRSuperellipse(
      borderRadius: widget.borderRadius,
      clipBehavior: isGlass && widget.clipBehavior == Clip.none
          ? Clip.antiAlias
          : widget.clipBehavior,
      child: _LiquidGlassBackdrop(
        scrollPosition: scrollPosition,
        glowListenable: shaderActive ? widget.glow : null,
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
    final rrect = borderRadius.toRRect(rect);
    final outer = rect.inflate(48);
    final clip = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(outer)
      ..addRRect(rrect);
    canvas.save();
    canvas.clipPath(clip);
    for (final s in shadows) {
      final paint = s.toPaint();
      canvas.drawRRect(rrect.shift(s.offset).inflate(s.spreadRadius), paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _CutoutShadowPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.shadows != shadows;
}

class _LiquidGlassBackdrop extends SingleChildRenderObjectWidget {
  const _LiquidGlassBackdrop({
    required this.spec,
    required this.scrollPosition,
    required this.glowListenable,
    required super.child,
  });
  final _BackdropSpec spec;
  final ScrollPosition? scrollPosition;
  final ValueListenable<LiquidGlassGlow>? glowListenable;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLiquidGlassBackdrop(spec, scrollPosition, glowListenable);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderLiquidGlassBackdrop renderObject,
  ) {
    renderObject
      ..spec = spec
      ..scrollPosition = scrollPosition
      ..glowListenable = glowListenable;
  }
}

class _RenderLiquidGlassBackdrop extends RenderProxyBox {
  _RenderLiquidGlassBackdrop(
    this._spec,
    this._scrollPosition,
    this._glowListenable,
  ) : _shader = _spec.$2?.fragmentShader();

  static final ui.ImageFilter _standardBlur = ui.ImageFilter.blur(
    sigmaX: 12,
    sigmaY: 12,
    tileMode: ui.TileMode.clamp,
  );

  _BackdropSpec _spec;
  ScrollPosition? _scrollPosition;
  ValueListenable<LiquidGlassGlow>? _glowListenable;
  ui.FragmentShader? _shader;
  ui.ImageFilter? _cachedFilter;
  Object? _cachedKey;

  set scrollPosition(ScrollPosition? next) {
    if (identical(_scrollPosition, next)) return;
    if (attached) _scrollPosition?.removeListener(markNeedsPaint);
    _scrollPosition = next;
    if (attached) _scrollPosition?.addListener(markNeedsPaint);
  }

  set glowListenable(ValueListenable<LiquidGlassGlow>? next) {
    if (identical(_glowListenable, next)) return;
    if (attached) _glowListenable?.removeListener(markNeedsPaint);
    _glowListenable = next;
    if (attached) _glowListenable?.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _scrollPosition?.addListener(markNeedsPaint);
    _glowListenable?.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _scrollPosition?.removeListener(markNeedsPaint);
    _glowListenable?.removeListener(markNeedsPaint);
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
    final tl = localToGlobal(Offset.zero);
    final l = (tl.dx * dpr).roundToDouble();
    final t = (tl.dy * dpr).roundToDouble();
    final w = math.max(1.0, (size.width * dpr).roundToDouble());
    final h = math.max(1.0, (size.height * dpr).roundToDouble());
    final r = math.min(_spec.$3 * dpr, math.min(w, h) * 0.5).roundToDouble();
    final style = _spec.$8;
    final glow = _glowListenable?.value ?? LiquidGlassGlow.none;
    final gx = (glow.center.dx * dpr).roundToDouble();
    final gy = (glow.center.dy * dpr).roundToDouble();
    final key = (l, t, w, h, r, dpr, _spec.$5, style, gx, gy, glow.strength);
    if (_cachedFilter != null && _cachedKey == key) return _cachedFilter!;
    // Slots 0..1 are u_size (auto-supplied by Impeller ImageFilter.shader).
    shader
      ..setFloat(2, l)
      ..setFloat(3, t)
      ..setFloat(4, w)
      ..setFloat(5, h)
      ..setFloat(6, r)
      ..setFloat(7, dpr)
      ..setFloat(8, _spec.$5 ? 1.0 : 0.0)
      ..setFloat(9, style.tint.r)
      ..setFloat(10, style.tint.g)
      ..setFloat(11, style.tint.b)
      ..setFloat(12, style.tint.a)
      ..setFloat(13, style.refractionDepthDp)
      ..setFloat(14, style.bevelDp)
      ..setFloat(15, style.blurRadiusDp)
      ..setFloat(16, style.saturation)
      ..setFloat(17, style.dispersionDp)
      ..setFloat(18, style.rimHighlight)
      ..setFloat(19, style.contrastBoost)
      ..setFloat(20, style.hairlineAlpha)
      ..setFloat(21, gx)
      ..setFloat(22, gy)
      ..setFloat(23, glow.strength.clamp(0.0, 1.0))
      ..setFloat(24, style.brightness);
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
    _scrollPosition?.removeListener(markNeedsPaint);
    _scrollPosition = null;
    _glowListenable?.removeListener(markNeedsPaint);
    _glowListenable = null;
    _cachedFilter = null;
    _cachedKey = null;
    _shader?.dispose();
    _shader = null;
    super.dispose();
  }
}
