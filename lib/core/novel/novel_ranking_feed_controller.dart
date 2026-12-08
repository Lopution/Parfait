import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/api_date.dart';
import '../paging/feed_page_helpers.dart';
import '../paging/paged_feed_controller.dart';
import 'novel_repository.dart';
import 'novel_snapshot_codec.dart';

/// A novel ranking list: the mode and, for a past ranking, its date (null
/// is the latest).
typedef NovelRankingFeedKey = ({NovelRankingMode mode, DateTime? date});

/// One independent cursor/state machine per novel ranking mode and date.
class _NovelRankingFeedController extends PagedFeedController {
  _NovelRankingFeedController(NovelRankingFeedKey key)
    : mode = key.mode,
      date = key.date;

  final NovelRankingMode mode;
  final DateTime? date;

  @override
  String get feedKey => switch (date) {
    null => 'novel-ranking:${mode.apiValue}',
    final date => 'novel-ranking:${mode.apiValue}@${formatApiDate(date)}',
  };

  /// Only the latest ranking is a cold-start snapshot: a past date must
  /// never overwrite it.
  @override
  FeedSnapshotCodec? get snapshotCodec =>
      date == null ? const NovelSnapshotCodec() : null;

  /// C9: ranking is discovery content.
  @override
  bool get localFilterEnabled => true;

  @override
  bool get novelIds => true;

  @override
  int get filterMinVisible => 24;

  @override
  Future<FeedPage> fetchPageForContext(FeedRequestContext context) =>
      fetchNovelFeedPage(ref, () async {
        final page = await ref
            .read(novelRepositoryProvider)
            .fetchRanking(
              mode,
              cursor: context.cursor,
              date: date,
              cancelToken: context.cancelToken,
            );
        return (novels: page.novels, nextUrl: page.nextUrl);
      });

  @override
  String? validateCursor(String? rawCursor) => acceptCursor(
    rawCursor,
    (cursor) => ref
        .read(novelRepositoryProvider)
        .validateRankingCursor(mode, cursor: cursor, date: date),
  );
}

final novelRankingFeedProvider =
    AsyncNotifierProvider.family<
      _NovelRankingFeedController,
      PagedFeedState,
      NovelRankingFeedKey
    >(_NovelRankingFeedController.new);
