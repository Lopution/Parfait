import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/icons/app_icons.dart';
import '../../app/layout/card_columns.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/novel_entry.dart';
import '../../app/widgets/skeleton/list_skeletons.dart';
import '../../core/entity/stored_entities.dart';
import '../../core/novel/novel_ranking_feed_controller.dart';
import '../../core/novel/novel_repository.dart';
import '../../core/novel/novel_store.dart';
import '../../core/ranking/ranking_catalog.dart';
import '../../l10n/context.dart';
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
      bodyBuilder: (mode, date, scrollController) => _NovelRankingModeBody(
        feedKey: (mode: mode, date: date),
        scrollController: scrollController,
      ),
    );
  }
}

class _NovelRankingModeBody extends ConsumerWidget {
  const _NovelRankingModeBody({
    required this.feedKey,
    required this.scrollController,
  });

  final NovelRankingFeedKey feedKey;
  final ScrollController scrollController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = novelRankingFeedProvider(feedKey);
    controller() => ref.read(provider.notifier);
    final listId = rankingListId(feedKey.mode, feedKey.date);
    final l10n = context.l10n;
    return PagedFeedView(
      provider: provider,
      controller: controller,
      errorTitle: rankingLoadFailedTitle(context, feedKey.mode),
      retryLabel: l10n.retry,
      checkAllHidden: true,
      loadingBuilder: (_) => NovelListSkeleton(label: l10n.novelLoading),
      emptyBuilder: (context, _) =>
          rankingEmpty(context, feedKey.mode, () => controller().refresh()),
      dataBuilder: (context, ref, feed) {
        final entities = ref
            .watch(
              novelStoreProvider.select(
                (store) => StoredEntities(store, feed.ids),
              ),
            )
            .items;
        return PagedFeedScrollHost(
          itemCount: feed.ids.length,
          scrollController: scrollController,
          scrollKey: PageStorageKey('novel-ranking-$listId'),
          restorationId: 'novel-ranking-$listId',
          onRefresh: () => controller().refresh(),
          onLoadMore: () => controller().loadMore(),
          slivers: [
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
