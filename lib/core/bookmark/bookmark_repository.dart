import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../entity/json_read.dart';
import '../network/next_page_parser.dart';
import '../network/pixiv_client_identity.dart';
import '../network/http_client_providers.dart';
import '../network/pixiv_http_client.dart';
import 'bookmark_models.dart';

/// Bookmark add/delete/detail/tag-list against the Pixiv app API.
///
/// Endpoints (stable app-api contract, verified live during device
/// acceptance):
/// - POST /v2/illust/bookmark/add   body: illust_id, restrict, tags[]
/// - POST /v1/illust/bookmark/delete body: illust_id
/// - POST /v2/novel/bookmark/add    body: novel_id, restrict, tags[]
/// - POST /v1/novel/bookmark/delete body: novel_id
/// - GET  /v2/{illust,novel}/bookmark/detail
/// - GET  /v1/user/bookmark-tags/{illust,novel}
///
/// `tags[]` is sent as a single space-joined field value (the server also
/// accepts the field repeated; our form body is a `Map<String, String>`).
class BookmarkRepository {
  BookmarkRepository(this._client);

  final PixivHttpClient _client;

  Future<void> addIllust(
    int id,
    BookmarkRestrict restrict, {
    List<String>? tags,
    CancelToken? cancelToken,
  }) => _add(
    id,
    'illust_id',
    '/v2/illust/bookmark/add',
    restrict,
    tags,
    cancelToken,
  );

  Future<void> deleteIllust(int id, {CancelToken? cancelToken}) =>
      _delete(id, 'illust_id', '/v1/illust/bookmark/delete', cancelToken);

  Future<void> addNovel(
    int id,
    BookmarkRestrict restrict, {
    List<String>? tags,
    CancelToken? cancelToken,
  }) => _add(
    id,
    'novel_id',
    '/v2/novel/bookmark/add',
    restrict,
    tags,
    cancelToken,
  );

  Future<void> deleteNovel(int id, {CancelToken? cancelToken}) =>
      _delete(id, 'novel_id', '/v1/novel/bookmark/delete', cancelToken);

  /// Confirmed bookmark state incl. tags, for the edit-sheet prefill.
  Future<BookmarkDetail> fetchDetail(
    BookmarkKey key, {
    CancelToken? cancelToken,
  }) async {
    final (path, idField) = switch (key.type) {
      BookmarkEntityType.illust => ('/v2/illust/bookmark/detail', 'illust_id'),
      BookmarkEntityType.novel => ('/v2/novel/bookmark/detail', 'novel_id'),
    };
    final json = await _client.getJson(
      PixivClientIdentity.appApiBase.replace(
        path: path,
        queryParameters: {idField: '${key.id}'},
      ),
      cancelToken: cancelToken,
    );
    return _parseDetail(json);
  }

  /// The user's own bookmark tag collection, paged via `next_url`.
  Future<UserBookmarkTagPage> fetchUserTags(
    int userId, {
    required BookmarkEntityType entityType,
    required BookmarkRestrict restrict,
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    final (:path, :query) = _tagsSpec(userId, entityType, restrict);
    return _client.getParsed(
      NextPageParser.resolvePage(
        path: path,
        query: query,
        identity: query,
        cursor: cursor,
        feedLabel: 'the active tag list',
      ).toAppApiUri(),
      _parseTagPage,
      cancelToken: cancelToken,
    );
  }

  bool validateUserTagsCursor(
    int userId, {
    required BookmarkEntityType entityType,
    required BookmarkRestrict restrict,
    required String cursor,
  }) {
    final (:path, :query) = _tagsSpec(userId, entityType, restrict);
    return NextPageParser.isValidCursor(
      path: path,
      identity: query,
      cursor: cursor,
    );
  }

  static ({String path, Map<String, String> query}) _tagsSpec(
    int userId,
    BookmarkEntityType entityType,
    BookmarkRestrict restrict,
  ) => (
    path: switch (entityType) {
      BookmarkEntityType.illust => '/v1/user/bookmark-tags/illust',
      BookmarkEntityType.novel => '/v1/user/bookmark-tags/novel',
    },
    query: {'user_id': '$userId', 'restrict': bookmarkRestrictWire(restrict)},
  );

  Future<void> _add(
    int id,
    String idField,
    String path,
    BookmarkRestrict restrict,
    List<String>? tags,
    CancelToken? cancelToken,
  ) async {
    _client.ensurePostSuccess(
      await _client.post(
        PixivClientIdentity.appApiBase.replace(path: path),
        body: {
          idField: '$id',
          'restrict': bookmarkRestrictWire(restrict),
          if (tags != null && tags.isNotEmpty) 'tags[]': tags.join(' '),
        },
        cancelToken: cancelToken,
        // C2: an explicit auth rejection (401 / 400 invalid_grant) refreshes
        // the credential and replays this operation exactly once; timeouts
        // and unknown outcomes never replay.
        allowAuthReplay: true,
      ),
    );
  }

  Future<void> _delete(
    int id,
    String idField,
    String path,
    CancelToken? cancelToken,
  ) async {
    _client.ensurePostSuccess(
      await _client.post(
        PixivClientIdentity.appApiBase.replace(path: path),
        body: {idField: '$id'},
        cancelToken: cancelToken,
        allowAuthReplay: true,
      ),
    );
  }

  BookmarkDetail _parseDetail(Map<String, dynamic> json) {
    final detail = readMap(json['bookmark_detail']);
    final restrict = switch (readOptionalString(detail['restrict'])) {
      'private' => BookmarkRestrict.private,
      'public' => BookmarkRestrict.public,
      _ => null,
    };
    final rawTags = detail['tags'];
    return BookmarkDetail(
      isBookmarked: detail['is_bookmarked'] == true,
      restrict: restrict,
      tags: [
        if (rawTags is List)
          for (final item in rawTags)
            if (readMap(item) case final tag when tag.isNotEmpty)
              BookmarkTagFacet(
                name: readOptionalString(tag['name']) ?? '',
                isRegistered: tag['is_registered'] == true,
              ),
      ]..removeWhere((tag) => tag.name.isEmpty),
    );
  }

  static UserBookmarkTagPage _parseTagPage(Map<String, dynamic> json) {
    final raw = json['bookmark_tags'];
    if (raw is! List) {
      throw const FormatException('bookmark_tags is missing or malformed');
    }
    return UserBookmarkTagPage(
      tags: [
        for (final item in raw)
          if (readMap(item) case final tag when tag.isNotEmpty)
            UserBookmarkTag(
              name: readOptionalString(tag['name']) ?? '',
              count: readNonNegativeIntOrZero(tag['count']),
            ),
      ]..removeWhere((tag) => tag.name.isEmpty),
      nextUrl: readNextUrl(json['next_url']),
    );
  }
}

final bookmarkRepositoryProvider = Provider<BookmarkRepository>((ref) {
  return BookmarkRepository(ref.watch(pixivHttpClientProvider));
});
