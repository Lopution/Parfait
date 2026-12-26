//! `local_novels.db` (schema v3: v2 `encoding` + v3 `pixiv_*` offline-link columns).

use std::path::PathBuf;

use rusqlite::{params, Connection, OptionalExtension, Transaction, TransactionBehavior};

use crate::connection::{DatabaseTarget, DowngradePolicy, SchemaSpec, StorageDatabase};
use crate::error::StorageResult;

pub const DATABASE_NAME: &str = "local_novels.db";
pub const TABLE: &str = "local_novels";
pub const SCHEMA_VERSION: i32 = 3;

pub const LOCAL_NOVEL_SCHEMA: SchemaSpec = SchemaSpec {
    db_name: DATABASE_NAME,
    closed_message: "local novel database is closed",
    schema_version: SCHEMA_VERSION,
    foreign_keys: false,
    downgrade_policy: DowngradePolicy::Refuse,
    on_create: create_schema,
    on_upgrade: upgrade_schema,
    ensure_indexes: Some(ensure_indexes),
};

const CREATE_SECONDARY_INDEXES_SQL: &str = "
CREATE INDEX IF NOT EXISTS local_novels_imported_order
ON local_novels (imported_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS local_novels_pixiv_novel
ON local_novels (pixiv_novel_id);
CREATE INDEX IF NOT EXISTS local_novels_pixiv_series
ON local_novels (pixiv_series_id, pixiv_novel_id);";

fn create_schema(tx: &Transaction<'_>) -> StorageResult<()> {
    tx.execute_batch(
        "CREATE TABLE local_novels (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL,
            author TEXT,
            path TEXT NOT NULL UNIQUE,
            char_count INTEGER NOT NULL DEFAULT 0,
            imported_at INTEGER NOT NULL,
            read_offset INTEGER,
            encoding TEXT,
            pixiv_novel_id INTEGER,
            pixiv_series_id INTEGER,
            pixiv_series_title TEXT
        );",
    )?;
    tx.execute_batch(CREATE_SECONDARY_INDEXES_SQL)?;
    Ok(())
}

fn upgrade_schema(tx: &Transaction<'_>, old_version: i32, _new_version: i32) -> StorageResult<()> {
    if old_version < 1 {
        create_schema(tx)?;
        return Ok(());
    }
    if old_version < 2 {
        tx.execute("ALTER TABLE local_novels ADD COLUMN encoding TEXT", [])?;
    }
    if old_version < 3 {
        tx.execute(
            "ALTER TABLE local_novels ADD COLUMN pixiv_novel_id INTEGER",
            [],
        )?;
        tx.execute(
            "ALTER TABLE local_novels ADD COLUMN pixiv_series_id INTEGER",
            [],
        )?;
        tx.execute(
            "ALTER TABLE local_novels ADD COLUMN pixiv_series_title TEXT",
            [],
        )?;
    }
    tx.execute_batch(CREATE_SECONDARY_INDEXES_SQL)?;
    Ok(())
}

fn ensure_indexes(conn: &mut Connection) -> StorageResult<()> {
    let count: i64 = conn.query_row(
        "SELECT COUNT(*) FROM sqlite_master
         WHERE type = 'index' AND name IN (
           'local_novels_imported_order',
           'local_novels_pixiv_novel',
           'local_novels_pixiv_series'
         )",
        [],
        |r| r.get(0),
    )?;
    if count >= 3 {
        return Ok(());
    }
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
    tx.execute_batch(CREATE_SECONDARY_INDEXES_SQL)?;
    tx.commit()?;
    Ok(())
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LocalNovelRow {
    pub id: i64,
    pub title: String,
    pub author: Option<String>,
    pub path: String,
    pub char_count: i64,
    /// Epoch milliseconds when imported/updated.
    pub imported_at_ms: i64,
    pub read_offset: Option<i64>,
    pub encoding: Option<String>,
    pub pixiv_novel_id: Option<i64>,
    pub pixiv_series_id: Option<i64>,
    pub pixiv_series_title: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NewLocalNovel {
    pub title: String,
    pub author: Option<String>,
    pub path: String,
    pub char_count: i64,
    pub imported_at_ms: i64,
    pub read_offset: Option<i64>,
    pub encoding: Option<String>,
    pub pixiv_novel_id: Option<i64>,
    pub pixiv_series_id: Option<i64>,
    pub pixiv_series_title: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UpdatePixivNovel {
    pub id: i64,
    pub title: String,
    pub author: Option<String>,
    pub char_count: i64,
    pub imported_at_ms: i64,
    pub read_offset: Option<i64>,
    pub encoding: Option<String>,
    pub pixiv_novel_id: Option<i64>,
    pub pixiv_series_id: Option<i64>,
    pub pixiv_series_title: Option<String>,
}

/// Persistent store over `local_novels.db`.
pub struct LocalNovelStore {
    db: StorageDatabase,
}

impl LocalNovelStore {
    pub fn open_in_memory() -> Self {
        Self {
            db: StorageDatabase::in_memory(LOCAL_NOVEL_SCHEMA),
        }
    }

    pub fn open_file(path: impl Into<PathBuf>) -> Self {
        Self {
            db: StorageDatabase::file(path, LOCAL_NOVEL_SCHEMA),
        }
    }

    pub fn open(target: DatabaseTarget) -> Self {
        Self {
            db: StorageDatabase::new(target, LOCAL_NOVEL_SCHEMA),
        }
    }

    pub fn database(&self) -> &StorageDatabase {
        &self.db
    }

    pub fn close(&self) {
        self.db.close();
    }

    pub fn list(&self) -> StorageResult<Vec<LocalNovelRow>> {
        self.db.with_conn(|conn| {
            let mut stmt = conn.prepare(
                "SELECT id, title, author, path, char_count, imported_at, read_offset,
                        encoding, pixiv_novel_id, pixiv_series_id, pixiv_series_title
                 FROM local_novels
                 ORDER BY imported_at DESC, id DESC",
            )?;
            let mapped = stmt.query_map([], novel_from_row)?;
            let mut result = Vec::new();
            for row in mapped {
                result.push(row?);
            }
            Ok(result)
        })
    }

    pub fn get(&self, id: i64) -> StorageResult<Option<LocalNovelRow>> {
        self.db.with_conn(|conn| {
            let mut stmt = conn.prepare(
                "SELECT id, title, author, path, char_count, imported_at, read_offset,
                        encoding, pixiv_novel_id, pixiv_series_id, pixiv_series_title
                 FROM local_novels
                 WHERE id = ?1
                 LIMIT 1",
            )?;
            let row = stmt.query_row(params![id], novel_from_row).optional()?;
            Ok(row)
        })
    }

    pub fn find_by_pixiv_novel_id(
        &self,
        pixiv_novel_id: i64,
    ) -> StorageResult<Option<LocalNovelRow>> {
        self.db.with_conn(|conn| {
            let mut stmt = conn.prepare(
                "SELECT id, title, author, path, char_count, imported_at, read_offset,
                        encoding, pixiv_novel_id, pixiv_series_id, pixiv_series_title
                 FROM local_novels
                 WHERE pixiv_novel_id = ?1
                 LIMIT 1",
            )?;
            let row = stmt
                .query_row(params![pixiv_novel_id], novel_from_row)
                .optional()?;
            Ok(row)
        })
    }

    pub fn find_by_pixiv_series_only(
        &self,
        pixiv_series_id: i64,
    ) -> StorageResult<Option<LocalNovelRow>> {
        self.db.with_conn(|conn| {
            let mut stmt = conn.prepare(
                "SELECT id, title, author, path, char_count, imported_at, read_offset,
                        encoding, pixiv_novel_id, pixiv_series_id, pixiv_series_title
                 FROM local_novels
                 WHERE pixiv_novel_id IS NULL AND pixiv_series_id = ?1
                 LIMIT 1",
            )?;
            let row = stmt
                .query_row(params![pixiv_series_id], novel_from_row)
                .optional()?;
            Ok(row)
        })
    }

    pub fn insert(&self, row: &NewLocalNovel) -> StorageResult<i64> {
        self.db.with_conn(|conn| {
            conn.execute(
                "INSERT INTO local_novels
                 (title, author, path, char_count, imported_at, read_offset, encoding,
                  pixiv_novel_id, pixiv_series_id, pixiv_series_title)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
                params![
                    row.title,
                    row.author,
                    row.path,
                    row.char_count,
                    row.imported_at_ms,
                    row.read_offset,
                    row.encoding,
                    row.pixiv_novel_id,
                    row.pixiv_series_id,
                    row.pixiv_series_title,
                ],
            )?;
            Ok(conn.last_insert_rowid())
        })
    }

    pub fn update_pixiv_novel(&self, update: &UpdatePixivNovel) -> StorageResult<()> {
        self.db.with_conn(|conn| {
            conn.execute(
                "UPDATE local_novels
                 SET title = ?1, author = ?2, char_count = ?3, imported_at = ?4,
                     read_offset = ?5, encoding = ?6, pixiv_novel_id = ?7,
                     pixiv_series_id = ?8, pixiv_series_title = ?9
                 WHERE id = ?10",
                params![
                    update.title,
                    update.author,
                    update.char_count,
                    update.imported_at_ms,
                    update.read_offset,
                    update.encoding,
                    update.pixiv_novel_id,
                    update.pixiv_series_id,
                    update.pixiv_series_title,
                    update.id,
                ],
            )?;
            Ok(())
        })
    }

    pub fn delete(&self, id: i64) -> StorageResult<usize> {
        self.db.with_conn(|conn| {
            let deleted = conn.execute("DELETE FROM local_novels WHERE id = ?1", params![id])?;
            Ok(deleted)
        })
    }

    pub fn update_read_offset(&self, id: i64, offset: i64) -> StorageResult<()> {
        self.db.with_conn(|conn| {
            conn.execute(
                "UPDATE local_novels SET read_offset = ?1 WHERE id = ?2",
                params![offset, id],
            )?;
            Ok(())
        })
    }
}

fn novel_from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<LocalNovelRow> {
    Ok(LocalNovelRow {
        id: row.get(0)?,
        title: row.get(1)?,
        author: row.get(2)?,
        path: row.get(3)?,
        char_count: row.get::<_, Option<i64>>(4)?.unwrap_or(0),
        imported_at_ms: row.get(5)?,
        read_offset: row.get(6)?,
        encoding: row.get(7)?,
        pixiv_novel_id: row.get(8)?,
        pixiv_series_id: row.get(9)?,
        pixiv_series_title: row.get(10)?,
    })
}
