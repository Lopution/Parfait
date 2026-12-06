import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/account_store.dart';
import '../entity/illust_entity.dart';
import '../network/api_error.dart';
import '../network/next_page_parser.dart';
import '../network/pixiv_client_identity.dart';
import '../network/pixiv_http_client.dart';
import '../novel/novel_entity.dart';
import '../user/user_entity.dart';
import '../user/user_repository.dart';
import 'search_bookmark_synthesis.dart';
import 'search_models.dart';
import '../entity/json_read.dart';

class SearchIllustPage {
  const SearchIllustPage({required this.illusts, required this.nextUrl});

  final List<IllustEntity> illusts;
  final String? nextUrl;
}

class SearchNovelPage {
  const SearchNovelPage({required this.novels, required this.nextUrl});

  final List<NovelEntity> novels;
  final String? nextUrl;
}

class SearchUserPage {
  const SearchUserPage({
    required this.users,
    required this.nextUrl,
    required this.previewIllusts,
  });

  final List<UserEntity> users;
  final String? nextUrl;

  /// User id → up to [UserRelationPage.previewLimit] of their works.
  final Map<int, List<IllustEntity>> previewIllusts;
}

@immutable
class SearchSuggestion {
  const SearchSuggestion({required this.keyword, this.translatedName});

  final String keyword;
  final String? translatedName;

  String get displayName => translatedName ?? keyword;
}

@immutable
class TrendingTag {
  const TrendingTag({
    required this.name,
    this.translatedName,
    this.representative,
  });

  final String name;
  final String? translatedName;
  final IllustEntity? representative;

  String get displayName => translatedName ?? name;
}

abstract interface class SearchRepository {
  Future<SearchIllustPage> searchIllust(
    IllustSearchQuery query, {
    String? cursor,
    CancelToken? cancelToken,
  });

  Future<SearchNovelPage> searchNovel(
    NovelSearchQuery query, {
    String? cursor,
    CancelToken? cancelToken,
  });

  Future<SearchUserPage> searchUsers(
    UserSearchQuery query, {
    String? cursor,
    CancelToken? cancelToken,
  });

  bool validateCursor(SearchQuery query, {required String cursor});

  Future<List<SearchSuggestion>> autocomplete(
    String keyword, {
    CancelToken? cancelToken,
  });

  Future<List<TrendingTag>> trendingTags({
    SearchResultType type = SearchResultType.illust,
    CancelToken? cancelToken,
  });
}

/// JSON-only Search API adapter. All raw response shapes are normalized here;
/// result pages only receive typed entities and a validated next URL.
class _PixivSearchRepository implements SearchRepository {
  _PixivSearchRepository(this._client, {required this.isPremium});

  final PixivHttpClient _client;

  /// Current account's Pixiv Premium flag. Popularity sorts are premium-only
  /// server-side; for free accounts the repository reroutes them to the
  /// `popular-preview` endpoints instead of emitting a sort Pixiv ignores.
  final bool isPremium;

  @override
  Future<SearchIllustPage> searchIllust(
    IllustSearchQuery query, {
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    final request = _pageRequest(query, cursor: cursor);
    final page = await _client.getParsed(
      _target(request),
      _parseIllustPage,
      cancelToken: cancelToken,
    );
    _requireSameDates(request, page.nextUrl);
    return page;
  }

  @override
  Future<SearchNovelPage> searchNovel(
    NovelSearchQuery query, {
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    final request = _pageRequest(query, cursor: cursor);
    final page = await _client.getParsed(
      _target(request),
      _parseNovelPage,
      cancelToken: cancelToken,
    );
    _requireSameDates(request, page.nextUrl);
    return page;
  }

  @override
  Future<SearchUserPage> searchUsers(
    UserSearchQuery query, {
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    final request = _pageRequest(query, cursor: cursor);
    return _client.getParsed(
      _target(request),
      _parseUserPage,
      cancelToken: cancelToken,
    );
  }

  @override
  bool validateCursor(SearchQuery query, {required String cursor}) {
    try {
      _pageRequest(query, cursor: cursor);
      return true;
    } on ApiParseError {
      return false;
    }
  }

  @override
  Future<List<SearchSuggestion>> autocomplete(
    String keyword, {
    CancelToken? cancelToken,
  }) async {
    final normalized = keyword.trim();
    if (normalized.isEmpty) return const [];
    return _client.getParsed(
      PixivClientIdentity.appApiBase.replace(
        path: '/v2/search/autocomplete',
        queryParameters: {
          'merge_plain_keyword_results': 'true',
          'word': normalized,
        },
      ),
      _parseAutocompleteResponse,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<List<TrendingTag>> trendingTags({
    SearchResultType type = SearchResultType.illust,
    CancelToken? cancelToken,
  }) async {
    final path = switch (type) {
      SearchResultType.illust => '/v1/trending-tags/illust',
      SearchResultType.novel => '/v1/trending-tags/novel',
      SearchResultType.user => throw ArgumentError.value(
        type,
        'type',
        'no trending-tags endpoint',
      ),
    };
    return _client.getParsed(
      PixivClientIdentity.appApiBase.replace(
        path: path,
        queryParameters: {'filter': 'for_android'},
      ),
      _parseTrendingTagsResponse,
      cancelToken: cancelToken,
    );
  }

  NextPageRequest _pageRequest(SearchQuery query, {required String? cursor}) {
    final spec = _spec(query);
    try {
      final request = cursor == null
          ? NextPageParser.firstPage(spec.path, spec.requestQuery)
          : NextPageParser.parse(cursor);
      if (request == null) {
        throw const NextPageParseError('missing next page request');
      }
      if (request.uri.path != spec.path) {
        throw NextPageParseError(
          'next_url endpoint does not match ${spec.path}: ${request.uri.path}',
        );
      }
      for (final entry in spec.requiredQuery.entries) {
        if (request.query[entry.key] != entry.value) {
          throw NextPageParseError(
            'next_url ${entry.key} does not match the active search',
          );
        }
      }
      return request;
    } on NextPageParseError catch (error) {
      throw ApiParseError(error);
    } on FormatException catch (error) {
      throw ApiParseError(error);
    }
  }

  ({
    String path,
    Map<String, String> requestQuery,
    Map<String, String> requiredQuery,
  })
  _spec(SearchQuery query) {
    return switch (query) {
      IllustSearchQuery(:final filters)
          when filters.sort.isPopular && !isPremium =>
        (
          path: '/v1/search/popular-preview/illust',
          requestQuery: filters.toPreviewQuery(word: query.keyword),
          // The preview endpoint's next_url is not guaranteed to echo our
          // filter params, so only the keyword is pinned — the cursor itself
          // carries the rest of the paging state.
          requiredQuery: {'word': query.keyword.trim()},
        ),
      IllustSearchQuery(:final filters) => () {
        final rawQuery = applyFreeAccountBookmarkSynthesis(
          query.toQuery(),
          filters: filters,
          isPremium: isPremium,
        );
        return (
          path: '/v1/search/illust',
          requestQuery: rawQuery,
          requiredQuery: _pinned(rawQuery, filters),
        );
      }(),
      NovelSearchQuery(:final filters)
          when filters.sort.isPopular && !isPremium =>
        (
          path: '/v1/search/popular-preview/novel',
          requestQuery: filters.toPreviewQuery(word: query.keyword),
          requiredQuery: {'word': query.keyword.trim()},
        ),
      NovelSearchQuery(:final filters) => () {
        final rawQuery = applyFreeAccountBookmarkSynthesis(
          query.toQuery(),
          filters: filters,
          isPremium: isPremium,
        );
        return (
          path: '/v1/search/novel',
          requestQuery: rawQuery,
          requiredQuery: _pinned(rawQuery, filters),
        );
      }(),
      UserSearchQuery() => (
        path: '/v1/search/user',
        requestQuery: query.toQuery(),
        requiredQuery: query.toQuery(),
      ),
    };
  }

  /// What a next_url must echo: the whole request, except a duration
  /// search's dates. Those are today's range when the search began; the
  /// cursor keeps it, and past local midnight a fresh one would refuse
  /// every page. [_requireSameDates] holds the cursor to it instead.
  static Map<String, String> _pinned(
    Map<String, String> query,
    SearchFilters filters,
  ) => filters.duration == null
      ? query
      : (Map.of(query)
          ..remove('start_date')
          ..remove('end_date'));

  /// A next_url carries the dates of the request it answers. The first
  /// page sends the range the search began with and each later page sends
  /// its cursor's, so the whole chain keeps that range.
  /// The preview endpoints' next_url need not echo the filters ([_spec]).
  static void _requireSameDates(NextPageRequest request, String? nextUrl) {
    if (request.uri.path.contains('popular-preview') ||
        !request.query.containsKey('start_date')) {
      return;
    }
    final NextPageRequest? next;
    try {
      next = NextPageParser.parse(nextUrl);
    } on NextPageParseError {
      return; // The feed's cursor allowlist refuses it.
    }
    if (next == null) return;
    for (final key in const ['start_date', 'end_date']) {
      if (next.query[key] != request.query[key]) {
        throw ApiParseError(
          NextPageParseError('next_url $key differs from the search range'),
        );
      }
    }
  }

  static SearchIllustPage _parseIllustPage(Map<String, dynamic> json) {
    try {
      final page = IllustEntity.parsePage(json);
      return SearchIllustPage(illusts: page.illusts, nextUrl: page.nextUrl);
    } on FormatException catch (error) {
      throw ApiParseError(error);
    }
  }

  static SearchNovelPage _parseNovelPage(Map<String, dynamic> json) {
    try {
      final raw = json['novels'];
      if (raw is! List) {
        throw const FormatException('novels list is missing or malformed');
      }
      return SearchNovelPage(
        novels: [
          for (final item in raw)
            if (item is Map<String, dynamic>)
              NovelEntity.fromJson(item)
            else
              throw const FormatException('novels contains a non-object'),
        ],
        nextUrl: readNextUrl(json['next_url']),
      );
    } on FormatException catch (error) {
      throw ApiParseError(error);
    }
  }

  static SearchUserPage _parseUserPage(Map<String, dynamic> json) {
    try {
      final raw = json['user_previews'];
      if (raw is! List) {
        throw const FormatException(
          'user_previews list is missing or malformed',
        );
      }
      final users = <UserEntity>[];
      final previews = <int, List<IllustEntity>>{};
      for (final item in raw) {
        if (item is! Map<String, dynamic>) {
          throw const FormatException('user_previews contains a non-object');
        }
        final user = UserEntity.fromPreviewJson(item);
        users.add(user);
        previews[user.id] = parseUserPreviewIllusts(item);
      }
      return SearchUserPage(
        users: users,
        nextUrl: readNextUrl(json['next_url']),
        previewIllusts: previews,
      );
    } on FormatException catch (error) {
      throw ApiParseError(error);
    }
  }

  static List<SearchSuggestion> _parseAutocompleteResponse(
    Map<String, dynamic> json,
  ) {
    final raw = json['search_auto_complete_keywords'] ?? json['tags'];
    if (raw is! List) {
      throw const FormatException(
        'autocomplete keywords are missing or malformed',
      );
    }
    return [for (final item in raw) _parseSuggestion(item)];
  }

  static List<TrendingTag> _parseTrendingTagsResponse(
    Map<String, dynamic> json,
  ) {
    final raw = json['trend_tags'];
    if (raw is! List) {
      throw const FormatException('trend_tags is missing or malformed');
    }
    return [for (final item in raw) _parseTrendingTag(item)];
  }

  static SearchSuggestion _parseSuggestion(Object? value) {
    if (value is String && value.trim().isNotEmpty) {
      return SearchSuggestion(keyword: value.trim());
    }
    if (value is Map<String, dynamic>) {
      final keyword = readFirstTrimmedString(value, const [
        'word',
        'tag',
        'name',
      ]);
      if (keyword != null) {
        return SearchSuggestion(
          keyword: keyword,
          translatedName: readFirstTrimmedString(value, const [
            'translated_name',
            'translatedName',
          ]),
        );
      }
    }
    throw const FormatException('autocomplete item is malformed');
  }

  static TrendingTag _parseTrendingTag(Object? value) {
    if (value is! Map<String, dynamic>) {
      throw const FormatException('trend tag is not an object');
    }
    final name = readFirstTrimmedString(value, const ['tag', 'name']);
    if (name == null) throw const FormatException('trend tag name is missing');
    final translated = readFirstTrimmedString(value, const [
      'translated_name',
      'translatedName',
    ]);
    IllustEntity? representative;
    final rawIllust = value['illust'];
    if (rawIllust is Map<String, dynamic>) {
      try {
        representative = IllustEntity.fromJson(rawIllust);
      } on FormatException {
        // The tag itself remains useful, but long-press stays visibly
        // unavailable instead of opening a made-up representative work.
      }
    }
    return TrendingTag(
      name: name,
      translatedName: translated,
      representative: representative,
    );
  }

  Uri _target(NextPageRequest request) => request.uri.hasScheme
      ? request.uri
      : PixivClientIdentity.appApiBase.replace(
          path: request.uri.path,
          query: request.uri.query,
        );
}

final searchRepositoryProvider = Provider<SearchRepository>((ref) {
  return _PixivSearchRepository(
    ref.watch(pixivHttpClientProvider),
    isPremium:
        ref.watch(
          accountStoreProvider.select(
            (async) => async.value?.current?.isPremium,
          ),
        ) ??
        false,
  );
});
