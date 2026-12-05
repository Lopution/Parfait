import 'package:flutter/widgets.dart';

import '../../haptics/app_haptics.dart';
import '../../icons/ui_icons.dart';
import '../../ui/containers/parfait_row.dart';
import '../../ui/tokens/parfait_spacing.dart';
import '../app_menu_button.dart';
import 'settings_anchor.dart';
import 'settings_tile.dart';

const double _valueMaxWidth = 160;

/// A setting with one value from a short list (2–4 options) opening an
/// [AppMenuButton] aligned with its trailing edge (`0` `material_ui`).
class SettingsMenuTile<T> extends StatelessWidget {
  const SettingsMenuTile({
    super.key,
    this.title,
    this.setting,
    required this.value,
    required this.options,
    required this.onChanged,
    this.subtitle,
    this.icon,
    this.haptics = true,
  });

  final String? title;
  final Widget? subtitle;
  final SettingsEntry? setting;
  final T value;
  final List<AppMenuEntry<T>> options;
  final ValueChanged<T>? onChanged;
  final IconData? icon;
  final bool haptics;

  @override
  Widget build(BuildContext context) {
    assert(
      options.length >= 2 && options.length <= 4,
      'A menu holds two to four options; list more as SettingsChoiceTiles.',
    );
    final onChanged = this.onChanged;
    final icon = this.icon;
    final current = options.where((option) => option.value == value);
    return anchorSettingsRow(
      setting,
      AppMenuButton<T>(
        enabled: onChanged != null,
        enableDragOpen: false,
        entries: [
          for (final option in options)
            AppMenuEntry<T>(
              value: option.value,
              label: option.label,
              icon: option.icon,
              enabled: option.enabled,
              checked: option.value == value,
            ),
        ],
        onSelected: (_, picked) {
          if (onChanged == null || picked == value) return;
          if (haptics) AppHaptics.select();
          onChanged(picked);
        },
        anchorBuilder: (context, toggle) => ParfaitRow(
          enabled: onChanged != null,
          leading: icon == null
              ? null
              : Icon(icon, size: SettingsTile.leadingIconSize),
          title: Text(settingsRowTitle(context, title, setting)),
          subtitle: subtitle,
          trailing: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _valueMaxWidth),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (current.isNotEmpty)
                  Flexible(
                    child: Text(
                      current.first.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                const SizedBox(width: ParfaitSpacing.xs),
                const Icon(UiIcons.dropdown, size: 16),
              ],
            ),
          ),
          onTap: toggle,
        ),
      ),
    );
  }
}
