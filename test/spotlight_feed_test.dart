import 'package:flutter/gestures.dart' show kPressTimeout;
import 'package:parfait/app/ui/ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:parfait/app/motion/press_scale.dart';
import 'package:parfait/app/pixiv_image.dart';
import 'package:parfait/app/widgets/app_choice_chip.dart';
import 'package:parfait/app/widgets/feed/spotlight_article_card.dart';
import 'package:parfait/app/widgets/skeleton/list_skeletons.dart';
import 'package:parfait/app/widgets/user_preview_row.dart';
import 'package:parfait/core/entity/illust_store.dart';
import 'package:parfait/core/paging/paged_feed_controller.dart';
import 'package:parfait/core/spotlight/spotlight_feed_controller.dart';
import 'package:parfait/core/spotlight/spotlight_models.dart';
import 'package:parfait/core/spotlight/spotlight_store.dart';
import 'package:parfait/core/user/user_entity.dart';
import 'package:parfait/core/user/user_store.dart';
import 'package:parfait/features/spotlight/spotlight_feed_page.dart';

import 'helpers/illust_fixtures.dart';
import 'helpers/spotlight_world.dart';
import 'helpers/localized_app.dart';
import 'helpers/prompt_host.dart';
import 'package:parfait/app/icons/ui_icons.dart';

void main() {
  test('spotlight feed loads page one and commits the article store', () async {
    final (container, fixture) = await makeSpotlightWorld();

    final state = await container.read(
      spotlightFeedProvider(SpotlightCategory.all).future,
    );

    expect(state.ids, [101, 102]);
    expect(state.initialPhase, FeedPhase.idle);
    expect(state.exhausted, isFalse);
    expect(fixture.requests.single.queryParameters['category'], 'all');

    final store = container.read(spotlightArticleStoreProvider);
    expect(store[101]?.title, 'spotlight 101');
    expect(store[102]?.articleUrl, 'https://www.pixivision.net/a/102');
  });

  test('categories have independent feeds and cursors', () async {
    final (container, fixture) = await makeSpotlightWorld();

    await container.read(spotlightFeedProvider(SpotlightCategory.all).future);
    await container.read(spotlightFeedProvider(SpotlightCategory.manga).future);
    expect(fixture.requests.map((uri) => uri.queryParameters['category']), [
      'all',
      'manga',
    ]);

    await container
        .read(spotlightFeedProvider(SpotlightCategory.manga).notifier)
        .loadMore();
    final manga = container
        .read(spotlightFeedProvider(SpotlightCategory.manga))
        .requireValue;
    final all = container
        .read(spotlightFeedProvider(SpotlightCategory.all))
        .requireValue;
    expect(manga.ids, [101, 102, 103]);
    expect(manga.exhausted, isTrue);
    expect(all.ids, [101, 102]);
    expect(fixture.requests.last.queryParameters['offset'], '10');
  });

  test('a next_url for another category is rejected before page two', () async {
    final (container, fixture) = await makeSpotlightWorld(
      fixture: SpotlightFixture()..mismatchedNextCategory = 'manga',
    );

    final state = await container.read(
      spotlightFeedProvider(SpotlightCategory.all).future,
    );

    expect(state.showInitialError, isTrue);
    expect(state.initialError, isNotNull);
    expect(
      container
          .read(spotlightFeedProvider(SpotlightCategory.all).notifier)
          .nextCursor,
      isNull,
    );
    expect(fixture.requests, hasLength(1));
  });

  testWidgets(
    'spotlight feed page lists articles, switches category, opens article',
    (tester) async {
      final (container, fixture) = await makeSpotlightWorld();

      final router = GoRouter(
        initialLocation: '/recommended',
        routes: [
          GoRoute(
            path: '/recommended',
            builder: (_, _) => const SpotlightFeedPage(),
          ),
          GoRoute(
            path: '/recommended/spotlight/article/:articleId',
            builder: (_, state) => Scaffold(
              body: Text(
                'article ${state.pathParameters['articleId']} '
                '${state.uri.queryParameters['url']}',
              ),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(localizedRouterApp(router, container: container));
      await tester.pumpAndSettle();

      // Page one committed: two cards, each image → title → date, with
      // no trailing arrow.
      expect(find.text('spotlight 101'), findsOneWidget);
      expect(find.text('spotlight 102'), findsOneWidget);
      final card = find.widgetWithText(SpotlightArticleCard, 'spotlight 101');
      expect(
        find.descendant(
          of: card,
          matching: find.byWidgetPredicate(
            (w) =>
                w is ParfaitTappable &&
                w.scaleOnPress &&
                w.highlightColor == const Color(0x00000000),
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.byIcon(UiIcons.chevronRight)),
        findsNothing,
      );
      final image = find.descendant(
        of: card,
        matching: find.byType(PixivImage),
      );
      final title = find.text('spotlight 101');
      final date = find.descendant(of: card, matching: find.text('2026年9月1日'));
      expect(
        tester.getRect(image).bottom,
        lessThanOrEqualTo(tester.getRect(title).top),
      );
      expect(
        tester.getRect(title).bottom,
        lessThanOrEqualTo(tester.getRect(date).top),
      );
      expect(
        tester.getSize(image).aspectRatio,
        closeTo(SpotlightArticleCard.imageAspectRatio, 0.01),
      );
      // A held press scales the card and spreads no ink around the title.
      final press = await tester.startGesture(tester.getCenter(title));
      await tester.pump(kPressTimeout);
      expect(
        find.descendant(of: card, matching: find.byType(InkWell)),
        findsNothing,
      );
      final scale = tester.widget<AnimatedScale>(
        find.descendant(of: card, matching: find.byType(AnimatedScale)).first,
      );
      expect(scale.scale, lessThan(1.0));
      await press.cancel();
      await tester.pumpAndSettle();
      expect(find.text('label 101'), findsNothing);
      expect(fixture.requests.first.queryParameters['category'], 'all');

      // Thumbnails are pximg URLs: they must carry the Pixiv referer
      // (PixivImage) and decode for the card's width.
      final thumbnails = tester.widgetList<PixivImage>(find.byType(PixivImage));
      expect(thumbnails.map((image) => image.url), [
        'https://i.pximg.net/spotlight/101.jpg',
        'https://i.pximg.net/spotlight/102.jpg',
      ]);
      expect(thumbnails.map((image) => image.memCacheWidth).toSet(), {
        PixivImage.decodeWidthFor(tester.getSize(image).width),
      });

      // Category tabs drive independent family feeds.
      await tester.tap(find.widgetWithText(ParfaitTab, '插画'));
      await tester.pumpAndSettle();
      expect(fixture.requests.last.queryParameters['category'], 'illust');
      await tester.tap(find.widgetWithText(ParfaitTab, '全部'));
      await tester.pumpAndSettle();

      // A card opens the in-app article route with its pixivision URL.
      // The illust tab keeps its list beside this one; tap the visible card.
      await tester.tap(find.text('spotlight 101').hitTestable());
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/recommended/spotlight/article/101');
      expect(
        router.state.uri.queryParameters['url'],
        'https://www.pixivision.net/a/101',
      );
    },
  );

  testWidgets(
    'spotlight active tab re-tap refreshes and refresh failure shows a Retry prompt',
    (tester) async {
      final (container, fixture) = await makeSpotlightWorld();
      await tester.pumpWidget(
        localizedApp(
          container: container,
          builder: promptHostBuilder,
          home: const SpotlightFeedPage(),
        ),
      );
      await tester.pumpAndSettle();
      final before = fixture.requests.length;

      fixture.failRequests = true;
      await tester.tap(find.widgetWithText(ParfaitTab, '全部'));
      await tester.pumpAndSettle();
      expect(fixture.requests.length, before + 1);
      expect(find.textContaining('刷新失败'), findsOneWidget);

      fixture.failRequests = false;
      await tester.tap(promptAction('重试'));
      await tester.pumpAndSettle();
      expect(fixture.requests.length, before + 2);
    },
  );

  testWidgets(
    'SpotlightListSkeleton renders bones, AppChoiceChip omits PressScale, and UserPreviewRow mounts Hero without press ink',
    (tester) async {
      final raw = illustJson(501);
      final urls = Map<String, dynamic>.of(
        raw['image_urls']! as Map<String, dynamic>,
      );
      urls['square_medium'] =
          'https://i.pximg.net/c/360x360_70/img-master/img/2026/09/01/00/00/00/501_p0_square1200.jpg';
      final illust = parseIllust({...raw, 'image_urls': urls});
      final user = UserEntity(
        id: illust.user.id,
        name: illust.user.name,
        account: illust.user.account,
      );
      final container = ProviderContainer.test();
      container.read(illustStoreProvider).mergeAll([illust]);
      container.read(userStoreProvider.notifier).mergeAll([user]);
      container.read(userPreviewIdsProvider.notifier).record({
        user.id: [illust.id],
      });

      await tester.pumpWidget(
        localizedApp(
          container: container,
          body: SingleChildScrollView(
            child: Column(
              children: [
                const SizedBox(
                  height: 220,
                  child: SpotlightListSkeleton(label: '加载中'),
                ),
                AppChoiceChip(
                  label: const Text('Tag'),
                  selected: false,
                  onSelected: () {},
                ),
                UserPreviewRow(entity: user),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(SpotlightListSkeleton), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppChoiceChip),
          matching: find.byType(PressScale),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(UserPreviewRow),
          matching: find.byType(Hero),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(UserPreviewRow),
          matching: find.byType(InkWell),
        ),
        findsNothing,
      );
      final thumbTappable = tester.widget<ParfaitTappable>(
        find
            .descendant(
              of: find.byType(UserPreviewRow),
              matching: find.byType(ParfaitTappable),
            )
            .last,
      );
      expect(thumbTappable.highlightColor, const Color(0x00000000));
    },
  );
}
