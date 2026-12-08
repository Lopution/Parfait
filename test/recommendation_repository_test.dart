import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/core/backup/backup_envelope.dart';
import 'package:parfait/core/history/history_database.dart';
import 'package:parfait/core/history/history_models.dart';
import 'package:parfait/core/history/history_repository.dart';
import 'package:parfait/core/recommendation/recommendation_database.dart';
import 'package:parfait/core/recommendation/recommendation_models.dart';
import 'package:parfait/core/recommendation/recommendation_repository.dart';
import 'package:parfait/core/watchlater/watch_later_database.dart';
import 'package:parfait/core/watchlater/watch_later_repository.dart';

import 'helpers/illust_fixtures.dart';

void main() {
  late RecommendationDatabase db;
  late RecommendationRepository repo;
  late DateTime currentNow;

  setUp(() {
    currentNow = DateTime.utc(2026, 12, 3, 12);
    db = RecommendationDatabase();
    repo = RecommendationRepository(database: db, now: () => currentNow);
  });

  tearDown(() async {
    repo.dispose();
    await db.close();
  });

  RecommendationSignal signal(
    int workId,
    RecommendationSignalKind kind,
    double weight,
    String tag, {
    String accountId = 'acc1',
    int authorId = 10,
    String authorName = 'A',
    DateTime? occurredAt,
  }) => RecommendationSignal(
    accountId: accountId,
    contentType: RecommendationContentType.illust,
    workSubtype: WorkSubtype.illust,
    workId: workId,
    authorId: authorId,
    authorName: authorName,
    signalKind: kind,
    weight: weight,
    tags: [tag],
    occurredAt: occurredAt ?? currentNow,
  );

  test('dwell upsert keeps max decayed weight and isolates accounts', () async {
    await repo.recordSignal(
      signal(
        42,
        RecommendationSignalKind.dwell,
        1.6,
        'cyberpunk',
        authorId: 7,
        occurredAt: currentNow.subtract(const Duration(days: 1)),
      ),
    );
    // A brief 3s glance a day later must not clobber the stronger decayed dwell.
    await repo.recordSignal(
      signal(42, RecommendationSignalKind.dwell, 0.4, 'cyberpunk', authorId: 7),
    );
    await repo.recordSignal(
      signal(
        99,
        RecommendationSignalKind.bookmark,
        3.0,
        'mecha',
        accountId: 'acc2',
        authorId: 8,
        authorName: 'B',
      ),
    );

    final acc1Signals = await repo.loadRecentSignals(accountId: 'acc1');
    final acc2Signals = await repo.loadRecentSignals(accountId: 'acc2');
    expect(acc1Signals.single.weight, greaterThan(1.4));
    expect(acc2Signals.single.workId, 99);
  });

  test(
    'multi-work soft dislike Undo restores prior shared author/tag penalties',
    () async {
      final workA = parseIllust(illustJson(101));
      final workB = parseIllust(illustJson(102));

      await repo.addSoftDislikeForWork(accountId: 'acc1', entity: workA);
      final tokenB = await repo.addSoftDislikeForWork(
        accountId: 'acc1',
        entity: workB,
      );

      final beforeUndo = await repo.loadSoftDislikes(accountId: 'acc1');
      final authorBefore = beforeUndo.firstWhere(
        (e) =>
            e.targetKind == SoftDislikeTargetKind.author && e.targetKey == '99',
      );
      expect(authorBefore.penalty, closeTo(2.4, 0.01));

      // Undoing work B must restore author 99 back to work A's penalty, not delete it.
      await repo.undoSoftDislike(tokenB);
      final afterUndo = await repo.loadSoftDislikes(accountId: 'acc1');
      expect(
        afterUndo
            .where((e) => e.targetKind == SoftDislikeTargetKind.work)
            .map((e) => e.targetKey),
        ['101'],
      );
      final authorAfter = afterUndo.firstWhere(
        (e) =>
            e.targetKind == SoftDislikeTargetKind.author && e.targetKey == '99',
      );
      expect(authorAfter.penalty, closeTo(1.2, 0.01));
    },
  );

  test(
    'raw seed cache caches empty hits, expires after TTL and respects clearEphemeralCaches',
    () async {
      final entity = parseIllust(illustJson(501));
      await repo.writeSeedCache(
        accountId: 'acc1',
        seedWorkId: 10,
        illusts: [entity],
      );
      await repo.writeSeedCache(
        accountId: 'acc1',
        seedWorkId: 11,
        illusts: const [],
      );

      final hit = await repo.readSeedCache(accountId: 'acc1', seedWorkId: 10);
      final emptyHit = await repo.readSeedCache(
        accountId: 'acc1',
        seedWorkId: 11,
      );
      expect(hit?.single.id, 501);
      expect(emptyHit, isEmpty);

      // Advance beyond 6h TTL -> cache miss.
      currentNow = currentNow.add(const Duration(hours: 7));
      expect(
        await repo.readSeedCache(accountId: 'acc1', seedWorkId: 10),
        isNull,
      );

      // Durable soft dislikes survive clearEphemeralCaches.
      await repo.addSoftDislikeForWork(accountId: 'acc1', entity: entity);
      await repo.markBookmarkWarmup('acc1');
      await repo.clearEphemeralCaches('acc1');
      expect((await repo.readAccountMeta('acc1')).bookmarkWarmupAt, isNull);
      expect(await repo.loadDislikedWorkIds(accountId: 'acc1'), {501});
    },
  );

  test(
    'rebuildFromLocalSources ingests history (with null authorId) and watch later',
    () async {
      final historyDb = HistoryDatabase();
      final historyRepo = HistoryRepository(
        database: historyDb,
        now: () => currentNow,
      );
      final watchLaterDb = WatchLaterDatabase();
      final watchLaterRepo = WatchLaterRepository(
        database: watchLaterDb,
        now: () => currentNow,
      );
      addTearDown(() async {
        historyRepo.dispose();
        await historyDb.close();
        await watchLaterDb.close();
      });

      await historyRepo.upsert(
        HistoryRecord(
          accountId: 'acc1',
          contentType: HistoryContentType.illust,
          contentId: 700,
          lastViewedAt: currentNow,
          visibleDuration: const Duration(seconds: 15),
          snapshot: const HistorySnapshot(
            title: 'Legacy',
            authorName: 'Old',
            authorId: null,
            tagsText: '風景\nscenery',
          ),
        ),
      );
      await watchLaterRepo.add(
        'acc1',
        parseIllust(illustJson(701, type: 'manga')),
      );

      final count = await repo.rebuildFromLocalSources(
        accountId: 'acc1',
        historyRepository: historyRepo,
        watchLaterRepository: watchLaterRepo,
      );
      expect(count, 2);
      final signals = await repo.loadRecentSignals(accountId: 'acc1');
      expect(
        signals.map((s) => (s.workId, s.authorId, s.workSubtype)),
        containsAll([
          (700, 0, WorkSubtype.unknown),
          (701, 99, WorkSubtype.manga),
        ]),
      );
    },
  );

  test(
    'BackupEnvelope round-trips recommendation data and handles legacy files',
    () async {
      final data = RecommendationBackupData(
        softDislikes: [
          SoftDislikeEntry(
            contentType: RecommendationContentType.illust,
            targetKind: SoftDislikeTargetKind.work,
            targetKey: '42',
            displayLabel: 'Work 42',
            penalty: 1.0,
            createdAt: currentNow,
          ),
        ],
        suppressions: [
          ProfileSuppression(
            contentType: RecommendationContentType.illust,
            targetKind: ProfileSuppressionKind.author,
            targetKey: '99',
            displayLabel: 'Artist 99',
            createdAt: currentNow,
          ),
        ],
      );
      final envelope = BackupEnvelope(
        exportedAt: currentNow,
        accountId: 'acc1',
        settings: const {},
        recommendation: data,
      );
      final parsed = BackupEnvelope.parse(envelope.encode());
      expect(parsed.recommendation?.softDislikes.single.targetKey, '42');
      expect(
        parsed.recommendation?.suppressions.single.displayLabel,
        'Artist 99',
      );

      await repo.mergeBackup(accountId: 'acc1', data: parsed.recommendation!);
      final exported = await repo.exportBackup('acc1');
      expect(exported.softDislikes.single.targetKey, '42');
      expect(exported.suppressions.single.targetKey, '99');

      // Legacy envelope without `recommendation` key parses as null.
      final legacy = BackupEnvelope(exportedAt: currentNow, settings: const {});
      expect(BackupEnvelope.parse(legacy.encode()).recommendation, isNull);
    },
  );

  test(
    'clearAccountData stamps cooldown meta and removeSignalsForWork clears live + warmup bookmarks',
    () async {
      await repo.recordSignalsBatch([
        signal(801, RecommendationSignalKind.bookmarkWarmup, 2.2, 'tagA'),
        signal(801, RecommendationSignalKind.bookmark, 5.0, 'tagA'),
      ]);
      await repo.removeSignalsForWork(
        accountId: 'acc1',
        contentType: RecommendationContentType.illust,
        workId: 801,
        signalKinds: const [
          RecommendationSignalKind.bookmark,
          RecommendationSignalKind.bookmarkWarmup,
        ],
      );
      expect(await repo.loadRecentSignals(accountId: 'acc1'), isEmpty);

      await repo.recordSignal(
        signal(802, RecommendationSignalKind.dwell, 2.0, 'tagB'),
      );
      await repo.clearAccountData('acc1');
      expect(await repo.loadRecentSignals(accountId: 'acc1'), isEmpty);
      final meta = await repo.readAccountMeta('acc1');
      expect(meta.lastRebuiltAt, isNotNull);
      expect(meta.bookmarkWarmupAt, isNotNull);
    },
  );
}
