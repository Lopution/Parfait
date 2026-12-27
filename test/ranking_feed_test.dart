import 'dart:async';

import 'package:parfait/app/ui/ui.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parfait/core/auth/account.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/entity/illust_store.dart';
import 'package:parfait/core/image/image_worker_providers.dart';
import 'package:parfait/core/paging/feed_snapshot_store.dart';
import 'package:parfait/core/paging/paged_feed_controller.dart';
import 'package:parfait/app/icons/app_icons.dart';
import 'package:parfait/app/icons/ui_icons.dart';
import 'package:parfait/app/pixiv_image.dart';
import 'package:parfait/app/widgets/app_date_picker.dart';
import 'package:parfait/app/widgets/bookmark_switch_button.dart';
import 'package:parfait/app/widgets/feed/illust_card.dart';
import 'package:parfait/app/widgets/feed/paged_feed_view.dart';
import 'package:parfait/app/widgets/tab_swipe_switcher.dart';
import 'package:parfait/app/widgets/func_bottom_nav.dart';
import 'package:parfait/core/illust/ranking_repository.dart';
import 'package:parfait/core/network/api_date.dart';
import 'package:parfait/core/network/next_page_parser.dart';
import 'package:go_router/go_router.dart';
import 'package:parfait/core/illust/ranking_feed_controller.dart';
import 'package:parfait/core/ranking/ranking_catalog.dart';
import 'package:parfait/core/settings/settings_controller.dart';

import 'helpers/fake_account.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/image_network.dart';
import 'helpers/memory_feed_snapshot_store.dart';
import 'helpers/localized_app.dart';
import 'helpers/prompt_host.dart';
import 'helpers/view_size.dart';
import 'helpers/pixiv_router.dart';

class _RankingFixture {
  final int itemsPerPage = 2;
  final requests = <Uri>[];
  Completer<void> release = Completer<void>();
  RankingMode? mismatchedNextMode;
  bool blockResponses = false;
  bool failRequests = false;

  http.Client client() => MockClient((request) async {
    // Feed builds hydrate MuteStore; keep it out of ranking `requests`.
    if (request.url.path.endsWith('/v1/mute/list')) {
      return jsonResponse({
        'muted_tags': <dynamic>[],
        'muted_users': <dynamic>[],
        'mute_limit_count': 500,
      });
    }
    requests.add(request.url);
    if (blockResponses) await release.future;
    if (failRequests) return http.Response('server error', 500);
    final mode = request.url.queryParameters['mode']!;
    final isFirst = request.url.queryParameters['offset'] == null;
    final accountOffset =
        request.headers['authorization'] == 'Bearer access-200' ? 100 : 0;
    final start = accountOffset + (isFirst ? 1 : 3);
    final nextMode = mismatchedNextMode?.apiValue ?? mode;
    final date = request.url.queryParameters['date'];
    return jsonResponse({
      'illusts': [
        for (var id = start; id < start + itemsPerPage; id++)
          illustJson(
            id,
            title: 'ranking $id',
            tags: const [],
            width: 100,
            height: 140,
          ),
      ],
      'next_url': isFirst
          ? 'https://app-api.pixiv.net/v1/illust/ranking'
                '?filter=for_android&mode=$nextMode'
                '${date == null ? '' : '&date=$date'}&offset=30'
          : null,
    });
  });
}

AsyncNotifierProvider<PagedFeedController, PagedFeedState> _feed(
  RankingMode mode, [
  DateTime? date,
]) => rankingFeedControllerProvider((mode: mode, date: date));

Future<(ProviderContainer, _RankingFixture)> _makeWorld({
  _RankingFixture? fixture,
  bool twoAccounts = false,
  MemoryFeedSnapshotStore? snapshots,
}) async {
  final activeFixture = fixture ?? _RankingFixture();
  final container = await signedInApiContainer(
    activeFixture.client(),
    others: [
      if (twoAccounts) const Account(id: '200', userId: 200, name: 'second'),
    ],
    overrides: [
      imageWorkerProvider.overrideWithValue(stalledImageWorker()),
      feedSnapshotStoreProvider.overrideWithValue(
        snapshots ?? MemoryFeedSnapshotStore(),
      ),
    ],
  );
  return (container, activeFixture);
}

/// The ranking route on a compact phone, settled, under the app's prompt host.
Future<GoRouter> _pumpRanking(
  WidgetTester tester,
  ProviderContainer container, [
  String location = '/ranking',
]) async {
  setViewSize(tester, const Size(390, 844));
  final router = pixivRouter(location);
  await tester.pumpWidget(
    localizedRouterApp(
      router,
      container: container,
      builder: promptHostBuilder,
    ),
  );
  await tester.pump();
  await tester.pump();
  await tester.pumpAndSettle();
  return router;
}

void main() {
  test('each mode has independent first page and load-more state', () async {
    final (container, fixture) = await _makeWorld();
    final dayFeed = _feed(RankingMode.day);
    final weekFeed = _feed(RankingMode.week);

    expect((await container.read(dayFeed.future)).ids, [1, 2]);
    expect((await container.read(weekFeed.future)).ids, [1, 2]);
    expect(fixture.requests.map((u) => u.queryParameters['mode']), [
      'day',
      'week',
    ]);

    await container.read(dayFeed.notifier).loadMore();
    final dayAfter = container.read(dayFeed).requireValue;
    final weekAfter = container.read(weekFeed).requireValue;
    expect(dayAfter.ids, [1, 2, 3, 4]);
    expect(weekAfter.ids, [1, 2]);
    expect(weekAfter.exhausted, isFalse);
  });

  test('mismatched next mode is an observable parse error', () async {
    final (container, _) = await _makeWorld(
      fixture: _RankingFixture()..mismatchedNextMode = RankingMode.week,
    );
    final dayFeed = _feed(RankingMode.day);
    final state = await container.read(dayFeed.future);
    expect(state.showInitialError, isTrue);
    expect(state.initialError, isNotNull);
    expect(container.read(dayFeed.notifier).nextCursor, isNull);
  });

  test(
    'account switching resets the mode controller and entity store',
    () async {
      final (container, fixture) = await _makeWorld(twoAccounts: true);
      final provider = _feed(RankingMode.day);
      final firstStore = container.read(illustStoreProvider);
      expect((await container.read(provider.future)).ids, [1, 2]);

      await container.read(accountStoreProvider.notifier).switchAccount('200');
      final second = await container.read(provider.future);
      expect(second.ids, [101, 102]);
      expect(container.read(illustStoreProvider), isNot(same(firstStore)));
      expect(fixture.requests, hasLength(2));
      expect(fixture.requests.last, isNotNull);
    },
  );

  group('ranking date', () {
    final pastDay = DateTime(2025, 10, 1);

    test('a past day is requested and paged with its date', () async {
      final (container, fixture) = await _makeWorld();
      final provider = _feed(RankingMode.day, pastDay);
      await container.read(provider.future);
      await container.read(provider.notifier).loadMore();

      expect(fixture.requests, hasLength(2));
      for (final request in fixture.requests) {
        expect(request.queryParameters['date'], '2025-10-01');
      }
    });

    test('a cursor from another day is rejected', () {
      NextPageRequest cursor(String query) => NextPageParser.parse(
        'https://app-api.pixiv.net/v1/illust/ranking?mode=day$query',
      )!;

      RankingRepository.validateModeCursor(
        cursor('&date=2025-10-01'),
        RankingMode.day,
        date: pastDay,
      );
      for (final (q, d) in [
        ('&date=2025-09-30', pastDay),
        ('', pastDay),
        ('&date=2025-10-01', null),
      ]) {
        expect(
          () => RankingRepository.validateModeCursor(
            cursor(q),
            RankingMode.day,
            date: d,
          ),
          throwsA(isA<NextPageParseError>()),
        );
      }
    });

    test('only the latest ranking writes the cold-start snapshot', () async {
      final snapshots = MemoryFeedSnapshotStore();
      final (container, _) = await _makeWorld(snapshots: snapshots);

      await container.read(_feed(RankingMode.day, pastDay).future);
      await Future<void>.delayed(Duration.zero);
      expect(await snapshots.read('100', 'ranking:day'), isNull);
      expect(await snapshots.read('100', 'ranking:day@2025-10-01'), isNull);

      await container.read(_feed(RankingMode.day).future);
      await Future<void>.delayed(Duration.zero);
      expect(await snapshots.read('100', 'ranking:day'), isNotNull);
    });

    test('pickable days run from the first ranking to yesterday in Japan', () {
      // 2026-10-05 02:00 in Japan is still 2026-10-04 in UTC.
      final now = DateTime.utc(2026, 10, 4, 17);
      expect(rankingLastDate(now: now), DateTime(2026, 10, 4));
      expect(rankingDateOrLatest(DateTime(2026, 10, 4), now: now), isNotNull);
      expect(rankingDateOrLatest(DateTime(2026, 10, 5), now: now), isNull);
      expect(rankingDateOrLatest(DateTime(2007, 9, 13), now: now), isNotNull);
      expect(rankingDateOrLatest(DateTime(2007, 9, 12), now: now), isNull);
    });

    testWidgets('the route carries the day across modes and back to latest', (
      tester,
    ) async {
      final (container, fixture) = await _makeWorld();
      final router = await _pumpRanking(
        tester,
        container,
        '/ranking?mode=day&date=2025-10-01',
      );
      expect(fixture.requests.last.queryParameters['mode'], 'day');
      expect(fixture.requests.last.queryParameters['date'], '2025-10-01');
      expect(find.textContaining('的排行'), findsOneWidget);

      await tester.tap(find.byType(ParfaitTab).at(1));
      await tester.pumpAndSettle();
      expect(router.state.uri.queryParameters['mode'], 'week');
      expect(router.state.uri.queryParameters['date'], '2025-10-01');
      expect(fixture.requests.last.queryParameters['mode'], 'week');
      expect(fixture.requests.last.queryParameters['date'], '2025-10-01');

      await tester.tap(find.text('回到最新'));
      await tester.pumpAndSettle();
      expect(router.state.uri.queryParameters['mode'], 'week');
      expect(router.state.uri.queryParameters.containsKey('date'), isFalse);
      expect(find.text('回到最新'), findsNothing);
      expect(fixture.requests.last.queryParameters.containsKey('date'), false);
    });

    test('invalid or out-of-range ranking dates fall back to latest', () {
      for (final raw in [
        '2999-01-01',
        '2007-09-12',
        '2025-13-01',
        'yesterday',
      ]) {
        expect(
          rankingDateOrLatest(parseApiDate(raw)),
          isNull,
          reason: 'date=$raw',
        );
      }
    });

    testWidgets('invalid date query opens the latest ranking', (tester) async {
      final (container, fixture) = await _makeWorld();
      await _pumpRanking(
        tester,
        container,
        '/ranking?mode=day&date=2999-01-01',
      );
      expect(
        fixture.requests
            .firstWhere((u) => u.queryParameters['mode'] == 'day')
            .queryParameters
            .containsKey('date'),
        false,
      );
      expect(find.text('回到最新'), findsNothing);
    });

    testWidgets('the picker stops at yesterday in Japan', (tester) async {
      final (container, _) = await _makeWorld();
      final router = await _pumpRanking(tester, container);
      await tester.tap(find.byTooltip('全部分类'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('选择日期'));
      await tester.pumpAndSettle();

      final picker = tester.widget<AppDatePickerDialog>(
        find.byType(AppDatePickerDialog),
      );
      expect(picker.firstDate, DateTime(2007, 9, 13));
      expect(picker.lastDate, rankingLastDate());
      expect(picker.initialDate, rankingLastDate());

      await tester.tap(find.text('应用'));
      await tester.pumpAndSettle();
      expect(
        router.state.uri.queryParameters['date'],
        formatApiDate(rankingLastDate()),
      );
      expect(find.text('回到最新'), findsOneWidget);
    });

    testWidgets(
      'ParfaitCalendar animates chevron and month transitions and snaps under reduced motion',
      (tester) async {
        Widget calendar({bool reduce = false}) => MediaQuery(
          data: MediaQueryData(disableAnimations: reduce),
          child: localizedApp(
            body: AppDatePickerDialog(
              firstDate: DateTime(2025, 1, 1),
              lastDate: DateTime(2026, 12, 31),
              initialDate: DateTime(2026, 3, 15),
            ),
          ),
        );
        final cal = find.byType(ParfaitCalendar);
        AnimatedRotation rotation() => tester.widget<AnimatedRotation>(
          find.descendant(of: cal, matching: find.byType(AnimatedRotation)),
        );
        AnimatedSwitcher switcher() => tester.widget<AnimatedSwitcher>(
          find.descendant(of: cal, matching: find.byType(AnimatedSwitcher)),
        );

        await tester.pumpWidget(calendar());
        await tester.pumpAndSettle();
        expect(rotation().turns, 0.0);
        expect(rotation().duration, greaterThan(Duration.zero));
        expect(switcher().duration, greaterThan(Duration.zero));

        // Header toggle rotates chevron and scales/fades into year-month grid.
        await tester.tap(find.text('2026年3月'));
        await tester.pump();
        expect(rotation().turns, 0.5);
        await tester.pump(const Duration(milliseconds: 60));
        expect(
          find.descendant(of: cal, matching: find.byType(ScaleTransition)),
          findsWidgets,
        );
        await tester.pumpAndSettle();

        // Month step slides horizontally with outgoing child pointer-guarded.
        await tester.tap(find.text('2月'));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(UiIcons.chevronLeft));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(
          find.descendant(of: cal, matching: find.byType(SlideTransition)),
          findsWidgets,
        );
        expect(
          find.descendant(of: cal, matching: find.byType(IgnorePointer)),
          findsWidgets,
        );
        await tester.pumpAndSettle();

        // Reduced motion collapses durations to zero while preserving state.
        await tester.pumpWidget(calendar(reduce: true));
        await tester.pump();
        expect(rotation().duration, Duration.zero);
        expect(switcher().duration, Duration.zero);
        await tester.tap(find.text('2026年1月'));
        await tester.pump();
        expect(rotation().turns, 0.5);
        expect(find.text('2026年'), findsOneWidget);
      },
    );
  });

  test('cancel returns an active feed to idle without an error', () async {
    final (container, _) = await _makeWorld(
      fixture: _RankingFixture()..blockResponses = true,
    );
    final dayFeed = _feed(RankingMode.day);
    final future = container.read(dayFeed.future);
    await Future<void>.delayed(Duration.zero);
    container.read(dayFeed.notifier).cancel();
    final state = await future;
    expect(state.initialPhase.name, 'idle');
    expect(state.initialError, isNull);
  });

  group('category sheet', () {
    // A tile's label follows its icon in one Text.rich, so it is matched
    // without the icon's placeholder.
    Finder inSheet(String text) => find.descendant(
      of: find.byType(ParfaitSheet),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            (widget.data ??
                    widget.textSpan?.toPlainText(includePlaceholders: false)) ==
                text,
      ),
    );
    ParfaitTabController tabs(WidgetTester tester) =>
        tester.widget<TabSlideStack>(find.byType(TabSlideStack)).controller;

    testWidgets('an edit updates the tabs, keeps the category and saves', (
      tester,
    ) async {
      final (container, _) = await _makeWorld();
      final router = await _pumpRanking(
        tester,
        container,
        '/ranking?mode=weekR18G',
      );
      expect(tabs(tester).index, 0);

      await tester.tap(find.byTooltip('全部分类'));
      await tester.pumpAndSettle();
      await tester.tap(inSheet('编辑'));
      await tester.pumpAndSettle();
      // Downward drag on a mobile editing sheet must not dismiss it mid-edit.
      await tester.drag(inSheet('我的分类'), const Offset(0, 300));
      await tester.pumpAndSettle();
      expect(find.byType(ParfaitSheet), findsOneWidget);
      Finder hideInSheet(String label) => find.descendant(
        of: find.ancestor(of: inSheet(label), matching: find.byType(Row)).first,
        matching: find.byIcon(UiIcons.close),
      );
      // A shown tile hides only via its trailing × button (not accidental tile tap).
      await tester.tap(hideInSheet('每日'));
      await tester.pumpAndSettle();
      expect(
        container.read(illustRankingCatalog.arrangementProvider).hidden.first,
        RankingMode.day,
      );
      expect(find.widgetWithText(ParfaitTab, '每日'), findsNothing);
      expect(tabs(tester).index, 0, reason: 'R-18G still selected');
      expect(router.state.uri.queryParameters['mode'], 'weekR18G');

      // Shown, then hidden again: the selection moves to its neighbour,
      // and the sheet lists the page's tabs, not the ones it opened with.
      await tester.tap(inSheet('R-18G'));
      await tester.pumpAndSettle();
      expect(tabs(tester).index, 12);
      await tester.tap(hideInSheet('R-18G'));
      await tester.pumpAndSettle();
      expect(router.state.uri.queryParameters['mode'], 'dayFemaleR18');
      await tester.tap(inSheet('完成'));
      await tester.pumpAndSettle();
      expect(inSheet('R-18G'), findsNothing);

      await tester.tap(inSheet('每月'));
      await tester.pumpAndSettle();
      expect(find.byType(ParfaitSheet), findsNothing);
      expect(router.state.uri.queryParameters['mode'], 'month');
      expect(tabs(tester).index, 1);
    });

    testWidgets('an edit made from another branch waits to write the route', (
      tester,
    ) async {
      final (container, _) = await _makeWorld();
      final router = await _pumpRanking(tester, container);
      router.go('/settings');
      await tester.pumpAndSettle();
      // Hides the category on screen in the background ranking page.
      await illustRankingCatalog.saveArrangement(
        container.read(settingsProvider.notifier),
        RankingMode.defaultArrangement.hide(RankingMode.day),
      );
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/settings');

      await tester.tap(
        find.descendant(
          of: find.byType(FuncShellBottomNav),
          matching: find.byIcon(AppIcons.ranking),
        ),
      );
      await tester.pumpAndSettle();
      expect(router.state.uri.queryParameters['mode'], 'week');
    });

    testWidgets('a ranking opened without a mode lands on the last one', (
      tester,
    ) async {
      final (container, fixture) = await _makeWorld();
      await _pumpRanking(tester, container);
      await tester.tap(find.byType(ParfaitTab).at(1));
      await tester.pumpAndSettle();
      // Saved when the app leaves the screen, not on the switch.
      expect(
        container.read(settingsProvider).value!.illustRankingLastMode,
        isNull,
      );
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pumpAndSettle();
      expect(
        container.read(settingsProvider).value!.illustRankingLastMode,
        'week',
      );
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);

      await tester.pumpWidget(const SizedBox());
      await _pumpRanking(tester, container);
      expect(tabs(tester).index, 1);
    });

    testWidgets('refresh failure surfaces a Retry prompt and keeps items', (
      tester,
    ) async {
      final (container, fixture) = await _makeWorld();
      await _pumpRanking(tester, container);
      final before = fixture.requests.length;

      fixture.failRequests = true;
      await container.read(_feed(RankingMode.day).notifier).refresh();
      await tester.pumpAndSettle();
      expect(find.textContaining('刷新失败'), findsOneWidget);
      expect(find.text('ranking 1'), findsOneWidget);

      fixture.failRequests = false;
      await tester.tap(promptAction('重试'));
      await tester.pumpAndSettle();
      expect(fixture.requests.length, greaterThan(before + 1));
    });

    testWidgets(
      'mounts editorial podium for top 3 ranking works across compact and wide viewports',
      (tester) async {
        final (container, _) = await _makeWorld();
        final dayFeed = _feed(RankingMode.day);
        await container.read(dayFeed.future);
        await container.read(dayFeed.notifier).loadMore();

        await _pumpRanking(tester, container);
        void expectPodium({bool hasFourth = false}) {
          expect(
            find.byKey(const Key('ranking-editorial-podium')),
            findsOneWidget,
          );
          for (final rank in const ['#01', '#02', '#03']) {
            expect(find.text(rank), findsOneWidget);
          }
          if (hasFourth) expect(find.text('4'), findsOneWidget);
        }

        expectPodium(hasFourth: true);

        setViewSize(tester, const Size(320, 640));
        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpAndSettle();
        expectPodium();
        final secondCard = find.byWidgetPredicate(
          (w) => w is IllustCard && w.rank == 2,
        );
        expect(
          tester
              .getSize(
                find.descendant(
                  of: secondCard,
                  matching: find.text('ranking 2'),
                ),
              )
              .width,
          greaterThan(80),
        );
        expect(
          tester
              .getSize(
                find.descendant(
                  of: secondCard,
                  matching: find.byType(BookmarkSwitchButton),
                ),
              )
              .height,
          greaterThanOrEqualTo(48),
        );
        expect(
          tester
              .widget<PixivImage>(
                find.descendant(
                  of: secondCard,
                  matching: find.byType(PixivImage),
                ),
              )
              .fit,
          BoxFit.cover,
        );

        tester.platformDispatcher.clearTextScaleFactorTestValue();
        setViewSize(tester, const Size(1280, 800));
        await tester.pumpAndSettle();
        expectPodium();
      },
    );

    testWidgets(
      'ranking tab swipe prepares the 4th tab without evicting before settle',
      (tester) async {
        final (container, _) = await _makeWorld();
        await _pumpRanking(tester, container);
        // Visit week and month so 3 modes are loaded (`_maxLoadedModes = 3`).
        for (final i in [1, 2]) {
          await tester.tap(find.byType(ParfaitTab).at(i));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
        }
        int mountedLists() =>
            find.byType(PagedFeedView, skipOffstage: false).evaluate().length;
        expect(mountedLists(), 3);

        // Starting a drag toward tab 3 loads it without evicting tab 0 mid-swipe.
        final drag = await tester.startGesture(const Offset(350, 420));
        await drag.moveBy(const Offset(-30, 0));
        await drag.moveBy(const Offset(-90, 0));
        await tester.pump();
        expect(mountedLists(), 4);

        // Completing the swipe settles and evicts back down to 3.
        await drag.moveBy(const Offset(-180, 0));
        await drag.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(tabs(tester).index, 3);
        expect(mountedLists(), 3);
      },
    );
  });
}
