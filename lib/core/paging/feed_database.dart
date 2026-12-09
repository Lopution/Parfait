/// Native SQLite connection owner for `feeds.db` (schema, v4 LRU index, and
/// delete-on-downgrade live in `parfait-storage::feeds`). See `backend/sqlite.md`.
library;

import 'package:parfait_native/parfait_native.dart' as native;

import '../sqlite/sqlite_database.dart';

/// Owns the one lazy SQLite connection used by feed snapshot persistence.
///
/// A cache: a newer build's schema is deleted and recreated afresh (`SQLITE-02`).
class FeedDatabase extends SqliteDatabase {
  FeedDatabase({super.databasePath})
    : super(
        kind: native.StorageDbKindDto.feeds,
        databaseName: databaseName,
        schemaVersion: schemaVersion,
        closedMessage: 'feed database is closed',
      );

  static const databaseName = 'feeds.db';
  static const snapshotTable = 'feed_snapshots';
  static const schemaVersion = 4;
}
