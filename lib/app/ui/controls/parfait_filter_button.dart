import 'package:flutter/widgets.dart';

import '../../icons/ui_icons.dart';
import '../primitives/parfait_surface.dart';
import '../primitives/parfait_tappable.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';

/// Borderless tonal dropdown filter pill using the double-chevron picker glyph
/// (`UiIcons.dropdown` `⌄⌃`) to distinguish inline pickers from drilldowns.
class ParfaitFilterButton extends StatelessWidget {
  const ParfaitFilterButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.leadingIcon,
    this.active = false,
    this.semanticLabel,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? leadingIcon;
  final bool active;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final enabled = onPressed != null;
    final bg = active
        ? colors.accentSoft
        : SurfaceScope.resolveColor(
            colors,
            level: SurfaceLevel.inset,
            elevated: SurfaceScope.isElevatedOf(context),
          );
    final fg = !enabled
        ? colors.textTertiary
        : active
        ? colors.accentText
        : colors.textPrimary;

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: ParfaitSpacing.touchMin),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: ParfaitSurface(
          color: bg,
          borderRadius: ParfaitShape.pill,
          child: ParfaitTappable(
            onTap: onPressed,
            enabled: enabled,
            scaleOnPress: true,
            semanticLabel: semanticLabel ?? label,
            borderRadius: ParfaitShape.pill,
            hoverColor: colors.hoverOverlay,
            highlightColor: colors.pressOverlay,
            focusRingColor: colors.focusRing,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: ParfaitSpacing.md,
                vertical: ParfaitSpacing.sm,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (leadingIcon != null) ...[
                    Icon(leadingIcon, size: 15, color: fg),
                    const SizedBox(width: ParfaitSpacing.xs),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      style: theme.typography.labelMedium.copyWith(
                        color: fg,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: ParfaitSpacing.xs),
                  Icon(
                    UiIcons.dropdown,
                    size: 14,
                    color: active ? colors.accentText : colors.textSecondary,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
