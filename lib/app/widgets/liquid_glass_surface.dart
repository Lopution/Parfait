import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../core/settings/settings_enums.dart';
import '../motion/motion_tokens.dart';
import '../theme/func_semantic_tokens.dart';
import '../theme/func_tokens.dart';

/// Ambient appearance scope carrying user-selected glass material and bottom
/// bar floating preference down the widget tree without coupling leaf widgets
/// to Riverpod.
class LiquidGlassScope extends InheritedWidget {
  const LiquidGlassScope({
    super.key,
    required this.mode,
    required this.floatingBottomBar,
    required super.child,
  });

  final LiquidGlassMode mode;
  final bool floatingBottomBar;

  static LiquidGlassScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<LiquidGlassScope>();

  static LiquidGlassMode modeOf(BuildContext context) =>
      maybeOf(context)?.mode ?? LiquidGlassMode.liquid;

  static bool floatingBottomBarOf(BuildContext context) =>
      maybeOf(context)?.floatingBottomBar ?? true;

  @override
  bool updateShouldNotify(LiquidGlassScope oldWidget) =>
      mode != oldWidget.mode ||
      floatingBottomBar != oldWidget.floatingBottomBar;
}

/// Shared glass / elevated neutral capsule container used by floating mobile
/// chrome (`FuncBottomNav`, `DetailActionBar`).
///
/// Performance guarantees:
/// * Hardware separable mip-blurred `ui.ImageFilter.blur` (`TileMode.clamp`)
///   does the Gaussian blur pass once; on Impeller, [LiquidGlassMode.liquid]
///   composes our zero-loop 1-tap interior / 3-tap bevel optical refraction
///   shader over that blurred backdrop via `ui.ImageFilter.compose`.
/// * The native [ui.FragmentShader] and composed [ui.ImageFilter] are cached on
///   state, updated only when parameters change, and disposed cleanly on exit.
/// * Inner children sit inside a [RepaintBoundary] so sliding-lens and icon
///   animations never invalidate the outer backdrop/shadow layer.
class LiquidGlassSurface extends StatefulWidget {
  const LiquidGlassSurface({
    super.key,
    required this.child,
    this.mode,
    this.borderRadius = FuncShape.pill,
    this.shadows,
    this.elevated = true,
  });

  final Widget child;
  final LiquidGlassMode? mode;
  final BorderRadius borderRadius;
  final List<BoxShadow>? shadows;
  final bool elevated;

  static const _shaderAsset = 'shaders/parfait_liquid_glass.frag';
  static ui.FragmentProgram? _cachedProgram;
  static Future<ui.FragmentProgram?>? _loadingProgram;

  static Future<ui.FragmentProgram?> _ensureProgram() {
    if (_cachedProgram != null) return Future.value(_cachedProgram);
    return _loadingProgram ??= ui.FragmentProgram.fromAsset(_shaderAsset)
        .then<ui.FragmentProgram?>((program) {
          _cachedProgram = program;
          return program;
        })
        .catchError((Object _) => null);
  }

  @override
  State<LiquidGlassSurface> createState() => _LiquidGlassSurfaceState();
}

typedef _FilterCacheKey = ({
  LiquidGlassMode mode,
  int tintArgb,
  bool dark,
  bool docked,
  double dpr,
  bool hasProgram,
});

class _LiquidGlassSurfaceState extends State<LiquidGlassSurface> {
  ui.FragmentProgram? _program;
  ui.FragmentShader? _shader;
  ui.ImageFilter? _cachedFilter;
  _FilterCacheKey? _cachedKey;

  @override
  void initState() {
    super.initState();
    _program = LiquidGlassSurface._cachedProgram;
    if (_program == null && ui.ImageFilter.isShaderFilterSupported) {
      unawaited(_loadShader());
    }
  }

  @override
  void dispose() {
    _shader?.dispose();
    _shader = null;
    _cachedFilter = null;
    super.dispose();
  }

  Future<void> _loadShader() async {
    final loaded = await LiquidGlassSurface._ensureProgram();
    if (mounted && loaded != null && _program == null) {
      setState(() {
        _program = loaded;
        _cachedKey = null;
      });
    }
  }

  ui.ImageFilter _resolveFilter({
    required LiquidGlassMode mode,
    required Color tint,
    required bool dark,
    required bool docked,
    required double dpr,
  }) {
    final hasProgram =
        mode == LiquidGlassMode.liquid &&
        _program != null &&
        ui.ImageFilter.isShaderFilterSupported;
    final key = (
      mode: mode,
      tintArgb: tint.toARGB32(),
      dark: dark,
      docked: docked,
      dpr: dpr,
      hasProgram: hasProgram,
    );
    final existing = _cachedFilter;
    if (existing != null && _cachedKey == key) return existing;

    final blurSigma = mode == LiquidGlassMode.liquid ? 14.0 : 16.0;
    final blur = ui.ImageFilter.blur(
      sigmaX: blurSigma,
      sigmaY: blurSigma,
      tileMode: ui.TileMode.clamp,
    );

    if (hasProgram) {
      final shader = _shader ??= _program!.fragmentShader();
      // Indices 0..1 are uSize (auto-populated by ImageFilter.shader).
      shader
        ..setFloat(2, tint.r)
        ..setFloat(3, tint.g)
        ..setFloat(4, tint.b)
        ..setFloat(5, tint.a)
        ..setFloat(6, 18.0 * dpr) // uOptics.x: bevelPx
        ..setFloat(7, 11.0 * dpr) // uOptics.y: refractionPx
        ..setFloat(8, dark ? 0.30 : 0.34) // uOptics.z: rimIntensity
        ..setFloat(9, dark ? 1.45 : 1.55) // uOptics.w: saturation
        ..setFloat(10, dark ? 0.14 : 0.32) // uEdge.x: edgeDarken
        ..setFloat(11, 2.2 * dpr) // uEdge.y: dispersionPx
        ..setFloat(12, docked ? 1.0 : 0.0) // uEdge.z: docked
        ..setFloat(13, 0.0); // uEdge.w: reserved
      _cachedFilter = ui.ImageFilter.compose(
        outer: ui.ImageFilter.shader(shader),
        inner: blur,
      );
    } else {
      _cachedFilter = blur;
    }
    _cachedKey = key;
    return _cachedFilter!;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final tokens = FuncSemanticTokens.of(context);
    final dark = theme.brightness == Brightness.dark;
    final requestedMode = widget.mode ?? LiquidGlassScope.modeOf(context);
    final effectiveMode = MotionTokens.enabled(context)
        ? requestedMode
        : LiquidGlassMode.none;

    final isDocked = widget.borderRadius == BorderRadius.zero;
    final opaqueBase = dark
        ? colors.surfaceContainerHigh
        : colors.surfaceContainerLowest;
    final ShapeBorder shape = isDocked
        ? const RoundedRectangleBorder()
        : widget.borderRadius == FuncShape.pill
        ? const StadiumBorder()
        : RoundedSuperellipseBorder(borderRadius: widget.borderRadius);
    final isGlass = effectiveMode != LiquidGlassMode.none;
    final isLiquid = effectiveMode == LiquidGlassMode.liquid;

    // Airy crystal-clear glass tint matching FlClash's LiquidGlassStyle.pill:
    // clean neutral white in light mode and obsidian charcoal in dark mode so
    // gallery artwork glows cleanly behind without turning milky.
    final glassBase = dark ? colors.surfaceContainerHigh : colors.surface;
    final tintAlpha = switch (effectiveMode) {
      LiquidGlassMode.none => 1.0,
      LiquidGlassMode.frosted => dark ? 0.70 : 0.74,
      LiquidGlassMode.liquid => dark ? 0.56 : 0.62,
    };
    final tint = glassBase.withValues(alpha: tintAlpha);
    final usesLiveShader =
        isLiquid && _program != null && ui.ImageFilter.isShaderFilterSupported;

    // RepaintBoundary isolates inner animations (sliding lens, progress ring)
    // from triggering unnecessary backdrop filter / shadow repaints.
    Widget content = RepaintBoundary(
      child: Material(
        color: FuncTokens.transparent,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: widget.child,
      ),
    );

    if (isGlass) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final filter = _resolveFilter(
        mode: effectiveMode,
        tint: tint,
        dark: dark,
        docked: isDocked,
        dpr: dpr,
      );
      final filtered = BackdropFilter(
        filter: filter,
        child: usesLiveShader
            ? content
            : CustomPaint(
                foregroundPainter: _GlassRimPainter(
                  borderRadius: widget.borderRadius,
                  dark: dark,
                  liquid: isLiquid,
                  hairline: tokens.neutralHairline,
                ),
                child: DecoratedBox(
                  decoration: ShapeDecoration(color: tint, shape: shape),
                  child: content,
                ),
              ),
      );
      content = isDocked
          ? ClipRect(child: filtered)
          : ClipRRect(borderRadius: widget.borderRadius, child: filtered);
    } else if (isDocked) {
      content = DecoratedBox(
        decoration: BoxDecoration(
          color: opaqueBase,
          border: Border(top: BorderSide(color: tokens.neutralHairline)),
        ),
        child: content,
      );
    } else {
      final outlined = widget.borderRadius == FuncShape.pill
          ? StadiumBorder(side: BorderSide(color: tokens.neutralHairline))
          : RoundedSuperellipseBorder(
              borderRadius: widget.borderRadius,
              side: BorderSide(color: tokens.neutralHairline),
            );
      content = DecoratedBox(
        decoration: ShapeDecoration(color: opaqueBase, shape: outlined),
        child: content,
      );
    }

    if (!widget.elevated) return content;
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: shape,
        shadows: widget.shadows ?? tokens.layerLift,
      ),
      child: content,
    );
  }
}

/// Paints a razor-thin perimeter specular rim + outer neutral hairline when
/// running on the Skia fallback path (without any milky vertical gradient wash
/// across the glass interior, keeping interior clarity matching FlClash).
class _GlassRimPainter extends CustomPainter {
  const _GlassRimPainter({
    required this.borderRadius,
    required this.dark,
    required this.liquid,
    required this.hairline,
  });

  final BorderRadius borderRadius;
  final bool dark;
  final bool liquid;
  final Color hairline;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    if (borderRadius == BorderRadius.zero) {
      canvas.drawLine(
        const Offset(0, 0.5),
        Offset(size.width, 0.5),
        Paint()
          ..color = hairline
          ..strokeWidth = 1.0,
      );
      return;
    }

    final outerRRect = borderRadius.toRRect(rect).deflate(0.35);
    final innerRRect = borderRadius.toRRect(rect).deflate(1.1);

    // Whisper-thin outer edge definition so floating glass stays distinct on
    // pure-white paper cards and pure-black OLED backgrounds.
    canvas.drawRRect(
      outerRRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.75
        ..color = dark
            ? Color.from(alpha: 0.14, red: 1, green: 1, blue: 1)
            : hairline,
    );

    // Crisp perimeter-only specular highlight (bright top/bottom, transparent sides).
    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = liquid ? 1.1 : 0.85
      ..shader = ui.Gradient.linear(
        Offset(0, rect.top),
        Offset(0, rect.bottom),
        [
          Color.from(
            alpha: dark ? (liquid ? 0.28 : 0.16) : (liquid ? 0.82 : 0.55),
            red: 1,
            green: 1,
            blue: 1,
          ),
          FuncTokens.transparent,
          Color.from(
            alpha: dark ? (liquid ? 0.12 : 0.06) : (liquid ? 0.40 : 0.20),
            red: 1,
            green: 1,
            blue: 1,
          ),
        ],
        const [0.0, 0.5, 1.0],
      );
    canvas.drawRRect(innerRRect, rimPaint);
  }

  @override
  bool shouldRepaint(covariant _GlassRimPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.dark != dark ||
      oldDelegate.liquid != liquid ||
      oldDelegate.hairline != hairline;
}
