/// Row-level access for `feed_snapshots` owned by [FeedDatabase] via
/// `parfait-storage::feeds`.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:parfait_native/parfait_native.dart' as native;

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
    final nowMs = _now().millisecondsSinceEpoch;
    final maxAgeMs = maxAge.inMilliseconds;
    final res = await db.runNative<native.FeedReadRawOutcomeDto>(
      (handle, useSync) => useSync
          ? native.storageFeedsReadRawSync(
              db: handle,
              accountId: accountId,
              feedKey: feedKey,
              nowMs: nowMs,
              maxAgeMs: maxAgeMs,
            )
          : native.storageFeedsReadRawAsync(
              db: handle,
              accountId: accountId,
              feedKey: feedKey,
              nowMs: nowMs,
              maxAgeMs: maxAgeMs,
            ),
    );
    if (res.kind == native.FeedReadRawOutcomeKindDto.discarded) {
      _discardedCount++;
      return null;
    }
    if (res.kind != native.FeedReadRawOutcomeKindDto.hit) return null;
    final snap = res.snapshot;
    if (snap == null) return null;
    return RawFeedSnapshot(
      idsJson: snap.idsJson,
      entitiesJson: snap.entitiesJson,
      cursor: snap.cursor,
      savedAt: DateTime.fromMillisecondsSinceEpoch(snap.savedAtMs),
      snapshotVersion: snap.snapshotVersion,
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
    final savedAtMs = _now().millisecondsSinceEpoch;
    await db.runNative<void>(
      (handle, useSync) => useSync
          ? native.storageFeedsWriteEncodedSync(
              db: handle,
              accountId: accountId,
              feedKey: feedKey,
              idsJson: snapshot.ids,
              entitiesJson: snapshot.entities,
              cursor: cursor,
              savedAtMs: savedAtMs,
              snapshotVersion: snapshotVersion,
              maxEntriesPerAccount: maxEntriesPerAccount,
            )
          : native.storageFeedsWriteEncodedAsync(
              db: handle,
              accountId: accountId,
              feedKey: feedKey,
              idsJson: snapshot.ids,
              entitiesJson: snapshot.entities,
              cursor: cursor,
              savedAtMs: savedAtMs,
              snapshotVersion: snapshotVersion,
              maxEntriesPerAccount: maxEntriesPerAccount,
            ),
    );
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
