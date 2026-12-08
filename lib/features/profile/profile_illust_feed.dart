import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/icons/ui_icons.dart';
import '../../app/widgets/feed/feed_grid.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/feed/illust_card.dart';
import '../../app/widgets/skeleton/illust_grid_skeleton.dart';
import '../../core/entity/illust_entity.dart';
import '../../core/entity/illust_store.dart';
import '../../core/profile/profile_feed_controller.dart';
import '../../core/profile/profile_models.dart';
import '../../l10n/context.dart';
import 'profile_work_tag_filter.dart';

/// Grid padding shared by this feed and `ProfileSkeleton`'s grid block.
const gridPadding = IllustFeedGrid.defaultPadding;

class ProfileIllustFeed extends ConsumerWidget {
  const ProfileIllustFeed({
    super.key,
    required this.feedKey,
    this.localFilter,
    this.onClearLocalFilter,
    this.isNested = true,
  });

  final ProfileFeedKey feedKey;
  final String? localFilter;
  final VoidCallback? onClearLocalFilter;

  /// True inside [UserPage]'s `NestedScrollView`; false on standalone pages
  /// (bookmark tag feed, wide Me workspace panes) so pull-to-refresh omits
  /// `nestedHeader` and pointer wheels get `SmoothWheelScroll`.
  final bool isNested;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = profileIllustFeedProvider(feedKey);
    controller() => ref.read(provider.notifier);
    final l10n = context.l10n;
    return PagedFeedView(
      provider: provider,
      controller: controller,
      errorTitle: l10n.profileLoadFailed,
      retryLabel: l10n.profileRetry,
      useBodySnapshot: false,
      listenRefreshError: false,
      loadingBuilder: (_) =>
          IllustGridSkeleton(label: l10n.contentLoading, padding: gridPadding),
      dataBuilder: (context, ref, feed) {
        final entities = ref.watch(illustStoreProvider).getAll(feed.ids);
        final query = localFilter?.trim().toLowerCase() ?? '';
        final visibleEntities = query.isEmpty
            ? entities
            : entities
                  .where((entity) => _matchesLocalFilter(entity, query))
                  .toList(growable: false);
        final heroScope =
            'profile:${feedKey.userId}:${feedKey.kind.name}:'
            '${feedKey.workType.name}:${feedKey.restrict.name}:'
            '${feedKey.bookmarkTag ?? ''}';

        return ProfileFilterRefillRunner(
          filterKey: query.isEmpty ? null : '$feedKey:$query',
          visibleCount: visibleEntities.length,
          loadedCount: feed.ids.length,
          hasMore: !feed.exhausted,
          loadingMore: feed.showLoadMoreSpinner,
          hasLoadMoreError: feed.showLoadMoreError,
          onLoadMore: () => controller().loadMore(),
          child: PagedFeedScrollHost(
            itemCount: feed.ids.length,
            isNested: isNested,
            selectable: true,
            scrollKey: PageStorageKey(feedKey),
            restorationId: 'profile-${feedKey.toString()}',
            onRefresh: () => controller().refresh(),
            onLoadMore: () => controller().loadMore(),
            slivers: [
              if (visibleEntities.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  // Bookmarks are not filtered: an empty page there is
                  // not the filters' doing.
                  child:
                      feed.isAllHidden &&
                          query.isEmpty &&
                          controller().localFilterEnabled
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
                IllustFeedGrid(
                  padding: gridPadding,
                  itemIds: [for (final e in visibleEntities) e.id],
                  itemCount: visibleEntities.length,
                  pagerLoadMore: () => controller().loadMore(),
                  warmTexts: (context, index) =>
                      IllustCard.warmTexts(context, visibleEntities[index]),
                  items: visibleEntities,
                  itemDeps: heroScope,
                  itemBuilder: (context, index) => IllustCard(
                    entity: visibleEntities[index],
                    heroScope: heroScope,
                  ),
                ),
            ],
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

bool _matchesLocalFilter(IllustEntity entity, String query) =>
    entity.title.toLowerCase().contains(query) ||
    entity.tags.any(
      (tag) =>
          tag.name.toLowerCase().contains(query) ||
          (tag.translatedName?.toLowerCase().contains(query) ?? false),
    );
