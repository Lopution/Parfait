import 'package:flutter/widgets.dart';

import '../../icons/ui_icons.dart';
import '../../widgets/fit_label.dart';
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
    this.minWidth,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? leadingIcon;
  final bool active;
  final String? semanticLabel;
  final double? minWidth;

  static const double _leadingIconSize = 15;
  static const double _dropdownIconSize = 14;

  /// Total pill width that fits the widest label in [labels] without shifting
  /// siblings when the selected option changes.
  static double measureMinWidth(
    BuildContext context,
    Iterable<String> labels, {
    bool hasLeadingIcon = false,
  }) {
    final style = ParfaitTheme.typographyOf(context).labelMedium
        .copyWith(fontWeight: FontWeight.w500);
    final labelWidth = LabelFit.maxWidth(context, labels, style);
    final chromeWidth =
        ParfaitSpacing.md * 2 +
        (hasLeadingIcon ? _leadingIconSize + ParfaitSpacing.xs : 0) +
        ParfaitSpacing.xs +
        _dropdownIconSize;
    return labelWidth + chromeWidth;
  }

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

    final pill = ParfaitSurface(
      color: bg,
      borderRadius: ParfaitShape.pill,
      padding: const EdgeInsets.symmetric(
        horizontal: ParfaitSpacing.md,
        vertical: ParfaitSpacing.sm,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (leadingIcon != null) ...[
            Icon(leadingIcon, size: _leadingIconSize, color: fg),
            const SizedBox(width: ParfaitSpacing.xs),
          ],
          Flexible(
            child: Text(
              label,
              style: theme.typography.labelMedium.copyWith(
                color: fg,
                fontWeight: FontWeight.w500,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: ParfaitSpacing.xs),
          Icon(
            UiIcons.dropdown,
            size: _dropdownIconSize,
            color: active ? colors.accentText : colors.textSecondary,
          ),
        ],
      ),
    );
    return ParfaitTappable(
      onTap: onPressed,
      enabled: enabled,
      scaleOnPress: true,
      semanticLabel: semanticLabel ?? label,
      borderRadius: ParfaitShape.pill,
      minHitSize: const Size(0, ParfaitSpacing.touchMin),
      child: minWidth == null
          ? pill
          : ConstrainedBox(
              constraints: BoxConstraints(minWidth: minWidth!),
              child: pill,
            ),
    );
  }
}
