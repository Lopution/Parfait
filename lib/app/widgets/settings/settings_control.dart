import 'package:flutter/widgets.dart';

import '../../haptics/app_haptics.dart';
import '../../ui/containers/parfait_row.dart';
import '../../ui/controls/parfait_switch.dart';
import 'settings_anchor.dart';

/// Settings switch row backed by [ParfaitSwitch] and [ParfaitRow] (`0` `material_ui`).
class SettingsControl extends StatelessWidget {
  const SettingsControl({
    super.key,
    this.title,
    this.setting,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.secondary,
    this.contentPadding,
    this.locked = false,
    this.lockedIcon,
  });

  final Widget? title;
  final SettingsEntry? setting;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Widget? subtitle;
  final Widget? secondary;
  final EdgeInsetsGeometry? contentPadding;
  final bool locked;
  final IconData? lockedIcon;

  void _handleToggle(bool next, ValueChanged<bool> onChanged) {
    next ? AppHaptics.toggleOn() : AppHaptics.toggleOff();
    onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final onChanged = this.onChanged;
    final control = ParfaitSwitch(
      value: value,
      locked: locked,
      lockedIcon: lockedIcon,
      onChanged: onChanged == null
          ? null
          : (next) => _handleToggle(next, onChanged),
    );

    return MergeSemantics(
      child: Semantics(
        toggled: value,
        enabled: onChanged != null,
        child: anchorSettingsRow(
          setting,
          ParfaitRow(
            enabled: onChanged != null,
            leading: secondary,
            title: title ?? Text(settingsRowTitle(context, null, setting)),
            subtitle: subtitle,
            contentPadding: contentPadding,
            trailing: ExcludeSemantics(child: ExcludeFocus(child: control)),
            onTap: onChanged == null
                ? null
                : () => _handleToggle(!value, onChanged),
          ),
        ),
      ),
    );
  }
}
