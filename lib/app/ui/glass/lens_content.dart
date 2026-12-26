import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_shape.dart';
import 'liquid_glass_surface.dart';

const _unseenLift = 1 / 255;

/// Clear outward-refracting selection lens (`LiquidGlassStyle.lens`) that
/// fades resting [fill] out as [lift] rises from `0` to `1`.
///
/// Always isolates its capture level (`isolateLevel: true`) so it refracts the
/// outer bar/pill beneath it even if an enclosing [LiquidGlassGroup] exists.
class LensGlass extends StatelessWidget {
  const LensGlass({
    super.key,
    required this.lift,
    required this.shadow,
    this.fill,
    this.dispersion,
  });

  final double lift;

  /// Soft drop shadow at full lift (`lift == 1`), cast post-pane outside clip.
  final BoxShadow shadow;
  final Color? fill;
  final double? dispersion;

  static double seen(double lift) => lift > _unseenLift ? math.min(lift, 1) : 0;

  @override
  Widget build(BuildContext context) {
    final amount = seen(lift);
    final fillColor = fill;
    final body = fillColor == null
        ? null
        : DecoratedBox(
            decoration: ShapeDecoration(
              color: fillColor.withValues(alpha: fillColor.a * (1 - amount)),
              shape: ParfaitShape.superellipse(ParfaitShape.pill),
            ),
          );
    if (amount == 0) {
      return body ?? const SizedBox.shrink();
    }
    final colors = ParfaitTheme.colorsOf(context);
    return LiquidGlass(
      style: LiquidGlassStyle.lens(
        colors,
      ).copyWith(dispersion: dispersion).scale(amount),
      isolateLevel: true,
      shadows: [
        shadow.copyWith(
          color: shadow.color.withValues(alpha: shadow.color.a * amount),
        ),
      ],
      child: body,
    );
  }
}

/// Content clipped to a raised lens pill under Parfait's `standard` tier,
/// publishing the lens brightness boost (`1.33x` in dark mode) via [lit]
/// without allocating a second offscreen content-warp pane.
class LensContent extends StatelessWidget {
  const LensContent({
    super.key,
    required this.rect,
    required this.textDirection,
    required this.style,
    required this.child,
  });

  /// Lens bounds from the start edge of [textDirection].
  final Rect rect;
  final TextDirection textDirection;
  final LiquidGlassStyle style;
  final Widget child;

  /// Boosts [color] by the ambient [LensContent] brightness factor (e.g.
  /// `1.33x` in dark mode) for `standard`-tier unwarped magnified lens strips.
  static Color lit(BuildContext context, Color color) {
    final light =
        context.dependOnInheritedWidgetOfExactType<_LensLight>()?.light ?? 1.0;
    return Color.from(
      alpha: color.a,
      red: math.min(color.r * light, 1.0),
      green: math.min(color.g * light, 1.0),
      blue: math.min(color.b * light, 1.0),
    );
  }

  /// Directly boosts [color] by [brightness] (clamped to `[0, 1]`), for callers
  /// baking dark-mode lens brightness directly into cached label strips.
  static Color litColor(Color color, {required double brightness}) =>
      Color.from(
        alpha: color.a,
        red: math.min(color.r * brightness, 1.0),
        green: math.min(color.g * brightness, 1.0),
        blue: math.min(color.b * brightness, 1.0),
      );

  @override
  Widget build(BuildContext context) {
    return _LensLight(
      light: style.brightness,
      child: ClipPath(clipper: _LensClip(rect, textDirection), child: child),
    );
  }
}

class _LensLight extends InheritedWidget {
  const _LensLight({required this.light, required super.child});

  final double light;

  @override
  bool updateShouldNotify(_LensLight oldWidget) => light != oldWidget.light;
}

class _LensClip extends CustomClipper<Path> {
  const _LensClip(this.rect, this.textDirection);

  final Rect rect;
  final TextDirection textDirection;

  @override
  Path getClip(Size size) =>
      ParfaitShape.superellipse(ParfaitShape.pill).getOuterPath(
        textDirection == TextDirection.ltr
            ? rect
            : Rect.fromLTRB(
                size.width - rect.right,
                rect.top,
                size.width - rect.left,
                rect.bottom,
              ),
      );

  @override
  bool shouldReclip(_LensClip oldClipper) =>
      rect != oldClipper.rect || textDirection != oldClipper.textDirection;
}
