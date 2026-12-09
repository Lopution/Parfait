import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../entity/illust_entity.dart';
import '../network/api_error.dart';
import '../network/next_page_parser.dart';
import '../network/pixiv_client_identity.dart';
import '../network/http_client_providers.dart';
import '../network/pixiv_http_client.dart';
import 'user_entity.dart';
import '../entity/json_read.dart';

enum UserWorkType { illust, manga, novel }

String _userWorkTypeWire(UserWorkType type) {
  switch (type) {
    case UserWorkType.illust:
      return 'illust';
    case UserWorkType.manga:
      return 'manga';
    case UserWorkType.novel:
      return 'novel';
  }
}

enum UserRelation { following, fans, myPixiv }

class UserRelationPage {
  const UserRelationPage({
    required this.users,
    required this.nextUrl,
    this.previewIllusts = const {},
  });

  final List<UserEntity> users;
  final String? nextUrl;

  /// User id → up to [UserRelationPage.previewLimit] of their works, for
  /// pages that ask the repository for previews (recommended users).
  final Map<int, List<IllustEntity>> previewIllusts;

  static const previewLimit = 3;
}

class UserIllustPage {
  const UserIllustPage({required this.illusts, required this.nextUrl});

  final List<IllustEntity> illusts;
  final String? nextUrl;
}

abstract interface class UserRepository {
  Future<UserEntity> fetchDetail(int userId, {CancelToken? cancelToken});

  /// Recommended users (`/v1/user/recommended`), paged via `next_url`.
  Future<UserRelationPage> fetchRecommended({
    String? cursor,
    CancelToken? cancelToken,
  });

  bool validateRecommendedCursor({required String cursor});

  Future<UserIllustPage> fetchWorks(
    int userId, {
    required UserWorkType type,
    String? cursor,
    CancelToken? cancelToken,
  });

  Future<UserIllustPage> fetchBookmarks(
    int userId, {
    required UserRestrict restrict,
    String? tag,
    String? cursor,
    CancelToken? cancelToken,
  });

  bool validateWorksCursor(
    int userId, {
    required UserWorkType type,
    required String cursor,
  });

  bool validateBookmarksCursor(
    int userId, {
    required UserRestrict restrict,
    String? tag,
    required String cursor,
  });

  Future<UserRelationPage> fetchRelation(
    int userId, {
    required UserRelation relation,
    UserRestrict restrict = UserRestrict.public,
    String? cursor,
    CancelToken? cancelToken,
  });

  bool validateRelationCursor(
    int userId, {
    required UserRelation relation,
    required UserRestrict restrict,
    required String cursor,
  });
}

/// Read-only user/profile API boundary. It owns response normalization and
/// next-page validation; controllers only receive typed pages.
class _PixivUserRepository implements UserRepository {
  _PixivUserRepository(this._client);

  final PixivHttpClient _client;

  static const _detailPath = '/v1/user/detail';

  @override
  Future<UserEntity> fetchDetail(int userId, {CancelToken? cancelToken}) async {
    try {
      final json = await _client.getJson(
        PixivClientIdentity.appApiBase.replace(
          path: _detailPath,
          queryParameters: {'filter': 'for_android', 'user_id': '$userId'},
        ),
        cancelToken: cancelToken,
      );
      return UserEntity.fromDetailJson(json);
    } on FormatException catch (error) {
      throw ApiParseError(error);
    }
  }

  @override
  Future<UserRelationPage> fetchRecommended({
    String? cursor,
    CancelToken? cancelToken,
  }) async => _client.getParsed(
    NextPageParser.resolvePage(
      path: '/v1/user/recommended',
      query: const {'filter': 'for_ios'},
      identity: const {'filter': 'for_ios'},
      cursor: cursor,
      feedLabel: 'the active profile feed',
    ).toAppApiUri(),
    _parseUserPageWithPreviews,
    cancelToken: cancelToken,
  );

  @override
  bool validateRecommendedCursor({required String cursor}) =>
      NextPageParser.isValidCursor(
        path: '/v1/user/recommended',
        identity: const {'filter': 'for_ios'},
        cursor: cursor,
      );

  @override
  Future<UserIllustPage> fetchWorks(
    int userId, {
    required UserWorkType type,
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    if (type == UserWorkType.novel) {
      throw const ApiParseError(
        'novel profile feeds are provided by the novel-reader task',
      );
    }
    final query = _worksQuery(userId, type);
    return _client.getParsed(
      NextPageParser.resolvePage(
        path: '/v1/user/illusts',
        query: query,
        identity: query,
        cursor: cursor,
        feedLabel: 'the active profile feed',
      ).toAppApiUri(),
      _parseIllustPage,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<UserIllustPage> fetchBookmarks(
    int userId, {
    required UserRestrict restrict,
    String? tag,
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    final query = _bookmarksQuery(userId, restrict, tag);
    return _client.getParsed(
      NextPageParser.resolvePage(
        path: '/v1/user/bookmarks/illust',
        query: query,
        identity: query,
        cursor: cursor,
        feedLabel: 'the active profile feed',
      ).toAppApiUri(),
      _parseIllustPage,
      cancelToken: cancelToken,
    );
  }

  @override
  bool validateWorksCursor(
    int userId, {
    required UserWorkType type,
    required String cursor,
  }) =>
      type != UserWorkType.novel &&
      NextPageParser.isValidCursor(
        path: '/v1/user/illusts',
        identity: _worksQuery(userId, type),
        cursor: cursor,
      );

  @override
  bool validateBookmarksCursor(
    int userId, {
    required UserRestrict restrict,
    String? tag,
    required String cursor,
  }) => NextPageParser.isValidCursor(
    path: '/v1/user/bookmarks/illust',
    identity: _bookmarksQuery(userId, restrict, tag),
    cursor: cursor,
  );

  @override
  Future<UserRelationPage> fetchRelation(
    int userId, {
    required UserRelation relation,
    UserRestrict restrict = UserRestrict.public,
    String? cursor,
    CancelToken? cancelToken,
  }) async {
    final (:path, :query) = _relationSpec(userId, relation, restrict);
    return _client.getParsed(
      NextPageParser.resolvePage(
        path: path,
        query: query,
        identity: query,
        cursor: cursor,
        feedLabel: 'the active profile feed',
      ).toAppApiUri(),
      parseUserPreviewPage,
      cancelToken: cancelToken,
    );
  }

  @override
  bool validateRelationCursor(
    int userId, {
    required UserRelation relation,
    required UserRestrict restrict,
    required String cursor,
  }) {
    final (:path, :query) = _relationSpec(userId, relation, restrict);
    return NextPageParser.isValidCursor(
      path: path,
      identity: query,
      cursor: cursor,
    );
  }

  static Map<String, String> _worksQuery(int userId, UserWorkType type) => {
    'filter': 'for_android',
    'user_id': '$userId',
    'type': _userWorkTypeWire(type),
  };

  static Map<String, String> _bookmarksQuery(
    int userId,
    UserRestrict restrict,
    String? tag,
  ) => {
    'user_id': '$userId',
    'restrict': restrict.wireValue,
    if (tag != null && tag.isNotEmpty) 'tag': tag,
  };

  static ({String path, Map<String, String> query}) _relationSpec(
    int userId,
    UserRelation relation,
    UserRestrict restrict,
  ) => (
    path: switch (relation) {
      UserRelation.following => '/v1/user/following',
      UserRelation.fans => '/v1/user/follower',
      UserRelation.myPixiv => '/v1/user/mypixiv',
    },
    query: {
      'filter': 'for_android',
      'user_id': '$userId',
      if (relation == UserRelation.following) 'restrict': restrict.wireValue,
    },
  );

  static UserIllustPage _parseIllustPage(Map<String, dynamic> json) {
    final page = IllustEntity.parsePage(json);
    return UserIllustPage(illusts: page.illusts, nextUrl: page.nextUrl);
  }

  static UserRelationPage _parseUserPageWithPreviews(
    Map<String, dynamic> json,
  ) => parseUserPreviewPage(json, withPreviews: true);
}

/// Parses a `user_previews` page payload. [withPreviews] also parses each
/// user's preview works; plain relation lists leave it off so a malformed
/// preview never breaks them. Top-level for `DataWorker` isolate safety.
UserRelationPage parseUserPreviewPage(
  Map<String, dynamic> json, {
  bool withPreviews = false,
}) {
  final raw = json['user_previews'];
  if (raw is! List) {
    throw const FormatException('user_previews is missing or malformed');
  }
  final users = <UserEntity>[];
  final previews = <int, List<IllustEntity>>{};
  for (final item in raw) {
    if (item is! Map<String, dynamic>) {
      throw const FormatException('user_previews contains a non-object');
    }
    final user = UserEntity.fromPreviewJson(item);
    users.add(user);
    if (withPreviews) previews[user.id] = parseUserPreviewIllusts(item);
  }
  return UserRelationPage(
    users: users,
    nextUrl: readNextUrl(json['next_url']),
    previewIllusts: previews,
  );
}

/// Up to [UserRelationPage.previewLimit] of the works in one
/// `user_previews` entry. Throws [FormatException] on a malformed list.
List<IllustEntity> parseUserPreviewIllusts(Map<String, dynamic> preview) {
  final raw = preview['illusts'];
  if (raw == null) return const [];
  if (raw is! List) {
    throw const FormatException('user_previews.illusts is not a list');
  }
  return [
    for (final item in raw.take(UserRelationPage.previewLimit))
      if (item is Map<String, dynamic>)
        IllustEntity.fromJson(item)
      else
        throw const FormatException('user_previews.illusts has a non-object'),
  ];
}

enum UserRestrict { public, private }

extension UserRestrictWire on UserRestrict {
  String get wireValue => this == UserRestrict.private ? 'private' : 'public';
}

final userRepositoryProvider = Provider<UserRepository>((ref) {
  return _PixivUserRepository(ref.watch(pixivHttpClientProvider));
});
