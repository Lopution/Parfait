/// Native SQLite connection owner for `local_novels.db` (schema v3 & v1..v3
/// upgrades live in `parfait-storage::local_novels`). See `backend/sqlite.md`.
library;

import 'package:parfait_native/parfait_native.dart' as native;

import '../sqlite/sqlite_database.dart';

/// Owns the one lazy SQLite connection used by the local-novel library index.
class LocalNovelDatabase extends SqliteDatabase {
  LocalNovelDatabase({super.databasePath})
    : super(
        kind: native.StorageDbKindDto.localNovels,
        databaseName: databaseName,
        schemaVersion: schemaVersion,
        closedMessage: 'local novel database is closed',
      );

  static const databaseName = 'local_novels.db';
  static const table = 'local_novels';
  static const schemaVersion = 3;
}
