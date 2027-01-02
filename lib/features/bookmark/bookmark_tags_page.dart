import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/navigation/route_facade.dart';
import '../../app/pull_to_refresh.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../core/bookmark/bookmark_models.dart';
import '../../core/bookmark/bookmark_tags_controller.dart';
import '../../l10n/context.dart';
import '../../app/ui/ui.dart';
import '../../app/layout/content_widths.dart';
import '../../app/layout/deferred_cache_scroll_view.dart';
import '../../app/widgets/feed/load_more_listener.dart';
import '../../app/widgets/page_header.dart';
import '../../app/widgets/smooth_wheel_scroll.dart';
import '../../app/widgets/tab_swipe_switcher.dart';
import '../../app/icons/app_icons.dart';

/// The signed-in user's bookmark tag collection (`/v1/user/bookmark-tags/`)
/// of one [kind] in two tabs, public and private. Tapping a tag opens the
/// filtered bookmarks feed of that kind.
class BookmarkTagsPage extends StatefulWidget {
  const BookmarkTagsPage({
    super.key,
    this.kind = BookmarkEntityType.illust,
    this.initialRestrict = BookmarkRestrict.public,
  });

  final BookmarkEntityType kind;
  final BookmarkRestrict initialRestrict;

  @override
  State<BookmarkTagsPage> createState() => _BookmarkTagsPageState();
}

class _BookmarkTagsPageState extends State<BookmarkTagsPage>
    with
        SingleTickerProviderStateMixin,
        ManagedTabsMixin<BookmarkTagsPage, BookmarkRestrict> {
  static const _restricts = [BookmarkRestrict.public, BookmarkRestrict.private];

  @override
  List<BookmarkRestrict> get tabKeys => _restricts;

  @override
  BookmarkRestrict get initialTabKey => widget.initialRestrict;

  @override
  void didUpdateWidget(covariant BookmarkTagsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialRestrict != widget.initialRestrict) {
      syncExternalTab(widget.initialRestrict);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return bindPrimaryScroll(
      controller: scrollControllerFor(activeTabKey),
      child: ParfaitScaffold(
        appBar: AppTopBar(
          contentWidth: ContentWidths.management,
          title: Text(l10n.bookmarkTags),
          tabsBesideTitle: PageHeader.isWide(context),
          // The lists sit inside the ParfaitTabBarView's page view.
          notificationPredicate: (notification) => notification.depth == 1,
          bottom: ParfaitTabBar(
            controller: tabController,
            labels: [l10n.restrictPublic, l10n.restrictPrivate],
          ),
        ),
        body: wrapTabNotificationScope(
          (_) => ParfaitTabBarView(
            controller: tabController,
            children: [
              for (final restrict in _restricts)
                ContentWidthCap(
                  maxWidth: ContentWidths.management,
                  child: _RestrictTags(
                    kind: widget.kind,
                    restrict: restrict,
                    scrollController: scrollControllerFor(restrict),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One visibility's tags, refreshable and paged. Kept alive in the tab
/// view: its list goes with the page, not when the other tab shows.
class _RestrictTags extends ConsumerStatefulWidget {
  const _RestrictTags({
    required this.kind,
    required this.restrict,
    required this.scrollController,
  });

  final BookmarkEntityType kind;
  final BookmarkRestrict restrict;
  final ScrollController scrollController;

  @override
  ConsumerState<_RestrictTags> createState() => _RestrictTagsState();
}

class _RestrictTagsState extends ConsumerState<_RestrictTags>
    with AutomaticKeepAliveClientMixin<_RestrictTags> {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l10n = context.l10n;
    final restrict = widget.restrict;
    final BookmarkTagQuery query = (widget.kind, restrict);
    final async = ref.watch(userBookmarkTagsProvider(query));
    return PullToRefresh(
      scrollController: widget.scrollController,
      onRefresh: () =>
          ref.read(userBookmarkTagsProvider(query).notifier).refresh(),
      child: async.when(
        loading: () => const Center(child: FeedLoading()),
        error: (error, _) => FeedError(
          title: l10n.bookmarkTagsLoadFailed,
          error: error,
          retryLabel: l10n.retry,
          onRetry: () =>
              ref.read(userBookmarkTagsProvider(query).notifier).refresh(),
        ),
        data: (state) => _TagList(
          query: query,
          state: state,
          restrict: restrict,
          scrollController: widget.scrollController,
        ),
      ),
    );
  }
}

class _TagList extends ConsumerWidget {
  const _TagList({
    required this.query,
    required this.state,
    required this.restrict,
    required this.scrollController,
  });

  final BookmarkTagQuery query;
  final UserBookmarkTagsState state;
  final BookmarkRestrict restrict;
  final ScrollController scrollController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final tags = [
      for (final tag in state.tags)
        if (tag.name != kUncategorizedBookmarkTag) tag,
    ];
    final uncategorizedCount = state.tags
        .where((tag) => tag.name == kUncategorizedBookmarkTag)
        .firstOrNull
        ?.count;
    final uncategorizedTile = ParfaitRow(
      key: const ValueKey('bookmark-tag-uncategorized'),
      leading: const Icon(AppIcons.tag),
      title: Text(l10n.bookmarkTagUncategorized),
      trailing: uncategorizedCount == null ? null : Text('$uncategorizedCount'),
      onTap: () => openBookmarkTagFeed(
        context,
        tag: kUncategorizedBookmarkTag,
        kind: query.$1,
        restrict: restrict,
      ),
    );
    if (tags.isEmpty) {
      return CustomScrollView(
        controller: scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(child: uncategorizedTile),
          SliverFillRemaining(
            hasScrollBody: false,
            child: FeedEmpty(icon: AppIcons.tag, title: l10n.bookmarkTagsEmpty),
          ),
        ],
      );
    }
    return LoadMoreListener(
      itemCount: tags.length + 1,
      onLoadMore: () =>
          ref.read(userBookmarkTagsProvider(query).notifier).loadMore(),
      child: SmoothWheelScroll(
        controller: scrollController,
        basePhysics: const AlwaysScrollableScrollPhysics(),
        builder: (context, controller, physics) =>
            DeferredCacheListView.builder(
              controller: controller,
              physics: physics,
              padding: EdgeInsets.only(
                bottom: MediaQuery.paddingOf(context).bottom,
              ),
              itemCount: tags.length + 2,
              itemBuilder: (context, index) {
                if (index == 0) return uncategorizedTile;
                final tagIndex = index - 1;
                if (tagIndex >= tags.length) {
                  if (state.loadingMore) {
                    return const Padding(
                      padding: EdgeInsets.all(ParfaitSpacing.lg),
                      child: Center(
                        child: ParfaitSpinner(size: 24, strokeWidth: 2),
                      ),
                    );
                  }
                  if (state.loadMoreError != null) {
                    return ParfaitRow(
                      title: Text(l10n.profileLoadMoreFailed),
                      trailing: ParfaitButton.quiet(
                        onPressed: () => ref
                            .read(userBookmarkTagsProvider(query).notifier)
                            .loadMore(),
                        child: Text(l10n.profileRetry),
                      ),
                    );
                  }
                  if (!state.hasMore) {
                    return Padding(
                      padding: const EdgeInsets.all(ParfaitSpacing.lg),
                      child: Center(
                        child: Text(
                          l10n.bookmarkTagsEnd,
                          style: ParfaitTheme.of(context).typography.bodySmall
                              .copyWith(
                                color: ParfaitTheme.colorsOf(context)
                                    .textSecondary,
                              ),
                        ),
                      ),
                    );
                  }
                  return const SizedBox.shrink();
                }
                final tag = tags[tagIndex];
                return ParfaitRow(
                  leading: const Icon(AppIcons.tag),
                  title: Text(tag.name),
                  trailing: Text('${tag.count}'),
                  onTap: () => openBookmarkTagFeed(
                    context,
                    tag: tag.name,
                    kind: query.$1,
                    restrict: restrict,
                  ),
                );
              },
            ),
      ),
    );
  }
}
