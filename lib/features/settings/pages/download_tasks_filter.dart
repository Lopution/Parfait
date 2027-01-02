import 'package:flutter/widgets.dart';

import '../../../app/format/app_format.dart';
import '../../../app/haptics/app_haptics.dart';
import '../../../app/icons/app_icons.dart';
import '../../../app/icons/ui_icons.dart';
import '../../../app/motion/reveal.dart';
import '../../../app/ui/ui.dart';
import '../../../app/widgets/app_menu_button.dart';
import '../../../app/widgets/scroll_edge_fade.dart';
import '../../../core/download/download_manager.dart';
import '../../../core/download/download_task.dart';
import '../../../l10n/context.dart';

enum DownloadTaskFilter { all, active, failed, completed }

void retryAllFailedDownloads(DownloadManager manager) {
  final ids = [
    for (final task in manager.tasks)
      if (task.status == DownloadStatus.failed) task.id,
  ];
  for (final id in ids) {
    manager.retry(id);
  }
}

bool matchesDownloadTaskFilter(
  DownloadStatus status,
  DownloadTaskFilter filter,
) => switch (filter) {
  DownloadTaskFilter.all => true,
  DownloadTaskFilter.active => !isTerminal(status),
  DownloadTaskFilter.failed => status == DownloadStatus.failed,
  DownloadTaskFilter.completed => status == DownloadStatus.succeeded,
};

String downloadFilterLabel(BuildContext context, DownloadTaskFilter filter) {
  final l10n = context.l10n;
  return switch (filter) {
    DownloadTaskFilter.all => l10n.downloadFilterAll,
    DownloadTaskFilter.active => l10n.downloadFilterActive,
    DownloadTaskFilter.failed => l10n.downloadFilterFailed,
    DownloadTaskFilter.completed => l10n.downloadFilterCompleted,
  };
}

/// Overflow menu on [DownloadTasksPage] offering bulk clear-completed action
/// (retry-all-failed already lives inline in [DownloadTasksFilterHeader], FB-03).
Widget buildDownloadTasksOverflowMenu(
  BuildContext context, {
  required bool hasCompleted,
  required VoidCallback onClearCompleted,
}) => AppMenuButton<VoidCallback>(
  entries: [
    AppMenuEntry(
      value: onClearCompleted,
      icon: AppIcons.clearDone,
      label: context.l10n.downloadClearCompleted,
      enabled: hasCompleted,
    ),
  ],
  onSelected: (_, action) => action(),
);

/// Scrollable counted filter tabs & bulk retry-failed action rendered inside
/// the [DownloadTasksPage] scroll view beneath its large title header.
class DownloadTasksFilterHeader extends StatelessWidget {
  const DownloadTasksFilterHeader({
    super.key,
    required this.filter,
    required this.counts,
    required this.onFilterChanged,
    required this.onRetryAllFailed,
    required this.isEmpty,
  });

  final DownloadTaskFilter filter;
  final Map<DownloadTaskFilter, int> counts;
  final ValueChanged<DownloadTaskFilter> onFilterChanged;
  final VoidCallback onRetryAllFailed;
  final bool isEmpty;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final failedCount = counts[DownloadTaskFilter.failed] ?? 0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ScrollEdgeFade(
          axis: Axis.horizontal,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(
              ParfaitSpacing.lg,
              ParfaitSpacing.sm,
              ParfaitSpacing.lg,
              ParfaitSpacing.xs,
            ),
            child: Row(
              spacing: ParfaitSpacing.sm,
              children: [
                for (final option in DownloadTaskFilter.values)
                  _buildFilterTab(context, option, theme),
              ],
            ),
          ),
        ),
        Reveal(
          child: failedCount > 0
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(
                    ParfaitSpacing.lg,
                    0,
                    ParfaitSpacing.lg,
                    ParfaitSpacing.xs,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: ParfaitButton.tonal(
                      icon: UiIcons.refresh,
                      compact: true,
                      onPressed: onRetryAllFailed,
                      child: Text(context.l10n.downloadRetryAllFailed),
                    ),
                  ),
                )
              : null,
        ),
        if (isEmpty) ParfaitDivider(thickness: 1, color: colors.divider),
      ],
    );
  }

  Widget _buildFilterTab(
    BuildContext context,
    DownloadTaskFilter option,
    ParfaitThemeData theme,
  ) {
    final selected = option == filter;
    final count = counts[option] ?? 0;
    final countColor = selected
        ? theme.colors.accentText
        : theme.colors.textSecondary;
    return ParfaitChip(
      key: ValueKey('download-filter-${option.name}'),
      selected: selected,
      emitHaptics: false,
      onSelected: (_) {
        if (selected) return;
        AppHaptics.select();
        onFilterChanged(option);
      },
      label: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: ParfaitSpacing.xs,
        children: [
          Text(
            downloadFilterLabel(context, option),
            maxLines: 1,
            softWrap: false,
          ),
          Text(
            AppFormat.count(context, count),
            maxLines: 1,
            softWrap: false,
            style: theme.typography.labelSmall
                .copyWith(color: countColor)
                .tabular,
          ),
        ],
      ),
    );
  }
}
