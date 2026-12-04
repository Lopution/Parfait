import 'package:flutter/widgets.dart';

import '../ui/controls/parfait_switch.dart';

/// App switch wrapper backed by pure-widgets [ParfaitSwitch].
class AppSwitch extends StatelessWidget {
  const AppSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.locked = false,
    this.lockedIcon,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool locked;
  final IconData? lockedIcon;

  static const trackWidth = ParfaitSwitch.trackWidth;
  static const trackHeight = ParfaitSwitch.trackHeight;

  @override
  Widget build(BuildContext context) => ParfaitSwitch(
    value: value,
    onChanged: onChanged,
    locked: locked,
    lockedIcon: lockedIcon,
  );
}
