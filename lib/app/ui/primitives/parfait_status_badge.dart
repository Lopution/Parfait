import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../motion/motion_tokens.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';

/// Understated scalloped-polygon badge for empty and error state icons
/// (`PAGE-20`), with subtle spring-scale entrance.
class ParfaitStatusBadge extends StatelessWidget {
  const ParfaitStatusBadge({
    super.key,
    required this.icon,
    this.dimension = 88.0,
    this.iconSize = 36.0,
  });

  final IconData icon;
  final double dimension;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    final badgeFill = SurfaceScope.resolveSurface(
      context,
      level: SurfaceLevel.inset,
    );
    final (duration, curve) = MotionTokens.springCurve(
      context,
      MotionSpring.spatialFast,
    );
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(
        begin: duration == Duration.zero ? 1.0 : 0.88,
        end: 1.0,
      ),
      duration: duration,
      curve: curve,
      builder: (context, scale, child) =>
          Transform.scale(scale: scale, child: child),
      child: SizedBox.square(
        dimension: dimension,
        child: CustomPaint(
          painter: _ScallopedBadgePainter(
            fill: badgeFill,
            stroke: colors.divider,
          ),
          child: Center(
            child: Icon(icon, size: iconSize, color: colors.textSecondary),
          ),
        ),
      ),
    );
  }
}

class _ScallopedBadgePainter extends CustomPainter {
  const _ScallopedBadgePainter({required this.fill, required this.stroke});

  static const int _lobes = 10;
  static const double _depth = 0.085;
  static const int _steps = 120;
  static const int _maxCachedPaths = 8;
  static final Map<(Size, int, double), Path> _pathCache = {};

  final Color fill;
  final Color stroke;

  static Path _pathFor(Size size, int lobes, double depth) {
    final key = (size, lobes, depth);
    final cached = _pathCache[key];
    if (cached != null) return cached;
    if (_pathCache.length >= _maxCachedPaths) _pathCache.clear();
    final center = Offset(size.width / 2, size.height / 2);
    final baseR = math.min(size.width, size.height) * 0.455;
    final amp = baseR * depth;
    final path = Path();
    for (var i = 0; i <= _steps; i++) {
      final theta = (i / _steps) * math.pi * 2;
      final r = baseR + amp * math.cos(lobes * theta);
      final pt = Offset(
        center.dx + r * math.cos(theta),
        center.dy + r * math.sin(theta),
      );
      if (i == 0) {
        path.moveTo(pt.dx, pt.dy);
      } else {
        path.lineTo(pt.dx, pt.dy);
      }
    }
    path.close();
    return _pathCache[key] = path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final path = _pathFor(size, _lobes, _depth);
    canvas.drawPath(
      path,
      Paint()
        ..color = fill
        ..style = PaintingStyle.fill,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = stroke
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );
  }

  @override
  bool shouldRepaint(_ScallopedBadgePainter oldDelegate) =>
      oldDelegate.fill != fill || oldDelegate.stroke != stroke;
}
