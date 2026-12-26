import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/icons/app_icons.dart';
import '../../app/icons/ui_icons.dart';
import '../../app/motion/removal.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/feed/feed_grid.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/feed/illust_card.dart';
import '../../app/widgets/settings/persist_settings.dart';
import '../../core/entity/illust_store.dart';
import '../../core/history/history_feed_controller.dart';
import '../../core/history/history_models.dart';
import '../../core/settings/settings_controller.dart';
import '../../l10n/context.dart';
import 'history_entry.dart';

/// Paged history grid body handling loading, errors, empty/filtered-empty
/// states, load-more tail, and IME tail padding (`LAYOUT-10`).
class HistoryBody extends ConsumerWidget {
  const HistoryBody({
    super.key,
    required this.generation,
    required this.feedQuery,
    required this.managing,
    required this.selectedKeys,
    this.headerSliver,
    this.filterSliver,
    required this.onToggle,
    required this.onEnterManaging,
    required this.onClearFilter,
  });

  /// Selection state is owned by the page — the AppBar renders the count
  /// and reads the feed's ids for select-all; the body only reports taps.
  final HistoryFeedQuery feedQuery;

  /// The page's body generation; keys the scroll position.
  final int generation;
  final bool managing;
  final Set<int> selectedKeys;
  final Widget? headerSliver;
  final Widget? filterSliver;
  final void Function(int recordKey, List<int> orderedKeys) onToggle;
  final ValueChanged<int> onEnterManaging;
  final VoidCallback onClearFilter;

  Widget _withHeaderSlivers(Widget child) {
    if (headerSliver == null && filterSliver == null) return child;
    return CustomScrollView(
      slivers: [
        ?headerSliver,
        ?filterSliver,
        SliverFillRemaining(hasScrollBody: false, child: child),
      ],
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = historyFeedControllerProvider(feedQuery);
    controller() => ref.read(provider.notifier);
    final l10n = context.l10n;
    return PagedFeedView(
      provider: provider,
      controller: controller,
      errorTitle: l10n.historyLoadFailed,
      retryLabel: l10n.retry,
      useBodySnapshot: false,
      listenRefreshError: false,
      // Keep the scrollable header + filter bar visible immediately on filter
      // or search changes while deferring only the inner spinner by 150ms.
      loadingGrace: Duration.zero,
      loadingBuilder: (_) => _withHeaderSlivers(
        DelayedLoadingGate(builder: (_) => const FeedLoading()),
      ),
      emptyBuilder: (context, _) {
        if (feedQuery.hasFilter) {
          return _withHeaderSlivers(
            FeedEmpty(
              icon: feedQuery.query.isNotEmpty
                  ? AppIcons.searchOff
                  : AppIcons.history,
              title: l10n.historyFilterEmpty,
              actionLabel: l10n.historyClearFilter,
              actionIcon: UiIcons.reset,
              onAction: onClearFilter,
            ),
          );
        }
        return _withHeaderSlivers(
          Consumer(
            builder: (context, ref, _) {
              // With local recording off nothing will show up here: say so and
              // offer the switch instead.
              final recording = ref.watch(
                settingsProvider.select(
                  (async) => async.value?.enableHistory ?? true,
                ),
              );
              return FeedEmpty(
                icon: AppIcons.history,
                title: l10n.historyEmpty,
                detail: recording
                    ? null
                    : l10n.historyEmptyRecordingOff(l10n.historyRecordLocal),
                actionLabel: recording ? null : l10n.historyTurnOnRecording,
                actionIcon: AppIcons.history,
                onAction: recording
                    ? null
                    : () => unawaited(
                        persistSettings(
                          context,
                          () => ref
                              .read(settingsProvider.notifier)
                              .patch((s) => s.copyWith(enableHistory: true)),
                        ),
                      ),
              );
            },
          ),
        );
      },
      dataBuilder: (context, ref, state) {
        final entries = [
          for (final key in state.ids)
            if (controller().recordFor(key) case final record?)
              (key: key, record: record),
        ];
        final orderedKeys = [for (final entry in entries) entry.key];

        return PagedFeedScrollHost(
          itemCount: state.ids.length,
          basePhysics: null,
          // A new generation or filter starts at the top, not at the offset
          // kept for the list it replaced.
          scrollKey: PageStorageKey(
            'history-${feedQuery.accountId}-'
            '${feedQuery.contentType?.storageValue ?? 'all'}-'
            '${feedQuery.query}-$generation',
          ),
          restorationId: 'history-${feedQuery.accountId}',
          onRefresh: () => controller().refresh(),
          onLoadMore: () => controller().loadMore(),
          slivers: [
            ?headerSliver,
            ?filterSliver,
            IllustFeedGrid(
              padding: const EdgeInsets.symmetric(
                horizontal: ParfaitSpacing.lg - ParfaitSpacing.xxs,
                vertical: ParfaitSpacing.sm,
              ),
              mainAxisSpacing: IllustFeedGrid.defaultMainAxisSpacing,
              itemCount: entries.length,
              warmTexts: (context, index) {
                final record = entries[index].record;
                final entity = record.contentType == HistoryContentType.illust
                    ? ref.read(illustStoreProvider).get(record.contentId)
                    : null;
                return entity == null
                    ? const []
                    : IllustCard.warmTexts(context, entity);
              },
              itemBuilder: (context, index) => Removable(
                id: entries[index].key,
                style: RemovalStyle.tile,
                child: HistoryEntry(
                  record: entries[index].record,
                  recordKey: entries[index].key,
                  managing: managing,
                  selected: selectedKeys.contains(entries[index].key),
                  onToggle: (key) => onToggle(key, orderedKeys),
                  onEnterManaging: onEnterManaging,
                ),
              ),
            ),
          ],
          tail: Builder(
            builder: (context) => Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: FeedTail(
                feed: state,
                errorTitle: l10n.historyLoadFailed,
                retryLabel: l10n.retry,
                onRetry: () => controller().retryLoadMore(),
              ),
            ),
          ),
        );
      },
    );
  }
}
