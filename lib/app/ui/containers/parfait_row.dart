import 'package:flutter/widgets.dart';

import '../primitives/parfait_tappable.dart';
import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';

/// Pure-widgets non-Material replacement for `ListTile` (`0` `material_ui`).
///
/// Follows Parfait's calm row proportions with leading icon/avatar slot,
/// title + optional subtitle column, trailing accessory, and crisp flat hover /
/// press highlight via [ParfaitTappable].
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
    this.dense = false,
    this.contentPadding,
    this.borderRadius = BorderRadius.zero,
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
  final bool dense;
  final EdgeInsetsGeometry? contentPadding;
  final BorderRadiusGeometry borderRadius;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final padding =
        contentPadding ??
        EdgeInsets.symmetric(
          horizontal: ParfaitSpacing.lg,
          vertical: dense ? ParfaitSpacing.sm : ParfaitSpacing.md,
        );
    final titleColor = !enabled
        ? colors.textTertiary
        : selected
        ? colors.accentText
        : colors.textPrimary;
    final subtitleColor = !enabled ? colors.textTertiary : colors.textSecondary;
    final iconColor = !enabled
        ? colors.textTertiary
        : selected
        ? colors.accentGraphic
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

    if (selected) {
      content = DecoratedBox(
        decoration: ShapeDecoration(
          color: colors.accentSoft,
          shape: ParfaitShape.superellipse(borderRadius),
        ),
        child: content,
      );
    }

    final interactive = enabled && (onTap != null || onLongPress != null);
    if (!interactive) {
      return ConstrainedBox(
        constraints: BoxConstraints(minHeight: dense ? 44 : 52),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: content,
        ),
      );
    }

    return ParfaitTappable(
      onTap: onTap,
      onLongPress: onLongPress,
      enabled: enabled,
      selected: selected ? true : null,
      semanticLabel: semanticLabel,
      borderRadius: borderRadius,
      hoverColor: colors.hoverOverlay,
      highlightColor: colors.pressOverlay,
      focusRingColor: colors.focusRing,
      minSize: Size(0, dense ? 44 : 52),
      child: Align(alignment: AlignmentDirectional.centerStart, child: content),
    );
  }
}
