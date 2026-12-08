import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/icons/app_icons.dart';
import '../../app/icons/ui_icons.dart';
import '../../app/layout/card_columns.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/feed/desktop_gallery_controls.dart';
import '../../app/widgets/feed/desktop_inspectable_gallery.dart';
import '../../app/widgets/feed/feed_grid.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/feed/illust_card.dart';
import '../../app/widgets/novel_entry.dart';
import '../../app/widgets/page_header.dart';
import '../../app/widgets/skeleton/illust_grid_skeleton.dart';
import '../../app/widgets/skeleton/list_skeletons.dart';
import '../../app/widgets/tab_swipe_switcher.dart';
import '../../core/entity/illust_store.dart';
import '../../core/entity/stored_entities.dart';
import '../../core/new/new_feed_controller.dart';
import '../../core/new/new_feed_models.dart';
import '../../core/novel/novel_store.dart';
import '../../core/paging/paged_feed_controller.dart';
import '../../core/search/search_models.dart';
import '../../l10n/context.dart';
import '../../l10n/lookup.dart';

/// Beta56 New page for one content [type]: scope tabs over that type's
/// feeds, the same shape as the ranking pages. The illust page is the
/// branch root and opens the novel page from its app bar, as the ranking
/// page opens the novel ranking. The scope is route-durable
/// (`?scope=`): [initialScope] seeds the tabs and tab changes echo back
/// through [onScopeChanged]. Each scope keeps its own feed state, scroll
/// offset and cursor — switching back does not refetch.
class NewPage extends StatefulWidget {
  const NewPage({
    super.key,
    this.type = NewFeedType.illust,
    this.initialScope = NewFeedScope.following,
    this.onScopeChanged,
  });

  final NewFeedType type;
  final NewFeedScope initialScope;
  final ValueChanged<NewFeedScope>? onScopeChanged;

  @override
  State<NewPage> createState() => _NewPageState();
}

class _NewPageState extends State<NewPage>
    with SingleTickerProviderStateMixin, ManagedTabsMixin<NewPage, NewFeedKey> {
  static const _scopes = NewFeedScope.values;

  NewFeedKey _keyFor(NewFeedScope scope) =>
      NewFeedKey(scope: scope, type: widget.type);

  @override
  List<NewFeedKey> get tabKeys => [for (final scope in _scopes) _keyFor(scope)];

  @override
  NewFeedKey get initialTabKey => _keyFor(widget.initialScope);

  @override
  bool get listenBranchReTap => true;

  @override
  void didUpdateWidget(NewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    syncExternalTab(_keyFor(widget.initialScope));
  }

  @override
  void onTabSelected(NewFeedKey key) => widget.onScopeChanged?.call(key.scope);

  @override
  Widget build(BuildContext context) {
    final isIllust = widget.type == NewFeedType.illust;
    return bindPrimaryScroll(
      controller: scrollControllerFor(activeTabKey),
      child: ParfaitScaffold(
        // Root pages own no inline composer: leaving the default `true`
        // would subscribe this whole subtree to per-frame viewInsets churn
        // every time the IME animates (e.g. the push that hides the search
        // keyboard) — a relayout storm across all five live branches.
        resizeToAvoidBottomInset: false,
        appBar: AppTopBar(
          titleSpacing: 0,
          title: ParfaitTabBar(
            controller: tabController,
            onTap: handleTabBarTap,
            labels: [
              for (final scope in _scopes)
                _newText(context, _scopeLabelKey(scope)),
            ],
          ),
          // Same entry as the ranking page's novel ranking. Other feature
          // entries (watchlist, local novels) live in the Me tab's content
          // group.
          actions: [
            if (isIllust) const DesktopGalleryControls(),
            if (isIllust)
              ParfaitButton.iconCircle(
                tooltip: context.l10n.newNovels,
                onPressed: () => openNewNovels(context),
                icon: AppIcons.novel,
              ),
            const HeaderRefresh(),
            HeaderSearch(
              // The header searches the kind this page shows. The pushed
              // novel page draws no entry (no branch root), but the kind it
              // would open must still match its feeds.
              type: switch (widget.type) {
                NewFeedType.illust => SearchResultType.illust,
                NewFeedType.novel => SearchResultType.novel,
              },
            ),
          ],
        ),
        body: DesktopInspectableGallery(
          active: isIllust,
          scopeKey: activeTabKey.scope,
          child: buildManagedTabSwipeBody(
            bodyBuilder: (key, scrollController) => _NewFeedBody(
              key: ValueKey(key),
              feedKey: key,
              scrollController: scrollController,
            ),
          ),
        ),
      ),
    );
  }

  String _scopeLabelKey(NewFeedScope scope) => switch (scope) {
    NewFeedScope.following => 'newFollowing',
    NewFeedScope.everyone => 'newEveryone',
    NewFeedScope.myPixiv => 'newMyPixiv',
  };
}

/// One keyed feed body. The state is kept alive by [NewPage]'s scope stack
/// so scroll/cursor/error state is not shared with another scope.
/// [scrollController] is owned by the page (one per [NewFeedKey]) so re-tap
/// gestures can address the visible feed.
class _NewFeedBody extends ConsumerWidget {
  const _NewFeedBody({
    super.key,
    required this.feedKey,
    required this.scrollController,
  });

  final NewFeedKey feedKey;
  final ScrollController scrollController;

  Widget _loading(BuildContext context) => feedKey.type == NewFeedType.illust
      ? IllustGridSkeleton(label: context.l10n.newLoading)
      : NovelListSkeleton(label: context.l10n.newLoading);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = newFeedProvider(feedKey);
    controller() => ref.read(provider.notifier);
    final l10n = context.l10n;
    final storageId = 'new-${feedKey.scope.name}-${feedKey.type.name}';
    return PagedFeedView(
      provider: provider,
      controller: controller,
      errorTitle: l10n.newLoadFailed,
      retryLabel: l10n.newRetry,
      onAsyncErrorRetry: () => ref.invalidate(provider),
      checkAllHidden: true,
      refreshErrorAction: l10n.newRefreshFailed,
      loadingBuilder: _loading,
      emptyBuilder: (context, _) => FeedEmpty(
        icon: UiIcons.inbox,
        title: l10n.newEmpty,
        retryLabel: l10n.refresh,
        onRefresh: () => controller().refresh(),
      ),
      dataBuilder: (context, ref, feed) => PagedFeedScrollHost(
        itemCount: feed.ids.length,
        scrollController: scrollController,
        scrollKey: PageStorageKey(storageId),
        restorationId: storageId,
        selectable: feedKey.type == NewFeedType.illust,
        bottomNavSpacer: true,
        onRefresh: () => controller().refresh(),
        onLoadMore: () => controller().loadMore(),
        slivers: [
          _buildContentSliver(ref, feed, () => controller().loadMore()),
        ],
        tail: ProviderFeedTail(
          provider: provider,
          onRetry: () => controller().retryLoadMore(),
          errorTitle: l10n.newLoadMoreFailed,
          retryLabel: l10n.newRetry,
        ),
      ),
    );
  }

  Widget _buildContentSliver(
    WidgetRef ref,
    PagedFeedState feed,
    VoidCallback onLoadMore,
  ) {
    if (feedKey.type == NewFeedType.illust) {
      final entities = ref.watch(illustStoreProvider).getAll(feed.ids);
      final heroScope = 'new:${feedKey.scope.name}:${feedKey.type.name}';
      return IllustFeedGrid(
        itemIds: [for (final e in entities) e.id],
        itemCount: entities.length,
        pagerLoadMore: onLoadMore,
        warmTexts: (context, index) =>
            IllustCard.warmTexts(context, entities[index]),
        items: entities,
        itemDeps: heroScope,
        itemBuilder: (context, index) =>
            IllustCard(entity: entities[index], heroScope: heroScope),
      );
    }
    final entities = ref
        .watch(
          novelStoreProvider.select((store) => StoredEntities(store, feed.ids)),
        )
        .items;
    return SliverPadding(
      padding: const EdgeInsets.only(top: FuncSpacing.sm),
      sliver: SliverCardList(
        itemCount: entities.length,
        firstId: entities.firstOrNull?.id,
        warmTexts: (context, index) =>
            NovelEntry.warmTexts(context, entities[index]),
        items: entities,
        itemBuilder: (context, index) =>
            NovelEntry.regular(entity: entities[index]),
      ),
    );
  }
}

String _newText(BuildContext context, String key) =>
    l10nLookup(context.l10n, key);
