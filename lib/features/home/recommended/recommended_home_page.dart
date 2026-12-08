import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/icons/app_icons.dart';
import '../../../app/layout/card_columns.dart';
import '../../../app/navigation/route_facade.dart';
import '../../../app/theme/func_semantic_tokens.dart';
import '../../../app/ui/ui.dart';
import '../../../app/widgets/app_top_bar.dart';
import '../../../app/widgets/author_summary.dart';
import '../../../app/widgets/feed/desktop_gallery_controls.dart';
import '../../../app/widgets/feed/desktop_inspectable_gallery.dart';
import '../../../app/widgets/feed/feed_grid.dart';
import '../../../app/widgets/feed/feed_states.dart';
import '../../../app/widgets/feed/illust_card.dart';
import '../../../app/widgets/novel_entry.dart';
import '../../../app/widgets/page_header.dart';
import '../../../app/widgets/skeleton/illust_grid_skeleton.dart';
import '../../../app/widgets/skeleton/list_skeletons.dart';
import '../../../app/widgets/tab_swipe_switcher.dart';
import '../../../app/widgets/user_preview_row.dart';
import '../../../core/entity/illust_store.dart';
import '../../../core/entity/stored_entities.dart';
import '../../../core/illust/recommended_feed_controller.dart';
import '../../../core/illust/recommended_repository.dart';
import '../../../core/navigation/home_destination.dart';
import '../../../core/novel/novel_store.dart';
import '../../../core/paging/paged_feed_controller.dart';
import '../../../core/recommendation/recommendation_models.dart';
import '../../../core/recommendation/recommendation_providers.dart';
import '../../../core/settings/settings_controller.dart';
import '../../../core/user/user_store.dart';
import '../../../l10n/context.dart';
import '../../../l10n/lookup.dart';

String _recommendedText(BuildContext context, String key) {
  return l10nLookup(context.l10n, key);
}

String _recommendedLabelKey(RecommendedContentType type) => switch (type) {
  RecommendedContentType.illust => 'recommendedIllust',
  RecommendedContentType.manga => 'recommendedManga',
  RecommendedContentType.novel => 'recommendedNovel',
  RecommendedContentType.user => 'recommendedUser',
};

/// Home recommended tab with the beta56 content selector:
/// 插画 / 漫画 / 小说 / 用户. The active type is route-durable
/// (`/recommended?type=`): [initialType] seeds the controller and tab
/// changes echo back through [onTypeChanged]. Each type keeps its own
/// cursor/scroll state via the TabSlideStack, so switching back does not
/// refetch.
/// Grid padding shared by the feed sliver and its first-load skeleton.
const _gridPadding = IllustFeedGrid.defaultPadding;

class RecommendedHomePage extends ConsumerStatefulWidget {
  const RecommendedHomePage({
    super.key,
    this.initialType = RecommendedContentType.illust,
    this.onTypeChanged,
  });

  final RecommendedContentType initialType;
  final ValueChanged<RecommendedContentType>? onTypeChanged;

  @override
  ConsumerState<RecommendedHomePage> createState() =>
      _RecommendedHomePageState();
}

class _RecommendedHomePageState extends ConsumerState<RecommendedHomePage>
    with
        SingleTickerProviderStateMixin,
        ManagedTabsMixin<RecommendedHomePage, RecommendedContentType> {
  static const _types = RecommendedContentType.values;

  @override
  List<RecommendedContentType> get tabKeys => _types;

  @override
  RecommendedContentType get initialTabKey => widget.initialType;

  @override
  bool get listenBranchReTap => true;

  @override
  void didUpdateWidget(RecommendedHomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialType != oldWidget.initialType) {
      syncExternalTab(widget.initialType);
    }
  }

  @override
  void onTabSelected(RecommendedContentType key) =>
      widget.onTypeChanged?.call(key);

  @override
  Widget build(BuildContext context) {
    final active = activeTabKey;
    final showGalleryControls =
        active == RecommendedContentType.illust ||
        active == RecommendedContentType.manga;
    final labels = [
      for (final value in _types)
        _recommendedText(context, _recommendedLabelKey(value)),
    ];
    final tabBody = buildManagedTabSwipeBody(
      bodyBuilder: (type, scrollController) => _RecommendedFeedView(
        key: ValueKey(type),
        type: type,
        scrollController: scrollController,
      ),
    );

    return bindPrimaryScroll(
      controller: scrollControllerFor(active),
      child: ParfaitScaffold(
        resizeToAvoidBottomInset: false,
        appBar: AppTopBar(
          titleSpacing: 0,
          actions: [
            DesktopGalleryControls(visible: showGalleryControls),
            const _OffBarSearchAction(),
            const HeaderRefresh(),
            const HeaderSearch(),
          ],
          title: ParfaitTabBar(
            controller: tabController,
            onTap: handleTabBarTap,
            labels: labels,
          ),
        ),
        body: DesktopInspectableGallery(
          active: showGalleryControls,
          scopeKey: active,
          child: tabBody,
        ),
      ),
    );
  }
}

/// One keyed recommended feed body. Watches [recommendedFeedProvider] and
/// renders the right card shape for the type.
class _RecommendedFeedView extends ConsumerWidget {
  const _RecommendedFeedView({
    super.key,
    required this.type,
    required this.scrollController,
  });

  final RecommendedContentType type;
  final ScrollController scrollController;

  Widget _initialSkeleton(BuildContext context) => switch (type) {
    RecommendedContentType.novel => NovelListSkeleton(
      label: context.l10n.contentLoading,
    ),
    RecommendedContentType.user => UserListSkeleton(
      label: context.l10n.contentLoading,
    ),
    RecommendedContentType.illust ||
    RecommendedContentType.manga => IllustGridSkeleton(
      label: context.l10n.contentLoading,
      padding: _gridPadding,
    ),
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = (type: type);
    final provider = recommendedFeedProvider(key);
    controller() => ref.read(provider.notifier);
    final l10n = context.l10n;
    return PagedFeedView(
      provider: provider,
      controller: controller,
      errorTitle: l10n.recommendedLoadFailed,
      retryLabel: l10n.retry,
      onAsyncErrorRetry: () => ref.invalidate(provider),
      // User recommendations are not filtered: an empty page there is
      // not the filters' doing.
      checkAllHidden: true,
      requireLocalFilterForAllHidden: true,
      refreshErrorAction: l10n.recommendedRefreshFailed,
      loadingBuilder: _initialSkeleton,
      emptyBuilder: (context, _) => FeedEmpty(
        title: l10n.recommendedEmpty,
        retryLabel: l10n.refresh,
        onRefresh: () => controller().refresh(),
      ),
      dataBuilder: (context, ref, feed) {
        final isIllust =
            type == RecommendedContentType.illust ||
            type == RecommendedContentType.manga;
        return PagedFeedScrollHost(
          itemCount: feed.ids.length,
          scrollController: scrollController,
          scrollKey: PageStorageKey('recommended-${type.name}'),
          restorationId: 'recommended-${type.name}',
          selectable: isIllust,
          bottomNavSpacer: true,
          onRefresh: () => controller().refresh(),
          onLoadMore: () => controller().loadMore(),
          slivers: [
            switch (type) {
              RecommendedContentType.illust || RecommendedContentType.manga =>
                _illustSliver(ref, feed, () => controller().loadMore()),
              RecommendedContentType.novel => _novelSliver(ref, feed),
              RecommendedContentType.user => _userSliver(ref, feed),
            },
          ],
          tail: ProviderFeedTail(
            provider: provider,
            onRetry: () => controller().retryLoadMore(),
            endMessage: l10n.recommendedEnd,
            retryLabel: l10n.retry,
          ),
        );
      },
    );
  }

  Widget _illustSliver(
    WidgetRef ref,
    PagedFeedState feed,
    VoidCallback onLoadMore,
  ) {
    final store = ref.watch(illustStoreProvider);
    final personalized =
        ref.watch(recommendationModeProvider) ==
        RecommendationMode.personalized;
    final disliked = personalized
        ? ref.watch(dislikedWorkIdsProvider)
        : const <int>{};
    final visibleIds = disliked.isEmpty
        ? feed.ids
        : [
            for (final id in feed.ids)
              if (!disliked.contains(id)) id,
          ];
    final entities = store.getAll(visibleIds);
    final heroScope = 'recommended:${type.name}';
    return IllustFeedGrid(
      padding: _gridPadding,
      itemIds: [for (final e in entities) e.id],
      itemCount: entities.length,
      pagerLoadMore: onLoadMore,
      warmTexts: (context, index) =>
          IllustCard.warmTexts(context, entities[index]),
      items: entities,
      itemDeps: heroScope,
      itemBuilder: (context, index) =>
          IllustCard(entity: entities[index], heroScope: heroScope),
    );
  }

  Widget _novelSliver(WidgetRef ref, PagedFeedState feed) {
    final novels = ref
        .watch(
          novelStoreProvider.select((store) => StoredEntities(store, feed.ids)),
        )
        .items;
    return SliverPadding(
      padding: const EdgeInsets.only(top: FuncSpacing.sm),
      sliver: SliverCardList(
        itemCount: novels.length,
        firstId: novels.firstOrNull?.id,
        warmTexts: (context, index) =>
            NovelEntry.warmTexts(context, novels[index]),
        items: novels,
        itemBuilder: (context, index) => KeyedSubtree(
          key: ValueKey(novels[index].id),
          child: NovelEntry.compact(entity: novels[index]),
        ),
      ),
    );
  }

  Widget _userSliver(WidgetRef ref, PagedFeedState feed) {
    final users = ref
        .watch(
          userStoreProvider.select((store) => StoredEntities(store, feed.ids)),
        )
        .items;
    return SliverPadding(
      padding: const EdgeInsets.only(top: FuncSpacing.sm),
      sliver: SliverCardList(
        itemCount: users.length,
        firstId: users.firstOrNull?.id,
        warmTexts: (context, index) => AuthorSummary.warmTexts(
          context,
          name: users[index].name,
          account: UserPreviewRow.handleOf(users[index]),
        ),
        items: users,
        itemBuilder: (context, index) => KeyedSubtree(
          key: ValueKey(users[index].id),
          child: UserPreviewRow(entity: users[index]),
        ),
      ),
    );
  }
}

/// Search's way in when the user took it off the bar.
class _OffBarSearchAction extends ConsumerWidget {
  const _OffBarSearchAction();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The wide header's own search field is the way in there (R7).
    if (PageHeader.isWide(context)) return const SizedBox.shrink();
    final offBar = ref.watch(
      homeArrangementProvider.select(
        (arrangement) => !arrangement.shown.contains(HomeDestination.search),
      ),
    );
    if (!offBar) return const SizedBox.shrink();
    return ParfaitButton.iconCircle(
      tooltip: context.l10n.searchTitle,
      icon: AppIcons.search,
      onPressed: () => openHomeDestination(context, HomeDestination.search),
    );
  }
}
