import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../entity/illust_entity.dart';
import '../entity/json_read.dart';
import '../network/next_page_parser.dart';
import '../network/http_client_providers.dart';
import '../network/pixiv_http_client.dart';
import '../novel/novel_entity.dart';
import 'new_feed_models.dart';

class NewIllustPage {
  const NewIllustPage({required this.illusts, required this.nextUrl});

  final List<IllustEntity> illusts;
  final String? nextUrl;
}

class NewNovelPage {
  const NewNovelPage({required this.novels, required this.nextUrl});

  final List<NovelEntity> novels;
  final String? nextUrl;
}

abstract interface class NewFeedRepository {
  Future<NewIllustPage> fetchIllust(
    NewFeedKey key, {
    String? cursor,
    CancelToken? cancelToken,
  });

  Future<NewNovelPage> fetchNovel(
    NewFeedKey key, {
    String? cursor,
    CancelToken? cancelToken,
  });

  bool validateIllustCursor(NewFeedKey key, {required String cursor});

  bool validateNovelCursor(NewFeedKey key, {required String cursor});
}

/// JSON adapters for the New sources. The endpoint/query mapping is typed and
/// explicit so each scope remains observable when Pixiv disables a source.
class _PixivNewFeedRepository implements NewFeedRepository {
  _PixivNewFeedRepository(this._client);

  final PixivHttpClient _client;

  @override
  Future<NewIllustPage> fetchIllust(
    NewFeedKey key, {
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    final page = await _client.getParsed(
      _request(key, cursor: cursor).toAppApiUri(),
      IllustEntity.parsePage,
      cancelToken: cancelToken,
    );
    return NewIllustPage(illusts: page.illusts, nextUrl: page.nextUrl);
  }

  @override
  Future<NewNovelPage> fetchNovel(
    NewFeedKey key, {
    String? cursor,
    CancelToken? cancelToken,
  }) async => _client.getParsed(
    _request(key, cursor: cursor).toAppApiUri(),
    _parseNovelPage,
    cancelToken: cancelToken,
  );

  static NewNovelPage _parseNovelPage(Map<String, dynamic> json) =>
      NewNovelPage(
        novels: readObjectList(json, 'novels', NovelEntity.fromJson),
        nextUrl: readNextUrl(json['next_url']),
      );

  @override
  bool validateIllustCursor(NewFeedKey key, {required String cursor}) =>
      _validate(key, cursor: cursor, expectedType: NewFeedType.illust);

  @override
  bool validateNovelCursor(NewFeedKey key, {required String cursor}) =>
      _validate(key, cursor: cursor, expectedType: NewFeedType.novel);

  NextPageRequest _request(NewFeedKey key, {required String? cursor}) {
    final spec = _spec(key);
    return NextPageParser.resolvePage(
      path: spec.path,
      query: spec.query,
      identity: spec.query,
      cursor: cursor,
      feedLabel: key.toString(),
    );
  }

  bool _validate(
    NewFeedKey key, {
    required String cursor,
    required NewFeedType expectedType,
  }) {
    if (key.type != expectedType) return false;
    final spec = _spec(key);
    return NextPageParser.isValidCursor(
      path: spec.path,
      identity: spec.query,
      cursor: cursor,
    );
  }

  ({String path, Map<String, String> query}) _spec(NewFeedKey key) {
    if (key.type == NewFeedType.illust) {
      return switch (key.scope) {
        NewFeedScope.following => (
          path: '/v2/illust/follow',
          query: {'filter': 'for_android', 'restrict': 'all'},
        ),
        NewFeedScope.everyone => (
          path: '/v1/illust/new',
          query: {'filter': 'for_android', 'content_type': 'illust'},
        ),
        NewFeedScope.myPixiv => (
          path: '/v2/illust/mypixiv',
          query: {'filter': 'for_android'},
        ),
      };
    }
    return switch (key.scope) {
      NewFeedScope.following => (
        path: '/v1/novel/follow',
        query: {'filter': 'for_android', 'restrict': 'all'},
      ),
      NewFeedScope.everyone => (
        path: '/v1/novel/new',
        // This endpoint is used without query parameters by the existing
        // client; keep that contract instead of inventing a filter.
        query: const {},
      ),
      NewFeedScope.myPixiv => (
        path: '/v1/novel/mypixiv',
        query: {'filter': 'for_android'},
      ),
    };
  }
}

final newFeedRepositoryProvider = Provider<NewFeedRepository>((ref) {
  return _PixivNewFeedRepository(ref.watch(pixivHttpClientProvider));
});
