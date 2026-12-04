import 'package:flutter/widgets.dart';

import '../ui/controls/parfait_spinner.dart';

/// Shared progress indicator backed by pure-widgets [ParfaitSpinner].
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
  Widget build(BuildContext context) => ParfaitSpinner(
    size: size,
    strokeWidth: strokeWidth,
    color: color,
    trackColor: trackColor,
    value: value,
    semanticsLabel: semanticsLabel,
    semanticsValue: semanticsValue,
  );
}
