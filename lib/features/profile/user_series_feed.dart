import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/layout/deferred_cache_scroll_view.dart';
import '../../app/motion/press_scale.dart';
import '../../app/pull_to_refresh.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/feed/feed_grid.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/skeleton/illust_grid_skeleton.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/pixiv_image.dart';
import '../../core/network/api_error.dart';
import '../../core/series/series_feed_controller.dart';
import '../../core/series/series_models.dart';
import '../../core/series/series_store.dart';
import '../../l10n/context.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/widgets/feed/load_more_listener.dart';
import '../../app/icons/app_icons.dart';

/// Profile work-tab section: the user's public illust series as a card
/// grid (`/v1/user/illust-series`). Mounted inside the profile
/// NestedScrollView, so it keeps the nested refresh contract of the
/// sibling work feeds.
/// Grid padding and spacing shared by this feed and its first-load
/// skeleton.
const _gridPadding = EdgeInsets.symmetric(
  horizontal: FuncSpacing.md,
  vertical: FuncSpacing.sm,
);
const _gridMainAxisSpacing = FuncSpacing.sm;

class UserSeriesFeed extends ConsumerWidget {
  const UserSeriesFeed({super.key, required this.userId});

  final int userId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(userSeriesFeedProvider(userId));
    return async.when(
      loading: () => IllustGridSkeleton(
        label: context.l10n.contentLoading,
        padding: _gridPadding,
        mainAxisSpacing: _gridMainAxisSpacing,
      ),
      error: (error, _) => FeedError(
        title: context.l10n.seriesLoadFailed,
        error: error,
        retryLabel: context.l10n.retry,
        onRetry: () =>
            ref.read(userSeriesFeedProvider(userId).notifier).retryInitial(),
      ),
      data: (feed) {
        if (feed.showInitialError) {
          return FeedError(
            title: context.l10n.seriesLoadFailed,
            error: feed.initialError ?? const ApiParseError('unknown error'),
            retryLabel: context.l10n.retry,
            onRetry: () => ref
                .read(userSeriesFeedProvider(userId).notifier)
                .retryInitial(),
          );
        }
        if (feed.showInitialSpinner) {
          return IllustGridSkeleton(
            label: context.l10n.contentLoading,
            padding: _gridPadding,
            mainAxisSpacing: _gridMainAxisSpacing,
          );
        }
        final store = ref.watch(illustSeriesStoreProvider);
        final entities = [
          for (final id in feed.ids)
            if (store[id] != null) store[id]!,
        ];
        return PullToRefresh(
          isNested: true,
          onRefresh: () =>
              ref.read(userSeriesFeedProvider(userId).notifier).refresh(),
          child: LoadMoreListener(
            itemCount: feed.ids.length,
            onLoadMore: () =>
                ref.read(userSeriesFeedProvider(userId).notifier).loadMore(),
            child: DeferredCacheScrollView(
              key: PageStorageKey('user-series-$userId'),
              restorationId: 'user-series-$userId',
              physics: const AlwaysScrollableScrollPhysics(),
              scrollCacheExtent: kFeedCacheExtent,
              slivers: [
                PullToRefresh.nestedHeader,
                if (entities.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: FeedEmpty(
                      icon: AppIcons.series,
                      title: context.l10n.profileItemsEmpty,
                    ),
                  )
                else
                  IllustFeedGrid(
                    padding: _gridPadding,
                    mainAxisSpacing: _gridMainAxisSpacing,
                    itemIds: [for (final e in entities) e.id],
                    itemCount: entities.length,
                    items: entities,
                    itemBuilder: (context, index) =>
                        _UserSeriesCardView(series: entities[index]),
                  ),
                SliverToBoxAdapter(
                  child: FeedTail(
                    feed: feed,
                    onRetry: () => ref
                        .read(userSeriesFeedProvider(userId).notifier)
                        .retryLoadMore(),
                    errorTitle: context.l10n.seriesLoadMoreFailed,
                    retryLabel: context.l10n.retry,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _UserSeriesCardView extends StatelessWidget {
  const _UserSeriesCardView({required this.series});

  final IllustSeriesEntity series;

  @override
  Widget build(BuildContext context) {
    final typography = ParfaitTheme.typographyOf(context);
    final cover = series.coverUrl;
    return PressScale(
      child: ParfaitSurface(
        level: SurfaceLevel.group,
        borderRadius: ParfaitShape.card,
        clipContent: true,
        child: ParfaitTappable(
          borderRadius: ParfaitShape.card,
          onTap: () => openIllustSeries(context, series.id),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (cover != null)
                AspectRatio(
                  aspectRatio: 1.4,
                  child: PixivImage.feed(
                    cover,
                    layoutWidth: FeedItemExtent.maybeOf(context) ?? 180,
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  FuncSpacing.sm,
                  FuncSpacing.xs,
                  FuncSpacing.sm,
                  FuncSpacing.sm,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      series.title,
                      style: typography.titleSmall,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (series.workCount != null)
                      Text(
                        context.l10n.seriesWorksCount(series.workCount!),
                        style: typography.bodySmall,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
