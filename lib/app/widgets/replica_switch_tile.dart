import 'package:flutter/widgets.dart';

import '../haptics/app_haptics.dart';
import '../ui/containers/parfait_row.dart';
import '../ui/tokens/parfait_spacing.dart';
import 'app_switch.dart';

/// Whole-row switch owning the toggle haptic for both row and switch (`0` `material_ui`).
class ReplicaSwitchTile extends StatelessWidget {
  const ReplicaSwitchTile({
    super.key,
    required this.value,
    required this.title,
    required this.onTap,
    this.contentPadding = const EdgeInsets.symmetric(
      horizontal: ParfaitSpacing.lg,
      vertical: ParfaitSpacing.sm,
    ),
  });

  final bool value;
  final Widget title;
  final VoidCallback onTap;
  final EdgeInsetsGeometry contentPadding;

  void _toggle() {
    value ? AppHaptics.toggleOff() : AppHaptics.toggleOn();
    onTap();
  }

  @override
  Widget build(BuildContext context) {
    return MergeSemantics(
      child: Semantics(
        toggled: value,
        enabled: true,
        child: ParfaitRow(
          contentPadding: contentPadding,
          title: title,
          onTap: _toggle,
          trailing: ExcludeSemantics(
            child: ExcludeFocus(
              child: AppSwitch(value: value, onChanged: (_) => _toggle()),
            ),
          ),
        ),
      ),
    );
  }
}
