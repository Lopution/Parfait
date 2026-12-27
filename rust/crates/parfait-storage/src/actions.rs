//! `actions.db` (schema v1) + idempotent legacy `feeds.db` `action_queue` migration.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use rusqlite::{params, Connection, OptionalExtension, Transaction, TransactionBehavior};

use crate::connection::{DatabaseTarget, DowngradePolicy, SchemaSpec, StorageDatabase};
use crate::error::{StorageError, StorageResult};
use crate::feeds::FeedStore;

pub const DATABASE_NAME: &str = "actions.db";
pub const ACTION_TABLE: &str = "action_queue";
pub const SCHEMA_VERSION: i32 = 1;

pub const ACTION_SCHEMA: SchemaSpec = SchemaSpec {
    db_name: DATABASE_NAME,
    closed_message: "action database is closed",
    schema_version: SCHEMA_VERSION,
    foreign_keys: false,
    downgrade_policy: DowngradePolicy::Refuse,
    on_create: create_schema,
    on_upgrade: upgrade_schema,
    ensure_indexes: Some(ensure_indexes),
};

const ACTION_SECONDARY_INDEXES_SQL: &str = "
CREATE INDEX IF NOT EXISTS aq_dedupe
ON action_queue(owner, status, dedupe_key, id);
CREATE INDEX IF NOT EXISTS aq_ready_id
ON action_queue(owner, status, id, next_attempt_at);
CREATE INDEX IF NOT EXISTS aq_owner_id
ON action_queue(owner, id);
CREATE INDEX IF NOT EXISTS aq_running
ON action_queue(id) WHERE status = 'running';";

fn create_schema(tx: &Transaction<'_>) -> StorageResult<()> {
    tx.execute_batch(
        "CREATE TABLE action_queue (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            owner TEXT NOT NULL,
            type TEXT NOT NULL,
            dedupe_key TEXT NOT NULL,
            payload TEXT NOT NULL,
            status TEXT NOT NULL CHECK (status IN ('pending','running','failed')),
            attempt INTEGER NOT NULL DEFAULT 0,
            next_attempt_at INTEGER,
            created_at INTEGER NOT NULL
        );
        CREATE INDEX aq_ready
        ON action_queue(owner, status, next_attempt_at);",
    )?;
    tx.execute_batch(ACTION_SECONDARY_INDEXES_SQL)?;
    Ok(())
}

fn upgrade_schema(tx: &Transaction<'_>, old_version: i32, _new_version: i32) -> StorageResult<()> {
    if old_version < 1 {
        create_schema(tx)?;
    }
    Ok(())
}

fn has_action_indexes(conn: &Connection) -> StorageResult<bool> {
    let count: i64 = conn.query_row(
        "SELECT COUNT(*) FROM sqlite_master
         WHERE type = 'index'
           AND name IN ('aq_dedupe', 'aq_ready_id', 'aq_owner_id', 'aq_running')",
        [],
        |r| r.get(0),
    )?;
    Ok(count == 4)
}

fn ensure_indexes(conn: &mut Connection) -> StorageResult<()> {
    if has_action_indexes(conn)? {
        return Ok(());
    }
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
    if !has_action_indexes(&tx)? {
        tx.execute_batch(ACTION_SECONDARY_INDEXES_SQL)?;
    }
    tx.commit()?;
    Ok(())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ActionStatus {
    Pending,
    Running,
    Failed,
}

impl ActionStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Pending => "pending",
            Self::Running => "running",
            Self::Failed => "failed",
        }
    }

    pub fn from_db(raw: &str) -> StorageResult<Self> {
        match raw {
            "pending" => Ok(Self::Pending),
            "running" => Ok(Self::Running),
            "failed" => Ok(Self::Failed),
            other => Err(StorageError::CorruptData(format!(
                "unknown action status {other}"
            ))),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ActionDraft {
    pub owner: String,
    pub action_type: String,
    pub dedupe_key: String,
    pub payload: String,
    pub status: ActionStatus,
    pub attempt: i64,
    /// Epoch ms when eligible; `None` = immediately ready.
    pub next_attempt_at_ms: Option<i64>,
    /// Epoch ms when enqueued.
    pub created_at_ms: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StoredAction {
    pub id: i64,
    pub owner: String,
    pub action_type: String,
    pub dedupe_key: String,
    pub payload: String,
    pub status: ActionStatus,
    pub attempt: i64,
    pub next_attempt_at_ms: Option<i64>,
    pub created_at_ms: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RecoverResult {
    pub reset: usize,
    pub dropped: usize,
}

/// SQLite-backed offline action queue store over `actions.db`.
pub struct ActionStore {
    db: StorageDatabase,
    legacy_feeds: Option<Arc<FeedStore>>,
    legacy_migrated: Mutex<bool>,
}

impl ActionStore {
    pub fn open_in_memory() -> Self {
        Self::open(DatabaseTarget::InMemory, None)
    }

    pub fn open_file(path: impl Into<PathBuf>, legacy_feeds: Option<Arc<FeedStore>>) -> Self {
        Self::open(DatabaseTarget::File(path.into()), legacy_feeds)
    }

    pub fn open(target: DatabaseTarget, legacy_feeds: Option<Arc<FeedStore>>) -> Self {
        let migrated = legacy_feeds.is_none();
        Self {
            db: StorageDatabase::new(target, ACTION_SCHEMA),
            legacy_feeds,
            legacy_migrated: Mutex::new(migrated),
        }
    }

    pub fn database(&self) -> &StorageDatabase {
        &self.db
    }

    pub fn close(&self) {
        self.db.close();
    }

    fn ensure_ready(&self) -> StorageResult<()> {
        self.db.ensure_open()?;
        let mut migrated = self
            .legacy_migrated
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if !*migrated {
            if let Some(legacy) = &self.legacy_feeds {
                self.migrate_legacy_actions(legacy)?;
            }
            *migrated = true;
        }
        Ok(())
    }

    /// Idempotently copies any legacy `action_queue` rows out of `feeds.db` into
    /// `actions.db` in one transaction with 8-column multiset deduplication, then
    /// drops the legacy table from `feeds.db` (`SQLITE-02`).
    #[optimize(size)]
    pub fn migrate_legacy_actions(&self, legacy: &FeedStore) -> StorageResult<()> {
        let legacy_rows: Option<Vec<LegacyActionRow>> = legacy.database().with_conn(|conn| {
            let exists: Option<String> = conn
                .query_row(
                    "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?1",
                    params![ACTION_TABLE],
                    |row| row.get(0),
                )
                .optional()?;
            if exists.is_none() {
                return Ok(None);
            }
            let mut stmt = conn.prepare(
                "SELECT owner, type, dedupe_key, payload, status, attempt, next_attempt_at, created_at
                 FROM action_queue
                 ORDER BY id ASC",
            )?;
            let mapped = stmt.query_map([], |row| {
                Ok(LegacyActionRow {
                    owner: row.get(0)?,
                    action_type: row.get(1)?,
                    dedupe_key: row.get(2)?,
                    payload: row.get(3)?,
                    status: row.get(4)?,
                    attempt: row.get(5)?,
                    next_attempt_at: row.get(6)?,
                    created_at: row.get(7)?,
                })
            })?;
            let mut rows = Vec::new();
            for item in mapped {
                rows.push(item?);
            }
            Ok(Some(rows))
        })?;

        let Some(rows) = legacy_rows else {
            return Ok(());
        };

        if !rows.is_empty() {
            self.db.with_tx(|tx| {
                let mut seen_counts: HashMap<LegacyActionRow, i64> = HashMap::new();
                for row in &rows {
                    let seen_before = *seen_counts.get(row).unwrap_or(&0);
                    seen_counts.insert(row.clone(), seen_before + 1);

                    let existing_count: i64 = match row.next_attempt_at {
                        None => tx.query_row(
                            "SELECT COUNT(*) FROM action_queue
                             WHERE owner = ?1 AND type = ?2 AND dedupe_key = ?3
                               AND payload = ?4 AND status = ?5 AND attempt = ?6
                               AND next_attempt_at IS NULL AND created_at = ?7",
                            params![
                                row.owner,
                                row.action_type,
                                row.dedupe_key,
                                row.payload,
                                row.status,
                                row.attempt,
                                row.created_at,
                            ],
                            |r| r.get(0),
                        )?,
                        Some(next_at) => tx.query_row(
                            "SELECT COUNT(*) FROM action_queue
                             WHERE owner = ?1 AND type = ?2 AND dedupe_key = ?3
                               AND payload = ?4 AND status = ?5 AND attempt = ?6
                               AND next_attempt_at = ?7 AND created_at = ?8",
                            params![
                                row.owner,
                                row.action_type,
                                row.dedupe_key,
                                row.payload,
                                row.status,
                                row.attempt,
                                next_at,
                                row.created_at,
                            ],
                            |r| r.get(0),
                        )?,
                    };

                    if existing_count <= seen_before {
                        tx.execute(
                            "INSERT INTO action_queue
                             (owner, type, dedupe_key, payload, status, attempt, next_attempt_at, created_at)
                             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
                            params![
                                row.owner,
                                row.action_type,
                                row.dedupe_key,
                                row.payload,
                                row.status,
                                row.attempt,
                                row.next_attempt_at,
                                row.created_at,
                            ],
                        )?;
                    }
                }
                Ok(())
            })?;
        }

        legacy.database().with_conn(|conn| {
            conn.execute("DROP TABLE IF EXISTS action_queue", [])?;
            Ok(())
        })?;
        Ok(())
    }

    /// Inserts one row, replacing any `pending` or `failed` row sharing `owner + dedupe_key`.
    pub fn enqueue(&self, draft: &ActionDraft) -> StorageResult<i64> {
        self.ensure_ready()?;
        self.db.with_tx(|tx| {
            tx.execute(
                "DELETE FROM action_queue
                 WHERE owner = ?1 AND dedupe_key = ?2 AND status IN (?3, ?4)",
                params![
                    draft.owner,
                    draft.dedupe_key,
                    ActionStatus::Pending.as_str(),
                    ActionStatus::Failed.as_str(),
                ],
            )?;
            tx.execute(
                "INSERT INTO action_queue
                 (owner, type, dedupe_key, payload, status, attempt, next_attempt_at, created_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
                params![
                    draft.owner,
                    draft.action_type,
                    draft.dedupe_key,
                    draft.payload,
                    draft.status.as_str(),
                    draft.attempt,
                    draft.next_attempt_at_ms,
                    draft.created_at_ms,
                ],
            )?;
            Ok(tx.last_insert_rowid())
        })
    }

    pub fn next_ready(&self, owner: &str, now_ms: i64) -> StorageResult<Option<StoredAction>> {
        self.ensure_ready()?;
        self.db.with_conn(|conn| {
            let mut stmt = conn.prepare(
                "SELECT id, owner, type, dedupe_key, payload, status, attempt, next_attempt_at, created_at
                 FROM action_queue
                 WHERE owner = ?1 AND status = ?2 AND (next_attempt_at IS NULL OR next_attempt_at <= ?3)
                 ORDER BY id ASC
                 LIMIT 1",
            )?;
            let mut rows = stmt.query(params![owner, ActionStatus::Pending.as_str(), now_ms])?;
            match rows.next()? {
                Some(row) => Ok(Some(action_from_row(row)?)),
                None => Ok(None),
            }
        })
    }

    pub fn mark_running(&self, id: i64) -> StorageResult<bool> {
        self.ensure_ready()?;
        self.db.with_conn(|conn| {
            let updated = conn.execute(
                "UPDATE action_queue SET status = ?1 WHERE id = ?2 AND status = ?3",
                params![
                    ActionStatus::Running.as_str(),
                    id,
                    ActionStatus::Pending.as_str(),
                ],
            )?;
            Ok(updated > 0)
        })
    }

    pub fn mark_pending(
        &self,
        id: i64,
        attempt: Option<i64>,
        next_attempt_at_ms: Option<i64>,
    ) -> StorageResult<()> {
        self.ensure_ready()?;
        self.db.with_conn(|conn| {
            if let Some(attempt_val) = attempt {
                conn.execute(
                    "UPDATE action_queue SET status = ?1, attempt = ?2, next_attempt_at = ?3 WHERE id = ?4",
                    params![
                        ActionStatus::Pending.as_str(),
                        attempt_val,
                        next_attempt_at_ms,
                        id,
                    ],
                )?;
            } else {
                conn.execute(
                    "UPDATE action_queue SET status = ?1, next_attempt_at = ?2 WHERE id = ?3",
                    params![ActionStatus::Pending.as_str(), next_attempt_at_ms, id],
                )?;
            }
            Ok(())
        })
    }

    pub fn mark_failed(&self, id: i64) -> StorageResult<()> {
        self.ensure_ready()?;
        self.db.with_conn(|conn| {
            conn.execute(
                "UPDATE action_queue SET status = ?1, next_attempt_at = NULL WHERE id = ?2",
                params![ActionStatus::Failed.as_str(), id],
            )?;
            Ok(())
        })
    }

    pub fn delete(&self, id: i64) -> StorageResult<()> {
        self.ensure_ready()?;
        self.db.with_conn(|conn| {
            conn.execute("DELETE FROM action_queue WHERE id = ?1", params![id])?;
            Ok(())
        })
    }

    pub fn delete_pending(&self, owner: &str, dedupe_key: &str) -> StorageResult<bool> {
        self.ensure_ready()?;
        self.db.with_conn(|conn| {
            let deleted = conn.execute(
                "DELETE FROM action_queue WHERE owner = ?1 AND dedupe_key = ?2 AND status = ?3",
                params![owner, dedupe_key, ActionStatus::Pending.as_str()],
            )?;
            Ok(deleted > 0)
        })
    }

    pub fn recover_interrupted(&self) -> StorageResult<RecoverResult> {
        self.ensure_ready()?;
        self.db.with_tx(|tx| {
            // Literal `'running'` allows SQLite to satisfy the `aq_running`
            // partial index predicate (`WHERE status = 'running'`).
            let dropped = tx.execute(
                "DELETE FROM action_queue
                 WHERE status = 'running' AND EXISTS (
                   SELECT 1 FROM action_queue AS newer
                   WHERE newer.owner = action_queue.owner
                     AND newer.dedupe_key = action_queue.dedupe_key
                     AND newer.status = ?1
                     AND newer.id > action_queue.id
                 )",
                params![ActionStatus::Pending.as_str()],
            )?;
            let reset = tx.execute(
                "UPDATE action_queue SET status = ?1 WHERE status = 'running'",
                params![ActionStatus::Pending.as_str()],
            )?;
            Ok(RecoverResult { reset, dropped })
        })
    }

    pub fn next_pending_at(&self, owner: &str) -> StorageResult<Option<i64>> {
        self.ensure_ready()?;
        self.db.with_conn(|conn| {
            let due: Option<i64> = conn.query_row(
                "SELECT MIN(COALESCE(next_attempt_at, 0)) AS due
                 FROM action_queue
                 WHERE owner = ?1 AND status = ?2",
                params![owner, ActionStatus::Pending.as_str()],
                |row| row.get(0),
            )?;
            Ok(due)
        })
    }

    pub fn list_for(&self, owner: &str) -> StorageResult<Vec<StoredAction>> {
        self.ensure_ready()?;
        self.db.with_conn(|conn| {
            let mut stmt = conn.prepare(
                "SELECT id, owner, type, dedupe_key, payload, status, attempt, next_attempt_at, created_at
                 FROM action_queue
                 WHERE owner = ?1
                 ORDER BY id ASC",
            )?;
            let mut rows = stmt.query(params![owner])?;
            let mut result = Vec::new();
            while let Some(row) = rows.next()? {
                result.push(action_from_row(row)?);
            }
            Ok(result)
        })
    }

    pub fn count_pending(&self, owner: &str) -> StorageResult<usize> {
        self.ensure_ready()?;
        self.db.with_conn(|conn| {
            let count: i64 = conn.query_row(
                "SELECT COUNT(*) FROM action_queue WHERE owner = ?1 AND status = ?2",
                params![owner, ActionStatus::Pending.as_str()],
                |row| row.get(0),
            )?;
            Ok(usize::try_from(count).unwrap_or(0))
        })
    }

    pub fn clear_non_running(&self, owner: &str) -> StorageResult<usize> {
        self.ensure_ready()?;
        self.db.with_conn(|conn| {
            let deleted = conn.execute(
                "DELETE FROM action_queue WHERE owner = ?1 AND status != ?2",
                params![owner, ActionStatus::Running.as_str()],
            )?;
            Ok(deleted)
        })
    }

    pub fn clear_account(&self, owner: &str) -> StorageResult<()> {
        self.ensure_ready()?;
        self.db.with_conn(|conn| {
            conn.execute("DELETE FROM action_queue WHERE owner = ?1", params![owner])?;
            Ok(())
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
struct LegacyActionRow {
    owner: String,
    action_type: String,
    dedupe_key: String,
    payload: String,
    status: String,
    attempt: i64,
    next_attempt_at: Option<i64>,
    created_at: i64,
}

fn action_from_row(row: &rusqlite::Row<'_>) -> StorageResult<StoredAction> {
    let status_raw: String = row.get(5)?;
    Ok(StoredAction {
        id: row.get(0)?,
        owner: row.get(1)?,
        action_type: row.get(2)?,
        dedupe_key: row.get(3)?,
        payload: row.get(4)?,
        status: ActionStatus::from_db(&status_raw)?,
        attempt: row.get(6)?,
        next_attempt_at_ms: row.get(7)?,
        created_at_ms: row.get(8)?,
    })
}
