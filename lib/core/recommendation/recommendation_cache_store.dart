/// Ephemeral SQLite caches for the local recommendation engine backed by
/// `parfait-storage` (`recommendation.db`): shown-item impressions LRU, raw
/// 6-hour `/v2/illust/related` seed cache, and per-account warm-up metadata.
library;

import 'dart:convert';

import '../entity/illust_entity.dart';
import '../network/data_worker.dart';
import 'recommendation_database.dart';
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
        if (entity.id > 0)
          {
            'work_id': entity.id,
            'author_id': entity.user.id,
            'tags': [for (final t in entity.tags) t.name],
          },
    ];
    if (items.isEmpty) return;
    final db = await _database.database;
    await db.call({
      'op': 'rec_record_entity_impressions',
      'account_id': accountId,
      'entities': items,
      'content_type': contentType.storageValue,
      'now_micros': _now().toUtc().microsecondsSinceEpoch,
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
    await db.call({
      'op': 'rec_record_impressions',
      'account_id': accountId,
      'work_ids': ids,
      'content_type': contentType.storageValue,
      'now_micros': _now().toUtc().microsecondsSinceEpoch,
    });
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
    final rows =
        await db.call({
              'op': 'rec_load_recent_impression_details',
              'account_id': accountId,
              'content_type': contentType.storageValue,
              'cutoff_micros': cutoff,
            })
            as List<Object?>;
    return [
      for (final raw in rows) _impressionFromWire(raw! as Map<String, Object?>),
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
    final payloadJson =
        await db.call({
              'op': 'rec_read_seed_cache_json',
              'account_id': accountId,
              'seed_work_id': seedWorkId,
              'now_micros': _now().toUtc().microsecondsSinceEpoch,
            })
            as String?;
    if (payloadJson == null) return null;
    return _worker.run(
      _decodeSeedCacheJson,
      payloadJson,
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
    final bounded = illusts.take(maxItemsPerCachedSeed).toList(growable: false);
    final encoded = await _worker.run(
      _encodeSeedCacheJson,
      bounded,
      label: 'rec.seed_cache.encode',
    );
    await db.call({
      'op': 'rec_write_seed_cache_json',
      'account_id': accountId,
      'seed_work_id': seedWorkId,
      'payload_json': encoded,
      'now_micros': _now().toUtc().microsecondsSinceEpoch,
    });
  }

  Future<RecommendationAccountMeta> readAccountMeta(String accountId) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final row =
        await db.call({'op': 'rec_read_account_meta', 'account_id': accountId})
            as Map<String, Object?>;
    final warmup = row['bookmark_warmup_at_micros'] as num?;
    final rebuilt = row['last_rebuilt_at_micros'] as num?;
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
    await db.call({
      'op': 'rec_mark_bookmark_warmup',
      'account_id': accountId,
      'now_micros': _now().toUtc().microsecondsSinceEpoch,
    });
  }

  /// Clears ephemeral caches on account removal (`STORE-14`).
  Future<void> clearEphemeralCaches(String accountId) async {
    _validateAccount(accountId);
    final db = await _database.database;
    await db.call({
      'op': 'rec_clear_ephemeral_caches',
      'account_id': accountId,
    });
  }

  static void _validateAccount(String accountId) {
    if (accountId.trim().isEmpty) {
      throw ArgumentError.value(accountId, 'accountId', 'must not be empty');
    }
  }

  static ImpressionRecord _impressionFromWire(Map<String, Object?> row) =>
      ImpressionRecord(
        workId: (row['work_id']! as num).toInt(),
        showCount: (row['show_count']! as num).toInt(),
        authorId: (row['author_id']! as num).toInt(),
        tags: [for (final tag in row['tags']! as List<Object?>) tag! as String],
      );
}
