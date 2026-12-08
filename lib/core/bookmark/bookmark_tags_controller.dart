import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/account_store.dart';
import '../errors/no_retry.dart';
import '../paging/feed_page_helpers.dart';
import 'bookmark_models.dart';
import 'bookmark_repository.dart';

/// Query identity for the user's bookmark tag list: entity type + visibility.
typedef BookmarkTagQuery = (BookmarkEntityType, BookmarkRestrict);

@immutable
class UserBookmarkTagsState extends PagedListState<UserBookmarkTag> {
  const UserBookmarkTagsState({
    required List<UserBookmarkTag> tags,
    super.nextUrl,
    super.loadingMore,
    super.loadMoreError,
  }) : super(items: tags);

  List<UserBookmarkTag> get tags => items;
}

/// Paged list of the signed-in user's bookmark tags.
class _UserBookmarkTagsController
    extends AccountPagedListNotifier<UserBookmarkTagsState, UserBookmarkTag> {
  _UserBookmarkTagsController(this.query);

  final BookmarkTagQuery query;

  @override
  UserBookmarkTagsState buildState(
    List<UserBookmarkTag> items, {
    String? nextUrl,
    bool loadingMore = false,
    Object? loadMoreError,
  }) => UserBookmarkTagsState(
    tags: items,
    nextUrl: nextUrl,
    loadingMore: loadingMore,
    loadMoreError: loadMoreError,
  );

  @override
  Future<({List<UserBookmarkTag> items, String? nextUrl})> fetchPage(
    int userId,
    String? cursor,
    AccountClaim claim,
  ) async {
    final page = await ref
        .read(bookmarkRepositoryProvider)
        .fetchUserTags(
          userId,
          entityType: query.$1,
          restrict: query.$2,
          cursor: cursor,
        );
    return (items: page.tags, nextUrl: page.nextUrl);
  }
}

final userBookmarkTagsProvider = AsyncNotifierProvider.autoDispose
    .family<
      _UserBookmarkTagsController,
      UserBookmarkTagsState,
      BookmarkTagQuery
    >(_UserBookmarkTagsController.new, retry: noRetry);
