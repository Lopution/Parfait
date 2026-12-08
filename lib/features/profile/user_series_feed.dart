import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/icons/app_icons.dart';
import '../../app/motion/press_scale.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/pixiv_image.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/feed/feed_grid.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/skeleton/illust_grid_skeleton.dart';
import '../../core/series/series_feed_controller.dart';
import '../../core/series/series_models.dart';
import '../../core/series/series_store.dart';
import '../../l10n/context.dart';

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
    final provider = userSeriesFeedProvider(userId);
    controller() => ref.read(provider.notifier);
    final l10n = context.l10n;
    return PagedFeedView(
      provider: provider,
      controller: controller,
      errorTitle: l10n.seriesLoadFailed,
      retryLabel: l10n.retry,
      useBodySnapshot: false,
      listenRefreshError: false,
      loadingBuilder: (_) => IllustGridSkeleton(
        label: l10n.contentLoading,
        padding: _gridPadding,
        mainAxisSpacing: _gridMainAxisSpacing,
      ),
      dataBuilder: (context, ref, feed) {
        final store = ref.watch(illustSeriesStoreProvider);
        final entities = [
          for (final id in feed.ids)
            if (store[id] != null) store[id]!,
        ];
        return PagedFeedScrollHost(
          itemCount: feed.ids.length,
          isNested: true,
          scrollKey: PageStorageKey('user-series-$userId'),
          restorationId: 'user-series-$userId',
          onRefresh: () => controller().refresh(),
          onLoadMore: () => controller().loadMore(),
          slivers: [
            if (entities.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: FeedEmpty(
                  icon: AppIcons.series,
                  title: l10n.profileItemsEmpty,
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
          ],
          tail: FeedTail(
            feed: feed,
            onRetry: () => controller().retryLoadMore(),
            errorTitle: l10n.seriesLoadMoreFailed,
            retryLabel: l10n.retry,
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
