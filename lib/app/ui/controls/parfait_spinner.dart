import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../motion/motion_tokens.dart';
import '../theme/parfait_theme_data.dart';

/// Pure-widgets non-Material spinner (`0` `material_ui` imports):
/// - Determinate (`value != null`) or micro inline (`size < 18`) renders a
///   crisp rounded-cap arc over a hairline track.
/// - Indeterminate (`value == null && size >= 18`) renders a gentle morphing
///   geometric silhouette that pauses cleanly when `TickerMode` or motion is
///   disabled.
class ParfaitSpinner extends StatelessWidget {
  const ParfaitSpinner({
    super.key,
    this.size = 24.0,
    this.strokeWidth = 2.4,
    this.color,
    this.trackColor,
    this.value,
    this.semanticsLabel,
    this.semanticsValue,
  });

  final double size;
  final double strokeWidth;
  final Color? color;
  final Color? trackColor;
  final double? value;
  final String? semanticsLabel;
  final String? semanticsValue;

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    final accent = color ?? colors.accentGraphic;
    final track = trackColor ?? colors.divider;

    if (value != null || size < 18.0) {
      return Semantics(
        label: semanticsLabel,
        value: semanticsValue,
        child: SizedBox.square(
          dimension: size,
          child: _ArcRingLoader(
            value: value,
            strokeWidth: strokeWidth,
            color: accent,
            trackColor: track,
          ),
        ),
      );
    }

    return Semantics(
      label: semanticsLabel,
      value: semanticsValue,
      child: SizedBox.square(
        dimension: size,
        child: _MorphingShapeLoader(color: accent),
      ),
    );
  }
}

class _ArcRingLoader extends StatefulWidget {
  const _ArcRingLoader({
    required this.value,
    required this.strokeWidth,
    required this.color,
    required this.trackColor,
  });

  final double? value;
  final double strokeWidth;
  final Color color;
  final Color trackColor;

  @override
  State<_ArcRingLoader> createState() => _ArcRingLoaderState();
}

class _ArcRingLoaderState extends State<_ArcRingLoader>
    with SingleTickerProviderStateMixin, TickerModeWatch {
  late final AnimationController _controller = AnimationController(vsync: this);
  bool _motion = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motion = MotionTokens.enabled(context);
    final period = MotionTokens.resolve(
      context,
      MotionTokens.morphLoaderPeriod,
    );
    if (period > Duration.zero && _controller.duration != period) {
      _controller.duration = period;
    }
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant _ArcRingLoader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.value == null) != (widget.value == null)) {
      _syncTicker();
    }
  }

  @override
  void didChangeTickerMode(bool enabled) => _syncTicker();

  void _syncTicker() {
    final shouldSpin = widget.value == null && _motion && tickersEnabled;
    if (shouldSpin) {
      if (!_controller.isAnimating) {
        unawaited(_controller.repeat());
      }
    } else if (_controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final determinate = widget.value;
    if (determinate != null) {
      return CustomPaint(
        painter: _ArcRingPainter(
          startAngle: -math.pi / 2,
          sweepAngle: determinate.clamp(0.0, 1.0) * math.pi * 2,
          strokeWidth: widget.strokeWidth,
          color: widget.color,
          trackColor: widget.trackColor,
        ),
      );
    }
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = _motion ? _controller.value : 0.0;
          return CustomPaint(
            painter: _ArcRingPainter(
              startAngle: -math.pi / 2 + t * math.pi * 2,
              sweepAngle: math.pi * 1.15,
              strokeWidth: widget.strokeWidth,
              color: widget.color,
              trackColor: widget.trackColor,
            ),
          );
        },
      ),
    );
  }
}

class _ArcRingPainter extends CustomPainter {
  const _ArcRingPainter({
    required this.startAngle,
    required this.sweepAngle,
    required this.strokeWidth,
    required this.color,
    required this.trackColor,
  });

  final double startAngle;
  final double sweepAngle;
  final double strokeWidth;
  final Color color;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final dim = math.min(size.width, size.height);
    if (dim <= 0) return;
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.max(0.5, (dim - strokeWidth) / 2);
    final rect = Rect.fromCircle(center: center, radius: radius);

    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = trackColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth,
    );
    if (sweepAngle > 0) {
      canvas.drawArc(
        rect,
        startAngle,
        sweepAngle,
        false,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ArcRingPainter oldDelegate) =>
      oldDelegate.startAngle != startAngle ||
      oldDelegate.sweepAngle != sweepAngle ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.color != color ||
      oldDelegate.trackColor != trackColor;
}

class _MorphingShapeLoader extends StatefulWidget {
  const _MorphingShapeLoader({required this.color});

  final Color color;

  @override
  State<_MorphingShapeLoader> createState() => _MorphingShapeLoaderState();
}

class _MorphingShapeLoaderState extends State<_MorphingShapeLoader>
    with SingleTickerProviderStateMixin, TickerModeWatch {
  late final AnimationController _controller = AnimationController(vsync: this);
  bool _motion = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motion = MotionTokens.enabled(context);
    final period = MotionTokens.resolve(
      context,
      MotionTokens.morphLoaderPeriod,
    );
    if (period > Duration.zero && _controller.duration != period) {
      _controller.duration = period;
    }
    _syncTicker();
  }

  @override
  void didChangeTickerMode(bool enabled) => _syncTicker();

  void _syncTicker() {
    if (_motion && tickersEnabled) {
      if (!_controller.isAnimating) {
        unawaited(_controller.repeat());
      }
    } else if (_controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) => CustomPaint(
          painter: _MorphingShapePainter(
            progress: _motion ? _controller.value : 0.0,
            color: widget.color,
          ),
        ),
      ),
    );
  }
}

class _MorphingShapePainter extends CustomPainter {
  const _MorphingShapePainter({required this.progress, required this.color});

  final double progress;
  final Color color;

  static const _shapes = [
    (lobes: 4, amp: 0.16, radius: 0.40),
    (lobes: 6, amp: 0.13, radius: 0.41),
    (lobes: 2, amp: 0.21, radius: 0.39),
    (lobes: 5, amp: 0.15, radius: 0.41),
  ];

  static const _samples = 48;

  static double _shapeRadius(int index, double theta) {
    final s = _shapes[index];
    return s.radius * (1.0 + s.amp * math.cos(s.lobes * theta));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final dim = math.min(size.width, size.height);
    if (dim <= 0) return;
    final center = Offset(size.width / 2, size.height / 2);

    final scaled = progress * _shapes.length;
    final fromIdx = scaled.floor() % _shapes.length;
    final toIdx = (fromIdx + 1) % _shapes.length;
    final rawT = scaled - scaled.floor();
    final t = Curves.easeInOutCubic.transform(rawT);
    final spin = progress * math.pi * 2.0;

    final path = Path();
    for (var i = 0; i <= _samples; i++) {
      final theta = (i / _samples) * math.pi * 2.0;
      final rA = _shapeRadius(fromIdx, theta);
      final rB = _shapeRadius(toIdx, theta);
      final r = (rA + (rB - rA) * t) * dim;
      final angle = theta + spin;
      final x = center.dx + r * math.cos(angle);
      final y = center.dy + r * math.sin(angle);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    path.close();

    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.fill,
    );
  }

  @override
  bool shouldRepaint(covariant _MorphingShapePainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.color != color;
}
