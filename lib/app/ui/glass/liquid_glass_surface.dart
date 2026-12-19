import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../../core/settings/theme_appearance_settings.dart';
import '../../motion/motion_tokens.dart';
import '../theme/glass_scope.dart';
import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';

const _liquidGlassShaderAsset = 'shaders/liquid_glass.frag';

typedef _BackdropSpec = (
  bool,
  ui.FragmentProgram?,
  double,
  double,
  bool,
  BackdropKey?,
  (Size, EdgeInsets)?,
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

/// GPU-native zero-`toImageSync` floating chrome capsule (`M4`).
///
/// Uses one unified [_LiquidGlassBackdrop] `RenderProxyBox` across `none`,
/// `standard`, and `ultra` so mode transitions never reparent children.
class LiquidGlassSurface extends StatefulWidget {
  const LiquidGlassSurface({
    super.key,
    required this.borderRadius,
    required this.child,
    this.opaqueColor,
    this.borderSide,
    this.shadows,
    this.modeOverride,
    this.clipBehavior = Clip.antiAlias,
  });

  final BorderRadius borderRadius;
  final Widget child;
  final Color? opaqueColor;
  final BorderSide? borderSide;
  final List<BoxShadow>? shadows;
  final GlassMaterialMode? modeOverride;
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

  /// Resolves `ultra -> standard -> none` after suppression, covered-route,
  /// `reduceMotion` (static `standard` frost), and shader capability checks.
  static GlassMaterialMode resolveEffectiveMode(
    BuildContext context, {
    GlassMaterialMode? modeOverride,
    bool? shaderFilterSupportedOverride,
  }) {
    final requested = modeOverride ?? GlassScope.of(context);
    if (requested == GlassMaterialMode.none ||
        LiquidGlassSuppressionScope.isSuppressedOf(context) ||
        ModalRoute.isCurrentOf(context) == false) {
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
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final dark = theme.isDark;
    final opaque = widget.opaqueColor ?? colors.surfaces.floating;
    final shadows =
        widget.shadows ??
        (dark ? ParfaitElevation.floatingDark : ParfaitElevation.floatingLight);
    final mode = LiquidGlassSurface.resolveEffectiveMode(
      context,
      modeOverride: widget.modeOverride,
    );
    final isGlass = mode != GlassMaterialMode.none;
    _maybeLoadShader(mode);
    final isUltra = mode == GlassMaterialMode.ultra;
    final program = isUltra && ui.ImageFilter.isShaderFilterSupported
        ? _program
        : null;
    final side =
        widget.borderSide ??
        BorderSide(color: colors.specularBorder, width: 0.75);
    final fill = !isGlass
        ? opaque
        : opaque.withValues(
            alpha: isUltra ? (dark ? 0.74 : 0.72) : (dark ? 0.78 : 0.76),
          );
    final radius = math.max(
      widget.borderRadius.topLeft.x,
      widget.borderRadius.topLeft.y,
    );
    final surface = ClipRSuperellipse(
      borderRadius: widget.borderRadius,
      clipBehavior: isGlass && widget.clipBehavior == Clip.none
          ? Clip.antiAlias
          : widget.clipBehavior,
      child: _LiquidGlassBackdrop(
        spec: (
          isGlass,
          program,
          radius,
          program != null ? MediaQuery.devicePixelRatioOf(context) : 1.0,
          dark,
          isGlass ? BackdropGroup.of(context)?.backdropKey : null,
          isGlass && program != null
              ? (MediaQuery.sizeOf(context), MediaQuery.viewInsetsOf(context))
              : null,
        ),
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: fill,
            shape: ParfaitShape.superellipse(widget.borderRadius),
          ),
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: ShapeDecoration(
              shape: ParfaitShape.superellipse(widget.borderRadius, side: side),
            ),
            child: widget.child,
          ),
        ),
      ),
    );
    return shadows.isEmpty
        ? surface
        : DecoratedBox(
            decoration: ShapeDecoration(
              shape: ParfaitShape.superellipse(widget.borderRadius),
              shadows: shadows,
            ),
            child: surface,
          );
  }
}

class _LiquidGlassBackdrop extends SingleChildRenderObjectWidget {
  const _LiquidGlassBackdrop({required this.spec, required super.child});
  final _BackdropSpec spec;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLiquidGlassBackdrop(spec);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderLiquidGlassBackdrop renderObject,
  ) => renderObject.spec = spec;
}

class _RenderLiquidGlassBackdrop extends RenderProxyBox {
  _RenderLiquidGlassBackdrop(this._spec) : _shader = _spec.$2?.fragmentShader();

  static ui.ImageFilter _clampBlur(double sigma) => ui.ImageFilter.blur(
    sigmaX: sigma,
    sigmaY: sigma,
    tileMode: ui.TileMode.clamp,
  );
  static final _standardBlur = _clampBlur(12);
  static final _ultraInnerBlur = _clampBlur(10);

  _BackdropSpec _spec;
  ui.FragmentShader? _shader;
  ui.ImageFilter? _cachedFilter;
  (double, double, double, double, double, double, bool)? _cachedUniforms;

  set spec(_BackdropSpec next) {
    if (_spec == next) return;
    if (_spec.$1 != next.$1) markNeedsCompositingBitsUpdate();
    if (!identical(_spec.$2, next.$2)) {
      _shader?.dispose();
      _shader = next.$2?.fragmentShader();
      _cachedFilter = null;
      _cachedUniforms = null;
    }
    _spec = next;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _spec.$1 && child != null;

  ui.ImageFilter _resolveFilter() {
    final shader = _shader;
    if (shader == null) return _standardBlur;
    final dpr = _spec.$4 > 0 ? _spec.$4 : 1.0;
    final tl = localToGlobal(Offset.zero);
    final l = (tl.dx * dpr).roundToDouble();
    final t = (tl.dy * dpr).roundToDouble();
    final w = math.max(1.0, (size.width * dpr).roundToDouble());
    final h = math.max(1.0, (size.height * dpr).roundToDouble());
    final r = math.min(_spec.$3 * dpr, math.min(w, h) * 0.5).roundToDouble();
    final u = (l, t, w, h, r, dpr, _spec.$5);
    if (_cachedFilter != null && _cachedUniforms == u) return _cachedFilter!;
    // Slots 0..1 are u_size (auto-supplied by Impeller ImageFilter.shader).
    shader
      ..setFloat(2, l)
      ..setFloat(3, t)
      ..setFloat(4, w)
      ..setFloat(5, h)
      ..setFloat(6, r)
      ..setFloat(7, dpr)
      ..setFloat(8, _spec.$5 ? 1.0 : 0.0);
    _cachedUniforms = u;
    return _cachedFilter = ui.ImageFilter.compose(
      outer: ui.ImageFilter.shader(shader),
      inner: _ultraInnerBlur,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_spec.$1 || child == null) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    assert(needsCompositing);
    final filterLayer = layer is BackdropFilterLayer
        ? layer! as BackdropFilterLayer
        : BackdropFilterLayer();
    filterLayer
      ..filter = _resolveFilter()
      ..blendMode = BlendMode.srcOver
      ..backdropKey = _spec.$6;
    layer = filterLayer;
    context.pushLayer(filterLayer, super.paint, offset);
  }

  @override
  void dispose() {
    _cachedFilter = null;
    _cachedUniforms = null;
    _shader?.dispose();
    _shader = null;
    super.dispose();
  }
}
