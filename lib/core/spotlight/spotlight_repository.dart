import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../entity/json_read.dart';
import '../network/api_error.dart';
import '../network/http_client_providers.dart';
import '../network/next_page_parser.dart';
import '../network/pixiv_http_client.dart';
import 'spotlight_models.dart';

/// One page of `/v1/spotlight/articles`.
class SpotlightArticlesPage {
  const SpotlightArticlesPage({required this.articles, required this.nextUrl});

  final List<SpotlightArticle> articles;
  final String? nextUrl;
}

/// pixivision spotlight API boundary. Owns response normalization and
/// next-page validation; controllers only receive typed pages.
///
/// Article HTML is fetched through [_webClient] (the shared third-party
/// client): www.pixivision.net is not the authenticated app-API host and
/// must not carry app-API credentials.
class PixivSpotlightRepository {
  PixivSpotlightRepository(this._client, this._webClient);

  final PixivHttpClient _client;
  final http.Client _webClient;

  static const _articlesPath = '/v1/spotlight/articles';
  static const _articleHost = 'www.pixivision.net';

  /// A desktop UA is required — pixivision serves a reduced document to the
  /// Android app identity. The challenge WebView uses it too, so the
  /// document it hands back is the one the article parser reads.
  static const articleUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

  /// Article list for one [category], paged via `next_url` offset.
  Future<SpotlightArticlesPage> fetchArticles({
    SpotlightCategory category = SpotlightCategory.all,
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    final expected = {'filter': 'for_android', 'category': category.name};
    return _client.getParsed(
      NextPageParser.resolvePage(
        path: _articlesPath,
        query: expected,
        identity: expected,
        cursor: cursor,
        feedLabel: 'the active spotlight feed',
      ).toAppApiUri(),
      _parseArticlesPage,
      cancelToken: cancelToken,
    );
  }

  /// Fetches one article page for in-app rendering. The URL comes from
  /// `article_url` (or the route's `?url=` override); only pixivision.net
  /// pages are fetched — anything else is rejected before any request.
  ///
  /// `package:http` has no cancellation, so [cancelToken] is honoured as a
  /// pre/post-request check rather than an in-flight abort.
  Future<String> fetchArticleHtml(
    String url, {
    String? languageTag,
    CancelToken? cancelToken,
  }) async {
    final uri = articleUri(url);
    if (cancelToken?.isCancelled ?? false) throw const ApiCancelled();
    final response = await _webClient.get(
      uri,
      headers: {
        'User-Agent': articleUserAgent,
        'Referer': 'https://$_articleHost/',
        'Accept-Language': languageTag ?? 'zh-CN',
      },
    );
    if (cancelToken?.isCancelled ?? false) throw const ApiCancelled();
    if (response.statusCode == 403 &&
        response.headers.entries.any(
          (entry) =>
              entry.key.toLowerCase() == 'cf-mitigated' &&
              entry.value.toLowerCase().trim() == 'challenge',
        )) {
      throw const ApiChallengeRequired();
    }
    if (response.statusCode != 200) {
      throw ApiHttpError(response.statusCode, 'spotlight article fetch failed');
    }
    return response.body;
  }

  /// The only pages fetched for in-app rendering — over HTTP or in the
  /// challenge WebView: https pages on www.pixivision.net.
  static Uri articleUri(String url) {
    final Uri uri;
    try {
      uri = Uri.parse(url);
    } on FormatException {
      throw const ApiParseError('spotlight article url is malformed');
    }
    if (uri.scheme != 'https' || uri.host != _articleHost) {
      throw const ApiParseError(
        'spotlight article url must be a pixivision.net page',
      );
    }
    return uri;
  }

  bool validateArticlesCursor(
    SpotlightCategory category, {
    required String cursor,
  }) => NextPageParser.isValidCursor(
    path: _articlesPath,
    identity: {'filter': 'for_android', 'category': category.name},
    cursor: cursor,
  );

  static SpotlightArticlesPage _parseArticlesPage(Map<String, dynamic> json) =>
      SpotlightArticlesPage(
        articles: readObjectList(
          json,
          'spotlight_articles',
          SpotlightArticle.fromJson,
        ),
        nextUrl: readNextUrl(json['next_url']),
      );
}

final spotlightRepositoryProvider = Provider<PixivSpotlightRepository>((ref) {
  return PixivSpotlightRepository(
    ref.watch(pixivHttpClientProvider),
    ref.watch(thirdPartyHttpClientProvider),
  );
});
