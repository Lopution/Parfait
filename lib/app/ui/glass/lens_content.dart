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
    this.hold,
    this.steadyFrost = false,
  });

  final double lift;

  /// Soft drop shadow at full lift (`lift == 1`), cast post-pane outside clip.
  final BoxShadow shadow;
  final Color? fill;
  final double? dispersion;
  final Rect? hold;
  final bool steadyFrost;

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
      style: LiquidGlassStyle.lens(colors)
          .copyWith(dispersion: dispersion)
          .scale(amount),
      hold: hold,
      steadyFrost: steadyFrost,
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

/// Brightness boost helper for content magnified under a raised [LensGlass]
/// (`1.33x` in dark mode).
abstract final class LensContent {
  /// Directly boosts [color] by [brightness] (clamped to `[0, 1]`), for callers
  /// baking dark-mode lens brightness directly into cached label strips.
  static Color litColor(Color color, {required double brightness}) =>
      Color.from(
        alpha: color.a,
        red: math.min(color.r * brightness, 1.0),
        green: math.min(color.g * brightness, 1.0),
        blue: math.min(color.b * brightness, 1.0),
      );
}
