import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/account_store.dart';
import '../errors/no_retry.dart';
import '../paging/feed_page_helpers.dart';
import 'watchlist_models.dart';
import 'watchlist_repository.dart';
import 'watchlist_store.dart';

@immutable
class WatchlistFeedState extends PagedListState<WatchlistSeriesEntry> {
  const WatchlistFeedState({
    required List<WatchlistSeriesEntry> entries,
    super.nextUrl,
    super.loadingMore,
    super.loadMoreError,
  }) : super(items: entries);

  List<WatchlistSeriesEntry> get entries => items;

  WatchlistFeedState copyWith({
    List<WatchlistSeriesEntry>? entries,
    String? nextUrl,
    bool? loadingMore,
    Object? loadMoreError,
    bool clearNextUrl = false,
    bool clearLoadMoreError = false,
  }) {
    return WatchlistFeedState(
      entries: entries ?? this.entries,
      nextUrl: clearNextUrl ? null : (nextUrl ?? this.nextUrl),
      loadingMore: loadingMore ?? this.loadingMore,
      loadMoreError: clearLoadMoreError
          ? null
          : (loadMoreError ?? this.loadMoreError),
    );
  }
}

/// Paged watchlist rows — entries carry their own display payload, so this
/// uses [AccountPagedListNotifier] rather than [PagedFeedController].
class _WatchlistFeedController
    extends AccountPagedListNotifier<WatchlistFeedState, WatchlistSeriesEntry> {
  _WatchlistFeedController(this.type);

  final WatchlistType type;

  @override
  bool get blockLoadMoreOnError => true;

  @override
  WatchlistFeedState buildState(
    List<WatchlistSeriesEntry> items, {
    String? nextUrl,
    bool loadingMore = false,
    Object? loadMoreError,
  }) => WatchlistFeedState(
    entries: items,
    nextUrl: nextUrl,
    loadingMore: loadingMore,
    loadMoreError: loadMoreError,
  );

  /// Drops one removed series from the loaded list in place without reloading
  /// from page 1 or jumping the scroll position back to the top.
  void removeEntry(WatchlistKey key) {
    final current = state.value;
    if (current == null) return;
    state = AsyncData(
      current.copyWith(
        entries: [
          for (final entry in current.entries)
            if (entry.key != key) entry,
        ],
      ),
    );
  }

  /// One page for the build or method that took [claim]; the store is
  /// seeded only while [claim] holds.
  @override
  Future<({List<WatchlistSeriesEntry> items, String? nextUrl})> fetchPage(
    int userId,
    String? cursor,
    AccountClaim claim,
  ) async {
    final page = await ref
        .read(watchlistRepositoryProvider)
        .fetchWatchlist(type, cursor: cursor);
    if (claim.holds) {
      // The feed is itself remote truth: every listed series is followed.
      // Seeding the store lets `watchlistActionsProvider.toggle` resolve the
      // delete direction — otherwise an unobserved row would re-add.
      final store = claim.ref.read(watchlistStoreProvider.notifier);
      for (final entry in page.entries) {
        store.observeRemote(entry.key, added: true);
      }
    }
    return (items: page.entries, nextUrl: page.nextUrl);
  }
}

final watchlistFeedProvider =
    AsyncNotifierProvider.family<
      _WatchlistFeedController,
      WatchlistFeedState,
      WatchlistType
    >(_WatchlistFeedController.new, retry: noRetry);
