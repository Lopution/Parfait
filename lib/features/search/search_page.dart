import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/haptics/app_haptics.dart';
import '../../app/layout/deferred_cache_scroll_view.dart';
import '../../app/layout/sliver_width_builder.dart';
import '../../app/motion/state_fade.dart';
import '../../app/navigation/home_shell_metrics.dart';
import '../../app/navigation/route_facade.dart';
import '../../app/navigation/route_search_facade.dart';
import '../../app/pixiv_image.dart';
import '../../app/pull_to_refresh.dart';
import '../../app/ui/ui.dart';
import '../../app/window/desktop_command_bar_scope.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/display_actions.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/feed/illust_card.dart';
import '../../app/widgets/feed/spotlight_article_card.dart';
import '../../app/widgets/func_bottom_nav.dart';
import '../../app/widgets/page_header.dart';
import '../../app/widgets/search_field_button.dart';
import '../../app/widgets/skeleton/func_skeleton.dart';
import '../../app/widgets/smooth_wheel_scroll.dart';
import '../../app/widgets/tab_swipe_switcher.dart';
import '../../core/entity/stored_entities.dart';
import '../../core/search/search_models.dart';
import '../../core/search/search_repository.dart';
import '../../core/search/search_trending_controller.dart';
import '../../core/settings/settings_controller.dart';
import '../../core/spotlight/spotlight_feed_controller.dart';
import '../../core/spotlight/spotlight_models.dart';
import '../../core/spotlight/spotlight_store.dart';
import '../../l10n/context.dart';
import 'search_section_header.dart';
import 'search_text.dart';
import '../../app/icons/app_icons.dart';

export 'search_input_engine.dart';
export 'search_input_page.dart';

/// Search guide shown by the Home search destination: Spotlight strip (illust
/// tab) and trending tags per work kind, with explicit per-tab scroll
/// controllers for branch/tab re-tap and pull-to-refresh.
class SearchHomePage extends ConsumerStatefulWidget {
  const SearchHomePage({super.key});

  @override
  ConsumerState<SearchHomePage> createState() => _SearchHomePageState();
}

class _SearchHomePageState extends ConsumerState<SearchHomePage>
    with
        SingleTickerProviderStateMixin,
        ManagedTabsMixin<SearchHomePage, SearchResultType> {
  static const _types = [SearchResultType.illust, SearchResultType.novel];

  final _scrollKeys = <SearchResultType, GlobalKey>{};

  @override
  List<SearchResultType> get tabKeys => _types;

  @override
  SearchResultType get initialTabKey {
    final current = ref.read(trendingKindProvider);
    return _types.contains(current) ? current : _types.first;
  }

  @override
  bool get listenBranchReTap => true;

  @override
  void onTabSelected(SearchResultType key) {
    if (ref.read(trendingKindProvider) != key) {
      ref.read(trendingKindProvider.notifier).select(key);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final active = activeTabKey;
    final tabs = ParfaitTabBar(
      controller: tabController,
      onTap: handleTabBarTap,
      labels: [for (final type in _types) searchText(context, type.labelKey)],
    );
    final camera = ParfaitButton.iconCircle(
      tooltip: l10n.searchReverseImage,
      onPressed: () => openReverseImageSearch(context),
      icon: AppIcons.imageSearch,
    );
    // Wide header puts kind tabs on the title row; phone keeps field over tabs.
    final wide = PageHeader.isWide(context);
    final hasCommandBar = DesktopCommandBarScope.isActiveOf(context);
    return bindPrimaryScroll(
      controller: scrollControllerFor(active),
      child: ParfaitScaffold(
        resizeToAvoidBottomInset: false,
        appBar: wide
            ? AppTopBar(
                titleSpacing: 0,
                title: tabs,
                actions: hasCommandBar
                    ? const []
                    : [
                        const HeaderRefresh(),
                        camera,
                        _GuideHeaderSearch(type: active),
                      ],
              )
            : AppTopBar(
                title: SearchFieldButton(
                  text: l10n.searchBarHint,
                  isHint: true,
                  onTap: () => openSearchInput(context, type: active),
                ),
                actions: [camera],
                bottom: tabs,
              ),
        body: buildManagedTabSwipeBody(
          cacheBodies: true,
          bodyBuilder: (type, scrollController) => _TrendingTab(
            key: ValueKey(type),
            type: type,
            scrollController: scrollController,
            scrollKey: _scrollKeys.putIfAbsent(type, GlobalKey.new),
          ),
        ),
      ),
    );
  }
}

/// The search guide's wide-bar search field: unlike feed pages' [HeaderSearch],
/// the dedicated search tab always keeps a visible, tappable search capsule
/// across 600–840dp medium/foldable touch viewports as well as expanded ones
/// whenever [DesktopCommandBarScope] is inactive.
class _GuideHeaderSearch extends StatelessWidget {
  const _GuideHeaderSearch({required this.type});

  final SearchResultType type;

  static const EdgeInsetsGeometry _padding = EdgeInsetsDirectional.only(
    start: ParfaitSpacing.sm,
    end: ParfaitSpacing.lg,
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final contentWidth = HomeShellChrome.contentSizeOf(context).width;
    final width = PageHeader.fitsSearchField(context)
        ? PageHeader.searchFieldWidth(context)
        : math.min(240.0, math.max(176.0, contentWidth * 0.42));
    return Padding(
      padding: _padding,
      child: Builder(
        builder: (entryContext) {
          void open() => unawaited(
            openSearchInput(
              entryContext,
              type: type,
              anchor: () => PageHeader.anchorOf(entryContext),
            ),
          );
          return SizedBox(
            width: width,
            child: ParfaitTooltip(
              message: l10n.searchTitle,
              child: SearchFieldButton(
                text: l10n.searchBarHint,
                isHint: true,
                onTap: open,
              ),
            ),
          );
        },
      ),
    );
  }
}

/// One tab of the search guide: the Spotlight section (illust tab only),
/// then the trending tags for [type].
class _TrendingTab extends ConsumerWidget {
  const _TrendingTab({
    super.key,
    required this.type,
    required this.scrollController,
    required this.scrollKey,
  });

  final SearchResultType type;
  final ScrollController scrollController;
  final GlobalKey scrollKey;

  Future<void> _onRefresh(WidgetRef ref) async {
    await Future.wait<Object?>([
      ref
          .refresh(trendingTagsProvider(type).future)
          .catchError((_) => const <TrendingTag>[]),
      if (type == SearchResultType.illust)
        ref
            .read(spotlightFeedProvider(SpotlightCategory.all).notifier)
            .refresh(),
    ]);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final trending = ref.watch(trendingTagsProvider(type));
    final scrollView = SmoothWheelScroll(
      key: scrollKey,
      controller: scrollController,
      builder: (context, controller, physics) => DeferredCacheScrollView(
        key: PageStorageKey('search-home-${type.name}'),
        restorationId: 'search-home-${type.name}',
        controller: controller,
        physics: physics,
        slivers: [
          if (type == SearchResultType.illust)
            const SliverToBoxAdapter(child: _SpotlightSection()),
          SliverToBoxAdapter(
            child: SearchSectionHeader(title: context.l10n.searchTrending),
          ),
          StateFade.sliver(
            kind: trending.isLoading,
            sliver: trending.when(
              loading: () => const _TrendingGridSkeleton(),
              error: (error, _) => SliverToBoxAdapter(
                child: FeedError(
                  title: context.l10n.searchTrendingFailed,
                  error: error,
                  retryLabel: context.l10n.searchRetry,
                  onRetry: () => ref.invalidate(trendingTagsProvider(type)),
                  scrollable: false,
                ),
              ),
              data: (tags) => tags.isEmpty
                  ? SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.all(ParfaitSpacing.xxl),
                        child: Center(
                          child: Text(context.l10n.searchNoTrending),
                        ),
                      ),
                    )
                  : _TrendingGrid(tags: tags, type: type),
            ),
          ),
          const SliverToBoxAdapter(child: FuncNavBarSpacer()),
        ],
      ),
    );
    Future<void> refresh() => _onRefresh(ref);
    return trending.hasValue
        ? PullToRefresh(
            scrollController: scrollController,
            onRefresh: refresh,
            child: scrollView,
          )
        : RefreshActionAnchor(onRefresh: refresh, child: scrollView);
  }
}

/// The newest Spotlight articles in a horizontal strip; the header opens
/// the full list. Shares the Spotlight list's first page ("all").
class _SpotlightSection extends ConsumerWidget {
  const _SpotlightSection();

  static const int maxArticles = 5;
  static const double minCardWidth = 200;
  static const double maxCardWidth = 320;
  static const double _spacing = ParfaitSpacing.sm;

  static double _resolvedCardWidth(double innerWidth, int count) {
    if (count <= 0) return minCardWidth;
    final natural = count * minCardWidth + (count - 1) * _spacing;
    if (innerWidth <= natural) return minCardWidth;
    return math.min(
      maxCardWidth,
      (innerWidth - (count - 1) * _spacing) / count,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final async = ref
        .watch(
          spotlightFeedProvider(SpotlightCategory.all)
              .select(FeedBodySnapshot.new),
        )
        .async;
    final feed = async.value;
    final ids = feed?.ids ?? const <int>[];
    final articles = ref
        .watch(
          spotlightArticleStoreProvider.select(
            (store) => StoredEntities(store, ids.take(maxArticles)),
          ),
        )
        .items;
    final failed = async.hasError || (feed?.showInitialError ?? false);
    final loading =
        articles.isEmpty &&
        !failed &&
        (feed == null || feed.showInitialSpinner);
    return LayoutBuilder(
      builder: (context, constraints) {
        final innerWidth = math.max(
          0.0,
          constraints.maxWidth - 2 * ParfaitSpacing.lg,
        );
        final count = articles.length;
        final cardWidth = _resolvedCardWidth(innerWidth, count);
        final stripSpan = count > 0
            ? count * cardWidth + (count - 1) * _spacing
            : innerWidth;
        final maxSectionWidth = articles.isNotEmpty && innerWidth > stripSpan
            ? math.max(stripSpan, math.min(innerWidth, 480.0)) +
                  2 * ParfaitSpacing.lg
            : constraints.maxWidth;
        return Align(
          alignment: AlignmentDirectional.topStart,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxSectionWidth),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SearchSectionHeader(
                  title: l10n.spotlightTitle,
                  action: l10n.detailViewAll,
                  onTap: () => openSpotlight(context),
                ),
                StateFade(
                  kind: loading,
                  child: loading
                      ? _SpotlightStripSkeleton(innerWidth: innerWidth)
                      : articles.isNotEmpty
                      ? _strip(articles, cardWidth)
                      : failed
                      ? _failure(
                          context,
                          ref,
                          async.error ?? feed?.initialError,
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _strip(List<SpotlightArticle> articles, double cardWidth) =>
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: ParfaitSpacing.lg),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (index, article) in articles.indexed) ...[
              if (index > 0) const SizedBox(width: _spacing),
              SizedBox(
                width: cardWidth,
                child: SpotlightArticleCard(
                  article: article,
                  imageWidth: cardWidth,
                ),
              ),
            ],
          ],
        ),
      );

  Widget _failure(BuildContext context, WidgetRef ref, Object? error) {
    final l10n = context.l10n;
    void retry() => ref
        .read(spotlightFeedProvider(SpotlightCategory.all).notifier)
        .retryInitial();
    return RetryOnNetworkRestore(
      error: error,
      onRetry: retry,
      child: Padding(
        // The retry label, not its 8dp quiet padding, ends on the margin.
        padding: const EdgeInsetsDirectional.only(
          start: ParfaitSpacing.lg,
          end: ParfaitSpacing.sm,
        ),
        child: Row(
          children: [
            Expanded(child: Text(l10n.spotlightLoadFailed)),
            ParfaitButton.quiet(onPressed: retry, child: Text(l10n.retry)),
          ],
        ),
      ),
    );
  }
}

/// [_SpotlightSection]'s strip while the first page loads: cards of the
/// same width, 16:9 image and two title lines plus the date.
class _SpotlightStripSkeleton extends StatelessWidget {
  const _SpotlightStripSkeleton({required this.innerWidth});

  final double innerWidth;

  @override
  Widget build(BuildContext context) {
    final typography = ParfaitTheme.of(context).typography;
    final cards = innerWidth >= 840 ? 4 : 3;
    final cardWidth = _SpotlightSection._resolvedCardWidth(innerWidth, cards);
    return FuncSkeleton(
      label: context.l10n.contentLoading,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: ParfaitSpacing.lg),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < cards; i++) ...[
              if (i > 0) const SizedBox(width: ParfaitSpacing.sm),
              SizedBox(
                width: cardWidth,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ClipRSuperellipse(
                      borderRadius: ParfaitShape.artwork,
                      child: const AspectRatio(
                        aspectRatio: SpotlightArticleCard.imageAspectRatio,
                        child: SkeletonBone(borderRadius: BorderRadius.zero),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        IllustCard.textIndent,
                        ParfaitSpacing.xs,
                        IllustCard.textIndent,
                        ParfaitSpacing.sm,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SkeletonBone.text(style: typography.titleSmall),
                          FractionallySizedBox(
                            widthFactor: 0.6,
                            child: SkeletonBone.text(
                              style: typography.titleSmall,
                            ),
                          ),
                          const SizedBox(height: ParfaitSpacing.xs),
                          FractionallySizedBox(
                            widthFactor: 0.4,
                            child: SkeletonBone.text(
                              style: typography.bodySmall,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Trending tags, trimmed to whole rows so the last row is never a lone
/// tile.
class _TrendingGrid extends StatelessWidget {
  const _TrendingGrid({required this.tags, required this.type});

  static const double _spacing = 10;
  static const double _maxTileWidth = 160;
  static const int _minColumns = 3;

  final List<TrendingTag> tags;
  final SearchResultType type;

  /// Whole rows only; fewer tags than one row still show.
  static int shownCount(int count, int columns) =>
      count >= columns ? count - count % columns : count;

  static const padding = EdgeInsets.fromLTRB(
    ParfaitSpacing.lg,
    ParfaitSpacing.xs,
    ParfaitSpacing.lg,
    ParfaitSpacing.xxl,
  );

  /// The SliverGridDelegateWithMaxCrossAxisExtent formula, floored at three
  /// columns: narrow phones keep a readable three-column grid while wider
  /// surfaces still add columns as the width allows.
  static int columnsFor(double width) => math.max(
    _minColumns,
    ((width + _spacing) / (_maxTileWidth + _spacing)).ceil(),
  );

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: padding,
      sliver: SliverWidthBuilder(
        builder: (context, width) {
          final columns = columnsFor(width);
          final tileWidth = (width - _spacing * (columns - 1)) / columns;
          return SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: _spacing,
              mainAxisSpacing: _spacing,
            ),
            itemCount: shownCount(tags.length, columns),
            itemBuilder: (context, index) => _TrendingTagTile(
              tag: tags[index],
              type: type,
              tileWidth: tileWidth,
            ),
          );
        },
      ),
    );
  }
}

/// [_TrendingGrid] while the tags load: square tiles on the same columns,
/// spacing and padding. Three rows, or, when the list opens scrolled (an
/// offset restored after process death), enough to reach a window's height
/// past it: the offset stays put until the tags land rather than springing
/// back to the third row. Counted when the skeleton lays out and when the
/// window resizes, not as the list scrolls.
class _TrendingGridSkeleton extends StatelessWidget {
  const _TrendingGridSkeleton();

  static const _rows = 3;

  @override
  Widget build(BuildContext context) => SliverToBoxAdapter(
    child: FuncSkeleton(
      label: context.l10n.contentLoading,
      child: Padding(
        padding: _TrendingGrid.padding,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final columns = _TrendingGrid.columnsFor(constraints.maxWidth);
            final tile =
                (constraints.maxWidth -
                    _TrendingGrid._spacing * (columns - 1)) /
                columns;
            final position = Scrollable.of(context).position;
            final reach = position.pixels + MediaQuery.sizeOf(context).height;
            final rows = position.pixels > 0
                ? math.max(
                    _rows,
                    (reach / (tile + _TrendingGrid._spacing)).ceil(),
                  )
                : _rows;
            return Column(
              children: [
                for (var r = 0; r < rows; r++) ...[
                  if (r > 0) const SizedBox(height: _TrendingGrid._spacing),
                  Row(
                    children: [
                      for (var c = 0; c < columns; c++) ...[
                        if (c > 0)
                          const SizedBox(width: _TrendingGrid._spacing),
                        SkeletonBone(
                          width: tile,
                          height: tile,
                          borderRadius: ParfaitShape.artwork,
                        ),
                      ],
                    ],
                  ),
                ],
              ],
            );
          },
        ),
      ),
    ),
  );
}

class _TrendingTagTile extends ConsumerWidget {
  const _TrendingTagTile({
    required this.tag,
    required this.type,
    required this.tileWidth,
  });

  /// The scrim covers the bottom of the image only, under the label.
  static const double _scrimFraction = 0.4;
  static const Color _scrimColor = Color(0x99000000);

  final TrendingTag tag;
  final SearchResultType type;

  /// The grid cell's actual width — the thumbnail decodes for the tile it
  /// lands in, not the half-screen two-column estimate.
  final double tileWidth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final representative = tag.representative;
    final label = Text(
      '#${tag.displayName}',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: representative == null ? TextAlign.center : TextAlign.start,
      style: theme.typography.labelMedium.copyWith(
        color: representative == null
            ? colors.textPrimary
            : colors.onImageControl,
        fontWeight: FontWeight.w600,
      ),
    );
    // Long-pressing opens the work behind the tag, as pixez and Shaft do.
    final rep = representative;
    final openWork = rep == null
        ? null
        : () {
            AppHaptics.longPress();
            unawaited(openIllust(context, rep.id, initialEntity: rep));
          };
    void searchTag() => openSearchResults(
      context,
      searchQueryForType(
        type,
        keyword: tag.name,
        illustFilters: ref.read(searchIllustFiltersProvider),
        novelFilters: ref.read(searchNovelFiltersProvider),
      ),
    );
    return Semantics(
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onSecondaryTapUp: openWork == null
            ? null
            : (details) => unawaited(
                showDisplayActions(
                  context,
                  position: details.globalPosition,
                  onLongPress: openWork,
                  actions: [
                    DisplayAction(
                      icon: AppIcons.externalLink,
                      label: context.l10n.downloadOpenWork,
                      onSelected: openWork,
                    ),
                  ],
                ),
              ),
        child: ParfaitSurface(
          color: colors.surfaces.inset,
          borderRadius: ParfaitShape.artwork,
          clipContent: true,
          child: ParfaitTappable(
            borderRadius: ParfaitShape.artwork,
            semanticButton: false,
            onTap: searchTag,
            onLongPress: openWork,
            child: representative == null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(ParfaitSpacing.sm),
                      child: label,
                    ),
                  )
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      PixivImage.feed(
                        representative.imageUrls.squareMedium,
                        layoutWidth: tileWidth,
                        decodeWidth: PixivImage.feedDecodeWidthOf(
                          context,
                          tileWidth,
                        ),
                        fit: BoxFit.cover,
                      ),
                      const Align(
                        alignment: Alignment.bottomCenter,
                        child: FractionallySizedBox(
                          widthFactor: 1,
                          heightFactor: _scrimFraction,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [Color(0x00000000), _scrimColor],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Align(
                        alignment: Alignment.bottomLeft,
                        child: Padding(
                          padding: const EdgeInsets.all(ParfaitSpacing.sm),
                          child: label,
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
