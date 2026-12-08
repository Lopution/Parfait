/// SQLite connection and schema owner for the local `local_novels.db`
/// database. [LocalNovelDatabase] owns the schema; connection lifecycle and
/// factory choice live in [SqliteDatabase], and CRUD belongs to
/// [LocalNovelRepository]. See `backend/sqlite.md`.
library;

import 'package:sqflite/sqflite.dart';

import '../sqlite/sqlite_database.dart';

/// Owns the one SQLite connection used by the local-novel library index.
class LocalNovelDatabase extends SqliteDatabase {
  LocalNovelDatabase({super.factory, super.databasePath})
    : super(
        databaseName: databaseName,
        schemaVersion: schemaVersion,
        closedMessage: 'local novel database is closed',
        onCreate: (db, _) => _createSchema(db),
        onUpgrade: _upgrade,
      );

  static const databaseName = 'local_novels.db';
  static const table = 'local_novels';
  static const schemaVersion = 3;

  static Future<void> _createSchema(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE $table (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        title TEXT NOT NULL,
        author TEXT,
        path TEXT NOT NULL UNIQUE,
        char_count INTEGER NOT NULL DEFAULT 0,
        imported_at INTEGER NOT NULL,
        read_offset INTEGER,
        encoding TEXT,
        pixiv_novel_id INTEGER,
        pixiv_series_id INTEGER,
        pixiv_series_title TEXT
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
      await db.execute('ALTER TABLE $table ADD COLUMN encoding TEXT');
    }
    if (oldVersion < 3) {
      await db.execute('ALTER TABLE $table ADD COLUMN pixiv_novel_id INTEGER');
      await db.execute('ALTER TABLE $table ADD COLUMN pixiv_series_id INTEGER');
      await db.execute('ALTER TABLE $table ADD COLUMN pixiv_series_title TEXT');
    }
  }
}
