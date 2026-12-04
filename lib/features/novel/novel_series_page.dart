import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/layout/card_columns.dart';
import '../../app/layout/content_widths.dart';
import '../../app/layout/deferred_cache_scroll_view.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/pull_to_refresh.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/author_row.dart';
import '../../app/widgets/edge_icon_buttons.dart';
import '../../app/widgets/entity_row.dart';
import '../../app/widgets/expandable_text.dart';
import '../../app/widgets/feed/feed_grid.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/feed/load_more_listener.dart';
import '../../app/widgets/novel_entry.dart';
import '../../app/widgets/skeleton/list_skeletons.dart';
import '../../app/widgets/smooth_wheel_scroll.dart';
import '../../app/widgets/watchlist_toggle.dart';
import '../../core/auth/account_store.dart';
import '../../core/entity/stored_entities.dart';
import '../../core/log.dart';
import '../../core/network/api_error.dart';
import '../../core/novel/novel_entity.dart';
import '../../core/novel/novel_feed_controller.dart';
import '../../core/novel/novel_repository.dart';
import '../../core/novel/novel_store.dart';
import '../../core/novel/reader_settings.dart';
import '../../core/watchlist/watchlist_models.dart';
import '../../core/watchlist/watchlist_store.dart';
import '../../app/window/desktop_command_bar_scope.dart';
import '../../l10n/context.dart';
import '../../app/icons/app_icons.dart';
import '../../app/icons/ui_icons.dart';
import '../../app/widgets/app_menu_button.dart';
import '../../app/widgets/novel_download_actions.dart';

/// One novel series (`/v2/novel/series`): a header with the series' facts
/// and reading actions, then its novels in series order, each under its
/// 「第 n 话」. A restricted novel keeps its place and says why it cannot
/// open.
class NovelSeriesFeedPage extends ConsumerStatefulWidget {
  const NovelSeriesFeedPage({super.key, required this.seriesId});

  final int seriesId;

  @override
  ConsumerState<NovelSeriesFeedPage> createState() =>
      _NovelSeriesFeedPageState();
}

class _NovelSeriesFeedPageState extends ConsumerState<NovelSeriesFeedPage> {
  final _titleReveal = ValueNotifier<double>(0);

  @override
  void dispose() {
    _titleReveal.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth == 0 && notification.metrics.axis == Axis.vertical) {
      final next = ((notification.metrics.pixels - 36.0) / 52.0).clamp(
        0.0,
        1.0,
      );
      if ((next - _titleReveal.value).abs() > 0.005) {
        _titleReveal.value = next;
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final seriesId = widget.seriesId;
    final l10n = context.l10n;
    final async = ref.watch(novelSeriesFeedProvider(seriesId));
    final controller = ref.read(novelSeriesFeedProvider(seriesId).notifier);
    final info = ref.watch(novelSeriesInfoProvider(seriesId));
    final header = info.header;
    final desktopOwned = DesktopCommandBarScope.isActiveOf(context);
    final feedValue = async.asData?.value;
    final rawTitle = (header?.title ?? '').trim();
    final hasHeaderTitle =
        rawTitle.isNotEmpty &&
        feedValue != null &&
        !feedValue.showInitialError &&
        !feedValue.showInitialSpinner;
    final categoryTitle = Text(
      l10n.novelSeries,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final titleText = Text(
      rawTitle.isEmpty ? l10n.novelSeries : rawTitle,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    Widget skeleton() =>
        NovelListSkeleton(label: l10n.contentLoading, overline: true);
    return ParfaitScaffold(
      appBar: AppTopBar(
        title: !hasHeaderTitle
            ? titleText
            : ValueListenableBuilder<double>(
                valueListenable: _titleReveal,
                builder: (context, reveal, child) {
                  if (desktopOwned) {
                    if (reveal <= 0.45) {
                      return Opacity(
                        opacity: (1.0 - reveal / 0.45).clamp(0.0, 1.0),
                        child: categoryTitle,
                      );
                    }
                    return Opacity(
                      opacity: ((reveal - 0.45) / 0.55).clamp(0.0, 1.0),
                      child: child,
                    );
                  }
                  return Opacity(
                    opacity: reveal,
                    child: ExcludeSemantics(
                      excluding: reveal < 0.5,
                      child: child,
                    ),
                  );
                },
                child: titleText,
              ),
      ),
      body: async.when(
        loading: skeleton,
        error: (error, _) => FeedError(
          title: l10n.seriesLoadFailed,
          error: error,
          retryLabel: l10n.retry,
          onRetry: controller.retryInitial,
        ),
        data: (feed) {
          if (feed.showInitialError) {
            return FeedError(
              title: l10n.seriesLoadFailed,
              error: feed.initialError ?? const ApiParseError('unknown error'),
              retryLabel: l10n.retry,
              onRetry: controller.retryInitial,
            );
          }
          if (feed.showInitialSpinner) return skeleton();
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
          return PullToRefresh(
            onRefresh: controller.refresh,
            child: LoadMoreListener(
              itemCount: feed.ids.length,
              onLoadMore: controller.loadMore,
              child: NotificationListener<ScrollNotification>(
                onNotification: _onScroll,
                child: SmoothWheelScroll(
                  basePhysics: const AlwaysScrollableScrollPhysics(),
                  builder: (context, scroll, physics) =>
                      DeferredCacheScrollView(
                        key: PageStorageKey('novel-series-$seriesId'),
                        physics: physics,
                        scrollCacheExtent: kFeedCacheExtent,
                        restorationId: 'novel-series-$seriesId',
                        controller: scroll,
                        slivers: [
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
                              itemBuilder: (context, index) =>
                                  switch (rows[index]) {
                                    final NovelEntity novel => _NovelRow(
                                      novel: novel,
                                      order:
                                          info.entries[novel.id]?.contentOrder,
                                    ),
                                    final row => _RestrictedRow(
                                      entry: row as NovelSeriesEntry,
                                    ),
                                  },
                            ),
                          SliverToBoxAdapter(
                            child: FeedTail(
                              feed: feed,
                              onRetry: controller.retryLoadMore,
                              errorTitle: l10n.seriesLoadMoreFailed,
                              retryLabel: l10n.retry,
                            ),
                          ),
                        ],
                      ),
                ),
              ),
            ),
          );
        },
      ),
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
        horizontal: FuncSpacing.lg,
        vertical: FuncSpacing.md,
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

class _SeriesHeader extends ConsumerStatefulWidget {
  const _SeriesHeader({required this.series, required this.info});

  final NovelSeriesPage series;
  final NovelSeriesInfo info;

  @override
  ConsumerState<_SeriesHeader> createState() => _SeriesHeaderState();
}

class _SeriesHeaderState extends ConsumerState<_SeriesHeader> {
  /// The watchlist cursor is written once per page, not on every rebuild.
  bool _seenMarked = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final parfait = ParfaitTheme.of(context);
    final tokens = FuncSemanticTokens.of(context);
    final series = widget.series;
    final detail = series.detail!;
    final user = detail.user;
    final accountId = ref.watch(
      accountStoreProvider.select((async) => async.value?.usableCurrent?.id),
    );
    // Opening the series marks the watchlist "new content" cursor at its
    // newest novel, as the manga series page does.
    final latest = detail.latestNovelId;
    if (latest != null && accountId != null && !_seenMarked) {
      _seenMarked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(
          ref
              .read(watchlistReadCursorProvider)
              .markSeen(
                accountId,
                WatchlistKey(WatchlistType.novel, series.seriesId),
                latest,
              )
              .catchError((Object error, _) {
                log('series seen cursor not remembered: $error');
              }),
        );
      });
    }
    final count = detail.contentCount;
    final facts = [
      if (count != null) l10n.seriesWorksCount(count),
      if (detail.isConcluded) l10n.novelSeriesConcluded,
      if (detail.isOriginal) l10n.novelSeriesOriginal,
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: AlignmentDirectional.topStart,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: ContentWidths.article),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                FuncSpacing.lg,
                FuncSpacing.sm,
                FuncSpacing.lg,
                FuncSpacing.md,
              ),
              child: Column(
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
                  if (facts.isNotEmpty)
                    Text(
                      facts,
                      style: parfait.typography.bodySmall.copyWith(
                        color: parfait.colors.textSecondary,
                      ),
                    ),
                  const SizedBox(height: FuncSpacing.md),
                  _SeriesActions(series: series, info: widget.info),
                  if (detail.caption.isNotEmpty) ...[
                    const SizedBox(height: FuncSpacing.sm),
                    ExpandableText(
                      TextSpan(text: detail.caption),
                      maxLines: 3,
                      style: parfait.typography.bodySmall.copyWith(
                        color: parfait.colors.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: FuncSpacing.lg),
          child: ParfaitDivider(color: tokens.divider),
        ),
      ],
    );
  }
}

/// The manga series' action hierarchy: reading is the filled primary,
/// following the outlined secondary beside it. The primary continues at
/// the novel this account last opened in the series, or starts at the
/// first; the other ways in are text buttons below. Opening a novel lands
/// at its saved place.
class _SeriesActions extends ConsumerWidget {
  const _SeriesActions({required this.series, required this.info});

  final NovelSeriesPage series;
  final NovelSeriesInfo info;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final detail = series.detail!;
    void open(int novelId) => unawaited(openNovel(context, novelId));
    final last = ref.watch(novelSeriesLastReadProvider(series.seriesId)).value;
    final first = detail.firstNovelId;
    final latest = detail.latestNovelId;
    // The number is known once the novel's entry has loaded.
    final lastOrder = info.entries[last]?.contentOrder;
    final latestOrder = info.entries[latest]?.contentOrder;
    final Widget? primary = last != null
        ? ParfaitButton.primary(
            key: const ValueKey('novel-series-read'),
            onPressed: () => open(last),
            icon: UiIcons.play,
            child: Text(
              lastOrder == null
                  ? l10n.seriesContinue
                  : l10n.seriesContinueEpisode(lastOrder),
            ),
          )
        : first != null
        ? ParfaitButton.primary(
            key: const ValueKey('novel-series-read'),
            onPressed: () => open(first),
            icon: UiIcons.play,
            child: Text(l10n.seriesStartReading),
          )
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Side by side while both fit whole; a narrow screen or large text
        // stacks them, primary first, rather than cutting a label.
        OverflowBar(
          spacing: FuncSpacing.sm,
          overflowSpacing: FuncSpacing.sm,
          children: [
            ?primary,
            WatchlistToggle(
              seriesKey: WatchlistKey(WatchlistType.novel, series.seriesId),
              detailAdded: series.watchlistAdded,
            ),
          ],
        ),
        OverflowBar(
          spacing: FuncSpacing.sm,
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
      ],
    );
  }
}
