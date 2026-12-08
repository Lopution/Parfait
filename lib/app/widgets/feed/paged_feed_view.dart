import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../../core/network/api_error.dart';
import '../../../core/paging/paged_feed_controller.dart';
import '../../layout/deferred_cache_scroll_view.dart';
import '../../motion/state_fade.dart';
import '../../pull_to_refresh.dart';
import '../func_bottom_nav.dart';
import '../smooth_wheel_scroll.dart';
import 'feed_grid.dart';
import 'feed_selection.dart';
import 'feed_states.dart';
import 'load_more_listener.dart';

/// Shared scroll shell for paged feeds and series pages: pull-to-refresh,
/// load-more detection, desktop smooth wheel scroll (omitted when [isNested]
/// inside a [NestedScrollView]), deferred cache viewport, optional
/// [SelectableFeedHost], and trailing [tail] / [FuncNavBarSpacer] slivers.
class PagedFeedScrollHost extends StatelessWidget {
  const PagedFeedScrollHost({
    super.key,
    required this.itemCount,
    required this.onRefresh,
    required this.onLoadMore,
    required this.slivers,
    this.scrollController,
    this.scrollKey,
    this.restorationId,
    this.isNested = false,
    this.deferredCache = true,
    this.selectable = false,
    this.basePhysics = const AlwaysScrollableScrollPhysics(),
    this.tail,
    this.bottomNavSpacer = false,
  });

  final int itemCount;
  final Future<void> Function() onRefresh;
  final VoidCallback onLoadMore;
  final List<Widget> slivers;
  final ScrollController? scrollController;
  final Key? scrollKey;
  final String? restorationId;
  final bool isNested;
  final bool deferredCache;
  final bool selectable;
  final ScrollPhysics? basePhysics;
  final Widget? tail;
  final bool bottomNavSpacer;

  @override
  Widget build(BuildContext context) {
    final allSlivers = <Widget>[
      if (isNested) PullToRefresh.nestedHeader,
      ...slivers,
      if (tail case final tailWidget?) SliverToBoxAdapter(child: tailWidget),
      if (bottomNavSpacer) const SliverToBoxAdapter(child: FuncNavBarSpacer()),
    ];

    Widget buildScroll(ScrollController? controller, ScrollPhysics? physics) {
      final scroll = deferredCache
          ? DeferredCacheScrollView(
              key: scrollKey,
              controller: controller,
              physics: physics,
              scrollCacheExtent: kFeedCacheExtent,
              restorationId: restorationId,
              slivers: allSlivers,
            )
          : CustomScrollView(
              key: scrollKey,
              controller: controller,
              physics: physics,
              restorationId: restorationId,
              slivers: allSlivers,
            );
      return PullToRefresh(
        isNested: isNested,
        scrollController: controller,
        onRefresh: onRefresh,
        child: LoadMoreListener(
          itemCount: itemCount,
          onLoadMore: onLoadMore,
          child: scroll,
        ),
      );
    }

    final host = isNested
        ? buildScroll(scrollController, basePhysics)
        : SmoothWheelScroll(
            controller: scrollController,
            basePhysics: basePhysics,
            builder: (context, controller, physics) =>
                buildScroll(controller, physics),
          );
    return selectable ? SelectableFeedHost(child: host) : host;
  }
}

/// Shared state-machine wrapper for [PagedFeedController]-backed feeds.
///
/// Handles `AsyncValue` loading/error, `showInitialError`,
/// `showInitialSpinner`, optional `isAllHidden` / `isEmptyAndReady` guards,
/// optional [StateFade] from loading, and optional [FeedRefreshErrorListener].
class PagedFeedView extends ConsumerWidget {
  const PagedFeedView({
    super.key,
    required this.provider,
    required this.controller,
    required this.errorTitle,
    required this.retryLabel,
    required this.loadingBuilder,
    required this.dataBuilder,
    this.emptyBuilder,
    this.checkAllHidden = false,
    this.requireLocalFilterForAllHidden = false,
    this.useBodySnapshot = true,
    this.listenRefreshError = true,
    this.refreshErrorAction,
    this.onAsyncErrorRetry,
    this.fadeFromLoading = false,
  });

  final ProviderListenable<AsyncValue<PagedFeedState>> provider;
  final PagedFeedController Function() controller;
  final String errorTitle;
  final String retryLabel;
  final WidgetBuilder loadingBuilder;
  final Widget Function(
    BuildContext context,
    WidgetRef ref,
    PagedFeedState feed,
  )
  dataBuilder;
  final Widget Function(BuildContext context, PagedFeedState feed)?
  emptyBuilder;
  final bool checkAllHidden;
  final bool requireLocalFilterForAllHidden;
  final bool useBodySnapshot;
  final bool listenRefreshError;
  final String? refreshErrorAction;
  final VoidCallback? onAsyncErrorRetry;
  final bool fadeFromLoading;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = useBodySnapshot
        ? ref.watch(provider.select(FeedBodySnapshot.new)).async
        : ref.watch(provider);
    var isLoading = false;
    final body = async.when(
      loading: () {
        isLoading = true;
        return loadingBuilder(context);
      },
      error: (error, _) => FeedError(
        title: errorTitle,
        error: error,
        retryLabel: retryLabel,
        onRetry: onAsyncErrorRetry ?? () => controller().retryInitial(),
      ),
      data: (feed) {
        if (feed.showInitialError) {
          return FeedError(
            title: errorTitle,
            error: feed.initialError ?? const ApiParseError('unknown error'),
            retryLabel: retryLabel,
            onRetry: () => controller().retryInitial(),
          );
        }
        if (feed.showInitialSpinner) {
          isLoading = true;
          return loadingBuilder(context);
        }
        if (checkAllHidden &&
            feed.isAllHidden &&
            (!requireLocalFilterForAllHidden ||
                controller().localFilterEnabled)) {
          return FeedAllHidden(
            feed: feed,
            onLoadMore: () => controller().retryLoadMore(),
          );
        }
        if (emptyBuilder != null && feed.isEmptyAndReady) {
          return emptyBuilder!(context, feed);
        }
        return dataBuilder(context, ref, feed);
      },
    );
    final content = fadeFromLoading
        ? StateFade(kind: isLoading, child: body)
        : body;
    if (!listenRefreshError) return content;
    return FeedRefreshErrorListener(
      provider: provider,
      controller: controller,
      action: refreshErrorAction,
      child: content,
    );
  }
}
