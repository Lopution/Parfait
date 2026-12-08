import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:parfait/core/bookmark/bookmark_models.dart';
import 'package:parfait/core/bookmark/bookmark_store.dart';
import 'package:parfait/core/entity/illust_store.dart';
import 'package:parfait/core/history/history_models.dart';
import 'package:parfait/core/history/history_repository.dart';
import 'package:parfait/core/illust/recommended_feed_controller.dart';
import 'package:parfait/core/illust/recommended_repository.dart';
import 'package:parfait/core/network/data_worker.dart';
import 'package:parfait/core/paging/feed_snapshot_store.dart';
import 'package:parfait/core/paging/paged_feed_controller.dart';
import 'package:parfait/core/recommendation/recommendation_models.dart';
import 'package:parfait/core/recommendation/recommendation_providers.dart';
import 'package:parfait/core/recommendation/recommendation_repository.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/core/settings/settings_controller.dart';

import 'helpers/api_responses.dart';
import 'helpers/fake_account.dart';
import 'helpers/fake_settings.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/memory_feed_snapshot_store.dart';
import 'helpers/waits.dart';

const _recKey = (type: RecommendedContentType.illust);
final _emptyIllusts = answer(pageJson('illusts', const []));

Map<String, dynamic> _taggedIllust(
  int id, {
  int authorId = 10,
  String tag = 'cyberpunk',
  String type = 'illust',
  int xRestrict = 0,
  bool bookmarked = false,
}) => {
  ...illustJson(
    id,
    type: type,
    xRestrict: xRestrict,
    bookmarked: bookmarked,
    totalBookmarks: 300,
    totalView: 1500,
  ),
  'user': {
    'id': authorId,
    'name': 'artist$authorId',
    'account': 'a$authorId',
    'profile_image_urls': {'medium': 'https://i.pximg.net/u$authorId.jpg'},
  },
  'tags': [
    {'name': tag},
  ],
};

PixivApi _recApi({
  required ApiRoute recommended,
  ApiRoute? follow,
  ApiRoute? related,
  ApiRoute? bookmarks,
}) => PixivApi({
  ...backgroundRoutes,
  '/v1/illust/recommended': recommended,
  '/v2/illust/follow': ?follow,
  '/v2/illust/related': ?related,
  '/v1/user/bookmarks/illust': ?bookmarks,
});

Future<ProviderContainer> _openRecWorld(
  PixivApi api, {
  RecommendationMode mode = RecommendationMode.personalized,
  bool blockR18 = false,
  MemoryFeedSnapshotStore? snapshots,
  DataWorker dataWorker = const InlineDataWorker(),
}) async {
  await seedSettings(
    AppSettings.defaults().copyWith(
      recommendationMode: mode,
      enableLocalBlockR18: blockR18,
    ),
  );
  final container = await signedInApiContainer(
    api.client,
    dataWorker: dataWorker,
    overrides: [
      if (snapshots != null)
        feedSnapshotStoreProvider.overrideWithValue(snapshots),
    ],
  );
  await container.read(settingsProvider.future);
  return container;
}

void _listenRec(ProviderContainer container) {
  final sub = container.listen(recommendedFeedProvider(_recKey), (_, _) {});
  addTearDown(sub.close);
}

RecommendationSignal _signal(
  int workId, {
  required int authorId,
  required DateTime at,
  String accountId = '100',
  String tag = 'cyberpunk',
  RecommendationSignalKind kind = RecommendationSignalKind.dwell,
  double weight = 1.0,
}) => RecommendationSignal(
  accountId: accountId,
  contentType: RecommendationContentType.illust,
  workSubtype: WorkSubtype.illust,
  workId: workId,
  authorId: authorId,
  authorName: 'artist$authorId',
  signalKind: kind,
  weight: weight,
  tags: [tag],
  occurredAt: at,
);

Future<void> _commitHistory(
  ProviderContainer container, {
  required int id,
  required String title,
  required String author,
  required int authorId,
  required String tag,
  required int seconds,
}) => container
    .read(historyRepositoryProvider)
    .commitView(
      record: HistoryRecord(
        accountId: testerAccount.id,
        contentType: HistoryContentType.illust,
        contentId: id,
        lastViewedAt: DateTime.now().toUtc(),
        visibleDuration: Duration(seconds: seconds),
        snapshot: HistorySnapshot(
          title: title,
          authorName: author,
          authorId: authorId,
          tagsText: tag,
        ),
      ),
      writeLocal: true,
      enqueuePixiv: false,
      unsubmittedPixivDuration: Duration.zero,
    );

Future<MemoryFeedSnapshotStore> _snapshotWith(
  List<int> ids, {
  required Map<int, int> authors,
  required String cursor,
}) async {
  final snapshots = MemoryFeedSnapshotStore();
  await snapshots.write(
    testerAccount.id,
    'recommended:illust:personalized',
    ids: ids,
    entities: {
      'illust': {
        for (final id in ids) '$id': _taggedIllust(id, authorId: authors[id]!),
      },
    },
    cursor: cursor,
  );
  return snapshots;
}

Future<bool> _waitSignals(
  RecommendationRepository repo,
  bool Function(List<RecommendationSignal>) match, {
  int tries = 50,
}) async {
  for (var i = 0; i < tries; i++) {
    await pumpEventQueue();
    final rows = await repo.loadRecentSignals(accountId: testerAccount.id);
    if (match(rows)) return true;
  }
  return false;
}

void main() {
  test(
    'official mode stays untouched even when exploration tilt changes',
    () async {
      final api = _recApi(
        recommended: answer(
          pageJson('illusts', [for (var i = 1; i <= 30; i++) _taggedIllust(i)]),
        ),
      );
      final container = await _openRecWorld(
        api,
        mode: RecommendationMode.official,
      );
      _listenRec(container);

      final state = await container.read(
        recommendedFeedProvider(_recKey).future,
      );
      expect(state.ids.length, 30);
      expect(api.sent('/v2/illust/follow'), isEmpty);
      expect(api.sent('/v2/illust/related'), isEmpty);
      expect(api.sent('/v1/user/bookmarks/illust'), isEmpty);

      // Changing exploration tilt in official mode must NOT refetch.
      await container
          .read(settingsProvider.notifier)
          .patch(
            (s) =>
                s.copyWith(recommendationExploration: ExplorationTilt.explore),
          );
      await pumpEventQueue();
      expect(api.sent('/v1/illust/recommended').length, 1);
    },
  );

  test(
    'dual-network fuses In-Network follow and related seeds, filters subtype, respects cache freshness and 429 fail-open',
    () async {
      var relatedCalls = 0;
      final api = _recApi(
        recommended: (req) {
          final offset =
              int.tryParse(req.url.queryParameters['offset'] ?? '0') ?? 0;
          final start = offset + 1;
          return jsonResponse({
            'illusts': [
              for (var i = start; i < start + 30; i++)
                _taggedIllust(i, authorId: 100 + i, tag: 'generic_$i'),
            ],
            'next_url': offset < 60
                ? 'https://app-api.pixiv.net/v1/illust/recommended?content_type=illust&offset=${offset + 30}'
                : null,
          });
        },
        follow: answer(
          pageJson('illusts', [
            _taggedIllust(8001, authorId: 81),
            _taggedIllust(8002, authorId: 82, type: 'manga'),
          ]),
        ),
        related: (req) {
          relatedCalls++;
          if (req.url.queryParameters['illust_id'] == '502') {
            return http.Response('rate limited', 429);
          }
          return jsonResponse(
            pageJson('illusts', [
              _taggedIllust(9001, authorId: 77),
              _taggedIllust(9002, authorId: 78, type: 'manga'),
            ]),
          );
        },
      );
      final container = await _openRecWorld(api);
      final repo = container.read(recommendationRepositoryProvider);
      final now = DateTime.now().toUtc();
      // Seed 5 positive signals (>= 5 skips cold-start bookmark warmup).
      for (var s = 501; s <= 505; s++) {
        await repo.recordSignal(
          _signal(
            s,
            authorId: 77,
            accountId: testerAccount.id,
            kind: RecommendationSignalKind.bookmark,
            weight: 3.0,
            at: now.subtract(Duration(hours: s - 500)),
          ),
        );
      }

      _listenRec(container);
      final page1 = await container.read(
        recommendedFeedProvider(_recKey).future,
      );
      expect(page1.ids, contains(8001));
      expect(page1.ids, isNot(contains(8002)));
      expect(page1.ids, contains(9001));
      expect(page1.ids, isNot(contains(9002)));
      expect(api.sent('/v2/illust/follow').length, 1);
      expect(relatedCalls, 1);

      // Confirm bookmark state for 9001, then refresh: seed 501 hits cache and
      // fromLocalCache merge must NOT regress confirmed bookmark state.
      const bmKey = BookmarkKey(BookmarkEntityType.illust, 9001);
      final bm = container.read(bookmarkStoreProvider.notifier);
      bm.commit(bm.beginAdd(bmKey, BookmarkRestrict.public)!);

      final notifier = container.read(
        recommendedFeedProvider(_recKey).notifier,
      );
      await notifier.refresh();
      expect(relatedCalls, 1);
      expect(container.read(bookmarkStoreProvider)[bmKey]?.shown, isTrue);

      // Load more triggers seed 502 (429) -> fail-open, feed ok.
      await notifier.loadMore();
      final after429 = container
          .read(recommendedFeedProvider(_recKey))
          .requireValue;
      expect(after429.loadMoreError, isNull);
      expect(after429.ids.length, greaterThan(page1.ids.length));
      expect(relatedCalls, 2);

      // Next loadMore: 429 circuit breaker is open -> zero extra related calls.
      await notifier.loadMore();
      expect(relatedCalls, 2);
    },
  );

  test(
    'refill hops and cold-start snapshot recovery keep cursors monotonic without ApiParseError',
    () async {
      final api = _recApi(
        recommended: (req) {
          final offset =
              int.tryParse(req.url.queryParameters['offset'] ?? '0') ?? 0;
          final start = offset + 1;
          return jsonResponse({
            'illusts': [
              for (var i = start; i < start + 30; i++)
                _taggedIllust(
                  i,
                  authorId: 200 + i,
                  xRestrict: (i - start) < 15 ? 1 : 0,
                ),
            ],
            'next_url': offset < 120
                ? 'https://app-api.pixiv.net/v1/illust/recommended?content_type=illust&offset=${offset + 30}'
                : null,
          });
        },
        follow: (_) => http.Response('upstream error', 500),
        bookmarks: _emptyIllusts,
      );
      final snapshots = await _snapshotWith(
        const [1001, 1002],
        authors: const {1001: 1, 1002: 2},
        cursor: 'rec:1:2',
      );
      final container = await _openRecWorld(
        api,
        blockR18: true,
        snapshots: snapshots,
      );
      _listenRec(container);

      await container.read(recommendedFeedProvider(_recKey).future);
      await turnUntil(() {
        final s = container.read(recommendedFeedProvider(_recKey)).value;
        return s != null &&
            s.refreshPhase == FeedPhase.idle &&
            s.ids.length >= 24;
      });

      await container
          .read(recommendedFeedProvider(_recKey).notifier)
          .loadMore();
      final state = container
          .read(recommendedFeedProvider(_recKey))
          .requireValue;
      expect(state.initialError, isNull);
      expect(state.loadMoreError, isNull);
      expect(state.ids.length, greaterThanOrEqualTo(24));
      final store = container.read(illustStoreProvider);
      for (final id in state.ids) {
        expect(store.get(id)?.xRestrict ?? 0, 0);
      }
      expect(api.sent('/v1/user/bookmarks/illust').length, 1);
    },
  );

  test(
    'signal bridge ingests dwell/clear and removeId/restoreId honors generation fence',
    () async {
      final api = _recApi(
        recommended: answer(
          pageJson('illusts', [
            for (var i = 1; i <= 30; i++) _taggedIllust(i, authorId: i),
          ]),
        ),
        follow: _emptyIllusts,
        bookmarks: _emptyIllusts,
      );
      final container = await _openRecWorld(api);
      container.read(recommendationSignalBridgeProvider);

      await _commitHistory(
        container,
        id: 888,
        title: 'Dwell Work',
        author: 'A',
        authorId: 55,
        tag: 'scenery',
        seconds: 12,
      );
      final recRepo = container.read(recommendationRepositoryProvider);
      expect(
        await _waitSignals(recRepo, (rows) => rows.any((s) => s.workId == 888)),
        isTrue,
      );

      await container.read(historyRepositoryProvider).clear(testerAccount.id);
      expect(
        await _waitSignals(
          recRepo,
          (rows) => rows
              .where((s) => s.signalKind == RecommendationSignalKind.dwell)
              .isEmpty,
        ),
        isTrue,
      );

      _listenRec(container);
      final first = await container.read(
        recommendedFeedProvider(_recKey).future,
      );
      final targetId = first.ids.first;
      final notifier = container.read(
        recommendedFeedProvider(_recKey).notifier,
      );
      final token = notifier.removeId(targetId)!;
      expect(
        container.read(recommendedFeedProvider(_recKey)).requireValue.ids,
        isNot(contains(targetId)),
      );

      notifier.restoreId(targetId, token);
      expect(
        container.read(recommendedFeedProvider(_recKey)).requireValue.ids.first,
        targetId,
      );

      final oldToken = notifier.removeId(targetId)!;
      await notifier.refresh();
      notifier.restoreId(99999, oldToken);
      expect(
        container.read(recommendedFeedProvider(_recKey)).requireValue.ids,
        isNot(contains(99999)),
      );
    },
  );

  test(
    'auto-bootstraps local history and warms up multiple bookmark pages asynchronously',
    () async {
      final api = _recApi(
        recommended: answer(
          pageJson('illusts', [
            for (var i = 1; i <= 10; i++) _taggedIllust(i, authorId: i),
          ]),
        ),
        follow: _emptyIllusts,
        related: _emptyIllusts,
        bookmarks: (req) {
          final offset =
              int.tryParse(req.url.queryParameters['offset'] ?? '0') ?? 0;
          return offset == 0
              ? jsonResponse({
                  'illusts': [
                    _taggedIllust(701, authorId: 71, tag: 'bm_page1'),
                  ],
                  'next_url':
                      'https://app-api.pixiv.net/v1/user/bookmarks/illust?user_id=100&restrict=public&offset=30',
                })
              : jsonResponse(
                  pageJson('illusts', [
                    _taggedIllust(702, authorId: 72, tag: 'bm_page2'),
                  ]),
                );
        },
      );
      final container = await _openRecWorld(api);
      await _commitHistory(
        container,
        id: 601,
        title: 'Old History',
        author: 'HistArtist',
        authorId: 61,
        tag: 'hist_tag',
        seconds: 20,
      );

      _listenRec(container);
      await container.read(recommendedFeedProvider(_recKey).future);

      final recRepo = container.read(recommendationRepositoryProvider);
      expect(
        (await recRepo.readAccountMeta(testerAccount.id)).lastRebuiltAt,
        isNotNull,
      );
      expect(
        await _waitSignals(recRepo, (signals) {
          final ids = {for (final s in signals) s.workId};
          return ids.contains(601) && ids.contains(701) && ids.contains(702);
        }, tries: 60),
        isTrue,
      );
      expect(api.sent('/v1/user/bookmarks/illust').length, 2);
    },
  );

  test(
    'handles malformed official next_url, failed snapshot refresh loadMore cursor, and pooled fetchRevision',
    () async {
      var failRefresh = true;
      var pageCalls = 0;
      final api = _recApi(
        recommended: (_) {
          if (failRefresh) return http.Response('temporary outage', 503);
          pageCalls++;
          return jsonResponse({
            'illusts': [
              for (var i = 1; i <= 35; i++)
                _taggedIllust(
                  pageCalls * 100 + i,
                  authorId: pageCalls * 100 + i,
                ),
            ],
            'next_url': pageCalls == 1
                ? 'https://evil.example.com/v1/illust/recommended?offset=30'
                : null,
          });
        },
        follow: _emptyIllusts,
        bookmarks: _emptyIllusts,
      );
      final snapshots = await _snapshotWith(
        const [9001, 9002],
        authors: const {9001: 901, 9002: 902},
        cursor: 'rec:1:1',
      );
      final container = await _openRecWorld(api, snapshots: snapshots);
      _listenRec(container);

      final restored = await container.read(
        recommendedFeedProvider(_recKey).future,
      );
      expect(restored.ids, [9001, 9002]);
      await turnUntil(
        () =>
            container
                .read(recommendedFeedProvider(_recKey))
                .value
                ?.refreshPhase ==
            FeedPhase.error,
      );

      failRefresh = false;
      final notifier = container.read(
        recommendedFeedProvider(_recKey).notifier,
      );
      await notifier.loadMore();
      final afterFirstLoadMore = container
          .read(recommendedFeedProvider(_recKey))
          .requireValue;
      expect(afterFirstLoadMore.loadMoreError, isNull);
      expect(afterFirstLoadMore.ids.length, greaterThan(2));

      final pooledId = [
        for (var i = 101; i <= 135; i++)
          if (!afterFirstLoadMore.ids.contains(i)) i,
      ].first;
      final bookmarkKey = BookmarkKey(BookmarkEntityType.illust, pooledId);
      final bm = container.read(bookmarkStoreProvider.notifier);
      bm.commit(bm.beginAdd(bookmarkKey, BookmarkRestrict.public)!);
      expect(container.read(bookmarkStoreProvider)[bookmarkKey]?.shown, isTrue);

      await notifier.loadMore();
      final afterSecondLoadMore = container
          .read(recommendedFeedProvider(_recKey))
          .requireValue;
      expect(afterSecondLoadMore.loadMoreError, isNull);
      expect(afterSecondLoadMore.ids, contains(pooledId));
      expect(container.read(bookmarkStoreProvider)[bookmarkKey]?.shown, isTrue);
    },
  );

  test(
    'session cache skips passive profile rebuilds but honors structural soft-dislike immediately',
    () async {
      final api = _recApi(
        recommended: (req) {
          final page = int.tryParse(req.url.queryParameters['p'] ?? '') ?? 1;
          final start = page * 100 + 1;
          return jsonResponse({
            'illusts': [
              for (var i = 0; i < 30; i++)
                _taggedIllust(
                  start + i,
                  authorId: page == 3 && i < 15 ? 999 : (start + i),
                  tag: page == 3 && i < 15 ? 'disliked_tag' : 'cyberpunk',
                ),
            ],
            'next_url': page < 3
                ? 'https://app-api.pixiv.net/v1/illust/recommended?p=${page + 1}'
                : null,
          });
        },
        follow: _emptyIllusts,
        related: _emptyIllusts,
        bookmarks: _emptyIllusts,
      );
      final workerLabels = <String>[];
      final container = await _openRecWorld(
        api,
        dataWorker: _RecordingDataWorker(workerLabels),
      );
      final repo = container.read(recommendationRepositoryProvider);
      final now = DateTime.now().toUtc();
      await repo.recordSignalsBatch([
        for (var i = 1; i <= 12; i++)
          _signal(500 + i, authorId: 500 + i, at: now),
      ]);
      _listenRec(container);
      await container.read(recommendedFeedProvider(_recKey).future);
      int profileBuilds() =>
          workerLabels.where((l) => l == 'rec.profile_and_skip').length;
      expect(profileBuilds(), 1);
      final structuralBefore = repo.structuralVersion;

      // Single passive signal does NOT bump structuralVersion or rebuild profile.
      await repo.recordSignal(
        _signal(901, authorId: 901, tag: 'passive_tag', weight: 0.4, at: now),
      );
      expect(repo.structuralVersion, structuralBefore);
      final notifier = container.read(
        recommendedFeedProvider(_recKey).notifier,
      );
      await notifier.loadMore();
      expect(
        container
            .read(recommendedFeedProvider(_recKey))
            .requireValue
            .loadMoreError,
        isNull,
      );
      expect(profileBuilds(), 1);

      // Structural soft-dislike DOES bump structuralVersion and rebuild profile.
      await repo.addSoftDislikeForWork(
        accountId: '100',
        entity: parseIllust(
          _taggedIllust(9999, authorId: 999, tag: 'disliked_tag'),
        ),
      );
      expect(repo.structuralVersion, greaterThan(structuralBefore));
      await notifier.loadMore();
      final page3 = container
          .read(recommendedFeedProvider(_recKey))
          .requireValue;
      expect(page3.loadMoreError, isNull);
      expect(profileBuilds(), 2);
      final store = container.read(illustStoreProvider);
      final page3Works = [
        for (final id in page3.ids)
          if (id >= 301) store.get(id)!,
      ];
      expect(page3Works, isNotEmpty);
      expect(page3Works.first.user.id, isNot(999));
    },
  );
}

class _RecordingDataWorker implements DataWorker {
  _RecordingDataWorker(this.labels);
  final List<String> labels;
  static const _inner = InlineDataWorker();

  @override
  Future<R> run<I, R>(
    R Function(I input) task,
    I input, {
    required String label,
  }) {
    labels.add(label);
    return _inner.run(task, input, label: label);
  }

  @override
  Future<void> close() => _inner.close();
}
