import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../paging/feed_page_helpers.dart';
import '../paging/paged_feed_controller.dart';
import '../ranking/ranking_feed_controller_base.dart';
import 'novel_repository.dart';
import 'novel_snapshot_codec.dart';

/// A novel ranking list: the mode and, for a past ranking, its date (null
/// is the latest).
typedef NovelRankingFeedKey = ({NovelRankingMode mode, DateTime? date});

/// One independent cursor/state machine per novel ranking mode and date.
class _NovelRankingFeedController
    extends RankingFeedControllerBase<NovelRankingMode> {
  _NovelRankingFeedController(NovelRankingFeedKey key)
    : super(key.mode, key.date);

  @override
  String get feedKeyPrefix => 'novel-ranking';

  @override
  FeedSnapshotCodec get latestSnapshotCodec => const NovelSnapshotCodec();

  @override
  bool get novelIds => true;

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
