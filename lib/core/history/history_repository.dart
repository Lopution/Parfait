import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../actionqueue/action_models.dart' show isConnectivityError;
import '../auth/account_store.dart';
import '../log.dart';
import '../platform/app_storage_paths.dart';
import 'history_database.dart';
import 'history_models.dart';
import 'history_search_gate.dart';
import 'pixiv_history_remote.dart';

export 'pixiv_history_remote.dart';

/// Typed CRUD boundary for the compact history schema backed by
/// `parfait-storage` (`history.db`).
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
    await db.call({'op': 'history_upsert', 'record': _recordToWire(record)});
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
    final res =
        await db.call({
              'op': 'history_page',
              'account_id': accountId,
              'content_type': contentType?.storageValue,
              'query': tokens.isEmpty ? null : tokens.join(' '),
              'after_viewed_at_micros': after?.viewedAt
                  .toUtc()
                  .microsecondsSinceEpoch,
              'after_row_id': after?.rowId,
              'limit': limit,
            })
            as Map<String, Object?>;
    final rawRecords = res['records']! as List<Object?>;
    return HistoryPageResult(
      records: [
        for (final row in rawRecords)
          _recordFromWire(row! as Map<String, Object?>),
      ],
      hasMore: res['has_more']! as bool,
    );
  }

  /// Every record of [accountId], in [page]'s order, read by one statement:
  /// one snapshot, so a view recorded meanwhile neither repeats nor drops a
  /// row as it would between pages. For the backup export, which holds the
  /// whole history anyway.
  Future<List<HistoryRecord>> all({required String accountId}) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final rows =
        await db.call({'op': 'history_all', 'account_id': accountId})
            as List<Object?>;
    return [
      for (final row in rows) _recordFromWire(row! as Map<String, Object?>),
    ];
  }

  Future<HistoryRecord?> find({
    required String accountId,
    required HistoryContentType contentType,
    required int contentId,
  }) async {
    _validateAccount(accountId);
    _validateContentId(contentId);
    final db = await _database.database;
    final row =
        await db.call({
              'op': 'history_find',
              'account_id': accountId,
              'content_type': contentType.storageValue,
              'content_id': contentId,
            })
            as Map<String, Object?>?;
    return row == null ? null : _recordFromWire(row);
  }

  Future<int> count({
    required String accountId,
    HistoryContentType? contentType,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final res =
        await db.call({
              'op': 'history_count',
              'account_id': accountId,
              'content_type': contentType?.storageValue,
            })
            as num;
    return res.toInt();
  }

  Future<int> delete({
    required String accountId,
    required HistoryContentType contentType,
    required int contentId,
  }) async {
    _validateAccount(accountId);
    _validateContentId(contentId);
    final db = await _database.database;
    final deleted =
        (await db.call({
                  'op': 'history_delete',
                  'account_id': accountId,
                  'content_type': contentType.storageValue,
                  'content_id': contentId,
                })
                as num)
            .toInt();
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
    final total =
        (await db.call({
                  'op': 'history_delete_all',
                  'account_id': accountId,
                  'keys': [
                    for (final k in unique)
                      {
                        'content_type': k.contentType.storageValue,
                        'content_id': k.contentId,
                      },
                  ],
                })
                as num)
            .toInt();
    if (total > 0) _changed();
    return total;
  }

  /// Merges [records] into [accountId]'s history in one SQLite transaction,
  /// keeping whichever row has the newer `last_viewed_at`. Emits [changes]
  /// once when at least one row is written.
  Future<int> mergeAll(String accountId, List<HistoryRecord> records) async {
    _validateAccount(accountId);
    for (final record in records) {
      if (record.accountId != accountId) {
        throw ArgumentError.value(record.accountId, 'record.accountId');
      }
      record.checkStorable();
    }
    if (records.isEmpty) return 0;
    final db = await _database.database;
    final written =
        (await db.call({
                  'op': 'history_merge_all',
                  'account_id': accountId,
                  'records': [for (final r in records) _recordToWire(r)],
                })
                as num)
            .toInt();
    if (written > 0) _changed();
    return written;
  }

  /// Clears local rows and their not-yet-submitted remote work for one account.
  Future<void> clear(String accountId) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final gen = _outboxMutationGen;
    await db.call({'op': 'history_clear', 'account_id': accountId});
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
    await db.call({
      'op': 'history_replace_all',
      'account_id': accountId,
      'records': [for (final r in records) _recordToWire(r)],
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
    await db.call({'op': 'history_clear_outbox', 'account_id': accountId});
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
    final hasOutbox = enqueuePixiv && unsubmittedPixivDuration > Duration.zero;
    if (hasOutbox) _clearOutboxHint(record.accountId);
    final db = await _database.database;
    await db.call({
      'op': 'history_commit_view',
      'record': _recordToWire(record),
      'write_local': writeLocal,
      'enqueue_pixiv': enqueuePixiv,
      'unsubmitted_pixiv_duration_ms': unsubmittedPixivDuration.inMilliseconds,
    });
    if (hasOutbox) _clearOutboxHint(record.accountId);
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
    final ids =
        await db.call({
              'op': 'history_recent_content_ids',
              'account_id': accountId,
              'content_type': contentType.storageValue,
              'since_micros': since.toUtc().microsecondsSinceEpoch,
            })
            as List<Object?>;
    return {for (final id in ids) (id! as num).toInt()};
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
    final rows =
        await db.call({
              'op': 'history_pending_outbox',
              'account_id': accountId,
              'now_micros': timestamp,
              'limit': limit,
            })
            as List<Object?>;
    return [
      for (final row in rows) _outboxFromWire(row! as Map<String, Object?>),
    ];
  }

  /// Flushes one account serially. Failures remain in the outbox with bounded
  /// backoff; they are never converted to a false success. Rejections are
  /// surfaced to the caller as a [HistorySyncException].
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

  Future<void> _deleteOutbox(PixivHistoryOutboxEntry entry) async {
    final db = await _database.database;
    await db.call({
      'op': 'history_delete_outbox_cas',
      'entry': _outboxToWire(entry),
    });
  }

  Future<void> _recordOutboxFailure(PixivHistoryOutboxEntry entry) async {
    final attempts = entry.attempts + 1;
    final delay = attempts >= 3
        ? const Duration(hours: 1)
        : Duration(seconds: 1 << (attempts - 1));
    final nextAttempt = _now().toUtc().add(delay).microsecondsSinceEpoch;
    final db = await _database.database;
    await db.call({
      'op': 'history_record_outbox_failure',
      'account_id': entry.accountId,
      'content_type': entry.contentType.storageValue,
      'content_id': entry.contentId,
      'attempts': attempts,
      'next_attempt_at_micros': nextAttempt,
    });
  }

  Future<void> _refreshOutboxHint(String accountId, {required int gen}) async {
    if (gen != _outboxMutationGen) return;
    final db = await _database.database;
    final row =
        await db.call({'op': 'history_outbox_hint', 'account_id': accountId})
            as Map<String, Object?>;
    if (gen != _outboxMutationGen) return;
    if (((row['count'] as num?)?.toInt() ?? 0) == 0) {
      _markOutboxEmpty(accountId);
    } else if (((row['ready_count'] as num?)?.toInt() ?? 0) == 0) {
      if (row['next_at_micros'] case final num nextAt) {
        _outboxBackoffUntilMicros[accountId] = nextAt.toInt();
      }
    }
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

  static Map<String, Object?> _recordToWire(HistoryRecord record) => {
    'row_id': record.rowId,
    'account_id': record.accountId,
    'content_type': record.contentType.storageValue,
    'content_id': record.contentId,
    'last_viewed_at_micros': record.lastViewedAt.toUtc().microsecondsSinceEpoch,
    'title': record.snapshot.title,
    'author_name': record.snapshot.authorName,
    'author_id': record.snapshot.authorId,
    'cover_url': record.snapshot.coverUrl,
    'content_version': record.snapshot.contentVersion,
    'anchor_paragraph_id': record.snapshot.anchorParagraphId,
    'anchor_offset': record.snapshot.anchorOffset,
    'visible_duration_ms': record.visibleDuration.inMilliseconds,
    'snapshot_version': record.snapshotVersion,
    'tags_text': record.snapshot.tagsText,
  };

  static HistoryRecord _recordFromWire(Map<String, Object?> row) =>
      HistoryRecord(
        rowId: (row['row_id'] as num?)?.toInt(),
        accountId: row['account_id']! as String,
        contentType: HistoryContentType.fromStorage(row['content_type']),
        contentId: (row['content_id']! as num).toInt(),
        lastViewedAt: DateTime.fromMicrosecondsSinceEpoch(
          (row['last_viewed_at_micros']! as num).toInt(),
          isUtc: true,
        ),
        snapshot: HistorySnapshot(
          title: row['title']! as String,
          authorName: row['author_name']! as String,
          authorId: (row['author_id'] as num?)?.toInt(),
          coverUrl: row['cover_url'] as String?,
          contentVersion: row['content_version'] as String?,
          anchorParagraphId: row['anchor_paragraph_id'] as String?,
          anchorOffset: (row['anchor_offset'] as num?)?.toInt(),
          tagsText: row['tags_text'] as String?,
        ),
        visibleDuration: Duration(
          milliseconds: (row['visible_duration_ms']! as num).toInt(),
        ),
        snapshotVersion: (row['snapshot_version']! as num).toInt(),
      );

  static Map<String, Object?> _outboxToWire(PixivHistoryOutboxEntry entry) => {
    'account_id': entry.accountId,
    'content_type': entry.contentType.storageValue,
    'content_id': entry.contentId,
    'duration_ms': entry.unsubmittedDuration.inMilliseconds,
    'last_viewed_at_micros': entry.lastViewedAt.toUtc().microsecondsSinceEpoch,
    'attempts': entry.attempts,
    'next_attempt_at_micros': entry.nextAttemptAt
        ?.toUtc()
        .microsecondsSinceEpoch,
  };

  static PixivHistoryOutboxEntry _outboxFromWire(Map<String, Object?> row) =>
      PixivHistoryOutboxEntry(
        accountId: row['account_id']! as String,
        contentType: HistoryContentType.fromStorage(row['content_type']),
        contentId: (row['content_id']! as num).toInt(),
        unsubmittedDuration: Duration(
          milliseconds: (row['duration_ms']! as num).toInt(),
        ),
        lastViewedAt: DateTime.fromMicrosecondsSinceEpoch(
          (row['last_viewed_at_micros']! as num).toInt(),
          isUtc: true,
        ),
        attempts: (row['attempts']! as num).toInt(),
        nextAttemptAt: row['next_attempt_at_micros'] == null
            ? null
            : DateTime.fromMicrosecondsSinceEpoch(
                (row['next_attempt_at_micros']! as num).toInt(),
                isUtc: true,
              ),
      );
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
