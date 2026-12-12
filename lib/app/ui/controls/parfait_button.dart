import 'package:flutter/widgets.dart';

import '../glass/liquid_glass_surface.dart';
import '../primitives/parfait_surface.dart';
import '../primitives/parfait_tappable.dart';
import '../primitives/parfait_tooltip.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';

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

  /// Circular icon action button with mandatory localized [tooltip] (`THEME-17`).
  static Widget iconCircle({
    Key? key,
    IconData? icon,
    Widget? iconWidget,
    required String tooltip,
    required VoidCallback? onPressed,
    bool floating = false,
    bool highlighted = false,
    Color? foregroundColor,
    double iconSize = 20,
    double diameter = 40,
  }) => _ParfaitIconCircleButton(
    key: key,
    icon: icon,
    iconWidget: iconWidget,
    tooltip: tooltip,
    onPressed: onPressed,
    floating: floating,
    highlighted: highlighted,
    foregroundColor: foregroundColor,
    iconSize: iconSize,
    diameter: diameter,
  );

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final enabled = onPressed != null;
    final radius = borderRadius ?? ParfaitShape.pill;

    final elevated = SurfaceScope.isElevatedOf(context);
    final insetSurface = SurfaceScope.resolveColor(
      colors,
      level: SurfaceLevel.inset,
      elevated: elevated,
    );
    final floatingSurface = SurfaceScope.resolveColor(
      colors,
      level: SurfaceLevel.floating,
      elevated: elevated,
    );

    final (bg, fg) = switch (variant) {
      ParfaitButtonVariant.primary => (
        enabled ? colors.accentFill : insetSurface,
        enabled ? colors.onAccent : colors.textTertiary,
      ),
      ParfaitButtonVariant.tonal => (
        enabled ? insetSurface : insetSurface.withValues(alpha: 0.6),
        enabled ? colors.textPrimary : colors.textTertiary,
      ),
      ParfaitButtonVariant.quiet => (
        const Color(0x00000000),
        enabled
            ? colors.accentText
            : colors.textPrimary.withValues(alpha: 0.48),
      ),
      ParfaitButtonVariant.danger => (
        enabled ? colors.danger : insetSurface,
        enabled ? colors.onDanger : colors.textTertiary,
      ),
      ParfaitButtonVariant.floatingPill => (
        floatingSurface,
        enabled ? colors.textPrimary : colors.textTertiary,
      ),
    };
    final isFloating = variant == ParfaitButtonVariant.floatingPill;
    final border = isFloating
        ? BorderSide(color: colors.specularBorder)
        : BorderSide.none;
    final shadows = !isFloating
        ? ParfaitElevation.none
        : theme.isDark
        ? ParfaitElevation.floatingDark
        : ParfaitElevation.groupLight;

    final effectiveFg = foregroundColor != null
        ? (enabled
              ? foregroundColor!
              : foregroundColor!.withValues(alpha: 0.45))
        : fg;
    final quiet = variant == ParfaitButtonVariant.quiet;
    final innerPadding =
        padding ??
        (large
            ? const EdgeInsets.all(ParfaitSpacing.lg)
            : EdgeInsets.symmetric(
                horizontal: quiet
                    ? (compact
                          ? ParfaitSpacing.xs + ParfaitSpacing.xxs
                          : ParfaitSpacing.sm)
                    : (compact ? ParfaitSpacing.md : ParfaitSpacing.lg),
                vertical: quiet
                    ? (compact ? ParfaitSpacing.xs : ParfaitSpacing.sm)
                    : (compact
                          ? ParfaitSpacing.xs + ParfaitSpacing.xxs
                          : ParfaitSpacing.md),
              ));

    final labelStyle = large
        ? theme.typography.titleMedium.copyWith(
            fontWeight: FontWeight.w700,
            color: effectiveFg,
          )
        : theme.typography.labelLarge.copyWith(color: effectiveFg);

    final labelRow = Row(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 18, color: effectiveFg),
          const SizedBox(width: ParfaitSpacing.sm),
        ],
        Flexible(
          child: DefaultTextStyle.merge(
            style: labelStyle,
            child: IconTheme.merge(
              data: IconThemeData(color: effectiveFg, size: 18),
              child: child,
            ),
          ),
        ),
      ],
    );

    final visualMin = minSize ?? Size(0, compact ? 36 : 42);
    final button = ParfaitTappable(
      onTap: onPressed,
      enabled: enabled,
      scaleOnPress: true,
      borderRadius: radius,
      minHitSize: Size(visualMin.width, ParfaitSpacing.touchMin),
      child: ParfaitSurface(
        color: bg,
        borderRadius: radius,
        borderSide: border,
        shadows: shadows,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: visualMin.width,
            minHeight: visualMin.height,
          ),
          child: Padding(padding: innerPadding, child: labelRow),
        ),
      ),
    );

    return expand
        ? button
        : Center(widthFactor: 1, heightFactor: 1, child: button);
  }
}

class _ParfaitIconCircleButton extends StatelessWidget {
  const _ParfaitIconCircleButton({
    super.key,
    this.icon,
    this.iconWidget,
    required this.tooltip,
    required this.onPressed,
    required this.floating,
    required this.highlighted,
    this.foregroundColor,
    required this.iconSize,
    required this.diameter,
  }) : assert(icon != null || iconWidget != null);

  final IconData? icon;
  final Widget? iconWidget;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool floating;
  final bool highlighted;
  final Color? foregroundColor;
  final double iconSize;
  final double diameter;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final enabled = onPressed != null;

    final artworkIcons = floating
        ? null
        : ArtworkControlsScope.maybeOf(context);
    final bg = highlighted
        ? colors.accentSoft
        : floating
        ? SurfaceScope.resolveSurface(context, level: SurfaceLevel.floating)
        : const Color(0x00000000);
    final baseFg =
        foregroundColor ?? (highlighted ? null : artworkIcons?.color);
    final fg = baseFg != null
        ? (enabled ? baseFg : baseFg.withValues(alpha: 0.45))
        : !enabled
        ? colors.textPrimary.withValues(alpha: 0.48)
        : highlighted
        ? colors.accentText
        : colors.textPrimary;
    final shadows = floating ? null : artworkIcons?.shadows;

    final iconContent = SizedBox(
      width: diameter,
      height: diameter,
      child: Center(
        child: iconWidget != null
            ? IconTheme.merge(
                data: IconThemeData(
                  size: iconSize,
                  color: fg,
                  shadows: shadows,
                ),
                child: iconWidget!,
              )
            : Icon(icon, size: iconSize, color: fg, shadows: shadows),
      ),
    );

    final circle = floating
        ? LiquidGlassSurface(
            borderRadius: ParfaitShape.pill,
            opaqueColor: bg,
            shadows: theme.isDark
                ? ParfaitElevation.floatingDark
                : ParfaitElevation.groupLight,
            child: iconContent,
          )
        : ParfaitSurface(
            color: bg,
            borderRadius: ParfaitShape.pill,
            borderSide: BorderSide.none,
            shadows: ParfaitElevation.none,
            child: iconContent,
          );

    return ParfaitTappable(
      onTap: onPressed,
      enabled: enabled,
      scaleOnPress: true,
      borderRadius: ParfaitShape.pill,
      minHitSize: const Size(ParfaitSpacing.touchMin, ParfaitSpacing.touchMin),
      child: ParfaitTooltip(message: tooltip, child: circle),
    );
  }
}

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
    final theme = ParfaitTheme.of(context);
    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: ParfaitSpacing.xs),
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    );
    final pill = floating
        ? LiquidGlassSurface(
            borderRadius: ParfaitShape.pill,
            opaqueColor: SurfaceScope.resolveSurface(
              context,
              level: SurfaceLevel.floating,
            ),
            shadows: theme.isDark
                ? ParfaitElevation.floatingDark
                : ParfaitElevation.groupLight,
            child: row,
          )
        : ParfaitSurface(
            color: SurfaceScope.resolveSurface(
              context,
              level: SurfaceLevel.inset,
            ),
            borderRadius: ParfaitShape.pill,
            borderSide: BorderSide.none,
            shadows: ParfaitElevation.none,
            child: row,
          );
    return RepaintBoundary(child: pill);
  }
}
