import 'dart:convert';

import '../entity/illust_entity.dart';
import '../network/data_worker.dart';
import 'watch_later_database.dart';

/// One locally-stashed illust. `payload` is the full [IllustEntity] JSON so
/// the list renders and opens detail without any network call.
class WatchLaterEntry {
  const WatchLaterEntry({required this.addedAt, required this.entity});

  final int addedAt;
  final IllustEntity entity;
}

List<WatchLaterEntry> _decodeWatchLaterRows(List<(int, String)> rawRows) => [
  for (final (addedAt, payload) in rawRows)
    WatchLaterEntry(
      addedAt: addedAt,
      entity: IllustEntity.fromJson(
        jsonDecode(payload) as Map<String, dynamic>,
      ),
    ),
];

/// CRUD over [WatchLaterDatabase] backed by `parfait-storage::watch_later`.
class WatchLaterRepository {
  WatchLaterRepository({
    required WatchLaterDatabase database,
    DataWorker worker = const InlineDataWorker(),
    DateTime Function()? now,
  }) : _database = database,
       _worker = worker,
       _now = now ?? DateTime.now;

  final WatchLaterDatabase _database;
  final DataWorker _worker;
  final DateTime Function() _now;

  Future<List<WatchLaterEntry>> list(String accountId) async {
    final db = await _database.database;
    final rows =
        (await db.call({'op': 'watch_later_list', 'account_id': accountId}))!
            as List<Object?>;
    if (rows.isEmpty) return const <WatchLaterEntry>[];
    final rawRows = <(int, String)>[];
    for (final raw in rows) {
      final map = raw! as Map<String, Object?>;
      rawRows.add((
        (map['added_at_ms']! as num).toInt(),
        map['payload_json']! as String,
      ));
    }
    if (rawRows.length < 16) return _decodeWatchLaterRows(rawRows);
    return _worker.run(
      _decodeWatchLaterRows,
      rawRows,
      label: 'watchlater.decode',
    );
  }

  /// Idempotent: re-adding an existing work refreshes `added_at` and the
  /// stored payload instead of failing. Returns the persisted `added_at`.
  Future<int> add(String accountId, IllustEntity entity) async {
    final db = await _database.database;
    final addedAt = _now().millisecondsSinceEpoch;
    await db.call({
      'op': 'watch_later_add',
      'account_id': accountId,
      'illust_id': entity.id,
      'added_at_ms': addedAt,
      'payload_json': jsonEncode(entity.toJson()),
    });
    return addedAt;
  }

  /// Puts [entries] back with their own `added_at` in one transaction.
  Future<void> restoreAll(
    String accountId,
    Iterable<WatchLaterEntry> entries,
  ) async {
    final list = entries.toList(growable: false);
    if (list.isEmpty) return;
    final db = await _database.database;
    await db.call({
      'op': 'watch_later_restore_all',
      'account_id': accountId,
      'entries': [
        for (final entry in list)
          {
            'illust_id': entry.entity.id,
            'added_at_ms': entry.addedAt,
            'payload_json': jsonEncode(entry.entity.toJson()),
          },
      ],
    });
  }

  /// Removes [illustIds] in one transaction.
  Future<void> removeAll(String accountId, Iterable<int> illustIds) async {
    final ids = illustIds.toSet();
    if (ids.isEmpty) return;
    final db = await _database.database;
    await db.call({
      'op': 'watch_later_remove_all',
      'account_id': accountId,
      'illust_ids': ids.toList(growable: false),
    });
  }

  Future<void> clear(String accountId) async {
    final db = await _database.database;
    await db.call({'op': 'watch_later_clear', 'account_id': accountId});
  }
}
