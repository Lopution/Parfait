import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqflite/sqflite.dart';

import '../actionqueue/action_models.dart' show isConnectivityError;
import '../auth/account_store.dart';
import '../log.dart';
import '../platform/app_storage_paths.dart';
import 'history_database.dart';
import 'history_models.dart';
import 'history_search_gate.dart';
import 'pixiv_history_remote.dart';

export 'pixiv_history_remote.dart';

/// Typed CRUD boundary for the compact history schema.
class HistoryRepository {
  HistoryRepository({
    required HistoryDatabase database,
    DateTime Function()? now,
  }) : _database = database,
       _now = now ?? DateTime.now;

  static const defaultPageSize = 30;
  static const pixivMinimumDuration = Duration(seconds: 10);

  final HistoryDatabase _database;
  final DateTime Function() _now;
  Future<void> _flushTail = Future<void>.value();
  final _changes = StreamController<void>.broadcast();
  final _viewCommits = StreamController<HistoryRecord>.broadcast();
  final _accountClears = StreamController<String>.broadcast();

  /// Fires after each write to the local rows: a view, a delete, a clear,
  /// a restore. Outbox writes stay silent; no page shows the outbox.
  Stream<void> get changes => _changes.stream;

  /// Emits committed local illust views with >= 2 s foreground dwell time.
  Stream<HistoryRecord> get viewCommits => _viewCommits.stream;

  /// Emits `accountId` when local history is cleared for that account.
  Stream<String> get accountClears => _accountClears.stream;

  int _changeVersion = 0;
  int _outboxMutationGen = 0;
  final Set<String> _emptyOutboxAccounts = {};
  final Map<String, int> _outboxBackoffUntilMicros = {};

  void _markOutboxEmpty(String accountId) {
    _emptyOutboxAccounts.add(accountId);
    _outboxBackoffUntilMicros.remove(accountId);
  }

  void _clearOutboxHint(String accountId) {
    _outboxMutationGen++;
    _emptyOutboxAccounts.remove(accountId);
    _outboxBackoffUntilMicros.remove(accountId);
  }

  /// Monotonic counter incremented on every local history write.
  int get changeVersion => _changeVersion;

  void _changed() {
    _changeVersion++;
    // A write still in flight when the provider is disposed lands after
    // the stream closed; nobody is listening by then.
    if (!_changes.isClosed) _changes.add(null);
  }

  /// Closes local history change streams.
  void dispose() {
    unawaited(_changes.close());
    unawaited(_viewCommits.close());
    unawaited(_accountClears.close());
  }

  Future<void> upsert(HistoryRecord record) async {
    _validateRecord(record);
    final db = await _database.database;
    await db.insert(
      HistoryDatabase.historyTable,
      record.toColumns(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _changed();
  }

  /// One page in `last_viewed_at DESC, id DESC` order. With [after] the
  /// page starts past that row (keyset paging: a row deleted or viewed
  /// again meanwhile never shifts it). The same read takes one row more to
  /// tell whether another page follows: a second statement would see
  /// deletes made in between.
  final Map<String, HistorySearchGate> _searchGates = {};

  Future<HistoryPageResult> page({
    required String accountId,
    HistoryContentType? contentType,
    String? query,
    ({DateTime viewedAt, int rowId})? after,
    int limit = defaultPageSize,
  }) async {
    _validateAccount(accountId);
    if (limit < 1 || limit > 100) {
      throw ArgumentError.value(limit, 'limit', 'must be between 1 and 100');
    }
    final tokens = query == null
        ? const <String>[]
        : tokenizeHistoryQuery(query);
    if (tokens.isNotEmpty && after == null) {
      final gate = _searchGates.putIfAbsent(accountId, HistorySearchGate.new);
      return gate.run(
        () => _queryPage(
          accountId: accountId,
          contentType: contentType,
          tokens: tokens,
          after: null,
          limit: limit,
        ),
        onIdle: () {
          if (identical(_searchGates[accountId], gate)) {
            _searchGates.remove(accountId);
          }
        },
      );
    }
    return _queryPage(
      accountId: accountId,
      contentType: contentType,
      tokens: tokens,
      after: after,
      limit: limit,
    );
  }

  Future<HistoryPageResult> _queryPage({
    required String accountId,
    required HistoryContentType? contentType,
    required List<String> tokens,
    required ({DateTime viewedAt, int rowId})? after,
    required int limit,
  }) async {
    final db = await _database.database;
    final where = StringBuffer('account_id = ?');
    final whereArgs = <Object?>[accountId];
    if (contentType != null) {
      where.write(' AND content_type = ?');
      whereArgs.add(contentType.storageValue);
    }
    for (final token in tokens) {
      final pattern = '%${_escapeLike(token)}%';
      final numericId = _positiveDigits.hasMatch(token)
          ? int.tryParse(token)
          : null;
      if (numericId != null && numericId > 0) {
        where.write(
          ' AND (id IN ('
          'SELECT id FROM ${HistoryDatabase.historyTable} '
          'WHERE account_id = ? AND content_id = ? '
          'UNION '
          'SELECT id FROM ${HistoryDatabase.historyTable} '
          'WHERE account_id = ? AND author_id = ?'
          r") OR title LIKE ? ESCAPE '\' OR author_name LIKE ? ESCAPE '\' "
          r"OR tags_text LIKE ? ESCAPE '\')",
        );
        whereArgs.addAll([
          accountId,
          numericId,
          accountId,
          numericId,
          pattern,
          pattern,
          pattern,
        ]);
      } else {
        where.write(
          r" AND (title LIKE ? ESCAPE '\' OR author_name LIKE ? ESCAPE '\' "
          r"OR tags_text LIKE ? ESCAPE '\')",
        );
        whereArgs.addAll([pattern, pattern, pattern]);
      }
    }
    if (after != null) {
      final viewedAt = after.viewedAt.toUtc().microsecondsSinceEpoch;
      where.write(
        ' AND (last_viewed_at < ? OR (last_viewed_at = ? AND id < ?))',
      );
      whereArgs.addAll([viewedAt, viewedAt, after.rowId]);
    }
    final rows = await db.query(
      HistoryDatabase.historyTable,
      columns: _historyColumns,
      where: where.toString(),
      whereArgs: whereArgs,
      orderBy: 'last_viewed_at DESC, id DESC',
      limit: limit + 1,
    );
    return HistoryPageResult(
      records: [for (final row in rows.take(limit)) HistoryRecord.fromRow(row)],
      hasMore: rows.length > limit,
    );
  }

  /// Every record of [accountId], in [page]'s order, read by one statement:
  /// one snapshot, so a view recorded meanwhile neither repeats nor drops a
  /// row as it would between pages. For the backup export, which holds the
  /// whole history anyway.
  Future<List<HistoryRecord>> all({required String accountId}) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final rows = await db.query(
      HistoryDatabase.historyTable,
      columns: _historyColumns,
      where: 'account_id = ?',
      whereArgs: [accountId],
      orderBy: 'last_viewed_at DESC, id DESC',
    );
    return [for (final row in rows) HistoryRecord.fromRow(row)];
  }

  Future<HistoryRecord?> find({
    required String accountId,
    required HistoryContentType contentType,
    required int contentId,
  }) async {
    _validateAccount(accountId);
    _validateContentId(contentId);
    final db = await _database.database;
    final rows = await db.query(
      HistoryDatabase.historyTable,
      columns: _historyColumns,
      where: 'account_id = ? AND content_type = ? AND content_id = ?',
      whereArgs: [accountId, contentType.storageValue, contentId],
      limit: 1,
    );
    return rows.isEmpty ? null : HistoryRecord.fromRow(rows.single);
  }

  Future<int> count({
    required String accountId,
    HistoryContentType? contentType,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS count FROM ${HistoryDatabase.historyTable} '
      'WHERE account_id = ?${contentType == null ? '' : ' AND content_type = ?'}',
      [accountId, ?contentType?.storageValue],
    );
    return (rows.single['count'] as num).toInt();
  }

  Future<int> delete({
    required String accountId,
    required HistoryContentType contentType,
    required int contentId,
  }) async {
    _validateAccount(accountId);
    _validateContentId(contentId);
    final db = await _database.database;
    final deleted = await db.delete(
      HistoryDatabase.historyTable,
      where: 'account_id = ? AND content_type = ? AND content_id = ?',
      whereArgs: [accountId, contentType.storageValue, contentId],
    );
    if (deleted > 0) _changed();
    return deleted;
  }

  /// Deletes multiple records in one SQLite transaction and emits [changes]
  /// once when at least one row was removed.
  Future<int> deleteAll(
    String accountId,
    Iterable<({HistoryContentType contentType, int contentId})> keys,
  ) async {
    _validateAccount(accountId);
    final unique = <({HistoryContentType contentType, int contentId})>{};
    for (final key in keys) {
      _validateContentId(key.contentId);
      unique.add(key);
    }
    if (unique.isEmpty) return 0;
    final db = await _database.database;
    final total = await db.transaction<int>((txn) async {
      final batch = txn.batch();
      for (final key in unique) {
        batch.delete(
          HistoryDatabase.historyTable,
          where: 'account_id = ? AND content_type = ? AND content_id = ?',
          whereArgs: [accountId, key.contentType.storageValue, key.contentId],
        );
      }
      final results = await batch.commit();
      var deleted = 0;
      for (final value in results) {
        if (value is int) deleted += value;
      }
      return deleted;
    });
    if (total > 0) _changed();
    return total;
  }

  /// Merges [records] into [accountId]'s history in one SQLite transaction,
  /// keeping whichever row has the newer `last_viewed_at`. Emits [changes]
  /// once when at least one row is written. Compatible with SQLite 3.22+.
  Future<int> mergeAll(String accountId, List<HistoryRecord> records) async {
    _validateAccount(accountId);
    final deduped =
        <({HistoryContentType contentType, int contentId}), HistoryRecord>{};
    for (final record in records) {
      if (record.accountId != accountId) {
        throw ArgumentError.value(record.accountId, 'record.accountId');
      }
      record.checkStorable();
      final key = (
        contentType: record.contentType,
        contentId: record.contentId,
      );
      final prev = deduped[key];
      if (prev == null || !prev.lastViewedAt.isAfter(record.lastViewedAt)) {
        deduped[key] = record;
      }
    }
    if (deduped.isEmpty) return 0;
    final db = await _database.database;
    final written = await db.transaction<int>((txn) async {
      final existingViewedAt =
          <({HistoryContentType contentType, int contentId}), int>{};
      for (final type in HistoryContentType.values) {
        final ids = [
          for (final key in deduped.keys)
            if (key.contentType == type) key.contentId,
        ];
        const chunkSize = 500;
        for (var i = 0; i < ids.length; i += chunkSize) {
          final slice = ids.sublist(
            i,
            i + chunkSize > ids.length ? ids.length : i + chunkSize,
          );
          final placeholders = List.filled(slice.length, '?').join(',');
          final rows = await txn.query(
            HistoryDatabase.historyTable,
            columns: const ['content_id', 'last_viewed_at'],
            where:
                'account_id = ? AND content_type = ? '
                'AND content_id IN ($placeholders)',
            whereArgs: [accountId, type.storageValue, ...slice],
          );
          for (final row in rows) {
            existingViewedAt[(
              contentType: type,
              contentId: (row['content_id'] as num).toInt(),
            )] = (row['last_viewed_at'] as num)
                .toInt();
          }
        }
      }
      final batch = txn.batch();
      var count = 0;
      for (final entry in deduped.entries) {
        final existingMicros = existingViewedAt[entry.key];
        final incomingMicros = entry.value.lastViewedAt
            .toUtc()
            .microsecondsSinceEpoch;
        if (existingMicros != null && incomingMicros <= existingMicros) {
          continue;
        }
        batch.insert(
          HistoryDatabase.historyTable,
          entry.value.toColumns(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        count++;
      }
      if (count > 0) await batch.commit(noResult: true);
      return count;
    });
    if (written > 0) _changed();
    return written;
  }

  /// Clears local rows and their not-yet-submitted remote work for one account.
  Future<void> clear(String accountId) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final gen = _outboxMutationGen;
    await db.transaction((txn) async {
      await txn.delete(
        HistoryDatabase.historyTable,
        where: 'account_id = ?',
        whereArgs: [accountId],
      );
      await txn.delete(
        HistoryDatabase.outboxTable,
        where: 'account_id = ?',
        whereArgs: [accountId],
      );
    });
    if (gen == _outboxMutationGen) _markOutboxEmpty(accountId);
    _changed();
    if (!_accountClears.isClosed) _accountClears.add(accountId);
  }

  /// Replaces [accountId]'s rows with [records] and drops its unsent
  /// outbox, in one transaction: a row the table refuses, or a death
  /// mid-way, leaves the old rows as they were.
  Future<void> replaceAll(String accountId, List<HistoryRecord> records) async {
    _validateAccount(accountId);
    for (final record in records) {
      if (record.accountId != accountId) {
        throw ArgumentError.value(record.accountId, 'record.accountId');
      }
      record.checkStorable();
    }
    final db = await _database.database;
    final gen = _outboxMutationGen;
    await db.transaction((txn) async {
      for (final table in [
        HistoryDatabase.historyTable,
        HistoryDatabase.outboxTable,
      ]) {
        await txn.delete(
          table,
          where: 'account_id = ?',
          whereArgs: [accountId],
        );
      }
      final batch = txn.batch();
      for (final record in records) {
        batch.insert(
          HistoryDatabase.historyTable,
          record.toColumns(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
    if (gen == _outboxMutationGen) _markOutboxEmpty(accountId);
    _changed();
  }

  /// Removes only the unsent remote-Pixiv history outbox of [accountId]
  /// (C21). Local history rows stay untouched; a re-added account never
  /// replays outbox entries from a previous lifecycle.
  Future<void> clearOutbox(String accountId) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final gen = _outboxMutationGen;
    await db.delete(
      HistoryDatabase.outboxTable,
      where: 'account_id = ?',
      whereArgs: [accountId],
    );
    if (gen == _outboxMutationGen) _markOutboxEmpty(accountId);
  }

  /// Commits one visibility snapshot and (optionally) the newly observed
  /// duration in one SQLite transaction.
  Future<void> commitView({
    required HistoryRecord record,
    required bool writeLocal,
    required bool enqueuePixiv,
    required Duration unsubmittedPixivDuration,
  }) async {
    _validateRecord(record);
    if (unsubmittedPixivDuration.isNegative) {
      throw ArgumentError.value(
        unsubmittedPixivDuration,
        'unsubmittedPixivDuration',
      );
    }
    if (!writeLocal && !enqueuePixiv) return;
    if (enqueuePixiv && record.contentType != HistoryContentType.illust) {
      throw ArgumentError('Pixiv history only supports illust content');
    }
    final db = await _database.database;
    await db.transaction((txn) async {
      if (writeLocal) {
        await txn.insert(
          HistoryDatabase.historyTable,
          record.toColumns(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      if (enqueuePixiv && unsubmittedPixivDuration > Duration.zero) {
        await _enqueuePixiv(
          txn,
          accountId: record.accountId,
          contentId: record.contentId,
          lastViewedAt: record.lastViewedAt,
          duration: unsubmittedPixivDuration,
        );
      }
    });
    if (enqueuePixiv && unsubmittedPixivDuration > Duration.zero) {
      _clearOutboxHint(record.accountId);
    }
    if (writeLocal) {
      _changed();
      if (record.contentType == HistoryContentType.illust &&
          record.visibleDuration >= const Duration(seconds: 2) &&
          !_viewCommits.isClosed) {
        _viewCommits.add(record);
      }
    }
  }

  /// Returns content IDs viewed since [since] using the v4 type/order index.
  Future<Set<int>> recentContentIds({
    required String accountId,
    required HistoryContentType contentType,
    required DateTime since,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final rows = await db.query(
      HistoryDatabase.historyTable,
      columns: const ['content_id'],
      where: 'account_id = ? AND content_type = ? AND last_viewed_at >= ?',
      whereArgs: [
        accountId,
        contentType.storageValue,
        since.toUtc().microsecondsSinceEpoch,
      ],
    );
    return {for (final row in rows) (row['content_id'] as num).toInt()};
  }

  Future<List<PixivHistoryOutboxEntry>> pendingOutbox({
    required String accountId,
    int limit = 10,
    DateTime? now,
  }) async {
    _validateAccount(accountId);
    if (limit < 1 || limit > 50) {
      throw ArgumentError.value(limit, 'limit', 'must be between 1 and 50');
    }
    final timestamp = (now ?? _now()).toUtc().microsecondsSinceEpoch;
    final db = await _database.database;
    final rows = await db.query(
      HistoryDatabase.outboxTable,
      where:
          'account_id = ? AND '
          '(next_attempt_at IS NULL OR next_attempt_at <= ?)',
      whereArgs: [accountId, timestamp],
      orderBy: 'last_viewed_at ASC',
      limit: limit,
    );
    return [for (final row in rows) PixivHistoryOutboxEntry.fromRow(row)];
  }

  /// Flushes one account serially. Failures remain in the outbox with bounded
  /// backoff; they are never converted to a false success. Rejections are
  /// surfaced to the caller as a [HistorySyncException]. A lost network or
  /// a server error (5xx, 429) only logs: the backoff retries it, and the
  /// next page visit would report it again (a 503 burst wrote three
  /// entries to the crash log in 8 s).
  Future<void> flushOutbox({
    required String accountId,
    required PixivHistoryRemote remote,
    bool Function()? isAccountCurrent,
    bool Function()? shouldContinue,
    int limit = 10,
  }) {
    _validateAccount(accountId);
    if (_emptyOutboxAccounts.contains(accountId)) return Future<void>.value();
    final backoff = _outboxBackoffUntilMicros[accountId];
    if (backoff != null && _now().toUtc().microsecondsSinceEpoch < backoff) {
      return Future<void>.value();
    }
    final operation = _flushTail.then<void>(
      (_) => _flushOutbox(
        accountId: accountId,
        remote: remote,
        isAccountCurrent: isAccountCurrent,
        shouldContinue: shouldContinue,
        limit: limit,
      ),
    );
    _flushTail = operation.then<void>((_) {}, onError: (_, _) {});
    return operation;
  }

  Future<void> _flushOutbox({
    required String accountId,
    required PixivHistoryRemote remote,
    required bool Function()? isAccountCurrent,
    required bool Function()? shouldContinue,
    required int limit,
  }) async {
    if (shouldContinue != null && !shouldContinue()) return;
    if (_emptyOutboxAccounts.contains(accountId)) return;
    final gen = _outboxMutationGen;
    final entries = await pendingOutbox(accountId: accountId, limit: limit);
    if (entries.isEmpty) {
      await _refreshOutboxHint(accountId, gen: gen);
      return;
    }
    _outboxBackoffUntilMicros.remove(accountId);
    final failures = <Object>[];
    for (final entry in entries) {
      if (shouldContinue != null && !shouldContinue()) return;
      if (isAccountCurrent != null && !isAccountCurrent()) {
        throw HistoryAccountChangedException(accountId);
      }
      try {
        await remote.addIllust(entry.contentId);
        await _deleteOutbox(entry);
      } on Object catch (error) {
        if (isConnectivityError(error)) {
          log('history sync: ${entry.contentId} retries later: $error');
        } else {
          failures.add(error);
        }
        try {
          await _recordOutboxFailure(entry);
        } on Object catch (recordError) {
          failures.add(recordError);
        }
      }
    }
    if (failures.isNotEmpty) throw HistorySyncException(failures);
  }

  /// Acknowledges [entry] as it was sent: a visit merged into its row while
  /// the POST was in flight changed the row, which stays for the next flush.
  Future<void> _deleteOutbox(PixivHistoryOutboxEntry entry) async {
    final db = await _database.database;
    await db.delete(
      HistoryDatabase.outboxTable,
      where:
          'account_id = ? AND content_type = ? AND content_id = ? AND '
          'last_viewed_at = ? AND duration_ms = ?',
      whereArgs: [
        entry.accountId,
        entry.contentType.storageValue,
        entry.contentId,
        entry.lastViewedAt.toUtc().microsecondsSinceEpoch,
        entry.unsubmittedDuration.inMilliseconds,
      ],
    );
  }

  Future<void> _recordOutboxFailure(PixivHistoryOutboxEntry entry) async {
    final attempts = entry.attempts + 1;
    final delay = attempts >= 3
        ? const Duration(hours: 1)
        : Duration(seconds: 1 << (attempts - 1));
    final nextAttempt = _now().toUtc().add(delay).microsecondsSinceEpoch;
    final db = await _database.database;
    await db.update(
      HistoryDatabase.outboxTable,
      {'attempts': attempts, 'next_attempt_at': nextAttempt},
      where: 'account_id = ? AND content_type = ? AND content_id = ?',
      whereArgs: [
        entry.accountId,
        entry.contentType.storageValue,
        entry.contentId,
      ],
    );
  }

  Future<void> _refreshOutboxHint(String accountId, {required int gen}) async {
    if (gen != _outboxMutationGen) return;
    final db = await _database.database;
    final row = (await db.rawQuery(
      'SELECT COUNT(*) AS cnt, '
      'SUM(CASE WHEN next_attempt_at IS NULL THEN 1 ELSE 0 END) AS ready_cnt, '
      'MIN(next_attempt_at) AS next_at '
      'FROM ${HistoryDatabase.outboxTable} WHERE account_id = ?',
      [accountId],
    )).first;
    if (gen != _outboxMutationGen) return;
    if (((row['cnt'] as num?)?.toInt() ?? 0) == 0) {
      _markOutboxEmpty(accountId);
    } else if (((row['ready_cnt'] as num?)?.toInt() ?? 0) == 0) {
      if (row['next_at'] case final num nextAt) {
        _outboxBackoffUntilMicros[accountId] = nextAt.toInt();
      }
    }
  }

  Future<void> _enqueuePixiv(
    DatabaseExecutor db, {
    required String accountId,
    required int contentId,
    required DateTime lastViewedAt,
    required Duration duration,
  }) async {
    _clearOutboxHint(accountId);
    await db.rawInsert(
      'INSERT INTO ${HistoryDatabase.outboxTable} '
      '(account_id, content_type, content_id, duration_ms, last_viewed_at, '
      'attempts, next_attempt_at) VALUES (?, ?, ?, ?, ?, 0, NULL) '
      'ON CONFLICT(account_id, content_type, content_id) DO UPDATE SET '
      'duration_ms = duration_ms + excluded.duration_ms, '
      'last_viewed_at = excluded.last_viewed_at, attempts = 0, '
      'next_attempt_at = NULL',
      [
        accountId,
        HistoryContentType.illust.storageValue,
        contentId,
        duration.inMilliseconds,
        lastViewedAt.toUtc().microsecondsSinceEpoch,
      ],
    );
  }

  void _validateRecord(HistoryRecord record) {
    _validateAccount(record.accountId);
    record.checkStorable();
  }

  static void _validateAccount(String accountId) {
    if (accountId.trim().isEmpty) {
      throw ArgumentError.value(accountId, 'accountId');
    }
  }

  static void _validateContentId(int contentId) {
    if (contentId <= 0) throw ArgumentError.value(contentId, 'contentId');
  }

  static final _positiveDigits = RegExp(r'^\d+$');

  static String _escapeLike(String token) => token
      .replaceAll(r'\', r'\\')
      .replaceAll('%', r'\%')
      .replaceAll('_', r'\_');

  static const _historyColumns = [
    'id AS row_id',
    'account_id',
    'content_type',
    'content_id',
    'last_viewed_at',
    'title',
    'author_name',
    'author_id',
    'cover_url',
    'content_version',
    'anchor_paragraph_id',
    'anchor_offset',
    'visible_duration_ms',
    'snapshot_version',
    'tags_text',
  ];
}

final historyDatabaseProvider = Provider<HistoryDatabase>((ref) {
  final database = HistoryDatabase(
    databasePath: ref
        .watch(appStoragePathsProvider)
        .databasePath(HistoryDatabase.databaseName),
  );
  ref.onDispose(() => unawaited(database.close()));
  return database;
});

final historyRepositoryProvider = Provider<HistoryRepository>((ref) {
  final repository = HistoryRepository(
    database: ref.watch(historyDatabaseProvider),
  );
  ref.onDispose(repository.dispose);
  return repository;
});

final historyAccountIdProvider = Provider<String?>(
  (ref) => ref.watch(
    accountStoreProvider.select((async) => async.value?.usableCurrent?.id),
  ),
);

class _HistoryContainerLiveness {
  bool alive = true;
}

final _historyScopeAliveProvider = Provider<_HistoryContainerLiveness>((ref) {
  final liveness = _HistoryContainerLiveness();
  ref.onDispose(() => liveness.alive = false);
  return liveness;
});

/// Builds account-identity and container-lifetime guards for [HistoryVisibility]
/// scopes whose `finish()` flush outlives a widget or app `ProviderContainer`
/// disposal.
({bool Function() isAccountCurrent, bool Function() shouldContinueFlush})
historyScopeAccountChecks(ProviderContainer container, String accountId) {
  final liveness = container.read(_historyScopeAliveProvider);
  return (
    isAccountCurrent: () =>
        liveness.alive && container.read(historyAccountIdProvider) == accountId,
    shouldContinueFlush: () => liveness.alive,
  );
}
