import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/account_store.dart';
import '../entity/illust_entity.dart';
import '../entity/illust_store.dart';
import '../illust/illust_snapshot_codec.dart';
import '../novel/novel_entity.dart';
import '../novel/novel_snapshot_codec.dart';
import '../novel/novel_store.dart';
import '../paging/feed_page_helpers.dart';
import '../paging/paged_feed_controller.dart';
import 'search_bookmark_synthesis.dart';
import 'search_models.dart';
import 'search_repository.dart';

/// One independent result state for one typed query and account.
class _SearchFeedController extends PagedFeedController {
  _SearchFeedController(this.query);

  final SearchQuery query;

  @override
  String get feedKey => 'search:${query.cacheKey}';

  @override
  FeedSnapshotCodec? get snapshotCodec => switch (query) {
    IllustSearchQuery() => const IllustSnapshotCodec(),
    NovelSearchQuery() => const NovelSnapshotCodec(),
    _ => null,
  };

  /// C9: search results are discovery content; user queries stay
  /// unfiltered.
  @override
  bool get localFilterEnabled => query is! UserSearchQuery;

  @override
  bool get novelIds => query is NovelSearchQuery;

  /// Client-side enforcement for filters the server does not honor:
  /// `bookmark_num_min/max` are Premium-only (free accounts are silently
  /// ignored) and "only AI" has no wire value at all. Both predicates re-run
  /// against the returned entities so the filter holds on every account tier —
  /// idempotent when the server did apply them.
  @override
  List<int> filterPageIds(
    List<int> ids, {
    Map<int, IllustEntity>? incomingIllusts,
    Map<int, NovelEntity>? incomingNovels,
  }) {
    final query = this.query;
    final isPremium =
        ref.read(accountStoreProvider).value?.current?.isPremium ?? false;
    switch (query) {
      case IllustSearchQuery(:final keyword, :final filters):
        final store = ref.read(illustStoreProvider);
        return _filterWorkIds(
          super.filterPageIds(ids, incomingIllusts: incomingIllusts),
          filters,
          exactKeyword: _exactKeyword(keyword, filters, isPremium),
          lookup: (id) => incomingIllusts?[id] ?? store.get(id),
          isAi: (entity) => entity.isAi,
          bookmarks: (entity) => entity.totalBookmarks,
          tags: (entity) => entity.tags.map(
            (t) => (name: t.name, translatedName: t.translatedName),
          ),
        );
      case NovelSearchQuery(:final keyword, :final filters):
        final store = ref.read(novelStoreProvider.notifier);
        return _filterWorkIds(
          super.filterPageIds(ids, incomingNovels: incomingNovels),
          filters,
          exactKeyword: _exactKeyword(keyword, filters, isPremium),
          lookup: (id) => incomingNovels?[id] ?? store.get(id),
          // Pixiv's novel_ai_type shares the illust_ai_type contract: 2 = AI work.
          isAi: (entity) => entity.novelAiType == 2,
          bookmarks: (entity) => entity.totalBookmarks,
          tags: (entity) => entity.tags.map(
            (t) => (name: t.name, translatedName: t.translatedName),
          ),
        );
      case UserSearchQuery():
        return ids;
    }
  }

  static String? _exactKeyword(
    String keyword,
    SearchFilters filters,
    bool isPremium,
  ) => needsLocalExactTagFilter(keyword, filters: filters, isPremium: isPremium)
      ? keyword
      : null;

  static List<int> _filterWorkIds<T>(
    List<int> ids,
    SearchFilters filters, {
    required String? exactKeyword,
    required T? Function(int id) lookup,
    required bool Function(T entity) isAi,
    required int Function(T entity) bookmarks,
    required Iterable<({String name, String? translatedName})> Function(
      T entity,
    )
    tags,
  }) {
    final aiOnly = filters.aiFilter == SearchAiFilter.only;
    final min = filters.bookmarkMin;
    final max = filters.bookmarkMax;
    if (!aiOnly && min == null && max == null && exactKeyword == null) {
      return ids;
    }
    final exactQuery = exactKeyword == null
        ? null
        : ExactTagQuery.parse(exactKeyword);
    return [
      for (final id in ids)
        if (_passesWorkPredicates(
          lookup(id),
          aiOnly: aiOnly,
          min: min,
          max: max,
          exactQuery: exactQuery,
          isAi: isAi,
          bookmarks: bookmarks,
          tags: tags,
        ))
          id,
    ];
  }

  static bool _passesWorkPredicates<T>(
    T? entity, {
    required bool aiOnly,
    required int? min,
    required int? max,
    required ExactTagQuery? exactQuery,
    required bool Function(T entity) isAi,
    required int Function(T entity) bookmarks,
    required Iterable<({String name, String? translatedName})> Function(
      T entity,
    )
    tags,
  }) {
    // Entities not yet in the store are kept — same no-evidence rule as
    // the shared predicate.
    if (entity == null) return true;
    if (aiOnly && !isAi(entity)) return false;
    final count = bookmarks(entity);
    if (min != null && count < min) return false;
    if (max != null && count > max) return false;
    if (exactQuery != null && !exactQuery.matches(tags(entity))) {
      return false;
    }
    return true;
  }

  @override
  int get filterMinVisible => 24;

  @override
  Future<PagedFeedState> build() {
    // Account identity and its premium flag both decide the search route
    // (premium-only sorts reroute to popular-preview for free accounts).
    ref.watch(
      accountStoreProvider.select(
        (async) => (async.value?.current?.id, async.value?.current?.isPremium),
      ),
    );
    return super.build();
  }

  @override
  Future<FeedPage> fetchPageForContext(FeedRequestContext context) {
    final repository = ref.read(searchRepositoryProvider);
    return switch (query) {
      final IllustSearchQuery value => fetchIllustFeedPage(ref, () async {
        final page = await repository.searchIllust(
          value,
          cursor: context.cursor,
          cancelToken: context.cancelToken,
        );
        return (illusts: page.illusts, nextUrl: page.nextUrl);
      }),
      final NovelSearchQuery value => fetchNovelFeedPage(ref, () async {
        final page = await repository.searchNovel(
          value,
          cursor: context.cursor,
          cancelToken: context.cancelToken,
        );
        return (novels: page.novels, nextUrl: page.nextUrl);
      }),
      final UserSearchQuery value => fetchUserPreviewFeedPage(ref, () async {
        final page = await repository.searchUsers(
          value,
          cursor: context.cursor,
          cancelToken: context.cancelToken,
        );
        return (
          users: page.users,
          nextUrl: page.nextUrl,
          previewIllusts: page.previewIllusts,
        );
      }),
    };
  }

  @override
  String? validateCursor(String? rawCursor) => acceptCursor(
    rawCursor,
    (cursor) => ref
        .read(searchRepositoryProvider)
        .validateCursor(query, cursor: cursor),
  );
}

final searchFeedProvider = AsyncNotifierProvider.autoDispose
    .family<_SearchFeedController, PagedFeedState, SearchQuery>(
      _SearchFeedController.new,
    );
