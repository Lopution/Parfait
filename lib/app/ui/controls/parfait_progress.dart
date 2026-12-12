import 'package:flutter/widgets.dart';

import '../../motion/motion_tokens.dart';
import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_shape.dart';

/// Native Parfait capsule progress bar (determinate and indeterminate).
class ParfaitProgressBar extends StatefulWidget {
  const ParfaitProgressBar({
    super.key,
    this.trackColor,
    this.fillColor,
    this.value,
    this.height = 4,
    this.semanticsLabel,
  });

  final Color? trackColor;
  final Color? fillColor;
  final double? value;
  final double height;
  final String? semanticsLabel;

  @override
  State<ParfaitProgressBar> createState() => _ParfaitProgressBarState();
}

class _ParfaitProgressBarState extends State<ParfaitProgressBar>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  void _syncAnimation(BuildContext context) {
    final wantsIndeterminate = widget.value == null;
    final period = MotionTokens.resolve(context, MotionTokens.shimmer);
    if (!wantsIndeterminate || period == Duration.zero) {
      _controller?.stop();
      return;
    }
    final controller = _controller ??= AnimationController(
      vsync: this,
      duration: period,
    );
    if (controller.duration != period) {
      controller.duration = period;
    }
    if (!controller.isAnimating) {
      controller.repeat();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation(context);
  }

  @override
  void didUpdateWidget(covariant ParfaitProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.value == null) != (widget.value == null)) {
      _syncAnimation(context);
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    final trackColor = widget.trackColor ?? colors.neutralHairline;
    final fillColor = widget.fillColor ?? colors.accentGraphic;
    final current = widget.value?.clamp(0.0, 1.0);
    final semanticsValue = current == null
        ? null
        : '${(current * 100).round()}%';

    final fill = DecoratedBox(
      decoration: BoxDecoration(
        color: fillColor,
        borderRadius: ParfaitShape.pill,
      ),
    );
    Widget bar;
    if (current != null) {
      bar = Align(
        alignment: AlignmentDirectional.centerStart,
        child: AnimatedFractionallySizedBox(
          duration: MotionTokens.resolve(context, MotionTokens.stateFade),
          curve: MotionTokens.stateFadeCurve,
          widthFactor: current,
          heightFactor: 1,
          child: fill,
        ),
      );
    } else if (_controller case final controller? when controller.isAnimating) {
      bar = RepaintBoundary(
        child: AnimatedBuilder(
          animation: controller,
          builder: (context, child) {
            final t = Curves.easeInOutCubic.transform(controller.value);
            return FractionalTranslation(
              translation: Offset(-0.4 + t * 1.4, 0),
              child: child,
            );
          },
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: FractionallySizedBox(
              widthFactor: 0.38,
              heightFactor: 1,
              child: fill,
            ),
          ),
        ),
      );
    } else {
      bar = Align(
        alignment: Alignment.center,
        child: FractionallySizedBox(
          widthFactor: 0.35,
          heightFactor: 1,
          child: fill,
        ),
      );
    }

    return Semantics(
      label: widget.semanticsLabel,
      value: semanticsValue,
      child: SizedBox(
        height: widget.height,
        width: double.infinity,
        child: ClipRSuperellipse(
          borderRadius: ParfaitShape.pill,
          clipBehavior: Clip.antiAlias,
          child: DecoratedBox(
            decoration: BoxDecoration(color: trackColor),
            child: bar,
          ),
        ),
      ),
    );
  }
}
