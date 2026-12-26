//! `history.db` (schema v4, `PRAGMA foreign_keys = ON`, compact history + Pixiv outbox).

use std::collections::{HashMap, HashSet};
use std::path::PathBuf;

use rusqlite::types::Value;
use rusqlite::{
    params, params_from_iter, Connection, OptionalExtension, Transaction, TransactionBehavior,
};

use crate::connection::{DatabaseTarget, DowngradePolicy, SchemaSpec, StorageDatabase};
use crate::error::{validate_account_id, validate_positive_id, StorageError, StorageResult};

pub const DATABASE_NAME: &str = "history.db";
pub const SCHEMA_VERSION: i32 = 4;
pub const MAX_HISTORY_SEARCH_TOKENS: usize = 12;

pub const HISTORY_SCHEMA: SchemaSpec = SchemaSpec {
    db_name: DATABASE_NAME,
    closed_message: "history database is closed",
    schema_version: SCHEMA_VERSION,
    foreign_keys: true,
    downgrade_policy: DowngradePolicy::Refuse,
    on_create: create_schema,
    on_upgrade: upgrade_schema,
    ensure_indexes: Some(ensure_indexes),
};

fn create_schema(tx: &Transaction<'_>) -> StorageResult<()> {
    tx.execute_batch(
        "CREATE TABLE history_records (
            id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
            account_id TEXT NOT NULL,
            content_type TEXT NOT NULL CHECK (content_type IN ('illust', 'novel')),
            content_id INTEGER NOT NULL,
            last_viewed_at INTEGER NOT NULL,
            title TEXT NOT NULL,
            author_name TEXT NOT NULL,
            author_id INTEGER,
            cover_url TEXT,
            content_version TEXT,
            anchor_paragraph_id TEXT,
            anchor_offset INTEGER,
            visible_duration_ms INTEGER NOT NULL DEFAULT 0,
            snapshot_version INTEGER NOT NULL DEFAULT 1,
            tags_text TEXT
        );
        CREATE UNIQUE INDEX history_records_identity
        ON history_records (account_id, content_type, content_id);
        CREATE INDEX history_records_order
        ON history_records (account_id, last_viewed_at DESC, id DESC);
        CREATE INDEX IF NOT EXISTS history_records_type_order
        ON history_records (account_id, content_type, last_viewed_at DESC, id DESC);
        CREATE INDEX IF NOT EXISTS history_records_author
        ON history_records (account_id, author_id, last_viewed_at DESC, id DESC);
        CREATE INDEX IF NOT EXISTS history_records_account_content
        ON history_records (account_id, content_id);
        CREATE TABLE pixiv_history_outbox (
            account_id TEXT NOT NULL,
            content_type TEXT NOT NULL CHECK (content_type = 'illust'),
            content_id INTEGER NOT NULL,
            duration_ms INTEGER NOT NULL DEFAULT 0,
            last_viewed_at INTEGER NOT NULL,
            attempts INTEGER NOT NULL DEFAULT 0,
            next_attempt_at INTEGER,
            PRIMARY KEY (account_id, content_type, content_id)
        );
        CREATE INDEX pixiv_history_outbox_ready
        ON pixiv_history_outbox (account_id, last_viewed_at ASC, next_attempt_at);",
    )?;
    Ok(())
}

fn upgrade_schema(tx: &Transaction<'_>, old_version: i32, _new_version: i32) -> StorageResult<()> {
    if old_version < 1 {
        create_schema(tx)?;
        return Ok(());
    }
    if old_version < 2 {
        tx.execute(
            "ALTER TABLE history_records ADD COLUMN snapshot_version INTEGER NOT NULL DEFAULT 1",
            [],
        )?;
    }
    if old_version < 3 {
        tx.execute("ALTER TABLE history_records ADD COLUMN tags_text TEXT", [])?;
    }
    if old_version < 4 {
        tx.execute_batch(
            "CREATE INDEX IF NOT EXISTS history_records_type_order
             ON history_records (account_id, content_type, last_viewed_at DESC, id DESC);
             CREATE INDEX IF NOT EXISTS history_records_author
             ON history_records (account_id, author_id, last_viewed_at DESC, id DESC);
             CREATE INDEX IF NOT EXISTS history_records_account_content
             ON history_records (account_id, content_id);",
        )?;
    }
    Ok(())
}

fn has_account_content_index(conn: &Connection) -> StorageResult<bool> {
    let has: Option<i64> = conn
        .query_row(
            "SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = 'history_records_account_content'",
            [],
            |r| r.get(0),
        )
        .optional()?;
    Ok(has.is_some())
}

fn has_outbox_table(conn: &Connection) -> StorageResult<bool> {
    let has: Option<i64> = conn
        .query_row(
            "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'pixiv_history_outbox'",
            [],
            |r| r.get(0),
        )
        .optional()?;
    Ok(has.is_some())
}

fn has_outbox_ready_order_index(conn: &Connection) -> StorageResult<bool> {
    if !has_outbox_table(conn)? {
        return Ok(true);
    }
    let mut stmt = conn.prepare("PRAGMA index_info('pixiv_history_outbox_ready')")?;
    let cols: Vec<String> = stmt
        .query_map([], |r| r.get::<_, String>(2))?
        .collect::<Result<_, _>>()?;
    Ok(cols.as_slice() == ["account_id", "last_viewed_at", "next_attempt_at"])
}

fn ensure_indexes(conn: &mut Connection) -> StorageResult<()> {
    let has_content = has_account_content_index(conn)?;
    let has_outbox = has_outbox_ready_order_index(conn)?;
    if has_content && has_outbox {
        return Ok(());
    }
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
    if !has_account_content_index(&tx)? {
        tx.execute_batch(
            "CREATE INDEX IF NOT EXISTS history_records_account_content
             ON history_records (account_id, content_id);",
        )?;
    }
    if !has_outbox_ready_order_index(&tx)? {
        tx.execute_batch(
            "DROP INDEX IF EXISTS pixiv_history_outbox_ready;
             CREATE INDEX pixiv_history_outbox_ready
             ON pixiv_history_outbox (account_id, last_viewed_at ASC, next_attempt_at);",
        )?;
    }
    tx.commit()?;
    Ok(())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum HistoryContentType {
    Illust,
    Novel,
}

impl HistoryContentType {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Illust => "illust",
            Self::Novel => "novel",
        }
    }

    pub fn from_storage(raw: &str) -> StorageResult<Self> {
        match raw {
            "illust" => Ok(Self::Illust),
            "novel" => Ok(Self::Novel),
            other => Err(StorageError::CorruptData(format!(
                "unknown history content type: {other}"
            ))),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HistorySnapshot {
    pub title: String,
    pub author_name: String,
    pub author_id: Option<i64>,
    pub cover_url: Option<String>,
    pub content_version: Option<String>,
    pub anchor_paragraph_id: Option<String>,
    pub anchor_offset: Option<i64>,
    pub tags_text: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HistoryRecord {
    pub row_id: Option<i64>,
    pub account_id: String,
    pub content_type: HistoryContentType,
    pub content_id: i64,
    /// UTC epoch microseconds.
    pub last_viewed_at_micros: i64,
    pub snapshot: HistorySnapshot,
    pub visible_duration_ms: i64,
    pub snapshot_version: i64,
}

impl HistoryRecord {
    pub fn check_storable(&self) -> StorageResult<()> {
        validate_positive_id(self.content_id, "content_id")?;
        if self.snapshot_version < 1 {
            return Err(StorageError::InvalidArgument(format!(
                "snapshot_version must be >= 1, got {}",
                self.snapshot_version
            )));
        }
        Ok(())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PixivHistoryOutboxEntry {
    pub account_id: String,
    pub content_type: HistoryContentType,
    pub content_id: i64,
    pub duration_ms: i64,
    /// UTC epoch microseconds.
    pub last_viewed_at_micros: i64,
    pub attempts: i64,
    /// UTC epoch microseconds.
    pub next_attempt_at_micros: Option<i64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct HistoryCursor {
    pub viewed_at_micros: i64,
    pub row_id: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HistoryPageResult {
    pub records: Vec<HistoryRecord>,
    pub has_more: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct OutboxHint {
    pub count: i64,
    pub ready_count: i64,
    pub next_at_micros: Option<i64>,
}

/// Splits `raw` on half- and full-width whitespace (`\s` + `\u3000`),
/// deduplicating tokens case-insensitively in order and capping at 12 tokens.
pub fn tokenize_history_query(raw: &str) -> Vec<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Vec::new();
    }
    let mut tokens = Vec::new();
    let mut seen = HashSet::new();
    for piece in trimmed.split(|c: char| c.is_whitespace() || c == '\u{3000}') {
        if piece.is_empty() {
            continue;
        }
        if !seen.insert(piece.to_lowercase()) {
            continue;
        }
        tokens.push(piece.to_owned());
        if tokens.len() >= MAX_HISTORY_SEARCH_TOKENS {
            break;
        }
    }
    tokens
}

pub fn normalize_history_query(raw: &str) -> String {
    tokenize_history_query(raw).join(" ")
}

pub fn escape_like(token: &str) -> String {
    let mut out = String::with_capacity(token.len());
    for ch in token.chars() {
        match ch {
            '\\' => out.push_str(r"\\"),
            '%' => out.push_str(r"\%"),
            '_' => out.push_str(r"\_"),
            _ => out.push(ch),
        }
    }
    out
}

const HISTORY_SELECT_COLS: &str = "id AS row_id, account_id, content_type, content_id, \
    last_viewed_at, title, author_name, author_id, cover_url, content_version, \
    anchor_paragraph_id, anchor_offset, visible_duration_ms, snapshot_version, tags_text";

/// Persistent store over `history.db`.
pub struct HistoryStore {
    db: StorageDatabase,
}

impl HistoryStore {
    pub fn open_in_memory() -> Self {
        Self {
            db: StorageDatabase::in_memory(HISTORY_SCHEMA),
        }
    }

    pub fn open_file(path: impl Into<PathBuf>) -> Self {
        Self {
            db: StorageDatabase::file(path, HISTORY_SCHEMA),
        }
    }

    pub fn open(target: DatabaseTarget) -> Self {
        Self {
            db: StorageDatabase::new(target, HISTORY_SCHEMA),
        }
    }

    pub fn database(&self) -> &StorageDatabase {
        &self.db
    }

    pub fn close(&self) {
        self.db.close();
    }

    pub fn upsert(&self, record: &HistoryRecord) -> StorageResult<()> {
        validate_account_id(&record.account_id)?;
        record.check_storable()?;
        self.db.with_conn(|conn| {
            insert_or_replace_record(conn, record)?;
            Ok(())
        })
    }

    /// Keyset-paginated query in `last_viewed_at DESC, id DESC` order (`HIST-08`).
    pub fn page(
        &self,
        account_id: &str,
        content_type: Option<HistoryContentType>,
        query: Option<&str>,
        after: Option<HistoryCursor>,
        limit: usize,
    ) -> StorageResult<HistoryPageResult> {
        validate_account_id(account_id)?;
        if !(1..=100).contains(&limit) {
            return Err(StorageError::InvalidArgument(format!(
                "limit must be between 1 and 100, got {limit}"
            )));
        }
        let tokens = query.map(tokenize_history_query).unwrap_or_default();

        let mut sql =
            format!("SELECT {HISTORY_SELECT_COLS} FROM history_records WHERE account_id = ?");
        let mut args: Vec<Value> = vec![Value::Text(account_id.to_owned())];

        if let Some(ct) = content_type {
            sql.push_str(" AND content_type = ?");
            args.push(Value::Text(ct.as_str().to_owned()));
        }

        for token in &tokens {
            let pattern = format!("%{}%", escape_like(token));
            let numeric_id = if token.bytes().all(|b| b.is_ascii_digit()) {
                token.parse::<i64>().ok().filter(|&id| id > 0)
            } else {
                None
            };
            if let Some(id) = numeric_id {
                sql.push_str(
                    " AND (id IN (\
                     SELECT id FROM history_records WHERE account_id = ? AND content_id = ? \
                     UNION \
                     SELECT id FROM history_records WHERE account_id = ? AND author_id = ?\
                     ) OR title LIKE ? ESCAPE '\\' OR author_name LIKE ? ESCAPE '\\' \
                     OR tags_text LIKE ? ESCAPE '\\')",
                );
                args.push(Value::Text(account_id.to_owned()));
                args.push(Value::Integer(id));
                args.push(Value::Text(account_id.to_owned()));
                args.push(Value::Integer(id));
                args.push(Value::Text(pattern.clone()));
                args.push(Value::Text(pattern.clone()));
                args.push(Value::Text(pattern));
            } else {
                sql.push_str(
                    " AND (title LIKE ? ESCAPE '\\' OR author_name LIKE ? ESCAPE '\\' \
                     OR tags_text LIKE ? ESCAPE '\\')",
                );
                args.push(Value::Text(pattern.clone()));
                args.push(Value::Text(pattern.clone()));
                args.push(Value::Text(pattern));
            }
        }

        if let Some(cursor) = after {
            sql.push_str(" AND (last_viewed_at < ? OR (last_viewed_at = ? AND id < ?))");
            args.push(Value::Integer(cursor.viewed_at_micros));
            args.push(Value::Integer(cursor.viewed_at_micros));
            args.push(Value::Integer(cursor.row_id));
        }

        sql.push_str(" ORDER BY last_viewed_at DESC, id DESC LIMIT ?");
        args.push(Value::Integer((limit + 1) as i64));

        self.db.with_conn(|conn| {
            let mut stmt = conn.prepare(&sql)?;
            let mut rows = stmt.query(params_from_iter(args.iter()))?;
            let mut records = Vec::with_capacity(limit + 1);
            while let Some(row) = rows.next()? {
                records.push(record_from_row(row)?);
            }
            let has_more = records.len() > limit;
            if has_more {
                records.truncate(limit);
            }
            Ok(HistoryPageResult { records, has_more })
        })
    }

    pub fn all(&self, account_id: &str) -> StorageResult<Vec<HistoryRecord>> {
        validate_account_id(account_id)?;
        self.db.with_conn(|conn| {
            let mut stmt = conn.prepare(
                "SELECT id AS row_id, account_id, content_type, content_id, \
                 last_viewed_at, title, author_name, author_id, cover_url, content_version, \
                 anchor_paragraph_id, anchor_offset, visible_duration_ms, snapshot_version, tags_text \
                 FROM history_records
                 WHERE account_id = ?1
                 ORDER BY last_viewed_at DESC, id DESC",
            )?;
            let mut rows = stmt.query(params![account_id])?;
            let mut out = Vec::new();
            while let Some(row) = rows.next()? {
                out.push(record_from_row(row)?);
            }
            Ok(out)
        })
    }

    pub fn find(
        &self,
        account_id: &str,
        content_type: HistoryContentType,
        content_id: i64,
    ) -> StorageResult<Option<HistoryRecord>> {
        validate_account_id(account_id)?;
        validate_positive_id(content_id, "content_id")?;
        self.db.with_conn(|conn| {
            let mut stmt = conn.prepare(
                "SELECT id AS row_id, account_id, content_type, content_id, \
                 last_viewed_at, title, author_name, author_id, cover_url, content_version, \
                 anchor_paragraph_id, anchor_offset, visible_duration_ms, snapshot_version, tags_text \
                 FROM history_records
                 WHERE account_id = ?1 AND content_type = ?2 AND content_id = ?3
                 LIMIT 1",
            )?;
            let mut rows = stmt.query(params![account_id, content_type.as_str(), content_id])?;
            match rows.next()? {
                Some(row) => Ok(Some(record_from_row(row)?)),
                None => Ok(None),
            }
        })
    }

    pub fn count(
        &self,
        account_id: &str,
        content_type: Option<HistoryContentType>,
    ) -> StorageResult<usize> {
        validate_account_id(account_id)?;
        self.db.with_conn(|conn| {
            let cnt: i64 = match content_type {
                None => conn.query_row(
                    "SELECT COUNT(*) FROM history_records WHERE account_id = ?1",
                    params![account_id],
                    |r| r.get(0),
                )?,
                Some(ct) => conn.query_row(
                    "SELECT COUNT(*) FROM history_records WHERE account_id = ?1 AND content_type = ?2",
                    params![account_id, ct.as_str()],
                    |r| r.get(0),
                )?,
            };
            Ok(usize::try_from(cnt).unwrap_or(0))
        })
    }

    pub fn delete(
        &self,
        account_id: &str,
        content_type: HistoryContentType,
        content_id: i64,
    ) -> StorageResult<usize> {
        validate_account_id(account_id)?;
        validate_positive_id(content_id, "content_id")?;
        self.db.with_conn(|conn| {
            let deleted = conn.execute(
                "DELETE FROM history_records
                 WHERE account_id = ?1 AND content_type = ?2 AND content_id = ?3",
                params![account_id, content_type.as_str(), content_id],
            )?;
            Ok(deleted)
        })
    }

    pub fn delete_all(
        &self,
        account_id: &str,
        keys: &[(HistoryContentType, i64)],
    ) -> StorageResult<usize> {
        validate_account_id(account_id)?;
        let mut unique = HashSet::new();
        for &(ct, id) in keys {
            validate_positive_id(id, "content_id")?;
            unique.insert((ct, id));
        }
        if unique.is_empty() {
            return Ok(0);
        }
        self.db.with_tx(|tx| {
            let mut stmt = tx.prepare(
                "DELETE FROM history_records
                 WHERE account_id = ?1 AND content_type = ?2 AND content_id = ?3",
            )?;
            let mut total = 0;
            for (ct, id) in unique {
                total += stmt.execute(params![account_id, ct.as_str(), id])?;
            }
            Ok(total)
        })
    }

    /// Merges `records` into `account_id` in one transaction, keeping whichever
    /// row has the newer `last_viewed_at` (`HIST-01`).
    pub fn merge_all(&self, account_id: &str, records: &[HistoryRecord]) -> StorageResult<usize> {
        validate_account_id(account_id)?;
        let mut deduped: HashMap<(HistoryContentType, i64), &HistoryRecord> = HashMap::new();
        for record in records {
            if record.account_id != account_id {
                return Err(StorageError::InvalidArgument(format!(
                    "record.account_id mismatch: expected {account_id}, got {}",
                    record.account_id
                )));
            }
            record.check_storable()?;
            let key = (record.content_type, record.content_id);
            match deduped.get(&key) {
                Some(prev) if prev.last_viewed_at_micros > record.last_viewed_at_micros => {}
                _ => {
                    deduped.insert(key, record);
                }
            }
        }
        if deduped.is_empty() {
            return Ok(0);
        }

        self.db.with_tx(|tx| {
            let mut existing_viewed_at: HashMap<(HistoryContentType, i64), i64> = HashMap::new();
            for content_type in [HistoryContentType::Illust, HistoryContentType::Novel] {
                let ids: Vec<i64> = deduped
                    .keys()
                    .filter_map(|&(ct, id)| if ct == content_type { Some(id) } else { None })
                    .collect();
                for chunk in ids.chunks(500) {
                    let placeholders = vec!["?"; chunk.len()].join(",");
                    let sql = format!(
                        "SELECT content_id, last_viewed_at FROM history_records
                         WHERE account_id = ? AND content_type = ? AND content_id IN ({placeholders})"
                    );
                    let mut args: Vec<Value> = Vec::with_capacity(chunk.len() + 2);
                    args.push(Value::Text(account_id.to_owned()));
                    args.push(Value::Text(content_type.as_str().to_owned()));
                    for &id in chunk {
                        args.push(Value::Integer(id));
                    }
                    let mut stmt = tx.prepare(&sql)?;
                    let mut rows = stmt.query(params_from_iter(args.iter()))?;
                    while let Some(row) = rows.next()? {
                        let cid: i64 = row.get(0)?;
                        let ts: i64 = row.get(1)?;
                        existing_viewed_at.insert((content_type, cid), ts);
                    }
                }
            }

            let mut stmt = tx.prepare(INSERT_OR_REPLACE_HISTORY_SQL)?;
            let mut written = 0;
            for (&key, &record) in &deduped {
                if let Some(&existing_ts) = existing_viewed_at.get(&key) {
                    if record.last_viewed_at_micros <= existing_ts {
                        continue;
                    }
                }
                execute_insert_or_replace_record(&mut stmt, record)?;
                written += 1;
            }
            Ok(written)
        })
    }

    pub fn clear(&self, account_id: &str) -> StorageResult<()> {
        validate_account_id(account_id)?;
        self.db.with_tx(|tx| {
            tx.execute(
                "DELETE FROM history_records WHERE account_id = ?1",
                params![account_id],
            )?;
            tx.execute(
                "DELETE FROM pixiv_history_outbox WHERE account_id = ?1",
                params![account_id],
            )?;
            Ok(())
        })
    }

    pub fn replace_all(&self, account_id: &str, records: &[HistoryRecord]) -> StorageResult<()> {
        validate_account_id(account_id)?;
        for record in records {
            if record.account_id != account_id {
                return Err(StorageError::InvalidArgument(format!(
                    "record.account_id mismatch: expected {account_id}, got {}",
                    record.account_id
                )));
            }
            record.check_storable()?;
        }
        self.db.with_tx(|tx| {
            tx.execute(
                "DELETE FROM history_records WHERE account_id = ?1",
                params![account_id],
            )?;
            tx.execute(
                "DELETE FROM pixiv_history_outbox WHERE account_id = ?1",
                params![account_id],
            )?;
            let mut stmt = tx.prepare(INSERT_OR_REPLACE_HISTORY_SQL)?;
            for record in records {
                execute_insert_or_replace_record(&mut stmt, record)?;
            }
            Ok(())
        })
    }

    pub fn clear_outbox(&self, account_id: &str) -> StorageResult<()> {
        validate_account_id(account_id)?;
        self.db.with_conn(|conn| {
            conn.execute(
                "DELETE FROM pixiv_history_outbox WHERE account_id = ?1",
                params![account_id],
            )?;
            Ok(())
        })
    }

    /// Commits one visibility snapshot and (optionally) merges unsubmitted
    /// Pixiv duration in one atomic transaction (`HIST-01`).
    pub fn commit_view(
        &self,
        record: &HistoryRecord,
        write_local: bool,
        enqueue_pixiv: bool,
        unsubmitted_pixiv_duration_ms: i64,
    ) -> StorageResult<()> {
        validate_account_id(&record.account_id)?;
        record.check_storable()?;
        if unsubmitted_pixiv_duration_ms < 0 {
            return Err(StorageError::InvalidArgument(
                "unsubmitted_pixiv_duration_ms must not be negative".to_owned(),
            ));
        }
        if !write_local && !enqueue_pixiv {
            return Ok(());
        }
        if enqueue_pixiv && record.content_type != HistoryContentType::Illust {
            return Err(StorageError::InvalidArgument(
                "Pixiv history only supports illust content".to_owned(),
            ));
        }

        self.db.with_tx(|tx| {
            if write_local {
                insert_or_replace_record(tx, record)?;
            }
            if enqueue_pixiv && unsubmitted_pixiv_duration_ms > 0 {
                tx.execute(
                    "INSERT INTO pixiv_history_outbox
                     (account_id, content_type, content_id, duration_ms, last_viewed_at, attempts, next_attempt_at)
                     VALUES (?1, ?2, ?3, ?4, ?5, 0, NULL)
                     ON CONFLICT(account_id, content_type, content_id) DO UPDATE SET
                       duration_ms = duration_ms + excluded.duration_ms,
                       last_viewed_at = excluded.last_viewed_at,
                       attempts = 0,
                       next_attempt_at = NULL",
                    params![
                        record.account_id,
                        HistoryContentType::Illust.as_str(),
                        record.content_id,
                        unsubmitted_pixiv_duration_ms,
                        record.last_viewed_at_micros,
                    ],
                )?;
            }
            Ok(())
        })
    }

    pub fn recent_content_ids(
        &self,
        account_id: &str,
        content_type: HistoryContentType,
        since_micros: i64,
    ) -> StorageResult<HashSet<i64>> {
        validate_account_id(account_id)?;
        self.db.with_conn(|conn| {
            let mut stmt = conn.prepare(
                "SELECT content_id FROM history_records
                 WHERE account_id = ?1 AND content_type = ?2 AND last_viewed_at >= ?3",
            )?;
            let mapped = stmt.query_map(
                params![account_id, content_type.as_str(), since_micros],
                |row| row.get::<_, i64>(0),
            )?;
            let mut ids = HashSet::new();
            for id in mapped {
                ids.insert(id?);
            }
            Ok(ids)
        })
    }

    pub fn pending_outbox(
        &self,
        account_id: &str,
        now_micros: i64,
        limit: usize,
    ) -> StorageResult<Vec<PixivHistoryOutboxEntry>> {
        validate_account_id(account_id)?;
        if !(1..=50).contains(&limit) {
            return Err(StorageError::InvalidArgument(format!(
                "limit must be between 1 and 50, got {limit}"
            )));
        }
        self.db.with_conn(|conn| {
            let mut stmt = conn.prepare(
                "SELECT account_id, content_type, content_id, duration_ms,
                        last_viewed_at, attempts, next_attempt_at
                 FROM pixiv_history_outbox
                 WHERE account_id = ?1 AND (next_attempt_at IS NULL OR next_attempt_at <= ?2)
                 ORDER BY last_viewed_at ASC
                 LIMIT ?3",
            )?;
            let mut rows = stmt.query(params![account_id, now_micros, limit as i64])?;
            let mut entries = Vec::new();
            while let Some(row) = rows.next()? {
                entries.push(outbox_from_row(row)?);
            }
            Ok(entries)
        })
    }

    /// Compare-and-swap delete acknowledging `entry` only if no newer visit merged into it.
    pub fn delete_outbox_cas(&self, entry: &PixivHistoryOutboxEntry) -> StorageResult<usize> {
        self.db.with_conn(|conn| {
            let deleted = conn.execute(
                "DELETE FROM pixiv_history_outbox
                 WHERE account_id = ?1 AND content_type = ?2 AND content_id = ?3
                   AND last_viewed_at = ?4 AND duration_ms = ?5",
                params![
                    entry.account_id,
                    entry.content_type.as_str(),
                    entry.content_id,
                    entry.last_viewed_at_micros,
                    entry.duration_ms,
                ],
            )?;
            Ok(deleted)
        })
    }

    pub fn record_outbox_failure(
        &self,
        account_id: &str,
        content_type: HistoryContentType,
        content_id: i64,
        attempts: i64,
        next_attempt_at_micros: i64,
    ) -> StorageResult<()> {
        self.db.with_conn(|conn| {
            conn.execute(
                "UPDATE pixiv_history_outbox
                 SET attempts = ?1, next_attempt_at = ?2
                 WHERE account_id = ?3 AND content_type = ?4 AND content_id = ?5",
                params![
                    attempts,
                    next_attempt_at_micros,
                    account_id,
                    content_type.as_str(),
                    content_id,
                ],
            )?;
            Ok(())
        })
    }

    pub fn outbox_hint(&self, account_id: &str) -> StorageResult<OutboxHint> {
        validate_account_id(account_id)?;
        self.db.with_conn(|conn| {
            let row = conn
                .query_row(
                    "SELECT COUNT(*) AS cnt,
                            COALESCE(SUM(CASE WHEN next_attempt_at IS NULL THEN 1 ELSE 0 END), 0) AS ready_cnt,
                            MIN(next_attempt_at) AS next_at
                     FROM pixiv_history_outbox
                     WHERE account_id = ?1",
                    params![account_id],
                    |r| {
                        Ok(OutboxHint {
                            count: r.get(0)?,
                            ready_count: r.get(1)?,
                            next_at_micros: r.get(2)?,
                        })
                    },
                )
                .optional()?
                .unwrap_or(OutboxHint {
                    count: 0,
                    ready_count: 0,
                    next_at_micros: None,
                });
            Ok(row)
        })
    }
}

const INSERT_OR_REPLACE_HISTORY_SQL: &str = "INSERT OR REPLACE INTO history_records
     (account_id, content_type, content_id, last_viewed_at, title, author_name,
      author_id, cover_url, content_version, anchor_paragraph_id, anchor_offset,
      visible_duration_ms, snapshot_version, tags_text)
     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)";

fn execute_insert_or_replace_record(
    stmt: &mut rusqlite::Statement<'_>,
    record: &HistoryRecord,
) -> StorageResult<()> {
    stmt.execute(params![
        record.account_id,
        record.content_type.as_str(),
        record.content_id,
        record.last_viewed_at_micros,
        record.snapshot.title,
        record.snapshot.author_name,
        record.snapshot.author_id,
        record.snapshot.cover_url,
        record.snapshot.content_version,
        record.snapshot.anchor_paragraph_id,
        record.snapshot.anchor_offset,
        record.visible_duration_ms,
        record.snapshot_version,
        record.snapshot.tags_text,
    ])?;
    Ok(())
}

fn insert_or_replace_record(
    conn: &rusqlite::Connection,
    record: &HistoryRecord,
) -> StorageResult<()> {
    let mut stmt = conn.prepare(INSERT_OR_REPLACE_HISTORY_SQL)?;
    execute_insert_or_replace_record(&mut stmt, record)
}

fn record_from_row(row: &rusqlite::Row<'_>) -> StorageResult<HistoryRecord> {
    let row_id = row
        .get_ref(0)?
        .as_i64()
        .map_err(|_| StorageError::CorruptData("history row has invalid row_id".to_owned()))?;
    let account_id = row
        .get_ref(1)?
        .as_str()
        .map_err(|_| {
            StorageError::CorruptData("history row has invalid display metadata".to_owned())
        })?
        .to_owned();
    let content_type_raw = row.get_ref(2)?.as_str().map_err(|_| {
        StorageError::CorruptData("history row has invalid content_type".to_owned())
    })?;
    let content_type = HistoryContentType::from_storage(content_type_raw)?;
    let content_id = row.get_ref(3)?.as_i64().map_err(|_| {
        StorageError::CorruptData("history row has invalid id or timestamp".to_owned())
    })?;
    let last_viewed_at_micros = row.get_ref(4)?.as_i64().map_err(|_| {
        StorageError::CorruptData("history row has invalid id or timestamp".to_owned())
    })?;
    let title = row
        .get_ref(5)?
        .as_str()
        .map_err(|_| {
            StorageError::CorruptData("history row has invalid display metadata".to_owned())
        })?
        .to_owned();
    let author_name = row
        .get_ref(6)?
        .as_str()
        .map_err(|_| {
            StorageError::CorruptData("history row has invalid display metadata".to_owned())
        })?
        .to_owned();
    let author_id: Option<i64> = row.get(7)?;
    let cover_url: Option<String> = row.get(8)?;
    let content_version: Option<String> = row.get(9)?;
    let anchor_paragraph_id: Option<String> = row.get(10)?;
    let anchor_offset: Option<i64> = row.get(11)?;
    let visible_duration_ms: i64 = row.get::<_, Option<i64>>(12)?.unwrap_or(0);
    let snapshot_version: i64 = row.get::<_, Option<i64>>(13)?.unwrap_or(1);
    let tags_text = match row.get_ref(14)? {
        rusqlite::types::ValueRef::Null => None,
        rusqlite::types::ValueRef::Text(bytes) => {
            let text = std::str::from_utf8(bytes).map_err(|_| {
                StorageError::CorruptData("history row has invalid tags text".to_owned())
            })?;
            Some(text.to_owned())
        }
        _ => {
            return Err(StorageError::CorruptData(
                "history row has invalid tags text".to_owned(),
            ));
        }
    };

    Ok(HistoryRecord {
        row_id: Some(row_id),
        account_id,
        content_type,
        content_id,
        last_viewed_at_micros,
        snapshot: HistorySnapshot {
            title,
            author_name,
            author_id,
            cover_url,
            content_version,
            anchor_paragraph_id,
            anchor_offset,
            tags_text,
        },
        visible_duration_ms,
        snapshot_version,
    })
}

fn outbox_from_row(row: &rusqlite::Row<'_>) -> StorageResult<PixivHistoryOutboxEntry> {
    let account_id = row
        .get_ref(0)?
        .as_str()
        .map_err(|_| StorageError::CorruptData("history outbox row is malformed".to_owned()))?
        .to_owned();
    let content_type_raw = row
        .get_ref(1)?
        .as_str()
        .map_err(|_| StorageError::CorruptData("history outbox row is malformed".to_owned()))?;
    let content_type = HistoryContentType::from_storage(content_type_raw)?;
    let content_id = row
        .get_ref(2)?
        .as_i64()
        .map_err(|_| StorageError::CorruptData("history outbox row is malformed".to_owned()))?;
    let duration_ms = row
        .get_ref(3)?
        .as_i64()
        .map_err(|_| StorageError::CorruptData("history outbox row is malformed".to_owned()))?;
    let last_viewed_at_micros = row
        .get_ref(4)?
        .as_i64()
        .map_err(|_| StorageError::CorruptData("history outbox row is malformed".to_owned()))?;
    let attempts = row.get::<_, Option<i64>>(5)?.unwrap_or(0);
    let next_attempt_at_micros: Option<i64> = row.get(6)?;
    Ok(PixivHistoryOutboxEntry {
        account_id,
        content_type,
        content_id,
        duration_ms,
        last_viewed_at_micros,
        attempts,
        next_attempt_at_micros,
    })
}
