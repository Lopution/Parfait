import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../entity/illust_entity.dart';
import '../entity/json_read.dart';
import '../network/api_error.dart';
import '../network/next_page_parser.dart';
import '../network/pixiv_client_identity.dart';
import '../network/http_client_providers.dart';
import '../network/pixiv_http_client.dart';
import 'series_models.dart';

/// One page of a series' works (`GET /v1/illust/series`), newest first.
class SeriesWorksPage {
  const SeriesWorksPage({
    required this.detail,
    required this.illusts,
    required this.nextUrl,
  });

  /// `illust_series_detail`; absent only on a malformed envelope.
  final IllustSeriesEntity? detail;
  final List<IllustEntity> illusts;
  final String? nextUrl;
}

/// One page of a user's series list (`GET /v1/user/illust-series`).
class UserSeriesPage {
  const UserSeriesPage({required this.series, required this.nextUrl});

  final List<IllustSeriesEntity> series;
  final String? nextUrl;
}

/// `/v1/illust-series/illust` result: where one work sits inside its series.
/// Non-series works return null [detail]/[context].
class IllustSeriesContextResult {
  const IllustSeriesContextResult({
    this.detail,
    this.context,
    this.prevIllust,
    this.nextIllust,
  });

  final IllustSeriesEntity? detail;
  final IllustSeriesContext? context;

  /// Full illust payloads for the neighbouring works; callers merge them
  /// into the shared IllustStore so the prev/next buttons can Hero-push.
  final IllustEntity? prevIllust;
  final IllustEntity? nextIllust;
}

/// Illust-series API boundary. Owns response normalization and next-page
/// validation; controllers only receive typed pages.
class PixivSeriesRepository {
  PixivSeriesRepository(this._client);

  final PixivHttpClient _client;

  static const _seriesWorksPath = '/v1/illust/series';
  static const _illustContextPath = '/v1/illust-series/illust';
  static const _userSeriesPath = '/v1/user/illust-series';

  /// Series detail plus one page of its works. The cursor is Pixiv's
  /// `last_order` (carried by `next_url`), not an offset.
  Future<SeriesWorksPage> fetchSeriesWorks(
    int seriesId, {
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    _validateId(seriesId, 'seriesId');
    final expected = {'filter': 'for_android', 'illust_series_id': '$seriesId'};
    return _client.getParsed(
      NextPageParser.resolvePage(
        path: _seriesWorksPath,
        query: expected,
        identity: expected,
        cursor: cursor,
        feedLabel: 'the active series feed',
      ).toAppApiUri(),
      _parseSeriesWorksPage,
      cancelToken: cancelToken,
    );
  }

  /// Detail-page context: the series this illust belongs to plus its
  /// previous/next work. Non-series works return a result with null
  /// [IllustSeriesContextResult.context] — the API answers 404 for them,
  /// which is a normal absence signal, not a fetch failure.
  Future<IllustSeriesContextResult> fetchIllustSeriesContext(
    int illustId, {
    CancelToken? cancelToken,
  }) async {
    _validateId(illustId, 'illustId');
    final Map<String, dynamic> json;
    try {
      json = await _client.getJson(
        PixivClientIdentity.appApiBase.replace(
          path: _illustContextPath,
          queryParameters: {'illust_id': '$illustId'},
        ),
        cancelToken: cancelToken,
      );
    } on ApiHttpError catch (error) {
      if (error.statusCode == 404) {
        return const IllustSeriesContextResult();
      }
      rethrow;
    }
    return _parseContextResult(json);
  }

  /// A user's public illust series, paged via `next_url` offset.
  Future<UserSeriesPage> fetchUserSeries(
    int userId, {
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    _validateId(userId, 'userId');
    final expected = {'filter': 'for_android', 'user_id': '$userId'};
    return _client.getParsed(
      NextPageParser.resolvePage(
        path: _userSeriesPath,
        query: expected,
        identity: expected,
        cursor: cursor,
        feedLabel: 'the active series feed',
      ).toAppApiUri(),
      _parseUserSeriesPage,
      cancelToken: cancelToken,
    );
  }

  bool validateSeriesCursor(int seriesId, {required String cursor}) {
    _validateId(seriesId, 'seriesId');
    return NextPageParser.isValidCursor(
      path: _seriesWorksPath,
      identity: {'filter': 'for_android', 'illust_series_id': '$seriesId'},
      cursor: cursor,
    );
  }

  bool validateUserSeriesCursor(int userId, {required String cursor}) {
    _validateId(userId, 'userId');
    return NextPageParser.isValidCursor(
      path: _userSeriesPath,
      identity: {'filter': 'for_android', 'user_id': '$userId'},
      cursor: cursor,
    );
  }

  static SeriesWorksPage _parseSeriesWorksPage(Map<String, dynamic> json) {
    final illusts = readObjectList(
      json,
      'illusts',
      IllustEntity.fromJson,
      listLabel: 'series illusts',
    );
    final detailJson = json['illust_series_detail'];
    IllustSeriesEntity? detail;
    if (detailJson is Map<String, dynamic>) {
      final latest = json['illust_series_latest_illust'];
      final first = json['illust_series_first_illust'];
      detail = IllustSeriesEntity.fromJson(
        detailJson,
        latestContentId: latest is Map<String, dynamic>
            ? readPositiveInt(latest['id'])
            : null,
        firstContentId: first is Map<String, dynamic>
            ? readPositiveInt(first['id'])
            : null,
      );
    }
    return SeriesWorksPage(
      detail: detail,
      illusts: illusts,
      nextUrl: readNextUrl(json['next_url']),
    );
  }

  IllustSeriesContextResult _parseContextResult(Map<String, dynamic> json) {
    try {
      final detailJson = json['illust_series_detail'];
      final detail = detailJson is Map<String, dynamic>
          ? IllustSeriesEntity.fromJson(detailJson)
          : null;
      final contextJson = json['illust_series_context'];
      if (contextJson is! Map<String, dynamic>) {
        return IllustSeriesContextResult(detail: detail);
      }
      final prev = _tryParseIllust(contextJson['prev']);
      final next = _tryParseIllust(contextJson['next']);
      final seriesId = detail?.id ?? readPositiveInt(contextJson['series_id']);
      if (seriesId == null) {
        return IllustSeriesContextResult(detail: detail);
      }
      return IllustSeriesContextResult(
        detail: detail,
        context: IllustSeriesContext(
          seriesId: seriesId,
          contentOrder: readPositiveInt(contextJson['content_order']),
          prevIllustId: prev?.id,
          nextIllustId: next?.id,
        ),
        prevIllust: prev,
        nextIllust: next,
      );
    } on FormatException catch (error) {
      throw ApiParseError(error);
    }
  }

  /// A malformed neighbour must not lose the whole context section — the
  /// direction just renders without that button.
  IllustEntity? _tryParseIllust(Object? value) {
    if (value is! Map<String, dynamic>) return null;
    try {
      return IllustEntity.fromJson(value);
    } on FormatException {
      return null;
    }
  }

  static UserSeriesPage _parseUserSeriesPage(Map<String, dynamic> json) =>
      UserSeriesPage(
        series: readObjectList(
          json,
          'illust_series_details',
          IllustSeriesEntity.fromJson,
        ),
        nextUrl: readNextUrl(json['next_url']),
      );

  static void _validateId(int value, String field) {
    if (value <= 0) throw ArgumentError.value(value, field);
  }
}

final seriesRepositoryProvider = Provider<PixivSeriesRepository>((ref) {
  return PixivSeriesRepository(ref.watch(pixivHttpClientProvider));
});
