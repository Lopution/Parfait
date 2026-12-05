import 'package:flutter/widgets.dart';

import '../primitives/parfait_divider.dart';
import '../primitives/parfait_surface.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';

/// Pure-widgets grouped container (`0` `material_ui` imports).
///
/// Renders optional header, continuous-superellipse card housing [children]
/// separated by symmetrically inset [ParfaitDivider]s, and optional footnote below.
/// Light cards sitting on [SurfaceCanvas.grouped] render borderless pure white;
/// cards on [SurfaceCanvas.gallery] add a subtle hairline border.
class ParfaitGroup extends StatelessWidget {
  const ParfaitGroup({
    super.key,
    this.header,
    this.footer,
    required this.children,
    this.showDividers = true,
    this.dividerIndent = ParfaitSpacing.lg,
    this.margin,
    this.borderRadius = ParfaitShape.group,
  });

  final Widget? header;
  final Widget? footer;
  final List<Widget> children;
  final bool showDividers;
  final double dividerIndent;
  final EdgeInsetsGeometry? margin;
  final BorderRadiusGeometry borderRadius;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final canvas = SurfaceScope.canvasOf(context);
    final groupColor = SurfaceScope.resolveSurface(
      context,
      level: SurfaceLevel.group,
    );
    final borderSide = !theme.isDark && canvas == SurfaceCanvas.gallery
        ? BorderSide(color: colors.divider)
        : BorderSide.none;

    return Padding(
      padding:
          margin ??
          const EdgeInsets.fromLTRB(
            ParfaitSpacing.lg,
            0,
            ParfaitSpacing.lg,
            ParfaitSpacing.xl,
          ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (header != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                ParfaitSpacing.lg,
                0,
                ParfaitSpacing.lg,
                ParfaitSpacing.sm,
              ),
              child: DefaultTextStyle.merge(
                style: theme.typography.titleSmall.copyWith(
                  color: colors.textSecondary,
                ),
                child: Semantics(header: true, child: header),
              ),
            ),
          if (children.isNotEmpty)
            SurfaceScope(
              level: SurfaceLevel.group,
              child: ParfaitSurface(
                color: groupColor,
                borderRadius: borderRadius,
                borderSide: borderSide,
                clipContent: true,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < children.length; i++) ...[
                      if (showDividers && i > 0)
                        ParfaitDivider(
                          indent: dividerIndent,
                          endIndent: dividerIndent,
                        ),
                      children[i],
                    ],
                  ],
                ),
              ),
            ),
          if (footer != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                ParfaitSpacing.lg,
                ParfaitSpacing.sm,
                ParfaitSpacing.lg,
                0,
              ),
              child: DefaultTextStyle.merge(
                style: theme.typography.bodySmall.copyWith(
                  color: colors.textSecondary,
                ),
                child: footer!,
              ),
            ),
        ],
      ),
    );
  }
}
