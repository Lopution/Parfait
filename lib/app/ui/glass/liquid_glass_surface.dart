import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../../core/platform/app_root_pipeline_owner.dart';
import '../../../core/settings/theme_appearance_settings.dart';
import '../../motion/motion_tokens.dart';
import '../theme/glass_scope.dart';
import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';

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

/// GPU-native zero-`toImageSync` floating chrome capsule (`M4`).
///
/// Strictly scoped to small floating chrome (`<= 12%` viewport area: dock
/// capsule, `DetailActionBar`, floating top-bar action clusters) — never used
/// on scrolling feed cards or modal dialogs.
///
/// - `GlassMaterialMode.none` (default), `reduceMotion`, or
///   [LiquidGlassSuppressionScope]: opaque `SurfaceLevel.floating` with
///   `0` [BackdropFilterLayer]s and `0` `saveLayerClip`.
/// - `GlassMaterialMode.standard` / `GlassMaterialMode.ultra`: single bounded
///   `BackdropFilter.grouped(bounded: true, enabled: !motionActive)` pass at
///   rest (with directional specular sheen on `ultra`) that pauses the GPU
///   backdrop pass in-place during active 120Hz motion without reparenting the
///   child subtree.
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

  /// Resolves the effective runtime tier after applying `reduceMotion`,
  /// [LiquidGlassSuppressionScope], and covered-route suppression.
  static GlassMaterialMode resolveEffectiveMode(
    BuildContext context, {
    GlassMaterialMode? modeOverride,
  }) {
    final requested = modeOverride ?? GlassScope.of(context);
    if (requested == GlassMaterialMode.none) return GlassMaterialMode.none;
    if (MotionTokens.resolve(context, MotionTokens.chrome) == Duration.zero) {
      return GlassMaterialMode.none;
    }
    if (LiquidGlassSuppressionScope.isSuppressedOf(context) ||
        ModalRoute.isCurrentOf(context) == false) {
      return GlassMaterialMode.none;
    }
    return requested;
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
  static const _ultraBlur = ImageFilterConfig.blur(
    sigmaX: 8,
    sigmaY: 8,
    bounded: true,
  );
  static const _darkSheen = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0x1CFFFFFF), Color(0x00FFFFFF), Color(0x0AFFFFFF)],
    stops: [0.0, 0.45, 1.0],
  );
  static const _lightSheen = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0x3DFFFFFF), Color(0x00FFFFFF), Color(0x14FFFFFF)],
    stops: [0.0, 0.45, 1.0],
  );

  final GlobalKey _childKey = GlobalKey();
  bool _moving = false;
  bool _watchingMotion = false;

  void _syncMotionWatch(bool active) {
    if (_watchingMotion == active) return;
    _watchingMotion = active;
    _moving = active && AppRootPipelineOwner.isMotionActive;
    active
        ? AppRootPipelineOwner.addMotionListener(_onMotionChanged)
        : AppRootPipelineOwner.removeMotionListener(_onMotionChanged);
  }

  void _onMotionChanged() {
    final next = AppRootPipelineOwner.isMotionActive;
    if (next != _moving && mounted) setState(() => _moving = next);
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
    final opaqueFill = widget.opaqueColor ?? colors.surfaces.floating;
    final resolvedShadows =
        widget.shadows ??
        (dark ? ParfaitElevation.floatingDark : ParfaitElevation.floatingLight);
    final effectiveMode = LiquidGlassSurface.resolveEffectiveMode(
      context,
      modeOverride: widget.modeOverride,
    );
    final isGlass = effectiveMode != GlassMaterialMode.none;
    _syncMotionWatch(isGlass);
    final isUltra = effectiveMode == GlassMaterialMode.ultra;
    final side =
        widget.borderSide ??
        BorderSide(color: colors.specularBorder, width: 0.75);
    final keyedChild = KeyedSubtree(key: _childKey, child: widget.child);
    Widget capsule(Color fill, Widget child, {bool sheen = false}) =>
        DecoratedBox(
          decoration: ShapeDecoration(
            color: fill,
            shape: ParfaitShape.superellipse(widget.borderRadius),
          ),
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: ShapeDecoration(
              gradient: sheen ? (dark ? _darkSheen : _lightSheen) : null,
              shape: ParfaitShape.superellipse(widget.borderRadius, side: side),
            ),
            child: child,
          ),
        );
    final Widget surface;
    if (!isGlass) {
      surface = capsule(
        opaqueFill,
        widget.clipBehavior == Clip.none
            ? keyedChild
            : ClipRSuperellipse(
                borderRadius: widget.borderRadius,
                clipBehavior: widget.clipBehavior,
                child: keyedChild,
              ),
      );
    } else {
      // Single stable tree across motion/rest: `enabled: !_moving` skips GPU
      // BackdropFilter passes during active 120Hz motion without reparenting.
      final fillAlpha = _moving
          ? (dark ? 0.90 : 0.88)
          : isUltra
          ? (dark ? 0.74 : 0.72)
          : (dark ? 0.78 : 0.76);
      surface = ClipRSuperellipse(
        borderRadius: widget.borderRadius,
        clipBehavior: widget.clipBehavior,
        child: BackdropFilter.grouped(
          filterConfig: isUltra ? _ultraBlur : _standardBlur,
          enabled: !_moving,
          child: capsule(
            opaqueFill.withValues(alpha: fillAlpha),
            keyedChild,
            sheen: isUltra || _moving,
          ),
        ),
      );
    }
    return resolvedShadows.isEmpty
        ? surface
        : DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: widget.borderRadius,
              boxShadow: resolvedShadows,
            ),
            child: surface,
          );
  }
}
