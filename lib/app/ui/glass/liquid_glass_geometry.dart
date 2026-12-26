import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'liquid_glass_style.dart';

/// Maximum number of goo pills encoded in `uPills[6]`.
const int kGlassGooPills = 6;

/// Zero-filled uniform slice for panes without goo pill outlines.
final List<double> kGlassNoGoo = List<double>.unmodifiable(
  List<double>.filled(10 * kGlassGooPills + 8, 0),
);

/// Superellipse octant parameters matching Impeller's
/// `impeller/geometry/round_superellipse_param.cc`.
typedef SuperellipseOctant = ({
  double n,
  Offset joint,
  Offset center,
  double radius,
});

const SuperellipseOctant _noOctant = (
  n: 0,
  joint: Offset.zero,
  center: Offset.zero,
  radius: 0,
);

const _octantGap = 1 - math.sqrt1_2;

/// By the ratio of an octant's side to its radius: `n` and `1 / (1 - xJ / a)`.
const _octantFits = [
  (2.0, 2.00000000, 1.13276676),
  (2.1, 2.18349805, 1.20311921),
  (2.2, 2.33888662, 1.28698796),
  (2.3, 2.48660575, 1.36351941),
  (2.4, 2.62226596, 1.44717976),
  (2.5, 2.75148990, 1.53385819),
  (3.0, 3.36298265, 1.98288283),
  (3.5, 4.08649929, 2.23811846),
  (4.0, 4.85481134, 2.47563463),
  (4.5, 5.62945551, 2.72948597),
  (5.0, 6.43023796, 2.98020421),
];

(double, double) _octantFit(double ratio) {
  final (lastRatio, lastN, lastK) = _octantFits.last;
  final past = ratio - lastRatio;
  if (past > 0) {
    return (lastN + 1.559599389 * past, 1 - 1 / (lastK + 0.522807185 * past));
  }
  var index = 0;
  while (index < _octantFits.length - 2 && ratio > _octantFits[index + 1].$1) {
    index++;
  }
  final (r0, n0, k0) = _octantFits[index];
  final (r1, n1, k1) = _octantFits[index + 1];
  final t = math.max(0.0, (ratio - r0) / (r1 - r0));
  return (ui.lerpDouble(n0, n1, t)!, 1 - 1 / ui.lerpDouble(k0, k1, t)!);
}

/// Computes one octant of Impeller's rounded superellipse (`ComputeOctant` in
/// `round_superellipse_param.cc`), consumed by `cornerInset` in the shader.
SuperellipseOctant superellipseOctant(double a, double radius) {
  if (radius <= 1e-3 || a <= 0) {
    return _noOctant;
  }
  final (n, jointAt) = _octantFit(a * 2 / radius);
  final joint = Offset(
    jointAt * a,
    math.pow(1 - math.pow(jointAt, n), 1 / n) * a,
  );
  final tangent = math.pow(joint.dx / joint.dy, n - 1);
  final diagonal = (joint.dx - tangent * joint.dy) / (1 - tangent);
  final meet = a - _octantGap * radius;
  final arc = (meet - diagonal) * math.sqrt2;
  final chord = Offset(meet, meet) - joint;
  final reach = math.sqrt(math.max(0, arc * arc - chord.distanceSquared / 4));
  final center =
      (joint + Offset(meet, meet)) / 2 +
      Offset(chord.dy, -chord.dx) / chord.distance * reach;
  return (n: n, joint: joint, center: center, radius: arc);
}

List<double> _cornerCurve(double halfWidth, double halfHeight, double radius) {
  final along = superellipseOctant(halfWidth, radius);
  final across = superellipseOctant(halfHeight, radius);
  return [
    along.n,
    along.joint.dx,
    along.joint.dy,
    along.radius,
    across.n,
    across.joint.dx,
    across.joint.dy,
    across.radius,
    along.center.dx,
    along.center.dy,
    across.center.dx,
    across.center.dy,
  ];
}

/// Encodes all four superellipse corners into the 48 floats of `uCurves[12]`.
List<double> liquidGlassCornerCurves(Size size, BorderRadius corners) {
  final halfWidth = size.width * 0.5;
  final halfHeight = size.height * 0.5;
  return [
    for (final radius in [
      corners.topLeft.x,
      corners.topRight.x,
      corners.bottomRight.x,
      corners.bottomLeft.x,
    ])
      ..._cornerCurve(halfWidth, halfHeight, radius),
  ];
}

/// Computes the interior rectangle where no rim effect (bevel, highlight,
/// hairline, dispersion, or shine bands) reaches, enabling the shader's inner
/// fast path. Returns [Rect.zero] for outward lenses or end-shaded panes.
Rect liquidGlassInner(
  Rect inscribed,
  double radius,
  Size size,
  LiquidGlassStyle style, {
  required bool shine,
}) {
  if (style.refraction < 0 || style.endShade != 0) {
    return Rect.zero;
  }
  final halfMinor = size.shortestSide * 0.5;
  final rimReach = [
    kGlassRimReach,
    kGlassHairlineWidth + style.rimWidth,
    if (shine) kGlassShineMaxDepth,
  ].reduce(math.max);
  final shaderBevel = math.min(style.bevel, halfMinor * 0.5);
  final depth =
      math.max(shaderBevel, rimReach + kGlassCornerGap * halfMinor) + 0.01;
  final withinCornerArc = math.max(radius - depth, 0.0) * (1 - math.sqrt1_2);
  final inner = inscribed.deflate(depth + withinCornerArc);
  return inner.isEmpty ? Rect.zero : inner;
}

/// Saturation + brightness 4x5 matrix for Skia fallback compositing.
List<double> glassOpticsMatrix(double saturation, double brightness) {
  final red = 0.2126 * brightness;
  final green = 0.7152 * brightness;
  final blue = 0.0722 * brightness;
  final rest = 1 - saturation;
  final kept = saturation * brightness;
  return [
    red * rest + kept, green * rest, blue * rest, 0, 0, //
    red * rest, green * rest + kept, blue * rest, 0, 0,
    red * rest, green * rest, blue * rest + kept, 0, 0,
    0, 0, 0, 1, 0,
  ];
}

/// Value-compared float buffer for shader uniform cache keys.
@immutable
class GlassFloats {
  const GlassFloats(this.values);

  final List<double> values;

  @override
  bool operator ==(Object other) =>
      other is GlassFloats && listEquals(other.values, values);

  @override
  int get hashCode => Object.hashAll(values);
}

/// Shader-facing geometry descriptor for a placed glass pane.
typedef GlassGeometry = ({
  BorderRadius corners,
  LiquidGlassRim? rim,
  (Rect, double)? inscribed,
  GlassFloats? pills,
});

/// Shape outline of a glass pane: either a superellipse rounded rectangle or
/// blended goo pills.
sealed class LiquidGlassShape {
  const LiquidGlassShape();

  PlacedGlassShape place(Rect rect);
}

/// Superellipse rounded rectangle whose corners clamp to half the short side.
/// Casts [shadows] post-pane outside its clip so shadows never bleed into glass.
final class LiquidGlassCorners extends LiquidGlassShape {
  const LiquidGlassCorners(this.radius, {this.shadows = const [], this.rim});

  LiquidGlassCorners.circular(
    double radius, {
    this.shadows = const [],
    this.rim,
  }) : radius = BorderRadius.circular(radius);

  /// Stadium / circle outline (corners clamp automatically to `shortestSide / 2`).
  const LiquidGlassCorners.pill({this.shadows = const [], this.rim})
    : radius = const BorderRadius.all(Radius.circular(double.infinity));

  final BorderRadius radius;
  final List<BoxShadow> shadows;
  final LiquidGlassRim? rim;

  @override
  PlacedGlassCorners place(Rect rect) {
    final half = rect.shortestSide * 0.5;
    final limit = Radius.circular(half);
    return PlacedGlassCorners(
      rect,
      BorderRadius.only(
        topLeft: radius.topLeft.clamp(maximum: limit),
        topRight: radius.topRight.clamp(maximum: limit),
        bottomLeft: radius.bottomLeft.clamp(maximum: limit),
        bottomRight: radius.bottomRight.clamp(maximum: limit),
      ),
      rim,
    );
  }
}

/// Blended pill outline (`uPills[6]`) for morphing surfaces.
final class LiquidGlassGoo extends LiquidGlassShape {
  const LiquidGlassGoo(this.path, this.pills, this.blends, {this.firstRadius})
    : assert(pills.length <= kGlassGooPills);

  final Path path;
  final List<Rect> pills;
  final List<double> blends;
  final double? firstRadius;

  @override
  PlacedGlassShape place(Rect rect) =>
      PlacedGlassGoo(path.shift(rect.topLeft), (
        corners: BorderRadius.zero,
        rim: null,
        inscribed: _inscribed,
        pills: GlassFloats(_uniforms),
      ));

  (Rect, double)? get _inscribed {
    if (pills.isEmpty) {
      return null;
    }
    final first = pills.first;
    final round = first.shortestSide * 0.5;
    final radius = firstRadius ?? 0.0;
    return (first, radius > 0 ? math.min(radius, round) : round);
  }

  List<double> get _uniforms {
    final octants = [
      for (var index = 0; index < kGlassGooPills; index++)
        index < pills.length
            ? superellipseOctant(
                pills[index].longestSide * 0.5,
                pills[index].shortestSide * 0.5,
              )
            : _noOctant,
    ];
    return [
      for (var index = 0; index < kGlassGooPills; index++)
        if (index < pills.length) ...[
          pills[index].center.dx,
          pills[index].center.dy,
          pills[index].width * 0.5,
          pills[index].height * 0.5,
        ] else ...const [0.0, 0.0, 0.0, 0.0],
      pills.length.toDouble(),
      for (var index = 1; index < kGlassGooPills; index++)
        index < pills.length ? blends[index - 1] : 0.0,
      firstRadius ?? 0.0,
      0.0,
      for (final (:n, :joint, :radius, center: _) in octants) ...[
        n,
        joint.dx,
        joint.dy,
        radius,
      ],
      for (final octant in octants) ...[octant.center.dx, octant.center.dy],
    ];
  }
}

/// Concrete [LiquidGlassShape] bound to a pane's paint rect.
sealed class PlacedGlassShape {
  GlassGeometry get geometry;

  void pushClip(ui.SceneBuilder builder);

  void clip(Canvas canvas);

  void draw(Canvas canvas, Paint paint);

  /// Strokes [width] inward from the shape's boundary.
  void stroke(Canvas canvas, Paint paint, double width);
}

@immutable
final class PlacedGlassCorners extends PlacedGlassShape {
  PlacedGlassCorners(this.rect, this.corners, this.rim);

  final Rect rect;
  final BorderRadius corners;
  final LiquidGlassRim? rim;

  RSuperellipse get _outline => corners.toRSuperellipse(rect);

  @override
  late final GlassGeometry geometry = (
    corners: corners,
    rim: rim,
    inscribed: (
      Offset.zero & rect.size,
      [
        corners.topLeft.x,
        corners.topRight.x,
        corners.bottomRight.x,
        corners.bottomLeft.x,
      ].reduce(math.max),
    ),
    pills: null,
  );

  @override
  void pushClip(ui.SceneBuilder builder) =>
      builder.pushClipRSuperellipse(_outline);

  @override
  void clip(Canvas canvas) => canvas.clipRSuperellipse(_outline);

  @override
  void draw(Canvas canvas, Paint paint) =>
      canvas.drawRSuperellipse(_outline, paint);

  @override
  void stroke(Canvas canvas, Paint paint, double width) =>
      canvas.drawRSuperellipse(
        _outline.deflate(width * 0.5),
        paint..strokeWidth = width,
      );

  @override
  bool operator ==(Object other) =>
      other is PlacedGlassCorners &&
      other.rect == rect &&
      other.corners == corners &&
      other.rim == rim;

  @override
  int get hashCode => Object.hash(rect, corners, rim);
}

final class PlacedGlassGoo extends PlacedGlassShape {
  PlacedGlassGoo(this.path, this.geometry);

  final Path path;

  @override
  final GlassGeometry geometry;

  @override
  void pushClip(ui.SceneBuilder builder) => builder.pushClipPath(path);

  @override
  void clip(Canvas canvas) => canvas.clipPath(path);

  @override
  void draw(Canvas canvas, Paint paint) => canvas.drawPath(path, paint);

  // Under the clip, the inner half of a 2x stroke fills [width] cleanly.
  @override
  void stroke(Canvas canvas, Paint paint, double width) =>
      canvas.drawPath(path, paint..strokeWidth = width * 2);
}
