/// Row-level access for `feed_snapshots` owned by [FeedDatabase] via
/// `parfait-storage::feeds`.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../platform/app_storage_paths.dart';
import 'feed_database.dart';
import 'feed_snapshot_codec.dart';

/// One decoded `feed_snapshots` row.
class FeedSnapshot {
  const FeedSnapshot({
    required this.ids,
    required this.entities,
    required this.savedAt,
    this.cursor,
    this.snapshotVersion = 1,
  });

  final List<int> ids;
  final Map<String, Object?> entities;
  final String? cursor;
  final DateTime savedAt;
  final int snapshotVersion;
}

/// Undecoded `feed_snapshots` row returned by [FeedSnapshotStore.readRaw] so
/// callers can offload JSON decoding and entity construction to `DataWorker`.
class RawFeedSnapshot {
  const RawFeedSnapshot({
    required this.idsJson,
    required this.entitiesJson,
    required this.savedAt,
    this.cursor,
    this.snapshotVersion = 1,
  });

  final String idsJson;
  final String entitiesJson;
  final String? cursor;
  final DateTime savedAt;
  final int snapshotVersion;
}

/// CRUD, expiry and per-account LRU eviction for feed snapshots.
class FeedSnapshotStore {
  FeedSnapshotStore({
    required FeedDatabase database,
    DateTime Function()? now,
    this.maxEntriesPerAccount = 64,
  }) : _database = database,
       _now = now ?? DateTime.now;

  static const maxAge = Duration(hours: 24);

  final FeedDatabase _database;
  final DateTime Function() _now;
  final int maxEntriesPerAccount;

  int get discardedCount => _discardedCount;
  int _discardedCount = 0;

  Future<RawFeedSnapshot?> readRaw(
    String accountId,
    String feedKey, {
    Duration maxAge = maxAge,
  }) async {
    final db = await _database.database;
    final res =
        (await db.call({
              'op': 'feeds_read_raw',
              'account_id': accountId,
              'feed_key': feedKey,
              'now_ms': _now().millisecondsSinceEpoch,
              'max_age_ms': maxAge.inMilliseconds,
            }))!
            as Map<String, Object?>;
    final outcome = res['outcome']! as String;
    if (outcome == 'discarded') {
      _discardedCount++;
      return null;
    }
    if (outcome != 'hit') return null;
    final snap = res['snapshot']! as Map<String, Object?>;
    return RawFeedSnapshot(
      idsJson: snap['ids_json']! as String,
      entitiesJson: snap['entities_json']! as String,
      cursor: snap['cursor'] as String?,
      savedAt: DateTime.fromMillisecondsSinceEpoch(
        (snap['saved_at_ms']! as num).toInt(),
      ),
      snapshotVersion: (snap['snapshot_version']! as num).toInt(),
    );
  }

  Future<void> discardCorrupt(String accountId, String feedKey) async {
    _discardedCount++;
    final db = await _database.database;
    await db.call({
      'op': 'feeds_discard_corrupt',
      'account_id': accountId,
      'feed_key': feedKey,
    });
  }

  Future<FeedSnapshot?> read(
    String accountId,
    String feedKey, {
    Duration maxAge = maxAge,
  }) async {
    final raw = await readRaw(accountId, feedKey, maxAge: maxAge);
    if (raw == null) return null;
    final snapshot = _decodeRaw(raw);
    if (snapshot == null) {
      await discardCorrupt(accountId, feedKey);
      return null;
    }
    return snapshot;
  }

  FeedSnapshot? _decodeRaw(RawFeedSnapshot raw) {
    try {
      final ids = [
        for (final id in jsonDecode(raw.idsJson) as List<dynamic>) id as int,
      ];
      final entities = jsonDecode(raw.entitiesJson) as Map<String, Object?>;
      return FeedSnapshot(
        ids: ids,
        entities: entities,
        cursor: raw.cursor,
        savedAt: raw.savedAt,
        snapshotVersion: raw.snapshotVersion,
      );
    } on Object {
      return null;
    }
  }

  Future<void> write(
    String accountId,
    String feedKey, {
    required List<int> ids,
    required Map<String, Object?> entities,
    String? cursor,
    int snapshotVersion = 1,
  }) => writeEncoded(
    accountId,
    feedKey,
    (ids: jsonEncode(ids), entities: jsonEncode(entities)),
    cursor: cursor,
    snapshotVersion: snapshotVersion,
  );

  Future<void> writeEncoded(
    String accountId,
    String feedKey,
    EncodedFeedSnapshot snapshot, {
    String? cursor,
    int snapshotVersion = 1,
  }) async {
    final db = await _database.database;
    await db.call({
      'op': 'feeds_write_encoded',
      'account_id': accountId,
      'feed_key': feedKey,
      'ids_json': snapshot.ids,
      'entities_json': snapshot.entities,
      'cursor': cursor,
      'saved_at_ms': _now().millisecondsSinceEpoch,
      'snapshot_version': snapshotVersion,
      'max_entries_per_account': maxEntriesPerAccount,
    });
  }

  Future<void> clearAccount(String accountId) async {
    final db = await _database.database;
    await db.call({'op': 'feeds_clear_account', 'account_id': accountId});
  }
}

final feedDatabaseProvider = Provider<FeedDatabase>((ref) {
  final database = FeedDatabase(
    databasePath: ref
        .watch(appStoragePathsProvider)
        .databasePath(FeedDatabase.databaseName),
  );
  ref.onDispose(() => unawaited(database.close()));
  return database;
});

final feedSnapshotStoreProvider = Provider<FeedSnapshotStore>((ref) {
  return FeedSnapshotStore(database: ref.watch(feedDatabaseProvider));
});
