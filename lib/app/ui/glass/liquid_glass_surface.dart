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

/// Suppresses GPU translucency in a subtree during texture-snapshot captures
/// (`HomeBranchStack` outgoing branch `SnapshotWidget`) so snapshots never
/// capture black edges or stale backdrop passes. Hero `LiftableBar` flights
/// separately skip isolated `BackdropFilterLayer` capture in
/// `LiftableBar.captureFloatingIn`, falling back to composited screen bands.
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

/// Shared [BackdropGroup] host wrapping pages or shells that display floating
/// chrome capsules (`FuncBottomNav`, `DetailActionBar`, floating top-bar
/// clusters), batching sibling `standard` / `ultra` glass surfaces cleanly.
///
/// Holds one stable [BackdropKey] for its lifetime so parent rebuilds do not
/// invalidate backdrop grouping.
class LiquidGlassHost extends StatefulWidget {
  const LiquidGlassHost({super.key, required this.child});

  final Widget child;

  @override
  State<LiquidGlassHost> createState() => _LiquidGlassHostState();
}

class _LiquidGlassHostState extends State<LiquidGlassHost> {
  final BackdropKey _backdropKey = BackdropKey();

  @override
  Widget build(BuildContext context) =>
      BackdropGroup(backdropKey: _backdropKey, child: widget.child);
}

/// Cached `shaders/liquid_glass.frag` program loader for `GlassMaterialMode.ultra`.
class _LiquidGlassShaderCache {
  static ui.FragmentProgram? _program;
  static Future<ui.FragmentProgram?>? _loading;
  static bool _failed = false;

  static ui.FragmentProgram? get program => _program;

  static Future<ui.FragmentProgram?> ensureLoaded() {
    if (_program != null) return Future<ui.FragmentProgram?>.value(_program);
    if (_failed) return Future<ui.FragmentProgram?>.value(null);
    return _loading ??= ui.FragmentProgram.fromAsset(_liquidGlassShaderAsset)
        .then<ui.FragmentProgram?>((program) {
          _program = program;
          return program;
        })
        .catchError((Object _) {
          _failed = true;
          return null;
        });
  }
}

/// GPU-native zero-`toImageSync` floating chrome capsule (`M4`).
///
/// Strictly scoped to small floating chrome (`<= 12%` viewport area: dock
/// capsule, `DetailActionBar`, floating top-bar action clusters) — never used
/// on scrolling feed cards or modal dialogs.
///
/// Automatic downgrade chain (`ultra -> standard -> none`):
/// - `GlassMaterialMode.none` (default) or `reduceMotion` or
///   [LiquidGlassSuppressionScope]: opaque `SurfaceLevel.floating` with
///   `0` [BackdropFilterLayer]s and `0` `saveLayerClip`.
/// - `GlassMaterialMode.standard`: `ClipRSuperellipse` +
///   `BackdropFilter.grouped(filterConfig: ImageFilterConfig.blur(sigmaX: 10, sigmaY: 10, bounded: true))`
///   + adaptive high-saturation contrast backing (`0.76–0.78`) + `0.67dp`
///   specular rim.
/// - `GlassMaterialMode.ultra`: Impeller-only (`ui.ImageFilter.isShaderFilterSupported`)
///   `ImageFilter.compose(outer: ImageFilter.shader(...), inner: ImageFilter.blur(sigmaX: 6, sigmaY: 6, tileMode: TileMode.clamp))`
///   whose live physical screen `Rect` + `DPR` uniforms are updated inside a
///   lightweight [RenderProxyBox] during `paint()`. Automatically falls back to
///   `standard` on Skia / Windows / Linux / `flutter test` or while the shader
///   loads.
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

  /// Pre-compiles `shaders/liquid_glass.frag` off the interaction path when
  /// [GlassMaterialMode.ultra] is active.
  static Future<void> warmUpShader() async {
    if (!ui.ImageFilter.isShaderFilterSupported) return;
    await _LiquidGlassShaderCache.ensureLoaded();
  }

  /// Resolves the effective runtime tier after applying `reduceMotion`,
  /// [LiquidGlassSuppressionScope], and Impeller shader support checks.
  static GlassMaterialMode resolveEffectiveMode(
    BuildContext context, {
    GlassMaterialMode? modeOverride,
    bool? shaderFilterSupportedOverride,
  }) {
    final requested = modeOverride ?? GlassScope.of(context);
    if (requested == GlassMaterialMode.none) return GlassMaterialMode.none;
    if (MotionTokens.resolve(context, MotionTokens.chrome) == Duration.zero) {
      return GlassMaterialMode.none;
    }
    if (LiquidGlassSuppressionScope.isSuppressedOf(context)) {
      return GlassMaterialMode.none;
    }
    if (requested == GlassMaterialMode.ultra) {
      final supported =
          shaderFilterSupportedOverride ??
          ui.ImageFilter.isShaderFilterSupported;
      return supported ? GlassMaterialMode.ultra : GlassMaterialMode.standard;
    }
    return GlassMaterialMode.standard;
  }

  @override
  State<LiquidGlassSurface> createState() => _LiquidGlassSurfaceState();
}

class _LiquidGlassSurfaceState extends State<LiquidGlassSurface> {
  static const _standardBlur = ImageFilterConfig.blur(
    sigmaX: 10,
    sigmaY: 10,
    bounded: true,
  );

  final GlobalKey _childKey = GlobalKey();
  ui.FragmentProgram? _program = _LiquidGlassShaderCache.program;
  bool _loadingShader = false;

  void _maybeLoadShader(GlassMaterialMode effectiveMode) {
    if (effectiveMode != GlassMaterialMode.ultra ||
        _program != null ||
        _loadingShader) {
      return;
    }
    _loadingShader = true;
    unawaited(
      _LiquidGlassShaderCache.ensureLoaded().then((loaded) {
        _loadingShader = false;
        if (!mounted || loaded == null) return;
        setState(() => _program = loaded);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final dark = theme.isDark;
    final opaqueFill = widget.opaqueColor ?? colors.surfaces.floating;
    final resolvedShadows =
        widget.shadows ??
        (dark ? ParfaitElevation.floatingDark : ParfaitElevation.floatingLight);

    final effectiveMode = LiquidGlassSurface.resolveEffectiveMode(
      context,
      modeOverride: widget.modeOverride,
    );
    _maybeLoadShader(effectiveMode);

    final keyedChild = KeyedSubtree(key: _childKey, child: widget.child);
    final resolvedSide =
        widget.borderSide ??
        BorderSide(color: colors.specularBorder, width: 0.75);
    if (effectiveMode == GlassMaterialMode.none) {
      final Widget clipped = widget.clipBehavior == Clip.none
          ? keyedChild
          : ClipRSuperellipse(
              borderRadius: widget.borderRadius,
              clipBehavior: widget.clipBehavior,
              child: keyedChild,
            );
      Widget surface = DecoratedBox(
        decoration: ShapeDecoration(
          color: opaqueFill,
          shape: ParfaitShape.superellipse(widget.borderRadius),
        ),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: ShapeDecoration(
            shape: ParfaitShape.superellipse(
              widget.borderRadius,
              side: resolvedSide,
            ),
          ),
          child: clipped,
        ),
      );
      if (resolvedShadows.isNotEmpty) {
        surface = DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: widget.borderRadius,
            boxShadow: resolvedShadows,
          ),
          child: surface,
        );
      }
      return surface;
    }

    // Adaptive contrast backing preserves WCAG readability over bright white
    // or saturated Pixiv artwork while allowing blurred hue glow through.
    final glassFillAlpha = effectiveMode == GlassMaterialMode.ultra
        ? (dark ? 0.74 : 0.72)
        : (dark ? 0.78 : 0.76);
    final glassFill = opaqueFill.withValues(alpha: glassFillAlpha);

    final innerContent = DecoratedBox(
      decoration: ShapeDecoration(
        color: glassFill,
        shape: ParfaitShape.superellipse(widget.borderRadius),
      ),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: ParfaitShape.superellipse(
            widget.borderRadius,
            side: resolvedSide,
          ),
        ),
        child: keyedChild,
      ),
    );

    final Widget filtered;
    final program = _program;
    if (effectiveMode == GlassMaterialMode.ultra &&
        program != null &&
        ui.ImageFilter.isShaderFilterSupported) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final cornerRadius = math.max(
        widget.borderRadius.topLeft.x,
        widget.borderRadius.topLeft.y,
      );
      filtered = _LiquidGlassUltraBackdrop(
        program: program,
        cornerRadius: cornerRadius,
        devicePixelRatio: dpr,
        isDark: dark,
        backdropKey: BackdropGroup.of(context)?.backdropKey,
        child: innerContent,
      );
    } else {
      filtered = BackdropFilter.grouped(
        filterConfig: _standardBlur,
        child: innerContent,
      );
    }

    final Widget clippedGlass = ClipRSuperellipse(
      borderRadius: widget.borderRadius,
      clipBehavior: widget.clipBehavior,
      child: filtered,
    );
    if (resolvedShadows.isEmpty) return clippedGlass;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: widget.borderRadius,
        boxShadow: resolvedShadows,
      ),
      child: clippedGlass,
    );
  }
}

class _LiquidGlassUltraBackdrop extends SingleChildRenderObjectWidget {
  const _LiquidGlassUltraBackdrop({
    required this.program,
    required this.cornerRadius,
    required this.devicePixelRatio,
    required this.isDark,
    required this.backdropKey,
    required super.child,
  });

  final ui.FragmentProgram program;
  final double cornerRadius;
  final double devicePixelRatio;
  final bool isDark;
  final BackdropKey? backdropKey;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLiquidGlassUltraBackdrop(
        program: program,
        cornerRadius: cornerRadius,
        devicePixelRatio: devicePixelRatio,
        isDark: isDark,
        backdropKey: backdropKey,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderLiquidGlassUltraBackdrop renderObject,
  ) {
    renderObject
      ..program = program
      ..cornerRadius = cornerRadius
      ..devicePixelRatio = devicePixelRatio
      ..isDark = isDark
      ..backdropKey = backdropKey;
  }
}

/// Custom [RenderProxyBox] that writes the capsule's live physical-pixel screen
/// bounds and DPR into `shaders/liquid_glass.frag` on every `paint()` so
/// optical edge refraction tracks scroll-hide, keyboard lift, and dock drag
/// without widget rebuilds.
class _RenderLiquidGlassUltraBackdrop extends RenderProxyBox {
  _RenderLiquidGlassUltraBackdrop({
    required ui.FragmentProgram program,
    required double cornerRadius,
    required double devicePixelRatio,
    required bool isDark,
    required BackdropKey? backdropKey,
  }) : _program = program,
       _shader = program.fragmentShader(),
       _cornerRadius = cornerRadius,
       _devicePixelRatio = devicePixelRatio,
       _isDark = isDark,
       _backdropKey = backdropKey;

  static final ui.ImageFilter _innerBlur = ui.ImageFilter.blur(
    sigmaX: 6,
    sigmaY: 6,
    tileMode: ui.TileMode.clamp,
  );

  ui.FragmentProgram _program;
  ui.FragmentShader _shader;
  double _cornerRadius;
  double _devicePixelRatio;
  bool _isDark;
  BackdropKey? _backdropKey;
  ui.ImageFilter? _cachedFilter;
  (double, double, double, double, double, double, bool)? _cachedUniforms;

  set program(ui.FragmentProgram value) {
    if (identical(_program, value)) return;
    _program = value;
    _shader.dispose();
    _shader = value.fragmentShader();
    _cachedFilter = null;
    _cachedUniforms = null;
    markNeedsPaint();
  }

  set cornerRadius(double value) {
    if (_cornerRadius == value) return;
    _cornerRadius = value;
    markNeedsPaint();
  }

  set devicePixelRatio(double value) {
    if (_devicePixelRatio == value) return;
    _devicePixelRatio = value;
    markNeedsPaint();
  }

  set isDark(bool value) {
    if (_isDark == value) return;
    _isDark = value;
    markNeedsPaint();
  }

  set backdropKey(BackdropKey? value) {
    if (_backdropKey == value) return;
    _backdropKey = value;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  void paint(PaintingContext context, Offset offset) {
    final dpr = _devicePixelRatio > 0 ? _devicePixelRatio : 1.0;
    final globalTopLeft = localToGlobal(Offset.zero);
    // Snap uniforms to whole physical pixels so sub-pixel layout jitter does
    // not rebuild `ImageFilter.compose` on every frame.
    final physLeft = (globalTopLeft.dx * dpr).roundToDouble();
    final physTop = (globalTopLeft.dy * dpr).roundToDouble();
    final physWidth = math.max(1.0, (size.width * dpr).roundToDouble());
    final physHeight = math.max(1.0, (size.height * dpr).roundToDouble());
    final physRadius = math
        .min(_cornerRadius * dpr, math.min(physWidth, physHeight) * 0.5)
        .roundToDouble();

    final uniforms = (
      physLeft,
      physTop,
      physWidth,
      physHeight,
      physRadius,
      dpr,
      _isDark,
    );
    var composedFilter = _cachedFilter;
    if (composedFilter == null || _cachedUniforms != uniforms) {
      // Indices 0..1 are u_size (populated by Impeller ImageFilter.shader).
      _shader
        ..setFloat(2, physLeft)
        ..setFloat(3, physTop)
        ..setFloat(4, physWidth)
        ..setFloat(5, physHeight)
        ..setFloat(6, physRadius)
        ..setFloat(7, dpr)
        ..setFloat(8, _isDark ? 1.0 : 0.0);
      composedFilter = ui.ImageFilter.compose(
        outer: ui.ImageFilter.shader(_shader),
        inner: _innerBlur,
      );
      _cachedFilter = composedFilter;
      _cachedUniforms = uniforms;
    }

    final existing = layer is BackdropFilterLayer
        ? layer! as BackdropFilterLayer
        : null;
    final filterLayer = existing ?? BackdropFilterLayer();
    filterLayer
      ..filter = composedFilter
      ..blendMode = BlendMode.srcOver
      ..backdropKey = _backdropKey;
    layer = filterLayer;
    context.pushLayer(filterLayer, super.paint, offset);
  }

  @override
  void dispose() {
    _cachedFilter = null;
    _cachedUniforms = null;
    _shader.dispose();
    super.dispose();
  }
}
