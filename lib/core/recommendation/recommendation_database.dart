/// SQLite connection and schema owner for the local `recommendation.db`
/// database. Connection lifecycle and factory selection live in
/// [SqliteDatabase] (`SQLITE-01`, `SQLITE-02`).
library;

import 'package:sqflite/sqflite.dart';

import '../sqlite/sqlite_database.dart';

/// Owns the single lazy SQLite connection used by the local recommendation
/// engine. Tests inject an FFI [DatabaseFactory] and unique [databasePath] or
/// rely on the default isolated in-memory database (`TEST-07`).
class RecommendationDatabase {
  RecommendationDatabase({DatabaseFactory? factory, String? databasePath})
    : _sqlite = SqliteDatabase(
        databaseName: databaseName,
        schemaVersion: schemaVersion,
        closedMessage: 'recommendation database is closed',
        factory: factory,
        databasePath: databasePath,
        onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: (db, _) => _createSchema(db),
        onUpgrade: _upgrade,
        onDowngrade: SqliteDatabase.refuseDowngrade(databaseName),
      );

  static const databaseName = 'recommendation.db';
  static const signalsTable = 'rec_signal_events';
  static const softDislikesTable = 'rec_soft_dislikes';
  static const suppressionsTable = 'rec_profile_suppressions';
  static const impressionsTable = 'rec_impressions';
  static const seedCacheTable = 'rec_seed_cache';
  static const accountMetaTable = 'rec_account_meta';
  static const schemaVersion = 2;

  final SqliteDatabase _sqlite;

  Future<Database> get database => _sqlite.database;

  Future<void> close() => _sqlite.close();

  static Future<void> _createSchema(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE $signalsTable (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        account_id TEXT NOT NULL,
        content_type TEXT NOT NULL CHECK (content_type IN ('illust', 'novel')),
        work_subtype TEXT NOT NULL DEFAULT 'unknown'
          CHECK (work_subtype IN ('illust', 'manga', 'unknown')),
        work_id INTEGER NOT NULL,
        author_id INTEGER NOT NULL DEFAULT 0,
        author_name TEXT NOT NULL DEFAULT '',
        signal_kind TEXT NOT NULL CHECK (
          signal_kind IN (
            'dwell',
            'bookmark',
            'watch_later',
            'download',
            'bookmark_warmup'
          )
        ),
        weight REAL NOT NULL,
        tags_text TEXT,
        occurred_at INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX ${signalsTable}_identity
      ON $signalsTable (account_id, content_type, work_id, signal_kind)
    ''');
    await db.execute('''
      CREATE INDEX ${signalsTable}_recent
      ON $signalsTable (account_id, content_type, occurred_at DESC)
    ''');

    await db.execute('''
      CREATE TABLE $softDislikesTable (
        account_id TEXT NOT NULL,
        content_type TEXT NOT NULL CHECK (content_type IN ('illust', 'novel')),
        target_kind TEXT NOT NULL CHECK (target_kind IN ('work', 'tag', 'author')),
        target_key TEXT NOT NULL,
        display_label TEXT NOT NULL DEFAULT '',
        penalty REAL NOT NULL,
        created_at INTEGER NOT NULL,
        PRIMARY KEY (account_id, content_type, target_kind, target_key)
      )
    ''');

    await db.execute('''
      CREATE TABLE $suppressionsTable (
        account_id TEXT NOT NULL,
        content_type TEXT NOT NULL CHECK (content_type IN ('illust', 'novel')),
        target_kind TEXT NOT NULL CHECK (target_kind IN ('tag', 'author')),
        target_key TEXT NOT NULL,
        display_label TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        PRIMARY KEY (account_id, content_type, target_kind, target_key)
      )
    ''');

    await db.execute('''
      CREATE TABLE $impressionsTable (
        account_id TEXT NOT NULL,
        content_type TEXT NOT NULL CHECK (content_type IN ('illust', 'novel')),
        work_id INTEGER NOT NULL,
        author_id INTEGER NOT NULL DEFAULT 0,
        tags_text TEXT,
        last_shown_at INTEGER NOT NULL,
        show_count INTEGER NOT NULL DEFAULT 1,
        PRIMARY KEY (account_id, content_type, work_id)
      )
    ''');
    await db.execute('''
      CREATE INDEX ${impressionsTable}_lru
      ON $impressionsTable (account_id, content_type, last_shown_at DESC)
    ''');

    await db.execute('''
      CREATE TABLE $seedCacheTable (
        account_id TEXT NOT NULL,
        seed_work_id INTEGER NOT NULL,
        fetched_at INTEGER NOT NULL,
        payload_json TEXT NOT NULL,
        PRIMARY KEY (account_id, seed_work_id)
      )
    ''');
    await db.execute('''
      CREATE INDEX ${seedCacheTable}_lru
      ON $seedCacheTable (account_id, fetched_at DESC)
    ''');

    await db.execute('''
      CREATE TABLE $accountMetaTable (
        account_id TEXT NOT NULL PRIMARY KEY,
        bookmark_warmup_at INTEGER,
        last_rebuilt_at INTEGER
      )
    ''');
  }

  static Future<void> _upgrade(
    Database db,
    int oldVersion,
    int newVersion,
  ) async {
    if (oldVersion < 1) {
      await _createSchema(db);
      return;
    }
    if (oldVersion < 2) {
      final cols = await db.rawQuery('PRAGMA table_info($impressionsTable)');
      final existing = {for (final row in cols) row['name'] as String};
      if (!existing.contains('author_id')) {
        await db.execute(
          'ALTER TABLE $impressionsTable ADD COLUMN author_id INTEGER NOT NULL DEFAULT 0',
        );
      }
      if (!existing.contains('tags_text')) {
        await db.execute(
          'ALTER TABLE $impressionsTable ADD COLUMN tags_text TEXT',
        );
      }
    }
  }
}
