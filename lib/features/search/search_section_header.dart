import 'package:flutter/widgets.dart';

import '../../app/theme/func_semantic_tokens.dart';
import '../../app/ui/ui.dart';
import '../../app/icons/ui_icons.dart';

/// A section title on search surfaces. With [onTap] the whole row is one
/// target (at least 48dp tall) ending in [action] and a chevron; a
/// [trailing] control instead sits at the row's end on its own.
class SearchSectionHeader extends StatelessWidget {
  const SearchSectionHeader({
    super.key,
    required this.title,
    this.action,
    this.onTap,
    this.trailing,
  }) : assert(trailing == null || onTap == null);

  final String title;
  final String? action;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final action = this.action;
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: ParfaitSpacing.touchMin),
      child: Padding(
        padding: EdgeInsetsDirectional.only(
          start: FuncSpacing.lg,
          end: trailing != null ? FuncSpacing.xs : FuncSpacing.lg,
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                // Two lines: large text and long locales next to an action.
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.typography.titleMedium,
              ),
            ),
            if (action != null) ...[
              Text(
                action,
                style: theme.typography.labelLarge.copyWith(
                  color: theme.colors.accentText,
                ),
              ),
              Icon(UiIcons.chevronRight, color: theme.colors.accentText),
            ],
            ?trailing,
          ],
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: FuncSpacing.sm),
      child: onTap == null
          ? Semantics(header: true, child: row)
          : MergeSemantics(
              child: Semantics(
                header: true,
                button: true,
                child: ParfaitTappable(
                  onTap: onTap,
                  semanticButton: false,
                  child: row,
                ),
              ),
            ),
    );
  }
}
