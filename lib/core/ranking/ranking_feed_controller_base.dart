import '../network/api_date.dart';
import '../paging/paged_feed_controller.dart';
import 'ranking_category.dart';

/// Shared state-machine configuration for illust and novel ranking feeds.
abstract class RankingFeedControllerBase<M extends RankingCategory>
    extends PagedFeedController {
  RankingFeedControllerBase(this.mode, this.date);

  final M mode;
  final DateTime? date;

  String get feedKeyPrefix;

  /// Cold-start snapshot codec used only for the latest ranking (`date == null`).
  FeedSnapshotCodec get latestSnapshotCodec;

  @override
  String get feedKey => switch (date) {
    null => '$feedKeyPrefix:${mode.apiValue}',
    final day => '$feedKeyPrefix:${mode.apiValue}@${formatApiDate(day)}',
  };

  /// Only the latest ranking is a cold-start snapshot: a past date must
  /// never overwrite it.
  @override
  FeedSnapshotCodec? get snapshotCodec =>
      date == null ? latestSnapshotCodec : null;

  /// C9: ranking is discovery content.
  @override
  bool get localFilterEnabled => true;

  @override
  int get filterMinVisible => 24;
}
