import 'package:flutter/widgets.dart';

import '../primitives/parfait_surface.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';
import '../tokens/parfait_typography.dart';

enum ParfaitBadgeTone { neutral, accent, success, warning, danger, info }

/// Borderless tonal micro-badge for live counts and task/record statuses.
class ParfaitBadge extends StatelessWidget {
  const ParfaitBadge({
    super.key,
    required this.label,
    this.tone = ParfaitBadgeTone.neutral,
    this.icon,
    this.tabular = true,
  });

  final String label;
  final ParfaitBadgeTone tone;
  final IconData? icon;
  final bool tabular;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final (bg, fg) = switch (tone) {
      ParfaitBadgeTone.neutral => (
        SurfaceScope.resolveSurface(context, level: SurfaceLevel.inset),
        colors.textSecondary,
      ),
      ParfaitBadgeTone.accent => (colors.accentSoft, colors.accentText),
      ParfaitBadgeTone.success => (colors.successSoft, colors.success),
      ParfaitBadgeTone.warning => (colors.warningSoft, colors.warning),
      ParfaitBadgeTone.danger => (colors.dangerSoft, colors.danger),
      ParfaitBadgeTone.info => (colors.infoSoft, colors.info),
    };
    final style = theme.typography.labelSmall.copyWith(
      color: fg,
      fontWeight: FontWeight.w600,
    );
    return ParfaitSurface(
      color: bg,
      borderRadius: ParfaitShape.pill,
      padding: const EdgeInsets.symmetric(
        horizontal: ParfaitSpacing.sm,
        vertical: ParfaitSpacing.xs,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: fg),
            const SizedBox(width: ParfaitSpacing.xs),
          ],
          Text(
            label,
            style: tabular ? ParfaitTypography.tabular(style) : style,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

/// Pure-widgets overlay corner badge anchoring a compact [ParfaitBadge] onto
/// the trailing-top corner of an icon or control (`0` `material_ui`).
class ParfaitBadgeOverlay extends StatelessWidget {
  const ParfaitBadgeOverlay({
    super.key,
    required this.label,
    required this.child,
    this.tone = ParfaitBadgeTone.accent,
    this.visible = true,
    this.excludeSemantics = true,
  });

  final String label;
  final Widget child;
  final ParfaitBadgeTone tone;
  final bool visible;
  final bool excludeSemantics;

  @override
  Widget build(BuildContext context) {
    if (!visible || label.isEmpty) return child;
    final badge = IgnorePointer(
      child: ParfaitBadge(label: label, tone: tone),
    );
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        PositionedDirectional(
          top: -6,
          end: -8,
          child: excludeSemantics ? ExcludeSemantics(child: badge) : badge,
        ),
      ],
    );
  }
}
