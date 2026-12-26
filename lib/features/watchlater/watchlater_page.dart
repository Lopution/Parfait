import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/icons/app_icons.dart';
import '../../app/icons/ui_icons.dart';
import '../../app/layout/deferred_cache_scroll_view.dart';
import '../../app/motion/removal.dart';
import '../../app/pull_to_refresh.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/parfait_large_title_header.dart';
import '../../app/widgets/errors/error_details.dart';
import '../../app/widgets/feed/desktop_gallery_controls.dart';
import '../../app/widgets/feed/desktop_inspectable_gallery.dart';
import '../../app/widgets/feed/feed_grid.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/feed/illust_card.dart';
import '../../app/widgets/local_selection_mixin.dart';
import '../../app/widgets/selectable_tile.dart';
import '../../app/widgets/selection_app_bar.dart';
import '../../app/widgets/smooth_wheel_scroll.dart';
import '../../app/widgets/undo_snack_bar.dart';
import '../../core/auth/account_store.dart';
import '../../core/watchlater/watch_later_repository.dart';
import '../../core/watchlater/watch_later_store.dart';
import '../../l10n/context.dart';

/// Local watch-later list: stashed illusts render straight from the stored
/// payload — no network. Long-pressing a card offers "remove" through the
/// same action registry as the feeds; "manage" selects several to remove at
/// once, with Undo.
class WatchLaterPage extends ConsumerStatefulWidget {
  const WatchLaterPage({super.key});

  @override
  ConsumerState<WatchLaterPage> createState() => _WatchLaterPageState();
}

class _WatchLaterPageState extends ConsumerState<WatchLaterPage>
    with LocalSelectionMixin<WatchLaterPage, int> {
  @override
  bool onSelectAllShortcut() {
    final list = ref.read(watchLaterStoreProvider).value ?? const [];
    if (list.isEmpty) return false;
    _selectAll(list);
    return true;
  }

  void _selectAll(List<WatchLaterEntry> entries) =>
      selectAllKeys(entries.map((e) => e.entity.id));

  /// The tiles leave first, then the rows go in one transaction; Undo puts
  /// them back in place (D5 — no confirmation). Account ownership, entry
  /// snapshots and the Undo prompt host are captured before the exit animation
  /// so a mid-exit account switch never deletes another account's rows and a
  /// quick back navigation still surfaces Undo (FB-08, FB-15).
  Future<void> _removeSelected() async {
    final ids = List<int>.of(selectedKeys);
    final accountId = ref.read(accountStoreProvider).value?.usableCurrent?.id;
    if (accountId == null) {
      exitManaging();
      return;
    }
    final container = ProviderScope.containerOf(context, listen: false);
    final idSet = ids.toSet();
    final snapshot = [
      for (final entry
          in ref.read(watchLaterStoreProvider).value ??
              const <WatchLaterEntry>[])
        if (idSet.contains(entry.entity.id)) entry,
    ];
    final store = ref.read(watchLaterStoreProvider.notifier);
    final reportFailure = deferErrorSnackBar(
      context,
      action: context.l10n.watchLaterSaveFailed,
    );
    final showUndo = deferUndoSnackBar(context, context.l10n.watchLaterRemoved);
    exitManaging();
    await removals.playExit(ids);
    final WatchLaterRemoval removal;
    try {
      final removed = await store.removeAll(
        ids,
        accountId: accountId,
        entries: snapshot,
      );
      if (removed == null) {
        if (mounted) removals.restore(ids);
        return;
      }
      removal = removed;
    } on Object catch (error, stack) {
      reportFailure(error, stack);
      if (mounted) removals.restore(ids);
      return;
    }
    final currentAccountId = container
        .read(accountStoreProvider)
        .value
        ?.usableCurrent
        ?.id;
    if (currentAccountId != accountId) return;
    showUndo(
      onUndo: (undoContainer) => undoContainer
          .read(watchLaterStoreProvider.notifier)
          .restoreAll(removal),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final entries = ref.watch(watchLaterStoreProvider);
    final list = entries.value ?? const <WatchLaterEntry>[];
    final hasScrollableList =
        entries.hasValue && !entries.hasError && list.isNotEmpty;
    // Entries removed elsewhere (a card's own action) leave the selection;
    // when the last item disappears, leave managing mode too.
    ref.listen(watchLaterStoreProvider, (_, next) {
      final ids = {
        for (final e in next.value ?? const <WatchLaterEntry>[]) e.entity.id,
      };
      if (ids.isEmpty && managing) {
        exitManaging();
        return;
      }
      if (selectedKeys.any((id) => !ids.contains(id))) {
        setState(() => retainSelectedWhere(ids.contains));
      }
    });
    return PopScope(
      // System back exits selection mode instead of popping the page.
      canPop: !managing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) exitManaging();
      },
      child: ParfaitScaffold(
        appBar: managing
            ? selectionAppBar(
                context,
                count: selectedKeys.length,
                onClose: exitManaging,
                actions: [
                  ParfaitButton.iconCircle(
                    tooltip: l10n.selectAll,
                    onPressed: () => _selectAll(list),
                    icon: UiIcons.selectAll,
                  ),
                  ParfaitButton.iconCircle(
                    tooltip: l10n.cardActionRemoveWatchLater,
                    onPressed: selectedKeys.isEmpty ? null : _removeSelected,
                    icon: UiIcons.removeCircle,
                  ),
                ],
              )
            : AppTopBar(
                title: Text(l10n.watchLaterTitle),
                largeTitle: hasScrollableList,
                scrollableLargeTitle: true,
                actions: [
                  DesktopGalleryControls(visible: list.isNotEmpty && !managing),
                  // Spelled out like every list's manage entry.
                  if (list.isNotEmpty)
                    ParfaitButton.quiet(
                      onPressed: enterManaging,
                      child: Text(l10n.manage),
                    ),
                ],
              ),
        body: DesktopInspectableGallery(
          enabled: !managing,
          child: PullToRefresh(
            onRefresh: () => ref.refresh(watchLaterStoreProvider.future),
            child: entries.when(
              loading: () => const Center(child: FeedLoading()),
              error: (error, _) => FeedError(
                title: l10n.watchLaterLoadFailed,
                error: error,
                retryLabel: l10n.retry,
                onRetry: () => ref.invalidate(watchLaterStoreProvider),
              ),
              data: (list) => list.isEmpty
                  ? FeedEmpty(
                      icon: AppIcons.watchLater,
                      title: l10n.watchLaterEmpty,
                    )
                  : RemovalScope(
                      controller: removals,
                      child: SmoothWheelScroll(
                        builder: (context, controller, physics) =>
                            DeferredCacheScrollView(
                              controller: controller,
                              physics: physics,
                              scrollCacheExtent: kFeedCacheExtent,
                              restorationId: 'watchlater',
                              slivers: [
                                SliverParfaitLargeTitleHeader(
                                  title: Text(l10n.watchLaterTitle),
                                  preserveSpaceOnly: managing,
                                ),
                                IllustFeedGrid(
                                  padding: EdgeInsets.fromLTRB(
                                    ParfaitSpacing.lg - ParfaitSpacing.xxs,
                                    ParfaitSpacing.sm,
                                    ParfaitSpacing.lg - ParfaitSpacing.xxs,
                                    ParfaitSpacing.sm +
                                        MediaQuery.paddingOf(context).bottom,
                                  ),
                                  mainAxisSpacing:
                                      IllustFeedGrid.defaultMainAxisSpacing,
                                  itemIds: [for (final e in list) e.entity.id],
                                  itemCount: list.length,
                                  warmTexts: (context, index) =>
                                      IllustCard.warmTexts(
                                        context,
                                        list[index].entity,
                                      ),
                                  itemBuilder: (context, index) {
                                    final id = list[index].entity.id;
                                    final orderedIds = [
                                      for (final e in list) e.entity.id,
                                    ];
                                    return Removable(
                                      id: id,
                                      style: RemovalStyle.tile,
                                      child: SelectableTile(
                                        managing: managing,
                                        selected: selectedKeys.contains(id),
                                        onToggle: () =>
                                            handleItemToggle(id, orderedIds),
                                        child: IllustCard(
                                          entity: list[index].entity,
                                          heroScope: 'watchlater',
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ],
                            ),
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
