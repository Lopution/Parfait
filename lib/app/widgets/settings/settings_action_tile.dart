import 'package:flutter/widgets.dart';

import '../../ui/containers/parfait_row.dart';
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
  });

  final IconData? icon;
  final Widget? title;
  final SettingsEntry? setting;
  final Widget? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final icon = this.icon;
    return anchorSettingsRow(
      setting,
      ParfaitRow(
        leading: icon != null
            ? Icon(icon, size: SettingsTile.leadingIconSize)
            : null,
        title: title ?? Text(settingsRowTitle(context, null, setting)),
        subtitle: subtitle,
        trailing: trailing,
        enabled: enabled,
        onTap: onTap,
      ),
    );
  }
}
