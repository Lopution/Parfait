import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/api_date.dart';
import '../network/next_page_parser.dart';
import '../paging/feed_page_helpers.dart';
import '../paging/paged_feed_controller.dart';
import 'illust_snapshot_codec.dart';
import 'ranking_repository.dart';

/// A ranking list: the mode and, for a past ranking, its date (null is
/// the latest).
typedef RankingFeedKey = ({RankingMode mode, DateTime? date});

/// One independent cursor/state machine per ranking mode and date.
class _RankingFeedController extends PagedFeedController {
  _RankingFeedController(RankingFeedKey key) : mode = key.mode, date = key.date;

  final RankingMode mode;
  final DateTime? date;

  @override
  String get feedKey => switch (date) {
    null => 'ranking:${mode.apiValue}',
    final date => 'ranking:${mode.apiValue}@${formatApiDate(date)}',
  };

  /// Only the latest ranking is a cold-start snapshot: a past date must
  /// never overwrite it.
  @override
  FeedSnapshotCodec? get snapshotCodec =>
      date == null ? const IllustSnapshotCodec() : null;

  /// C9: ranking is discovery content.
  @override
  bool get localFilterEnabled => true;

  @override
  int get filterMinVisible => 24;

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
