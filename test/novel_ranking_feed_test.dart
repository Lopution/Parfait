import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:parfait/core/paging/feed_snapshot_store.dart';
import 'package:parfait/core/paging/paged_feed_controller.dart';
import 'package:parfait/core/novel/novel_ranking_feed_controller.dart';
import 'package:parfait/core/novel/novel_repository.dart';
import 'package:parfait/core/novel/novel_store.dart';

import 'helpers/fake_account.dart';
import 'helpers/memory_feed_snapshot_store.dart';
import 'helpers/novel_ranking_fixture.dart';

Future<(ProviderContainer, NovelRankingFixture)> _makeWorld([
  NovelRankingFixture? fixture,
]) async {
  final activeFixture = fixture ?? NovelRankingFixture();
  final container = await signedInApiContainer(
    activeFixture.client(),
    overrides: [
      feedSnapshotStoreProvider.overrideWithValue(MemoryFeedSnapshotStore()),
    ],
  );
  return (container, activeFixture);
}

AsyncNotifierProvider<PagedFeedController, PagedFeedState> _feed(
  NovelRankingMode mode, [
  DateTime? date,
]) => novelRankingFeedProvider((mode: mode, date: date));

void main() {
  test('each mode has independent first page and load-more state', () async {
    final (container, fixture) = await _makeWorld();
    final dayFeed = _feed(NovelRankingMode.day);
    final weekFeed = _feed(NovelRankingMode.week);

    final day = await container.read(dayFeed.future);
    final week = await container.read(weekFeed.future);
    expect(day.ids, [1, 2]);
    expect(week.ids, [1, 2]);
    expect(fixture.requests.map((u) => u.path), [
      '/v1/novel/ranking',
      '/v1/novel/ranking',
    ]);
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

  test('entities land in the novel store under ranking ids', () async {
    final (container, _) = await _makeWorld();
    await container.read(_feed(NovelRankingMode.day).future);
    final store = container.read(novelStoreProvider);
    expect(store[1]?.title, 'novel ranking 1');
    expect(store[2]?.id, 2);
  });

  test('mismatched next mode is an observable parse error', () async {
    final (container, _) = await _makeWorld(
      NovelRankingFixture()..mismatchedNextMode = NovelRankingMode.week,
    );
    final dayFeed = _feed(NovelRankingMode.day);
    final state = await container.read(dayFeed.future);
    expect(state.showInitialError, isTrue);
    expect(state.initialError, isNotNull);
    expect(container.read(dayFeed.notifier).nextCursor, isNull);
  });

  group('ranking date', () {
    final pastDay = DateTime(2025, 10, 1);

    test('a past day is requested and paged with its date', () async {
      final (container, fixture) = await _makeWorld();
      final provider = _feed(NovelRankingMode.day, pastDay);
      await container.read(provider.future);
      await container.read(provider.notifier).loadMore();

      expect(fixture.requests, hasLength(2));
      for (final request in fixture.requests) {
        expect(request.queryParameters['date'], '2025-10-01');
      }
    });

    test('a cursor from another day is rejected', () async {
      final (container, _) = await _makeWorld();
      final repository = container.read(novelRepositoryProvider);
      const base = 'https://app-api.pixiv.net/v1/novel/ranking?mode=day';
      bool valid(String query, [DateTime? date]) =>
          repository.validateRankingCursor(
            NovelRankingMode.day,
            cursor: '$base$query',
            date: date,
          );

      expect(valid('&date=2025-10-01', pastDay), isTrue);
      expect(valid('&date=2025-09-30', pastDay), isFalse);
      expect(valid('', pastDay), isFalse);
      expect(valid('&date=2025-10-01'), isFalse);
    });
  });
}
