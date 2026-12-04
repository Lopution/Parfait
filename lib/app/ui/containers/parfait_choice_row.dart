import 'package:flutter/widgets.dart';

import '../../icons/ui_icons.dart';
import '../theme/parfait_theme_data.dart';
import 'parfait_row.dart';

/// Pure-widgets single-choice list row with trailing checkmark (`0` `material_ui`).
class ParfaitChoiceRow extends StatelessWidget {
  const ParfaitChoiceRow({
    super.key,
    this.leading,
    required this.title,
    this.subtitle,
    required this.selected,
    required this.onTap,
    this.enabled = true,
    this.dense = false,
    this.contentPadding,
    this.borderRadius = BorderRadius.zero,
  });

  final Widget? leading;
  final Widget title;
  final Widget? subtitle;
  final bool selected;
  final VoidCallback? onTap;
  final bool enabled;
  final bool dense;
  final EdgeInsetsGeometry? contentPadding;
  final BorderRadiusGeometry borderRadius;

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    return ParfaitRow(
      leading: leading,
      title: title,
      subtitle: subtitle,
      selected: selected,
      enabled: enabled,
      dense: dense,
      contentPadding: contentPadding,
      borderRadius: borderRadius,
      onTap: onTap,
      trailing: selected
          ? Icon(UiIcons.check, size: 18, color: colors.accentGraphic)
          : const SizedBox.square(dimension: 18),
    );
  }
}
