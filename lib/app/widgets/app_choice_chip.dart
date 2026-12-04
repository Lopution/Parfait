import 'package:flutter/widgets.dart';

import '../haptics/app_haptics.dart';
import '../ui/controls/parfait_chip.dart';

/// Choice/filter chip backed by pure-widgets [ParfaitChip] with haptics built in
/// (`0` `material_ui`).
class AppChoiceChip extends StatelessWidget {
  const AppChoiceChip({
    super.key,
    required this.label,
    required this.selected,
    required VoidCallback? onSelected,
    this.avatar,
    this.tooltip,
  }) : _onSelected = onSelected,
       _onToggled = null,
       _toggle = false;

  const AppChoiceChip.toggle({
    super.key,
    required this.label,
    required this.selected,
    required ValueChanged<bool>? onChanged,
    this.avatar,
    this.tooltip,
  }) : _onSelected = null,
       _onToggled = onChanged,
       _toggle = true;

  final Widget label;
  final bool selected;
  final Widget? avatar;
  final String? tooltip;
  final VoidCallback? _onSelected;
  final ValueChanged<bool>? _onToggled;
  final bool _toggle;

  @override
  Widget build(BuildContext context) {
    if (_toggle) {
      final onToggled = _onToggled;
      return ParfaitChip(
        label: label,
        selected: selected,
        avatar: avatar,
        tooltip: tooltip,
        showCheckmark: true,
        emitHaptics: false,
        onSelected: onToggled == null
            ? null
            : (value) {
                value ? AppHaptics.toggleOn() : AppHaptics.toggleOff();
                onToggled(value);
              },
      );
    }
    final onSelected = _onSelected;
    return ParfaitChip(
      label: label,
      selected: selected,
      avatar: avatar,
      tooltip: tooltip,
      emitHaptics: false,
      onSelected: onSelected == null
          ? null
          : (_) {
              if (selected) return;
              AppHaptics.select();
              onSelected();
            },
    );
  }
}
