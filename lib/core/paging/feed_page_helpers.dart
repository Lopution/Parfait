/// Shared `FeedPage` assembly, cursor allowlist, and account-scoped paged list
/// helpers for feed controllers.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/account_store.dart';
import '../entity/illust_entity.dart';
import '../entity/illust_store.dart';
import '../network/next_page_parser.dart';
import '../novel/novel_entity.dart';
import '../novel/novel_store.dart';
import '../user/user_entity.dart';
import '../user/user_store.dart';
import 'feed_request_context.dart';

/// Fetches an illustration page, snapshots the store revision before the
/// network call, and builds a [FeedPage] whose commit merges into
/// [illustStoreProvider].
Future<FeedPage> fetchIllustFeedPage(
  Ref ref,
  Future<({List<IllustEntity> illusts, String? nextUrl})> Function() fetch,
) async {
  final store = ref.read(illustStoreProvider);
  final revision = store.revisionNow();
  final (:illusts, :nextUrl) = await fetch();
  return FeedPage(
    ids: [for (final item in illusts) item.id],
    nextCursor: nextUrl,
    incomingIllusts: {for (final item in illusts) item.id: item},
    commit: (_) => store.mergeAll(illusts, snapshotRevision: revision),
  );
}

/// Fetches a novel page and builds a [FeedPage] whose commit merges into
/// [novelStoreProvider].
Future<FeedPage> fetchNovelFeedPage(
  Ref ref,
  Future<({List<NovelEntity> novels, String? nextUrl})> Function() fetch,
) async {
  final store = ref.read(novelStoreProvider.notifier);
  final (:novels, :nextUrl) = await fetch();
  return FeedPage(
    ids: [for (final item in novels) item.id],
    nextCursor: nextUrl,
    incomingNovels: {for (final item in novels) item.id: item},
    commit: (_) => store.mergeAll(novels),
  );
}

/// Fetches a user-preview page (users + preview works) and builds a [FeedPage]
/// whose commit merges into [userStoreProvider], [illustStoreProvider], and
/// [userPreviewIdsProvider].
Future<FeedPage> fetchUserPreviewFeedPage(
  Ref ref,
  Future<
    ({
      List<UserEntity> users,
      String? nextUrl,
      Map<int, List<IllustEntity>> previewIllusts,
    })
  >
  Function()
  fetch,
) async {
  final store = ref.read(userStoreProvider.notifier);
  final illustStore = ref.read(illustStoreProvider);
  final previewIds = ref.read(userPreviewIdsProvider.notifier);
  final revision = illustStore.revisionNow();
  final (:users, :nextUrl, :previewIllusts) = await fetch();
  return FeedPage(
    ids: [for (final item in users) item.id],
    nextCursor: nextUrl,
    commit: (_) {
      store.mergeAll(users, followSnapshotRevision: revision.follow);
      illustStore.mergeAll(
        previewIllusts.values.expand((illusts) => illusts),
        snapshotRevision: revision,
      );
      previewIds.record({
        for (final MapEntry(:key, :value) in previewIllusts.entries)
          key: [for (final illust in value) illust.id],
      });
    },
  );
}

/// Accepts [rawCursor] when non-empty and [isValid] returns true.
String? acceptCursor(String? rawCursor, bool Function(String cursor) isValid) =>
    rawCursor != null && rawCursor.isNotEmpty && isValid(rawCursor)
    ? rawCursor
    : null;

/// Accepts [rawCursor] when non-empty and [NextPageParser.parse] succeeds.
String? acceptParsedCursor(String? rawCursor) {
  if (rawCursor == null || rawCursor.isEmpty) return null;
  try {
    return NextPageParser.parse(rawCursor) != null ? rawCursor : null;
  } on NextPageParseError {
    return null;
  }
}

/// Shared state shape for account-scoped payload lists that do not back onto a
/// shared entity store (e.g. watchlist rows and bookmark tags).
@immutable
abstract class PagedListState<T> {
  const PagedListState({
    required this.items,
    this.nextUrl,
    this.loadingMore = false,
    this.loadMoreError,
  });

  final List<T> items;
  final String? nextUrl;
  final bool loadingMore;
  final Object? loadMoreError;

  bool get hasMore => nextUrl != null;
}

/// Account-scoped `AsyncNotifier` base for payload-carrying paged lists.
///
/// Subclasses keep their own public state type and `retry: noRetry` provider
/// declaration (`STORE-01`).
abstract class AccountPagedListNotifier<S extends PagedListState<T>, T>
    extends AsyncNotifier<S> {
  /// When true, automatic [loadMore] stops after an error until [retryLoadMore]
  /// is explicitly invoked.
  bool get blockLoadMoreOnError => false;

  /// Constructs [S] with the given payload and pagination fields.
  S buildState(
    List<T> items, {
    String? nextUrl,
    bool loadingMore = false,
    Object? loadMoreError,
  });

  /// Fetches one page for [userId] under [claim]. Side effects (e.g. seeding a
  /// store) must check [claim.holds] before writing.
  Future<({List<T> items, String? nextUrl})> fetchPage(
    int userId,
    String? cursor,
    AccountClaim claim,
  );

  @override
  Future<S> build() async {
    // Capture this build's ref before any await; afterwards `ref` belongs to
    // the next build if the account switched mid-flight.
    final owner = ref;
    final account = await ref.watch(
      accountStoreProvider.selectAsync(
        (state) => switch (state.usableCurrent) {
          final current? => (id: current.id, userId: current.userId),
          null => null,
        },
      ),
    );
    if (account == null || !owner.mounted) return buildState(const []);
    final page = await fetchPage(account.userId, null, AccountClaim(owner));
    return buildState(page.items, nextUrl: page.nextUrl);
  }

  Future<void> loadMore() async {
    final current = state.value;
    if (current == null ||
        current.nextUrl == null ||
        current.loadingMore ||
        (blockLoadMoreOnError && current.loadMoreError != null)) {
      return;
    }
    await _loadMore(current);
  }

  Future<void> retryLoadMore() async {
    final current = state.value;
    if (current == null || current.nextUrl == null || current.loadingMore) {
      return;
    }
    await _loadMore(current);
  }

  Future<void> _loadMore(S current) async {
    final nextUrl = current.nextUrl;
    final userId = ref.read(accountStoreProvider).value?.usableCurrent?.userId;
    if (nextUrl == null || userId == null) return;
    final claim = AccountClaim(ref);
    state = AsyncData(
      buildState(current.items, nextUrl: nextUrl, loadingMore: true),
    );
    try {
      final page = await fetchPage(userId, nextUrl, claim);
      // [current] belongs to the previous account after a switch.
      if (!claim.holds) return;
      state = AsyncData(
        buildState([...current.items, ...page.items], nextUrl: page.nextUrl),
      );
    } on Object catch (error) {
      if (!claim.holds) return;
      state = AsyncData(
        buildState(current.items, nextUrl: nextUrl, loadMoreError: error),
      );
    }
  }

  Future<void> refresh() async {
    final userId = ref.read(accountStoreProvider).value?.usableCurrent?.userId;
    if (userId == null) return;
    final claim = AccountClaim(ref);
    state = const AsyncLoading();
    final next = await AsyncValue.guard(() async {
      final page = await fetchPage(userId, null, claim);
      return buildState(page.items, nextUrl: page.nextUrl);
    });
    if (claim.holds) state = next;
  }
}
