import 'dart:math' as math;
import '../../app/ui/chrome/parfait_scaffold.dart';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/pull_to_refresh.dart';
import '../../app/layout/content_widths.dart';
import '../../app/layout/sliver_width_builder.dart';
import '../../app/ui/chrome/parfait_tab_bar.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/feed/spotlight_article_card.dart';
import '../../app/widgets/home_branch_stack.dart';
import '../../app/widgets/page_header.dart';
import '../../app/widgets/skeleton/list_skeletons.dart';
import '../../app/widgets/smooth_wheel_scroll.dart';
import '../../app/widgets/tab_swipe_switcher.dart';
import '../../core/network/api_error.dart';
import '../../core/spotlight/spotlight_feed_controller.dart';
import '../../core/spotlight/spotlight_models.dart';
import '../../core/spotlight/spotlight_store.dart';
import '../../l10n/context.dart';
import '../../l10n/lookup.dart';
import '../../app/theme/func_semantic_tokens.dart';
import '../../app/widgets/feed/load_more_listener.dart';
import '../../app/icons/app_icons.dart';

/// pixivision spotlight article list: category tabs (all/illust/manga) over
/// independent paged feeds. Cards open the in-app article page through
/// `openSpotlightArticle`.
class SpotlightFeedPage extends StatefulWidget {
  const SpotlightFeedPage({super.key});

  @override
  State<SpotlightFeedPage> createState() => _SpotlightFeedPageState();
}

class _SpotlightFeedPageState extends State<SpotlightFeedPage>
    with SingleTickerProviderStateMixin {
  static const _categories = SpotlightCategory.values;

  late final ParfaitTabController _tabController;
  final _scrollControllers = <SpotlightCategory, ScrollController>{};
  final _loaded = <SpotlightCategory>{SpotlightCategory.all};

  /// A context inside the Scaffold's notification scope (see
  /// [announceTabScroll]).
  late BuildContext _notificationContext;

  SpotlightCategory get _active => _categories[_tabController.index];

  @override
  void initState() {
    super.initState();
    _tabController = ParfaitTabController(
      length: _categories.length,
      vsync: this,
    )..addListener(_onTabChanged);
  }

  @override
  void dispose() {
    _tabController
      ..removeListener(_onTabChanged)
      ..dispose();
    for (final controller in _scrollControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  ScrollController _scrollControllerFor(SpotlightCategory category) =>
      _scrollControllers.putIfAbsent(
        category,
        () => ScrollController(
          onAttach: (_) {
            // A first-visited tab mounts after the switch announcement.
            if (category == _active) {
              announceTabScroll(
                _notificationContext,
                _scrollControllers[category]!,
              );
            }
          },
        ),
      );

  void _onTabChanged() {
    final category = _active;
    setState(() => _loaded.add(category));
    announceTabScroll(_notificationContext, _scrollControllerFor(category));
  }

  bool _prepareTab(int index) {
    final category = _categories[index];
    if (_loaded.contains(category)) return false;
    setState(() => _loaded.add(category));
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return bindPrimaryScroll(
      controller: _scrollControllerFor(_active),
      child: ParfaitScaffold(
        appBar: AppTopBar(
          contentWidth: ContentWidths.article,
          title: Text(context.l10n.spotlightTitle),
          tabsBesideTitle: PageHeader.isWide(context),
          bottom: ParfaitTabBar(
            controller: _tabController,
            onTap: (index) {
              if (!_tabController.indexIsChanging) {
                reTapScrollToTop(
                  context,
                  _scrollControllerFor(_categories[index]),
                );
              }
            },
            labels: [
              for (final category in _categories)
                l10nLookup(context.l10n, category.labelKey),
            ],
          ),
        ),
        body: Builder(
          builder: (context) {
            _notificationContext = context;
            return TabSwipeSwitcher(
              tabController: _tabController,
              prepareTab: _prepareTab,
              child: TabSlideStack(
                controller: _tabController,
                children: [
                  for (final category in _categories)
                    if (_loaded.contains(category))
                      _SpotlightCategoryFeed(
                        key: ValueKey(category),
                        category: category,
                        scrollController: _scrollControllerFor(category),
                      )
                    else
                      const SizedBox.shrink(),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// One category's paged list of [SpotlightArticleCard]s.
class _SpotlightCategoryFeed extends ConsumerWidget {
  const _SpotlightCategoryFeed({
    super.key,
    required this.category,
    required this.scrollController,
  });

  final SpotlightCategory category;
  final ScrollController scrollController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = spotlightFeedProvider(category);
    final async = ref.watch(provider.select(FeedBodySnapshot.new)).async;
    final body = async.when(
      loading: () => SpotlightListSkeleton(label: context.l10n.contentLoading),
      error: (error, _) => FeedError(
        title: context.l10n.spotlightLoadFailed,
        error: error,
        retryLabel: context.l10n.retry,
        onRetry: () => ref.read(provider.notifier).retryInitial(),
      ),
      data: (feed) {
        if (feed.showInitialError) {
          return FeedError(
            title: context.l10n.spotlightLoadFailed,
            error: feed.initialError ?? const ApiParseError('unknown error'),
            retryLabel: context.l10n.retry,
            onRetry: () => ref.read(provider.notifier).retryInitial(),
          );
        }
        if (feed.showInitialSpinner) {
          return SpotlightListSkeleton(label: context.l10n.contentLoading);
        }
        final store = ref.watch(spotlightArticleStoreProvider);
        final articles = [
          for (final id in feed.ids)
            if (store[id] != null) store[id]!,
        ];
        return PullToRefresh(
          scrollController: scrollController,
          onRefresh: () => ref.read(provider.notifier).refresh(),
          child: LoadMoreListener(
            itemCount: feed.ids.length,
            onLoadMore: () => ref.read(provider.notifier).loadMore(),
            child: SmoothWheelScroll(
              controller: scrollController,
              basePhysics: const AlwaysScrollableScrollPhysics(),
              builder: (context, controller, physics) => CustomScrollView(
                key: PageStorageKey('spotlight-${category.name}'),
                physics: physics,
                restorationId: 'spotlight-${category.name}',
                controller: controller,
                slivers: [
                  if (articles.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: FeedEmpty(
                        icon: AppIcons.spotlight,
                        title: context.l10n.spotlightEmpty,
                        retryLabel: context.l10n.refresh,
                        onRefresh: () => ref.read(provider.notifier).refresh(),
                      ),
                    )
                  else
                    SliverWidthBuilder(
                      builder: (context, width) {
                        final columnWidth = math.min(
                          ContentWidths.article,
                          width,
                        );
                        final cardWidth = math.max(
                          0.0,
                          columnWidth - 2 * FuncSpacing.lg,
                        );
                        final side = (width - cardWidth) / 2;
                        return SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            side,
                            FuncSpacing.md,
                            side,
                            0,
                          ),
                          sliver: SliverList.separated(
                            itemCount: articles.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: FuncSpacing.md),
                            itemBuilder: (context, index) =>
                                SpotlightArticleCard(
                                  article: articles[index],
                                  imageWidth: cardWidth,
                                ),
                          ),
                        );
                      },
                    ),
                  SliverToBoxAdapter(
                    child: ProviderFeedTail(
                      provider: provider,
                      onRetry: () =>
                          ref.read(provider.notifier).retryLoadMore(),
                      errorTitle: context.l10n.spotlightLoadMoreFailed,
                      retryLabel: context.l10n.retry,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    return FeedRefreshErrorListener(
      provider: provider,
      controller: () => ref.read(provider.notifier),
      child: body,
    );
  }
}
