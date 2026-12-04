import 'package:flutter/widgets.dart';

import '../../haptics/app_haptics.dart';
import '../../icons/ui_icons.dart';
import '../../ui/containers/parfait_row.dart';
import '../../ui/theme/parfait_theme_data.dart';

/// Single-choice settings row exposing selection semantics to screen readers
/// (`0` `material_ui`).
class SettingsChoiceTile extends StatelessWidget {
  const SettingsChoiceTile({
    super.key,
    required this.title,
    required this.selected,
    this.subtitle,
    this.onTap,
    this.contentPadding,
  });

  final Widget title;
  final Widget? subtitle;
  final bool selected;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry? contentPadding;

  @override
  Widget build(BuildContext context) {
    final onTap = this.onTap;
    final colors = ParfaitTheme.colorsOf(context);
    return ParfaitRow(
      contentPadding: contentPadding,
      title: title,
      subtitle: subtitle,
      selected: selected,
      hasSelectedState: true,
      trailing: selected
          ? Icon(UiIcons.check, size: 18, color: colors.accentGraphic)
          : null,
      onTap: onTap == null
          ? null
          : () {
              if (!selected) AppHaptics.select();
              onTap();
            },
    );
  }
}
