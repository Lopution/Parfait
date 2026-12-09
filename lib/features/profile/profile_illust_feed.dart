import 'package:flutter/widgets.dart';

import '../../app/widgets/feed/feed_grid.dart';
import '../../app/widgets/feed/illust_card.dart';
import '../../app/widgets/skeleton/illust_grid_skeleton.dart';
import '../../core/entity/illust_entity.dart';
import '../../core/entity/illust_store.dart';
import '../../core/profile/profile_feed_controller.dart';
import '../../core/profile/profile_models.dart';
import '../../l10n/context.dart';
import 'profile_filtered_feed.dart';

/// Grid padding shared by this feed and `ProfileSkeleton`'s grid block.
const gridPadding = IllustFeedGrid.defaultPadding;

class ProfileIllustFeed extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final provider = profileIllustFeedProvider(feedKey);
    final heroScope =
        'profile:${feedKey.userId}:${feedKey.kind.name}:'
        '${feedKey.workType.name}:${feedKey.restrict.name}:'
        '${feedKey.bookmarkTag ?? ''}';
    return buildProfileFilteredFeed<IllustEntity>(
      provider: provider,
      controller: (ref) => ref.read(provider.notifier),
      loadingBuilder: (context) => IllustGridSkeleton(
        label: context.l10n.contentLoading,
        padding: gridPadding,
      ),
      loadItems: (ref, ids) => ref.watch(illustStoreProvider).getAll(ids),
      matchesFilter: (entity, query) => matchesProfileLocalFilter(
        entity.title,
        entity.tags,
        (t) => t.name,
        (t) => t.translatedName,
        query,
      ),
      scrollKey: PageStorageKey(feedKey),
      restorationId: 'profile-$feedKey',
      filterKeyPrefix: '$feedKey',
      localFilter: localFilter,
      onClearLocalFilter: onClearLocalFilter,
      isNested: isNested,
      selectable: true,
      requireLocalFilterForAllHidden: true,
      sliverBuilder: (context, visibleEntities, controller) => IllustFeedGrid(
        padding: gridPadding,
        itemIds: [for (final e in visibleEntities) e.id],
        itemCount: visibleEntities.length,
        pagerLoadMore: () => controller().loadMore(),
        warmTexts: (context, index) =>
            IllustCard.warmTexts(context, visibleEntities[index]),
        items: visibleEntities,
        itemDeps: heroScope,
        itemBuilder: (context, index) =>
            IllustCard(entity: visibleEntities[index], heroScope: heroScope),
      ),
    );
  }
}
