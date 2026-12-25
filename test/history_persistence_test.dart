import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'package:parfait/core/history/history_database.dart';
import 'package:parfait/core/history/history_models.dart';
import 'package:parfait/core/history/history_repository.dart';
import 'package:parfait/core/history/history_snapshot.dart';
import 'package:parfait/core/history/history_tracker.dart';
import 'package:parfait/core/network/api_error.dart';
import 'package:parfait/core/sqlite/sqlite_database.dart';

const _illust = HistoryContentType.illust;
const _novel = HistoryContentType.novel;

DateTime _at([int minute = 0]) => DateTime.utc(2026, 8, 27, 12, minute);

Future<({Directory dir, HistoryDatabase db, HistoryRepository repo})>
_openHistoryWorld(String prefix, DateTime Function() now) async {
  final dir = await Directory.systemTemp.createTemp(prefix);
  final db = HistoryDatabase(databasePath: path.join(dir.path, 'history.db'));
  addTearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });
  return (dir: dir, db: db, repo: HistoryRepository(database: db, now: now));
}

Future<void> _seedLegacyDb(
  Directory dir,
  int version, {
  String extraColumns = '',
  Future<void> Function(SqliteConnection db)? afterCreate,
}) async {
  final legacy = await openRawSqliteDatabase(
    path.join(dir.path, 'history.db'),
    version: version,
    onCreate: (db) async {
      await db.execute('''
        CREATE TABLE history_records (
          id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
          account_id TEXT NOT NULL,
          content_type TEXT NOT NULL,
          content_id INTEGER NOT NULL,
          last_viewed_at INTEGER NOT NULL,
          title TEXT NOT NULL,
          author_name TEXT NOT NULL,
          author_id INTEGER,
          cover_url TEXT,
          content_version TEXT,
          anchor_paragraph_id TEXT,
          anchor_offset INTEGER,
          visible_duration_ms INTEGER NOT NULL DEFAULT 0$extraColumns
        )
      ''');
      await afterCreate?.call(db);
    },
  );
  await legacy.close();
}

Future<List<String>> _explain(
  SqliteConnection db,
  String sql, [
  List<Object?> args = const [],
]) async {
  final rows = await db.rawQuery('EXPLAIN QUERY PLAN $sql', args);
  return [for (final row in rows) row['detail']! as String];
}

void main() {
  group('HistoryRepository', () {
    late Directory directory;
    late HistoryDatabase database;
    late HistoryRepository repository;
    late DateTime now;

    setUp(() async {
      now = _at();
      final world = await _openHistoryWorld('pixiv-history-test-', () => now);
      directory = world.dir;
      database = world.db;
      repository = world.repo;
    });

    Future<void> enqueue(
      int id, {
      String account = 'a',
      bool local = false,
      int seconds = 10,
      DateTime? viewedAt,
    }) => repository.commitView(
      record: _record(account, _illust, id, viewedAt: viewedAt),
      writeLocal: local,
      enqueuePixiv: true,
      unsubmittedPixivDuration: Duration(seconds: seconds),
    );

    Future<HistoryRecord?> findRow(
      int id, {
      String account = 'a',
      HistoryContentType type = _illust,
    }) => repository.find(accountId: account, contentType: type, contentId: id);

    Future<int> deleteRow(
      int id, {
      String account = 'a',
      HistoryContentType type = _illust,
    }) =>
        repository.delete(accountId: account, contentType: type, contentId: id);

    test('opens one versioned schema and upgrades v1 rows', () async {
      await _seedLegacyDb(
        directory,
        1,
        afterCreate: (db) async {
          await db.execute(
            'CREATE UNIQUE INDEX history_records_identity ON '
            'history_records(account_id, content_type, content_id)',
          );
          await db.execute('''
            CREATE TABLE pixiv_history_outbox (
              account_id TEXT NOT NULL, content_type TEXT NOT NULL,
              content_id INTEGER NOT NULL, duration_ms INTEGER NOT NULL DEFAULT 0,
              last_viewed_at INTEGER NOT NULL, attempts INTEGER NOT NULL DEFAULT 0,
              next_attempt_at INTEGER, PRIMARY KEY(account_id, content_type, content_id)
            )
          ''');
        },
      );
      final opened = await database.database;
      final columns = await opened.rawQuery(
        'PRAGMA table_info(${HistoryDatabase.historyTable})',
      );
      expect(columns.any((r) => r['name'] == 'snapshot_version'), isTrue);
      expect(columns.any((r) => r['name'] == 'tags_text'), isTrue);
      final version = await opened.rawQuery('PRAGMA user_version');
      expect(
        (version.single['user_version'] as num).toInt(),
        HistoryDatabase.schemaVersion,
      );
    });

    test(
      'upgrades v2 rows to v3 with null tags_text and preserves data',
      () async {
        await _seedLegacyDb(
          directory,
          2,
          extraColumns: ', snapshot_version INTEGER NOT NULL DEFAULT 1',
          afterCreate: (db) => db.insert('history_records', {
            'account_id': 'a',
            'content_type': 'illust',
            'content_id': 42,
            'last_viewed_at': DateTime.utc(2026, 8, 27).microsecondsSinceEpoch,
            'title': 'legacy art',
            'author_name': 'legacy artist',
          }),
        );
        final row = await findRow(42);
        expect(row, isNotNull);
        expect(row!.snapshot.title, 'legacy art');
        expect(row.snapshot.tagsText, isNull);
      },
    );

    test(
      'searches title, author, tags, IDs and pages filtered results',
      () async {
        expect(
          formatHistoryTagsText([
            (name: ' ブルーアーカイブ ', translatedName: '碧蓝档案'),
            (name: 'mika', translatedName: 'MIKA'),
            (name: ' ', translatedName: null),
          ]),
          'ブルーアーカイブ\n碧蓝档案\nmika',
        );
        expect(formatHistoryTagsText(const []), isNull);

        for (final row in [
          HistoryRecord(
            accountId: 'a',
            contentType: _illust,
            contentId: 1001,
            lastViewedAt: _at(1),
            snapshot: const HistorySnapshot(
              title: 'Sunset Sketch',
              authorName: 'Alice',
              authorId: 5001,
              tagsText: 'ブルーアーカイブ\n碧蓝档案\n聖園ミカ\n圣园未花',
            ),
          ),
          HistoryRecord(
            accountId: 'a',
            contentType: _novel,
            contentId: 2002,
            lastViewedAt: _at(2),
            snapshot: const HistorySnapshot(
              title: r'100% Pure_Rain\Story',
              authorName: 'Bob',
              authorId: 5002,
              tagsText: 'オリジナル\n原创',
            ),
          ),
          HistoryRecord(
            accountId: 'a',
            contentType: _illust,
            contentId: 3003,
            lastViewedAt: _at(3),
            snapshot: const HistorySnapshot(
              title: 'No Tags Legacy',
              authorName: 'Alice',
              authorId: 5001,
            ),
          ),
        ]) {
          await repository.upsert(row);
        }

        Future<List<int>> searchIds(String q) async => (await repository.page(
          accountId: 'a',
          query: q,
        )).records.map((r) => r.contentId).toList();

        // Multi-token AND, exact IDs, and literal LIKE wildcards %, _, \.
        expect(await searchIds('alice\u3000未花'), [1001]);
        expect(await searchIds('2002'), [2002]);
        expect(await searchIds('5001'), [3003, 1001]);
        expect(await searchIds('100'), [2002]);
        expect(await searchIds(r'100% Pure_Rain\'), [2002]);

        // Combined contentType + query + keyset pagination.
        final first = await repository.page(
          accountId: 'a',
          contentType: _illust,
          query: 'alice',
          limit: 1,
        );
        expect(first.records.map((r) => r.contentId), [3003]);
        expect(first.hasMore, isTrue);
        final second = await repository.page(
          accountId: 'a',
          contentType: _illust,
          query: 'alice',
          after: (
            viewedAt: first.records.single.lastViewedAt,
            rowId: first.records.single.rowId!,
          ),
          limit: 1,
        );
        expect(second.records.map((r) => r.contentId), [1001]);
        expect(second.hasMore, isFalse);
      },
    );

    test(
      'tokenizeHistoryQuery matches Rust parfait-storage across CJK, ASCII, punctuation, quotes, whitespace, and token cap',
      () async {
        const twelve = 't1 t2 t3 t4 t5 t6 t7 t8 t9 t10 t11 t12';
        for (final row in [
          HistoryRecord(
            accountId: 'a',
            contentType: _illust,
            contentId: 4001,
            lastViewedAt: _at(1),
            snapshot: const HistorySnapshot(
              title: '「夜空」 "Starlight" \'Sky\' 100%_raw\\edge (v2)',
              authorName: '花音 Kanon',
              tagsText: 'ブルーアーカイブ\n碧蓝档案\n$twelve',
            ),
          ),
          HistoryRecord(
            accountId: 'a',
            contentType: _novel,
            contentId: 4002,
            lastViewedAt: _at(2),
            snapshot: const HistorySnapshot(
              title: 'Plain ASCII Tale',
              authorName: 'Bob',
              tagsText: 'alpha\nbeta',
            ),
          ),
        ]) {
          await repository.upsert(row);
        }

        final db = await database.database;
        Future<List<int>> rustIds(String raw) async {
          final res =
              await db.call({
                    'op': 'history_page',
                    'account_id': 'a',
                    'query': raw,
                    'limit': 50,
                  })
                  as Map<String, Object?>;
          return [
            for (final r
                in (res['records']! as List).cast<Map<String, Object?>>())
              (r['content_id']! as num).toInt(),
          ];
        }

        const cases = <(String, List<String>, List<int>)>[
          ('', [], [4002, 4001]),
          ('   \t\n\u3000  ', [], [4002, 4001]),
          ('花音\u3000碧蓝档案\tブルーアーカイブ', ['花音', '碧蓝档案', 'ブルーアーカイブ'], [4001]),
          (
            '  "Starlight"  \'Sky\'  (v2) ',
            ['"Starlight"', "'Sky'", '(v2)'],
            [4001],
          ),
          (r'100%_raw\edge 「夜空」', [r'100%_raw\edge', '「夜空」'], [4001]),
          ('Alpha ALPHA\u3000beta', ['Alpha', 'beta'], [4002]),
          // 12 matching tokens + 13th non-matching token -> ignored past cap.
          (
            't1 T1 t2 t3 t4 t5 t6 t7 t8 t9 t10 t11 t12 NOT_IN_ROW',
            [
              't1',
              't2',
              't3',
              't4',
              't5',
              't6',
              't7',
              't8',
              't9',
              't10',
              't11',
              't12',
            ],
            [4001],
          ),
          // 11 matching tokens + 12th non-matching token -> filters row out.
          (
            't1 t2 t3 t4 t5 t6 t7 t8 t9 t10 t11 NOT_IN_ROW',
            [
              't1',
              't2',
              't3',
              't4',
              't5',
              't6',
              't7',
              't8',
              't9',
              't10',
              't11',
              'NOT_IN_ROW',
            ],
            [],
          ),
        ];

        for (final (raw, expectedTokens, expectedIds) in cases) {
          final dartTokens = tokenizeHistoryQuery(raw);
          expect(dartTokens, expectedTokens, reason: 'dart tokens for <$raw>');
          // Direct raw query exercises Rust `tokenize_history_query(raw)`
          // while normalized query passes Dart `tokenizeHistoryQuery(raw)`.
          final rustRawIds = await rustIds(raw);
          final dartNormIds = await rustIds(normalizeHistoryQuery(raw));
          expect(rustRawIds, expectedIds, reason: 'rust raw query <$raw>');
          expect(
            dartNormIds,
            rustRawIds,
            reason: 'Dart vs Rust parity for <$raw>',
          );
        }
      },
    );

    test('upserts, orders and isolates records by account', () async {
      await repository.upsert(_record('a', _illust, 1));
      await repository.upsert(_record('a', _novel, 2, viewedAt: _at(1)));
      await repository.upsert(_record('b', _illust, 3));

      final page = await repository.page(accountId: 'a', limit: 1);
      expect(await repository.count(accountId: 'a'), 2);
      expect(page.records.single.contentId, 2);
      expect(page.hasMore, isTrue);
      expect(await repository.count(accountId: 'b'), 1);

      await repository.upsert(_record('a', _illust, 1, viewedAt: _at(2)));
      expect(await repository.count(accountId: 'a'), 2);
      expect(
        (await repository.page(accountId: 'a')).records.first.contentId,
        1,
      );
    });

    test('a delete while a page is read leaves the rest reachable', () async {
      for (var id = 1; id <= 3; id++) {
        await repository.upsert(_record('a', _illust, id, viewedAt: _at(id)));
      }
      // Started together, the delete lands after the page's first read.
      final page = repository.page(accountId: 'a', limit: 2);
      final deleted = deleteRow(3);
      expect(await deleted, 1);
      final result = await page;
      expect([for (final r in result.records) r.contentId], [3, 2]);
      expect(result.hasMore, isTrue);
    });

    test('history read plans use indexes instead of table scans', () async {
      await repository.upsert(_record('a', _illust, 1));
      await enqueue(2);
      final db = await database.database;

      final plans = [
        (
          await _explain(
            db,
            'SELECT * FROM ${HistoryDatabase.historyTable} '
            'WHERE account_id = ? ORDER BY last_viewed_at DESC, id DESC LIMIT 30 OFFSET 0',
            ['a'],
          ),
          'history_records_order',
        ),
        (
          await _explain(
            db,
            'SELECT COUNT(*) FROM ${HistoryDatabase.historyTable} WHERE account_id = ?',
            ['a'],
          ),
          'COVERING INDEX history_records_',
        ),
        (
          await _explain(
            db,
            'SELECT * FROM ${HistoryDatabase.historyTable} '
            'WHERE account_id = ? AND content_type = ? AND content_id = ? LIMIT 1',
            ['a', _illust.storageValue, 1],
          ),
          'history_records_identity',
        ),
        (
          await _explain(
            db,
            'SELECT * FROM ${HistoryDatabase.outboxTable} WHERE account_id = ? AND '
            '(next_attempt_at IS NULL OR next_attempt_at <= ?) '
            'ORDER BY last_viewed_at ASC LIMIT 10',
            ['a', now.microsecondsSinceEpoch],
          ),
          'pixiv_history_outbox_ready',
        ),
      ];
      for (final (plan, expectedIndex) in plans) {
        expect(plan.join('\n'), contains(expectedIndex));
        for (final detail in plan) {
          expect(detail.toUpperCase(), isNot(contains('SCAN TABLE')));
        }
      }
    });

    test(
      'deletes one typed record without crossing account boundaries',
      () async {
        await repository.upsert(_record('a', _illust, 1));
        await repository.upsert(_record('a', _novel, 2));
        await repository.upsert(_record('b', _illust, 1));

        expect(await deleteRow(1), 1);
        expect(await findRow(1), isNull);
        expect(await repository.count(accountId: 'a'), 1);
        expect(await repository.count(accountId: 'b'), 1);
      },
    );

    test('commits local row and merged outbox duration atomically', () async {
      final record = _record('a', _illust, 42);
      await enqueue(42, local: true);
      await repository.commitView(
        record: record.copyWith(
          lastViewedAt: _at(2),
          visibleDuration: const Duration(seconds: 14),
        ),
        writeLocal: true,
        enqueuePixiv: true,
        unsubmittedPixivDuration: const Duration(seconds: 4),
      );

      final pending = await repository.pendingOutbox(accountId: 'a');
      expect(pending, hasLength(1));
      expect(pending.single.unsubmittedDuration, const Duration(seconds: 14));
      expect((await findRow(42))!.visibleDuration, const Duration(seconds: 14));
    });

    test('flushes successful work and retains failures with backoff', () async {
      await enqueue(1);
      final remote = _FakeRemote()..shouldFail = true;
      await expectLater(
        repository.flushOutbox(accountId: 'a', remote: remote),
        throwsA(isA<HistorySyncException>()),
      );
      expect(remote.calls, [1]);
      expect(
        await repository.pendingOutbox(accountId: 'a', now: _at()),
        isEmpty,
      );

      remote.shouldFail = false;
      now = now.add(const Duration(seconds: 2));
      await repository.flushOutbox(
        accountId: 'a',
        remote: remote,
        shouldContinue: () => false,
        isAccountCurrent: () => throw StateError('must stop before reading'),
      );
      expect(remote.calls, [1]);

      await repository.flushOutbox(accountId: 'a', remote: remote);
      expect(remote.calls, [1, 1]);
      expect(await repository.pendingOutbox(accountId: 'a'), isEmpty);
    });

    test('a visit made while its POST is in flight stays queued', () async {
      await enqueue(1, viewedAt: _at());
      final later = _at(1);
      final remote = _FakeRemote()
        ..inFlight = () => enqueue(1, viewedAt: later);

      await repository.flushOutbox(accountId: 'a', remote: remote);
      final pending = await repository.pendingOutbox(accountId: 'a');
      expect(pending.map((entry) => entry.lastViewedAt), [later]);
    });

    test('a server error waits out its backoff without a report', () async {
      await enqueue(1);
      final remote = _FakeRemote()
        ..shouldFail = true
        ..failure = const ApiHttpError(503);
      Future<void> flush() =>
          repository.flushOutbox(accountId: 'a', remote: remote);

      await flush();
      expect(remote.calls, [1]);
      expect(await repository.pendingOutbox(accountId: 'a'), isEmpty);
      // Still inside backoff: a repeated flush stays quiet without calling remote.
      await flush();
      expect(remote.calls, [1]);
      // A newly enqueued ready row flushes immediately despite item 1's backoff.
      remote.shouldFail = false;
      final racingFlush = flush();
      await enqueue(99);
      await racingFlush;
      await flush();
      expect(remote.calls, [1, 99]);
      now = now.add(const Duration(seconds: 2));
      expect(await repository.pendingOutbox(accountId: 'a'), hasLength(1));
      await flush();
      expect(remote.calls, [1, 99, 1]);
      // Empty hint clears when a new item is enqueued later.
      await flush();
      await enqueue(2);
      await flush();
      expect(remote.calls, [1, 99, 1, 2]);
    });

    test('surfaces a corrupt row instead of fabricating history', () async {
      final db = await database.database;
      await db.execute('PRAGMA ignore_check_constraints = ON');
      await db.insert(HistoryDatabase.historyTable, {
        'account_id': 'a',
        'content_type': 'corrupted',
        'content_id': 1,
        'last_viewed_at': now.microsecondsSinceEpoch,
        'title': 'bad row',
        'author_name': 'bad author',
        'visible_duration_ms': 0,
        'snapshot_version': 1,
      });

      await expectLater(
        repository.page(accountId: 'a'),
        throwsA(isA<FormatException>()),
      );
    });

    test('announces writes to the local rows, not to the outbox', () async {
      var changes = 0;
      final subscription = repository.changes.listen((_) => changes++);
      addTearDown(subscription.cancel);
      Future<int> announced() async {
        await pumpEventQueue();
        return changes;
      }

      final record = _record('a', _illust, 1);
      await repository.upsert(record);
      expect(await announced(), 1);

      await enqueue(1);
      await repository.clearOutbox('a');
      await deleteRow(1, type: _novel);
      expect(await announced(), 1, reason: 'no row changed');

      await repository.commitView(
        record: record,
        writeLocal: true,
        enqueuePixiv: false,
        unsubmittedPixivDuration: Duration.zero,
      );
      await deleteRow(1);
      await repository.clear('a');
      expect(await announced(), 4);
    });

    test('clear removes only the selected account and its outbox', () async {
      for (final account in ['a', 'b']) {
        await enqueue(1, account: account, local: true);
      }
      await repository.clear('a');
      expect(await repository.count(accountId: 'a'), 0);
      expect(await repository.count(accountId: 'b'), 1);
      expect(await repository.pendingOutbox(accountId: 'a'), isEmpty);
      expect(await repository.pendingOutbox(accountId: 'b'), hasLength(1));
    });

    test(
      'mergeAll, deleteAll, v4 indexes, and search coalescing keep history fast and atomic',
      () async {
        final db = await database.database;
        expect(
          (await _explain(
            db,
            "SELECT id FROM history_records WHERE account_id = 'a' "
            "AND content_type = 'novel' ORDER BY last_viewed_at DESC, id DESC LIMIT 30",
          )).join(' '),
          contains('history_records_type_order'),
        );
        expect(
          (await _explain(
            db,
            "SELECT id FROM history_records WHERE account_id = 'a' "
            'AND author_id = 42 ORDER BY last_viewed_at DESC, id DESC LIMIT 30',
          )).join(' '),
          contains('history_records_author'),
        );

        var changeEvents = 0;
        final sub = repository.changes.listen((_) => changeEvents++);
        addTearDown(sub.cancel);

        final t1 = DateTime.utc(2026, 9, 1);
        final t2 = DateTime.utc(2026, 9, 2);
        final t3 = DateTime.utc(2026, 9, 3);
        await repository.upsert(_record('a', _illust, 1, viewedAt: t2));
        await Future<void>.delayed(Duration.zero);
        changeEvents = 0;

        // Deduplicates duplicate identities, skips older row 1, writes 2 & 3 once.
        final written = await repository.mergeAll('a', [
          _record('a', _illust, 1, viewedAt: t1),
          _record('a', _illust, 2, viewedAt: t1),
          _record('a', _illust, 2, viewedAt: t3),
          _record('a', _novel, 3, viewedAt: t2),
        ]);
        await Future<void>.delayed(Duration.zero);
        expect(written, 2);
        expect(changeEvents, 1);
        expect((await findRow(2))!.lastViewedAt, t3);

        // Overlapping searches coalesce superseded unstarted queries.
        final results = await Future.wait([
          repository.page(accountId: 'a', query: 'title'),
          repository.page(accountId: 'a', query: 'nonexistent-mid'),
          repository.page(accountId: 'a', query: '3'),
        ]);
        expect(results[1].records.map((r) => r.contentId), [3]);
        expect(results[2].records.map((r) => r.contentId), [3]);

        // deleteAll removes multiple rows in one transaction with one change event.
        changeEvents = 0;
        final deleted = await repository.deleteAll('a', const [
          (contentType: _illust, contentId: 1),
          (contentType: _illust, contentId: 2),
        ]);
        await Future<void>.delayed(Duration.zero);
        expect(deleted, 2);
        expect(changeEvents, 1);
        expect(await repository.count(accountId: 'a'), 1);
      },
    );
  });

  test(
    'HistoryTracker counts only elapsed visible segments and no timer',
    () async {
      final world = await _openHistoryWorld('pixiv-history-tracker-', _at);
      final clock = _ManualClock();
      final tracker = HistoryTracker(
        repository: world.repo,
        accountId: 'a',
        contentType: _illust,
        contentId: 7,
        snapshot: const HistorySnapshot(title: 'work', authorName: 'artist'),
        localHistoryEnabled: true,
        pixivHistoryEnabled: true,
        clock: clock,
      );

      await tracker.start();
      clock.advance(const Duration(seconds: 3));
      await tracker.pauseAndCommit();
      await tracker.start();
      clock.advance(const Duration(seconds: 8));
      await tracker.finish();

      final record = await world.repo.find(
        accountId: 'a',
        contentType: _illust,
        contentId: 7,
      );
      expect(record!.visibleDuration, const Duration(seconds: 11));
      expect(
        (await world.repo.pendingOutbox(
          accountId: 'a',
        )).single.unsubmittedDuration,
        const Duration(seconds: 11),
      );
    },
  );

  test(
    'tracker skips redundant idle commit on finish unless snapshot or settings change',
    () async {
      final world = await _openHistoryWorld('pixiv-history-idle-', _at);
      var changeEvents = 0;
      final sub = world.repo.changes.listen((_) => changeEvents++);
      addTearDown(sub.cancel);
      final clock = _ManualClock();
      final tracker = HistoryTracker(
        repository: world.repo,
        accountId: 'a',
        contentType: _illust,
        contentId: 8,
        snapshot: const HistorySnapshot(title: 'work', authorName: 'artist'),
        localHistoryEnabled: true,
        pixivHistoryEnabled: false,
        clock: clock,
      );

      await tracker.start();
      clock.advance(const Duration(seconds: 2));
      await tracker.pauseAndCommit();
      await tracker.finish();
      await pumpEventQueue();
      expect(changeEvents, 2);

      final updated = HistoryTracker(
        repository: world.repo,
        accountId: 'a',
        contentType: _illust,
        contentId: 9,
        snapshot: const HistorySnapshot(title: 'old', authorName: 'artist'),
        localHistoryEnabled: true,
        pixivHistoryEnabled: false,
        clock: clock,
      );
      await updated.start();
      await updated.pauseAndCommit();
      updated.updateSnapshot(
        const HistorySnapshot(title: 'new', authorName: 'artist'),
      );
      await updated.finish();
      await pumpEventQueue();
      expect(changeEvents, 5);
    },
  );
}

HistoryRecord _record(
  String accountId,
  HistoryContentType contentType,
  int contentId, {
  DateTime? viewedAt,
}) => HistoryRecord(
  accountId: accountId,
  contentType: contentType,
  contentId: contentId,
  lastViewedAt: viewedAt ?? _at(),
  snapshot: const HistorySnapshot(
    title: 'title',
    authorName: 'author',
    coverUrl: 'https://i.pximg.net/cover.jpg',
  ),
);

class _FakeRemote implements PixivHistoryRemote {
  final List<int> calls = [];
  bool shouldFail = false;
  Object failure = StateError('rejected');

  /// Runs while the POST is in flight.
  Future<void> Function()? inFlight;

  @override
  Future<void> addIllust(int illustId) async {
    calls.add(illustId);
    await inFlight?.call();
    if (shouldFail) throw failure;
  }
}

class _ManualClock implements HistoryElapsedClock {
  Duration _elapsed = Duration.zero;
  bool _running = false;

  void advance(Duration duration) {
    if (_running) _elapsed += duration;
  }

  @override
  Duration get elapsed => _elapsed;

  @override
  void start() => _running = true;

  @override
  void stop() => _running = false;

  @override
  void reset() => _elapsed = Duration.zero;
}
