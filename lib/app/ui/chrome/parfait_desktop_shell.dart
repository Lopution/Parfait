import 'package:flutter/widgets.dart';

import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';

/// Full-height desktop sidebar surface container separating navigation chrome
/// cleanly from the gallery canvas via [SurfaceScope] luminance tiers
/// (`0` `material_ui`).
class ParfaitDesktopSidebarSurface extends StatelessWidget {
  const ParfaitDesktopSidebarSurface({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    return SurfaceScope(
      canvas: SurfaceCanvas.grouped,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaces.pageGrouped,
          border: BorderDirectional(end: BorderSide(color: colors.divider)),
        ),
        child: child,
      ),
    );
  }
}
