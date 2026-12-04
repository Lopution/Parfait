import 'package:flutter/widgets.dart';

import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_shape.dart';

/// Thin capsule non-Material scrollbar built over Flutter's `RawScrollbar`
/// (`0` `material_ui` imports).
class ParfaitScrollbar extends StatelessWidget {
  const ParfaitScrollbar({
    super.key,
    required this.child,
    this.controller,
    this.thumbVisibility,
    this.interactive = true,
    this.notificationPredicate,
  });

  final Widget child;
  final ScrollController? controller;
  final bool? thumbVisibility;
  final bool interactive;
  final ScrollNotificationPredicate? notificationPredicate;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context, aspect: ParfaitThemeAspect.colors);
    final colors = theme.colors;
    return RawScrollbar(
      controller: controller,
      thumbVisibility: thumbVisibility,
      interactive: interactive,
      notificationPredicate:
          notificationPredicate ?? defaultScrollNotificationPredicate,
      radius: ParfaitShape.pill.topLeft,
      thickness: 5,
      thumbColor: colors.textPrimary.withValues(
        alpha: theme.isDark ? 0.28 : 0.22,
      ),
      child: child,
    );
  }
}
