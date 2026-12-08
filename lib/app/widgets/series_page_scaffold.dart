import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../core/auth/account_store.dart';
import '../../core/log.dart';
import '../../core/paging/paged_feed_controller.dart';
import '../../core/watchlist/watchlist_models.dart';
import '../../core/watchlist/watchlist_store.dart';
import '../../l10n/context.dart';
import '../icons/ui_icons.dart';
import '../layout/content_widths.dart';
import '../theme/func_semantic_tokens.dart';
import '../ui/ui.dart';
import '../window/desktop_command_bar_scope.dart';
import 'app_top_bar.dart';
import 'expandable_text.dart';
import 'feed/desktop_inspectable_gallery.dart';
import 'feed/feed_states.dart';
import 'watchlist_toggle.dart';

/// Shared page scaffold for manga and novel series pages: scroll-revealing
/// [AppTopBar] title (cross-fading from [categoryTitle] on desktop command bar
/// and fading in on mobile), optional [DesktopInspectableGallery], and
/// [PagedFeedView] + [PagedFeedScrollHost].
class SeriesPageScaffold extends ConsumerStatefulWidget {
  const SeriesPageScaffold({
    super.key,
    required this.provider,
    required this.controller,
    required this.categoryTitle,
    required this.seriesTitle,
    required this.storageId,
    required this.loadingBuilder,
    required this.sliversBuilder,
    this.inspectableGallery = false,
  });

  final ProviderListenable<AsyncValue<PagedFeedState>> provider;
  final PagedFeedController Function() controller;
  final String categoryTitle;
  final String? seriesTitle;
  final String storageId;
  final WidgetBuilder loadingBuilder;
  final List<Widget> Function(
    BuildContext context,
    WidgetRef ref,
    PagedFeedState feed,
  )
  sliversBuilder;
  final bool inspectableGallery;

  @override
  ConsumerState<SeriesPageScaffold> createState() => _SeriesPageScaffoldState();
}

class _SeriesPageScaffoldState extends ConsumerState<SeriesPageScaffold> {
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
    final l10n = context.l10n;
    final async = ref.watch(widget.provider);
    final desktopOwned = DesktopCommandBarScope.isActiveOf(context);
    final feedValue = async.asData?.value;
    final rawTitle = (widget.seriesTitle ?? '').trim();
    final hasHeaderTitle =
        rawTitle.isNotEmpty &&
        feedValue != null &&
        !feedValue.showInitialError &&
        !feedValue.showInitialSpinner;
    final categoryText = Text(
      widget.categoryTitle,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final titleText = Text(
      rawTitle.isEmpty ? widget.categoryTitle : rawTitle,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );

    final feedBody = PagedFeedView(
      provider: widget.provider,
      controller: widget.controller,
      errorTitle: l10n.seriesLoadFailed,
      retryLabel: l10n.retry,
      useBodySnapshot: false,
      listenRefreshError: false,
      loadingBuilder: widget.loadingBuilder,
      dataBuilder: (context, ref, feed) =>
          NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: PagedFeedScrollHost(
              itemCount: feed.ids.length,
              scrollKey: PageStorageKey(widget.storageId),
              restorationId: widget.storageId,
              onRefresh: () => widget.controller().refresh(),
              onLoadMore: () => widget.controller().loadMore(),
              slivers: widget.sliversBuilder(context, ref, feed),
              tail: FeedTail(
                feed: feed,
                onRetry: () => widget.controller().retryLoadMore(),
                errorTitle: l10n.seriesLoadMoreFailed,
                retryLabel: l10n.retry,
              ),
            ),
          ),
    );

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
                        child: categoryText,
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
      body: widget.inspectableGallery
          ? DesktopInspectableGallery(child: feedBody)
          : feedBody,
    );
  }
}

/// Shared article-width header chrome for manga and novel series pages:
/// records the watchlist read cursor once per
/// `(accountId, watchlistKey, latestContentId)` and lays out [topContent],
/// [actions], optional [ExpandableText] [caption], and the bottom divider.
class SeriesHeaderFrame extends ConsumerStatefulWidget {
  const SeriesHeaderFrame({
    super.key,
    required this.watchlistKey,
    required this.latestContentId,
    required this.topContent,
    required this.actions,
    required this.caption,
    required this.captionStyle,
  });

  final WatchlistKey watchlistKey;
  final int? latestContentId;
  final Widget topContent;
  final Widget actions;
  final String caption;
  final TextStyle captionStyle;

  @override
  ConsumerState<SeriesHeaderFrame> createState() => _SeriesHeaderFrameState();
}

class _SeriesHeaderFrameState extends ConsumerState<SeriesHeaderFrame> {
  (String, WatchlistKey, int)? _lastMarked;

  @override
  Widget build(BuildContext context) {
    final accountId = ref.watch(
      accountStoreProvider.select((async) => async.value?.usableCurrent?.id),
    );
    final latest = widget.latestContentId;
    if (latest != null && accountId != null) {
      final watchlistKey = widget.watchlistKey;
      final mark = (accountId, watchlistKey, latest);
      if (_lastMarked != mark) {
        _lastMarked = mark;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          unawaited(
            ref
                .read(watchlistReadCursorProvider)
                .markSeen(accountId, watchlistKey, latest)
                .catchError((Object error, _) {
                  log('series seen cursor not remembered: $error');
                }),
          );
        });
      }
    }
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
                  widget.topContent,
                  const SizedBox(height: FuncSpacing.md),
                  widget.actions,
                  if (widget.caption.isNotEmpty) ...[
                    const SizedBox(height: FuncSpacing.sm),
                    ExpandableText(
                      TextSpan(text: widget.caption),
                      maxLines: 3,
                      style: widget.captionStyle,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: FuncSpacing.lg),
          child: ParfaitDivider(color: ParfaitTheme.colorsOf(context).divider),
        ),
      ],
    );
  }
}

/// Primary read/continue button beside [WatchlistToggle] in an [OverflowBar],
/// with an optional [secondary] row below.
class SeriesPrimaryActions extends StatelessWidget {
  const SeriesPrimaryActions({
    super.key,
    required this.primaryButtonKey,
    required this.continueId,
    required this.continueOrder,
    required this.firstId,
    required this.onOpen,
    required this.watchlistKey,
    required this.watchlistAdded,
    this.secondary,
  });

  final Key primaryButtonKey;
  final int? continueId;
  final int? continueOrder;
  final int? firstId;
  final ValueChanged<int> onOpen;
  final WatchlistKey watchlistKey;
  final bool? watchlistAdded;
  final Widget? secondary;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final primary = continueId != null
        ? ParfaitButton.primary(
            key: primaryButtonKey,
            onPressed: () => onOpen(continueId!),
            icon: UiIcons.play,
            child: Text(
              continueOrder == null
                  ? l10n.seriesContinue
                  : l10n.seriesContinueEpisode(continueOrder!),
            ),
          )
        : firstId != null
        ? ParfaitButton.primary(
            key: primaryButtonKey,
            onPressed: () => onOpen(firstId!),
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
              seriesKey: watchlistKey,
              detailAdded: watchlistAdded,
            ),
          ],
        ),
        ?secondary,
      ],
    );
  }
}
