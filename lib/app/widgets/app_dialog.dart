import 'package:flutter/widgets.dart';

import '../ui/overlays/parfait_dialog.dart';

/// Shared alert/confirmation dialog backed by [ParfaitDialog] (`0` `material_ui`).
class AppAlertDialog extends StatelessWidget {
  const AppAlertDialog({
    super.key,
    this.title,
    this.content,
    this.actions,
    this.scrollable = false,
  });

  final Widget? title;
  final Widget? content;
  final List<Widget>? actions;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    return ParfaitDialog(
      title: title,
      content: content,
      actions: actions,
      scrollable: scrollable,
    );
  }
}
