import 'package:flutter/widgets.dart';

import '../../icons/ui_icons.dart';
import '../../ui/containers/parfait_row.dart';
import '../../ui/theme/parfait_theme_data.dart';
import '../../ui/theme/surface_scope.dart';
import '../../ui/tokens/parfait_shape.dart';
import '../../ui/tokens/parfait_spacing.dart';
import '../../ui/tokens/parfait_typography.dart';
import '../master_detail_workspace.dart';
import 'settings_anchor.dart';

/// A row that opens another page or section; its chevron says so (`0` `material_ui`).
class SettingsTile extends StatelessWidget {
  const SettingsTile({
    super.key,
    this.title,
    this.setting,
    required this.onTap,
    this.icon,
    this.selectedIcon,
    this.subtitle,
    this.selected = false,
    this.trailingBadge,
    this.trailingText,
    this.showChevron = true,
  });

  const SettingsTile.topLevel({
    super.key,
    this.title,
    this.setting,
    required this.onTap,
    this.icon,
    this.selectedIcon,
    this.subtitle,
    this.selected = false,
    this.trailingBadge,
    this.trailingText,
    this.showChevron = true,
  });

  final IconData? icon;
  final IconData? selectedIcon;
  final String? title;
  final SettingsEntry? setting;
  final VoidCallback onTap;
  final Widget? subtitle;
  final bool selected;
  final Widget? trailingBadge;
  final String? trailingText;
  final bool showChevron;

  static const double leadingIconSize = 22;

  @override
  Widget build(BuildContext context) {
    final icon = this.icon;
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final inMasterIndex = MasterDetailIndexScope.isActiveOf(context);
    final selectedBg = inMasterIndex
        ? SurfaceScope.resolveSurface(
            context,
            level: theme.isDark ? SurfaceLevel.floating : SurfaceLevel.group,
          )
        : colors.accentSoft;
    final selectedFg = colors.accentText;

    final trailingBadge = this.trailingBadge;
    final trailingText = this.trailingText;
    final trailingTextWidget = trailingText == null
        ? null
        : Text(
            trailingText,
            style: ParfaitTypography.tabular(
              theme.typography.bodyMedium.copyWith(
                color: selected
                    ? selectedFg.withValues(alpha: 0.85)
                    : colors.textSecondary,
              ),
            ),
          );
    final Widget? trailing;
    if (trailingBadge != null) {
      trailing = showChevron
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (trailingTextWidget != null) ...[
                  trailingTextWidget,
                  const SizedBox(width: ParfaitSpacing.xs),
                ],
                trailingBadge,
                const SizedBox(width: ParfaitSpacing.xs),
                const Icon(UiIcons.chevronRight),
              ],
            )
          : trailingTextWidget == null
          ? trailingBadge
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                trailingTextWidget,
                const SizedBox(width: ParfaitSpacing.xs),
                trailingBadge,
              ],
            );
    } else if (trailingTextWidget != null) {
      trailing = showChevron
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                trailingTextWidget,
                const SizedBox(width: ParfaitSpacing.xs),
                const Icon(UiIcons.chevronRight),
              ],
            )
          : trailingTextWidget;
    } else {
      trailing = showChevron ? const Icon(UiIcons.chevronRight) : null;
    }

    final titleText = settingsRowTitle(context, title, setting);
    return anchorSettingsRow(
      setting,
      ParfaitRow(
        selected: selected,
        hasSelectedState: inMasterIndex,
        showSelectedFill: selected,
        selectedBackgroundColor: selectedBg,
        selectedForegroundColor: selectedFg,
        dense: inMasterIndex,
        borderRadius: inMasterIndex ? ParfaitShape.control : BorderRadius.zero,
        contentPadding: inMasterIndex
            ? const EdgeInsets.symmetric(
                horizontal: ParfaitSpacing.md,
                vertical: ParfaitSpacing.sm,
              )
            : null,
        leading: icon == null
            ? null
            : Icon(
                selected ? (selectedIcon ?? icon) : icon,
                size: inMasterIndex ? 18 : leadingIconSize,
                color: selected ? selectedFg : colors.textSecondary,
              ),
        title: Text(
          titleText,
          style: inMasterIndex
              ? theme.typography.labelLarge.copyWith(
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? selectedFg : colors.textPrimary,
                )
              : null,
        ),
        subtitle: subtitle,
        trailing: trailing,
        onTap: onTap,
      ),
    );
  }
}
