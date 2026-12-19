import 'package:flutter/widgets.dart';

import '../primitives/parfait_tappable.dart';
import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';

/// Corner radius inherited by descendant [ParfaitRow]s whose own
/// [ParfaitRow.borderRadius] is left at [BorderRadius.zero].
class ParfaitRowRadiusScope extends InheritedWidget {
  const ParfaitRowRadiusScope({
    super.key,
    required this.borderRadius,
    required super.child,
  });

  final BorderRadiusGeometry borderRadius;

  static BorderRadiusGeometry? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ParfaitRowRadiusScope>()
      ?.borderRadius;

  @override
  bool updateShouldNotify(ParfaitRowRadiusScope oldWidget) =>
      borderRadius != oldWidget.borderRadius;
}

/// Pure-widgets non-Material replacement for `ListTile` (`0` `material_ui`).
class ParfaitRow extends StatelessWidget {
  const ParfaitRow({
    super.key,
    this.leading,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.onLongPress,
    this.enabled = true,
    this.selected = false,
    this.hasSelectedState = false,
    this.showSelectedFill = false,
    this.selectedBackgroundColor,
    this.selectedForegroundColor,
    this.dense = false,
    this.minHeight,
    this.contentPadding,
    this.borderRadius = BorderRadius.zero,
    this.highlightColor,
    this.semanticLabel,
  });

  final Widget? leading;
  final Widget title;
  final Widget? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool enabled;
  final bool selected;
  final bool hasSelectedState;
  final bool showSelectedFill;
  final Color? selectedBackgroundColor;
  final Color? selectedForegroundColor;
  final bool dense;
  final double? minHeight;
  final EdgeInsetsGeometry? contentPadding;
  final BorderRadiusGeometry borderRadius;
  final Color? highlightColor;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final padV = dense ? ParfaitSpacing.sm : ParfaitSpacing.md;
    // Standalone trailing icons carry ~2–3dp of trailing glyph box margin, so
    // pull the end inset from 16dp to 14dp for optical alignment.
    final padding =
        contentPadding ??
        (trailing is Icon
            ? EdgeInsetsDirectional.fromSTEB(
                ParfaitSpacing.lg,
                padV,
                ParfaitSpacing.md + ParfaitSpacing.xxs,
                padV,
              )
            : EdgeInsets.symmetric(
                horizontal: ParfaitSpacing.lg,
                vertical: padV,
              ));
    final effectiveRadius = borderRadius == BorderRadius.zero
        ? (ParfaitRowRadiusScope.of(context) ?? BorderRadius.zero)
        : borderRadius;
    final titleColor = !enabled
        ? colors.textTertiary
        : selected
        ? (selectedForegroundColor ?? colors.accentText)
        : colors.textPrimary;
    final subtitleColor = !enabled ? colors.textTertiary : colors.textSecondary;
    final iconColor = !enabled
        ? colors.textTertiary
        : selected
        ? (selectedForegroundColor ?? colors.accentGraphic)
        : colors.textSecondary;

    Widget content = Padding(
      padding: padding,
      child: Row(
        children: [
          if (leading != null) ...[
            IconTheme.merge(
              data: IconThemeData(color: iconColor, size: 22),
              child: leading!,
            ),
            const SizedBox(width: ParfaitSpacing.md),
          ],
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DefaultTextStyle.merge(
                  style: theme.typography.bodyLarge.copyWith(color: titleColor),
                  child: title,
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: ParfaitSpacing.xxs),
                  DefaultTextStyle.merge(
                    style: theme.typography.bodySmall.copyWith(
                      color: subtitleColor,
                    ),
                    child: subtitle!,
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: ParfaitSpacing.md),
            IconTheme.merge(
              data: IconThemeData(color: iconColor, size: 20),
              child: DefaultTextStyle.merge(
                style: theme.typography.bodyMedium.copyWith(
                  color: subtitleColor,
                ),
                child: trailing!,
              ),
            ),
          ],
        ],
      ),
    );

    if (selected && (showSelectedFill || selectedBackgroundColor != null)) {
      content = DecoratedBox(
        decoration: ShapeDecoration(
          color: selectedBackgroundColor ?? colors.accentSoft,
          shape: ParfaitShape.superellipse(effectiveRadius),
        ),
        child: content,
      );
    }

    final effectiveMinHeight = minHeight ?? (dense ? 44 : 52);
    final semanticsSelected = hasSelectedState
        ? selected
        : (selected ? true : null);
    final interactive = enabled && (onTap != null || onLongPress != null);
    if (!interactive) {
      return Semantics(
        selected: semanticsSelected,
        enabled: enabled,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: effectiveMinHeight),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: content,
          ),
        ),
      );
    }

    return ParfaitTappable(
      onTap: onTap,
      onLongPress: onLongPress,
      enabled: enabled,
      selected: semanticsSelected,
      semanticLabel: semanticLabel,
      borderRadius: effectiveRadius,
      hoverColor: colors.hoverOverlay,
      highlightColor: highlightColor ?? colors.pressOverlay,
      focusRingColor: colors.focusRing,
      minSize: Size(0, effectiveMinHeight),
      child: Align(alignment: AlignmentDirectional.centerStart, child: content),
    );
  }
}
