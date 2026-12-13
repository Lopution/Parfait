import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../entity/json_read.dart';

import '../network/api_date.dart';
import '../network/api_error.dart';
import '../network/data_worker.dart';
import '../network/next_page_parser.dart';
import '../network/pixiv_client_identity.dart';
import '../network/http_client_providers.dart';
import '../network/pixiv_http_client.dart';
import '../ranking/ranking_category.dart';
import '../settings/arrangement.dart';
import '../user/user_entity.dart';
import '../user/user_repository.dart' show UserRestrict, UserRestrictWire;
import 'novel_entity.dart';
import 'novel_webview_text.dart';

/// The API returned metadata without a body for this novel. This is distinct
/// from a valid, intentionally empty body and is shown as an explicit error.
class _NovelContentUnavailableException implements Exception {
  const _NovelContentUnavailableException(this.novelId);

  final int novelId;

  @override
  String toString() => 'NovelContentUnavailableException($novelId)';
}

class NovelPage {
  const NovelPage({required this.novels, required this.nextUrl});

  final List<NovelEntity> novels;
  final String? nextUrl;
}

/// One page of the account's bookmarked novels, each with its bookmark's
/// Pixiv page (1-based).
class MarkedNovelPage {
  const MarkedNovelPage({required this.entries, required this.nextUrl});

  final List<({NovelEntity novel, int page})> entries;
  final String? nextUrl;
}

class NovelSeriesPage {
  const NovelSeriesPage({
    required this.seriesId,
    required this.title,
    required this.entries,
    required this.nextUrl,
    this.watchlistAdded,
    this.detail,
  });

  final int seriesId;
  final String? title;
  final List<NovelSeriesEntry> entries;
  final String? nextUrl;

  /// `novel_series_detail.watchlist_added` — only the series payload
  /// carries it; absent on sparse responses.
  final bool? watchlistAdded;

  /// The series' own facts, when the page carries `novel_series_detail`.
  final NovelSeriesDetail? detail;
}

/// A novel series' facts for its page: `novel_series_detail` and the ids of
/// its first and latest novels.
class NovelSeriesDetail {
  const NovelSeriesDetail({
    this.caption = '',
    this.isOriginal = false,
    this.isConcluded = false,
    this.contentCount,
    this.user,
    this.firstNovelId,
    this.latestNovelId,
  });

  final String caption;
  final bool isOriginal;
  final bool isConcluded;
  final int? contentCount;
  final UserEntity? user;
  final int? firstNovelId;
  final int? latestNovelId;
}

/// Novel API adapter.
///
/// `/v2/novel/detail` only returns metadata: pixiv never ships `novel_text`
/// in the JSON envelope. The body lives in the `/webview/v2/novel` page's
/// embedded pixiv bootstrap object (the same source every working client
/// uses), so [fetchDetail] always merges both responses. A missing or
/// malformed webview payload is an error, never a silent empty body.
/// `/v1/novel/ranking` modes (12, probed 2026-10-12; the API rejects
/// `month` and `week_original`). The tab order is [defaultArrangement] or
/// the user's; API values are explicit so an enum reorder cannot silently
/// change a request.
enum NovelRankingMode implements RankingCategory {
  day('day', 'rankingDay'),
  week('week', 'rankingWeek'),
  weekRookie('week_rookie', 'rankingWeekRookie'),
  weekAi('week_ai', 'rankingAi', isAi: true),
  dayMale('day_male', 'rankingDayMale'),
  dayFemale('day_female', 'rankingDayFemale'),
  dayR18('day_r18', 'rankingDayR18', rating: RankingRating.r18),
  weekR18('week_r18', 'rankingWeekR18', rating: RankingRating.r18),
  weekAiR18(
    'week_ai_r18',
    'rankingAiR18',
    rating: RankingRating.r18,
    isAi: true,
  ),
  dayMaleR18('day_male_r18', 'rankingDayMaleR18', rating: RankingRating.r18),
  dayFemaleR18(
    'day_female_r18',
    'rankingDayFemaleR18',
    rating: RankingRating.r18,
  ),
  weekR18G('week_r18g', 'rankingWeekR18G', rating: RankingRating.r18g);

  const NovelRankingMode(
    this.apiValue,
    this.labelKey, {
    this.rating = RankingRating.allAges,
    this.isAi = false,
  });

  @override
  final String apiValue;
  @override
  final String labelKey;
  @override
  final RankingRating rating;
  @override
  final bool isAi;

  /// Same order as the illust ranking; R-18G is offered but hidden.
  static const defaultArrangement = Arrangement<NovelRankingMode>(
    shown: [
      day,
      week,
      weekRookie,
      weekAi,
      dayMale,
      dayFemale,
      dayR18,
      weekR18,
      weekAiR18,
      dayMaleR18,
      dayFemaleR18,
    ],
    hidden: [weekR18G],
  );

  static NovelRankingMode? fromApiValue(String value) {
    for (final mode in values) {
      if (mode.apiValue == value) return mode;
    }
    return null;
  }
}

abstract interface class _NovelRepository {
  Future<NovelEntity> fetchDetail(int novelId, {CancelToken? cancelToken});

  /// [date] picks a past ranking; null is the latest.
  Future<NovelPage> fetchRanking(
    NovelRankingMode mode, {
    String? cursor,
    DateTime? date,
    CancelToken? cancelToken,
  });

  bool validateRankingCursor(
    NovelRankingMode mode, {
    required String cursor,
    DateTime? date,
  });

  Future<NovelPage> fetchUserNovels(
    int userId, {
    String? cursor,
    CancelToken? cancelToken,
  });

  bool validateUserNovelsCursor(int userId, {required String cursor});

  /// [userId]'s novel bookmarks of [restrict], those tagged [tag] when set.
  Future<NovelPage> fetchUserBookmarks(
    int userId, {
    required UserRestrict restrict,
    String? tag,
    String? cursor,
    CancelToken? cancelToken,
  });

  bool validateUserBookmarksCursor(
    int userId, {
    required UserRestrict restrict,
    String? tag,
    required String cursor,
  });

  Future<NovelPage> fetchRecommended({
    String? cursor,
    CancelToken? cancelToken,
  });

  bool validateRecommendedCursor({required String cursor});

  Future<NovelSeriesPage> fetchSeries(
    int seriesId, {
    String? cursor,
    CancelToken? cancelToken,
  });

  bool validateSeriesCursor(int seriesId, {required String cursor});

  /// The account's bookmarked novels (Pixiv's markers), newest first.
  Future<MarkedNovelPage> fetchMarkedNovels({
    String? cursor,
    CancelToken? cancelToken,
  });

  bool validateMarkedNovelsCursor({required String cursor});

  /// Sets the account's bookmark (Pixiv's marker) of [novelId] at Pixiv
  /// page [page], replacing any other.
  Future<void> addMarker(int novelId, int page);

  /// Removes the account's bookmark of [novelId].
  Future<void> deleteMarker(int novelId);
}

({NovelWebPayload payload, NovelMarkupDocument? markup, String? contentVersion})
_parseNovelWebPayloadBytes(Uint8List bodyBytes) {
  final payload = extractNovelWebPayload(utf8.decode(bodyBytes));
  final text = payload.text;
  if (text == null) {
    return (payload: payload, markup: null, contentVersion: null);
  }
  return (
    payload: payload,
    markup: NovelContentMapper.parse(text, images: true),
    contentVersion: NovelEntity.computeWebContentVersion(text),
  );
}

class _PixivNovelRepository implements _NovelRepository {
  _PixivNovelRepository(this._client, [DataWorker? worker])
    : _worker = worker ?? _client.dataWorker;

  final PixivHttpClient _client;
  final DataWorker _worker;

  static const _detailPath = '/v2/novel/detail';
  static const _webviewPath = '/webview/v2/novel';
  static const _userNovelsPath = '/v1/user/novels';
  static const _userBookmarksPath = '/v1/user/bookmarks/novel';
  static const _recommendedPath = '/v1/novel/recommended';
  static const _rankingPath = '/v1/novel/ranking';
  static const _seriesPath = '/v2/novel/series';
  static const _markersPath = '/v2/novel/markers';
  static const _markerAddPath = '/v1/novel/marker/add';
  static const _markerDeletePath = '/v1/novel/marker/delete';

  @override
  Future<NovelEntity> fetchDetail(
    int novelId, {
    CancelToken? cancelToken,
  }) async {
    _validateId(novelId, 'novelId');
    final json = await _client.getJson(
      PixivClientIdentity.appApiBase.replace(
        path: _detailPath,
        queryParameters: {'novel_id': '$novelId'},
      ),
      cancelToken: cancelToken,
    );
    try {
      var novel = NovelEntity.fromDetailJson(json);
      if (!novel.visible || novel.isXRestricted) return novel;
      final parsed = await _fetchWebPayload(novelId, cancelToken);
      final payload = parsed.payload;
      novel = novel.withWebContent(
        payload.text,
        embeddedImages: payload.images,
        embeddedIllustThumbs: payload.illustThumbs,
        seriesPrevId: payload.seriesPrevId,
        seriesNextId: payload.seriesNextId,
        markerPage: payload.markerPage,
        parsedMarkup: parsed.markup,
        parsedContentVersion: parsed.contentVersion,
      );
      if (!novel.contentAvailable) {
        throw _NovelContentUnavailableException(novel.id);
      }
      return novel;
    } on _NovelContentUnavailableException {
      rethrow;
    } on FormatException catch (error) {
      throw ApiParseError(error);
    }
  }

  @override
  Future<MarkedNovelPage> fetchMarkedNovels({
    String? cursor,
    CancelToken? cancelToken,
  }) async => _client.getParsed(
    NextPageParser.resolvePage(
      path: _markersPath,
      identity: const {},
      cursor: cursor,
    ).toAppApiUri(),
    _parseMarkedNovelPage,
    cancelToken: cancelToken,
  );

  @override
  bool validateMarkedNovelsCursor({required String cursor}) =>
      NextPageParser.isValidCursor(path: _markersPath, cursor: cursor);

  @override
  Future<void> addMarker(int novelId, int page) async {
    _validateId(novelId, 'novelId');
    _validateId(page, 'page');
    _client.ensurePostSuccess(
      await _client.post(
        PixivClientIdentity.appApiBase.replace(path: _markerAddPath),
        body: {'novel_id': '$novelId', 'page': '$page'},
        allowAuthReplay: true,
      ),
    );
  }

  @override
  Future<void> deleteMarker(int novelId) async {
    _validateId(novelId, 'novelId');
    _client.ensurePostSuccess(
      await _client.post(
        PixivClientIdentity.appApiBase.replace(path: _markerDeletePath),
        body: {'novel_id': '$novelId'},
        allowAuthReplay: true,
      ),
    );
  }

  /// Fetches the HTML bootstrap page that carries the novel body. The
  /// response is not JSON; [_parseNovelWebPayloadBytes] decodes, parses
  /// markup, and hashes content off the UI isolate via [DataWorker].
  Future<
    ({
      NovelWebPayload payload,
      NovelMarkupDocument? markup,
      String? contentVersion,
    })
  >
  _fetchWebPayload(int novelId, CancelToken? cancelToken) async {
    final response = await _client.get(
      PixivClientIdentity.appApiBase.replace(
        path: _webviewPath,
        queryParameters: {'id': '$novelId'},
      ),
      cancelToken: cancelToken,
    );
    return _worker.run(
      _parseNovelWebPayloadBytes,
      response.bodyBytes,
      label: 'novel.parse_web',
    );
  }

  @override
  Future<NovelPage> fetchUserNovels(
    int userId, {
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    _validateId(userId, 'userId');
    return _fetchNovelPage(
      path: _userNovelsPath,
      query: {'filter': 'for_android', 'user_id': '$userId'},
      identity: {'user_id': '$userId'},
      cursor: cursor,
      cancelToken: cancelToken,
    );
  }

  @override
  bool validateUserNovelsCursor(int userId, {required String cursor}) {
    _validateId(userId, 'userId');
    return NextPageParser.isValidCursor(
      path: _userNovelsPath,
      identity: {'user_id': '$userId'},
      cursor: cursor,
    );
  }

  @override
  Future<NovelPage> fetchUserBookmarks(
    int userId, {
    required UserRestrict restrict,
    String? tag,
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    _validateId(userId, 'userId');
    final identity = _bookmarksIdentity(userId, restrict, tag);
    return _fetchNovelPage(
      path: _userBookmarksPath,
      query: {
        for (final MapEntry(:key, :value) in identity.entries) key: ?value,
      },
      identity: identity,
      cursor: cursor,
      cancelToken: cancelToken,
    );
  }

  @override
  bool validateUserBookmarksCursor(
    int userId, {
    required UserRestrict restrict,
    String? tag,
    required String cursor,
  }) {
    _validateId(userId, 'userId');
    return NextPageParser.isValidCursor(
      path: _userBookmarksPath,
      identity: _bookmarksIdentity(userId, restrict, tag),
      cursor: cursor,
    );
  }

  static Map<String, String?> _bookmarksIdentity(
    int userId,
    UserRestrict restrict,
    String? tag,
  ) => {
    'user_id': '$userId',
    'restrict': restrict.wireValue,
    'tag': tag == null || tag.isEmpty ? null : tag,
  };

  @override
  Future<NovelPage> fetchRecommended({
    String? cursor,
    CancelToken? cancelToken,
  }) async => _fetchNovelPage(
    path: _recommendedPath,
    // The include_* flags are response-shaping hints, not feed identity.
    query: const {
      'filter': 'for_android',
      'include_privacy_policy': 'true',
      'include_ranking_novels': 'true',
    },
    identity: const {},
    cursor: cursor,
    cancelToken: cancelToken,
  );

  @override
  bool validateRecommendedCursor({required String cursor}) =>
      NextPageParser.isValidCursor(path: _recommendedPath, cursor: cursor);

  @override
  Future<NovelPage> fetchRanking(
    NovelRankingMode mode, {
    String? cursor,
    DateTime? date,
    CancelToken? cancelToken,
  }) async {
    final identity = _rankingIdentity(mode, date);
    return _fetchNovelPage(
      path: _rankingPath,
      query: {
        'filter': 'for_android',
        for (final MapEntry(:key, :value) in identity.entries) key: ?value,
      },
      identity: identity,
      cursor: cursor,
      cancelToken: cancelToken,
    );
  }

  @override
  bool validateRankingCursor(
    NovelRankingMode mode, {
    required String cursor,
    DateTime? date,
  }) => NextPageParser.isValidCursor(
    path: _rankingPath,
    identity: _rankingIdentity(mode, date),
    cursor: cursor,
  );

  /// A null `date` pins the latest ranking: a cursor carrying a date is
  /// another list.
  static Map<String, String?> _rankingIdentity(
    NovelRankingMode mode,
    DateTime? date,
  ) => {
    'mode': mode.apiValue,
    'date': date == null ? null : formatApiDate(date),
  };

  @override
  Future<NovelSeriesPage> fetchSeries(
    int seriesId, {
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    _validateId(seriesId, 'seriesId');
    final request = NextPageParser.resolvePage(
      path: _seriesPath,
      query: {'filter': 'for_android', 'series_id': '$seriesId'},
      identity: {'series_id': '$seriesId'},
      cursor: cursor,
      feedLabel: 'the active novel feed',
    );
    return _client.getParsed(
      request.toAppApiUri(),
      _seriesPageParser(seriesId),
      cancelToken: cancelToken,
    );
  }

  @override
  bool validateSeriesCursor(int seriesId, {required String cursor}) {
    _validateId(seriesId, 'seriesId');
    return NextPageParser.isValidCursor(
      path: _seriesPath,
      identity: {'series_id': '$seriesId'},
      cursor: cursor,
    );
  }

  /// Cursor validation pins the endpoint and feed-identity parameters
  /// (user_id, series_id, mode...). Client-identity and response-shaping
  /// parameters (`filter`, `include_*`) are deliberately not compared because
  /// Pixiv rewrites them in `next_url` (e.g. `/v1/novel/recommended` flips
  /// `filter` to `for_ios`).
  Future<NovelPage> _fetchNovelPage({
    required String path,
    required Map<String, String> query,
    required Map<String, String?> identity,
    required String? cursor,
    CancelToken? cancelToken,
  }) async {
    final request = NextPageParser.resolvePage(
      path: path,
      query: query,
      identity: identity,
      cursor: cursor,
      feedLabel: 'the active novel feed',
    );
    return _client.getParsed(
      request.toAppApiUri(),
      _parseNovelPage,
      cancelToken: cancelToken,
    );
  }

  static NovelPage _parseNovelPage(Map<String, dynamic> json) => NovelPage(
    novels: readObjectList(json, 'novels', NovelEntity.fromJson),
    nextUrl: readNextUrl(json['next_url']),
  );

  static MarkedNovelPage _parseMarkedNovelPage(Map<String, dynamic> json) {
    final raw = json['marked_novels'];
    if (raw is! List) {
      throw const FormatException('marked_novels list is missing or malformed');
    }
    return MarkedNovelPage(
      entries: [
        for (final item in raw)
          switch (item) {
            {
              'novel': final Map<String, dynamic> novel,
              'novel_marker': {'page': final int page},
            }
                when page >= 1 =>
              (novel: NovelEntity.fromJson(novel), page: page),
            _ => throw const FormatException(
              'marked_novels contains an entry without a novel or page',
            ),
          },
      ],
      nextUrl: readNextUrl(json['next_url']),
    );
  }

  /// A closure over [seriesId] alone, so it can run on the data worker.
  static NovelSeriesPage Function(Map<String, dynamic>) _seriesPageParser(
    int seriesId,
  ) =>
      (json) => _parseSeriesPage(json, seriesId);

  static NovelSeriesPage _parseSeriesPage(
    Map<String, dynamic> json,
    int requestedSeriesId,
  ) {
    final entries = readObjectList(
      json,
      'novels',
      _parseSeriesEntry,
      listLabel: 'series novels',
    );
    final detailJson = json['novel_series_detail'];
    final detail = readMap(detailJson);
    return NovelSeriesPage(
      seriesId: readPositiveInt(detail['id']) ?? requestedSeriesId,
      title: readOptionalString(detail['title']),
      entries: entries,
      nextUrl: readNextUrl(json['next_url']),
      watchlistAdded: detail['watchlist_added'] is bool
          ? detail['watchlist_added'] as bool
          : null,
      detail: detailJson is Map<String, dynamic>
          ? _parseSeriesDetail(json, detail)
          : null,
    );
  }

  static NovelSeriesEntry _parseSeriesEntry(Map<String, dynamic> value) {
    final id = readPositiveInt(value['id']);
    final title = readOptionalString(value['title']);
    if (id == null || title == null) {
      throw const FormatException('series novel is missing id or title');
    }
    final viewable = value['visible'] is! bool || value['visible'] == true;
    return NovelSeriesEntry(
      id: id,
      title: title,
      viewable: viewable,
      contentOrder: readPositiveInt(value['content_order']),
      viewableMessage: readOptionalString(value['viewable_message']),
      novel: viewable ? NovelEntity.fromJson(value) : null,
    );
  }

  static NovelSeriesDetail _parseSeriesDetail(
    Map<String, dynamic> json,
    Map<String, dynamic> detail,
  ) {
    final user = detail['user'];
    return NovelSeriesDetail(
      caption: readOptionalString(detail['caption']) ?? '',
      isOriginal: detail['is_original'] == true,
      isConcluded: detail['is_concluded'] == true,
      contentCount: readPositiveInt(detail['content_count']),
      user: user is Map<String, dynamic> ? UserEntity.fromUserJson(user) : null,
      firstNovelId: readPositiveInt(
        readMap(json['novel_series_first_novel'])['id'],
      ),
      latestNovelId: readPositiveInt(
        readMap(json['novel_series_latest_novel'])['id'],
      ),
    );
  }

  static void _validateId(int value, String field) {
    if (value <= 0) throw ArgumentError.value(value, field);
  }
}

final novelRepositoryProvider = Provider<_NovelRepository>((ref) {
  return _PixivNovelRepository(ref.watch(pixivHttpClientProvider));
});
