import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../illust/illust_snapshot_codec.dart';
import '../network/api_error.dart';
import '../paging/feed_page_helpers.dart';
import '../paging/paged_feed_controller.dart';
import '../user/user_repository.dart';
import '../user/user_store.dart';
import 'profile_models.dart';

/// Paged illustration/manga work feeds. The feed owns only IDs; payloads live
/// in the shared IllustStore.
class _ProfileIllustFeedController extends PagedFeedController {
  _ProfileIllustFeedController(this.key);

  final ProfileFeedKey key;

  @override
  String get feedKey => 'profile:illust:$key';

  @override
  FeedSnapshotCodec? get snapshotCodec => const IllustSnapshotCodec();

  /// C9: the author's own work list is discovery content; bookmarks,
  /// follow lists and fan lists are the user's own collections and stay
  /// unfiltered (the user chose them).
  @override
  bool get localFilterEnabled =>
      key.kind == ProfileFeedKind.work && key.workType != UserWorkType.novel;

  @override
  int get filterMinVisible => 24;

  @override
  Future<FeedPage> fetchPageForContext(FeedRequestContext context) async {
    if (key.workType == UserWorkType.novel) {
      throw const ApiParseError(
        'novel profile feeds are provided by the novel-reader task',
      );
    }
    final repository = ref.read(userRepositoryProvider);
    return fetchIllustFeedPage(ref, () async {
      final page = key.kind == ProfileFeedKind.work
          ? await repository.fetchWorks(
              key.userId,
              type: key.workType,
              cursor: context.cursor,
              cancelToken: context.cancelToken,
            )
          : await repository.fetchBookmarks(
              key.userId,
              restrict: key.restrict,
              tag: key.bookmarkTag,
              cursor: context.cursor,
              cancelToken: context.cancelToken,
            );
      return (illusts: page.illusts, nextUrl: page.nextUrl);
    });
  }

  @override
  String? validateCursor(String? rawCursor) =>
      acceptCursor(rawCursor, (cursor) {
        final repository = ref.read(userRepositoryProvider);
        return key.kind == ProfileFeedKind.work
            ? repository.validateWorksCursor(
                key.userId,
                type: key.workType,
                cursor: cursor,
              )
            : repository.validateBookmarksCursor(
                key.userId,
                restrict: key.restrict,
                tag: key.bookmarkTag,
                cursor: cursor,
              );
      });
}

/// Paged relation feeds. The feed owns only user IDs; previews and detail
/// fields are merged into the shared UserStore.
class _ProfileUserFeedController extends PagedFeedController {
  _ProfileUserFeedController(this.key);

  final ProfileFeedKey key;

  @override
  String get feedKey => 'profile:user:$key';

  UserRelation get _relation => switch (key.kind) {
    ProfileFeedKind.following => UserRelation.following,
    ProfileFeedKind.fans => UserRelation.fans,
    ProfileFeedKind.myPixiv => UserRelation.myPixiv,
    _ => throw StateError('not a user relation feed: $key'),
  };

  @override
  Future<FeedPage> fetchPageForContext(FeedRequestContext context) async {
    final repository = ref.read(userRepositoryProvider);
    final store = ref.read(userStoreProvider.notifier);
    final followRevision = store.followRevisionNow();
    final page = await repository.fetchRelation(
      key.userId,
      relation: _relation,
      restrict: key.restrict,
      cursor: context.cursor,
      cancelToken: context.cancelToken,
    );
    return FeedPage(
      ids: [for (final user in page.users) user.id],
      nextCursor: page.nextUrl,
      commit: (_) =>
          store.mergeAll(page.users, followSnapshotRevision: followRevision),
    );
  }

  @override
  String? validateCursor(String? rawCursor) => acceptCursor(
    rawCursor,
    (cursor) => ref
        .read(userRepositoryProvider)
        .validateRelationCursor(
          key.userId,
          relation: _relation,
          restrict: key.restrict,
          cursor: cursor,
        ),
  );
}

final profileIllustFeedProvider = AsyncNotifierProvider.autoDispose
    .family<_ProfileIllustFeedController, PagedFeedState, ProfileFeedKey>(
      _ProfileIllustFeedController.new,
    );

final profileUserFeedProvider = AsyncNotifierProvider.autoDispose
    .family<_ProfileUserFeedController, PagedFeedState, ProfileFeedKey>(
      _ProfileUserFeedController.new,
    );
