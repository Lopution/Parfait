import 'package:flutter/widgets.dart';

import '../../../core/settings/theme_appearance_settings.dart'
    show GlassMaterialMode;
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

    final (bg, fg, border, shadows) = switch (variant) {
      ParfaitButtonVariant.primary => (
        enabled ? colors.accentFill : colors.surfaces.inset,
        enabled ? colors.onAccent : colors.textTertiary,
        BorderSide.none,
        ParfaitElevation.none,
      ),
      ParfaitButtonVariant.tonal => (
        enabled
            ? SurfaceScope.resolveColor(
                colors,
                level: SurfaceLevel.inset,
                elevated: SurfaceScope.isElevatedOf(context),
              )
            : colors.surfaces.inset.withValues(alpha: 0.6),
        enabled ? colors.textPrimary : colors.textTertiary,
        BorderSide.none,
        ParfaitElevation.none,
      ),
      ParfaitButtonVariant.quiet => (
        const Color(0x00000000),
        enabled
            ? colors.accentText
            : colors.textPrimary.withValues(alpha: 0.48),
        BorderSide.none,
        ParfaitElevation.none,
      ),
      ParfaitButtonVariant.danger => (
        enabled ? colors.danger : colors.surfaces.inset,
        enabled ? colors.onDanger : colors.textTertiary,
        BorderSide.none,
        ParfaitElevation.none,
      ),
      ParfaitButtonVariant.floatingPill => (
        colors.surfaces.floating,
        enabled ? colors.textPrimary : colors.textTertiary,
        BorderSide(color: colors.specularBorder),
        theme.isDark
            ? ParfaitElevation.floatingDark
            : ParfaitElevation.groupLight,
      ),
    };

    final effectiveFg = foregroundColor != null
        ? (enabled
              ? foregroundColor!
              : foregroundColor!.withValues(alpha: 0.45))
        : fg;
    final innerPadding =
        padding ??
        (large
            ? const EdgeInsets.all(ParfaitSpacing.lg)
            : variant == ParfaitButtonVariant.quiet
            ? EdgeInsets.symmetric(
                horizontal: compact
                    ? ParfaitSpacing.xs + ParfaitSpacing.xxs
                    : ParfaitSpacing.sm,
                vertical: compact ? ParfaitSpacing.xs : ParfaitSpacing.sm,
              )
            : compact
            ? const EdgeInsets.symmetric(
                horizontal: ParfaitSpacing.md,
                vertical: ParfaitSpacing.xs + ParfaitSpacing.xxs,
              )
            : const EdgeInsets.symmetric(
                horizontal: ParfaitSpacing.lg,
                vertical: ParfaitSpacing.md,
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

    final button = ParfaitSurface(
      color: bg,
      borderRadius: radius,
      borderSide: border,
      shadows: shadows,
      child: ParfaitTappable(
        onTap: onPressed,
        enabled: enabled,
        scaleOnPress: true,
        borderRadius: radius,
        hoverColor: colors.hoverOverlay,
        highlightColor: colors.pressOverlay,
        focusRingColor: colors.focusRing,
        minSize: minSize ?? Size(0, compact ? 36 : 42),
        child: Padding(padding: innerPadding, child: labelRow),
      ),
    );

    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: compact ? 36 : ParfaitSpacing.touchMin,
      ),
      child: Center(
        widthFactor: expand ? null : 1,
        heightFactor: 1,
        child: button,
      ),
    );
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

    final bg = highlighted
        ? colors.accentSoft
        : floating
        ? colors.surfaces.floating
        : const Color(0x00000000);
    final fg = foregroundColor != null
        ? (enabled
              ? foregroundColor!
              : foregroundColor!.withValues(alpha: 0.45))
        : !enabled
        ? colors.textPrimary.withValues(alpha: 0.48)
        : highlighted
        ? colors.accentText
        : colors.textPrimary;

    final iconContent = SizedBox(
      width: diameter,
      height: diameter,
      child: Center(
        child: iconWidget != null
            ? IconTheme.merge(
                data: IconThemeData(size: iconSize, color: fg),
                child: iconWidget!,
              )
            : Icon(icon, size: iconSize, color: fg),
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
      hoverColor: colors.hoverOverlay,
      highlightColor: colors.pressOverlay,
      focusRingColor: colors.focusRing,
      minSize: const Size(ParfaitSpacing.touchMin, ParfaitSpacing.touchMin),
      child: ParfaitTooltip(
        message: tooltip,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: ParfaitSpacing.touchMin,
            minHeight: ParfaitSpacing.touchMin,
          ),
          child: Center(widthFactor: 1, heightFactor: 1, child: circle),
        ),
      ),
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
    final colors = theme.colors;
    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: ParfaitSpacing.xs),
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    );
    final pill = floating
        ? LiquidGlassSurface(
            borderRadius: ParfaitShape.pill,
            opaqueColor: colors.surfaces.floating,
            shadows: theme.isDark
                ? ParfaitElevation.floatingDark
                : ParfaitElevation.groupLight,
            child: row,
          )
        : ParfaitSurface(
            color: colors.surfaces.inset,
            borderRadius: ParfaitShape.pill,
            borderSide: BorderSide.none,
            shadows: ParfaitElevation.none,
            child: row,
          );
    if (floating && GlassScope.of(context) == GlassMaterialMode.ultra) {
      return pill;
    }
    return RepaintBoundary(child: pill);
  }
}
