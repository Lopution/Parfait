/// Ephemeral SQLite caches for the local recommendation engine: shown-item
/// impressions LRU, raw 6-hour `/v2/illust/related` seed cache, and per-account
/// cold-start warm-up cooldown metadata.
library;

import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../entity/illust_entity.dart';
import '../network/data_worker.dart';
import 'recommendation_database.dart';
import 'recommendation_maintenance.dart';
import 'recommendation_models.dart';

List<IllustEntity>? _decodeSeedCacheJson(String payloadJson) {
  try {
    final decoded = jsonDecode(payloadJson);
    if (decoded is! List) return null;
    final entities = <IllustEntity>[];
    for (final item in decoded) {
      if (item is Map<String, dynamic>) {
        try {
          entities.add(IllustEntity.fromJson(item));
        } on Object {
          // Skip malformed cached entry without poisoning the whole cache.
        }
      }
    }
    return entities;
  } on Object {
    return null;
  }
}

String _encodeSeedCacheJson(List<IllustEntity> items) =>
    jsonEncode([for (final item in items) item.toJson()]);

/// Owns the ephemeral cache tables in `recommendation.db` (`rec_impressions`,
/// `rec_seed_cache`, `rec_account_meta`).
class RecommendationCacheStore {
  RecommendationCacheStore({
    required RecommendationDatabase database,
    required DateTime Function() now,
    DataWorker worker = const InlineDataWorker(),
  }) : _database = database,
       _now = now,
       _worker = worker;

  static const int maxImpressionsPerAccount = 1500;
  static const int maxSeedCacheEntriesPerAccount = 24;
  static const int maxItemsPerCachedSeed = 30;
  static const Duration seedCacheTtl = Duration(hours: 6);

  final RecommendationDatabase _database;
  final DateTime Function() _now;
  final DataWorker _worker;

  /// Records shown work entities (ID, author, tags) in a bounded LRU table
  /// (`rec_impressions`) for both seen-repeat suppression and implicit CTR skip
  /// dampening.
  Future<void> recordEntityImpressions({
    required String accountId,
    required Iterable<IllustEntity> entities,
    RecommendationContentType contentType = RecommendationContentType.illust,
  }) async {
    _validateAccount(accountId);
    final items = [
      for (final entity in entities)
        if (entity.id > 0) entity,
    ];
    if (items.isEmpty) return;
    final db = await _database.database;
    final nowMicros = _now().toUtc().microsecondsSinceEpoch;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final entity in items) {
        final tagsText = encodeRecommendationTags([
          for (final t in entity.tags) t.name,
        ]);
        batch.rawInsert(
          '''
          INSERT INTO ${RecommendationDatabase.impressionsTable}
            (account_id, content_type, work_id, author_id, tags_text, last_shown_at, show_count)
          VALUES (?, ?, ?, ?, ?, ?, 1)
          ON CONFLICT(account_id, content_type, work_id) DO UPDATE SET
            author_id = CASE WHEN excluded.author_id > 0 THEN excluded.author_id ELSE author_id END,
            tags_text = COALESCE(excluded.tags_text, tags_text),
            last_shown_at = excluded.last_shown_at,
            show_count = show_count + 1
          ''',
          [
            accountId,
            contentType.storageValue,
            entity.id,
            entity.user.id,
            tagsText,
            nowMicros,
          ],
        );
      }
      await batch.commit(noResult: true);
      await _pruneImpressions(txn, accountId, contentType);
    });
  }

  /// Records shown work IDs in a bounded LRU table (`rec_impressions`).
  Future<void> recordImpressions({
    required String accountId,
    required Iterable<int> workIds,
    RecommendationContentType contentType = RecommendationContentType.illust,
  }) async {
    _validateAccount(accountId);
    final ids = [
      for (final id in workIds)
        if (id > 0) id,
    ];
    if (ids.isEmpty) return;
    final db = await _database.database;
    final nowMicros = _now().toUtc().microsecondsSinceEpoch;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final id in ids) {
        batch.rawInsert(
          '''
          INSERT INTO ${RecommendationDatabase.impressionsTable}
            (account_id, content_type, work_id, last_shown_at, show_count)
          VALUES (?, ?, ?, ?, 1)
          ON CONFLICT(account_id, content_type, work_id) DO UPDATE SET
            last_shown_at = excluded.last_shown_at,
            show_count = show_count + 1
          ''',
          [accountId, contentType.storageValue, id, nowMicros],
        );
      }
      await batch.commit(noResult: true);
      await _pruneImpressions(txn, accountId, contentType);
    });
  }

  Future<void> _pruneImpressions(
    Transaction txn,
    String accountId,
    RecommendationContentType contentType,
  ) async {
    await txn.rawDelete(
      '''
      DELETE FROM ${RecommendationDatabase.impressionsTable}
      WHERE rowid IN (
        SELECT rowid FROM ${RecommendationDatabase.impressionsTable}
        WHERE account_id = ? AND content_type = ?
        ORDER BY last_shown_at DESC
        LIMIT -1 OFFSET ?
      )
      ''',
      [accountId, contentType.storageValue, maxImpressionsPerAccount],
    );
  }

  /// Returns `workId -> showCount` for works shown within [window].
  Future<Map<int, int>> loadRecentImpressions({
    required String accountId,
    RecommendationContentType contentType = RecommendationContentType.illust,
    Duration window = const Duration(days: 7),
  }) async {
    final details = await loadRecentImpressionDetails(
      accountId: accountId,
      contentType: contentType,
      window: window,
    );
    return {for (final item in details) item.workId: item.showCount};
  }

  /// Returns full impression records (including author & tags) within [window].
  Future<List<ImpressionRecord>> loadRecentImpressionDetails({
    required String accountId,
    RecommendationContentType contentType = RecommendationContentType.illust,
    Duration window = const Duration(days: 7),
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final cutoff = _now().toUtc().subtract(window).microsecondsSinceEpoch;
    final rows = await db.query(
      RecommendationDatabase.impressionsTable,
      columns: const ['work_id', 'show_count', 'author_id', 'tags_text'],
      where: 'account_id = ? AND content_type = ? AND last_shown_at >= ?',
      whereArgs: [accountId, contentType.storageValue, cutoff],
    );
    return [
      for (final row in rows)
        ImpressionRecord(
          workId: (row['work_id'] as num).toInt(),
          showCount: (row['show_count'] as num).toInt(),
          authorId: (row['author_id'] as num?)?.toInt() ?? 0,
          tags: splitRecommendationTags(row['tags_text'] as String?),
        ),
    ];
  }

  /// Reads raw cached `/v2/illust/related` entities for [seedWorkId] if still
  /// within [seedCacheTtl]. Returns `null` on miss/expiry, or `const []` when
  /// a cached seed returned zero items.
  Future<List<IllustEntity>?> readSeedCache({
    required String accountId,
    required int seedWorkId,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final rows = await db.query(
      RecommendationDatabase.seedCacheTable,
      columns: const ['fetched_at', 'payload_json'],
      where: 'account_id = ? AND seed_work_id = ?',
      whereArgs: [accountId, seedWorkId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final fetchedAt = DateTime.fromMicrosecondsSinceEpoch(
      (rows.first['fetched_at'] as num).toInt(),
      isUtc: true,
    );
    if (_now().toUtc().difference(fetchedAt) > seedCacheTtl) {
      return null;
    }
    return _worker.run(
      _decodeSeedCacheJson,
      rows.first['payload_json'] as String,
      label: 'rec.seed_cache.decode',
    );
  }

  /// Writes up to [maxItemsPerCachedSeed] raw related works for [seedWorkId],
  /// caching empty responses too so sterile seeds do not repeatedly hit API.
  Future<void> writeSeedCache({
    required String accountId,
    required int seedWorkId,
    required List<IllustEntity> illusts,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final nowMicros = _now().toUtc().microsecondsSinceEpoch;
    final bounded = illusts.take(maxItemsPerCachedSeed).toList(growable: false);
    final encoded = await _worker.run(
      _encodeSeedCacheJson,
      bounded,
      label: 'rec.seed_cache.encode',
    );
    await db.transaction((txn) async {
      await txn.insert(RecommendationDatabase.seedCacheTable, {
        'account_id': accountId,
        'seed_work_id': seedWorkId,
        'fetched_at': nowMicros,
        'payload_json': encoded,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.rawDelete(
        '''
        DELETE FROM ${RecommendationDatabase.seedCacheTable}
        WHERE account_id = ?
          AND seed_work_id NOT IN (
            SELECT seed_work_id FROM ${RecommendationDatabase.seedCacheTable}
            WHERE account_id = ?
            ORDER BY fetched_at DESC
            LIMIT ?
          )
        ''',
        [accountId, accountId, maxSeedCacheEntriesPerAccount],
      );
    });
  }

  Future<RecommendationAccountMeta> readAccountMeta(String accountId) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final rows = await db.query(
      RecommendationDatabase.accountMetaTable,
      where: 'account_id = ?',
      whereArgs: [accountId],
      limit: 1,
    );
    if (rows.isEmpty) return const RecommendationAccountMeta();
    final row = rows.first;
    final warmup = row['bookmark_warmup_at'] as num?;
    final rebuilt = row['last_rebuilt_at'] as num?;
    return RecommendationAccountMeta(
      bookmarkWarmupAt: warmup == null
          ? null
          : DateTime.fromMicrosecondsSinceEpoch(warmup.toInt(), isUtc: true),
      lastRebuiltAt: rebuilt == null
          ? null
          : DateTime.fromMicrosecondsSinceEpoch(rebuilt.toInt(), isUtc: true),
    );
  }

  Future<void> markBookmarkWarmup(String accountId) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final nowMicros = _now().toUtc().microsecondsSinceEpoch;
    await db.rawInsert(
      '''
      INSERT INTO ${RecommendationDatabase.accountMetaTable}
        (account_id, bookmark_warmup_at)
      VALUES (?, ?)
      ON CONFLICT(account_id) DO UPDATE SET
        bookmark_warmup_at = excluded.bookmark_warmup_at
      ''',
      [accountId, nowMicros],
    );
  }

  /// Clears ephemeral caches on account removal (`STORE-14`).
  Future<void> clearEphemeralCaches(String accountId) async {
    _validateAccount(accountId);
    final db = await _database.database;
    await db.transaction((txn) async {
      await txn.delete(
        RecommendationDatabase.seedCacheTable,
        where: 'account_id = ?',
        whereArgs: [accountId],
      );
      await txn.delete(
        RecommendationDatabase.impressionsTable,
        where: 'account_id = ?',
        whereArgs: [accountId],
      );
      await txn.delete(
        RecommendationDatabase.accountMetaTable,
        where: 'account_id = ?',
        whereArgs: [accountId],
      );
    });
  }

  static void _validateAccount(String accountId) {
    if (accountId.trim().isEmpty) {
      throw ArgumentError.value(accountId, 'accountId', 'must not be empty');
    }
  }
}
