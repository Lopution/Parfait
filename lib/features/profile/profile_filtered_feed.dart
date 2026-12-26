import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../app/icons/ui_icons.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../core/paging/paged_feed_controller.dart';
import '../../l10n/context.dart';
import 'profile_work_tag_filter.dart';

/// Shared paged + locally-filtered profile feed body (`ProfileIllustFeed` and
/// `ProfileNovelFeed`).
Widget buildProfileFilteredFeed<T>({
  required ProviderListenable<AsyncValue<PagedFeedState>> provider,
  required PagedFeedController Function(WidgetRef ref) controller,
  required WidgetBuilder loadingBuilder,
  required List<T> Function(WidgetRef ref, List<int> ids) loadItems,
  required bool Function(T item, String query) matchesFilter,
  required Widget Function(
    BuildContext context,
    List<T> visibleItems,
    PagedFeedController Function() readController,
  )
  sliverBuilder,
  required Key scrollKey,
  required String restorationId,
  required String filterKeyPrefix,
  String? localFilter,
  VoidCallback? onClearLocalFilter,
  bool isNested = true,
  bool selectable = false,
  bool deferredCache = true,
  bool requireLocalFilterForAllHidden = false,
}) => Consumer(
  builder: (context, ref, _) {
    PagedFeedController readController() => controller(ref);
    final l10n = context.l10n;
    return PagedFeedView(
      provider: provider,
      controller: readController,
      errorTitle: l10n.profileLoadFailed,
      retryLabel: l10n.profileRetry,
      useBodySnapshot: true,
      listenRefreshError: false,
      // dataBuilder hosts FeedAllHidden/ProfileFilteredEmptyState/FeedEmpty
      // inside PagedFeedScrollHost, each owning StateFade.onMount (FEED-14).
      fadeFromLoading: false,
      loadingBuilder: loadingBuilder,
      dataBuilder: (context, ref, feed) {
        final loaded = loadItems(ref, feed.ids);
        final query = localFilter?.trim().toLowerCase() ?? '';
        final visible = query.isEmpty
            ? loaded
            : [
                for (final item in loaded)
                  if (matchesFilter(item, query)) item,
              ];
        final showAllHidden =
            feed.isAllHidden &&
            query.isEmpty &&
            (!requireLocalFilterForAllHidden ||
                readController().localFilterEnabled);
        final scrollHost = PagedFeedScrollHost(
          itemCount: feed.ids.length,
          isNested: isNested,
          selectable: selectable,
          deferredCache: deferredCache,
          scrollKey: scrollKey,
          restorationId: restorationId,
          onRefresh: () => readController().refresh(),
          onLoadMore: () => readController().loadMore(),
          slivers: [
            if (visible.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: showAllHidden
                    ? FeedAllHidden(
                        feed: feed,
                        onLoadMore: () => readController().retryLoadMore(),
                      )
                    : query.isNotEmpty
                    ? ProfileFilteredEmptyState(
                        hasMore: !feed.exhausted,
                        loadingMore: feed.showLoadMoreSpinner,
                        onLoadMore: () => readController().retryLoadMore(),
                        onClearFilter: onClearLocalFilter,
                      )
                    : FeedEmpty(
                        icon: UiIcons.inbox,
                        title: l10n.profileItemsEmpty,
                      ),
              )
            else
              sliverBuilder(context, visible, readController),
          ],
          tail: _KeyboardTailInset(
            child: ProviderFeedTail(
              provider: provider,
              onRetry: () => readController().retryLoadMore(),
              errorTitle: l10n.profileLoadMoreFailed,
              retryLabel: l10n.profileRetry,
            ),
          ),
        );
        if (query.isEmpty) return scrollHost;
        return Consumer(
          builder: (context, ref, child) {
            final tailSlice = ref.watch(
              provider.select((async) {
                final f = async.value;
                return (
                  loadingMore: f?.showLoadMoreSpinner ?? false,
                  hasLoadMoreError: f?.showLoadMoreError ?? false,
                );
              }),
            );
            return ProfileFilterRefillRunner(
              filterKey: '$filterKeyPrefix:$query',
              visibleCount: visible.length,
              loadedCount: feed.ids.length,
              hasMore: !feed.exhausted,
              loadingMore: tailSlice.loadingMore,
              hasLoadMoreError: tailSlice.hasLoadMoreError,
              onLoadMore: () => readController().loadMore(),
              child: child!,
            );
          },
          child: scrollHost,
        );
      },
    );
  },
);

class _KeyboardTailInset extends StatelessWidget {
  const _KeyboardTailInset({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: child,
  );
}

/// Shared title/tag matcher for profile work-tab local filtering.
bool matchesProfileLocalFilter<Tag>(
  String title,
  Iterable<Tag> tags,
  String Function(Tag) nameOf,
  String? Function(Tag) translatedOf,
  String query,
) =>
    title.toLowerCase().contains(query) ||
    tags.any(
      (tag) =>
          nameOf(tag).toLowerCase().contains(query) ||
          (translatedOf(tag)?.toLowerCase().contains(query) ?? false),
    );
