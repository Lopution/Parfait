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
                child: showAllHidden || query.isNotEmpty
                    ? Consumer(
                        builder: (context, ref, _) {
                          final live =
                              ref.watch(
                                provider.select((async) => async.value),
                              ) ??
                              feed;
                          return showAllHidden
                              ? FeedAllHidden(
                                  feed: live,
                                  onLoadMore: () =>
                                      readController().retryLoadMore(),
                                )
                              : ProfileFilteredEmptyState(
                                  hasMore: !live.exhausted,
                                  loadingMore: live.showLoadMoreSpinner,
                                  onLoadMore: () =>
                                      readController().retryLoadMore(),
                                  onClearFilter: onClearLocalFilter,
                                );
                        },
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
        return _ProfileFilterRefillScope(
          provider: provider,
          filterKey: query.isEmpty ? null : '$filterKeyPrefix:$query',
          visibleCount: visible.length,
          loadedCount: feed.ids.length,
          hasMore: !feed.exhausted,
          onLoadMore: () => readController().loadMore(),
          child: scrollHost,
        );
      },
    );
  },
);

class _ProfileFilterRefillScope extends ConsumerWidget {
  const _ProfileFilterRefillScope({
    required this.provider,
    required this.filterKey,
    required this.visibleCount,
    required this.loadedCount,
    required this.hasMore,
    required this.onLoadMore,
    required this.child,
  });

  final ProviderListenable<AsyncValue<PagedFeedState>> provider;
  final String? filterKey;
  final int visibleCount;
  final int loadedCount;
  final bool hasMore;
  final Future<void> Function() onLoadMore;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = filterKey;
    final tail = key != null && key.isNotEmpty
        ? ref.watch(
            provider.select((async) {
              final f = async.value;
              return (
                loadingMore: f?.showLoadMoreSpinner ?? false,
                hasLoadMoreError: f?.showLoadMoreError ?? false,
              );
            }),
          )
        : (loadingMore: false, hasLoadMoreError: false);
    return ProfileFilterRefillRunner(
      filterKey: key,
      visibleCount: visibleCount,
      loadedCount: loadedCount,
      hasMore: hasMore,
      loadingMore: tail.loadingMore,
      hasLoadMoreError: tail.hasLoadMoreError,
      onLoadMore: onLoadMore,
      child: child,
    );
  }
}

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
