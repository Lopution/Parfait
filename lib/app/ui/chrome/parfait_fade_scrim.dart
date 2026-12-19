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
    this.startStrength,
    this.endStrength,
    this.fadeExtent = 24.0,
    this.color,
  });

  final Widget child;
  final Axis axis;
  final bool fadeStart;
  final bool fadeEnd;

  /// Continuous `[0.0, 1.0]` strength for the leading edge; overrides
  /// [fadeStart] when provided.
  final double? startStrength;

  /// Continuous `[0.0, 1.0]` strength for the trailing edge; overrides
  /// [fadeEnd] when provided.
  final double? endStrength;

  final double fadeExtent;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final start = (startStrength ?? (fadeStart ? 1.0 : 0.0)).clamp(0.0, 1.0);
    final end = (endStrength ?? (fadeEnd ? 1.0 : 0.0)).clamp(0.0, 1.0);
    final active = (start > 0 || end > 0) && fadeExtent > 0;
    final base = active
        ? (color ??
              SurfaceScope.resolveSurface(context, level: SurfaceLevel.page))
        : const Color(0x00000000);
    final effectiveBase = active && base.a == 0
        ? ParfaitTheme.colorsOf(context).surfaces.pageGallery
        : base;
    final horizontal = axis == Axis.horizontal;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final leftStrength = active && horizontal ? (rtl ? end : start) : 0.0;
    final rightStrength = active && horizontal ? (rtl ? start : end) : 0.0;
    final topStrength = active && !horizontal ? start : 0.0;
    final bottomStrength = active && !horizontal ? end : 0.0;
    // Always keep Stack mounted around [child] so toggling edge fades never
    // reparents the scrollable or drops TextField focus.
    return Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        if (leftStrength > 0)
          _edgeScrim(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            base: effectiveBase,
            strength: leftStrength,
            left: 0,
            top: 0,
            bottom: 0,
            width: fadeExtent,
          ),
        if (rightStrength > 0)
          _edgeScrim(
            begin: Alignment.centerRight,
            end: Alignment.centerLeft,
            base: effectiveBase,
            strength: rightStrength,
            right: 0,
            top: 0,
            bottom: 0,
            width: fadeExtent,
          ),
        if (topStrength > 0)
          _edgeScrim(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            base: effectiveBase,
            strength: topStrength,
            left: 0,
            right: 0,
            top: 0,
            height: fadeExtent,
          ),
        if (bottomStrength > 0)
          _edgeScrim(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            base: effectiveBase,
            strength: bottomStrength,
            left: 0,
            right: 0,
            bottom: 0,
            height: fadeExtent,
          ),
      ],
    );
  }

  static Widget _edgeScrim({
    required AlignmentGeometry begin,
    required AlignmentGeometry end,
    required Color base,
    required double strength,
    double? left,
    double? right,
    double? top,
    double? bottom,
    double? width,
    double? height,
  }) => Positioned(
    left: left,
    right: right,
    top: top,
    bottom: bottom,
    width: width,
    height: height,
    child: IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: begin,
            end: end,
            colors: [
              base.withValues(alpha: base.a * strength),
              base.withValues(alpha: 0.0),
            ],
          ),
        ),
      ),
    ),
  );
}
