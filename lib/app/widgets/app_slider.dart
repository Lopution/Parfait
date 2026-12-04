import 'package:flutter/widgets.dart';

import '../ui/controls/parfait_slider.dart';

/// App slider wrapper backed by pure-widgets [ParfaitSlider].
class AppSlider extends StatelessWidget {
  const AppSlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.label,
    this.onChangeEnd,
    this.focusNode,
    this.autofocus = false,
    this.canRequestFocus = false,
  }) : _scrubber = false;

  const AppSlider.scrubber({
    super.key,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.label,
    this.onChangeEnd,
    this.focusNode,
    this.autofocus = false,
    this.canRequestFocus = false,
  }) : _scrubber = true;

  final double value;
  final ValueChanged<double>? onChanged;
  final double min;
  final double max;
  final int? divisions;
  final String? label;
  final ValueChanged<double>? onChangeEnd;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool canRequestFocus;
  final bool _scrubber;

  @override
  Widget build(BuildContext context) => _scrubber
      ? ParfaitSlider.scrubber(
          value: value,
          onChanged: onChanged,
          min: min,
          max: max,
          divisions: divisions,
          label: label,
          onChangeEnd: onChangeEnd,
          focusNode: focusNode,
          autofocus: autofocus,
          canRequestFocus: canRequestFocus,
        )
      : ParfaitSlider(
          value: value,
          onChanged: onChanged,
          min: min,
          max: max,
          divisions: divisions,
          label: label,
          onChangeEnd: onChangeEnd,
          focusNode: focusNode,
          autofocus: autofocus,
          canRequestFocus: canRequestFocus,
        );
}
