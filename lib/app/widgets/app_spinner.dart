import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../motion/motion_tokens.dart';
import '../theme/func_semantic_tokens.dart';

/// Shared progress indicator:
/// - Determinate (`value != null`) and micro inline (`size < 18`) render a
///   minimalist rounded-cap ring over a neutral hairline track.
/// - Indeterminate (`value == null && size >= 18`) renders a continuous M3E
///   morphing rounded-polygon emblem that smoothly transforms across soft
///   geometric silhouettes while gently rotating (resting static under reduced
///   motion).
class AppSpinner extends StatelessWidget {
  const AppSpinner({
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
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accent = color ?? colors.primary;
    if (value != null || size < 18.0) {
      final hairline =
          theme.extension<FuncSemanticTokens>()?.neutralHairline ??
          theme.progressIndicatorTheme.circularTrackColor ??
          colors.outlineVariant;
      return SizedBox.square(
        dimension: size,
        child: CircularProgressIndicator(
          value: value,
          strokeWidth: strokeWidth,
          strokeCap: StrokeCap.round,
          color: accent,
          backgroundColor: trackColor ?? hairline,
          semanticsLabel: semanticsLabel,
          semanticsValue: semanticsValue,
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

  // Four smooth harmonic silhouettes (lobe count, modulation amplitude, base
  // radius ratio): 4-leaf clover -> 6-scallop flower -> soft capsule ->
  // 5-petal sakura bloom.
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
    // Hold briefly near each silhouette, then glide cleanly into the next.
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
