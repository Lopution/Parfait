import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/format/app_format.dart';
import '../../app/icons/app_icons.dart';
import '../../app/layout/card_columns.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/pixiv_image.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/author_row.dart';
import '../../app/widgets/edge_icon_buttons.dart';
import '../../app/widgets/entity_row.dart';
import '../../app/widgets/feed/desktop_inspector_scope.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/series_page_scaffold.dart';
import '../../app/widgets/skeleton/list_skeletons.dart';
import '../../core/auth/account_store.dart';
import '../../core/entity/illust_entity.dart';
import '../../core/entity/illust_store.dart';
import '../../core/series/series_feed_controller.dart';
import '../../core/series/series_models.dart';
import '../../core/series/series_recent_open_store.dart';
import '../../core/series/series_store.dart';
import '../../core/watchlist/watchlist_models.dart';
import '../../l10n/context.dart';

/// One illust series: a header (cover/title/author/work count/caption) plus
/// the paginated episode list (`/v1/illust/series`, newest first). Episodes
/// are rows, not a grid: a reader looks for "which episode", so the number
/// and the title lead and the cover only identifies.
class IllustSeriesPage extends ConsumerWidget {
  const IllustSeriesPage({super.key, required this.seriesId});

  final int seriesId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final provider = illustSeriesFeedProvider(seriesId);
    final detail = ref.watch(illustSeriesStoreProvider)[seriesId];
    return SeriesPageScaffold(
      provider: provider,
      controller: () => ref.read(provider.notifier),
      categoryTitle: l10n.seriesTitle,
      seriesTitle: detail?.title,
      storageId: 'series-$seriesId',
      inspectableGallery: true,
      loadingBuilder: (_) => EpisodeListSkeleton(label: l10n.contentLoading),
      sliversBuilder: (context, ref, feed) {
        final entities = ref.watch(illustStoreProvider).getAll(feed.ids);
        return [
          if (detail != null)
            SliverToBoxAdapter(child: _SeriesHeader(detail: detail)),
          if (entities.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: FeedEmpty(icon: AppIcons.series, title: l10n.seriesEmpty),
            )
          else
            SliverCardList(
              itemCount: entities.length,
              items: entities,
              // What the episode numbers count from.
              itemDeps: (detail, entities.first.id),
              itemBuilder: (context, index) => _EpisodeRow(
                entity: entities[index],
                episode: _episodeNumber(index, entities, detail),
              ),
            ),
        ];
      },
    );
  }
}

/// The 1-based episode number of the row at [index]. pixiv sends no
/// per-work order here, so it is counted: from the series' work count down
/// when the list runs newest first (the usual order), from one up when it
/// starts at the first episode. Null when the count is unknown.
int? _episodeNumber(
  int index,
  List<IllustEntity> entities,
  IllustSeriesEntity? detail,
) {
  final first = detail?.firstContentId;
  final ascending = first != null && entities.first.id == first;
  if (ascending) return index + 1;
  final total = detail?.workCount;
  if (total == null || total - index < 1) return null;
  return total - index;
}

class _EpisodeRow extends StatelessWidget {
  const _EpisodeRow({required this.entity, required this.episode});

  final IllustEntity entity;
  final int? episode;

  /// Inset of the page-count badge — a fraction of a feed card's 7dp, to
  /// match the smaller cover.
  static const double _badgeInset = 4;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final episode = this.episode;
    final overline = episode == null ? null : l10n.seriesEpisode(episode);
    final created = DateTime.tryParse(entity.createDate ?? '');
    final inspector = DesktopInspectorScope.watchOf(context);
    void onTap() {
      if (inspector != null) {
        inspector.onInspect(DesktopInspectorTarget(entity: entity));
        return;
      }
      unawaited(openIllust(context, entity.id, initialEntity: entity));
    }

    Widget buildRow({required bool selected}) => EntityRow(
      key: ValueKey('series-episode-${entity.id}'),
      padding: episodeRowPadding,
      selected: selected,
      leading: ClipRSuperellipse(
        borderRadius: FuncShape.cover,
        child: SizedBox.fromSize(
          size: episodeCoverSize,
          child: Stack(
            fit: StackFit.expand,
            children: [
              PixivImage.feed(
                entity.imageUrls.medium,
                layoutWidth: episodeCoverSize.width,
              ),
              if (entity.pageCount > 1)
                PositionedDirectional(
                  start: _badgeInset,
                  bottom: _badgeInset,
                  child: EntityBadge(
                    icon: AppIcons.multiPage,
                    label: AppFormat.count(context, entity.pageCount),
                  ),
                ),
            ],
          ),
        ),
      ),
      overline: overline,
      title: entity.title,
      titleStyle: ParfaitTheme.of(context).typography.titleMedium,
      meta: created == null ? null : AppFormat.date(context, created),
      semanticLabel: [
        ?overline,
        entity.title,
        if (entity.pageCount > 1) l10n.illustPagesTotal(entity.pageCount),
      ].join(', '),
      onTap: onTap,
    );

    if (inspector == null) return buildRow(selected: false);
    return ValueListenableBuilder<int?>(
      valueListenable: inspector.selectedId,
      builder: (context, selectedId, _) =>
          buildRow(selected: selectedId == entity.id),
    );
  }
}

class _SeriesHeader extends ConsumerWidget {
  const _SeriesHeader({required this.detail});

  final IllustSeriesEntity detail;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final typography = ParfaitTheme.typographyOf(context);
    final cover = detail.coverUrl;
    final accountId = ref.watch(
      accountStoreProvider.select((async) => async.value?.usableCurrent?.id),
    );
    // 「继续第 n 话」honest variant: only what the session memory recorded —
    // this is a different state source than the markSeen cursor above (W4
    // gate: the two must not share one store).
    final recentOpenMap = ref.watch(seriesRecentOpenStoreProvider);
    final recent = accountId == null
        ? null
        : recentOpenMap[SeriesRecentOpenStore.keyFor(accountId, detail.id)];
    final l10n = context.l10n;
    void open(int illustId) => openIllust(
      context,
      illustId,
      initialEntity: ref.read(illustStoreProvider).get(illustId),
    );
    final first = detail.firstContentId;
    return SeriesHeaderFrame(
      watchlistKey: WatchlistKey(WatchlistType.manga, detail.id),
      latestContentId: detail.latestContentId,
      caption: detail.caption,
      captionStyle: typography.bodySmall,
      topContent: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (cover != null) ...[
            ClipRSuperellipse(
              borderRadius: FuncShape.cover,
              child: PixivImage(
                url: cover,
                width: 88,
                height: 88,
                memCacheWidth: PixivImage.decodeWidthOf(context, 88),
              ),
            ),
            const SizedBox(width: ParfaitSpacing.md),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  detail.title,
                  style: typography.titleLarge,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                AuthorRow(userId: detail.userId, name: detail.userName),
                if (detail.workCount != null)
                  Text(
                    l10n.seriesWorksCount(detail.workCount!),
                    style: typography.bodySmall,
                  ),
              ],
            ),
          ),
        ],
      ),
      actions: SeriesPrimaryActions(
        primaryButtonKey: const ValueKey('series-read'),
        continueId: recent?.illustId,
        continueOrder: recent?.contentOrder,
        firstId: first,
        onOpen: open,
        watchlistKey: WatchlistKey(WatchlistType.manga, detail.id),
        watchlistAdded: detail.watchlistAdded,
        secondary: recent != null && first != null
            ? startEdgeTextButton(
                onPressed: () => open(first),
                child: Text(l10n.seriesStartFromFirst),
              )
            : null,
      ),
    );
  }
}
