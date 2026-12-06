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
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/core/settings/settings_controller.dart';

import 'helpers/api_responses.dart';
import 'helpers/fake_account.dart';
import 'helpers/fake_settings.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/memory_feed_snapshot_store.dart';
import 'helpers/waits.dart';

Map<String, dynamic> _taggedIllust(
  int id, {
  int authorId = 10,
  String tag = 'cyberpunk',
  String type = 'illust',
  int xRestrict = 0,
  bool bookmarked = false,
}) {
  final j = illustJson(
    id,
    type: type,
    xRestrict: xRestrict,
    bookmarked: bookmarked,
    totalBookmarks: 300,
    totalView: 1500,
  );
  j['user'] = {
    'id': authorId,
    'name': 'artist$authorId',
    'account': 'a$authorId',
    'profile_image_urls': {'medium': 'https://i.pximg.net/u$authorId.jpg'},
  };
  j['tags'] = [
    {'name': tag},
  ];
  return j;
}

void main() {
  test(
    'official mode stays untouched even when exploration tilt changes',
    () async {
      await seedSettings(
        AppSettings.defaults().copyWith(
          recommendationMode: RecommendationMode.official,
        ),
      );
      final api = PixivApi({
        '/v1/mute/list': answer({
          'muted_tags': <Object>[],
          'muted_users': <Object>[],
        }),
        '/v1/illust/recommended': answer({
          'illusts': [for (var i = 1; i <= 30; i++) _taggedIllust(i)],
          'next_url': null,
        }),
      });
      final container = await signedInApiContainer(api.client);
      await container.read(settingsProvider.future);
      const key = (type: RecommendedContentType.illust);
      final sub = container.listen(recommendedFeedProvider(key), (_, _) {});
      addTearDown(sub.close);

      final state = await container.read(recommendedFeedProvider(key).future);
      expect(state.ids.length, 30);
      expect(api.sent('/v2/illust/follow'), isEmpty);
      expect(api.sent('/v2/illust/related'), isEmpty);
      expect(api.sent('/v1/user/bookmarks/illust'), isEmpty);

      // Changing exploration tilt in official mode must NOT refetch.
      await container
          .read(settingsProvider.notifier)
          .setRecommendationExploration(ExplorationTilt.explore);
      await pumpEventQueue();
      expect(api.sent('/v1/illust/recommended').length, 1);
    },
  );

  test(
    'dual-network fuses In-Network follow and related seeds, filters subtype, respects cache freshness and 429 fail-open',
    () async {
      await seedSettings(
        AppSettings.defaults().copyWith(
          recommendationMode: RecommendationMode.personalized,
        ),
      );
      var relatedCalls = 0;
      final api = PixivApi({
        '/v1/mute/list': answer({
          'muted_tags': <Object>[],
          'muted_users': <Object>[],
        }),
        '/v1/illust/recommended': (req) {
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
        '/v2/illust/follow': answer({
          'illusts': [
            _taggedIllust(8001, authorId: 81, tag: 'cyberpunk'),
            _taggedIllust(8002, authorId: 82, tag: 'cyberpunk', type: 'manga'),
          ],
          'next_url': null,
        }),
        '/v2/illust/related': (req) {
          relatedCalls++;
          final seed = req.url.queryParameters['illust_id'];
          if (seed == '502') {
            return http.Response('rate limited', 429);
          }
          return jsonResponse({
            'illusts': [
              _taggedIllust(
                9001,
                authorId: 77,
                tag: 'cyberpunk',
                bookmarked: false,
              ),
              _taggedIllust(
                9002,
                authorId: 78,
                tag: 'cyberpunk',
                type: 'manga',
              ),
            ],
            'next_url': null,
          });
        },
      });
      final container = await signedInApiContainer(api.client);
      await container.read(settingsProvider.future);
      final repo = container.read(recommendationRepositoryProvider);
      final now = DateTime.now().toUtc();
      // Seed 5 positive signals (>= 5 skips cold-start bookmark warmup).
      for (var s = 501; s <= 505; s++) {
        await repo.recordSignal(
          RecommendationSignal(
            accountId: testerAccount.id,
            contentType: RecommendationContentType.illust,
            workSubtype: WorkSubtype.illust,
            workId: s,
            authorId: 77,
            authorName: 'artist77',
            signalKind: RecommendationSignalKind.bookmark,
            weight: 3.0,
            tags: const ['cyberpunk'],
            occurredAt: now.subtract(Duration(hours: s - 500)),
          ),
        );
      }

      const key = (type: RecommendedContentType.illust);
      final sub = container.listen(recommendedFeedProvider(key), (_, _) {});
      addTearDown(sub.close);

      final page1 = await container.read(recommendedFeedProvider(key).future);
      expect(page1.ids, contains(8001));
      expect(page1.ids, isNot(contains(8002)));
      expect(page1.ids, contains(9001));
      expect(page1.ids, isNot(contains(9002)));
      expect(api.sent('/v2/illust/follow').length, 1);
      expect(relatedCalls, 1);

      // Confirm bookmark state in BookmarkStore for 9001, then refresh: seed
      // 501 hits rec_seed_cache (no second network call) and fromLocalCache
      // merge must NOT regress confirmed bookmark state.
      final bm = container.read(bookmarkStoreProvider.notifier);
      final op = bm.beginAdd(
        const BookmarkKey(BookmarkEntityType.illust, 9001),
        BookmarkRestrict.public,
      )!;
      bm.commit(op);

      await container.read(recommendedFeedProvider(key).notifier).refresh();
      expect(relatedCalls, 1);
      expect(
        container
            .read(bookmarkStoreProvider)[const BookmarkKey(
              BookmarkEntityType.illust,
              9001,
            )]
            ?.shown,
        isTrue,
      );

      // Load more triggers seed 502 which returns 429 -> fail-open, feed ok.
      await container.read(recommendedFeedProvider(key).notifier).loadMore();
      final after429 = container
          .read(recommendedFeedProvider(key))
          .requireValue;
      expect(after429.loadMoreError, isNull);
      expect(after429.ids.length, greaterThan(page1.ids.length));
      expect(relatedCalls, 2);

      // Next loadMore: 429 circuit breaker is open -> zero extra related calls.
      await container.read(recommendedFeedProvider(key).notifier).loadMore();
      expect(relatedCalls, 2);
    },
  );

  test(
    'refill hops and cold-start snapshot recovery keep cursors monotonic without ApiParseError',
    () async {
      await seedSettings(
        AppSettings.defaults().copyWith(
          recommendationMode: RecommendationMode.personalized,
          enableLocalBlockR18: true,
        ),
      );
      final api = PixivApi({
        '/v1/mute/list': answer({
          'muted_tags': <Object>[],
          'muted_users': <Object>[],
        }),
        '/v1/illust/recommended': (req) {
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
        '/v2/illust/follow': (_) => http.Response('upstream error', 500),
        '/v1/user/bookmarks/illust': answer({
          'illusts': <Object>[],
          'next_url': null,
        }),
      });

      final snapshots = MemoryFeedSnapshotStore();
      await snapshots.write(
        testerAccount.id,
        'recommended:illust:personalized',
        ids: const [1001, 1002],
        entities: {
          'illust': {
            '1001': _taggedIllust(1001, authorId: 1),
            '1002': _taggedIllust(1002, authorId: 2),
          },
        },
        cursor: 'rec:1:2',
      );

      final container = await signedInApiContainer(
        api.client,
        overrides: [feedSnapshotStoreProvider.overrideWithValue(snapshots)],
      );
      await container.read(settingsProvider.future);
      const key = (type: RecommendedContentType.illust);
      final sub = container.listen(recommendedFeedProvider(key), (_, _) {});
      addTearDown(sub.close);

      await container.read(recommendedFeedProvider(key).future);
      // Wait for background snapshot refresh (with refill) to settle.
      await turnUntil(() {
        final s = container.read(recommendedFeedProvider(key)).value;
        return s != null &&
            s.refreshPhase == FeedPhase.idle &&
            s.ids.length >= 24;
      });

      await container.read(recommendedFeedProvider(key).notifier).loadMore();
      final state = container.read(recommendedFeedProvider(key)).requireValue;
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
      await seedSettings(
        AppSettings.defaults().copyWith(
          recommendationMode: RecommendationMode.personalized,
        ),
      );
      final api = PixivApi({
        '/v1/mute/list': answer({
          'muted_tags': <Object>[],
          'muted_users': <Object>[],
        }),
        '/v1/illust/recommended': answer({
          'illusts': [
            for (var i = 1; i <= 30; i++) _taggedIllust(i, authorId: i),
          ],
          'next_url': null,
        }),
        '/v2/illust/follow': answer({'illusts': <Object>[], 'next_url': null}),
        '/v1/user/bookmarks/illust': answer({
          'illusts': <Object>[],
          'next_url': null,
        }),
      });
      final container = await signedInApiContainer(api.client);
      await container.read(settingsProvider.future);
      container.read(recommendationSignalBridgeProvider);

      final history = container.read(historyRepositoryProvider);
      await history.commitView(
        record: HistoryRecord(
          accountId: testerAccount.id,
          contentType: HistoryContentType.illust,
          contentId: 888,
          lastViewedAt: DateTime.now().toUtc(),
          visibleDuration: const Duration(seconds: 12),
          snapshot: const HistorySnapshot(
            title: 'Dwell Work',
            authorName: 'A',
            authorId: 55,
            tagsText: 'scenery',
          ),
        ),
        writeLocal: true,
        enqueuePixiv: false,
        unsubmittedPixivDuration: Duration.zero,
      );
      final recRepo = container.read(recommendationRepositoryProvider);
      var hasDwell = false;
      for (var i = 0; i < 50 && !hasDwell; i++) {
        await pumpEventQueue();
        final rows = await recRepo.loadRecentSignals(
          accountId: testerAccount.id,
        );
        hasDwell = rows.any((s) => s.workId == 888);
      }
      expect(hasDwell, isTrue);

      await history.clear(testerAccount.id);
      var dwellCleared = false;
      for (var i = 0; i < 50 && !dwellCleared; i++) {
        await pumpEventQueue();
        final rows = await recRepo.loadRecentSignals(
          accountId: testerAccount.id,
        );
        dwellCleared = rows
            .where((s) => s.signalKind == RecommendationSignalKind.dwell)
            .isEmpty;
      }
      expect(dwellCleared, isTrue);

      const key = (type: RecommendedContentType.illust);
      final sub = container.listen(recommendedFeedProvider(key), (_, _) {});
      addTearDown(sub.close);
      final first = await container.read(recommendedFeedProvider(key).future);
      final targetId = first.ids.first;
      final notifier = container.read(recommendedFeedProvider(key).notifier);
      final token = notifier.removeId(targetId)!;
      expect(
        container.read(recommendedFeedProvider(key)).requireValue.ids,
        isNot(contains(targetId)),
      );

      notifier.restoreId(targetId, token);
      expect(
        container.read(recommendedFeedProvider(key)).requireValue.ids.first,
        targetId,
      );

      final oldToken = notifier.removeId(targetId)!;
      await notifier.refresh();
      notifier.restoreId(99999, oldToken);
      expect(
        container.read(recommendedFeedProvider(key)).requireValue.ids,
        isNot(contains(99999)),
      );
    },
  );

  test(
    'auto-bootstraps local history and warms up multiple bookmark pages asynchronously',
    () async {
      await seedSettings(
        AppSettings.defaults().copyWith(
          recommendationMode: RecommendationMode.personalized,
        ),
      );
      final api = PixivApi({
        '/v1/mute/list': answer({
          'muted_tags': <Object>[],
          'muted_users': <Object>[],
        }),
        '/v1/illust/recommended': answer({
          'illusts': [
            for (var i = 1; i <= 10; i++) _taggedIllust(i, authorId: i),
          ],
          'next_url': null,
        }),
        '/v2/illust/follow': answer({'illusts': <Object>[], 'next_url': null}),
        '/v2/illust/related': answer({'illusts': <Object>[], 'next_url': null}),
        '/v1/user/bookmarks/illust': (req) {
          final offset =
              int.tryParse(req.url.queryParameters['offset'] ?? '0') ?? 0;
          if (offset == 0) {
            return jsonResponse({
              'illusts': [_taggedIllust(701, authorId: 71, tag: 'bm_page1')],
              'next_url':
                  'https://app-api.pixiv.net/v1/user/bookmarks/illust?user_id=100&restrict=public&offset=30',
            });
          }
          return jsonResponse({
            'illusts': [_taggedIllust(702, authorId: 72, tag: 'bm_page2')],
            'next_url': null,
          });
        },
      });
      final container = await signedInApiContainer(api.client);
      await container.read(settingsProvider.future);

      // Seed pre-existing local history before personalized mode is ever opened.
      final history = container.read(historyRepositoryProvider);
      await history.commitView(
        record: HistoryRecord(
          accountId: testerAccount.id,
          contentType: HistoryContentType.illust,
          contentId: 601,
          lastViewedAt: DateTime.now().toUtc(),
          visibleDuration: const Duration(seconds: 20),
          snapshot: const HistorySnapshot(
            title: 'Old History',
            authorName: 'HistArtist',
            authorId: 61,
            tagsText: 'hist_tag',
          ),
        ),
        writeLocal: true,
        enqueuePixiv: false,
        unsubmittedPixivDuration: Duration.zero,
      );

      const key = (type: RecommendedContentType.illust);
      final sub = container.listen(recommendedFeedProvider(key), (_, _) {});
      addTearDown(sub.close);
      await container.read(recommendedFeedProvider(key).future);

      // Local history was auto-bootstrapped immediately on page 1.
      final recRepo = container.read(recommendationRepositoryProvider);
      final meta = await recRepo.readAccountMeta(testerAccount.id);
      expect(meta.lastRebuiltAt, isNotNull);

      // Wait for non-blocking background multi-page bookmark warmup to ingest both pages.
      var hasBothPages = false;
      for (var i = 0; i < 60 && !hasBothPages; i++) {
        await pumpEventQueue();
        final signals = await recRepo.loadRecentSignals(
          accountId: testerAccount.id,
        );
        final ids = {for (final s in signals) s.workId};
        hasBothPages =
            ids.contains(601) && ids.contains(701) && ids.contains(702);
      }
      expect(hasBothPages, isTrue);
      expect(api.sent('/v1/user/bookmarks/illust').length, 2);
    },
  );

  test(
    'handles malformed official next_url, failed snapshot refresh loadMore cursor, and pooled fetchRevision',
    () async {
      await seedSettings(
        AppSettings.defaults().copyWith(
          recommendationMode: RecommendationMode.personalized,
        ),
      );
      var failRefresh = true;
      var pageCalls = 0;
      final api = PixivApi({
        '/v1/mute/list': answer({
          'muted_tags': <Object>[],
          'muted_users': <Object>[],
        }),
        '/v1/illust/recommended': (_) {
          if (failRefresh) {
            return http.Response('temporary outage', 503);
          }
          pageCalls++;
          // Return 35 works so 5 remain pooled for the next loadMore page;
          // include an unallowlisted host in next_url on page 2.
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
        '/v2/illust/follow': answer({'illusts': <Object>[], 'next_url': null}),
        '/v1/user/bookmarks/illust': answer({
          'illusts': <Object>[],
          'next_url': null,
        }),
      });

      final snapshots = MemoryFeedSnapshotStore();
      await snapshots.write(
        testerAccount.id,
        'recommended:illust:personalized',
        ids: const [9001, 9002],
        entities: {
          'illust': {
            '9001': _taggedIllust(9001, authorId: 901),
            '9002': _taggedIllust(9002, authorId: 902),
          },
        },
        cursor: 'rec:1:1',
      );
      final container = await signedInApiContainer(
        api.client,
        overrides: [feedSnapshotStoreProvider.overrideWithValue(snapshots)],
      );
      await container.read(settingsProvider.future);
      const key = (type: RecommendedContentType.illust);
      final sub = container.listen(recommendedFeedProvider(key), (_, _) {});
      addTearDown(sub.close);

      // Snapshot restores [9001, 9002] with cursor 'rec:1:1'; background
      // refresh fails (503), leaving refreshPhase == error and generation == 1.
      final restored = await container.read(
        recommendedFeedProvider(key).future,
      );
      expect(restored.ids, [9001, 9002]);
      await turnUntil(
        () =>
            container.read(recommendedFeedProvider(key)).value?.refreshPhase ==
            FeedPhase.error,
      );

      // Recovery loadMore must advance past 'rec:1:1' (no duplicate cursor error)
      // and treat malformed next_url as official-exhausted without wedging.
      failRefresh = false;
      await container.read(recommendedFeedProvider(key).notifier).loadMore();
      final afterFirstLoadMore = container
          .read(recommendedFeedProvider(key))
          .requireValue;
      expect(afterFirstLoadMore.loadMoreError, isNull);
      expect(afterFirstLoadMore.ids.length, greaterThan(2));

      // Confirm a bookmark on one of the 5 remaining pooled works (101..135)
      // before the next loadMore commits it from the pool.
      final pooledId = [
        for (var i = 101; i <= 135; i++)
          if (!afterFirstLoadMore.ids.contains(i)) i,
      ].first;
      final bookmarkKey = BookmarkKey(BookmarkEntityType.illust, pooledId);
      final bm = container.read(bookmarkStoreProvider.notifier);
      bm.commit(bm.beginAdd(bookmarkKey, BookmarkRestrict.public)!);
      expect(container.read(bookmarkStoreProvider)[bookmarkKey]?.shown, isTrue);

      // Next loadMore serves the remaining 5 pooled works under their Page-1
      // fetchRevision, so the confirmed bookmark MUST NOT be overwritten.
      await container.read(recommendedFeedProvider(key).notifier).loadMore();
      final afterSecondLoadMore = container
          .read(recommendedFeedProvider(key))
          .requireValue;
      expect(afterSecondLoadMore.loadMoreError, isNull);
      expect(afterSecondLoadMore.ids, contains(pooledId));
      expect(container.read(bookmarkStoreProvider)[bookmarkKey]?.shown, isTrue);
    },
  );

  test(
    'session cache skips passive profile rebuilds but honors structural soft-dislike immediately',
    () async {
      await seedSettings(
        AppSettings.defaults().copyWith(
          recommendationMode: RecommendationMode.personalized,
        ),
      );
      final api = PixivApi({
        '/v1/mute/list': answer({
          'muted_tags': <Object>[],
          'muted_users': <Object>[],
        }),
        '/v1/illust/recommended': (req) {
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
        '/v2/illust/follow': answer({'illusts': <Object>[], 'next_url': null}),
        '/v2/illust/related': answer({'illusts': <Object>[], 'next_url': null}),
        '/v1/user/bookmarks/illust': answer({
          'illusts': <Object>[],
          'next_url': null,
        }),
      });
      final workerLabels = <String>[];
      final container = await signedInApiContainer(
        api.client,
        dataWorker: _RecordingDataWorker(workerLabels),
      );
      await container.read(settingsProvider.future);
      final repo = container.read(recommendationRepositoryProvider);
      final now = DateTime.now().toUtc();
      // Seed >= 10 distinct works so the profile is established.
      await repo.recordSignalsBatch([
        for (var i = 1; i <= 12; i++)
          RecommendationSignal(
            accountId: '100',
            contentType: RecommendationContentType.illust,
            workSubtype: WorkSubtype.illust,
            workId: 500 + i,
            authorId: 500 + i,
            authorName: 'artist${500 + i}',
            signalKind: RecommendationSignalKind.dwell,
            weight: 1.0,
            tags: const ['cyberpunk'],
            occurredAt: now,
          ),
      ]);
      const key = (type: RecommendedContentType.illust);
      final sub = container.listen(recommendedFeedProvider(key), (_, _) {});
      addTearDown(sub.close);
      await container.read(recommendedFeedProvider(key).future);
      int profileBuilds() =>
          workerLabels.where((l) => l == 'rec.profile_and_skip').length;
      expect(profileBuilds(), 1);
      final structuralBefore = repo.structuralVersion;

      // Single passive signal does NOT bump structuralVersion or rebuild profile on loadMore.
      await repo.recordSignal(
        RecommendationSignal(
          accountId: '100',
          contentType: RecommendationContentType.illust,
          workSubtype: WorkSubtype.illust,
          workId: 901,
          authorId: 901,
          authorName: 'artist901',
          signalKind: RecommendationSignalKind.dwell,
          weight: 0.4,
          tags: const ['passive_tag'],
          occurredAt: now,
        ),
      );
      expect(repo.structuralVersion, structuralBefore);
      await container.read(recommendedFeedProvider(key).notifier).loadMore();
      expect(
        container.read(recommendedFeedProvider(key)).requireValue.loadMoreError,
        isNull,
      );
      expect(profileBuilds(), 1);

      // Structural soft-dislike DOES bump structuralVersion and rebuilds profile immediately.
      await repo.addSoftDislikeForWork(
        accountId: '100',
        entity: parseIllust(
          _taggedIllust(9999, authorId: 999, tag: 'disliked_tag'),
        ),
      );
      expect(repo.structuralVersion, greaterThan(structuralBefore));
      await container.read(recommendedFeedProvider(key).notifier).loadMore();
      final page3 = container.read(recommendedFeedProvider(key)).requireValue;
      expect(page3.loadMoreError, isNull);
      expect(profileBuilds(), 2);
      final store = container.read(illustStoreProvider);
      final page3Works = [
        for (final id in page3.ids)
          if (id >= 301) store.get(id)!,
      ];
      expect(page3Works, isNotEmpty);
      // Non-disliked authors from page 3 rank ahead of soft-disliked author 999.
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
