import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app/layout/deferred_cache_scroll_view.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/feed/desktop_gallery_controls.dart';
import '../../app/widgets/feed/feed_grid.dart';
import '../../app/widgets/feed/feed_selection.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/widgets/novel_entry.dart';
import '../../app/widgets/user_preview_row.dart';
import '../../app/pull_to_refresh.dart';
import '../../app/window/desktop_command_bar_scope.dart';
import '../../core/entity/illust_store.dart';
import '../../core/entity/stored_entities.dart';
import '../../core/network/api_error.dart';
import '../../core/novel/novel_store.dart';
import '../../core/paging/paged_feed_controller.dart';
import '../../core/search/search_feed_controller.dart';
import '../../core/search/search_models.dart';
import '../../core/settings/settings_controller.dart';
import '../../core/user/user_store.dart';
import '../../app/motion/state_fade.dart';
import '../../app/motion/motion_tokens.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/feed/illust_card.dart';
import '../../app/widgets/settings/persist_settings.dart';
import '../../app/widgets/app_tab_bar.dart';
import '../../app/widgets/home_branch_stack.dart';
import '../../app/widgets/page_header.dart';
import '../../app/widgets/tab_swipe_switcher.dart';
import '../../app/widgets/skeleton/illust_grid_skeleton.dart';
import '../../app/widgets/skeleton/list_skeletons.dart';
import '../../app/navigation/route_search_facade.dart';
import '../../app/widgets/feed/desktop_inspectable_gallery.dart';
import '../../app/widgets/search_field_button.dart';
import 'search_filter_labels.dart';
import 'search_filter_sheet.dart';
import 'search_text.dart';
import '../../l10n/context.dart';
import '../../app/widgets/smooth_wheel_scroll.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/ui/ui.dart';
import '../../app/layout/card_columns.dart';
import '../../app/widgets/feed/load_more_listener.dart';
import '../../app/icons/app_icons.dart';

/// Grid padding shared by the result sliver and its first-load skeleton.
const _illustGridPadding = IllustFeedGrid.defaultPadding;

/// Height of the filter summary row under the type tabs.
const _filterBarHeight = 44.0;

/// Search results with the three result types as tabs. Each artwork type
/// owns its filter set for this search session — the page drafts are
/// seeded from the persisted defaults and the incoming URL (which always
/// describes the current type), so switching a tab picks up that type's
/// own set instead of carrying the previous tab's dimensions over.
class SearchResultPage extends ConsumerStatefulWidget {
  const SearchResultPage({super.key, required this.query, this.onTypeChanged});

  final SearchQuery query;

  /// Replaces the route with the query the page built for the selected
  /// type. Null for hosts without a result route of their own (the legacy
  /// tag page): the switch stays local to the page.
  final ValueChanged<SearchQuery>? onTypeChanged;

  @override
  ConsumerState<SearchResultPage> createState() => _SearchResultPageState();
}

class _SearchResultPageState extends ConsumerState<SearchResultPage>
    with TickerProviderStateMixin {
  late final ParfaitTabController _tabController;
  late final AnimationController _filterSummaryController;
  late SearchResultType _selectedType;
  final _scrollControllers = <SearchResultType, ScrollController>{};
  final _loadedTypes = <SearchResultType>{};

  /// Per-type filter drafts for this search session. Seeded from the
  /// persisted defaults, then the URL's own type overlays it — so a deep
  /// link's filter set wins and the other type falls back to the default.
  late IllustSearchFilters _illustFilters;
  late NovelSearchFilters _novelFilters;

  /// Keeps the summary row and the app-bar height on the same animation
  /// progress while switching between filter-capable and user tabs.
  var _filterSummaryInitialized = false;
  var _filterSummaryVisible = false;
  List<String> _filterSummaryLabels = const <String>[];

  /// One body per type, reused across page builds while its query is
  /// unchanged — same reasoning as the ranking page's body cache.
  final _bodies = <SearchResultType, _SearchTabBody>{};

  /// A context inside the Scaffold's notification scope (see
  /// [announceTabScroll]).
  late BuildContext _notificationContext;

  SearchQuery _queryFor(SearchResultType type) => searchQueryForType(
    type,
    keyword: widget.query.keyword,
    illustFilters: _illustFilters,
    novelFilters: _novelFilters,
  );

  SearchFilters _filtersFor(SearchResultType type) => switch (type) {
    SearchResultType.illust => _illustFilters,
    SearchResultType.novel => _novelFilters,
    // User results have no filters — showFilters hides the button, sheet and
    // summary bar.
    SearchResultType.user => _illustFilters,
  };

  /// The URL is the source of truth for its own type — deep links,
  /// restored sessions and external replaces overwrite that type's draft.
  void _acceptQueryFilters(SearchQuery query) {
    switch (query) {
      case IllustSearchQuery(:final filters):
        _illustFilters = filters;
      case NovelSearchQuery(:final filters):
        _novelFilters = filters;
      case UserSearchQuery():
    }
  }

  @override
  void initState() {
    super.initState();
    _filterSummaryController = AnimationController(vsync: this)
      ..addListener(() {
        if (mounted) setState(() {});
      });
    _illustFilters = ref.read(searchIllustFiltersProvider);
    _novelFilters = ref.read(searchNovelFiltersProvider);
    _acceptQueryFilters(widget.query);
    _selectedType = widget.query.type;
    _loadedTypes.add(_selectedType);
    _tabController = ParfaitTabController(
      length: SearchResultType.values.length,
      vsync: this,
      initialIndex: _selectedType.index,
    )..addListener(_handleTabChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _filterSummaryController.duration = MotionTokens.resolve(
      context,
      MotionTokens.chrome,
    );
    if (_filterSummaryInitialized) return;
    final labels = _selectedType == SearchResultType.user
        ? const <String>[]
        : searchFilterLabels(context, _filtersFor(_selectedType));
    _filterSummaryLabels = List<String>.of(labels);
    _filterSummaryVisible = labels.isNotEmpty;
    _filterSummaryController.value = _filterSummaryVisible ? 1 : 0;
    _filterSummaryInitialized = true;
  }

  @override
  void didUpdateWidget(SearchResultPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _acceptQueryFilters(widget.query);
    final type = widget.query.type;
    if (type == _selectedType) return;
    // The route changed type from outside a tab tap: follow it without an
    // animation. The listener sees the type already selected and stays
    // quiet, so the route is not replaced a second time.
    _selectedType = type;
    _loadedTypes.add(type);
    _tabController.index = type.index;
    announceTabScroll(_notificationContext, _scrollControllerFor(type));
  }

  @override
  void dispose() {
    _filterSummaryController.dispose();
    _tabController
      ..removeListener(_handleTabChanged)
      ..dispose();
    for (final controller in _scrollControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _handleTabChanged() {
    final type = SearchResultType.values[_tabController.index];
    if (type == _selectedType) return;
    setState(() {
      _selectedType = type;
      _loadedTypes.add(type);
    });
    announceTabScroll(_notificationContext, _scrollControllerFor(type));
    widget.onTypeChanged?.call(_queryFor(type));
  }

  ScrollController _scrollControllerFor(SearchResultType type) {
    return _scrollControllers.putIfAbsent(
      type,
      () => ScrollController(
        onAttach: (_) {
          // A first-visited tab's list mounts after the tab-change
          // announce has already fired.
          if (type == _selectedType) {
            announceTabScroll(_notificationContext, _scrollControllers[type]!);
          }
        },
      ),
    );
  }

  bool _prepareTab(int index) {
    final type = SearchResultType.values[index];
    if (_loadedTypes.contains(type)) return false;
    setState(() => _loadedTypes.add(type));
    return true;
  }

  void _syncFilterSummary(List<String> labels) {
    if (!_filterSummaryInitialized) return;
    final shouldShow =
        _selectedType != SearchResultType.user && labels.isNotEmpty;
    if (shouldShow) {
      _filterSummaryLabels = List<String>.of(labels);
    }
    if (shouldShow == _filterSummaryVisible) return;
    _filterSummaryVisible = shouldShow;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_filterSummaryVisible) {
        _filterSummaryController.forward();
      } else {
        _filterSummaryController.reverse();
      }
    });
  }

  _SearchTabBody _bodyFor(SearchResultType type) {
    final query = _queryFor(type);
    final cached = _bodies[type];
    if (cached != null && cached.query == query) return cached;
    return _bodies[type] = _SearchTabBody(
      key: ValueKey(type),
      query: query,
      scrollController: _scrollControllerFor(type),
    );
  }

  /// Applies [filters] to the tab on screen and records it in the route —
  /// the URL always describes the current type's set.
  void _replaceFilters(SearchFilters filters) {
    setState(() {
      switch (filters) {
        case final IllustSearchFilters f:
          _illustFilters = f;
        case final NovelSearchFilters f:
          _novelFilters = f;
      }
    });
    replaceSearchResults(context, _queryFor(_selectedType));
  }

  Future<void> _editFilters() async {
    final result = await showSearchFilterSheet(
      context,
      initial: _filtersFor(_selectedType),
      offerSetDefault: true,
    );
    if (!mounted || result == null) return;
    if (result.makeDefault) {
      // persistSettings surfaces a write failure as a snackbar; the
      // session apply below still runs — it is the button's primary job.
      await persistSettings(
        context,
        () => ref
            .read(settingsProvider.notifier)
            .setSearchFilters(result.filters),
      );
      if (!mounted) return;
    }
    _replaceFilters(result.filters);
  }

  /// The result-page header keeps "what am I looking at" live: tapping the
  /// keyword reopens the input prefilled with this query so editing a
  /// search never means retyping it. On the wide shell the input docks
  /// under the field and submitting replaces these results (R10).
  void _editQuery(BuildContext fieldContext) {
    unawaited(
      editSearchFromResults(
        context,
        anchor: () => PageHeader.anchorOf(fieldContext),
        keyword: widget.query.keyword,
        type: _selectedType,
        initialIllustFilters: _illustFilters,
        initialNovelFilters: _novelFilters,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // The user tab has no filters: the summary bar collapses in the body
    // without changing the top bar's height.
    final showFilters = _selectedType != SearchResultType.user;
    final filterLabels = showFilters
        ? searchFilterLabels(context, _filtersFor(_selectedType))
        : const <String>[];
    _syncFilterSummary(filterLabels);
    final tabBar = AppTabBar(
      controller: _tabController,
      onTap: (index) {
        // A same-index tap leaves indexIsChanging false: scroll the
        // current tab to top, nothing else.
        if (!_tabController.indexIsChanging) {
          reTapScrollToTop(
            context,
            _scrollControllerFor(SearchResultType.values[index]),
          );
        }
      },
      labels: [
        for (final type in SearchResultType.values)
          searchText(context, type.labelKey),
      ],
    );
    // One chip per active filter under the tabs; tapping one reopens the
    // sheet. With nothing active the row is gone and the badged button
    // alone says so.
    final showSummary =
        _filterSummaryLabels.isNotEmpty &&
        (_filterSummaryVisible || _filterSummaryController.value > 0);
    final summary = showSummary
        ? ClipRect(
            child: Align(
              heightFactor: _filterSummaryController.value,
              alignment: Alignment.topCenter,
              child: IgnorePointer(
                ignoring: !_filterSummaryVisible,
                child: _FilterSummaryBar(
                  labels: _filterSummaryLabels,
                  onEdit: _editFilters,
                  // Clearing resets this tab to its type's empty set —
                  // the persisted defaults stay untouched.
                  onClear: () => _replaceFilters(
                    _selectedType == SearchResultType.novel
                        ? NovelSearchFilters.defaults
                        : IllustSearchFilters.defaults,
                  ),
                ),
              ),
            ),
          )
        : null;
    final filterButton = showFilters
        ? SearchFilterButton(
            filters: _filtersFor(_selectedType),
            onPressed: _editFilters,
          )
        : null;
    // The Builder's rectangle is the field's own: the docked input anchors
    // under it (R10).
    Widget keywordField(BuildContext fieldContext) => SearchFieldButton(
      text: widget.query.keyword.trim(),
      tapHint: context.l10n.searchModifyQuery,
      onTap: () => _editQuery(fieldContext),
    );
    // On wide tablet headers without DesktopCommandBar, lead with the query
    // capsule before the tabs and keep the filter button at the trailing edge
    // so opening the 400dp right-hand filter drawer never covers the query.
    final wide = PageHeader.isWide(context);
    final hasCommandBar = DesktopCommandBarScope.isActiveOf(context);
    final hideWideSearchControls = wide && hasCommandBar;
    final showGalleryControls = _selectedType == SearchResultType.illust;
    final impliesDismissal =
        ModalRoute.of(context)?.impliesAppBarDismissal ?? false;
    return DesktopCommandActionsAnchor(
      action: hideWideSearchControls && filterButton != null
          ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: FuncSpacing.xxs),
              child: filterButton,
            )
          : null,
      child: bindPrimaryScroll(
        controller: _scrollControllerFor(_selectedType),
        child: ParfaitScaffold(
          // No inline composer: a `true` here would subscribe this page (and
          // every live branch page) to per-frame viewInsets churn while the
          // IME hides during the push transition — the constant-low-FPS
          // search-suggestion push came from that relayout storm.
          resizeToAvoidBottomInset: false,
          appBar: AppTopBar(
            titleSpacing: 0,
            title: !wide
                ? Builder(builder: keywordField)
                : hideWideSearchControls
                ? tabBar
                : Row(
                    children: [
                      Padding(
                        padding: EdgeInsetsDirectional.only(
                          start: impliesDismissal ? 0 : FuncSpacing.lg,
                          end: FuncSpacing.md,
                        ),
                        child: SizedBox(
                          width: PageHeader.searchFieldWidth(context),
                          child: Builder(builder: keywordField),
                        ),
                      ),
                      Expanded(child: tabBar),
                    ],
                  ),
            bottom: wide ? null : tabBar,
            actions: [
              if (hasCommandBar)
                DesktopGalleryControls(visible: showGalleryControls),
              if (hideWideSearchControls && showGalleryControls)
                const SizedBox(width: FuncSpacing.sm),
              if (!hideWideSearchControls)
                if (filterButton != null)
                  Padding(
                    padding: EdgeInsetsDirectional.only(
                      end: wide ? FuncSpacing.xs : 0,
                    ),
                    child: filterButton,
                  )
                else if (!wide)
                  // Reserve the trailing 48dp slot on compact headers so the
                  // stadium query pill keeps its exact width across tab switches.
                  const SizedBox(width: kMinInteractiveDimension),
            ],
          ),
          body: DesktopInspectableGallery(
            active: showGalleryControls,
            scopeKey: (_selectedType, widget.query),
            child: Column(
              children: [
                ?summary,
                Expanded(
                  child: Builder(
                    builder: (context) {
                      _notificationContext = context;
                      return TabSwipeSwitcher(
                        tabController: _tabController,
                        prepareTab: _prepareTab,
                        child: TabSlideStack(
                          controller: _tabController,
                          children: [
                            for (final type in SearchResultType.values)
                              if (_loadedTypes.contains(type))
                                _bodyFor(type)
                              else
                                const SizedBox.shrink(),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One result tab: loading, error and the feed for [query].
class _SearchTabBody extends ConsumerWidget {
  const _SearchTabBody({
    super.key,
    required this.query,
    required this.scrollController,
  });

  final SearchQuery query;
  final ScrollController scrollController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    listenFeedRefreshError(
      context,
      ref,
      searchFeedProvider(query),
      controller: () => ref.read(searchFeedProvider(query).notifier),
      action: context.l10n.searchRefreshFailed,
    );
    final body = _body(context, ref);
    return StateFade(kind: body is _SearchLoading, child: body);
  }

  Widget _body(BuildContext context, WidgetRef ref) {
    return ref
        .watch(searchFeedProvider(query))
        .when(
          loading: () => _SearchLoading(query: query),
          error: (error, _) => FeedError(
            title: context.l10n.searchLoadFailed,
            error: error,
            retryLabel: context.l10n.searchRetry,
            onRetry: () => ref.invalidate(searchFeedProvider(query)),
          ),
          data: (feed) {
            if (feed.showInitialError) {
              return FeedError(
                title: context.l10n.searchLoadFailed,
                error:
                    feed.initialError ?? const ApiParseError('unknown error'),
                retryLabel: context.l10n.searchRetry,
                onRetry: () =>
                    ref.read(searchFeedProvider(query).notifier).retryInitial(),
              );
            }
            if (feed.showInitialSpinner) return _SearchLoading(query: query);
            return switch (query) {
              IllustSearchQuery() => _IllustSearchFeed(
                query: query,
                feed: feed,
                scrollController: scrollController,
              ),
              NovelSearchQuery() => _NovelSearchFeed(
                query: query,
                feed: feed,
                scrollController: scrollController,
              ),
              UserSearchQuery() => _UserSearchFeed(
                query: query,
                feed: feed,
                scrollController: scrollController,
              ),
            };
          },
        );
  }
}

/// No results. With filters on they are the likely cause: the way out is
/// resetting them, as the chip row's reset does (the chips stay for
/// editing them). Without filters it is editing the search.
class _EmptySearchResult extends StatelessWidget {
  const _EmptySearchResult({required this.query});

  final SearchQuery query;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    bool active(SearchFilters filters) =>
        searchFilterLabels(context, filters).isNotEmpty;
    final reset = switch (query) {
      final IllustSearchQuery illust when active(illust.filters) =>
        illust.copyWith(filters: IllustSearchFilters.defaults),
      final NovelSearchQuery novel when active(novel.filters) => novel.copyWith(
        filters: NovelSearchFilters.defaults,
      ),
      _ => null,
    };
    return FeedEmpty(
      icon: AppIcons.search,
      title: l10n.searchNoResults,
      actionLabel: reset == null
          ? l10n.searchModifyQuery
          : l10n.searchResetFilters,
      actionIcon: reset == null ? AppIcons.edit : AppIcons.filterOff,
      onAction: reset == null
          ? () => swapToSearchInput(
              context,
              keyword: query.keyword,
              type: query.type,
            )
          : () => replaceSearchResults(context, reset),
    );
  }
}

class _SearchLoading extends StatelessWidget {
  const _SearchLoading({required this.query});

  final SearchQuery query;

  @override
  Widget build(BuildContext context) => switch (query) {
    IllustSearchQuery() => IllustGridSkeleton(
      label: context.l10n.searchLoading,
      padding: _illustGridPadding,
    ),
    NovelSearchQuery() => NovelListSkeleton(label: context.l10n.searchLoading),
    UserSearchQuery() => UserListSkeleton(label: context.l10n.searchLoading),
  };
}

class _IllustSearchFeed extends ConsumerWidget {
  const _IllustSearchFeed({
    required this.query,
    required this.feed,
    required this.scrollController,
  });

  final SearchQuery query;
  final PagedFeedState feed;
  final ScrollController scrollController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entities = ref.watch(illustStoreProvider).getAll(feed.ids);
    if (feed.isAllHidden) {
      return FeedAllHidden(
        feed: feed,
        onLoadMore: () =>
            ref.read(searchFeedProvider(query).notifier).retryLoadMore(),
      );
    }
    if (entities.isEmpty) return _EmptySearchResult(query: query);
    return SelectableFeedHost(
      child: PullToRefresh(
        scrollController: scrollController,
        onRefresh: () => ref.read(searchFeedProvider(query).notifier).refresh(),
        child: LoadMoreListener(
          itemCount: feed.ids.length,
          onLoadMore: () =>
              ref.read(searchFeedProvider(query).notifier).loadMore(),
          child: SmoothWheelScroll(
            controller: scrollController,
            basePhysics: const AlwaysScrollableScrollPhysics(),
            builder: (context, controller, physics) => DeferredCacheScrollView(
              key: PageStorageKey(query.cacheKey),
              physics: physics,
              scrollCacheExtent: kFeedCacheExtent,
              restorationId: 'search-${query.cacheKey}',
              controller: controller,
              slivers: [
                IllustFeedGrid(
                  padding: _illustGridPadding,
                  itemIds: [for (final e in entities) e.id],
                  itemCount: entities.length,
                  pagerLoadMore: () =>
                      ref.read(searchFeedProvider(query).notifier).loadMore(),
                  warmTexts: (context, index) =>
                      IllustCard.warmTexts(context, entities[index]),
                  items: entities,
                  itemDeps: query.cacheKey,
                  itemBuilder: (context, index) => IllustCard(
                    entity: entities[index],
                    heroScope: 'search:${query.cacheKey}',
                  ),
                ),
                SliverToBoxAdapter(
                  child: FeedTail(
                    feed: feed,
                    onRetry: () => ref
                        .read(searchFeedProvider(query).notifier)
                        .retryLoadMore(),
                    errorTitle: context.l10n.searchLoadMoreFailed,
                    retryLabel: context.l10n.searchRetry,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NovelSearchFeed extends ConsumerWidget {
  const _NovelSearchFeed({
    required this.query,
    required this.feed,
    required this.scrollController,
  });

  final SearchQuery query;
  final PagedFeedState feed;
  final ScrollController scrollController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entities = ref
        .watch(
          novelStoreProvider.select((store) => StoredEntities(store, feed.ids)),
        )
        .items;
    if (feed.isAllHidden) {
      return FeedAllHidden(
        feed: feed,
        onLoadMore: () =>
            ref.read(searchFeedProvider(query).notifier).retryLoadMore(),
      );
    }
    if (entities.isEmpty) return _EmptySearchResult(query: query);
    return PullToRefresh(
      scrollController: scrollController,
      onRefresh: () => ref.read(searchFeedProvider(query).notifier).refresh(),
      child: LoadMoreListener(
        itemCount: feed.ids.length,
        onLoadMore: () =>
            ref.read(searchFeedProvider(query).notifier).loadMore(),
        child: SmoothWheelScroll(
          controller: scrollController,
          basePhysics: const AlwaysScrollableScrollPhysics(),
          builder: (context, controller, physics) => DeferredCacheScrollView(
            key: PageStorageKey(query.cacheKey),
            controller: controller,
            physics: physics,
            scrollCacheExtent: kFeedCacheExtent,
            restorationId: 'search-${query.cacheKey}',
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.only(top: FuncSpacing.sm),
                sliver: SliverCardList(
                  itemCount: entities.length,
                  firstId: entities.first.id,
                  warmTexts: (context, index) =>
                      NovelEntry.warmTexts(context, entities[index]),
                  items: entities,
                  itemBuilder: (context, index) =>
                      NovelEntry.regular(entity: entities[index]),
                ),
              ),
              SliverToBoxAdapter(
                child: FeedTail(
                  feed: feed,
                  onRetry: () => ref
                      .read(searchFeedProvider(query).notifier)
                      .retryLoadMore(),
                  errorTitle: context.l10n.searchLoadMoreFailed,
                  retryLabel: context.l10n.searchRetry,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _UserSearchFeed extends ConsumerWidget {
  const _UserSearchFeed({
    required this.query,
    required this.feed,
    required this.scrollController,
  });

  final SearchQuery query;
  final PagedFeedState feed;
  final ScrollController scrollController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final users = ref
        .watch(
          userStoreProvider.select((store) => StoredEntities(store, feed.ids)),
        )
        .items;
    if (users.isEmpty) return _EmptySearchResult(query: query);
    return PullToRefresh(
      scrollController: scrollController,
      onRefresh: () => ref.read(searchFeedProvider(query).notifier).refresh(),
      child: LoadMoreListener(
        itemCount: feed.ids.length,
        onLoadMore: () =>
            ref.read(searchFeedProvider(query).notifier).loadMore(),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final columns = CardColumns.of(constraints.maxWidth);
            final rows = CardColumns.rowCount(users.length, columns);
            return SmoothWheelScroll(
              controller: scrollController,
              basePhysics: const AlwaysScrollableScrollPhysics(),
              builder: (context, controller, physics) =>
                  DeferredCacheListView.builder(
                    key: PageStorageKey(query.cacheKey),
                    controller: controller,
                    physics: physics,
                    scrollCacheExtent: kFeedCacheExtent,
                    restorationId: 'search-${query.cacheKey}',
                    itemCount: rows + 1,
                    itemBuilder: (context, row) {
                      if (row == rows) {
                        return FeedTail(
                          feed: feed,
                          onRetry: () => ref
                              .read(searchFeedProvider(query).notifier)
                              .retryLoadMore(),
                          errorTitle: context.l10n.searchLoadMoreFailed,
                          retryLabel: context.l10n.searchRetry,
                        );
                      }
                      return CardRow(
                        row: row,
                        columns: columns,
                        count: users.length,
                        itemBuilder: (context, index) =>
                            UserPreviewRow(entity: users[index]),
                      );
                    },
                  ),
            );
          },
        ),
      ),
    );
  }
}

/// The active filters under the result-page tabs: one chip per field plus
/// a reset at the end. Tapping a chip reopens the sheet; reset replaces
/// the route with default filters so the URL keeps describing exactly what
/// the user sees.
class _FilterSummaryBar extends StatelessWidget {
  const _FilterSummaryBar({
    required this.labels,
    required this.onEdit,
    required this.onClear,
  });

  final List<String> labels;
  final VoidCallback onEdit;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = FuncSemanticTokens.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(bottom: BorderSide(color: tokens.neutralHairline)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: _filterBarHeight,
          minWidth: double.infinity,
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(
            horizontal: FuncSpacing.lg,
            vertical: FuncSpacing.xs,
          ),
          child: Row(
            children: [
              for (final label in labels) ...[
                ParfaitChip(label: Text(label), onTap: onEdit),
                const SizedBox(width: FuncSpacing.sm),
              ],
              ParfaitChip(
                avatar: const Icon(AppIcons.filterOff, size: 16),
                label: Text(context.l10n.searchReset),
                onTap: onClear,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
