import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../../core/settings/theme_appearance_settings.dart';
import '../../navigation/route_animation.dart';
import '../theme/glass_scope.dart';
import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';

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

/// GPU-native floating chrome capsule (`M4`).
///
/// Supports two clean tiers:
/// - [GlassMaterialMode.none]: opaque lifted surface with `0` `BackdropFilterLayer`.
/// - [GlassMaterialMode.standard]: shared-`BackdropKey` frosted Gaussian blur
///   (`sigma = 12`) with translucent tint and specular hairline.
///
/// Route-only transition holding defers fresh GPU backdrop allocation while the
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
    // Defer fresh GPU backdrop allocation while this route itself is actively
    // pushing/popping or Hero-measuring; scrolling never flips this flag.
    final holdingGlass =
        _routeTransitioning && resolvedMode != GlassMaterialMode.none;
    final isGlass = !holdingGlass && resolvedMode != GlassMaterialMode.none;
    final side =
        widget.borderSide ??
        BorderSide(color: colors.specularBorder, width: 0.75);
    // Keep a frosted-approximate translucent tint while holding during push/pop
    // so settling never snaps from 100% solid to frosted glass.
    final fill = holdingGlass
        ? opaque.withValues(alpha: dark ? 0.78 : 0.84)
        : isGlass
        ? opaque.withValues(alpha: dark ? 0.68 : 0.72)
        : opaque;
    final backdropKey = isGlass ? BackdropGroup.of(context)?.backdropKey : null;

    // Keep identical DecoratedBox wrappers mounted across none/standard/holding
    // so route-transition settlement never remounts [child].
    final innerContent = DecoratedBox(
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
    );

    final Widget surface = ClipRSuperellipse(
      borderRadius: widget.borderRadius,
      clipBehavior: isGlass && widget.clipBehavior == Clip.none
          ? Clip.antiAlias
          : widget.clipBehavior,
      child: _LiquidGlassBackdrop(
        isGlass: isGlass,
        backdropKey: backdropKey,
        child: innerContent,
      ),
    );

    if (shadows.isEmpty) return surface;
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

class _LiquidGlassBackdrop extends SingleChildRenderObjectWidget {
  const _LiquidGlassBackdrop({
    required this.isGlass,
    required this.backdropKey,
    required super.child,
  });

  final bool isGlass;
  final BackdropKey? backdropKey;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLiquidGlassBackdrop(isGlass, backdropKey);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderLiquidGlassBackdrop renderObject,
  ) {
    renderObject.update(isGlass, backdropKey);
  }
}

class _RenderLiquidGlassBackdrop extends RenderProxyBox {
  _RenderLiquidGlassBackdrop(this._isGlass, this._backdropKey);

  static final ui.ImageFilter _standardBlur = ui.ImageFilter.blur(
    sigmaX: 12,
    sigmaY: 12,
    tileMode: ui.TileMode.clamp,
  );

  bool _isGlass;
  BackdropKey? _backdropKey;

  void update(bool isGlass, BackdropKey? backdropKey) {
    if (_isGlass == isGlass && identical(_backdropKey, backdropKey)) return;
    if (_isGlass != isGlass) markNeedsCompositingBitsUpdate();
    _isGlass = isGlass;
    _backdropKey = backdropKey;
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
    final backdropLayer = layer is BackdropFilterLayer
        ? layer! as BackdropFilterLayer
        : BackdropFilterLayer();
    backdropLayer
      ..filter = _standardBlur
      ..blendMode = BlendMode.srcOver
      ..backdropKey = _backdropKey;
    layer = backdropLayer;
    context.pushLayer(backdropLayer, super.paint, offset);
  }
}
