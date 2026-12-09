/// Native SQLite connection owner for `actions.db` (schema & migrations live in
/// `parfait-storage::actions`). See `backend/sqlite.md`.
library;

import 'package:parfait_native/parfait_native.dart' as native;

import '../sqlite/sqlite_database.dart';

/// Owns the one lazy SQLite connection used by offline action queue persistence.
///
/// A database left behind by a newer app build refuses to open (`SQLITE-02`)
/// rather than losing pending mutations.
class ActionDatabase extends SqliteDatabase {
  ActionDatabase({super.databasePath})
    : super(
        kind: native.StorageDbKindDto.actions,
        databaseName: databaseName,
        schemaVersion: schemaVersion,
        closedMessage: 'action database is closed',
      );

  static const databaseName = 'actions.db';
  static const actionTable = 'action_queue';
  static const schemaVersion = 1;
}
