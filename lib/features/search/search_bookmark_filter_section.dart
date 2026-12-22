import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../app/format/app_format.dart';
import '../../app/icons/app_icons.dart';
import '../../app/icons/ui_icons.dart';
import '../../app/motion/reveal.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/app_choice_chip.dart';
import '../../core/search/search_bookmark_synthesis.dart';
import '../../core/search/search_models.dart';
import '../../l10n/context.dart';

/// Quick-pick `users入り`-aligned minimum bookmark preset chips and the
/// non-Premium local-filter notice for non-tag search targets.
class SearchBookmarkPresetsAndNotice extends StatelessWidget {
  const SearchBookmarkPresetsAndNotice({
    super.key,
    required this.filters,
    required this.showLocalNotice,
    required this.onSelectMin,
  });

  final SearchFilters filters;
  final bool showLocalNotice;
  final ValueChanged<int?> onSelectMin;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: ParfaitSpacing.sm,
          runSpacing: ParfaitSpacing.xs,
          children: [
            for (final preset in kBookmarkMinPresets)
              AppChoiceChip(
                key: ValueKey('search-bookmark-preset-$preset'),
                label: Text('${AppFormat.count(context, preset)}+'),
                selected: filters.bookmarkMin == preset,
                onSelected: () =>
                    onSelectMin(filters.bookmarkMin == preset ? null : preset),
              ),
          ],
        ),
        Reveal(
          child: showLocalNotice
              ? Padding(
                  padding: const EdgeInsets.only(top: ParfaitSpacing.xs),
                  child: Text(
                    l10n.searchBookmarkLocalFilterHint,
                    style: ParfaitTheme.typographyOf(context).bodySmall
                        .copyWith(
                          color: ParfaitTheme.colorsOf(context).textSecondary,
                        ),
                  ),
                )
              : null,
        ),
        const SizedBox(height: ParfaitSpacing.sm),
      ],
    );
  }
}

/// Shared live-region validation error revealed beneath range filter controls.
Widget searchRangeErrorReveal(BuildContext context, String? text) => Reveal(
  child: text == null
      ? null
      : Padding(
          padding: const EdgeInsets.only(top: ParfaitSpacing.xs),
          child: Semantics(
            liveRegion: true,
            child: Text(
              text,
              style: ParfaitTheme.typographyOf(context).bodySmall.copyWith(
                color: ParfaitTheme.colorsOf(context).danger,
              ),
            ),
          ),
        ),
);

/// Compact two-column rounded pill selector for search start/end date bounds;
/// stacks vertically on narrow viewports or large text scales.
class SearchDateRangeRow extends StatelessWidget {
  const SearchDateRangeRow({
    super.key,
    required this.startDate,
    required this.endDate,
    required this.reversed,
    required this.onPickStart,
    required this.onPickEnd,
    required this.onClearStart,
    required this.onClearEnd,
  });

  final DateTime? startDate;
  final DateTime? endDate;
  final bool reversed;
  final VoidCallback onPickStart;
  final VoidCallback onPickEnd;
  final VoidCallback onClearStart;
  final VoidCallback onClearEnd;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final scale = math.max(
              1.0,
              MediaQuery.textScalerOf(context).scale(1.0),
            );
            final startPill = _DatePill(
              label: l10n.searchStartDate,
              value: startDate,
              reversed: reversed,
              onTap: onPickStart,
              onClear: startDate == null ? null : onClearStart,
            );
            final endPill = _DatePill(
              label: l10n.searchEndDate,
              value: endDate,
              reversed: reversed,
              onTap: onPickEnd,
              onClear: endDate == null ? null : onClearEnd,
            );
            final hasAnyDate = startDate != null || endDate != null;
            if (constraints.maxWidth < (hasAnyDate ? 420.0 : 340.0) * scale) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: ParfaitSpacing.xs,
                children: [startPill, endPill],
              );
            }
            return Row(
              spacing: ParfaitSpacing.sm,
              children: [
                Expanded(child: startPill),
                Expanded(child: endPill),
              ],
            );
          },
        ),
        searchRangeErrorReveal(
          context,
          reversed ? l10n.searchInvalidDateRange : null,
        ),
      ],
    );
  }
}

class _DatePill extends StatelessWidget {
  const _DatePill({
    required this.label,
    required this.value,
    required this.reversed,
    required this.onTap,
    required this.onClear,
  });

  final String label;
  final DateTime? value;
  final bool reversed;
  final VoidCallback onTap;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    final type = ParfaitTheme.typographyOf(context);
    final date = value;
    final clear = onClear;
    return ParfaitSurface(
      color: colors.surfaces.inset,
      borderRadius: ParfaitShape.pill,
      borderSide: BorderSide(color: reversed ? colors.danger : colors.divider),
      clipContent: true,
      child: Row(
        children: [
          Expanded(
            child: ParfaitTappable(
              borderRadius: ParfaitShape.pill,
              minHitSize: const Size(0, ParfaitSpacing.touchMin),
              onTap: onTap,
              child: Padding(
                padding: EdgeInsetsDirectional.fromSTEB(
                  ParfaitSpacing.md,
                  ParfaitSpacing.xs,
                  clear == null ? ParfaitSpacing.md : 0,
                  ParfaitSpacing.xs,
                ),
                child: Row(
                  spacing: ParfaitSpacing.xs,
                  children: [
                    Icon(
                      AppIcons.calendar,
                      size: 16,
                      color: colors.textSecondary,
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            label,
                            style: type.labelSmall.copyWith(
                              color: colors.textSecondary,
                            ),
                          ),
                          Text(
                            date == null ? '—' : AppFormat.date(context, date),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: type.labelMedium,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (clear != null)
            ParfaitButton.iconCircle(
              tooltip: context.l10n.searchClear,
              icon: UiIcons.close,
              onPressed: clear,
            ),
        ],
      ),
    );
  }
}
