import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../../core/network/api_error.dart';
import '../../../core/paging/paged_feed_controller.dart';
import '../../layout/deferred_cache_scroll_view.dart';
import '../../motion/motion_tokens.dart' show TickerModeWatch;
import '../../motion/state_fade.dart';
import '../../motion/still_work.dart';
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
/// a 150ms loading grace period (so fast loads never flash a loader),
/// optional [StateFade] on data transitions only (never double-wrapping
/// [FeedError] or [FeedEmpty], which own `StateFade.onMount`), and optional
/// [FeedRefreshErrorListener].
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
    this.fadeFromLoading = true,
    this.loadingGrace = loadingGraceDelay,
  });

  /// Grace period before mounting [loadingBuilder] so cached/fast loads paint
  /// the real layout directly without a loader flash. Independent of reduced
  /// motion and scoped to [PagedFeedView] (never inside [FeedLoading]).
  static const loadingGraceDelay = Duration(milliseconds: 150);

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
  final Duration loadingGrace;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = useBodySnapshot
        ? ref.watch(provider.select(FeedBodySnapshot.new)).async
        : ref.watch(provider);
    var isLoading = false;
    var hasOwnFade = false;
    final rawBody = async.when(
      loading: () {
        isLoading = true;
        return const SizedBox.shrink();
      },
      error: (error, _) {
        hasOwnFade = true;
        return FeedError(
          title: errorTitle,
          error: error,
          retryLabel: retryLabel,
          onRetry: onAsyncErrorRetry ?? () => controller().retryInitial(),
        );
      },
      data: (feed) {
        if (feed.showInitialError) {
          hasOwnFade = true;
          return FeedError(
            title: errorTitle,
            error: feed.initialError ?? const ApiParseError('unknown error'),
            retryLabel: retryLabel,
            onRetry: () => controller().retryInitial(),
          );
        }
        if (feed.showInitialSpinner) {
          isLoading = true;
          return const SizedBox.shrink();
        }
        if (checkAllHidden &&
            feed.isAllHidden &&
            (!requireLocalFilterForAllHidden ||
                controller().localFilterEnabled)) {
          hasOwnFade = true;
          return FeedAllHidden(
            feed: feed,
            onLoadMore: () => controller().retryLoadMore(),
          );
        }
        if (emptyBuilder != null && feed.isEmptyAndReady) {
          hasOwnFade = true;
          return emptyBuilder!(context, feed);
        }
        return dataBuilder(context, ref, feed);
      },
    );
    final body = isLoading
        ? (loadingGrace <= Duration.zero
              ? loadingBuilder(context)
              : DelayedLoadingGate(
                  delay: loadingGrace,
                  builder: loadingBuilder,
                ))
        : rawBody;
    final content = fadeFromLoading && !hasOwnFade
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

/// Defers building the loading placeholder until [delay] has elapsed so fast
/// loads never flash a spinner or skeleton. Cancels its timer when disposed or
/// when its host leaves the loading state.
class DelayedLoadingGate extends StatefulWidget {
  const DelayedLoadingGate({
    super.key,
    this.delay = PagedFeedView.loadingGraceDelay,
    required this.builder,
  });

  final Duration delay;
  final WidgetBuilder builder;

  @override
  State<DelayedLoadingGate> createState() => _DelayedLoadingGateState();
}

class _DelayedLoadingGateState extends State<DelayedLoadingGate>
    with TickerModeWatch {
  Timer? _timer;
  VoidCallback? _stillHold;
  late var _visible = widget.delay <= Duration.zero;

  void _syncHold() {
    if (!_visible && tickersEnabled) {
      _stillHold ??= StillWork.hold();
    } else {
      _stillHold?.call();
      _stillHold = null;
    }
  }

  @override
  void initState() {
    super.initState();
    if (!_visible) {
      _timer = Timer(widget.delay, () {
        _timer = null;
        if (mounted) {
          setState(() => _visible = true);
          _syncHold();
        }
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncHold();
  }

  @override
  void didChangeTickerMode(bool enabled) => _syncHold();

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    _stillHold?.call();
    _stillHold = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _visible ? widget.builder(context) : const SizedBox.shrink();
}
