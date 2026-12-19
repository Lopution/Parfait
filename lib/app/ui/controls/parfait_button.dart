import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../../core/settings/theme_appearance_settings.dart';
import '../../../l10n/context.dart';
import '../glass/liquid_glass_surface.dart';
import '../primitives/parfait_surface.dart';
import '../primitives/parfait_tappable.dart';
import '../primitives/parfait_tooltip.dart';
import '../theme/glass_scope.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';
import 'parfait_spinner.dart';

enum ParfaitButtonVariant { primary, tonal, quiet, danger, floatingPill }

/// Unified non-Material button family (`primary`, `tonal`, `quiet`, `danger`,
/// `floatingPill`, and [ParfaitButton.iconCircle]).
class ParfaitButton extends StatelessWidget {
  const ParfaitButton({
    super.key,
    required this.variant,
    required this.onPressed,
    required this.child,
    this.icon,
    this.foregroundColor,
    this.borderRadius,
    this.padding,
    this.minSize,
    this.expand = false,
    this.compact = false,
    this.large = false,
    this.loading = false,
  });

  const ParfaitButton.primary({
    super.key,
    required this.onPressed,
    required this.child,
    this.icon,
    this.foregroundColor,
    this.borderRadius,
    this.padding,
    this.minSize,
    this.expand = false,
    this.compact = false,
    this.large = false,
    this.loading = false,
  }) : variant = ParfaitButtonVariant.primary;

  const ParfaitButton.tonal({
    super.key,
    required this.onPressed,
    required this.child,
    this.icon,
    this.foregroundColor,
    this.borderRadius,
    this.padding,
    this.minSize,
    this.expand = false,
    this.compact = false,
    this.large = false,
    this.loading = false,
  }) : variant = ParfaitButtonVariant.tonal;

  const ParfaitButton.quiet({
    super.key,
    required this.onPressed,
    required this.child,
    this.icon,
    this.foregroundColor,
    this.borderRadius,
    this.padding,
    this.minSize,
    this.expand = false,
    this.compact = false,
    this.large = false,
    this.loading = false,
  }) : variant = ParfaitButtonVariant.quiet;

  const ParfaitButton.danger({
    super.key,
    required this.onPressed,
    required this.child,
    this.icon,
    this.foregroundColor,
    this.borderRadius,
    this.padding,
    this.minSize,
    this.expand = false,
    this.compact = false,
    this.large = false,
    this.loading = false,
  }) : variant = ParfaitButtonVariant.danger;

  const ParfaitButton.pill({
    super.key,
    required this.onPressed,
    required this.child,
    this.icon,
    this.foregroundColor,
    this.padding,
    this.minSize,
    this.expand = false,
    this.compact = false,
    this.large = false,
    this.loading = false,
  }) : variant = ParfaitButtonVariant.floatingPill,
       borderRadius = ParfaitShape.pill;

  final ParfaitButtonVariant variant;
  final VoidCallback? onPressed;
  final Widget child;
  final IconData? icon;
  final Color? foregroundColor;
  final BorderRadiusGeometry? borderRadius;
  final EdgeInsetsGeometry? padding;
  final Size? minSize;
  final bool expand;
  final bool compact;
  final bool large;
  final bool loading;

  /// Circular icon action button with mandatory localized [tooltip] (`THEME-17`).
  static Widget iconCircle({
    Key? key,
    IconData? icon,
    Widget? iconWidget,
    required String tooltip,
    required VoidCallback? onPressed,
    bool floating = false,
    bool highlighted = false,
    bool loading = false,
    Color? foregroundColor,
    double iconSize = 20,
    double diameter = 40,
  }) {
    assert(icon != null || iconWidget != null);
    return Builder(
      key: key,
      builder: (context) {
        final theme = ParfaitTheme.of(context);
        final colors = theme.colors;
        final interactive = !loading && onPressed != null;
        final active = interactive || loading;
        final artwork = floating ? null : ArtworkControlsScope.maybeOf(context);
        final bg = highlighted
            ? colors.accentSoft
            : floating
            ? SurfaceScope.resolveSurface(context, level: SurfaceLevel.floating)
            : const Color(0x00000000);
        final baseFg = foregroundColor ?? (highlighted ? null : artwork?.color);
        final fg = baseFg != null
            ? (active ? baseFg : baseFg.withValues(alpha: 0.45))
            : !active
            ? colors.textPrimary.withValues(alpha: 0.48)
            : highlighted
            ? colors.accentText
            : colors.textPrimary;
        final shadows = floating ? null : artwork?.shadows;
        final circle = _pillSurface(
          theme,
          floating: floating,
          color: bg,
          child: SizedBox.square(
            dimension: diameter,
            child: Center(
              child: loading
                  ? _buttonSpinner(math.min(iconSize, 16), fg)
                  : iconWidget != null
                  ? IconTheme.merge(
                      data: IconThemeData(
                        size: iconSize,
                        color: fg,
                        shadows: shadows,
                      ),
                      child: iconWidget,
                    )
                  : Icon(icon, size: iconSize, color: fg, shadows: shadows),
            ),
          ),
        );
        final tappable = ParfaitTappable(
          onTap: interactive ? onPressed : null,
          enabled: interactive,
          scaleOnPress: true,
          borderRadius: ParfaitShape.pill,
          minHitSize: const Size.square(ParfaitSpacing.touchMin),
          child: ParfaitTooltip(message: tooltip, child: circle),
        );
        return _loadingSemantics(context, loading, tappable);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final interactive = !loading && onPressed != null;
    final active = interactive || loading;
    final radius = borderRadius ?? ParfaitShape.pill;
    final surfaces = SurfaceScope.isElevatedOf(context)
        ? colors.elevatedSurfaces
        : colors.surfaces;
    final inset = surfaces.inset;
    final (bg, fg) = switch (variant) {
      ParfaitButtonVariant.primary => (
        active ? colors.accentFill : inset,
        active ? colors.onAccent : colors.textTertiary,
      ),
      ParfaitButtonVariant.tonal => (
        active ? inset : inset.withValues(alpha: 0.6),
        active ? colors.textPrimary : colors.textTertiary,
      ),
      ParfaitButtonVariant.quiet => (
        const Color(0x00000000),
        active ? colors.accentText : colors.textPrimary.withValues(alpha: 0.48),
      ),
      ParfaitButtonVariant.danger => (
        active ? colors.danger : inset,
        active ? colors.onDanger : colors.textTertiary,
      ),
      ParfaitButtonVariant.floatingPill => (
        surfaces.floating,
        active ? colors.textPrimary : colors.textTertiary,
      ),
    };
    final isFloating = variant == ParfaitButtonVariant.floatingPill;
    final effectiveFg = foregroundColor == null
        ? fg
        : active
        ? foregroundColor!
        : foregroundColor!.withValues(alpha: 0.45);
    final quiet = variant == ParfaitButtonVariant.quiet;
    const compactPad = ParfaitSpacing.xs + ParfaitSpacing.xxs;
    final hPad = quiet
        ? (compact ? compactPad : ParfaitSpacing.sm)
        : (compact ? ParfaitSpacing.md : ParfaitSpacing.lg);
    final vPad = quiet
        ? (compact ? ParfaitSpacing.xs : ParfaitSpacing.sm)
        : (compact ? compactPad : ParfaitSpacing.md);
    final padded = Padding(
      padding:
          padding ??
          (large
              ? ParfaitSpacing.allLg
              : EdgeInsets.symmetric(horizontal: hPad, vertical: vPad)),
      child: Row(
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: ParfaitSpacing.sm,
        children: [
          if (icon != null) Icon(icon, size: 18, color: effectiveFg),
          Flexible(
            child: DefaultTextStyle.merge(
              style: large
                  ? theme.typography.titleMedium.copyWith(
                      fontWeight: FontWeight.w700,
                      color: effectiveFg,
                    )
                  : theme.typography.labelLarge.copyWith(color: effectiveFg),
              child: IconTheme.merge(
                data: IconThemeData(color: effectiveFg, size: 18),
                child: child,
              ),
            ),
          ),
        ],
      ),
    );
    final visualMin = minSize ?? Size(0, compact ? 36 : 42);
    final surface = ParfaitSurface(
      color: bg,
      borderRadius: radius,
      borderSide: isFloating
          ? BorderSide(color: colors.specularBorder)
          : BorderSide.none,
      shadows: !isFloating
          ? ParfaitElevation.none
          : theme.isDark
          ? ParfaitElevation.floatingDark
          : ParfaitElevation.floatingLight,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: visualMin.width,
          minHeight: visualMin.height,
        ),
        child: loading
            ? _loadingOverlay(padded, large ? 20 : 16, effectiveFg)
            : padded,
      ),
    );
    final button = _loadingSemantics(
      context,
      loading,
      ParfaitTappable(
        onTap: interactive ? onPressed : null,
        enabled: interactive,
        scaleOnPress: true,
        borderRadius: radius,
        minHitSize: Size(
          math.max(visualMin.width, ParfaitSpacing.touchMin),
          math.max(visualMin.height, ParfaitSpacing.touchMin),
        ),
        child: surface,
      ),
    );
    return expand
        ? button
        : Center(widthFactor: 1, heightFactor: 1, child: button);
  }
}

Widget _loadingOverlay(Widget child, double spinnerSize, Color fg) => Stack(
  alignment: Alignment.center,
  children: [
    Opacity(
      opacity: 0,
      alwaysIncludeSemantics: true,
      child: IgnorePointer(child: child),
    ),
    Positioned.fill(child: Center(child: _buttonSpinner(spinnerSize, fg))),
  ],
);

Widget _buttonSpinner(double size, Color fg) => ParfaitSpinner(
  size: size,
  strokeWidth: 2,
  color: fg,
  trackColor: fg.withValues(alpha: 0.25),
  excludeFromSemantics: true,
);

Widget _loadingSemantics(BuildContext context, bool loading, Widget child) =>
    MergeSemantics(
      child: Semantics(
        value: loading
            ? (context.maybeL10n?.contentLoading ?? 'Loading')
            : null,
        liveRegion: loading ? true : null,
        child: child,
      ),
    );

Widget _pillSurface(
  ParfaitThemeData theme, {
  required bool floating,
  required Color color,
  required Widget child,
}) => floating
    ? LiquidGlassSurface(
        borderRadius: ParfaitShape.pill,
        opaqueColor: color,
        shadows: theme.isDark
            ? ParfaitElevation.floatingDark
            : ParfaitElevation.floatingLight,
        child: child,
      )
    : ParfaitSurface(
        color: color,
        borderRadius: ParfaitShape.pill,
        child: child,
      );

/// Shared floating/tonal capsule merging 2+ neighboring top-bar icon actions
/// into one cohesive cluster.
class ParfaitTonalButtonGroup extends StatelessWidget {
  const ParfaitTonalButtonGroup({
    super.key,
    required this.children,
    this.floating = true,
  });

  final List<Widget> children;
  final bool floating;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    final pill = _pillSurface(
      ParfaitTheme.of(context),
      floating: floating,
      color: SurfaceScope.resolveSurface(
        context,
        level: floating ? SurfaceLevel.floating : SurfaceLevel.inset,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: ParfaitSpacing.xs),
        child: Row(mainAxisSize: MainAxisSize.min, children: children),
      ),
    );
    return floating && GlassScope.of(context) == GlassMaterialMode.ultra
        ? pill
        : RepaintBoundary(child: pill);
  }
}
