import 'package:material_ui/material_ui.dart';

import '../theme/func_semantic_tokens.dart';
import '../ui/controls/parfait_accordion.dart';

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

/// Shared collapsible accordion backed by [ParfaitAccordion].
class AppAccordion extends StatelessWidget {
  const AppAccordion({super.key, required this.items});

  final List<AppAccordionItem> items;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = FuncSemanticTokens.of(context);
    final dark = theme.brightness == Brightness.dark;
    return ParfaitAccordion(
      items: [
        for (final item in items)
          ParfaitAccordionItem(
            title: item.title,
            initiallyExpanded: item.initiallyExpanded,
            child: item.child,
          ),
      ],
      titleStyle: (theme.textTheme.titleSmall ?? tokens.title).copyWith(
        color: tokens.contentPrimary,
      ),
      iconColor: tokens.contentSecondary,
      dividerColor: tokens.divider,
      hoverColor: tokens.contentPrimary.withValues(alpha: dark ? 0.08 : 0.05),
      highlightColor: tokens.contentPrimary.withValues(
        alpha: dark ? 0.14 : 0.09,
      ),
      focusRingColor: theme.colorScheme.primary,
    );
  }
}
