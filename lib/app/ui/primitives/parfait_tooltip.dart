import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/widgets.dart';

import '../../motion/motion_tokens.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';
import 'parfait_surface.dart';

/// Pure-widgets non-Material overlay tooltip backed by Flutter's [RawTooltip]
/// (`0` `material_ui` imports).
///
/// Opens on pointer hover (desktop) or long-press (touch), rendering a
/// continuous-superellipse floating bubble with soft ambient lift and proper
/// screen-edge clamping.
class ParfaitTooltip extends StatelessWidget {
  const ParfaitTooltip({
    super.key,
    required this.message,
    required this.child,
    this.excludeFromSemantics = false,
    this.preferBelow = true,
  });

  /// Non-motion hover dwell before showing the tooltip; stays active under
  /// `reduceMotion` while fade motion collapses to [Duration.zero].
  static const Duration hoverDwell = kLongPressTimeout;

  final String message;
  final Widget child;
  final bool excludeFromSemantics;
  final bool preferBelow;

  Widget _buildBubble(BuildContext context, Animation<double> animation) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    return FadeTransition(
      opacity: animation,
      child: IgnorePointer(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 260),
          child: ParfaitSurface(
            color: SurfaceScope.resolveSurface(
              context,
              level: SurfaceLevel.floating,
            ),
            borderRadius: ParfaitShape.chip,
            borderSide: BorderSide(color: colors.specularBorder),
            shadows: theme.isDark
                ? ParfaitElevation.floatingDark
                : ParfaitElevation.groupLight,
            padding: const EdgeInsets.symmetric(
              horizontal: ParfaitSpacing.md,
              vertical: ParfaitSpacing.sm,
            ),
            child: Text(
              message,
              style: theme.typography.labelMedium.copyWith(
                color: colors.textPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (message.isEmpty) return child;
    if (Overlay.maybeOf(context) == null) {
      return Semantics(
        tooltip: excludeFromSemantics ? null : message,
        child: child,
      );
    }

    final animDuration = MotionTokens.resolve(context, MotionTokens.stateFade);
    return RawTooltip(
      semanticsTooltip: excludeFromSemantics ? null : message,
      hoverDelay: hoverDwell,
      animationStyle: animDuration == Duration.zero
          ? AnimationStyle.noAnimation
          : AnimationStyle(
              curve: Curves.easeOutCubic,
              duration: animDuration,
              reverseDuration: animDuration ~/ 2,
            ),
      positionDelegate: (pos) => positionDependentBox(
        size: pos.overlaySize,
        childSize: pos.tooltipSize,
        target: pos.target,
        verticalOffset: pos.targetSize.height / 2 + ParfaitSpacing.sm,
        preferBelow: preferBelow,
        margin: ParfaitSpacing.md,
      ),
      tooltipBuilder: (_, animation) => InheritedTheme.capture(
        from: context,
        to: Overlay.maybeOf(context)?.context,
      ).wrap(Builder(builder: (c) => _buildBubble(c, animation))),
      child: child,
    );
  }
}
