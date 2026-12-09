/// Native SQLite connection owner for `watchlater.db` (schema & implicit rowid
/// ordering live in `parfait-storage::watch_later`). See `backend/sqlite.md`.
library;

import 'package:parfait_native/parfait_native.dart' as native;

import '../sqlite/sqlite_database.dart';

/// Owns the one lazy SQLite connection used by the watch-later feature.
class WatchLaterDatabase extends SqliteDatabase {
  WatchLaterDatabase({super.databasePath})
    : super(
        kind: native.StorageDbKindDto.watchLater,
        databaseName: databaseName,
        schemaVersion: schemaVersion,
        closedMessage: 'watch-later database is closed',
      );

  static const databaseName = 'watchlater.db';
  static const table = 'watch_later_entries';
  static const schemaVersion = 1;
}
