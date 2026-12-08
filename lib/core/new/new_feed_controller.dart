/// Independent paged state for the New illustration and novel feeds.
/// [NewFeedController] owns selector/cursor state; repositories parse pages.
/// See `backend/paging.md`.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../illust/illust_snapshot_codec.dart';
import '../novel/novel_snapshot_codec.dart';
import '../paging/feed_page_helpers.dart';
import '../paging/paged_feed_controller.dart';
import 'new_feed_models.dart';
import 'new_feed_repository.dart';

/// One independently lazy-paged New scope/type combination.
class _NewFeedController extends PagedFeedController {
  _NewFeedController(this.key);

  final NewFeedKey key;

  @override
  String get feedKey => 'new:${key.scope.name}:${key.type.name}';

  @override
  FeedSnapshotCodec? get snapshotCodec => switch (key.type) {
    NewFeedType.illust => const IllustSnapshotCodec(),
    NewFeedType.novel => const NovelSnapshotCodec(),
  };

  /// C9: every New scope is discovery content, following included.
  @override
  bool get localFilterEnabled => true;

  @override
  bool get novelIds => key.type == NewFeedType.novel;

  @override
  int get filterMinVisible => 24;

  @override
  Future<FeedPage> fetchPageForContext(FeedRequestContext context) {
    final repository = ref.read(newFeedRepositoryProvider);
    if (key.type == NewFeedType.illust) {
      return fetchIllustFeedPage(ref, () async {
        final page = await repository.fetchIllust(
          key,
          cursor: context.cursor,
          cancelToken: context.cancelToken,
        );
        return (illusts: page.illusts, nextUrl: page.nextUrl);
      });
    }
    return fetchNovelFeedPage(ref, () async {
      final page = await repository.fetchNovel(
        key,
        cursor: context.cursor,
        cancelToken: context.cancelToken,
      );
      return (novels: page.novels, nextUrl: page.nextUrl);
    });
  }

  @override
  String? validateCursor(String? rawCursor) =>
      acceptCursor(rawCursor, (cursor) {
        final repository = ref.read(newFeedRepositoryProvider);
        return key.type == NewFeedType.illust
            ? repository.validateIllustCursor(key, cursor: cursor)
            : repository.validateNovelCursor(key, cursor: cursor);
      });
}

final newFeedProvider =
    AsyncNotifierProvider.family<
      _NewFeedController,
      PagedFeedState,
      NewFeedKey
    >(_NewFeedController.new);
