import 'package:material_ui/material_ui.dart';

import '../motion/motion_tokens.dart';
import '../motion/press_scale.dart';
import '../theme/func_semantic_tokens.dart';

/// The large pill action of the onboarding and login pages: a brand fill,
/// or [outlined] and neutral for the second of two side-by-side actions,
/// so the accent marks only the first.
/// Both take their colours from the theme, so they follow dark mode and
/// system colours.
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
    const radius = FuncShape.pill;
    final scheme = Theme.of(context).colorScheme;
    final tokens = FuncSemanticTokens.of(context);
    final enabled = onPressed != null;
    return PressScale(
      enabled: enabled,
      scale: MotionTokens.pillPressScale,
      child: Material(
        color: outlined
            ? Colors.transparent
            : enabled
            ? tokens.brand
            : scheme.onSurface.withValues(alpha: 0.12),
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: outlined
              ? BorderSide(
                  color: enabled
                      ? tokens.neutralHairline
                      : scheme.onSurface.withValues(alpha: 0.12),
                )
              : BorderSide.none,
        ),
        child: InkWell(
          borderRadius: radius,
          overlayColor: pressScaleInkOverlay,
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: FuncSpacing.lg,
              vertical: FuncSpacing.lg,
            ),
            child: Center(
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: !enabled
                      ? scheme.onSurface.withValues(alpha: 0.38)
                      : outlined
                      ? scheme.onSurface
                      : tokens.onBrand,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
