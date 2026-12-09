---
prefix: SQLITE
applies_to:
  - lib/core/sqlite/**
  - lib/core/actionqueue/action_database.dart
  - lib/core/actionqueue/action_store.dart
  - lib/core/history/history_database.dart
  - lib/core/paging/feed_database.dart
  - lib/core/watchlater/watch_later_database.dart
  - lib/core/localnovel/local_novel_database.dart
  - lib/core/recommendation/recommendation_database.dart
reviewed: 2026-12-09
---

# Shared SQLite connections and downgrade policy

### SQLITE-01 One lazy connection and shared lifecycle per database
- **Rule:** Every local SQLite owner delegates factory selection and connection
  lifecycle to `SqliteDatabase` (`sqliteDatabaseFactory`). Omitted
  `databasePath` uses `sqflite.inMemoryDatabasePath` (`singleInstance: false`)
  under `FLUTTER_TEST` and `<getDatabasesPath>/<databaseName>`
  (`singleInstance: true`) in production; under `FLUTTER_TEST`, FFI uses
  `databaseFactoryFfiNoIsolate`. Every connection opens with
  `PRAGMA busy_timeout = 5000`, and non-memory paths enable
  `PRAGMA journal_mode = WAL` and `PRAGMA synchronous = NORMAL` via `rawQuery`
  before caller `onConfigure`.
  Concurrent first opens share one future, concurrent `close()` calls await the
  same close future (skipping `openDatabase` if closed while resolving the
  default path), and later access throws `StateError`.
- **Why:** Duplicated factory helpers and `open`/`close` boilerplate drifted
  across the databases; isolate-backed FFI replies bypassed `testWidgets`
  fake-async zones, shared `:memory:` instances leaked rows between tests,
  unconfigured connections hit immediate lock errors under concurrent writes,
  and concurrent `close()` callers previously returned before the connection
  closed.
- **Check:** `test/sqlite_database_test.dart` "sqliteDatabaseFactory selects mobile sqflite or FLUTTER_TEST FFI" "concurrent first database access opens once" "concurrent close waits for in-flight openDatabase to finish closing" "close during async default path skips openDatabase and rejects open" "routes default path to memory in test and <databasesPath>/<name> when enabled" "close is safe when never opened or failed and blocks later opens" "configures busy_timeout and disk WAL before caller onConfigure"
- **Code:** `lib/core/sqlite/sqlite_database.dart`

### SQLITE-02 A database a newer build left is never opened as older
- **Rule:** Every database owner sets `onDowngrade` explicitly. `feeds.db`
  (schema v4 with covering LRU index `feed_snapshots_lru`), a cache, holds
  only feed snapshots and is dropped and created afresh
  (`onDatabaseDowngradeDelete`). `actions.db`, `history.db` (schema v4 with
  composite indexes `history_records_type_order` and `history_records_author`),
  `watchlater.db`, `recommendation.db` and `local_novels.db` (schema v3 with explicit `ALTER TABLE`
  migrations adding nullable `encoding TEXT` in v2 and Pixiv offline-link columns
  `pixiv_novel_id`, `pixiv_series_id`, `pixiv_series_title` in v3, persisting detected
  `LocalNovelEncoding` on import and reloading it via `list`/`get`) refuse
  to open (`SqliteDatabase.refuseDowngrade`) with a `StateError` naming the
  database and both versions; their feature shows its load error.
  `SqliteActionStore` idempotently migrates any legacy `action_queue` rows
  from `feeds.db` into `actions.db` on first open and drops the legacy
  table. `close()` after a failed open completes quietly.
- **Why:** Without `onDowngrade` sqflite lowers the version and keeps the newer
  tables, so the newer build, back again, re-ran a migration it had run and
  the database stopped opening; keeping queued offline actions inside a
  drop-on-downgrade cache database also lost pending mutations on rollback.
- **Check:** `test/database_downgrade_test.dart` "a database a newer build left behind", `test/action_queue_test.dart` "migrates legacy feeds.db action_queue once and survives feeds downgrade", `test/local_novel_test.dart` "v1 database upgrades to v2 preserving legacy rows and persisting encoding"
- **Code:** `lib/core/sqlite/sqlite_database.dart`, `lib/core/actionqueue/action_database.dart`, `lib/core/actionqueue/action_store.dart`, `lib/core/history/history_database.dart`, `lib/core/paging/feed_database.dart`, `lib/core/watchlater/watch_later_database.dart`, `lib/core/localnovel/local_novel_database.dart`, `lib/core/recommendation/recommendation_database.dart`
