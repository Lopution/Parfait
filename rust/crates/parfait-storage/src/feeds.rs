//! `feeds.db` (schema v4, delete-on-downgrade cache database).

use std::path::PathBuf;

use rusqlite::{params, OptionalExtension, Transaction};

use crate::connection::{DatabaseTarget, DowngradePolicy, SchemaSpec, StorageDatabase};
use crate::error::{StorageError, StorageResult};

pub const DATABASE_NAME: &str = "feeds.db";
pub const SCHEMA_VERSION: i32 = 4;

pub const FEED_SCHEMA: SchemaSpec = SchemaSpec {
    db_name: DATABASE_NAME,
    closed_message: "feed database is closed",
    schema_version: SCHEMA_VERSION,
    foreign_keys: false,
    downgrade_policy: DowngradePolicy::DeleteAndRecreate,
    on_create: create_schema,
    on_upgrade: upgrade_schema,
    ensure_indexes: None,
};

fn create_schema(tx: &Transaction<'_>) -> StorageResult<()> {
    tx.execute_batch(
        "CREATE TABLE feed_snapshots (
            account_id TEXT NOT NULL,
            feed_key TEXT NOT NULL,
            ids TEXT NOT NULL,
            entities TEXT NOT NULL,
            cursor TEXT,
            saved_at INTEGER NOT NULL,
            snapshot_version INTEGER NOT NULL DEFAULT 1,
            PRIMARY KEY (account_id, feed_key)
        );
        CREATE INDEX IF NOT EXISTS feed_snapshots_lru
        ON feed_snapshots (account_id, saved_at DESC, feed_key);",
    )?;
    Ok(())
}

fn upgrade_schema(tx: &Transaction<'_>, old_version: i32, _new_version: i32) -> StorageResult<()> {
    if old_version < 1 {
        create_schema(tx)?;
        return Ok(());
    }
    if old_version < 4 {
        tx.execute_batch(
            "CREATE INDEX IF NOT EXISTS feed_snapshots_lru
            ON feed_snapshots (account_id, saved_at DESC, feed_key);",
        )?;
    }
    // Deliberately keep any legacy v2 `action_queue` rows intact here;
    // `ActionStore` migrates them into `actions.db` and drops the table.
    Ok(())
}

/// Undecoded `feed_snapshots` row.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawFeedSnapshot {
    pub ids_json: String,
    pub entities_json: String,
    pub cursor: Option<String>,
    /// Epoch milliseconds when written.
    pub saved_at_ms: i64,
    pub snapshot_version: i64,
}

/// Outcome of `FeedStore::read_raw`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ReadRawOutcome {
    Hit(RawFeedSnapshot),
    Miss,
    /// Row existed but was expired or had invalid column types; row was deleted.
    Discarded,
}

/// Persistent store over `feeds.db`.
pub struct FeedStore {
    db: StorageDatabase,
}

impl FeedStore {
    pub fn open_in_memory() -> Self {
        Self {
            db: StorageDatabase::in_memory(FEED_SCHEMA),
        }
    }

    pub fn open_file(path: impl Into<PathBuf>) -> Self {
        Self {
            db: StorageDatabase::file(path, FEED_SCHEMA),
        }
    }

    pub fn open(target: DatabaseTarget) -> Self {
        Self {
            db: StorageDatabase::new(target, FEED_SCHEMA),
        }
    }

    pub fn database(&self) -> &StorageDatabase {
        &self.db
    }

    pub fn close(&self) {
        self.db.close();
    }

    /// Reads the raw JSON columns for one feed. Deletes expired (`now_ms - saved_at_ms > max_age_ms`)
    /// or type-corrupted rows and returns `ReadRawOutcome::Discarded`.
    ///
    /// Checks `saved_at` validity/freshness in SQL via `CASE WHEN` so expired or
    /// corrupt rows never read overflow pages or allocate large `ids`/`entities`
    /// TEXT blobs just to discard them.
    pub fn read_raw(
        &self,
        account_id: &str,
        feed_key: &str,
        now_ms: i64,
        max_age_ms: i64,
    ) -> StorageResult<ReadRawOutcome> {
        let min_saved_at_ms = now_ms.saturating_sub(max_age_ms);
        self.db.with_conn(|conn| {
            let row = {
                let mut stmt = conn.prepare(
                    "SELECT
                       saved_at,
                       snapshot_version,
                       CASE WHEN typeof(saved_at) = 'integer' AND saved_at >= ?3 THEN ids ELSE NULL END,
                       CASE WHEN typeof(saved_at) = 'integer' AND saved_at >= ?3 THEN entities ELSE NULL END,
                       CASE WHEN typeof(saved_at) = 'integer' AND saved_at >= ?3 THEN cursor ELSE NULL END
                     FROM feed_snapshots
                     WHERE account_id = ?1 AND feed_key = ?2
                     LIMIT 1",
                )?;
                stmt.query_row(params![account_id, feed_key, min_saved_at_ms], |row| {
                    let saved_at = row.get_ref(0)?.as_i64().ok();
                    let version = row.get_ref(1)?.as_i64().ok();
                    let fresh = saved_at
                        .is_some_and(|saved_at_ms| now_ms.saturating_sub(saved_at_ms) <= max_age_ms);
                    if !fresh || version.is_none() {
                        return Ok((None, None, None, saved_at, version));
                    }
                    let ids = row.get_ref(2)?.as_str().ok().map(str::to_owned);
                    let entities = row.get_ref(3)?.as_str().ok().map(str::to_owned);
                    let cursor = match row.get_ref(4)? {
                        rusqlite::types::ValueRef::Null => Some(None),
                        rusqlite::types::ValueRef::Text(b) => {
                            std::str::from_utf8(b).ok().map(|s| Some(s.to_owned()))
                        }
                        _ => None,
                    };
                    Ok((ids, entities, cursor, saved_at, version))
                })
                .optional()?
            };

            let Some((ids, entities, cursor, saved_at, version)) = row else {
                return Ok(ReadRawOutcome::Miss);
            };

            let (
                Some(ids_json),
                Some(entities_json),
                Some(cursor),
                Some(saved_at_ms),
                Some(snapshot_version),
            ) = (ids, entities, cursor, saved_at, version)
            else {
                conn.execute(
                    "DELETE FROM feed_snapshots WHERE account_id = ?1 AND feed_key = ?2",
                    params![account_id, feed_key],
                )?;
                return Ok(ReadRawOutcome::Discarded);
            };

            Ok(ReadRawOutcome::Hit(RawFeedSnapshot {
                ids_json,
                entities_json,
                cursor,
                saved_at_ms,
                snapshot_version,
            }))
        })
    }

    pub fn discard_corrupt(&self, account_id: &str, feed_key: &str) -> StorageResult<()> {
        self.db.with_conn(|conn| {
            conn.execute(
                "DELETE FROM feed_snapshots WHERE account_id = ?1 AND feed_key = ?2",
                params![account_id, feed_key],
            )?;
            Ok(())
        })
    }

    /// Atomically upserts one feed snapshot and evicts older rows beyond `max_entries_per_account`.
    #[allow(clippy::too_many_arguments)]
    pub fn write_encoded(
        &self,
        account_id: &str,
        feed_key: &str,
        ids_json: &str,
        entities_json: &str,
        cursor: Option<&str>,
        saved_at_ms: i64,
        snapshot_version: i64,
        max_entries_per_account: usize,
    ) -> StorageResult<()> {
        let cap = i64::try_from(max_entries_per_account).map_err(|_| {
            StorageError::InvalidArgument("max_entries_per_account overflow".to_owned())
        })?;
        self.db.with_tx(|tx| {
            tx.execute(
                "INSERT OR REPLACE INTO feed_snapshots
                 (account_id, feed_key, ids, entities, cursor, saved_at, snapshot_version)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                params![
                    account_id,
                    feed_key,
                    ids_json,
                    entities_json,
                    cursor,
                    saved_at_ms,
                    snapshot_version
                ],
            )?;
            tx.execute(
                "DELETE FROM feed_snapshots
                 WHERE account_id = ?1 AND feed_key IN (
                   SELECT feed_key FROM feed_snapshots
                   WHERE account_id = ?2
                   ORDER BY saved_at DESC
                   LIMIT -1 OFFSET ?3
                 )",
                params![account_id, account_id, cap],
            )?;
            Ok(())
        })
    }

    pub fn clear_account(&self, account_id: &str) -> StorageResult<()> {
        self.db.with_conn(|conn| {
            conn.execute(
                "DELETE FROM feed_snapshots WHERE account_id = ?1",
                params![account_id],
            )?;
            Ok(())
        })
    }
}
