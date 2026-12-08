import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/icons/app_icons.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/widgets/feed/feed_grid.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/feed/illust_card.dart';
import '../../app/widgets/skeleton/illust_grid_skeleton.dart';
import '../../core/entity/illust_store.dart';
import '../../core/illust/ranking_feed_controller.dart';
import '../../core/illust/ranking_repository.dart';
import '../../core/ranking/ranking_catalog.dart';
import '../../l10n/context.dart';
import 'ranking_podium.dart';
import 'ranking_tabs.dart';

/// The illust ranking, a home branch root: [RankingTabs] over the illust
/// categories, each a grid of ranked works.
class RankingPage extends StatelessWidget {
  const RankingPage({
    super.key,
    this.initialMode,
    this.date,
    this.onRouteChanged,
  });

  /// The route's `?mode=`; null opens on the last category viewed.
  final RankingMode? initialMode;

  /// The ranking day from the route; null is the latest.
  final DateTime? date;
  final RankingRouteChanged<RankingMode>? onRouteChanged;

  @override
  Widget build(BuildContext context) {
    return RankingTabs<RankingMode>(
      catalog: illustRankingCatalog,
      routeMode: initialMode,
      date: date,
      onRouteChanged: onRouteChanged,
      switchLabel: context.l10n.novelRanking,
      switchIcon: AppIcons.novel,
      onSwitch: openNovelRanking,
      showGalleryControls: true,
      enableDesktopInspector: true,
      bodyBuilder: (mode, date, scrollController) => _RankingModeBody(
        feedKey: (mode: mode, date: date),
        scrollController: scrollController,
      ),
    );
  }
}

class _RankingModeBody extends ConsumerWidget {
  const _RankingModeBody({
    required this.feedKey,
    required this.scrollController,
  });

  final RankingFeedKey feedKey;
  final ScrollController scrollController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = rankingFeedControllerProvider(feedKey);
    controller() => ref.read(provider.notifier);
    final listId = rankingListId(feedKey.mode, feedKey.date);
    final l10n = context.l10n;
    return PagedFeedView(
      provider: provider,
      controller: controller,
      errorTitle: rankingLoadFailedTitle(context, feedKey.mode),
      retryLabel: l10n.retry,
      checkAllHidden: true,
      loadingBuilder: (_) => IllustGridSkeleton(label: l10n.contentLoading),
      emptyBuilder: (context, _) =>
          rankingEmpty(context, feedKey.mode, () => controller().refresh()),
      dataBuilder: (context, ref, feed) {
        final entities = ref.watch(illustStoreProvider).getAll(feed.ids);
        return PagedFeedScrollHost(
          itemCount: feed.ids.length,
          scrollController: scrollController,
          scrollKey: PageStorageKey('ranking-$listId'),
          restorationId: 'ranking-$listId',
          selectable: true,
          bottomNavSpacer: true,
          onRefresh: () => controller().refresh(),
          onLoadMore: () => controller().loadMore(),
          slivers: [
            IllustFeedGrid(
              itemIds: [for (final e in entities) e.id],
              itemCount: entities.length,
              pagerLoadMore: () => controller().loadMore(),
              warmTexts: (context, index) =>
                  IllustCard.warmTexts(context, entities[index]),
              items: entities,
              itemDeps: listId,
              leadingSliverItemCount: 3,
              leadingSliverBuilder:
                  (context, crossAxisExtent, padding, buildItem) =>
                      RankingPodiumSliver(
                        crossAxisExtent: crossAxisExtent,
                        padding: padding,
                        buildItem: buildItem,
                      ),
              itemBuilder: (context, index) => IllustCard(
                entity: entities[index],
                heroScope: 'ranking:$listId',
                rank: index + 1,
              ),
            ),
          ],
          tail: ProviderFeedTail(
            provider: provider,
            onRetry: () => controller().retryLoadMore(),
            errorTitle: l10n.rankingLoadMoreFailed,
            retryLabel: l10n.retry,
          ),
        );
      },
    );
  }
}
