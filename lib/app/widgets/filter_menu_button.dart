import 'package:flutter/widgets.dart';

import '../haptics/app_haptics.dart';
import '../icons/ui_icons.dart';
import '../ui/controls/parfait_filter_button.dart';
import 'app_menu_button.dart';

/// List filter backed by borderless tonal [ParfaitFilterButton] (`0` `material_ui`).
class FilterMenuButton<T> extends StatelessWidget {
  const FilterMenuButton({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
    this.moreLabel,
    this.onMore,
  }) : assert((moreLabel == null) == (onMore == null));

  final String label;
  final T value;
  final List<AppMenuEntry<T>> options;
  final ValueChanged<T> onChanged;
  final String? moreLabel;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final moreLabel = this.moreLabel;
    return AppMenuButton<_FilterPick<T>>(
      edge: AppMenuEdge.start,
      entries: [
        for (final option in options)
          AppMenuEntry(
            value: _ValuePick(option.value),
            label: option.label,
            icon: option.icon,
            enabled: option.enabled,
            checked: option.value == value,
          ),
        if (moreLabel != null)
          AppMenuEntry(
            value: _MorePick<T>(),
            label: moreLabel,
            icon: UiIcons.more,
          ),
      ],
      onSelected: (_, pick) {
        switch (pick) {
          case _MorePick():
            onMore!();
          case _ValuePick(:final value) when value != this.value:
            AppHaptics.select();
            onChanged(value);
          case _ValuePick():
            break;
        }
      },
      anchorBuilder: (context, toggle) =>
          ParfaitFilterButton(label: label, onPressed: toggle),
    );
  }
}

sealed class _FilterPick<T> {
  const _FilterPick();
}

class _ValuePick<T> extends _FilterPick<T> {
  const _ValuePick(this.value);

  final T value;
}

class _MorePick<T> extends _FilterPick<T> {
  const _MorePick();
}
