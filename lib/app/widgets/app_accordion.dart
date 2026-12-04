import 'package:flutter/widgets.dart';

import '../ui/controls/parfait_accordion.dart';
import '../ui/theme/parfait_theme_data.dart';

/// Single collapsible item rendered inside an [AppAccordion].
class AppAccordionItem {
  const AppAccordionItem({
    required this.title,
    required this.child,
    this.initiallyExpanded = false,
  });

  final Widget title;
  final Widget child;
  final bool initiallyExpanded;
}

/// Shared collapsible accordion backed by pure-widgets [ParfaitAccordion].
class AppAccordion extends StatelessWidget {
  const AppAccordion({super.key, required this.items});

  final List<AppAccordionItem> items;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    return ParfaitAccordion(
      items: [
        for (final item in items)
          ParfaitAccordionItem(
            title: item.title,
            initiallyExpanded: item.initiallyExpanded,
            child: item.child,
          ),
      ],
      titleStyle: theme.typography.titleSmall.copyWith(
        color: colors.textPrimary,
      ),
      iconColor: colors.textSecondary,
      dividerColor: colors.divider,
      hoverColor: colors.hoverOverlay,
      highlightColor: colors.pressOverlay,
      focusRingColor: colors.focusRing,
    );
  }
}
