/// Persistence boundary for the offline action queue. The native SQLite
/// implementation delegates to `parfait-storage::actions` via [ActionDatabase];
/// the in-memory variant keeps engine tests free of SQLite.
library;

import 'package:meta/meta.dart';
import 'package:parfait_native/parfait_native.dart' as native;

import '../paging/feed_database.dart';
import '../sqlite/sqlite_database.dart';
import 'action_database.dart';
import 'action_models.dart';

/// CRUD the [ActionQueue] engine needs. All mutation methods are safe to
/// call inside a store-managed transaction; the sqlite implementation wraps
/// coalescing enqueue in one.
abstract interface class ActionStore {
  Future<int> enqueue(StoredAction draft);
  Future<StoredAction?> nextReady(String owner, int nowMs);
  Future<bool> markRunning(int id);
  Future<void> markPending(int id, {int? attempt, int? nextAttemptAtMs});
  Future<void> markFailed(int id);
  Future<void> delete(int id);
  Future<bool> deletePending(String owner, String dedupeKey);
  Future<({int reset, int dropped})> recoverInterrupted();
  Future<int?> nextPendingAt(String owner);
  Future<List<StoredAction>> listFor(String owner);
  Future<int> countPending(String owner);
  Future<int> clearNonRunning(String owner);
  Future<void> clearAccount(String owner);
}

/// SQLite-backed store over `actions.db`'s `action_queue` table.
final class SqliteActionStore implements ActionStore {
  SqliteActionStore({
    required ActionDatabase database,
    FeedDatabase? legacyFeedDatabase,
  }) : _database = database,
       _legacyFeedDatabase = legacyFeedDatabase;

  final ActionDatabase _database;
  final FeedDatabase? _legacyFeedDatabase;
  Future<SqliteConnection>? _readyFuture;

  Future<SqliteConnection> _readyDatabase() {
    final pending = _readyFuture;
    if (pending != null) return pending;
    final future = _openAndMigrate();
    _readyFuture = future;
    return future.catchError((Object error, StackTrace stack) {
      if (identical(_readyFuture, future)) {
        _readyFuture = null;
      }
      Error.throwWithStackTrace(error, stack);
    });
  }

  Future<SqliteConnection> _openAndMigrate() async {
    final db = await _database.database;
    if (_legacyFeedDatabase case final legacy?) {
      final legacyDb = await legacy.database;
      try {
        if (db.useSync) {
          native.storageActionsMigrateLegacySync(
            actionsDb: db.rawHandle,
            legacyFeedsDb: legacyDb.rawHandle,
          );
        } else {
          await native.storageActionsMigrateLegacyAsync(
            actionsDb: db.rawHandle,
            legacyFeedsDb: legacyDb.rawHandle,
          );
        }
      } on native.StorageFfiError catch (error) {
        throwMappedStorageError(error);
      }
    }
    return db;
  }

  @override
  Future<int> enqueue(StoredAction draft) async {
    final db = await _readyDatabase();
    final id = await db.call({
      'op': 'actions_enqueue',
      'owner': draft.owner,
      'action_type': draft.type,
      'dedupe_key': draft.dedupeKey,
      'payload': draft.payload,
      'status': draft.status.dbValue,
      'attempt': draft.attempt,
      'next_attempt_at_ms': draft.nextAttemptAt,
      'created_at_ms': draft.createdAt,
    });
    return (id! as num).toInt();
  }

  @override
  Future<StoredAction?> nextReady(String owner, int nowMs) async {
    final db = await _readyDatabase();
    final raw = await db.call({
      'op': 'actions_next_ready',
      'owner': owner,
      'now_ms': nowMs,
    });
    return raw == null ? null : _fromWire(raw as Map<String, Object?>);
  }

  @override
  Future<bool> markRunning(int id) async {
    final db = await _readyDatabase();
    return (await db.call({'op': 'actions_mark_running', 'id': id}))! as bool;
  }

  @override
  Future<void> markPending(int id, {int? attempt, int? nextAttemptAtMs}) async {
    final db = await _readyDatabase();
    await db.call({
      'op': 'actions_mark_pending',
      'id': id,
      'attempt': attempt,
      'next_attempt_at_ms': nextAttemptAtMs,
    });
  }

  @override
  Future<void> markFailed(int id) async {
    final db = await _readyDatabase();
    await db.call({'op': 'actions_mark_failed', 'id': id});
  }

  @override
  Future<void> delete(int id) async {
    final db = await _readyDatabase();
    await db.call({'op': 'actions_delete', 'id': id});
  }

  @override
  Future<bool> deletePending(String owner, String dedupeKey) async {
    final db = await _readyDatabase();
    return (await db.call({
          'op': 'actions_delete_pending',
          'owner': owner,
          'dedupe_key': dedupeKey,
        }))!
        as bool;
  }

  @override
  Future<({int reset, int dropped})> recoverInterrupted() async {
    final db = await _readyDatabase();
    final res =
        (await db.call({'op': 'actions_recover_interrupted'}))!
            as Map<String, Object?>;
    return (
      reset: (res['reset']! as num).toInt(),
      dropped: (res['dropped']! as num).toInt(),
    );
  }

  @override
  Future<int?> nextPendingAt(String owner) async {
    final db = await _readyDatabase();
    final raw = await db.call({
      'op': 'actions_next_pending_at',
      'owner': owner,
    });
    return (raw as num?)?.toInt();
  }

  @override
  Future<List<StoredAction>> listFor(String owner) async {
    final db = await _readyDatabase();
    final rows =
        (await db.call({'op': 'actions_list_for', 'owner': owner}))!
            as List<Object?>;
    return [for (final row in rows) _fromWire(row! as Map<String, Object?>)];
  }

  @override
  Future<int> countPending(String owner) async {
    final db = await _readyDatabase();
    return ((await db.call({'op': 'actions_count_pending', 'owner': owner}))!
            as num)
        .toInt();
  }

  @override
  Future<int> clearNonRunning(String owner) async {
    final db = await _readyDatabase();
    return ((await db.call({
              'op': 'actions_clear_non_running',
              'owner': owner,
            }))!
            as num)
        .toInt();
  }

  @override
  Future<void> clearAccount(String owner) async {
    final db = await _readyDatabase();
    await db.call({'op': 'actions_clear_account', 'owner': owner});
  }

  static StoredAction _fromWire(Map<String, Object?> row) => StoredAction(
    id: (row['id']! as num).toInt(),
    owner: row['owner']! as String,
    type: row['action_type']! as String,
    dedupeKey: row['dedupe_key']! as String,
    payload: row['payload']! as String,
    status: ActionStatus.fromDb(row['status']! as String),
    attempt: (row['attempt']! as num).toInt(),
    nextAttemptAt: (row['next_attempt_at_ms'] as num?)?.toInt(),
    createdAt: (row['created_at_ms']! as num).toInt(),
  );
}

/// In-memory store keeping the same coalesce/readiness semantics for tests.
@visibleForTesting
final class InMemoryActionStore implements ActionStore {
  InMemoryActionStore({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  final List<StoredAction> _rows = [];
  int _nextId = 1;

  @override
  Future<int> enqueue(StoredAction draft) async {
    _rows.removeWhere(
      (row) =>
          row.owner == draft.owner &&
          row.dedupeKey == draft.dedupeKey &&
          (row.status == ActionStatus.pending ||
              row.status == ActionStatus.failed),
    );
    final row = StoredAction(
      id: _nextId++,
      owner: draft.owner,
      type: draft.type,
      dedupeKey: draft.dedupeKey,
      payload: draft.payload,
      status: ActionStatus.pending,
      attempt: 0,
      nextAttemptAt: null,
      createdAt: _now().millisecondsSinceEpoch,
    );
    _rows.add(row);
    return row.id;
  }

  @override
  Future<StoredAction?> nextReady(String owner, int nowMs) async {
    for (final row in _rows) {
      if (row.owner != owner || row.status != ActionStatus.pending) continue;
      final next = row.nextAttemptAt;
      if (next == null || next <= nowMs) return row;
    }
    return null;
  }

  @override
  Future<bool> markRunning(int id) async {
    final index = _rows.indexWhere(
      (row) => row.id == id && row.status == ActionStatus.pending,
    );
    if (index < 0) return false;
    _rows[index] = _rows[index].copyWith(status: ActionStatus.running);
    return true;
  }

  @override
  Future<void> markPending(int id, {int? attempt, int? nextAttemptAtMs}) =>
      _apply(
        id,
        (row) => row.copyWith(
          status: ActionStatus.pending,
          attempt: attempt,
          nextAttemptAt: nextAttemptAtMs,
          clearNextAttempt: nextAttemptAtMs == null,
        ),
      );

  @override
  Future<void> markFailed(int id) => _apply(
    id,
    (row) => row.copyWith(status: ActionStatus.failed, clearNextAttempt: true),
  );

  @override
  Future<void> delete(int id) async {
    _rows.removeWhere((row) => row.id == id);
  }

  @override
  Future<bool> deletePending(String owner, String dedupeKey) async {
    final before = _rows.length;
    _rows.removeWhere(
      (row) =>
          row.owner == owner &&
          row.dedupeKey == dedupeKey &&
          row.status == ActionStatus.pending,
    );
    return _rows.length < before;
  }

  @override
  Future<({int reset, int dropped})> recoverInterrupted() async {
    bool superseded(StoredAction stale) => _rows.any(
      (newer) =>
          newer.owner == stale.owner &&
          newer.dedupeKey == stale.dedupeKey &&
          newer.status == ActionStatus.pending &&
          newer.id > stale.id,
    );
    final before = _rows.length;
    _rows.removeWhere(
      (row) => row.status == ActionStatus.running && superseded(row),
    );
    var reset = 0;
    for (var i = 0; i < _rows.length; i++) {
      if (_rows[i].status != ActionStatus.running) continue;
      _rows[i] = _rows[i].copyWith(status: ActionStatus.pending);
      reset++;
    }
    return (reset: reset, dropped: before - _rows.length);
  }

  @override
  Future<int?> nextPendingAt(String owner) async {
    int? due;
    for (final row in _rows) {
      if (row.owner != owner || row.status != ActionStatus.pending) continue;
      final ready = row.nextAttemptAt ?? 0;
      if (due == null || ready < due) due = ready;
    }
    return due;
  }

  @override
  Future<List<StoredAction>> listFor(String owner) async => [
    for (final row in _rows)
      if (row.owner == owner) row,
  ];

  @override
  Future<int> countPending(String owner) async {
    var count = 0;
    for (final row in _rows) {
      if (row.owner == owner && row.status == ActionStatus.pending) count++;
    }
    return count;
  }

  @override
  Future<int> clearNonRunning(String owner) async {
    final before = _rows.length;
    _rows.removeWhere(
      (row) => row.owner == owner && row.status != ActionStatus.running,
    );
    return before - _rows.length;
  }

  @override
  Future<void> clearAccount(String owner) async {
    _rows.removeWhere((row) => row.owner == owner);
  }

  Future<void> _apply(int id, StoredAction Function(StoredAction) map) async {
    for (var i = 0; i < _rows.length; i++) {
      if (_rows[i].id == id) {
        _rows[i] = map(_rows[i]);
        return;
      }
    }
  }
}
