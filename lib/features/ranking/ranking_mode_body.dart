import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../app/widgets/feed/feed_states.dart';
import '../../core/paging/paged_feed_controller.dart';
import '../../core/ranking/ranking_category.dart';
import '../../l10n/context.dart';
import 'ranking_tabs.dart';

/// Shared [RankingBodyBuilder] factory for illust and novel ranking pages.
RankingBodyBuilder<M> rankingModeBodyBuilder<M extends RankingCategory>({
  required ({
    ProviderListenable<AsyncValue<PagedFeedState>> provider,
    PagedFeedController Function(WidgetRef ref) controller,
  })
  Function(M mode, DateTime? date)
  resolveFeed,
  required String storagePrefix,
  required WidgetBuilder loadingBuilder,
  required List<Widget> Function(
    BuildContext context,
    WidgetRef ref,
    PagedFeedState feed,
    String listId,
    PagedFeedController Function() readController,
  )
  sliversBuilder,
  bool selectable = false,
  bool bottomNavSpacer = false,
}) => (mode, date, scrollController) {
  final resolved = resolveFeed(mode, date);
  return Consumer(
    builder: (context, ref, _) {
      PagedFeedController readController() => resolved.controller(ref);
      final listId = rankingListId(mode, date);
      final l10n = context.l10n;
      return PagedFeedView(
        provider: resolved.provider,
        controller: readController,
        errorTitle: rankingLoadFailedTitle(context, mode),
        retryLabel: l10n.retry,
        checkAllHidden: true,
        loadingBuilder: loadingBuilder,
        emptyBuilder: (context, _) =>
            rankingEmpty(context, mode, () => readController().refresh()),
        dataBuilder: (context, ref, feed) => PagedFeedScrollHost(
          itemCount: feed.ids.length,
          scrollController: scrollController,
          scrollKey: PageStorageKey('$storagePrefix-$listId'),
          restorationId: '$storagePrefix-$listId',
          selectable: selectable,
          bottomNavSpacer: bottomNavSpacer,
          onRefresh: () => readController().refresh(),
          onLoadMore: () => readController().loadMore(),
          slivers: sliversBuilder(context, ref, feed, listId, readController),
          tail: ProviderFeedTail(
            provider: resolved.provider,
            onRetry: () => readController().retryLoadMore(),
            errorTitle: l10n.rankingLoadMoreFailed,
            retryLabel: l10n.retry,
          ),
        ),
      );
    },
  );
};
