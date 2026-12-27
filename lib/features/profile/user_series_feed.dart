import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/icons/app_icons.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/pixiv_image.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/feed/feed_grid.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/feed/illust_card.dart';
import '../../core/entity/stored_entities.dart';
import '../../core/series/series_feed_controller.dart';
import '../../core/series/series_models.dart';
import '../../core/series/series_store.dart';
import '../../l10n/context.dart';
import 'profile_illust_feed.dart' show gridPadding;

/// Profile work-tab section: the user's public illust series as a card
/// grid (`/v1/user/illust-series`). Mounted inside the profile
/// NestedScrollView, so it keeps the nested refresh contract of the
/// sibling work feeds.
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
      useBodySnapshot: true,
      listenRefreshError: false,
      loadingBuilder: (_) => FeedLoading(label: l10n.contentLoading),
      dataBuilder: (context, ref, feed) {
        final entities = ref
            .watch(
              illustSeriesStoreProvider.select(
                (store) => StoredEntities(store, feed.ids),
              ),
            )
            .items;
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
                padding: gridPadding,
                itemIds: [for (final e in entities) e.id],
                itemCount: entities.length,
                items: entities,
                itemBuilder: (context, index) =>
                    _UserSeriesCardView(series: entities[index]),
              ),
          ],
          tail: ProviderFeedTail(
            provider: provider,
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
    final theme = ParfaitTheme.of(context);
    final typography = theme.typography;
    final cover = series.coverUrl;
    final countText = series.workCount == null
        ? null
        : context.l10n.seriesWorksCount(series.workCount!);
    void open() => openIllustSeries(context, series.id);
    return Semantics(
      container: true,
      button: true,
      image: cover != null,
      label: [series.title, ?countText].join(', '),
      onTap: open,
      child: ExcludeSemantics(
        child: ParfaitTappable(
          borderRadius: ParfaitShape.artwork,
          onTap: open,
          semanticButton: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRSuperellipse(
                borderRadius: ParfaitShape.artwork,
                child: AspectRatio(
                  aspectRatio: 1.4,
                  child: cover != null
                      ? () {
                          final width = FeedItemExtent.maybeOf(context) ?? 180;
                          return PixivImage.feed(
                            cover,
                            layoutWidth: width,
                            decodeWidth: PixivImage.feedDecodeWidthOf(
                              context,
                              width,
                            ),
                          );
                        }()
                      : ColoredBox(
                          color: theme.colors.surfaces.inset,
                          child: const Center(
                            child: Icon(AppIcons.series, size: 36),
                          ),
                        ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  IllustCard.textIndent,
                  ParfaitSpacing.xs,
                  IllustCard.textIndent,
                  ParfaitSpacing.xs,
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
                    if (countText != null)
                      Text(countText, style: typography.bodySmall),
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
