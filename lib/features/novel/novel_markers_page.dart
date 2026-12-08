import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/icons/app_icons.dart';
import '../../app/layout/card_columns.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/ui/chrome/parfait_scaffold.dart';
import '../../app/ui/controls/parfait_button.dart';
import '../../app/ui/controls/parfait_spinner.dart';
import '../../app/ui/tokens/parfait_spacing.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/errors/error_details.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/novel_entry.dart';
import '../../app/widgets/skeleton/list_skeletons.dart';
import '../../core/entity/stored_entities.dart';
import '../../core/novel/novel_entity.dart';
import '../../core/novel/novel_feed_controller.dart';
import '../../core/novel/novel_store.dart';
import '../../l10n/context.dart';

/// The account's bookmarked novels (Pixiv's markers): each row says where
/// its bookmark is, opens there, and removes or puts back the bookmark.
class NovelMarkersPage extends ConsumerWidget {
  const NovelMarkersPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    controller() => ref.read(markedNovelsFeedProvider.notifier);
    return ParfaitScaffold(
      appBar: AppTopBar(title: Text(l10n.novelMarkers)),
      body: PagedFeedView(
        provider: markedNovelsFeedProvider,
        controller: controller,
        errorTitle: l10n.novelMarkersLoadFailed,
        retryLabel: l10n.retry,
        useBodySnapshot: false,
        listenRefreshError: false,
        loadingBuilder: (_) => NovelListSkeleton(label: l10n.novelLoading),
        dataBuilder: (context, ref, feed) {
          final novels = ref
              .watch(
                novelStoreProvider.select(
                  (store) => StoredEntities(store, feed.ids),
                ),
              )
              .items;
          return PagedFeedScrollHost(
            itemCount: feed.ids.length,
            restorationId: 'novel-markers',
            onRefresh: () => controller().refresh(),
            onLoadMore: () => controller().loadMore(),
            slivers: [
              if (novels.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: FeedEmpty(
                    icon: AppIcons.novelMarkers,
                    title: l10n.novelMarkersEmpty,
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.only(top: FuncSpacing.sm),
                  sliver: SliverCardList(
                    itemCount: novels.length,
                    firstId: novels.first.id,
                    warmTexts: (context, index) =>
                        NovelEntry.warmTexts(context, novels[index]),
                    items: novels,
                    itemBuilder: (context, index) =>
                        _MarkedNovelRow(novel: novels[index]),
                  ),
                ),
            ],
            tail: novels.isEmpty
                ? null
                : FeedTail(
                    feed: feed,
                    onRetry: () => controller().retryLoadMore(),
                    errorTitle: l10n.novelMarkersLoadFailed,
                    retryLabel: l10n.retry,
                  ),
          );
        },
      ),
    );
  }
}

/// A bookmarked novel: where its bookmark is above the title, opening
/// there; the trailing button removes the bookmark, then puts it back at
/// the page it was listed at. The row stays until the list refreshes.
class _MarkedNovelRow extends ConsumerWidget {
  const _MarkedNovelRow({required this.novel});

  final NovelEntity novel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final id = novel.id;
    final listed = ref.watch(
      markedNovelPagesProvider.select((pages) => pages[id]),
    );
    // The reader may have moved it since the list loaded.
    final current = novel.markerPage;
    final page = current ?? listed;
    final pending = ref.watch(
      novelMarkerWritesProvider.select((pending) => pending.contains(id)),
    );
    Future<void> write(int? next) async {
      final failed = deferErrorSnackBar(
        context,
        action: l10n.novelMarkerFailed,
      );
      try {
        await ref.read(novelMarkerWritesProvider.notifier).write(id, next);
      } on Object catch (error, stack) {
        failed(error, stack);
      }
    }

    final Widget toggle = pending
        ? const SizedBox.square(
            dimension: ParfaitSpacing.touchMin,
            child: Center(child: ParfaitSpinner(size: 18, strokeWidth: 2)),
          )
        : ParfaitButton.iconCircle(
            tooltip: current == null
                ? l10n.novelMarkerRestore
                : l10n.novelMarkerDelete,
            highlighted: current != null,
            icon: current != null
                ? AppIcons.watchLaterFilled
                : AppIcons.watchLater,
            onPressed: page == null
                ? null
                : () => unawaited(write(current == null ? page : null)),
          );
    return NovelEntry.regular(
      entity: novel,
      overline: page == null ? null : l10n.novelMarkerAtPage(page),
      trailing: toggle,
      onTap: () => unawaited(openNovel(context, id, atPixivPage: page)),
    );
  }
}
