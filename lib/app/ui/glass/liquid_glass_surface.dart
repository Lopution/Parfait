import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../../core/settings/theme_appearance_settings.dart';
import '../../navigation/route_animation.dart';
import '../theme/glass_scope.dart';
import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import 'liquid_glass_capture.dart';

export 'liquid_glass_capture.dart'
    show LiquidGlassHost, LiquidGlassPaneLayer, LiquidGlassProgram;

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

/// GPU-native floating chrome capsule (`M4`).
///
/// Supports two clean tiers with **zero** `BackdropFilterLayer` readback:
/// - [GlassMaterialMode.none]: opaque lifted surface (`0` glass layers).
/// - [GlassMaterialMode.standard]: local-downsampled backdrop capture managed by
///   [LiquidGlassHost] + single-pass optical refraction/specular fragment shader
///   ([LiquidGlassPaneLayer]).
///
/// Route-only transition holding defers live backdrop capture while the
/// enclosing [FuncPage] route is pushing/popping or Hero-measuring, while
/// keeping scrolling 100% live and continuous.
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

  /// Resolves `standard -> none` after suppression checks.
  static GlassMaterialMode resolveEffectiveMode(
    BuildContext context, {
    GlassMaterialMode? modeOverride,
  }) {
    final requested = modeOverride ?? GlassScope.of(context);
    if (requested == GlassMaterialMode.none ||
        LiquidGlassSuppressionScope.isSuppressedOf(context)) {
      return GlassMaterialMode.none;
    }
    return GlassMaterialMode.standard;
  }

  @override
  State<LiquidGlassSurface> createState() => _LiquidGlassSurfaceState();
}

class _LiquidGlassSurfaceState extends State<LiquidGlassSurface> {
  static const double _blurSigma = 8.5;
  static const double _refractionDepth = 13.0;
  static const double _bevelWidth = 13.0;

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

  @override
  void dispose() {
    _routeAnimation?.removeStatusListener(_onRouteStatus);
    _routeAnimation = null;
    super.dispose();
  }

  double _resolvedCornerRadius() {
    final r = widget.borderRadius;
    return math.max(
      math.max(r.topLeft.x, r.topRight.x),
      math.max(r.bottomLeft.x, r.bottomRight.x),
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
    final resolvedMode = LiquidGlassSurface.resolveEffectiveMode(
      context,
      modeOverride: widget.modeOverride,
    );
    // Defer live backdrop capture while this route itself is pushing/popping or
    // Hero-measuring; scrolling never flips this flag.
    final holdingGlass =
        _routeTransitioning && resolvedMode != GlassMaterialMode.none;
    final isGlass = !holdingGlass && resolvedMode != GlassMaterialMode.none;
    if (isGlass && LiquidGlassProgram.current == null) {
      unawaited(LiquidGlassProgram.warmUp());
    }

    final side =
        widget.borderSide ??
        BorderSide(color: colors.specularBorder, width: 0.75);
    // Optical glass mode paints translucent tint + specular hairline directly
    // in LiquidGlassPaneLayer; non-glass and route-holding modes paint them via
    // DecoratedBox with identical widget depth so child never remounts.
    final glassTint = opaque.withValues(alpha: dark ? 0.50 : 0.52);
    final boxFill = isGlass
        ? const Color(0x00000000)
        : holdingGlass
        ? opaque.withValues(alpha: dark ? 0.78 : 0.84)
        : opaque;
    final boxSide = isGlass ? BorderSide.none : side;

    final innerContent = DecoratedBox(
      decoration: ShapeDecoration(
        color: boxFill,
        shape: ParfaitShape.superellipse(widget.borderRadius),
      ),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: ParfaitShape.superellipse(widget.borderRadius, side: boxSide),
        ),
        child: widget.child,
      ),
    );

    final Widget surface = ClipRSuperellipse(
      borderRadius: widget.borderRadius,
      clipBehavior: isGlass && widget.clipBehavior == Clip.none
          ? Clip.antiAlias
          : widget.clipBehavior,
      child: _LiquidGlassPane(
        isGlass: isGlass,
        cornerRadius: _resolvedCornerRadius(),
        tintColor: glassTint,
        rimColor: side == BorderSide.none
            ? const Color(0x00000000)
            : side.color,
        rimWidth: side == BorderSide.none ? 0.0 : side.width,
        isDark: dark,
        blurSigma: _blurSigma,
        refractionDepth: _refractionDepth,
        bevelWidth: _bevelWidth,
        child: innerContent,
      ),
    );

    final Widget body = shadows.isEmpty
        ? surface
        // Analytical RRect Gaussian blur fast path on Impeller (0 offscreen masks).
        : DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: widget.borderRadius,
              boxShadow: shadows,
            ),
            child: surface,
          );

    return LiquidGlassSurfaceGroup(isGlass: isGlass, child: body);
  }
}

class _LiquidGlassPane extends SingleChildRenderObjectWidget {
  const _LiquidGlassPane({
    required this.isGlass,
    required this.cornerRadius,
    required this.tintColor,
    required this.rimColor,
    required this.rimWidth,
    required this.isDark,
    required this.blurSigma,
    required this.refractionDepth,
    required this.bevelWidth,
    required super.child,
  });

  final bool isGlass;
  final double cornerRadius;
  final Color tintColor;
  final Color rimColor;
  final double rimWidth;
  final bool isDark;
  final double blurSigma;
  final double refractionDepth;
  final double bevelWidth;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLiquidGlassPane(
        isGlass: isGlass,
        cornerRadius: cornerRadius,
        tintColor: tintColor,
        rimColor: rimColor,
        rimWidth: rimWidth,
        isDark: isDark,
        blurSigma: blurSigma,
        refractionDepth: refractionDepth,
        bevelWidth: bevelWidth,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderLiquidGlassPane renderObject,
  ) {
    renderObject.update(
      isGlass: isGlass,
      cornerRadius: cornerRadius,
      tintColor: tintColor,
      rimColor: rimColor,
      rimWidth: rimWidth,
      isDark: isDark,
      blurSigma: blurSigma,
      refractionDepth: refractionDepth,
      bevelWidth: bevelWidth,
    );
  }
}

class _RenderLiquidGlassPane extends RenderProxyBox {
  _RenderLiquidGlassPane({
    required bool isGlass,
    required double cornerRadius,
    required Color tintColor,
    required Color rimColor,
    required double rimWidth,
    required bool isDark,
    required double blurSigma,
    required double refractionDepth,
    required double bevelWidth,
  }) : _isGlass = isGlass,
       _cornerRadius = cornerRadius,
       _tintColor = tintColor,
       _rimColor = rimColor,
       _rimWidth = rimWidth,
       _isDark = isDark,
       _blurSigma = blurSigma,
       _refractionDepth = refractionDepth,
       _bevelWidth = bevelWidth;

  bool _isGlass;
  double _cornerRadius;
  Color _tintColor;
  Color _rimColor;
  double _rimWidth;
  bool _isDark;
  double _blurSigma;
  double _refractionDepth;
  double _bevelWidth;
  bool _listeningForProgram = false;

  void _syncProgramListener() {
    final want = attached && _isGlass && LiquidGlassProgram.current == null;
    if (want == _listeningForProgram) return;
    _listeningForProgram = want;
    if (want) {
      LiquidGlassProgram.addListener(_onProgramReady);
    } else {
      LiquidGlassProgram.removeListener(_onProgramReady);
    }
  }

  void _onProgramReady() {
    _syncProgramListener();
    if (attached && _isGlass) markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _syncProgramListener();
  }

  @override
  void detach() {
    if (_listeningForProgram) {
      _listeningForProgram = false;
      LiquidGlassProgram.removeListener(_onProgramReady);
    }
    super.detach();
  }

  @override
  void dispose() {
    if (_listeningForProgram) {
      _listeningForProgram = false;
      LiquidGlassProgram.removeListener(_onProgramReady);
    }
    super.dispose();
  }

  void update({
    required bool isGlass,
    required double cornerRadius,
    required Color tintColor,
    required Color rimColor,
    required double rimWidth,
    required bool isDark,
    required double blurSigma,
    required double refractionDepth,
    required double bevelWidth,
  }) {
    if (_isGlass == isGlass &&
        _cornerRadius == cornerRadius &&
        _tintColor == tintColor &&
        _rimColor == rimColor &&
        _rimWidth == rimWidth &&
        _isDark == isDark &&
        _blurSigma == blurSigma &&
        _refractionDepth == refractionDepth &&
        _bevelWidth == bevelWidth) {
      return;
    }
    if (_isGlass != isGlass) markNeedsCompositingBitsUpdate();
    _isGlass = isGlass;
    _cornerRadius = cornerRadius;
    _tintColor = tintColor;
    _rimColor = rimColor;
    _rimWidth = rimWidth;
    _isDark = isDark;
    _blurSigma = blurSigma;
    _refractionDepth = refractionDepth;
    _bevelWidth = bevelWidth;
    _syncProgramListener();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _isGlass && child != null;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_isGlass || child == null) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    assert(needsCompositing);
    final paneLayer = layer is LiquidGlassPaneLayer
        ? layer! as LiquidGlassPaneLayer
        : LiquidGlassPaneLayer();
    paneLayer.configure(
      offset: offset,
      size: size,
      cornerRadius: _cornerRadius,
      tintColor: _tintColor,
      rimColor: _rimColor,
      rimWidth: _rimWidth,
      isDark: _isDark,
      blurSigma: _blurSigma,
      refractionDepth: _refractionDepth,
      bevelWidth: _bevelWidth,
      shaderProgram: LiquidGlassProgram.current,
    );
    layer = paneLayer;
    context.pushLayer(paneLayer, super.paint, offset);
  }
}
