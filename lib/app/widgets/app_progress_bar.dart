import 'package:material_ui/material_ui.dart';

import '../theme/func_semantic_tokens.dart';
import '../ui/controls/parfait_progress.dart';

/// Shared linear progress bar backed by [ParfaitProgressBar].
class AppProgressBar extends StatelessWidget {
  const AppProgressBar({
    super.key,
    this.value,
    this.minHeight,
    this.semanticsLabel,
  });

  final double? value;
  final double? minHeight;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = FuncSemanticTokens.of(context);
    return ParfaitProgressBar(
      value: value,
      height: minHeight ?? 4,
      semanticsLabel: semanticsLabel,
      trackColor: tokens.surfaceRaised,
      fillColor: theme.colorScheme.primary,
    );
  }
}
