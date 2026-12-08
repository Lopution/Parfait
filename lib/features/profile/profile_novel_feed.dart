import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/icons/ui_icons.dart';
import '../../app/layout/card_columns.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/novel_entry.dart';
import '../../app/widgets/skeleton/list_skeletons.dart';
import '../../core/entity/stored_entities.dart';
import '../../core/novel/novel_entity.dart';
import '../../core/novel/novel_feed_controller.dart';
import '../../core/novel/novel_store.dart';
import '../../core/paging/paged_feed_controller.dart';
import '../../core/profile/profile_models.dart';
import '../../l10n/context.dart';
import 'profile_work_tag_filter.dart';

/// A user's novels, or their novel bookmarks when [feedKey] is a
/// bookmarks key. [localFilter] narrows the loaded list to titles and tags
/// that contain it, as on the illust list.
class ProfileNovelFeed extends ConsumerWidget {
  const ProfileNovelFeed({
    super.key,
    required this.feedKey,
    this.localFilter,
    this.onClearLocalFilter,
    this.isNested = true,
  });

  final ProfileFeedKey feedKey;
  final String? localFilter;
  final VoidCallback? onClearLocalFilter;

  /// True inside [UserPage]'s `NestedScrollView`; false on standalone pages.
  final bool isNested;

  bool get _bookmarks => feedKey.kind == ProfileFeedKind.bookmarks;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = _bookmarks
        ? userNovelBookmarksFeedProvider(feedKey)
        : userNovelFeedProvider(feedKey.userId);
    PagedFeedController controller() => _bookmarks
        ? ref.read(userNovelBookmarksFeedProvider(feedKey).notifier)
        : ref.read(userNovelFeedProvider(feedKey.userId).notifier);
    final l10n = context.l10n;
    return PagedFeedView(
      provider: provider,
      controller: controller,
      errorTitle: l10n.profileLoadFailed,
      retryLabel: l10n.profileRetry,
      useBodySnapshot: false,
      listenRefreshError: false,
      loadingBuilder: (_) => NovelListSkeleton(label: l10n.novelLoading),
      dataBuilder: (context, ref, feed) {
        final loaded = ref
            .watch(
              novelStoreProvider.select(
                (store) => StoredEntities(store, feed.ids),
              ),
            )
            .items;
        final query = localFilter?.trim().toLowerCase() ?? '';
        final novels = query.isEmpty
            ? loaded
            : [
                for (final novel in loaded)
                  if (_matchesLocalFilter(novel, query)) novel,
              ];
        // The works list keeps its storage id; the bookmarks list takes
        // its key's, like the illust lists.
        final storageId = _bookmarks
            ? 'profile-$feedKey'
            : 'profile-novel-${feedKey.userId}';
        return ProfileFilterRefillRunner(
          filterKey: query.isEmpty ? null : '$storageId:$query',
          visibleCount: novels.length,
          loadedCount: feed.ids.length,
          hasMore: !feed.exhausted,
          loadingMore: feed.showLoadMoreSpinner,
          hasLoadMoreError: feed.showLoadMoreError,
          onLoadMore: () => controller().loadMore(),
          child: PagedFeedScrollHost(
            itemCount: feed.ids.length,
            isNested: isNested,
            deferredCache: false,
            scrollKey: PageStorageKey(storageId),
            restorationId: storageId,
            onRefresh: () => controller().refresh(),
            onLoadMore: () => controller().loadMore(),
            slivers: [
              if (novels.isEmpty)
                // Same centred empty state as the works tab — not a
                // top-aligned list item.
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: feed.isAllHidden && query.isEmpty
                      ? FeedAllHidden(
                          feed: feed,
                          onLoadMore: () => controller().retryLoadMore(),
                        )
                      : query.isNotEmpty
                      ? ProfileFilteredEmptyState(
                          hasMore: !feed.exhausted,
                          loadingMore: feed.showLoadMoreSpinner,
                          onLoadMore: () => controller().retryLoadMore(),
                          onClearFilter: onClearLocalFilter,
                        )
                      : FeedEmpty(
                          icon: UiIcons.inbox,
                          title: l10n.profileItemsEmpty,
                        ),
                )
              else
                SliverCardList(
                  itemCount: novels.length,
                  firstId: novels.first.id,
                  warmTexts: (context, index) =>
                      NovelEntry.warmTexts(context, novels[index]),
                  items: novels,
                  itemBuilder: (context, index) =>
                      NovelEntry.regular(entity: novels[index]),
                ),
            ],
            // Under a filter that matches nothing too: the pages not
            // loaded yet may hold a match.
            tail: FeedTail(
              feed: feed,
              onRetry: () => controller().retryLoadMore(),
              errorTitle: l10n.profileLoadMoreFailed,
              retryLabel: l10n.profileRetry,
            ),
          ),
        );
      },
    );
  }
}

bool _matchesLocalFilter(NovelEntity novel, String query) =>
    novel.title.toLowerCase().contains(query) ||
    novel.tags.any(
      (tag) =>
          tag.name.toLowerCase().contains(query) ||
          (tag.translatedName?.toLowerCase().contains(query) ?? false),
    );
