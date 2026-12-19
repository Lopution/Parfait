import 'package:flutter/widgets.dart';

import '../theme/surface_scope.dart';
import '../tokens/parfait_shape.dart';

/// Non-Material continuous superellipse surface primitive.
///
/// Rendering invariants:
/// - Ambient [shadows] paint through an outer [ShapeDecoration] matching
///   [RoundedSuperellipseBorder] so shadow corners align with the continuous
///   superellipse geometry (omitted completely when [shadows] is empty).
/// - Surface fill and [borderSide] paint via [ShapeDecoration] with
///   [RoundedSuperellipseBorder] (`canvas.drawRSuperellipse`).
/// - Child clipping uses Flutter's hardware [ClipRSuperellipse] only when
///   [clipContent] is `true` (default `false` avoids unneeded clip layers),
///   never `ClipPath(ShapeBorderClipper(...))`.
class ParfaitSurface extends StatelessWidget {
  const ParfaitSurface({
    super.key,
    this.color,
    this.level,
    this.borderRadius = ParfaitShape.card,
    this.borderSide = BorderSide.none,
    this.shadows = const <BoxShadow>[],
    this.clipContent = false,
    this.padding,
    this.child,
  }) : assert(color != null || level != null);

  final Color? color;
  final SurfaceLevel? level;
  final BorderRadiusGeometry borderRadius;
  final BorderSide borderSide;
  final List<BoxShadow> shadows;
  final bool clipContent;
  final EdgeInsetsGeometry? padding;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final resolvedColor =
        color ?? SurfaceScope.resolveSurface(context, level: level!);
    Widget? content = child;
    if (content != null && padding != null) {
      content = Padding(padding: padding!, child: content);
    }
    if (content != null && clipContent) {
      content = ClipRSuperellipse(
        borderRadius: borderRadius,
        clipBehavior: Clip.antiAlias,
        child: content,
      );
    }
    Widget surface = DecoratedBox(
      decoration: ShapeDecoration(
        color: resolvedColor,
        shape: ParfaitShape.superellipse(borderRadius, side: borderSide),
      ),
      child: content,
    );
    if (shadows.isNotEmpty) {
      surface = DecoratedBox(
        decoration: ShapeDecoration(
          shape: ParfaitShape.superellipse(borderRadius),
          shadows: shadows,
        ),
        child: surface,
      );
    }
    return surface;
  }
}
