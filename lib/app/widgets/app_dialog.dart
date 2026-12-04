import 'package:material_ui/material_ui.dart';

import '../ui/overlays/parfait_dialog.dart';
import '../ui/theme/parfait_theme_data.dart';

/// Shared alert/confirmation dialog backed by [ParfaitDialog].
///
/// Keeps an inner transparent [Material] during the M1/M2 transition so any
/// remaining Material children inside dialogs keep ink, text styles, and focus
/// semantics until every dialog child finishes migrating to `lib/app/ui/`.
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
    final theme = ParfaitTheme.of(context);
    final bodyStyle = theme.typography.bodyMedium.copyWith(
      color: theme.colors.textSecondary,
    );

    return ParfaitDialog(
      title: title,
      content: content,
      actions: actions,
      scrollable: scrollable,
      contentWrapper: (_, child) => Material(
        type: MaterialType.transparency,
        textStyle: bodyStyle,
        child: child,
      ),
    );
  }
}
