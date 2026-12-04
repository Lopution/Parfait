import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Tooltip;

import 'package:parfait/app/ui/primitives/parfait_tooltip.dart';

/// Finds either a [ParfaitTooltip] or legacy Material [Tooltip] with [message].
Finder findTooltip(String message) => find.byWidgetPredicate(
  (widget) =>
      (widget is ParfaitTooltip && widget.message == message) ||
      (widget is Tooltip && widget.message == message),
  description: 'tooltip "$message"',
);
