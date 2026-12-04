import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../app/icons/app_icons.dart';
import '../../app/icons/ui_icons.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/display_actions.dart';
import '../../l10n/context.dart';

/// Compact boolean-operator helper bar rendered while typing tag queries
/// (`OR` insertion and quick `-` exclusion prefix).
class SearchOperatorBar extends StatelessWidget {
  const SearchOperatorBar({
    super.key,
    required this.onInsertOr,
    required this.onInsertExclude,
  });

  final VoidCallback onInsertOr;
  final VoidCallback onInsertExclude;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        FuncSpacing.lg,
        FuncSpacing.xs,
        FuncSpacing.lg,
        0,
      ),
      child: Wrap(
        spacing: FuncSpacing.sm,
        runSpacing: FuncSpacing.xs,
        children: [
          ParfaitChip(
            key: const ValueKey('search-operator-or'),
            label: Text(l10n.searchInsertOr),
            onTap: onInsertOr,
          ),
          ParfaitChip(
            key: const ValueKey('search-operator-exclude'),
            avatar: const Icon(UiIcons.removeCircle, size: 16),
            label: Text(l10n.searchExcludeTag),
            onTap: onInsertExclude,
          ),
        ],
      ),
    );
  }
}

/// A recent or pinned search chip: tap searches it again, long press fills it,
/// secondary-click opens fill / exclude / pin actions, and the cross removes it.
class SearchHistoryChip extends StatelessWidget {
  const SearchHistoryChip({
    super.key,
    required this.keyword,
    required this.pinned,
    required this.onTap,
    required this.onLongPress,
    required this.onExclude,
    required this.onTogglePin,
    required this.onDeleted,
  });

  final String keyword;
  final bool pinned;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onExclude;
  final VoidCallback onTogglePin;
  final VoidCallback onDeleted;

  static final _whitespace = RegExp(r'[\s\u3000]');

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final canExclude = !_whitespace.hasMatch(keyword.trim());
    return Semantics(
      onLongPressHint: l10n.searchSuggestionFill,
      child: GestureDetector(
        onLongPress: onLongPress,
        onSecondaryTapUp: (details) => unawaited(
          showDisplayActions(
            context,
            position: details.globalPosition,
            kind: details.kind,
            onLongPress: onLongPress,
            actions: [
              DisplayAction(
                icon: UiIcons.fillSuggestion,
                label: l10n.searchSuggestionFill,
                onSelected: onLongPress,
              ),
              if (canExclude)
                DisplayAction(
                  icon: UiIcons.removeCircle,
                  label: l10n.searchExcludeTag,
                  onSelected: onExclude,
                ),
              DisplayAction(
                icon: pinned ? UiIcons.pinOff : UiIcons.pin,
                label: pinned ? l10n.searchHistoryUnpin : l10n.searchHistoryPin,
                onSelected: onTogglePin,
              ),
            ],
          ),
        ),
        child: ParfaitChip(
          avatar: Icon(pinned ? UiIcons.pin : AppIcons.history),
          label: Text(keyword),
          onTap: onTap,
          onDeleted: onDeleted,
          deleteTooltip: l10n.searchHistoryRemove,
          tooltip: pinned ? l10n.searchHistoryUnpin : keyword,
        ),
      ),
    );
  }
}
