import 'package:flutter/widgets.dart';

import '../ui/primitives/parfait_surface.dart';
import '../ui/primitives/parfait_tappable.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/theme/surface_scope.dart';
import '../ui/tokens/parfait_shape.dart';
import '../ui/tokens/parfait_spacing.dart';

/// A person as one non-Material card: the whole card activates [onTap], while
/// [trailing] (follow, account management) stays an independent hit target
/// (`0` `material_ui`).
class PersonCard extends StatelessWidget {
  const PersonCard({
    super.key,
    required this.onTap,
    required this.child,
    this.tapHint,
    this.trailing,
    this.endPadding = padding,
    this.color,
    this.borderRadius,
  });

  static const padding = ParfaitSpacing.md;

  final VoidCallback onTap;
  final Widget child;
  final String? tapHint;
  final Widget? trailing;
  final double endPadding;
  final Color? color;
  final BorderRadiusGeometry? borderRadius;

  @override
  Widget build(BuildContext context) {
    final trailing = this.trailing;
    final colors = ParfaitTheme.colorsOf(context);
    final fill =
        color ??
        SurfaceScope.resolveSurface(context, level: SurfaceLevel.group);
    final radius = borderRadius ?? ParfaitShape.card;

    return ParfaitSurface(
      color: fill,
      borderRadius: radius,
      clipContent: true,
      child: ParfaitTappable(
        onTap: onTap,
        onTapHint: tapHint,
        borderRadius: radius,
        hoverColor: colors.hoverOverlay,
        highlightColor: colors.pressOverlay,
        focusRingColor: colors.focusRing,
        minSize: const Size(0, ParfaitSpacing.touchMin),
        child: Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            padding,
            padding,
            trailing == null ? padding : endPadding,
            padding,
          ),
          child: Row(
            children: [
              Expanded(child: child),
              if (trailing != null) ...[
                const SizedBox(width: ParfaitSpacing.sm),
                trailing,
              ],
            ],
          ),
        ),
      ),
    );
  }
}
