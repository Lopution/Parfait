/// Account-scoped SQLite repository for durable recommendation signals, soft
/// dislikes, user profile suppressions, local rebuilds, and backup sync.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:sqflite/sqflite.dart';

import '../entity/illust_entity.dart';
import '../history/history_repository.dart';
import '../network/data_worker.dart';
import '../watchlater/watch_later_repository.dart';
import 'recommendation_cache_store.dart';
import 'recommendation_database.dart';
import 'recommendation_maintenance.dart';
import 'recommendation_models.dart';
import 'taste_profile_engine.dart';

/// Persists durable recommendation state and delegates ephemeral cache tables
/// (`rec_impressions`, `rec_seed_cache`, `rec_account_meta`) to
/// [RecommendationCacheStore].
class RecommendationRepository {
  RecommendationRepository({
    required RecommendationDatabase database,
    DateTime Function()? now,
    DataWorker worker = const InlineDataWorker(),
  }) : _database = database,
       _now = now ?? _defaultNow {
    _cache = RecommendationCacheStore(
      database: database,
      now: _now,
      worker: worker,
    );
  }

  static DateTime _defaultNow() => clock.now();
  static const int maxSignalsPerAccount = 2000;
  static const double maxSoftPenalty = 3.0;
  static const double workTagSoftPenalty = 0.8;
  static const double workAuthorSoftPenalty = 1.2;

  final RecommendationDatabase _database;
  final DateTime Function() _now;
  late final RecommendationCacheStore _cache;
  final _changes = StreamController<String>.broadcast();
  final _dislikeChanges = StreamController<String>.broadcast();
  int _changeVersion = 0;

  /// Monotonic counter incremented on every durable state mutation.
  int get changeVersion => _changeVersion;

  /// Emits the affected `accountId` on durable writes; [dislikeChanges] fires
  /// only when soft dislikes may have changed.
  Stream<String> get changes => _changes.stream;
  Stream<String> get dislikeChanges => _dislikeChanges.stream;

  void _emitChange(String accountId, {bool dislikes = false}) {
    _changeVersion++;
    if (!_changes.isClosed) _changes.add(accountId);
    if (dislikes && !_dislikeChanges.isClosed) _dislikeChanges.add(accountId);
  }

  void dispose() {
    unawaited(_changes.close());
    unawaited(_dislikeChanges.close());
  }

  /// Records or updates one positive interaction signal.
  ///
  /// For [RecommendationSignalKind.dwell], preserves the stronger decayed
  /// weight (`max(decayedOld, newWeight)`) so a brief return glance never
  /// erases an earlier deep view.
  Future<void> recordSignal(RecommendationSignal signal) async {
    _validateAccount(signal.accountId);
    if (signal.workId <= 0 || signal.weight <= 0) return;
    final db = await _database.database;
    final occurredAtMicros = signal.occurredAt.toUtc().microsecondsSinceEpoch;
    final tagsText = encodeRecommendationTags(signal.tags);

    await db.transaction((txn) async {
      var effectiveWeight = signal.weight;
      var effectiveSubtype = signal.workSubtype;
      var effectiveAuthorId = signal.authorId;
      var effectiveAuthorName = signal.authorName;
      var effectiveTagsText = tagsText;

      if (signal.signalKind == RecommendationSignalKind.dwell) {
        final existing = await txn.query(
          RecommendationDatabase.signalsTable,
          columns: const [
            'weight',
            'occurred_at',
            'work_subtype',
            'author_id',
            'author_name',
            'tags_text',
          ],
          where:
              'account_id = ? AND content_type = ? AND work_id = ? AND signal_kind = ?',
          whereArgs: [
            signal.accountId,
            signal.contentType.storageValue,
            signal.workId,
            signal.signalKind.storageValue,
          ],
          limit: 1,
        );
        if (existing.isNotEmpty) {
          final row = existing.first;
          final oldWeight = (row['weight'] as num).toDouble();
          final oldMicros = (row['occurred_at'] as num).toInt();
          final elapsed = Duration(
            microseconds: math.max(0, occurredAtMicros - oldMicros),
          );
          final decayedOld =
              oldWeight *
              recencyDecay(
                elapsed,
                halfLifeDays: TasteProfileEngine.signalHalfLifeDays,
              );
          effectiveWeight = math.max(decayedOld, signal.weight);
          if (effectiveSubtype == WorkSubtype.unknown) {
            effectiveSubtype = WorkSubtype.fromStorage(row['work_subtype']);
          }
          if (effectiveAuthorId <= 0) {
            effectiveAuthorId = (row['author_id'] as num?)?.toInt() ?? 0;
          }
          if (effectiveAuthorName.isEmpty) {
            effectiveAuthorName = (row['author_name'] as String?) ?? '';
          }
          if ((effectiveTagsText == null || effectiveTagsText.isEmpty) &&
              row['tags_text'] is String) {
            effectiveTagsText = row['tags_text'] as String;
          }
        }
      }

      await txn.insert(RecommendationDatabase.signalsTable, {
        'account_id': signal.accountId,
        'content_type': signal.contentType.storageValue,
        'work_subtype': effectiveSubtype.storageValue,
        'work_id': signal.workId,
        'author_id': effectiveAuthorId,
        'author_name': effectiveAuthorName,
        'signal_kind': signal.signalKind.storageValue,
        'weight': effectiveWeight,
        'tags_text': effectiveTagsText,
        'occurred_at': occurredAtMicros,
      }, conflictAlgorithm: ConflictAlgorithm.replace);

      await pruneRecommendationSignals(
        txn,
        signal.accountId,
        signal.contentType,
        maxSignalsPerAccount,
      );
    });
    _emitChange(signal.accountId);
  }

  /// Inserts a batch of non-dwell positive signals (e.g. bookmark warm-up) in
  /// one transaction and emits a single change notification per account.
  Future<void> recordSignalsBatch(List<RecommendationSignal> signals) async {
    final valid = [
      for (final s in signals)
        if (s.accountId.trim().isNotEmpty && s.workId > 0 && s.weight > 0) s,
    ];
    if (valid.isEmpty) return;
    final db = await _database.database;
    final touched = <(String, RecommendationContentType)>{};
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final signal in valid) {
        touched.add((signal.accountId, signal.contentType));
        batch.insert(RecommendationDatabase.signalsTable, {
          'account_id': signal.accountId,
          'content_type': signal.contentType.storageValue,
          'work_subtype': signal.workSubtype.storageValue,
          'work_id': signal.workId,
          'author_id': signal.authorId,
          'author_name': signal.authorName,
          'signal_kind': signal.signalKind.storageValue,
          'weight': signal.weight,
          'tags_text': encodeRecommendationTags(signal.tags),
          'occurred_at': signal.occurredAt.toUtc().microsecondsSinceEpoch,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
      for (final (accountId, contentType) in touched) {
        await pruneRecommendationSignals(
          txn,
          accountId,
          contentType,
          maxSignalsPerAccount,
        );
      }
    });
    for (final accountId in {for (final (id, _) in touched) id}) {
      _emitChange(accountId);
    }
  }

  Future<void> removeSignalsForWork({
    required String accountId,
    required RecommendationContentType contentType,
    required int workId,
    required Iterable<RecommendationSignalKind> signalKinds,
  }) async {
    _validateAccount(accountId);
    final kinds = [for (final k in signalKinds) k.storageValue];
    if (kinds.isEmpty) return;
    final db = await _database.database;
    final placeholders = List.filled(kinds.length, '?').join(', ');
    final deleted = await db.delete(
      RecommendationDatabase.signalsTable,
      where:
          'account_id = ? AND content_type = ? AND work_id = ? '
          'AND signal_kind IN ($placeholders)',
      whereArgs: [accountId, contentType.storageValue, workId, ...kinds],
    );
    if (deleted > 0) _emitChange(accountId);
  }

  Future<void> removeSignalsForWorks({
    required String accountId,
    required RecommendationContentType contentType,
    required Iterable<int> workIds,
    required RecommendationSignalKind signalKind,
  }) async {
    _validateAccount(accountId);
    if (await removeRecommendationSignalsForWorks(
          db: await _database.database,
          accountId: accountId,
          contentType: contentType,
          workIds: workIds,
          signalKind: signalKind,
        ) >
        0) {
      _emitChange(accountId);
    }
  }

  Future<void> removeSignal({
    required String accountId,
    required RecommendationContentType contentType,
    required int workId,
    required RecommendationSignalKind signalKind,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final deleted = await db.delete(
      RecommendationDatabase.signalsTable,
      where:
          'account_id = ? AND content_type = ? AND work_id = ? AND signal_kind = ?',
      whereArgs: [
        accountId,
        contentType.storageValue,
        workId,
        signalKind.storageValue,
      ],
    );
    if (deleted > 0) _emitChange(accountId);
  }

  Future<void> removeSignalsByKind({
    required String accountId,
    required RecommendationContentType contentType,
    required RecommendationSignalKind signalKind,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final deleted = await db.delete(
      RecommendationDatabase.signalsTable,
      where: 'account_id = ? AND content_type = ? AND signal_kind = ?',
      whereArgs: [accountId, contentType.storageValue, signalKind.storageValue],
    );
    if (deleted > 0) _emitChange(accountId);
  }

  Future<List<RecommendationSignal>> loadRecentSignals({
    required String accountId,
    RecommendationContentType contentType = RecommendationContentType.illust,
    int limit = maxSignalsPerAccount,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final rows = await db.query(
      RecommendationDatabase.signalsTable,
      where: 'account_id = ? AND content_type = ?',
      whereArgs: [accountId, contentType.storageValue],
      orderBy: 'occurred_at DESC, id DESC',
      limit: limit,
    );
    return [for (final row in rows) _signalFromRow(row)];
  }

  /// Records a soft dislike for [entity] plus decaying penalties for its author
  /// and top rare tags in one transaction, returning an exact rollback token
  /// for Undo (`FB-07`).
  Future<SoftDislikeUndoToken> addSoftDislikeForWork({
    required String accountId,
    required IllustEntity entity,
    RecommendationContentType contentType = RecommendationContentType.illust,
    TagFoldTable? tagFold,
  }) async {
    _validateAccount(accountId);
    final nowMicros = _now().toUtc().microsecondsSinceEpoch;
    final rareTags = extractRareWorkTags(entity, tagFold: tagFold);
    final targetUpdates =
        <
          ({
            SoftDislikeTargetKind kind,
            String key,
            String label,
            double delta,
            bool replace,
          })
        >[
          (
            kind: SoftDislikeTargetKind.work,
            key: '${entity.id}',
            label: entity.title,
            delta: 1.0,
            replace: true,
          ),
          if (entity.user.id > 0)
            (
              kind: SoftDislikeTargetKind.author,
              key: '${entity.user.id}',
              label: entity.user.name,
              delta: workAuthorSoftPenalty,
              replace: false,
            ),
          for (final (key, display) in rareTags)
            (
              kind: SoftDislikeTargetKind.tag,
              key: key,
              label: display,
              delta: workTagSoftPenalty,
              replace: false,
            ),
        ];

    final db = await _database.database;
    final previousRows = <SoftDislikeEntry>[];
    final touchedKeys = <(SoftDislikeTargetKind, String)>[];

    await db.transaction((txn) async {
      for (final update in targetUpdates) {
        touchedKeys.add((update.kind, update.key));
        final existing = await txn.query(
          RecommendationDatabase.softDislikesTable,
          where:
              'account_id = ? AND content_type = ? AND target_kind = ? AND target_key = ?',
          whereArgs: [
            accountId,
            contentType.storageValue,
            update.kind.storageValue,
            update.key,
          ],
          limit: 1,
        );
        var nextPenalty = update.delta;
        if (existing.isNotEmpty) {
          final prev = _softDislikeFromRow(existing.first);
          previousRows.add(prev);
          if (!update.replace) {
            nextPenalty = math.min(maxSoftPenalty, prev.penalty + update.delta);
          }
        }
        await txn.insert(RecommendationDatabase.softDislikesTable, {
          'account_id': accountId,
          'content_type': contentType.storageValue,
          'target_kind': update.kind.storageValue,
          'target_key': update.key,
          'display_label': update.label,
          'penalty': nextPenalty,
          'created_at': nowMicros,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });

    _emitChange(accountId, dislikes: true);
    return SoftDislikeUndoToken(
      accountId: accountId,
      contentType: contentType,
      touchedKeys: touchedKeys,
      previousRows: previousRows,
    );
  }

  /// Atomically rolls back [token] without erasing penalties from earlier works.
  Future<void> undoSoftDislike(SoftDislikeUndoToken token) async {
    _validateAccount(token.accountId);
    final db = await _database.database;
    await db.transaction((txn) async {
      for (final (kind, key) in token.touchedKeys) {
        await txn.delete(
          RecommendationDatabase.softDislikesTable,
          where:
              'account_id = ? AND content_type = ? AND target_kind = ? AND target_key = ?',
          whereArgs: [
            token.accountId,
            token.contentType.storageValue,
            kind.storageValue,
            key,
          ],
        );
      }
      for (final prev in token.previousRows) {
        await txn.insert(
          RecommendationDatabase.softDislikesTable,
          _softDislikeColumns(token.accountId, prev),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
    _emitChange(token.accountId, dislikes: true);
  }

  Future<SoftDislikeEntry?> removeSoftDislike({
    required String accountId,
    required SoftDislikeTargetKind targetKind,
    required String targetKey,
    RecommendationContentType contentType = RecommendationContentType.illust,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    SoftDislikeEntry? removed;
    await db.transaction((txn) async {
      final rows = await txn.query(
        RecommendationDatabase.softDislikesTable,
        where:
            'account_id = ? AND content_type = ? AND target_kind = ? AND target_key = ?',
        whereArgs: [
          accountId,
          contentType.storageValue,
          targetKind.storageValue,
          targetKey,
        ],
        limit: 1,
      );
      if (rows.isEmpty) return;
      removed = _softDislikeFromRow(rows.first);
      await txn.delete(
        RecommendationDatabase.softDislikesTable,
        where:
            'account_id = ? AND content_type = ? AND target_kind = ? AND target_key = ?',
        whereArgs: [
          accountId,
          contentType.storageValue,
          targetKind.storageValue,
          targetKey,
        ],
      );
    });
    if (removed != null) _emitChange(accountId, dislikes: true);
    return removed;
  }

  Future<void> upsertSoftDislike({
    required String accountId,
    required SoftDislikeEntry entry,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    await db.insert(
      RecommendationDatabase.softDislikesTable,
      _softDislikeColumns(accountId, entry),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _emitChange(accountId, dislikes: true);
  }

  Future<List<SoftDislikeEntry>> loadSoftDislikes({
    required String accountId,
    RecommendationContentType? contentType,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final rows = await db.query(
      RecommendationDatabase.softDislikesTable,
      where: contentType == null
          ? 'account_id = ?'
          : 'account_id = ? AND content_type = ?',
      whereArgs: contentType == null
          ? [accountId]
          : [accountId, contentType.storageValue],
      orderBy: 'created_at DESC',
    );
    return [for (final row in rows) _softDislikeFromRow(row)];
  }

  Future<Set<int>> loadDislikedWorkIds({
    required String accountId,
    RecommendationContentType contentType = RecommendationContentType.illust,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final cutoff = _now()
        .toUtc()
        .subtract(const Duration(days: TasteProfileEngine.workDislikeTtlDays))
        .microsecondsSinceEpoch;
    final rows = await db.query(
      RecommendationDatabase.softDislikesTable,
      columns: const ['target_key'],
      where:
          'account_id = ? AND content_type = ? AND target_kind = ? AND created_at >= ?',
      whereArgs: [
        accountId,
        contentType.storageValue,
        SoftDislikeTargetKind.work.storageValue,
        cutoff,
      ],
    );
    return {for (final row in rows) ?int.tryParse(row['target_key'] as String)};
  }

  Future<void> addSuppression({
    required String accountId,
    required ProfileSuppression suppression,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    await db.insert(
      RecommendationDatabase.suppressionsTable,
      _suppressionColumns(accountId, suppression),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _emitChange(accountId);
  }

  Future<void> removeSuppression({
    required String accountId,
    required ProfileSuppressionKind targetKind,
    required String targetKey,
    RecommendationContentType contentType = RecommendationContentType.illust,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final deleted = await db.delete(
      RecommendationDatabase.suppressionsTable,
      where:
          'account_id = ? AND content_type = ? AND target_kind = ? AND target_key = ?',
      whereArgs: [
        accountId,
        contentType.storageValue,
        targetKind.storageValue,
        targetKey,
      ],
    );
    if (deleted > 0) _emitChange(accountId);
  }

  Future<List<ProfileSuppression>> loadSuppressions({
    required String accountId,
    RecommendationContentType? contentType,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final rows = await db.query(
      RecommendationDatabase.suppressionsTable,
      where: contentType == null
          ? 'account_id = ?'
          : 'account_id = ? AND content_type = ?',
      whereArgs: contentType == null
          ? [accountId]
          : [accountId, contentType.storageValue],
      orderBy: 'created_at DESC',
    );
    return [for (final row in rows) _suppressionFromRow(row)];
  }

  Future<void> recordEntityImpressions({
    required String accountId,
    required Iterable<IllustEntity> entities,
    RecommendationContentType contentType = RecommendationContentType.illust,
  }) => _cache.recordEntityImpressions(
    accountId: accountId,
    entities: entities,
    contentType: contentType,
  );

  Future<void> recordImpressions({
    required String accountId,
    required Iterable<int> workIds,
    RecommendationContentType contentType = RecommendationContentType.illust,
  }) => _cache.recordImpressions(
    accountId: accountId,
    workIds: workIds,
    contentType: contentType,
  );

  Future<Map<int, int>> loadRecentImpressions({
    required String accountId,
    RecommendationContentType contentType = RecommendationContentType.illust,
    Duration window = const Duration(days: 7),
  }) => _cache.loadRecentImpressions(
    accountId: accountId,
    contentType: contentType,
    window: window,
  );

  Future<List<ImpressionRecord>> loadRecentImpressionDetails({
    required String accountId,
    RecommendationContentType contentType = RecommendationContentType.illust,
    Duration window = const Duration(days: 7),
  }) => _cache.loadRecentImpressionDetails(
    accountId: accountId,
    contentType: contentType,
    window: window,
  );

  Future<List<IllustEntity>?> readSeedCache({
    required String accountId,
    required int seedWorkId,
  }) => _cache.readSeedCache(accountId: accountId, seedWorkId: seedWorkId);

  Future<void> writeSeedCache({
    required String accountId,
    required int seedWorkId,
    required List<IllustEntity> illusts,
  }) => _cache.writeSeedCache(
    accountId: accountId,
    seedWorkId: seedWorkId,
    illusts: illusts,
  );

  Future<RecommendationAccountMeta> readAccountMeta(String accountId) =>
      _cache.readAccountMeta(accountId);

  Future<void> markBookmarkWarmup(String accountId) =>
      _cache.markBookmarkWarmup(accountId);

  Future<void> clearEphemeralCaches(String accountId) =>
      _cache.clearEphemeralCaches(accountId);

  /// Rebuilds `'dwell'` and `'watch_later'` signals from `history.db` and
  /// `watchlater.db` atomically while preserving explicit bookmark/download/
  /// warmup signals, soft dislikes, and suppressions.
  Future<int> rebuildFromLocalSources({
    required String accountId,
    required HistoryRepository historyRepository,
    required WatchLaterRepository watchLaterRepository,
    IllustEntity? Function(int id)? lookupEntity,
  }) async {
    _validateAccount(accountId);
    final count = await rebuildRecommendationSignals(
      db: await _database.database,
      accountId: accountId,
      now: _now(),
      maxSignalsPerAccount: maxSignalsPerAccount,
      historyRepository: historyRepository,
      watchLaterRepository: watchLaterRepository,
      lookupEntity: lookupEntity,
    );
    _emitChange(accountId);
    return count;
  }

  Future<RecommendationBackupData> exportBackup(String accountId) async {
    _validateAccount(accountId);
    return RecommendationBackupData(
      softDislikes: await loadSoftDislikes(accountId: accountId),
      suppressions: await loadSuppressions(accountId: accountId),
    );
  }

  Future<void> mergeBackup({
    required String accountId,
    required RecommendationBackupData data,
  }) async {
    _validateAccount(accountId);
    if (data.isEmpty) return;
    await mergeRecommendationBackup(
      db: await _database.database,
      accountId: accountId,
      data: data,
    );
    _emitChange(accountId, dislikes: data.softDislikes.isNotEmpty);
  }

  Future<void> replaceBackup({
    required String accountId,
    required RecommendationBackupData data,
  }) async {
    _validateAccount(accountId);
    await replaceRecommendationBackup(
      db: await _database.database,
      accountId: accountId,
      data: data,
    );
    _emitChange(accountId, dislikes: true);
  }

  Future<void> clearAccountData(String accountId) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final nowMicros = _now().toUtc().microsecondsSinceEpoch;
    await db.transaction((txn) async {
      for (final table in const [
        RecommendationDatabase.signalsTable,
        RecommendationDatabase.softDislikesTable,
        RecommendationDatabase.suppressionsTable,
        RecommendationDatabase.impressionsTable,
        RecommendationDatabase.seedCacheTable,
      ]) {
        await txn.delete(
          table,
          where: 'account_id = ?',
          whereArgs: [accountId],
        );
      }
      // Keep cooldown/rebuild timestamps stamped so the next personalized load
      // does not immediately re-import old history or bypass the 7-day warmup
      // cooldown after an explicit user clear.
      await txn.rawInsert(
        '''
        INSERT INTO ${RecommendationDatabase.accountMetaTable}
          (account_id, bookmark_warmup_at, last_rebuilt_at)
        VALUES (?, ?, ?)
        ON CONFLICT(account_id) DO UPDATE SET
          bookmark_warmup_at = excluded.bookmark_warmup_at,
          last_rebuilt_at = excluded.last_rebuilt_at
        ''',
        [accountId, nowMicros, nowMicros],
      );
    });
    _emitChange(accountId, dislikes: true);
  }

  static void _validateAccount(String accountId) {
    if (accountId.trim().isEmpty) {
      throw ArgumentError.value(accountId, 'accountId', 'must not be empty');
    }
  }

  static Map<String, Object?> _softDislikeColumns(
    String accountId,
    SoftDislikeEntry entry,
  ) => {
    'account_id': accountId,
    'content_type': entry.contentType.storageValue,
    'target_kind': entry.targetKind.storageValue,
    'target_key': entry.targetKey,
    'display_label': entry.displayLabel,
    'penalty': entry.penalty,
    'created_at': entry.createdAt.toUtc().microsecondsSinceEpoch,
  };

  static Map<String, Object?> _suppressionColumns(
    String accountId,
    ProfileSuppression item,
  ) => {
    'account_id': accountId,
    'content_type': item.contentType.storageValue,
    'target_kind': item.targetKind.storageValue,
    'target_key': item.targetKey,
    'display_label': item.displayLabel,
    'created_at': item.createdAt.toUtc().microsecondsSinceEpoch,
  };

  static DateTime _utcMicros(Object? raw) =>
      DateTime.fromMicrosecondsSinceEpoch((raw as num).toInt(), isUtc: true);

  static RecommendationSignal _signalFromRow(Map<String, Object?> row) =>
      RecommendationSignal(
        accountId: row['account_id'] as String,
        contentType: RecommendationContentType.fromStorage(row['content_type']),
        workSubtype: WorkSubtype.fromStorage(row['work_subtype']),
        workId: (row['work_id'] as num).toInt(),
        authorId: (row['author_id'] as num?)?.toInt() ?? 0,
        authorName: (row['author_name'] as String?) ?? '',
        signalKind: RecommendationSignalKind.fromStorage(row['signal_kind']),
        weight: (row['weight'] as num).toDouble(),
        tags: splitRecommendationTags(row['tags_text'] as String?),
        occurredAt: _utcMicros(row['occurred_at']),
      );

  static SoftDislikeEntry _softDislikeFromRow(Map<String, Object?> row) =>
      SoftDislikeEntry(
        contentType: RecommendationContentType.fromStorage(row['content_type']),
        targetKind: SoftDislikeTargetKind.fromStorage(row['target_kind']),
        targetKey: row['target_key'] as String,
        displayLabel: (row['display_label'] as String?) ?? '',
        penalty: (row['penalty'] as num).toDouble(),
        createdAt: _utcMicros(row['created_at']),
      );

  static ProfileSuppression _suppressionFromRow(Map<String, Object?> row) =>
      ProfileSuppression(
        contentType: RecommendationContentType.fromStorage(row['content_type']),
        targetKind: ProfileSuppressionKind.fromStorage(row['target_kind']),
        targetKey: row['target_key'] as String,
        displayLabel: (row['display_label'] as String?) ?? '',
        createdAt: _utcMicros(row['created_at']),
      );
}
