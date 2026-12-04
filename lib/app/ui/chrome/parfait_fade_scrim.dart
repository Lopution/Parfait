import 'package:flutter/widgets.dart';

import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';

/// Zero-`saveLayer` top fade-through scrim placed behind floating top chrome.
///
/// Uses a direct multi-stop `LinearGradient` (`1.0 -> 0.90 -> 0.50 -> 0.0`)
/// painted with [surfacePage] alpha modulation — never wraps a vertical scroll
/// view in `ShaderMask` or `Opacity` offscreen buffers (`PERF-01`).
class ParfaitTopFadeScrim extends StatelessWidget {
  const ParfaitTopFadeScrim({
    super.key,
    required this.height,
    this.progress = 1.0,
    this.color,
  });

  /// Total vertical extent (`topPadding + barHeight + 20dp` fade tail).
  final double height;

  /// Visibility progress in `[0.0, 1.0]` driven by scroll offset.
  final double progress;

  /// Optional override for the base surface color. Defaults to
  /// `SurfaceScope.resolveSurface(context, level: SurfaceLevel.page)`.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = progress.clamp(0.0, 1.0);
    if (p <= 0.001 || height <= 0) return const SizedBox.shrink();
    final base =
        color ?? SurfaceScope.resolveSurface(context, level: SurfaceLevel.page);
    return IgnorePointer(
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: const [0.0, 0.55, 0.80, 1.0],
              colors: [
                base.withValues(alpha: base.a * p),
                base.withValues(alpha: base.a * 0.90 * p),
                base.withValues(alpha: base.a * 0.50 * p),
                base.withValues(alpha: 0.0),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Zero-`saveLayer` directional edge fade overlay for horizontal or vertical
/// scrollables, replacing offscreen `ShaderMask` layers with plain
/// `IgnorePointer` surface-color gradients (`0` `ShaderMaskLayer`).
class ParfaitEdgeFadeOverlay extends StatelessWidget {
  const ParfaitEdgeFadeOverlay({
    super.key,
    required this.child,
    this.axis = Axis.horizontal,
    this.fadeStart = false,
    this.fadeEnd = false,
    this.fadeExtent = 24.0,
    this.color,
  });

  final Widget child;
  final Axis axis;
  final bool fadeStart;
  final bool fadeEnd;
  final double fadeExtent;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final active = (fadeStart || fadeEnd) && fadeExtent > 0;
    final base = active
        ? (color ??
              SurfaceScope.resolveSurface(context, level: SurfaceLevel.page))
        : const Color(0x00000000);
    final effectiveBase = active && base.a == 0
        ? ParfaitTheme.colorsOf(context).surfaces.pageGallery
        : base;
    final clear = effectiveBase.withValues(alpha: 0.0);
    final horizontal = axis == Axis.horizontal;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final leftFade = active && horizontal && (rtl ? fadeEnd : fadeStart);
    final rightFade = active && horizontal && (rtl ? fadeStart : fadeEnd);
    final topFade = active && !horizontal && fadeStart;
    final bottomFade = active && !horizontal && fadeEnd;
    // Always keep Stack mounted around [child] so toggling edge fades never
    // reparents the scrollable or drops TextField focus.
    return _buildStack(
      effectiveBase,
      clear,
      leftFade: leftFade,
      rightFade: rightFade,
      topFade: topFade,
      bottomFade: bottomFade,
    );
  }

  Widget _buildStack(
    Color base,
    Color clear, {
    required bool leftFade,
    required bool rightFade,
    required bool topFade,
    required bool bottomFade,
  }) {
    return Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        if (leftFade)
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: fadeExtent,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [base, clear],
                  ),
                ),
              ),
            ),
          ),
        if (rightFade)
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: fadeExtent,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerRight,
                    end: Alignment.centerLeft,
                    colors: [base, clear],
                  ),
                ),
              ),
            ),
          ),
        if (topFade)
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: fadeExtent,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [base, clear],
                  ),
                ),
              ),
            ),
          ),
        if (bottomFade)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: fadeExtent,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [base, clear],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
