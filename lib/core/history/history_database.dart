/// Native SQLite connection owner for `history.db` (schema v4, `foreign_keys`,
/// and v1..v4 upgrades live in `parfait-storage::history`). See `backend/sqlite.md`.
library;

import 'package:parfait_native/parfait_native.dart' as native;

import '../sqlite/sqlite_database.dart';

/// Owns the one lazy SQLite connection used by the history feature.
class HistoryDatabase extends SqliteDatabase {
  HistoryDatabase({super.databasePath})
    : super(
        kind: native.StorageDbKindDto.history,
        databaseName: databaseName,
        schemaVersion: schemaVersion,
        closedMessage: 'history database is closed',
      );

  static const databaseName = 'history.db';
  static const historyTable = 'history_records';
  static const outboxTable = 'pixiv_history_outbox';
  static const schemaVersion = 4;
}
