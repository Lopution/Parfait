import 'package:material_ui/material_ui.dart';

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:parfait/core/novel/reader_settings.dart';
import 'package:parfait/core/settings/preference_keys.dart';
import 'package:parfait/core/watchlist/watchlist_models.dart';
import 'package:parfait/app/widgets/watchlist_toggle.dart';
import 'package:parfait/features/watchlist/watchlist_page.dart';

import 'helpers/fake_account.dart';
import 'helpers/watchlist_world.dart';
import 'helpers/prompt_host.dart';
import 'helpers/localized_app.dart';
import 'helpers/test_preferences.dart';

import 'package:parfait/app/icons/ui_icons.dart';

Widget _app(Widget child) =>
    localizedApp(locale: null, builder: promptHostBuilder, home: child);

Map<String, Object?> _series(
  int id,
  String title,
  int authorId,
  String author,
  int? latestId, {
  int? count,
  bool includeNullUrl = false,
}) => {
  'id': id,
  'title': title,
  'user': {'id': authorId, 'name': author},
  'latest_content_id': latestId,
  'published_content_count': ?count,
  if (includeNullUrl) 'url': null,
};

Future<GoRouter> _pumpWatchlist(
  WidgetTester tester,
  ProviderContainer container,
) async {
  final router = GoRouter(
    initialLocation: '/recommended',
    routes: [
      GoRoute(path: '/recommended', builder: (_, _) => const WatchlistPage()),
      GoRoute(
        path: '/recommended/novel-series/:seriesId',
        builder: (_, state) =>
            Text('novel series ${state.pathParameters['seriesId']}'),
      ),
      GoRoute(
        path: '/recommended/novel/:novelId',
        builder: (_, state) => Text('novel ${state.pathParameters['novelId']}'),
      ),
      GoRoute(
        path: '/recommended/illust/:illustId',
        builder: (_, state) =>
            Scaffold(body: Text('illust ${state.pathParameters['illustId']}')),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    localizedRouterApp(
      router,
      container: container,
      locale: null,
      builder: promptHostBuilder,
    ),
  );
  await tester.pumpAndSettle();
  return router;
}

void main() {
  testWidgets('watchlist page lists entries under both type tabs; a novel '
      "series' actions open its contents and continue where read", (
    tester,
  ) async {
    final fixture = WatchlistFixture()
      ..mangaSeries = [
        _series(
          9,
          'Series Nine',
          5,
          'author-a',
          777,
          count: 3,
          includeNullUrl: true,
        ),
      ]
      ..novelSeries = [_series(21, 'Novel Series', 7, 'author-b', 900)];
    final (container, _) = await makeWatchlistWorld(fixture: fixture);
    final router = await _pumpWatchlist(tester, container);

    expect(find.text('Series Nine'), findsOneWidget);
    expect(find.textContaining('author-a'), findsWidgets);
    // No read cursor exists yet — the series counts as unseen.
    expect(find.text('New'), findsOneWidget);

    // The novel tab serves the novel watchlist.
    await tester.tapText('Novel');
    expect(find.text('Novel Series'), findsOneWidget);
    // Its actions open the series' contents; nothing read, no continue.
    await tester.tapAndSettle(find.byIcon(UiIcons.more));
    expect(find.text('Continue reading'), findsNothing);
    await tester.tapText('Open contents');
    expect(find.text('novel series 21'), findsOneWidget);

    // A novel of it read before, the actions continue there.
    router.pop();
    await container
        .read(novelSeriesLastReadStoreProvider)
        .write(testerAccount.id, 21, 905);
    await tester.pumpAndSettle();
    await tester.tapAndSettle(find.byIcon(UiIcons.more));
    await tester.tapText('Continue reading');
    expect(find.text('novel 905'), findsOneWidget);
  });

  testWidgets('toggle reports failure through PromptHost even after unmount', (
    tester,
  ) async {
    final fixture = WatchlistFixture()
      ..mutationStatus = 403
      ..hold = Completer<void>();
    final (container, _) = await makeWatchlistWorld(fixture: fixture);
    const key = WatchlistKey(WatchlistType.manga, 9);
    final showToggle = ValueNotifier<bool>(true);
    addTearDown(showToggle.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _app(
          Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: showToggle,
              builder: (_, visible, _) => visible
                  ? const Center(child: WatchlistToggle(seriesKey: key))
                  : const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Follow series'));
    await tester.pump();
    // Unmount WatchlistToggle while the request is still in flight.
    showToggle.value = false;
    await tester.pump();

    fixture.hold!.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('Series follow action failed'), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('a seen cursor that fails to save still opens the work', (
    tester,
  ) async {
    final preferences = IntWriteFailingPreferences();
    final fixture = WatchlistFixture()
      ..mangaSeries = [_series(9, 'Series Nine', 5, 'author-a', 777)];
    final (container, _) = await makeWatchlistWorld(
      fixture: fixture,
      preferences: preferences,
    );
    await _pumpWatchlist(tester, container);

    await tester.tapText('Series Nine');

    expect(find.text('illust 777'), findsOneWidget);
    expect(preferences.intWrites, [777]);
  });

  testWidgets(
    'watchlist load-more retries via FeedTail, removal updates in place with error restore, and novel without latest opens series',
    (tester) async {
      final fixture = WatchlistFixture()
        ..mangaSeries = [
          _series(9, 'Manga Nine', 5, 'author-a', 777),
          _series(10, 'Manga Ten', 6, 'author-b', 778),
          for (var i = 1; i <= 6; i++)
            _series(100 + i, 'Manga Extra $i', 50 + i, 'author-$i', 800 + i),
        ]
        ..mangaNextUrl = 'https://app-api.pixiv.net/v1/watchlist/manga?offset=2'
        ..mangaNextSeries = [_series(11, 'Manga Eleven', 7, 'author-c', 779)]
        ..failNextPageOnce = true
        ..mutationStatus = 400
        ..novelSeries = [_series(33, 'No Latest Novel', 8, 'author-d', null)];
      final (container, _) = await makeWatchlistWorld(fixture: fixture);
      await _pumpWatchlist(tester, container);

      // Trigger load-more failure, then retry via FeedTail's Retry button.
      final listScrollable = find.descendant(
        of: find.bySubtype<ListView>(),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.text('Retry'),
        300,
        scrollable: listScrollable,
      );
      await tester.pumpAndSettle();
      expect(find.text('Retry'), findsOneWidget);
      await tester.tapText('Retry');
      await tester.scrollUntilVisible(
        find.text('Manga Eleven'),
        300,
        scrollable: listScrollable,
      );
      expect(find.text('Manga Eleven'), findsOneWidget);

      // Scroll back to the top for in-place removal checks on Manga Nine.
      await tester.scrollUntilVisible(
        find.text('Manga Nine'),
        -300,
        scrollable: listScrollable,
      );
      await tester.pumpAndSettle();
      expect(find.text('Manga Nine'), findsOneWidget);

      // Failed removal restores entry and surfaces error without reloading page 1.
      int getCount() => fixture.requests.where((r) => r.method == 'GET').length;
      final getCountBefore = getCount();
      await tester.tapAndSettle(find.byIcon(UiIcons.more).first);
      await tester.tapText('Unfollow series');
      expect(find.text('Manga Nine'), findsOneWidget);
      expect(find.textContaining('Unfollow series'), findsOneWidget);
      expect(getCount(), getCountBefore);

      // Confirmed removal drops only that entry in place without re-fetching GET.
      fixture.mutationStatus = 200;
      await tester.tapAndSettle(find.byIcon(UiIcons.more).first);
      await tester.tapText('Unfollow series');
      expect(find.text('Manga Nine'), findsNothing);
      expect(find.text('Manga Ten'), findsOneWidget);
      expect(getCount(), getCountBefore);

      // Novel watchlist entry without latestContentId falls back to novel series.
      await tester.tapText('Novel');
      await tester.tapText('No Latest Novel');
      expect(find.text('novel series 33'), findsOneWidget);
    },
  );

  testWidgets(
    'novel menu refresh blocks re-entrant opens and never bleeds across slot reuse',
    (tester) async {
      final prefs = GatedPreferences(
        keys: {PreferenceKeys.novelSeriesLastRead},
      );
      final fixture = WatchlistFixture()
        ..novelSeries = [
          _series(21, 'Novel A', 7, 'author-a', 900),
          _series(22, 'Novel B', 8, 'author-b', 910),
        ];
      final (container, _) = await makeWatchlistWorld(
        fixture: fixture,
        preferences: prefs,
      );
      await _pumpWatchlist(tester, container);
      await tester.tapText('Novel');

      await container
          .read(novelSeriesLastReadStoreProvider)
          .write(testerAccount.id, 21, 905);

      final gate = Completer<void>();
      prefs.readGate = gate.future;
      final readsBefore = prefs.reads;
      await tester.tap(find.byIcon(UiIcons.more).first);
      await tester.pump();
      await tester.tap(find.byIcon(UiIcons.more).first);
      await tester.pump();
      expect(prefs.reads, readsBefore + 1);
      expect(find.text('Continue reading'), findsNothing);

      prefs.readGate = null;
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('Continue reading'), findsOneWidget);

      // Remove Novel A so slot 0 is reused by Novel B (which has no last-read).
      await tester.tapText('Unfollow series');
      expect(find.text('Novel A'), findsNothing);
      expect(find.text('Novel B'), findsOneWidget);

      await tester.tapAndSettle(find.byIcon(UiIcons.more).first);
      expect(find.text('Continue reading'), findsNothing);
    },
  );
}
