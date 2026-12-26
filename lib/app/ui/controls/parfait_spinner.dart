import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../../../l10n/context.dart';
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
    this.excludeFromSemantics = false,
  });

  final double size;
  final double strokeWidth;
  final Color? color;
  final Color? trackColor;
  final double? value;
  final String? semanticsLabel;
  final String? semanticsValue;
  final bool excludeFromSemantics;

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    final accent = color ?? colors.accentGraphic;
    final track = trackColor ?? colors.divider;

    _ArcRingPainter arc(double start, double sweep) => _ArcRingPainter(
      startAngle: start,
      sweepAngle: sweep,
      strokeWidth: strokeWidth,
      color: accent,
      trackColor: track,
    );

    final Widget child;
    if (value case final determinate?) {
      child = CustomPaint(
        painter: arc(-math.pi / 2, determinate.clamp(0.0, 1.0) * math.pi * 2),
      );
    } else if (size < 18.0) {
      child = _RepeatingLoader(
        painterBuilder: (p) =>
            arc(-math.pi / 2 + p * math.pi * 2, math.pi * 1.15),
      );
    } else {
      child = _RepeatingLoader(
        painterBuilder: (p) =>
            _MorphingShapePainter(progress: p, color: accent),
      );
    }

    final box = SizedBox.square(dimension: size, child: child);
    if (excludeFromSemantics) return ExcludeSemantics(child: box);
    return Semantics(
      label: semanticsLabel ?? context.maybeL10n?.contentLoading ?? 'Loading',
      value: semanticsValue,
      child: box,
    );
  }
}

class _RepeatingLoader extends StatefulWidget {
  const _RepeatingLoader({required this.painterBuilder});

  final CustomPainter Function(double progress) painterBuilder;

  @override
  State<_RepeatingLoader> createState() => _RepeatingLoaderState();
}

class _RepeatingLoaderState extends State<_RepeatingLoader>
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
          painter: widget.painterBuilder(_motion ? _controller.value : 0.0),
        ),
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
    final paint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    canvas.drawCircle(center, radius, paint);
    if (sweepAngle > 0) {
      paint
        ..color = color
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        startAngle,
        sweepAngle,
        false,
        paint,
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

  static final Float64List _unitCos = Float64List.fromList([
    for (var i = 0; i < _samples; i++) math.cos((i / _samples) * math.pi * 2.0),
  ]);

  static final Float64List _unitSin = Float64List.fromList([
    for (var i = 0; i < _samples; i++) math.sin((i / _samples) * math.pi * 2.0),
  ]);

  static final List<Float64List> _shapeRadii = [
    for (final s in _shapes)
      Float64List.fromList([
        for (var i = 0; i < _samples; i++)
          s.radius *
              (1.0 +
                  s.amp * math.cos(s.lobes * (i / _samples) * math.pi * 2.0)),
      ]),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final dim = math.min(size.width, size.height);
    if (dim <= 0) return;
    final center = Offset(size.width / 2, size.height / 2);
    final scaled = progress * _shapes.length;
    final fromIdx = scaled.floor() % _shapes.length;
    final toIdx = (fromIdx + 1) % _shapes.length;
    final t = Curves.easeInOutCubic.transform(scaled - scaled.floor());
    final spin = progress * math.pi * 2.0;
    final spinCos = math.cos(spin);
    final spinSin = math.sin(spin);
    final radiiA = _shapeRadii[fromIdx];
    final radiiB = _shapeRadii[toIdx];
    final path = Path();
    for (var i = 0; i < _samples; i++) {
      final rA = radiiA[i];
      final r = (rA + (radiiB[i] - rA) * t) * dim;
      final c = _unitCos[i];
      final s = _unitSin[i];
      final x = center.dx + r * (c * spinCos - s * spinSin);
      final y = center.dy + r * (s * spinCos + c * spinSin);
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    path.close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _MorphingShapePainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.color != color;
}
