import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/icons/app_icons.dart';
import '../../app/layout/content_widths.dart';
import '../../app/layout/sliver_width_builder.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/feed/spotlight_article_card.dart';
import '../../app/widgets/page_header.dart';
import '../../app/widgets/skeleton/list_skeletons.dart';
import '../../app/widgets/tab_swipe_switcher.dart';
import '../../core/entity/stored_entities.dart';
import '../../core/spotlight/spotlight_feed_controller.dart';
import '../../core/spotlight/spotlight_models.dart';
import '../../core/spotlight/spotlight_store.dart';
import '../../l10n/context.dart';
import '../../l10n/lookup.dart';

/// pixivision spotlight article list: category tabs (all/illust/manga) over
/// independent paged feeds. Cards open the in-app article page through
/// `openSpotlightArticle`.
class SpotlightFeedPage extends StatefulWidget {
  const SpotlightFeedPage({super.key});

  @override
  State<SpotlightFeedPage> createState() => _SpotlightFeedPageState();
}

class _SpotlightFeedPageState extends State<SpotlightFeedPage>
    with
        SingleTickerProviderStateMixin,
        ManagedTabsMixin<SpotlightFeedPage, SpotlightCategory> {
  static const _categories = SpotlightCategory.values;

  @override
  List<SpotlightCategory> get tabKeys => _categories;

  @override
  Widget build(BuildContext context) {
    return bindPrimaryScroll(
      controller: scrollControllerFor(activeTabKey),
      child: ParfaitScaffold(
        appBar: AppTopBar(
          contentWidth: ContentWidths.article,
          title: Text(context.l10n.spotlightTitle),
          tabsBesideTitle: PageHeader.isWide(context),
          bottom: ParfaitTabBar(
            controller: tabController,
            onTap: handleTabBarTap,
            labels: [
              for (final category in _categories)
                l10nLookup(context.l10n, category.labelKey),
            ],
          ),
        ),
        body: buildManagedTabSwipeBody(
          cacheBodies: false,
          bodyBuilder: (category, scrollController) => _SpotlightCategoryFeed(
            key: ValueKey(category),
            category: category,
            scrollController: scrollController,
          ),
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
    controller() => ref.read(provider.notifier);
    final l10n = context.l10n;
    return PagedFeedView(
      provider: provider,
      controller: controller,
      errorTitle: l10n.spotlightLoadFailed,
      retryLabel: l10n.retry,
      loadingBuilder: (_) => SpotlightListSkeleton(label: l10n.contentLoading),
      dataBuilder: (context, ref, feed) {
        final articles = ref
            .watch(
              spotlightArticleStoreProvider.select(
                (store) => StoredEntities(store, feed.ids),
              ),
            )
            .items;
        return PagedFeedScrollHost(
          itemCount: feed.ids.length,
          scrollController: scrollController,
          scrollKey: PageStorageKey('spotlight-${category.name}'),
          restorationId: 'spotlight-${category.name}',
          deferredCache: false,
          onRefresh: () => controller().refresh(),
          onLoadMore: () => controller().loadMore(),
          slivers: [
            if (articles.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: FeedEmpty(
                  icon: AppIcons.spotlight,
                  title: l10n.spotlightEmpty,
                  retryLabel: l10n.refresh,
                  onRefresh: () => controller().refresh(),
                ),
              )
            else
              SliverWidthBuilder(
                builder: (context, width) {
                  final columnWidth = math.min(ContentWidths.article, width);
                  final cardWidth = math.max(
                    0.0,
                    columnWidth - 2 * ParfaitSpacing.lg,
                  );
                  final side = (width - cardWidth) / 2;
                  return SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      side,
                      ParfaitSpacing.md,
                      side,
                      0,
                    ),
                    sliver: SliverList.separated(
                      itemCount: articles.length,
                      separatorBuilder: (_, _) =>
                          const SizedBox(height: ParfaitSpacing.md),
                      itemBuilder: (context, index) => SpotlightArticleCard(
                        article: articles[index],
                        imageWidth: cardWidth,
                      ),
                    ),
                  );
                },
              ),
          ],
          tail: ProviderFeedTail(
            provider: provider,
            onRetry: () => controller().retryLoadMore(),
            errorTitle: l10n.spotlightLoadMoreFailed,
            retryLabel: l10n.retry,
          ),
        );
      },
    );
  }
}
