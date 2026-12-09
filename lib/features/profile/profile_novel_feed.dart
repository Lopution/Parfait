import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/layout/card_columns.dart';
import '../../app/widgets/novel_entry.dart';
import '../../app/widgets/skeleton/list_skeletons.dart';
import '../../core/entity/stored_entities.dart';
import '../../core/novel/novel_entity.dart';
import '../../core/novel/novel_feed_controller.dart';
import '../../core/novel/novel_store.dart';
import '../../core/profile/profile_models.dart';
import '../../l10n/context.dart';
import 'profile_filtered_feed.dart';

/// A user's novels, or their novel bookmarks when [feedKey] is a
/// bookmarks key. [localFilter] narrows the loaded list to titles and tags
/// that contain it, as on the illust list.
class ProfileNovelFeed extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final provider = _bookmarks
        ? userNovelBookmarksFeedProvider(feedKey)
        : userNovelFeedProvider(feedKey.userId);
    // The works list keeps its storage id; the bookmarks list takes
    // its key's, like the illust lists.
    final storageId = _bookmarks
        ? 'profile-$feedKey'
        : 'profile-novel-${feedKey.userId}';
    return buildProfileFilteredFeed<NovelEntity>(
      provider: provider,
      controller: (ref) => _bookmarks
          ? ref.read(userNovelBookmarksFeedProvider(feedKey).notifier)
          : ref.read(userNovelFeedProvider(feedKey.userId).notifier),
      loadingBuilder: (context) =>
          NovelListSkeleton(label: context.l10n.novelLoading),
      loadItems: (ref, ids) => ref
          .watch(
            novelStoreProvider.select((store) => StoredEntities(store, ids)),
          )
          .items,
      matchesFilter: (novel, query) => matchesProfileLocalFilter(
        novel.title,
        novel.tags,
        (t) => t.name,
        (t) => t.translatedName,
        query,
      ),
      scrollKey: PageStorageKey(storageId),
      restorationId: storageId,
      filterKeyPrefix: storageId,
      localFilter: localFilter,
      onClearLocalFilter: onClearLocalFilter,
      isNested: isNested,
      deferredCache: false,
      sliverBuilder: (context, novels, _) => SliverCardList(
        itemCount: novels.length,
        firstId: novels.first.id,
        warmTexts: (context, index) =>
            NovelEntry.warmTexts(context, novels[index]),
        items: novels,
        itemBuilder: (context, index) =>
            NovelEntry.regular(entity: novels[index]),
      ),
    );
  }
}
