import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/icons/app_icons.dart';
import '../../app/layout/card_columns.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/app_menu_button.dart';
import '../../app/widgets/author_row.dart';
import '../../app/widgets/edge_icon_buttons.dart';
import '../../app/widgets/entity_row.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/novel_download_actions.dart';
import '../../app/widgets/novel_entry.dart';
import '../../app/widgets/series_page_scaffold.dart';
import '../../app/widgets/skeleton/list_skeletons.dart';
import '../../core/entity/stored_entities.dart';
import '../../core/novel/novel_entity.dart';
import '../../core/novel/novel_feed_controller.dart';
import '../../core/novel/novel_repository.dart';
import '../../core/novel/novel_store.dart';
import '../../core/novel/reader_settings.dart';
import '../../core/watchlist/watchlist_models.dart';
import '../../l10n/context.dart';

/// One novel series (`/v2/novel/series`): a header with the series' facts
/// and reading actions, then its novels in series order, each under its
/// 「第 n 话」. A restricted novel keeps its place and says why it cannot
/// open.
class NovelSeriesFeedPage extends ConsumerWidget {
  const NovelSeriesFeedPage({super.key, required this.seriesId});

  final int seriesId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final provider = novelSeriesFeedProvider(seriesId);
    final info = ref.watch(novelSeriesInfoProvider(seriesId));
    final header = info.header;
    return SeriesPageScaffold(
      provider: provider,
      controller: () => ref.read(provider.notifier),
      categoryTitle: l10n.novelSeries,
      seriesTitle: header?.title,
      storageId: 'novel-series-$seriesId',
      loadingBuilder: (_) =>
          NovelListSkeleton(label: l10n.contentLoading, overline: true),
      sliversBuilder: (context, ref, feed) {
        // A viewable entry reads the store, which the reader and the
        // bookmark button keep current; a restricted one is its entry,
        // whatever the store kept of it from before.
        final novels = {
          for (final novel
              in ref
                  .watch(
                    novelStoreProvider.select(
                      (store) => StoredEntities(store, feed.ids),
                    ),
                  )
                  .items)
            novel.id: novel,
        };
        final List<Object> rows = [
          for (final id in feed.ids)
            if (info.entries[id] case final entry? when !entry.viewable)
              entry
            else if (novels[id] case final novel?)
              novel
            else
              ?info.entries[id],
        ];
        return [
          if (header != null)
            SliverToBoxAdapter(
              child: _SeriesHeader(series: header, info: info),
            ),
          if (rows.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: FeedEmpty(
                icon: AppIcons.watchlist,
                title: l10n.seriesEmpty,
              ),
            )
          else
            SliverCardList(
              itemCount: rows.length,
              items: rows,
              // Where each row's 「第 n 话」 comes from.
              itemDeps: info.entries,
              itemBuilder: (context, index) => switch (rows[index]) {
                final NovelEntity novel => _NovelRow(
                  novel: novel,
                  order: info.entries[novel.id]?.contentOrder,
                ),
                final row => _RestrictedRow(entry: row as NovelSeriesEntry),
              },
            ),
        ];
      },
    );
  }
}

class _NovelRow extends StatelessWidget {
  const _NovelRow({required this.novel, required this.order});

  final NovelEntity novel;
  final int? order;

  @override
  Widget build(BuildContext context) {
    final order = this.order;
    return NovelEntry.regular(
      entity: novel,
      overline: order == null ? null : context.l10n.seriesEpisode(order),
      // The page is the series.
      showSeries: false,
    );
  }
}

/// A novel the account cannot read: its place and title, and pixiv's
/// reason in place of the length line. It does not open.
class _RestrictedRow extends StatelessWidget {
  const _RestrictedRow({required this.entry});

  final NovelSeriesEntry entry;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final order = entry.contentOrder;
    final overline = order == null ? null : l10n.seriesEpisode(order);
    final reason = entry.viewableMessage ?? l10n.novelRestricted;
    return EntityRow(
      key: ValueKey('novel-${entry.id}'),
      padding: const EdgeInsets.symmetric(
        horizontal: ParfaitSpacing.lg,
        vertical: ParfaitSpacing.md,
      ),
      // The novel row's cover, without a cover to show.
      leading: ClipRSuperellipse(
        borderRadius: FuncShape.cover,
        child: SizedBox(
          width: 68,
          height: 88,
          child: ColoredBox(
            color: ParfaitTheme.colorsOf(context).surfaces.inset,
            child: const Icon(AppIcons.lock),
          ),
        ),
      ),
      overline: overline,
      title: entry.title,
      meta: reason,
      semanticLabel: [?overline, entry.title, reason].join(', '),
    );
  }
}

class _SeriesHeader extends ConsumerWidget {
  const _SeriesHeader({required this.series, required this.info});

  final NovelSeriesPage series;
  final NovelSeriesInfo info;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final parfait = ParfaitTheme.of(context);
    final detail = series.detail!;
    final user = detail.user;
    final count = detail.contentCount;
    final facts = [
      if (count != null) l10n.seriesWorksCount(count),
      if (detail.isConcluded) l10n.novelSeriesConcluded,
      if (detail.isOriginal) l10n.novelSeriesOriginal,
    ].join(' · ');
    void open(int novelId) => unawaited(openNovel(context, novelId));
    final last = ref.watch(novelSeriesLastReadProvider(series.seriesId)).value;
    final first = detail.firstNovelId;
    final latest = detail.latestNovelId;
    final lastOrder = info.entries[last]?.contentOrder;
    final latestOrder = info.entries[latest]?.contentOrder;
    final bodySmallSecondary = parfait.typography.bodySmall.copyWith(
      color: parfait.colors.textSecondary,
    );
    return SeriesHeaderFrame(
      watchlistKey: WatchlistKey(WatchlistType.novel, series.seriesId),
      latestContentId: latest,
      caption: detail.caption,
      captionStyle: bodySmallSecondary,
      topContent: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (series.title case final title?)
            Text(
              title,
              style: parfait.typography.titleLarge.copyWith(
                color: parfait.colors.textPrimary,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          if (user != null)
            AuthorRow(
              userId: user.id,
              name: user.name,
              avatarUrl: user.profileImageUrl,
            ),
          if (facts.isNotEmpty) Text(facts, style: bodySmallSecondary),
        ],
      ),
      actions: SeriesPrimaryActions(
        primaryButtonKey: const ValueKey('novel-series-read'),
        continueId: last,
        continueOrder: lastOrder,
        firstId: first,
        onOpen: open,
        watchlistKey: WatchlistKey(WatchlistType.novel, series.seriesId),
        watchlistAdded: series.watchlistAdded,
        secondary: OverflowBar(
          spacing: ParfaitSpacing.sm,
          children: [
            if (last != null && first != null)
              startEdgeTextButton(
                onPressed: () => open(first),
                child: Text(l10n.seriesStartFromFirst),
              ),
            if (latest != null)
              startEdgeTextButton(
                key: const ValueKey('novel-series-latest'),
                onPressed: () => open(latest),
                child: Text(
                  latestOrder == null
                      ? l10n.novelSeriesReadLatest
                      : l10n.novelSeriesReadLatestEpisode(latestOrder),
                ),
              ),
            startEdgeTextButton(
              key: const ValueKey('novel-series-save-offline'),
              onPressed: () => unawaited(
                savePixivNovelSeriesOfflineAction(
                  context,
                  ref,
                  series.seriesId,
                ),
              ),
              icon: AppIcons.localNovel,
              child: Text(l10n.novelSeriesSaveOffline),
            ),
            AppMenuButton<bool>(
              entries: [
                AppMenuEntry(
                  value: true,
                  icon: AppIcons.download,
                  label: l10n.novelSeriesExportMerged,
                ),
                AppMenuEntry(
                  value: false,
                  icon: AppIcons.download,
                  label: l10n.novelSeriesExportSplit,
                ),
              ],
              onSelected: (_, merged) => unawaited(
                exportPixivNovelSeriesTxtAction(
                  context,
                  ref,
                  series.seriesId,
                  merged: merged,
                ),
              ),
              anchorBuilder: (anchorContext, toggle) => startEdgeTextButton(
                key: const ValueKey('novel-series-export-txt'),
                onPressed: toggle,
                icon: AppIcons.download,
                child: Text(l10n.novelSeriesExportTxt),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
