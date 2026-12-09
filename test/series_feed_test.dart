import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:parfait/app/motion/press_scale.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/core/entity/illust_store.dart';
import 'package:parfait/core/paging/paged_feed_controller.dart';
import 'package:parfait/core/series/illust_series_context_controller.dart';
import 'package:parfait/core/series/series_feed_controller.dart';
import 'package:parfait/core/series/series_recent_open_store.dart';
import 'package:parfait/core/series/series_store.dart';
import 'package:parfait/core/watchlist/watchlist_models.dart';
import 'package:parfait/core/watchlist/watchlist_store.dart';
import 'package:parfait/features/illust/detail/detail_page_activity.dart';
import 'package:parfait/features/illust/detail/illust_detail_page.dart';
import 'package:parfait/features/illust/detail/widgets/illust_series_section.dart';
import 'package:parfait/features/series/illust_series_page.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'helpers/series_world.dart';
import 'helpers/localized_app.dart';
import 'helpers/stub_router.dart';
import 'helpers/test_preferences.dart';

void main() {
  setUp(() {
    // Navigating into the detail page brings VisibilityDetector-based page
    // tracking; a zero interval keeps timers out of test teardown.
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
  });

  test(
    'illust series feed loads page one and commits entities plus detail',
    () async {
      final (container, fixture) = await makeSeriesWorld();

      final state = await container.read(illustSeriesFeedProvider(55).future);

      expect(state.ids, [912, 911]);
      expect(state.initialPhase, FeedPhase.idle);
      expect(state.exhausted, isFalse);
      expect(fixture.requests.single.path, '/v1/illust/series');
      expect(fixture.requests.single.queryParameters['illust_series_id'], '55');
      expect(fixture.requests.single.queryParameters['filter'], 'for_android');

      final illustStore = container.read(illustStoreProvider);
      expect(illustStore.get(912)?.title, 'illust 912');
      final seriesStore = container.read(illustSeriesStoreProvider);
      expect(seriesStore[55]?.workCount, 12);
      expect(seriesStore[55]?.latestContentId, 912);
    },
  );

  test('illust series feed paginates with the last_order cursor', () async {
    final (container, fixture) = await makeSeriesWorld();

    await container.read(illustSeriesFeedProvider(55).future);
    await container.read(illustSeriesFeedProvider(55).notifier).loadMore();
    final after = container.read(illustSeriesFeedProvider(55)).requireValue;

    expect(after.ids, [912, 911, 910]);
    expect(after.exhausted, isTrue);
    expect(fixture.requests, hasLength(2));
    expect(fixture.requests.last.queryParameters['last_order'], '10');
    expect(fixture.requests.last.queryParameters['illust_series_id'], '55');
  });

  test(
    'a next_url for another series id is rejected before page two',
    () async {
      final (container, fixture) = await makeSeriesWorld(
        fixture: SeriesFixture()..mismatchedSeriesId = 56,
      );

      final state = await container.read(illustSeriesFeedProvider(55).future);

      expect(state.showInitialError, isTrue);
      expect(state.initialError, isNotNull);
      expect(
        container.read(illustSeriesFeedProvider(55).notifier).nextCursor,
        isNull,
      );
      expect(fixture.requests, hasLength(1));
    },
  );

  test('user series feed stores series ids and merges the store', () async {
    final (container, fixture) = await makeSeriesWorld();

    final state = await container.read(userSeriesFeedProvider(7).future);
    expect(state.ids, [55, 56]);
    expect(fixture.requests.single.path, '/v1/user/illust-series');
    expect(fixture.requests.single.queryParameters['user_id'], '7');

    await container.read(userSeriesFeedProvider(7).notifier).loadMore();
    final after = container.read(userSeriesFeedProvider(7)).requireValue;
    expect(after.ids, [55, 56, 57]);
    expect(after.exhausted, isTrue);
    expect(fixture.requests.last.queryParameters['offset'], '2');

    final store = container.read(illustSeriesStoreProvider);
    expect(store[55]?.title, 'series 55');
    expect(store[56]?.workCount, 3);
    expect(store[57]?.workCount, 5);
  });

  test('illust series context merges detail and neighbour illusts', () async {
    final (container, _) = await makeSeriesWorld();

    final context = await container.read(
      illustSeriesContextProvider(910).future,
    );

    expect(context?.seriesId, 55);
    expect(context?.contentOrder, 3);
    expect(context?.prevIllustId, 909);
    expect(context?.nextIllustId, 911);
    expect(container.read(illustSeriesStoreProvider)[55]?.id, 55);
    final illustStore = container.read(illustStoreProvider);
    expect(illustStore.get(909)?.title, 'illust 909');
    expect(illustStore.get(911)?.title, 'illust 911');
  });

  test('non-series work resolves to a null context', () async {
    final (container, _) = await makeSeriesWorld();

    final context = await container.read(
      illustSeriesContextProvider(42).future,
    );

    expect(context, isNull);
    expect(container.read(illustSeriesStoreProvider), isEmpty);
  });

  Future<void> pumpSeriesPage(
    WidgetTester tester,
    ProviderContainer container, {
    int seriesId = 55,
  }) async {
    final router = stubGoRouter(
      '/recommended/series/$seriesId',
      routes: [
        GoRoute(
          path: '/recommended/series/:seriesId',
          builder: (_, state) => IllustSeriesPage(
            seriesId: int.parse(state.pathParameters['seriesId']!),
          ),
        ),
        GoRoute(
          path: '/recommended/illust/:illustId',
          builder: (_, state) => IllustDetailPage(
            illustId: int.parse(state.pathParameters['illustId']!),
          ),
        ),
      ],
    );
    await tester.pumpWidget(localizedRouterApp(router, container: container));
    await tester.pumpAndSettle();
  }

  testWidgets('with a reading record: continue first, start over second', (
    tester,
  ) async {
    final (container, _) = await makeSeriesWorld();
    // The session memory recorded part 2 (illust 911); the detail payload
    // independently carries first=901 and latest=912.
    container
        .read(seriesRecentOpenStoreProvider.notifier)
        .record(accountId: '100', seriesId: 55, illustId: 911, contentOrder: 2);

    await pumpSeriesPage(tester, container);

    final resume = find.widgetWithText(ParfaitButton, '继续第 2 话');
    final startOver = find.widgetWithText(ParfaitButton, '从第 1 话开始');
    expect(resume, findsOneWidget);
    expect(startOver, findsOneWidget);
    expect(find.text('开始阅读'), findsNothing);

    // 继续第 n 话 opens the session-recorded work (911), not the markSeen
    // cursor's latest (912) — distinct state sources (W4 gate).
    await tester.tap(resume);
    await tester.pumpAndSettle();
    final resumed = tester.widget<IllustDetailPage>(
      find.byType(IllustDetailPage),
    );
    expect(resumed.illustId, 911);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    // 从第 1 话开始 opens the first work (firstContentId=901).
    await tester.tap(startOver);
    await tester.pumpAndSettle();
    final first = tester.widget<IllustDetailPage>(
      find.byType(IllustDetailPage),
    );
    expect(first.illustId, 901);

    // markSeen is untouched and still tracked by its own store.
    final cursor = container.read(watchlistReadCursorProvider);
    expect(
      await cursor.read('100', WatchlistKey(WatchlistType.manga, 55)),
      912,
    );
  });

  testWidgets('a seen cursor that fails to save leaves the page working', (
    tester,
  ) async {
    final preferences = IntWriteFailingPreferences();
    final (container, _) = await makeSeriesWorld(preferences: preferences);
    await pumpSeriesPage(tester, container);
    expect(find.text('开始阅读'), findsOneWidget);
    expect(preferences.intWrites, contains(912), reason: 'the latest work');
  });

  group('IllustSeriesSection', () {
    testWidgets('detail series section renders card and navigates', (
      tester,
    ) async {
      final (container, _) = await makeSeriesWorld();

      final router = GoRouter(
        initialLocation: '/recommended',
        routes: [
          GoRoute(
            path: '/recommended',
            builder: (_, _) => const Scaffold(
              body: CustomScrollView(
                slivers: [IllustSeriesSection(illustId: 910)],
              ),
            ),
          ),
          GoRoute(
            path: '/recommended/series/:seriesId',
            builder: (_, state) => Scaffold(
              body: Text('series ${state.pathParameters['seriesId']}'),
            ),
          ),
          GoRoute(
            path: '/recommended/illust/:illustId',
            builder: (_, state) => Scaffold(
              body: Text('illust ${state.pathParameters['illustId']}'),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(localizedRouterApp(router, container: container));
      await tester.pumpAndSettle();

      expect(find.text('series 55'), findsOneWidget);
      expect(
        find.ancestor(
          of: find.text('series 55'),
          matching: find.byType(PressScale),
        ),
        findsNothing,
      );
      expect(find.text('第 3 话 / 共 12 话'), findsOneWidget);
      expect(find.byTooltip('上一话'), findsOneWidget);
      expect(find.byTooltip('下一话'), findsOneWidget);

      await tester.tap(find.byTooltip('下一话'));
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/recommended/illust/911');

      router.pop();
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/recommended');

      await tester.tap(find.text('series 55'));
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/recommended/series/55');
    });

    testWidgets(
      'inactive DetailPageActivity skips recording recent series open until active',
      (tester) async {
        final (container, _) = await makeSeriesWorld();
        final active = ValueNotifier<bool>(false);
        addTearDown(active.dispose);
        await tester.pumpWidget(
          localizedApp(
            container: container,
            home: ValueListenableBuilder<bool>(
              valueListenable: active,
              builder: (_, isActive, _) => DetailPageActivity(
                active: isActive,
                child: const Scaffold(
                  body: CustomScrollView(
                    slivers: [IllustSeriesSection(illustId: 910)],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          container
              .read(seriesRecentOpenStoreProvider.notifier)
              .read(accountId: '100', seriesId: 55),
          isNull,
        );

        active.value = true;
        await tester.pumpAndSettle();
        expect(
          container
              .read(seriesRecentOpenStoreProvider.notifier)
              .read(accountId: '100', seriesId: 55)
              ?.illustId,
          910,
        );
      },
    );
  });
}
