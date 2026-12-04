import 'package:flutter/widgets.dart';

import '../../haptics/app_haptics.dart';
import '../../icons/ui_icons.dart';
import '../primitives/parfait_surface.dart';
import '../primitives/parfait_tappable.dart';
import '../primitives/parfait_tooltip.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_color_engine.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';

/// Custom non-Material choice/filter/tag pill (`FB-12` single haptic owner).
class ParfaitChip extends StatelessWidget {
  const ParfaitChip({
    super.key,
    required this.label,
    this.selected = false,
    this.onSelected,
    this.onTap,
    this.avatar,
    this.trailing,
    this.showCheckmark = false,
    this.onDeleted,
    this.deleteTooltip,
    this.tooltip,
    this.emitHaptics = true,
    this.pill = false,
  });

  final Widget label;
  final bool selected;
  final ValueChanged<bool>? onSelected;
  final VoidCallback? onTap;
  final Widget? avatar;
  final Widget? trailing;
  final bool showCheckmark;
  final VoidCallback? onDeleted;
  final String? deleteTooltip;
  final String? tooltip;
  final bool emitHaptics;
  final bool pill;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final enabled = onSelected != null || onTap != null;
    final radius = pill ? ParfaitShape.pill : ParfaitShape.chip;
    final elevated = SurfaceScope.isElevatedOf(context);
    final bg = selected
        ? colors.accentSoft
        : SurfaceScope.resolveColor(
            colors,
            level: SurfaceLevel.inset,
            elevated: elevated,
          );
    final fg = !enabled
        ? colors.textTertiary
        : selected
        ? colors.accentText
        : colors.textPrimary;

    final chip = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: ParfaitSpacing.touchMin),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: ParfaitSurface(
          color: bg,
          borderRadius: radius,
          borderSide: selected
              ? BorderSide(color: colors.accentSoftBorder)
              : BorderSide.none,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: ParfaitTappable(
                  selected: selected,
                  enabled: enabled,
                  scaleOnPress: true,
                  borderRadius: radius,
                  hoverColor: colors.hoverOverlay,
                  highlightColor: colors.pressOverlay,
                  focusRingColor: colors.focusRing,
                  onTap: !enabled
                      ? null
                      : () {
                          if (emitHaptics) AppHaptics.select();
                          if (onSelected != null) {
                            onSelected!(!selected);
                          } else {
                            onTap?.call();
                          }
                        },
                  child: Padding(
                    padding: EdgeInsetsDirectional.only(
                      start: ParfaitSpacing.md,
                      end: onDeleted == null
                          ? ParfaitSpacing.md
                          : ParfaitSpacing.xs,
                      top: ParfaitSpacing.sm,
                      bottom: ParfaitSpacing.sm,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (showCheckmark && selected) ...[
                          Icon(UiIcons.check, size: 15, color: fg),
                          const SizedBox(width: ParfaitSpacing.xs),
                        ] else if (avatar != null) ...[
                          IconTheme.merge(
                            data: IconThemeData(color: fg, size: 16),
                            child: avatar!,
                          ),
                          const SizedBox(width: ParfaitSpacing.xs),
                        ],
                        Flexible(
                          child: DefaultTextStyle.merge(
                            style: theme.typography.labelMedium.copyWith(
                              color: fg,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                            ),
                            child: label,
                          ),
                        ),
                        if (trailing != null) ...[
                          const SizedBox(width: ParfaitSpacing.xs),
                          IconTheme.merge(
                            data: IconThemeData(color: fg, size: 16),
                            child: trailing!,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              if (onDeleted != null) _buildDeleteButton(colors, fg),
            ],
          ),
        ),
      ),
    );
    if (tooltip case final tip? when tip.isNotEmpty) {
      return ParfaitTooltip(message: tip, child: chip);
    }
    return chip;
  }

  Widget _buildDeleteButton(ParfaitColorTokens colors, Color fg) {
    final button = ParfaitTappable(
      onTap: onDeleted,
      semanticLabel: deleteTooltip,
      borderRadius: ParfaitShape.pill,
      hoverColor: colors.hoverOverlay,
      highlightColor: colors.pressOverlay,
      focusRingColor: colors.focusRing,
      child: Padding(
        padding: ParfaitSpacing.allSm,
        child: Icon(UiIcons.close, size: 14, color: fg),
      ),
    );
    if (deleteTooltip case final tip? when tip.isNotEmpty) {
      return ParfaitTooltip(message: tip, child: button);
    }
    return button;
  }
}
