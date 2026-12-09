import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/next_page_parser.dart';
import '../paging/feed_page_helpers.dart';
import '../paging/paged_feed_controller.dart';
import '../ranking/ranking_feed_controller_base.dart';
import 'illust_snapshot_codec.dart';
import 'ranking_repository.dart';

/// A ranking list: the mode and, for a past ranking, its date (null is
/// the latest).
typedef RankingFeedKey = ({RankingMode mode, DateTime? date});

/// One independent cursor/state machine per ranking mode and date.
class _RankingFeedController extends RankingFeedControllerBase<RankingMode> {
  _RankingFeedController(RankingFeedKey key) : super(key.mode, key.date);

  @override
  String get feedKeyPrefix => 'ranking';

  @override
  FeedSnapshotCodec get latestSnapshotCodec => const IllustSnapshotCodec();

  @override
  Future<FeedPage> fetchPageForContext(FeedRequestContext context) =>
      fetchIllustFeedPage(ref, () async {
        final page = await ref
            .read(rankingRepositoryProvider)
            .fetchPage(
              mode,
              context.cursor,
              date: date,
              cancelToken: context.cancelToken,
            );
        return (illusts: page.illusts, nextUrl: page.nextUrl);
      });

  @override
  String? validateCursor(String? rawCursor) =>
      acceptCursor(rawCursor, (cursor) {
        try {
          final request = NextPageParser.parse(cursor);
          if (request == null) return false;
          RankingRepository.validateModeCursor(request, mode, date: date);
          return true;
        } on NextPageParseError {
          return false;
        }
      });
}

final rankingFeedControllerProvider =
    AsyncNotifierProvider.family<
      _RankingFeedController,
      PagedFeedState,
      RankingFeedKey
    >(_RankingFeedController.new);
