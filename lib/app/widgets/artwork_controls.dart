import 'package:flutter/widgets.dart';

import '../ui/primitives/parfait_surface.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/theme/surface_scope.dart';
import '../ui/tokens/parfait_elevation.dart';
import '../ui/tokens/parfait_shape.dart';

/// Clean floating-chrome presentation for controls placed over artwork (R6).
///
/// Replaces the legacy 18-shadow text-outline halo with crisp floating pill
/// containers ([pill]) or a lightweight 1-shadow icon contrast theme (zero
/// multi-pass blurred glyph rings).
class ArtworkControls extends StatelessWidget {
  const ArtworkControls({
    super.key,
    required this.child,
    this.glyph,
    this.halo,
  });

  final Widget child;
  final Color? glyph;
  final Color? halo;

  /// Wraps a control or action cluster in a high-contrast floating capsule
  /// that remains clearly legible over bright white or dark artwork alike.
  static Widget pill({
    required BuildContext context,
    required Widget child,
    EdgeInsetsGeometry? padding,
    bool darkSurface = false,
  }) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final bg = darkSurface
        ? const Color(0xB8141418)
        : colors.surfaces.floating.withValues(
            alpha: theme.isDark ? 0.86 : 0.90,
          );
    final border = darkSurface
        ? const Color(0x38FFFFFF)
        : colors.specularBorder;
    return RepaintBoundary(
      child: ParfaitSurface(
        color: bg,
        borderRadius: ParfaitShape.pill,
        borderSide: BorderSide(color: border),
        shadows: theme.isDark || darkSurface
            ? ParfaitElevation.floatingDark
            : ParfaitElevation.floatingLight,
        padding: padding,
        clipContent: true,
        child: child,
      ),
    );
  }

  /// Lightweight icon contrast theme (single crisp drop shadow instead of 18
  /// stacked halos) for unboxed icons transitioning over artwork.
  static IconThemeData iconTheme(
    BuildContext context, {
    Color? glyph,
    Color? halo,
  }) {
    final colors = ParfaitTheme.colorsOf(context);
    final fg = glyph ?? colors.textPrimary;
    final shadowColor =
        halo?.withValues(alpha: 0.45) ??
        (fg.computeLuminance() > 0.5
            ? const Color(0x73000000)
            : const Color(0x73FFFFFF));
    return IconThemeData(
      color: fg,
      shadows: [
        Shadow(color: shadowColor, offset: const Offset(0, 1), blurRadius: 3),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final icons = iconTheme(context, glyph: glyph, halo: halo);
    return ArtworkControlsScope(
      iconTheme: icons,
      child: IconTheme.merge(data: icons, child: child),
    );
  }
}
