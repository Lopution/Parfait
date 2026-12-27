//! `watchlater.db` (schema v1). Preserves implicit `rowid` for same-millisecond
//! `INSERT OR REPLACE` tiebreaking (`ORDER BY added_at DESC, rowid DESC`).

use std::collections::HashSet;
use std::path::PathBuf;

use rusqlite::{params, Transaction};

use crate::connection::{DatabaseTarget, DowngradePolicy, SchemaSpec, StorageDatabase};
use crate::error::StorageResult;

pub const DATABASE_NAME: &str = "watchlater.db";
pub const TABLE: &str = "watch_later_entries";
pub const SCHEMA_VERSION: i32 = 1;

pub const WATCH_LATER_SCHEMA: SchemaSpec = SchemaSpec {
    db_name: DATABASE_NAME,
    closed_message: "watch-later database is closed",
    schema_version: SCHEMA_VERSION,
    foreign_keys: false,
    downgrade_policy: DowngradePolicy::Refuse,
    on_create: create_schema,
    on_upgrade: upgrade_schema,
    ensure_indexes: None,
};

fn create_schema(tx: &Transaction<'_>) -> StorageResult<()> {
    // Deliberately keeps implicit `rowid` (NOT `WITHOUT ROWID`).
    tx.execute_batch(
        "CREATE TABLE watch_later_entries (
            account_id TEXT NOT NULL,
            illust_id INTEGER NOT NULL,
            added_at INTEGER NOT NULL,
            payload TEXT NOT NULL,
            PRIMARY KEY (account_id, illust_id)
        );
        CREATE INDEX watch_later_entries_order
        ON watch_later_entries (account_id, added_at DESC);",
    )?;
    Ok(())
}

fn upgrade_schema(tx: &Transaction<'_>, old_version: i32, _new_version: i32) -> StorageResult<()> {
    if old_version < 1 {
        create_schema(tx)?;
    }
    Ok(())
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WatchLaterRow {
    pub illust_id: i64,
    /// Epoch milliseconds when added.
    pub added_at_ms: i64,
    pub payload_json: String,
}

/// Pure-local CRUD store over `watchlater.db`.
pub struct WatchLaterStore {
    db: StorageDatabase,
}

impl WatchLaterStore {
    pub fn open_in_memory() -> Self {
        Self {
            db: StorageDatabase::in_memory(WATCH_LATER_SCHEMA),
        }
    }

    pub fn open_file(path: impl Into<PathBuf>) -> Self {
        Self {
            db: StorageDatabase::file(path, WATCH_LATER_SCHEMA),
        }
    }

    pub fn open(target: DatabaseTarget) -> Self {
        Self {
            db: StorageDatabase::new(target, WATCH_LATER_SCHEMA),
        }
    }

    pub fn database(&self) -> &StorageDatabase {
        &self.db
    }

    pub fn close(&self) {
        self.db.close();
    }

    pub fn list(&self, account_id: &str) -> StorageResult<Vec<WatchLaterRow>> {
        self.db.with_conn(|conn| {
            let mut stmt = conn.prepare(
                "SELECT illust_id, added_at, payload
                 FROM watch_later_entries
                 WHERE account_id = ?1
                 ORDER BY added_at DESC, rowid DESC",
            )?;
            let mapped = stmt.query_map(params![account_id], |row| {
                Ok(WatchLaterRow {
                    illust_id: row.get(0)?,
                    added_at_ms: row.get(1)?,
                    payload_json: row.get(2)?,
                })
            })?;
            let mut result = Vec::new();
            for row in mapped {
                result.push(row?);
            }
            Ok(result)
        })
    }

    pub fn add(
        &self,
        account_id: &str,
        illust_id: i64,
        added_at_ms: i64,
        payload_json: &str,
    ) -> StorageResult<()> {
        self.db.with_conn(|conn| {
            conn.execute(
                "INSERT OR REPLACE INTO watch_later_entries (account_id, illust_id, added_at, payload)
                 VALUES (?1, ?2, ?3, ?4)",
                params![account_id, illust_id, added_at_ms, payload_json],
            )?;
            Ok(())
        })
    }

    pub fn restore_all(&self, account_id: &str, entries: &[WatchLaterRow]) -> StorageResult<()> {
        if entries.is_empty() {
            return Ok(());
        }
        self.db.with_tx(|tx| {
            let mut stmt = tx.prepare(
                "INSERT OR REPLACE INTO watch_later_entries (account_id, illust_id, added_at, payload)
                 VALUES (?1, ?2, ?3, ?4)",
            )?;
            for entry in entries {
                stmt.execute(params![
                    account_id,
                    entry.illust_id,
                    entry.added_at_ms,
                    entry.payload_json,
                ])?;
            }
            Ok(())
        })
    }

    pub fn remove_all(&self, account_id: &str, illust_ids: &[i64]) -> StorageResult<()> {
        let unique: HashSet<i64> = illust_ids.iter().copied().collect();
        if unique.is_empty() {
            return Ok(());
        }
        self.db.with_tx(|tx| {
            let mut stmt = tx.prepare(
                "DELETE FROM watch_later_entries WHERE account_id = ?1 AND illust_id = ?2",
            )?;
            for id in unique {
                stmt.execute(params![account_id, id])?;
            }
            Ok(())
        })
    }

    pub fn clear(&self, account_id: &str) -> StorageResult<()> {
        self.db.with_conn(|conn| {
            conn.execute(
                "DELETE FROM watch_later_entries WHERE account_id = ?1",
                params![account_id],
            )?;
            Ok(())
        })
    }
}
