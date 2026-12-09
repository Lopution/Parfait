import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/icons/app_icons.dart';
import '../../app/layout/card_columns.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/widgets/novel_entry.dart';
import '../../app/widgets/skeleton/list_skeletons.dart';
import '../../core/entity/stored_entities.dart';
import '../../core/novel/novel_ranking_feed_controller.dart';
import '../../core/novel/novel_repository.dart';
import '../../core/novel/novel_store.dart';
import '../../core/ranking/ranking_catalog.dart';
import '../../l10n/context.dart';
import 'ranking_mode_body.dart';
import 'ranking_tabs.dart';

/// The novel ranking, pushed from the illust ranking: [RankingTabs] over
/// the novel categories, each a list of ranked novels.
class NovelRankingPage extends StatelessWidget {
  const NovelRankingPage({
    super.key,
    this.initialMode,
    this.date,
    this.onRouteChanged,
  });

  /// The route's `?mode=`; null opens on the last category viewed.
  final NovelRankingMode? initialMode;

  /// The ranking day from the route; null is the latest.
  final DateTime? date;
  final RankingRouteChanged<NovelRankingMode>? onRouteChanged;

  @override
  Widget build(BuildContext context) {
    return RankingTabs<NovelRankingMode>(
      catalog: novelRankingCatalog,
      routeMode: initialMode,
      date: date,
      onRouteChanged: onRouteChanged,
      switchLabel: context.l10n.rankingIllust,
      switchIcon: AppIcons.illust,
      onSwitch: openIllustRanking,
      bodyBuilder: rankingModeBodyBuilder<NovelRankingMode>(
        resolveFeed: (mode, date) {
          final p = novelRankingFeedProvider((mode: mode, date: date));
          return (provider: p, controller: (ref) => ref.read(p.notifier));
        },
        storagePrefix: 'novel-ranking',
        loadingBuilder: (context) =>
            NovelListSkeleton(label: context.l10n.novelLoading),
        sliversBuilder: (context, ref, feed, _, _) {
          final entities = ref
              .watch(
                novelStoreProvider.select(
                  (store) => StoredEntities(store, feed.ids),
                ),
              )
              .items;
          return [
            SliverPadding(
              padding: const EdgeInsets.only(top: FuncSpacing.sm),
              sliver: SliverCardList(
                itemCount: entities.length,
                firstId: entities.firstOrNull?.id,
                warmTexts: (context, index) =>
                    NovelEntry.warmTexts(context, entities[index]),
                items: entities,
                itemBuilder: (context, index) => KeyedSubtree(
                  key: ValueKey(entities[index].id),
                  child: NovelEntry.ranking(
                    entity: entities[index],
                    rank: index + 1,
                  ),
                ),
              ),
            ),
          ];
        },
      ),
    );
  }
}
