import 'package:flutter/widgets.dart';

import '../ui/ui.dart';

/// The large pill action of the onboarding and login pages (`0` `material_ui`).
class ReplicaButton extends StatelessWidget {
  const ReplicaButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.outlined = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool outlined;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final enabled = onPressed != null;
    final child = Text(
      label,
      textAlign: TextAlign.center,
      style: theme.typography.titleMedium.copyWith(
        color: !enabled
            ? colors.textTertiary
            : outlined
            ? colors.textPrimary
            : colors.onAccent,
        fontWeight: FontWeight.w700,
      ),
    );
    const pad = EdgeInsets.symmetric(
      horizontal: ParfaitSpacing.lg,
      vertical: ParfaitSpacing.lg,
    );
    return outlined
        ? ParfaitButton.tonal(
            onPressed: onPressed,
            expand: true,
            padding: pad,
            child: child,
          )
        : ParfaitButton.primary(
            onPressed: onPressed,
            expand: true,
            padding: pad,
            child: child,
          );
  }
}
