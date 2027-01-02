import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/format/app_format.dart';
import '../../app/layout/content_widths.dart';
import '../../app/layout/deferred_cache_scroll_view.dart';
import '../../app/motion/removal.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/pull_to_refresh.dart';
import '../../app/pixiv_image.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/app_menu_button.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/edge_icon_buttons.dart';
import '../../app/widgets/entity_row.dart';
import '../../app/widgets/page_header.dart';
import '../../app/widgets/errors/error_details.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/smooth_wheel_scroll.dart';
import '../../core/auth/account_store.dart';
import '../../core/log.dart';
import '../../core/network/api_error.dart';
import '../../core/novel/reader_settings.dart';
import '../../core/paging/paged_feed_controller.dart';
import '../../core/series/series_recent_open_store.dart';
import '../../core/watchlist/watchlist_actions.dart';
import '../../core/watchlist/watchlist_feed_controller.dart';
import '../../core/watchlist/watchlist_models.dart';
import '../../core/watchlist/watchlist_store.dart';
import '../../l10n/context.dart';
import '../../app/widgets/feed/load_more_listener.dart';
import '../../app/icons/app_icons.dart';
import '../../app/icons/ui_icons.dart';

/// 追更列表: manga and novel series segments (`/v1/watchlist/*`).
/// A tile shows a "new content" badge while its `latest_content_id` is
/// ahead of the locally stored read cursor.
class WatchlistPage extends StatelessWidget {
  const WatchlistPage({super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultParfaitTabController(
      length: 2,
      child: ParfaitScaffold(
        appBar: AppTopBar(
          contentWidth: ContentWidths.management,
          title: Text(context.l10n.watchlistTitle),
          tabsBesideTitle: PageHeader.isWide(context),
          // The feeds sit one Scrollable deep inside the ParfaitTabBarView's
          // PageView, so their notifications arrive at depth 1.
          notificationPredicate: (notification) => notification.depth == 1,
          bottom: ParfaitTabBar(
            labels: [context.l10n.watchlistManga, context.l10n.watchlistNovel],
          ),
        ),
        body: const ParfaitTabBarView(
          children: [
            _WatchlistFeedBody(type: WatchlistType.manga),
            _WatchlistFeedBody(type: WatchlistType.novel),
          ],
        ),
      ),
    );
  }
}

class _WatchlistFeedBody extends ConsumerStatefulWidget {
  const _WatchlistFeedBody({required this.type});

  final WatchlistType type;

  @override
  ConsumerState<_WatchlistFeedBody> createState() => _WatchlistFeedBodyState();
}

class _WatchlistFeedBodyState extends ConsumerState<_WatchlistFeedBody> {
  final _removals = RemovalController();

  @override
  void dispose() {
    _removals.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final type = widget.type;
    final async = ref.watch(watchlistFeedProvider(type));
    // Management-list cap (parent §5.5): left-aligned inside embedded
    // workspaces to follow AppTopBar (PAGE-23), centered standalone.
    return ContentWidthCap(
      maxWidth: ContentWidths.management,
      alignStart: EmbeddedHeaderScope.isActiveOf(context),
      child: async.when(
        loading: () => const FeedLoading(),
        error: (error, _) => FeedError(
          title: context.l10n.watchlistLoadFailed,
          error: error,
          retryLabel: context.l10n.retry,
          onRetry: () =>
              ref.read(watchlistFeedProvider(type).notifier).refresh(),
        ),
        data: (feed) {
          if (feed.entries.isEmpty) {
            return FeedEmpty(
              icon: AppIcons.watchlist,
              title: context.l10n.watchlistEmpty,
            );
          }
          return PullToRefresh(
            onRefresh: () =>
                ref.read(watchlistFeedProvider(type).notifier).refresh(),
            child: LoadMoreListener(
              itemCount: feed.entries.length,
              onLoadMore: () =>
                  ref.read(watchlistFeedProvider(type).notifier).loadMore(),
              child: RemovalScope(
                controller: _removals,
                child: SmoothWheelScroll(
                  builder: (context, controller, physics) =>
                      DeferredCacheListView.builder(
                        controller: controller,
                        physics: physics,
                        padding: EdgeInsets.only(
                          bottom:
                              MediaQuery.paddingOf(context).bottom +
                              BottomInsetScope.of(context),
                        ),
                        itemCount: feed.entries.length + 1,
                        itemBuilder: (context, index) {
                          if (index == feed.entries.length) {
                            return _LoadMoreFooter(
                              feed: feed,
                              onRetry: () => ref
                                  .read(watchlistFeedProvider(type).notifier)
                                  .retryLoadMore(),
                            );
                          }
                          final entry = feed.entries[index];
                          return Removable(
                            id: entry.key,
                            style: RemovalStyle.row,
                            child: _WatchlistEntryTile(
                              entry: entry,
                              removals: _removals,
                            ),
                          );
                        },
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

class _LoadMoreFooter extends StatelessWidget {
  const _LoadMoreFooter({required this.feed, required this.onRetry});

  final WatchlistFeedState feed;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final loadMoreError = feed.loadMoreError;
    final tailState = PagedFeedState(
      initialPhase: FeedPhase.idle,
      loadMorePhase: feed.loadingMore
          ? FeedPhase.loading
          : loadMoreError != null
          ? FeedPhase.error
          : FeedPhase.idle,
      loadMoreError: loadMoreError == null
          ? null
          : loadMoreError is ApiError
          ? loadMoreError
          : ApiParseError(loadMoreError),
    );
    return FeedTail(
      feed: tailState,
      errorTitle: context.l10n.watchlistLoadMoreFailed,
      retryLabel: context.l10n.retry,
      onRetry: onRetry,
    );
  }
}

/// The newest `latest_content_id` the user has opened locally, per series.
final _watchlistSeenProvider = FutureProvider.autoDispose
    .family<int?, WatchlistKey>((ref, key) async {
      final accountId = await ref.watch(
        accountStoreProvider.selectAsync((state) => state.usableCurrent?.id),
      );
      if (accountId == null) return null;
      return ref.read(watchlistReadCursorProvider).read(accountId, key);
    });

class _WatchlistEntryTile extends ConsumerStatefulWidget {
  const _WatchlistEntryTile({required this.entry, required this.removals});

  final WatchlistSeriesEntry entry;
  final RemovalController removals;

  static const _coverSize = Size(84, 112);

  /// Inset of the work-count badge on the cover.
  static const double _badgeInset = 4;

  @override
  ConsumerState<_WatchlistEntryTile> createState() =>
      _WatchlistEntryTileState();
}

class _WatchlistEntryTileState extends ConsumerState<_WatchlistEntryTile> {
  bool _openingMenu = false;

  WatchlistSeriesEntry get entry => widget.entry;
  RemovalController get removals => widget.removals;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final accountId = ref.watch(
      accountStoreProvider.select((async) => async.value?.usableCurrent?.id),
    );
    final seenAsync = ref.watch(_watchlistSeenProvider(entry.key));
    final latest = entry.latestContentId;
    final hasNew =
        latest != null &&
        seenAsync.maybeWhen(
          data: (seen) => seen == null || latest > seen,
          orElse: () => false,
        );
    final published = DateTime.tryParse(
      entry.lastPublishedContentDatetime ?? '',
    );
    final count = entry.publishedContentCount;
    final recent = entry.type == WatchlistType.manga && accountId != null
        ? ref.watch(
            seriesRecentOpenStoreProvider.select(
              (store) =>
                  store[SeriesRecentOpenStore.keyFor(accountId, entry.id)],
            ),
          )
        : null;
    final lastNovelId = entry.type == WatchlistType.novel
        ? ref.watch(
            novelSeriesLastReadMapProvider.select(
              (async) => async.value?[entry.id],
            ),
          )
        : null;
    // A large portrait cover, as on a bookshelf: the series is recognised
    // by its cover first, its title second.
    return EntityRow(
      // The menu button's glyph ends on the margin (LAYOUT-15).
      padding: const EdgeInsetsDirectional.fromSTEB(
        ParfaitSpacing.lg,
        ParfaitSpacing.sm,
        ParfaitSpacing.lg - EdgeIconButtons.glyphInset,
        ParfaitSpacing.sm,
      ),
      leading: ClipRSuperellipse(
        borderRadius: ParfaitShape.cover,
        child: SizedBox.fromSize(
          size: _WatchlistEntryTile._coverSize,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (entry.coverUrl != null)
                PixivImage.feed(
                  entry.coverUrl!,
                  layoutWidth: _WatchlistEntryTile._coverSize.width,
                )
              else
                ColoredBox(
                  color: ParfaitTheme.of(context).colors.surfaces.inset,
                ),
              if (count != null)
                PositionedDirectional(
                  start: _WatchlistEntryTile._badgeInset,
                  bottom: _WatchlistEntryTile._badgeInset,
                  child: EntityBadge(
                    icon: AppIcons.series,
                    label: AppFormat.count(context, count),
                    semanticsLabel: l10n.seriesWorksCount(count),
                  ),
                ),
            ],
          ),
        ),
      ),
      title: entry.title,
      titleStyle: ParfaitTheme.of(context).typography.titleMedium,
      subtitle: entry.userName,
      meta: published == null ? null : AppFormat.date(context, published),
      badge: hasNew ? EntityBadge(label: l10n.watchlistNewContent) : null,
      semanticLabel: [
        entry.title,
        entry.userName,
        if (count != null) l10n.seriesWorksCount(count),
      ].join(', '),
      onTap: () => unawaited(_viewLatest(context)),
      trailing: AppMenuButton<void Function(BuildContext)>(
        onSelected: (anchorContext, action) => action(anchorContext),
        anchorBuilder: entry.type == WatchlistType.novel
            ? (buttonContext, open) => ParfaitButton.iconCircle(
                icon: UiIcons.more,
                tooltip: buttonContext.l10n.showMenuTooltip,
                onPressed: () => unawaited(_openNovelMenu(open)),
              )
            : null,
        entries: [
          AppMenuEntry(
            value: (ctx) => unawaited(
              entry.type == WatchlistType.novel
                  ? openNovelSeries(ctx, entry.id)
                  : openIllustSeries(ctx, entry.id),
            ),
            icon: AppIcons.series,
            label: l10n.watchlistOpenContents,
          ),
          if (recent != null)
            AppMenuEntry(
              value: (ctx) => unawaited(openIllust(ctx, recent.illustId)),
              icon: AppIcons.history,
              label: recent.contentOrder != null
                  ? l10n.seriesContinueEpisode(recent.contentOrder!)
                  : l10n.seriesContinue,
            ),
          if (lastNovelId != null)
            AppMenuEntry(
              value: (ctx) => unawaited(openNovel(ctx, lastNovelId)),
              icon: AppIcons.history,
              label: l10n.seriesContinue,
            ),
          AppMenuEntry(
            value: _removeEntry,
            icon: UiIcons.removeCircle,
            label: l10n.watchlistRemove,
            destructive: true,
          ),
        ],
      ),
    );
  }

  /// Primary action — "view updates": open the newest tracked content and
  /// advance the read cursor. The cursor is an update marker only — it
  /// never backs a "continue reading" affordance.
  Future<void> _viewLatest(BuildContext context) async {
    final latest = entry.latestContentId;
    final accountId = ref.read(accountStoreProvider).value?.usableCurrent?.id;
    if (accountId != null && latest != null) {
      unawaited(
        ref
            .read(watchlistReadCursorProvider)
            .markSeen(accountId, entry.key, latest)
            .catchError((Object error, _) {
              log('series seen cursor not remembered: $error');
            }),
      );
    }
    ref.invalidate(_watchlistSeenProvider(entry.key));
    if (entry.type == WatchlistType.novel) {
      if (latest != null) {
        await openNovel(context, latest);
      } else {
        await openNovelSeries(context, entry.id);
      }
    } else if (latest != null) {
      await openIllust(context, latest);
    } else {
      await openIllustSeries(context, entry.id);
    }
  }

  Future<void> _openNovelMenu(VoidCallback open) async {
    if (_openingMenu) return;
    _openingMenu = true;
    var deferredOpen = false;
    try {
      final seriesId = entry.id;
      final accountId = ref.read(accountStoreProvider).value?.usableCurrent?.id;
      if (accountId == null) {
        open();
        return;
      }
      final prev = ref.read(novelSeriesLastReadMapProvider).value?[seriesId];
      int? fresh;
      try {
        final freshMap = await ref.refresh(
          novelSeriesLastReadMapProvider.future,
        );
        fresh = freshMap[seriesId];
      } on Object catch (error) {
        if (!mounted || widget.entry.id != seriesId) return;
        log('novel series last read not read: $error');
        fresh = prev;
      }
      if (!mounted ||
          widget.entry.id != seriesId ||
          ref.read(accountStoreProvider).value?.usableCurrent?.id !=
              accountId) {
        return;
      }
      if (fresh != prev) {
        deferredOpen = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _openingMenu = false;
          if (!mounted ||
              widget.entry.id != seriesId ||
              ref.read(accountStoreProvider).value?.usableCurrent?.id !=
                  accountId) {
            return;
          }
          open();
        });
        return;
      }
      open();
    } finally {
      if (!deferredOpen) _openingMenu = false;
    }
  }

  void _removeEntry(BuildContext context) {
    final reportFailure = deferErrorSnackBar(
      context,
      action: context.l10n.watchlistRemove,
    );
    // The container outlives the tile — read once before the exit animation
    // and network call run.
    final container = ProviderScope.containerOf(context, listen: false);
    unawaited(() async {
      await removals.playExit([entry.key]);
      await container.read(watchlistActionsProvider).toggle(entry.key);
      final storeEntry = container.read(watchlistStoreProvider)[entry.key];
      if (storeEntry?.error case final error?) {
        removals.restore([entry.key]);
        reportFailure(error);
        return;
      }
      if (storeEntry?.shown == true) {
        removals.restore([entry.key]);
        return;
      }
      container
          .read(watchlistFeedProvider(entry.type).notifier)
          .removeEntry(entry.key);
    }());
  }
}
