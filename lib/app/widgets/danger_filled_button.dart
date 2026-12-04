import 'package:flutter/widgets.dart';

import '../ui/controls/parfait_button.dart';

/// The confirm of a dialog whose action cannot be undone (removing an
/// account, deleting a comment or a file): a filled button in the danger
/// colours (`THEME-07`, `0` `material_ui`).
class DangerFilledButton extends StatelessWidget {
  const DangerFilledButton({
    super.key,
    required this.onPressed,
    required this.child,
  });

  final VoidCallback? onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      ParfaitButton.danger(onPressed: onPressed, child: child);
}
