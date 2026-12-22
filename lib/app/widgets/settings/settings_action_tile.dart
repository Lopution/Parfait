import 'package:flutter/widgets.dart';

import '../../ui/containers/parfait_row.dart';
import '../../ui/theme/parfait_theme_data.dart';
import 'settings_anchor.dart';
import 'settings_tile.dart';

/// Settings row for showing the current value, running an action or
/// displaying read-only info (`0` `material_ui`).
class SettingsActionTile extends StatelessWidget {
  const SettingsActionTile({
    super.key,
    this.title,
    this.setting,
    this.icon,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.enabled = true,
    this.destructive = false,
  });

  final IconData? icon;
  final Widget? title;
  final SettingsEntry? setting;
  final Widget? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool enabled;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final icon = this.icon;
    final danger = destructive && enabled
        ? ParfaitTheme.colorsOf(context).danger
        : null;
    final rawTitle = title ?? Text(settingsRowTitle(context, null, setting));
    return anchorSettingsRow(
      setting,
      ParfaitRow(
        leading: icon != null
            ? Icon(icon, size: SettingsTile.leadingIconSize, color: danger)
            : null,
        title: danger != null
            ? DefaultTextStyle.merge(
                style: TextStyle(color: danger),
                child: rawTitle,
              )
            : rawTitle,
        subtitle: subtitle,
        trailing: trailing,
        enabled: enabled,
        onTap: onTap,
      ),
    );
  }
}
