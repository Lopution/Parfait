import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../../core/platform/app_root_pipeline_owner.dart';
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
/// `standard`, and `ultra` so mode/motion transitions never reparent children.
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

  static bool? _debugMotionOverride;
  static final Set<VoidCallback> _debugMotionListeners = {};

  /// Optional test hook overriding [AppRootPipelineOwner.isMotionActive].
  @visibleForTesting
  static void setDebugMotionOverride(bool? value) {
    if (_debugMotionOverride == value) return;
    _debugMotionOverride = value;
    for (final l in _debugMotionListeners.toList(growable: false)) {
      if (_debugMotionListeners.contains(l)) l();
    }
  }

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

  /// Resolves `ultra -> standard -> none` after `reduceMotion`, suppression,
  /// covered-route, and Impeller shader-filter capability checks.
  static GlassMaterialMode resolveEffectiveMode(
    BuildContext context, {
    GlassMaterialMode? modeOverride,
    bool? shaderFilterSupportedOverride,
  }) {
    final requested = modeOverride ?? GlassScope.of(context);
    if (requested == GlassMaterialMode.none ||
        MotionTokens.resolve(context, MotionTokens.chrome) == Duration.zero ||
        LiquidGlassSuppressionScope.isSuppressedOf(context) ||
        ModalRoute.isCurrentOf(context) == false) {
      return GlassMaterialMode.none;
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
  static const _sheenStops = [0.0, 0.45, 1.0];
  static const _darkSheenColors = [
    Color(0x1CFFFFFF),
    Color(0x00FFFFFF),
    Color(0x0AFFFFFF),
  ];
  static const _lightSheenColors = [
    Color(0x3DFFFFFF),
    Color(0x00FFFFFF),
    Color(0x14FFFFFF),
  ];

  ui.FragmentProgram? _program = LiquidGlassSurface._cachedProgram;
  bool _loadingShader = false;
  bool _moving = false;
  bool _watchingMotion = false;

  bool get _motionNow =>
      LiquidGlassSurface._debugMotionOverride ??
      AppRootPipelineOwner.isMotionActive;

  void _syncMotionWatch(bool active) {
    if (_watchingMotion == active) return;
    _watchingMotion = active;
    _moving = active && _motionNow;
    (active
        ? AppRootPipelineOwner.addMotionListener
        : AppRootPipelineOwner.removeMotionListener)(_onMotionChanged);
    active
        ? LiquidGlassSurface._debugMotionListeners.add(_onMotionChanged)
        : LiquidGlassSurface._debugMotionListeners.remove(_onMotionChanged);
  }

  void _onMotionChanged() {
    final next = _motionNow;
    if (next != _moving && mounted) setState(() => _moving = next);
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
    _syncMotionWatch(false);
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
    final mode = LiquidGlassSurface.resolveEffectiveMode(
      context,
      modeOverride: widget.modeOverride,
    );
    final isGlass = mode != GlassMaterialMode.none;
    _syncMotionWatch(isGlass);
    _maybeLoadShader(mode);
    final isUltra = mode == GlassMaterialMode.ultra;
    final enabled = isGlass && !_moving;
    final program = isUltra && ui.ImageFilter.isShaderFilterSupported
        ? _program
        : null;
    final side =
        widget.borderSide ??
        BorderSide(color: colors.specularBorder, width: 0.75);
    final fill = !isGlass
        ? opaque
        : opaque.withValues(
            alpha: _moving
                ? (dark ? 0.90 : 0.88)
                : isUltra
                ? (dark ? 0.74 : 0.72)
                : (dark ? 0.78 : 0.76),
          );
    // Standard keeps sheen off at both rest and motion; ultra uses its optical
    // Fresnel shader at rest and static sheen only while paused or loading.
    final sheen = isUltra && (_moving || program == null);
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
          enabled,
          program,
          radius,
          program != null ? MediaQuery.devicePixelRatioOf(context) : 1.0,
          dark,
          enabled ? BackdropGroup.of(context)?.backdropKey : null,
          enabled && program != null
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
              gradient: sheen
                  ? LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: dark ? _darkSheenColors : _lightSheenColors,
                      stops: _sheenStops,
                    )
                  : null,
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
            decoration: BoxDecoration(
              borderRadius: widget.borderRadius,
              boxShadow: shadows,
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
  static final _standardBlur = _clampBlur(10);
  static final _ultraInnerBlur = _clampBlur(5);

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
