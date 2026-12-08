import 'package:flutter/widgets.dart';

import '../../l10n/context.dart';
import '../motion/app_overlays.dart';
import '../ui/controls/parfait_button.dart';
import '../ui/overlays/parfait_dialog.dart';
import 'danger_filled_button.dart';

/// Standard two-button confirmation dialog (`cancel` + primary/danger/quiet
/// confirm). Returns `true` only when the confirm button is pressed.
Future<bool> showAppConfirmDialog(
  BuildContext context, {
  String? title,
  String? content,
  String? cancelLabel,
  String? confirmLabel,
  bool destructive = false,
  bool quietConfirm = false,
  bool scrollable = false,
}) async {
  final l10n = context.l10n;
  final label = confirmLabel ?? l10n.confirm;
  final confirmed = await showAppDialog<bool>(
    context: context,
    builder: (dialogContext) => ParfaitDialog(
      scrollable: scrollable,
      title: title == null ? null : Text(title),
      content: content == null ? null : Text(content),
      actions: [
        ParfaitButton.quiet(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(cancelLabel ?? l10n.cancel),
        ),
        if (destructive)
          DangerFilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(label),
          )
        else if (quietConfirm)
          ParfaitButton.quiet(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(label),
          )
        else
          ParfaitButton.primary(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(label),
          ),
      ],
    ),
  );
  return confirmed == true;
}
