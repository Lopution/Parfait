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
  - rust/crates/parfait-storage/**
reviewed: 2026-12-09
---

# Shared SQLite connections and downgrade policy

### SQLITE-01 One lazy connection and shared lifecycle per database
- **Rule:** Every local SQLite owner delegates connection lifecycle and
  `sqliteExecutionMode` to `SqliteDatabase`, backed by `parfait-storage`
  (`rusqlite` statically bundled in `libparfait_native.so` with
  `default-features = false` and trimmed `LIBSQLITE3_FLAGS`). Omitted
  `databasePath` uses private `:memory:` (`inMemoryDatabasePath`) under
  `FLUTTER_TEST` and `<resolveDefaultDatabasesDir>/<databaseName>` in
  production (Android `Context.getDatabasePath().parent`, iOS
  `NSDocumentDirectory`, desktop `<ApplicationSupportDirectory>/databases/` with
  one-time WAL-checkpoint atomic migration). `FLUTTER_TEST` runs via
  `syncInProcess` microtasks so `testWidgets` fake-async never stalls;
  production runs on `tokio::task::spawn_blocking`. Connections set
  `PRAGMA busy_timeout = 5000`, plus disk `PRAGMA journal_mode = WAL` and
  `PRAGMA synchronous = NORMAL` before `onConfigure`. Concurrent opens/closes
  share one future, and post-close access throws `StateError`.
- **Why:** Shared lifecycle prevents drift, fake-async stalls, cross-test
  `:memory:` leaks, immediate lock errors, and premature close returns.
- **Check:** `test/sqlite_database_test.dart` "sqliteDatabaseFactory selects mobile sqflite or FLUTTER_TEST FFI" "concurrent first database access opens once" "concurrent close waits for in-flight openDatabase to finish closing" "close during async default path skips openDatabase and rejects open" "routes default path to memory in test and <databasesPath>/<name> when enabled" "close is safe when never opened or failed and blocks later opens" "configures busy_timeout and disk WAL before caller onConfigure"
- **Code:** `lib/core/sqlite/sqlite_database.dart`, `rust/crates/parfait-storage/src/connection.rs`

### SQLITE-02 A database a newer build left is never opened as older
- **Rule:** Every database defines its `DowngradePolicy` in `parfait-storage`.
  `feeds.db` (schema v4, covering index `feed_snapshots_lru`) is a cache dropped
  and recreated on downgrade (`DeleteAndRecreate`). `actions.db`, `history.db`
  (v4, `foreign_keys = ON`, indexes `history_records_type_order` and
  `history_records_author`), `watchlater.db`, `recommendation.db`
  (`foreign_keys = ON`), and `local_novels.db` (v3, `ALTER TABLE` adding
  `encoding` in v2 and `pixiv_*` offline-link columns in v3) refuse downgrades
  (`Refuse`) with `StateError` naming the database and both versions.
  `SqliteActionStore` idempotently migrates legacy `feeds.db` `action_queue`
  rows into `actions.db` once and drops the legacy table. `close()` after a
  failed open completes quietly.
- **Why:** Downgrading `user_version` while keeping newer tables breaks
  re-upgrade migrations, and storing offline actions in a drop-on-downgrade
  cache lost pending mutations.
- **Check:** `test/database_downgrade_test.dart` "a database a newer build left behind", `test/action_queue_test.dart` "migrates legacy feeds.db action_queue once and survives feeds downgrade", `test/local_novel_test.dart` "v1 database upgrades to v2 preserving legacy rows and persisting encoding"
- **Code:** `lib/core/sqlite/sqlite_database.dart`, `lib/core/actionqueue/action_database.dart`, `lib/core/actionqueue/action_store.dart`, `lib/core/history/history_database.dart`, `lib/core/paging/feed_database.dart`, `lib/core/watchlater/watch_later_database.dart`, `lib/core/localnovel/local_novel_database.dart`, `lib/core/recommendation/recommendation_database.dart`, `rust/crates/parfait-storage/src/connection.rs`
