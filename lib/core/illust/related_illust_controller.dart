import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../paging/feed_page_helpers.dart';
import '../paging/paged_feed_controller.dart';
import 'illust_snapshot_codec.dart';
import 'related_illust_repository.dart';

/// Paginated related-illustrations state, one per source work.
///
/// Uses the same PagedFeedController machinery as the feed pages: the ids
/// live in this controller, the payloads merge into the shared illust store
/// through the generation commit.
class _RelatedIllustController extends PagedFeedController {
  _RelatedIllustController(this.illustId);

  final int illustId;

  @override
  String get feedKey => 'related:$illustId';

  @override
  FeedSnapshotCodec? get snapshotCodec => const IllustSnapshotCodec();

  /// C9: related works are discovery content.
  @override
  bool get localFilterEnabled => true;

  @override
  int get filterMinVisible => 24;

  @override
  Future<FeedPage> fetchPageForContext(FeedRequestContext context) =>
      fetchIllustFeedPage(ref, () async {
        final page = await ref
            .read(relatedIllustRepositoryProvider)
            .fetchPage(
              illustId,
              cursor: context.cursor,
              cancelToken: context.cancelToken,
            );
        return (illusts: page.illusts, nextUrl: page.nextUrl);
      });

  @override
  String? validateCursor(String? rawCursor) => acceptParsedCursor(rawCursor);
}

final relatedIllustControllerProvider = AsyncNotifierProvider.autoDispose
    .family<_RelatedIllustController, PagedFeedState, int>(
      _RelatedIllustController.new,
    );

/// Overridable in tests; the default wired through the shared client.
