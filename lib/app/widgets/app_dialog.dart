import 'package:material_ui/material_ui.dart';

import '../theme/func_semantic_tokens.dart';
import '../ui/overlays/parfait_dialog.dart';

/// Shared alert/confirmation dialog backed by [ParfaitDialog].
///
/// Renders [title], [content], and [actions] inside an inner transparent
/// [Material] during the M1 transition so legacy inputs and buttons keep ink,
/// text styles, and focus semantics.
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
    final theme = Theme.of(context);
    final tokens = FuncSemanticTokens.of(context);
    final dark = theme.brightness == Brightness.dark;
    final background = dark
        ? theme.colorScheme.surfaceContainerHigh
        : theme.colorScheme.surfaceContainerLowest;
    final titleStyle = (theme.textTheme.titleMedium ?? tokens.title).copyWith(
      color: tokens.contentPrimary,
      fontWeight: FontWeight.w600,
    );
    final bodyStyle = (theme.textTheme.bodyMedium ?? tokens.body).copyWith(
      color: tokens.contentSecondary,
    );

    return ParfaitDialog(
      backgroundColor: background,
      brightness: theme.brightness,
      borderSide: dark
          ? BorderSide(color: tokens.neutralHairline)
          : BorderSide.none,
      titleStyle: titleStyle,
      bodyStyle: bodyStyle,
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
