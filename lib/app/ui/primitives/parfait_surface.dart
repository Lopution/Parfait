import 'package:flutter/widgets.dart';

import '../tokens/parfait_shape.dart';

/// Non-Material continuous superellipse surface primitive.
///
/// Rendering invariants:
/// - Ambient [shadows] paint through an outer [BoxDecoration] so Impeller/Skia
///   hit their offscreen-free analytical `RRect` Gaussian blur fast path
///   (omitted completely when [shadows] is empty).
/// - Surface fill and [borderSide] paint via [ShapeDecoration] with
///   [RoundedSuperellipseBorder] (`canvas.drawRSuperellipse`).
/// - Child clipping uses Flutter's hardware [ClipRSuperellipse] only when
///   [clipContent] is `true` (default `false` avoids unneeded clip layers),
///   never `ClipPath(ShapeBorderClipper(...))`.
class ParfaitSurface extends StatelessWidget {
  const ParfaitSurface({
    super.key,
    required this.color,
    this.borderRadius = ParfaitShape.card,
    this.borderSide = BorderSide.none,
    this.shadows = const <BoxShadow>[],
    this.clipContent = false,
    this.padding,
    this.child,
  });

  final Color color;
  final BorderRadiusGeometry borderRadius;
  final BorderSide borderSide;
  final List<BoxShadow> shadows;
  final bool clipContent;
  final EdgeInsetsGeometry? padding;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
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
        color: color,
        shape: ParfaitShape.superellipse(borderRadius, side: borderSide),
      ),
      child: content,
    );
    if (shadows.isNotEmpty) {
      surface = DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          boxShadow: shadows,
        ),
        child: surface,
      );
    }
    return surface;
  }
}
