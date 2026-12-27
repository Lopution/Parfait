import 'package:flutter/widgets.dart';

import '../../app/icons/app_icons.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/widgets/feed/feed_grid.dart';
import '../../app/widgets/feed/illust_card.dart';
import '../../core/entity/illust_store.dart';
import '../../core/illust/ranking_feed_controller.dart';
import '../../core/illust/ranking_repository.dart';
import '../../core/ranking/ranking_catalog.dart';
import '../../l10n/context.dart';
import 'ranking_mode_body.dart';
import 'ranking_podium.dart';
import 'ranking_podium_skeleton.dart';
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
      bodyBuilder: rankingModeBodyBuilder<RankingMode>(
        resolveFeed: (mode, date) {
          final p = rankingFeedControllerProvider((mode: mode, date: date));
          return (provider: p, controller: (ref) => ref.read(p.notifier));
        },
        storagePrefix: 'ranking',
        selectable: true,
        bottomNavSpacer: true,
        loadingBuilder: (context) =>
            RankingPodiumSkeleton(label: context.l10n.contentLoading),
        sliversBuilder: (context, ref, feed, listId, controller) {
          final entities = ref.watch(illustStoreProvider).getAll(feed.ids);
          return [
            IllustFeedGrid(
              itemIds: [for (final e in entities) e.id],
              itemCount: entities.length,
              pagerLoadMore: () => controller().loadMore(),
              warmTexts: (context, index) =>
                  IllustCard.warmTexts(context, entities[index]),
              items: entities,
              exactIllustExtent: true,
              illustRank: (i) => i + 1,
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
          ];
        },
      ),
    );
  }
}
