//! `recommendation.db` (schema v2, 6 tables, `PRAGMA foreign_keys = ON`)
//! + direct `build_profile_from_db` bridge to `parfait-core::recommend`.

use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::Mutex;

use parfait_core::recommend::{
    build_negative_skip_evidence, build_taste_profile, encode_recommendation_tags,
    extract_rare_work_tags, recency_decay_micros, split_recommendation_tags, ImpressionRecord,
    MuteFilter, NegativeSkipEvidence, ProfileSuppression, ProfileSuppressionKind,
    RecommendationContentType, RecommendationSignal, RecommendationSignalKind, SoftDislikeEntry,
    SoftDislikeTargetKind, TagFoldTable, TasteProfile, WorkSubtype, MICROSECONDS_PER_DAY,
    SIGNAL_HALF_LIFE_DAYS, WORK_DISLIKE_TTL_DAYS,
};
use rusqlite::types::Value;
use rusqlite::{
    params, params_from_iter, Connection, OptionalExtension, Transaction, TransactionBehavior,
};

use crate::connection::{DatabaseTarget, DowngradePolicy, SchemaSpec, StorageDatabase};
use crate::error::{validate_account_id, StorageError, StorageResult};

pub const DATABASE_NAME: &str = "recommendation.db";
pub const SIGNALS_TABLE: &str = "rec_signal_events";
pub const SOFT_DISLIKES_TABLE: &str = "rec_soft_dislikes";
pub const SUPPRESSIONS_TABLE: &str = "rec_profile_suppressions";
pub const IMPRESSIONS_TABLE: &str = "rec_impressions";
pub const SEED_CACHE_TABLE: &str = "rec_seed_cache";
pub const ACCOUNT_META_TABLE: &str = "rec_account_meta";
pub const SCHEMA_VERSION: i32 = 2;

pub const MAX_SIGNALS_PER_ACCOUNT: usize = 2000;
pub const MAX_IMPRESSIONS_PER_ACCOUNT: usize = 1500;
pub const MAX_SEED_CACHE_ENTRIES_PER_ACCOUNT: usize = 24;
pub const SEED_CACHE_TTL_MICROS: i64 = 6 * 3600 * 1_000_000;
pub const MAX_SOFT_PENALTY: f64 = 3.0;
pub const WORK_TAG_SOFT_PENALTY: f64 = 0.8;
pub const WORK_AUTHOR_SOFT_PENALTY: f64 = 1.2;

pub const RECOMMENDATION_SCHEMA: SchemaSpec = SchemaSpec {
    db_name: DATABASE_NAME,
    closed_message: "recommendation database is closed",
    schema_version: SCHEMA_VERSION,
    foreign_keys: true,
    downgrade_policy: DowngradePolicy::Refuse,
    on_create: create_schema,
    on_upgrade: upgrade_schema,
    ensure_indexes: Some(ensure_indexes),
};

fn create_schema(tx: &Transaction<'_>) -> StorageResult<()> {
    tx.execute_batch(
        "CREATE TABLE rec_signal_events (
            id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
            account_id TEXT NOT NULL,
            content_type TEXT NOT NULL CHECK (content_type IN ('illust', 'novel')),
            work_subtype TEXT NOT NULL DEFAULT 'unknown'
              CHECK (work_subtype IN ('illust', 'manga', 'unknown')),
            work_id INTEGER NOT NULL,
            author_id INTEGER NOT NULL DEFAULT 0,
            author_name TEXT NOT NULL DEFAULT '',
            signal_kind TEXT NOT NULL CHECK (
              signal_kind IN (
                'dwell',
                'bookmark',
                'watch_later',
                'download',
                'bookmark_warmup'
              )
            ),
            weight REAL NOT NULL,
            tags_text TEXT,
            occurred_at INTEGER NOT NULL
        );
        CREATE UNIQUE INDEX rec_signal_events_identity
        ON rec_signal_events (account_id, content_type, work_id, signal_kind);
        CREATE INDEX rec_signal_events_recent
        ON rec_signal_events (account_id, content_type, occurred_at DESC, id DESC);

        CREATE TABLE rec_soft_dislikes (
            account_id TEXT NOT NULL,
            content_type TEXT NOT NULL CHECK (content_type IN ('illust', 'novel')),
            target_kind TEXT NOT NULL CHECK (target_kind IN ('work', 'tag', 'author')),
            target_key TEXT NOT NULL,
            display_label TEXT NOT NULL DEFAULT '',
            penalty REAL NOT NULL,
            created_at INTEGER NOT NULL,
            PRIMARY KEY (account_id, content_type, target_kind, target_key)
        );

        CREATE TABLE rec_profile_suppressions (
            account_id TEXT NOT NULL,
            content_type TEXT NOT NULL CHECK (content_type IN ('illust', 'novel')),
            target_kind TEXT NOT NULL CHECK (target_kind IN ('tag', 'author')),
            target_key TEXT NOT NULL,
            display_label TEXT NOT NULL DEFAULT '',
            created_at INTEGER NOT NULL,
            PRIMARY KEY (account_id, content_type, target_kind, target_key)
        );

        CREATE TABLE rec_impressions (
            account_id TEXT NOT NULL,
            content_type TEXT NOT NULL CHECK (content_type IN ('illust', 'novel')),
            work_id INTEGER NOT NULL,
            author_id INTEGER NOT NULL DEFAULT 0,
            tags_text TEXT,
            last_shown_at INTEGER NOT NULL,
            show_count INTEGER NOT NULL DEFAULT 1,
            PRIMARY KEY (account_id, content_type, work_id)
        );
        CREATE INDEX rec_impressions_lru
        ON rec_impressions (account_id, content_type, last_shown_at DESC);

        CREATE TABLE rec_seed_cache (
            account_id TEXT NOT NULL,
            seed_work_id INTEGER NOT NULL,
            fetched_at INTEGER NOT NULL,
            payload_json TEXT NOT NULL,
            PRIMARY KEY (account_id, seed_work_id)
        );
        CREATE INDEX rec_seed_cache_lru
        ON rec_seed_cache (account_id, fetched_at DESC);

        CREATE TABLE rec_account_meta (
            account_id TEXT NOT NULL PRIMARY KEY,
            bookmark_warmup_at INTEGER,
            last_rebuilt_at INTEGER
        );",
    )?;
    Ok(())
}

fn upgrade_schema(tx: &Transaction<'_>, old_version: i32, _new_version: i32) -> StorageResult<()> {
    if old_version < 1 {
        create_schema(tx)?;
        return Ok(());
    }
    if old_version < 2 {
        let mut stmt = tx.prepare("PRAGMA table_info(rec_impressions)")?;
        let existing: HashSet<String> = stmt
            .query_map([], |row| row.get::<_, String>(1))?
            .collect::<Result<_, _>>()?;
        drop(stmt);
        if !existing.contains("author_id") {
            tx.execute(
                "ALTER TABLE rec_impressions ADD COLUMN author_id INTEGER NOT NULL DEFAULT 0",
                [],
            )?;
        }
        if !existing.contains("tags_text") {
            tx.execute("ALTER TABLE rec_impressions ADD COLUMN tags_text TEXT", [])?;
        }
    }
    tx.execute_batch(
        "DROP INDEX IF EXISTS rec_signal_events_recent;
         CREATE INDEX IF NOT EXISTS rec_signal_events_recent
         ON rec_signal_events (account_id, content_type, occurred_at DESC, id DESC);",
    )?;
    Ok(())
}

fn has_recent_signal_id_desc_index(conn: &Connection) -> StorageResult<bool> {
    let sql: Option<String> = conn
        .query_row(
            "SELECT sql FROM sqlite_master
             WHERE type = 'index' AND name = 'rec_signal_events_recent'",
            [],
            |r| r.get(0),
        )
        .optional()?;
    Ok(sql.is_some_and(|s| s.to_ascii_lowercase().contains("id desc")))
}

fn ensure_indexes(conn: &mut Connection) -> StorageResult<()> {
    if has_recent_signal_id_desc_index(conn)? {
        return Ok(());
    }
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
    if !has_recent_signal_id_desc_index(&tx)? {
        tx.execute_batch(
            "DROP INDEX IF EXISTS rec_signal_events_recent;
             CREATE INDEX IF NOT EXISTS rec_signal_events_recent
             ON rec_signal_events (account_id, content_type, occurred_at DESC, id DESC);",
        )?;
    }
    tx.commit()?;
    Ok(())
}

/// Work metadata required to record a soft dislike + transactional undo token.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SoftDislikeWorkInput {
    pub work_id: i64,
    pub title: String,
    pub author_id: i64,
    pub author_name: String,
    pub tags: Vec<String>,
}

/// Exact transactional rollback token captured by `add_soft_dislike_for_work`.
#[derive(Debug, Clone, PartialEq)]
pub struct SoftDislikeUndoToken {
    pub account_id: String,
    pub content_type: RecommendationContentType,
    pub touched_keys: Vec<(SoftDislikeTargetKind, String)>,
    pub previous_rows: Vec<SoftDislikeEntry>,
}

/// Entity projection for recording shown impressions.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ImpressionEntityInput {
    pub work_id: i64,
    pub author_id: i64,
    pub tags: Vec<String>,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct RecommendationAccountMeta {
    pub bookmark_warmup_at_micros: Option<i64>,
    pub last_rebuilt_at_micros: Option<i64>,
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct RecommendationBackupData {
    pub soft_dislikes: Vec<SoftDislikeEntry>,
    pub suppressions: Vec<ProfileSuppression>,
}

impl RecommendationBackupData {
    pub fn is_empty(&self) -> bool {
        self.soft_dislikes.is_empty() && self.suppressions.is_empty()
    }
}

/// Persistent store over `recommendation.db`.
pub struct RecommendationStore {
    db: StorageDatabase,
    signal_count_bounds: Mutex<HashMap<(String, RecommendationContentType), usize>>,
    impression_count_bounds: Mutex<HashMap<(String, RecommendationContentType), usize>>,
}

impl RecommendationStore {
    pub fn open_in_memory() -> Self {
        Self::open(DatabaseTarget::InMemory)
    }

    pub fn open_file(path: impl Into<PathBuf>) -> Self {
        Self::open(DatabaseTarget::File(path.into()))
    }

    pub fn open(target: DatabaseTarget) -> Self {
        Self {
            db: StorageDatabase::new(target, RECOMMENDATION_SCHEMA),
            signal_count_bounds: Mutex::new(HashMap::new()),
            impression_count_bounds: Mutex::new(HashMap::new()),
        }
    }

    fn invalidate_signal_bound(&self, account_id: &str, content_type: RecommendationContentType) {
        self.signal_count_bounds
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .remove(&(account_id.to_owned(), content_type));
    }

    fn invalidate_account_bounds(&self, account_id: &str, include_signals: bool) {
        if include_signals {
            self.signal_count_bounds
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .retain(|(acc, _), _| acc != account_id);
        }
        self.impression_count_bounds
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .retain(|(acc, _), _| acc != account_id);
    }

    fn maybe_prune_signals(
        &self,
        tx: &Transaction<'_>,
        account_id: &str,
        content_type: RecommendationContentType,
        added: usize,
        force_recount: bool,
    ) -> StorageResult<usize> {
        let cached = if force_recount {
            None
        } else {
            self.signal_count_bounds
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .get(&(account_id.to_owned(), content_type))
                .copied()
        };
        let next_bound = match cached {
            Some(prev) => prev.saturating_add(added),
            None => count_signals_tx(tx, account_id, content_type)?,
        };
        if next_bound <= MAX_SIGNALS_PER_ACCOUNT {
            return Ok(next_bound);
        }
        let deleted = prune_signals(tx, account_id, content_type, MAX_SIGNALS_PER_ACCOUNT)?;
        if deleted > 0 {
            Ok(MAX_SIGNALS_PER_ACCOUNT)
        } else {
            count_signals_tx(tx, account_id, content_type)
        }
    }

    fn maybe_prune_impressions(
        &self,
        tx: &Transaction<'_>,
        account_id: &str,
        content_type: RecommendationContentType,
        added: usize,
    ) -> StorageResult<usize> {
        let cached = self
            .impression_count_bounds
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(&(account_id.to_owned(), content_type))
            .copied();
        let next_bound = match cached {
            Some(prev) => prev.saturating_add(added),
            None => count_impressions_tx(tx, account_id, content_type)?,
        };
        if next_bound <= MAX_IMPRESSIONS_PER_ACCOUNT {
            return Ok(next_bound);
        }
        let deleted = prune_impressions(tx, account_id, content_type, MAX_IMPRESSIONS_PER_ACCOUNT)?;
        if deleted > 0 {
            Ok(MAX_IMPRESSIONS_PER_ACCOUNT)
        } else {
            count_impressions_tx(tx, account_id, content_type)
        }
    }

    pub fn database(&self) -> &StorageDatabase {
        &self.db
    }

    pub fn close(&self) {
        self.db.close();
    }

    /// Records or updates one positive interaction signal; preserves max decayed
    /// weight and prior metadata for `Dwell` signals.
    pub fn record_signal(&self, signal: &RecommendationSignal) -> StorageResult<()> {
        validate_account_id(&signal.account_id)?;
        if signal.work_id <= 0 || signal.weight <= 0.0 {
            return Ok(());
        }
        let tags_text = encode_recommendation_tags(&signal.tags);

        self.db.with_tx_after_commit(
            |tx| {
                let mut effective_weight = signal.weight;
                let mut effective_subtype = signal.work_subtype;
                let mut effective_author_id = signal.author_id;
                let mut effective_author_name = signal.author_name.clone();
                let mut effective_tags_text = tags_text;

                if signal.signal_kind == RecommendationSignalKind::Dwell {
                    let mut select_stmt = tx.prepare(
                        "SELECT weight, occurred_at, work_subtype, author_id, author_name, tags_text
                         FROM rec_signal_events
                         WHERE account_id = ?1 AND content_type = ?2 AND work_id = ?3 AND signal_kind = ?4
                         LIMIT 1",
                    )?;
                    let existing = select_stmt
                        .query_row(
                            params![
                                signal.account_id,
                                signal.content_type.as_str(),
                                signal.work_id,
                                signal.signal_kind.as_str(),
                            ],
                            |row| {
                                Ok((
                                    row.get::<_, f64>(0)?,
                                    row.get::<_, i64>(1)?,
                                    row.get::<_, String>(2)?,
                                    row.get::<_, Option<i64>>(3)?.unwrap_or(0),
                                    row.get::<_, Option<String>>(4)?.unwrap_or_default(),
                                    row.get::<_, Option<String>>(5)?,
                                ))
                            },
                        )
                        .optional()?;
                    drop(select_stmt);

                    if let Some((
                        old_weight,
                        old_micros,
                        old_subtype,
                        old_author_id,
                        old_author_name,
                        old_tags,
                    )) = existing
                    {
                        let elapsed_micros =
                            signal.occurred_at_micros.saturating_sub(old_micros).max(0);
                        let decayed_old = old_weight
                            * recency_decay_micros(elapsed_micros, SIGNAL_HALF_LIFE_DAYS);
                        effective_weight = decayed_old.max(signal.weight);
                        if effective_subtype == WorkSubtype::Unknown {
                            effective_subtype = WorkSubtype::from_storage(&old_subtype);
                        }
                        if effective_author_id <= 0 {
                            effective_author_id = old_author_id;
                        }
                        if effective_author_name.is_empty() {
                            effective_author_name = old_author_name;
                        }
                        if effective_tags_text.as_deref().is_none_or(str::is_empty) {
                            if let Some(prev_tags) = old_tags {
                                effective_tags_text = Some(prev_tags);
                            }
                        }
                    }
                }

                let mut upsert = tx.prepare(
                    "INSERT OR REPLACE INTO rec_signal_events
                     (account_id, content_type, work_subtype, work_id, author_id, author_name,
                      signal_kind, weight, tags_text, occurred_at)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
                )?;
                upsert.execute(params![
                    signal.account_id,
                    signal.content_type.as_str(),
                    effective_subtype.as_str(),
                    signal.work_id,
                    effective_author_id,
                    effective_author_name,
                    signal.signal_kind.as_str(),
                    effective_weight,
                    effective_tags_text,
                    signal.occurred_at_micros,
                ])?;
                drop(upsert);
                self.maybe_prune_signals(tx, &signal.account_id, signal.content_type, 1, false)
            },
            |next_bound| {
                self.signal_count_bounds
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .insert((signal.account_id.clone(), signal.content_type), next_bound);
            },
        )
    }

    pub fn record_signals_batch(&self, signals: &[RecommendationSignal]) -> StorageResult<()> {
        let valid: Vec<&RecommendationSignal> = signals
            .iter()
            .filter(|s| !s.account_id.trim().is_empty() && s.work_id > 0 && s.weight > 0.0)
            .collect();
        if valid.is_empty() {
            return Ok(());
        }
        self.db.with_tx_after_commit(
            |tx| {
                let mut touched: HashMap<(&str, RecommendationContentType), usize> = HashMap::new();
                let mut stmt = tx.prepare(
                    "INSERT OR REPLACE INTO rec_signal_events
                     (account_id, content_type, work_subtype, work_id, author_id, author_name,
                      signal_kind, weight, tags_text, occurred_at)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
                )?;
                for signal in &valid {
                    *touched
                        .entry((signal.account_id.as_str(), signal.content_type))
                        .or_insert(0) += 1;
                    stmt.execute(params![
                        signal.account_id,
                        signal.content_type.as_str(),
                        signal.work_subtype.as_str(),
                        signal.work_id,
                        signal.author_id,
                        signal.author_name,
                        signal.signal_kind.as_str(),
                        signal.weight,
                        encode_recommendation_tags(&signal.tags),
                        signal.occurred_at_micros,
                    ])?;
                }
                drop(stmt);
                let mut bounds = Vec::with_capacity(touched.len());
                for ((account_id, content_type), added) in touched {
                    let next_bound =
                        self.maybe_prune_signals(tx, account_id, content_type, added, false)?;
                    bounds.push(((account_id.to_owned(), content_type), next_bound));
                }
                Ok(bounds)
            },
            |updated_bounds| {
                let mut cache = self
                    .signal_count_bounds
                    .lock()
                    .unwrap_or_else(|e| e.into_inner());
                for (key, bound) in updated_bounds {
                    cache.insert(key, bound);
                }
            },
        )
    }

    pub fn remove_signals_for_work(
        &self,
        account_id: &str,
        content_type: RecommendationContentType,
        work_id: i64,
        signal_kinds: &[RecommendationSignalKind],
    ) -> StorageResult<usize> {
        validate_account_id(account_id)?;
        if signal_kinds.is_empty() {
            return Ok(0);
        }
        let placeholders = vec!["?"; signal_kinds.len()].join(", ");
        let sql = format!(
            "DELETE FROM rec_signal_events
             WHERE account_id = ? AND content_type = ? AND work_id = ?
               AND signal_kind IN ({placeholders})"
        );
        let mut args: Vec<Value> = Vec::with_capacity(signal_kinds.len() + 3);
        args.push(Value::Text(account_id.to_owned()));
        args.push(Value::Text(content_type.as_str().to_owned()));
        args.push(Value::Integer(work_id));
        for &kind in signal_kinds {
            args.push(Value::Text(kind.as_str().to_owned()));
        }
        self.db.with_conn(|conn| {
            let deleted = conn.execute(&sql, params_from_iter(args.iter()))?;
            if deleted > 0 {
                self.invalidate_signal_bound(account_id, content_type);
            }
            Ok(deleted)
        })
    }

    pub fn remove_signals_for_works(
        &self,
        account_id: &str,
        content_type: RecommendationContentType,
        work_ids: &[i64],
        signal_kind: RecommendationSignalKind,
    ) -> StorageResult<usize> {
        validate_account_id(account_id)?;
        let ids: Vec<i64> = work_ids.iter().copied().filter(|&id| id > 0).collect();
        if ids.is_empty() {
            return Ok(0);
        }
        self.db.with_tx_after_commit(
            |tx| {
                let mut deleted = 0;
                for chunk in ids.chunks(200) {
                    let placeholders = vec!["?"; chunk.len()].join(", ");
                    let sql = format!(
                        "DELETE FROM rec_signal_events
                         WHERE account_id = ? AND content_type = ? AND signal_kind = ?
                           AND work_id IN ({placeholders})"
                    );
                    let mut args: Vec<Value> = Vec::with_capacity(chunk.len() + 3);
                    args.push(Value::Text(account_id.to_owned()));
                    args.push(Value::Text(content_type.as_str().to_owned()));
                    args.push(Value::Text(signal_kind.as_str().to_owned()));
                    for &id in chunk {
                        args.push(Value::Integer(id));
                    }
                    deleted += tx.execute(&sql, params_from_iter(args.iter()))?;
                }
                Ok(deleted)
            },
            |deleted| {
                if deleted > 0 {
                    self.invalidate_signal_bound(account_id, content_type);
                }
                deleted
            },
        )
    }

    pub fn remove_signals_by_kind(
        &self,
        account_id: &str,
        content_type: RecommendationContentType,
        signal_kind: RecommendationSignalKind,
    ) -> StorageResult<usize> {
        validate_account_id(account_id)?;
        self.db.with_conn(|conn| {
            let deleted = conn.execute(
                "DELETE FROM rec_signal_events
                 WHERE account_id = ?1 AND content_type = ?2 AND signal_kind = ?3",
                params![account_id, content_type.as_str(), signal_kind.as_str()],
            )?;
            if deleted > 0 {
                self.invalidate_signal_bound(account_id, content_type);
            }
            Ok(deleted)
        })
    }

    pub fn load_recent_signals(
        &self,
        account_id: &str,
        content_type: RecommendationContentType,
        limit: usize,
    ) -> StorageResult<Vec<RecommendationSignal>> {
        validate_account_id(account_id)?;
        self.db
            .with_conn(|conn| load_recent_signals_conn(conn, account_id, content_type, limit))
    }

    pub fn add_soft_dislike_for_work(
        &self,
        account_id: &str,
        work: &SoftDislikeWorkInput,
        content_type: RecommendationContentType,
        now_micros: i64,
        tag_fold: Option<&TagFoldTable>,
    ) -> StorageResult<SoftDislikeUndoToken> {
        validate_account_id(account_id)?;
        let rare_tags = extract_rare_work_tags(&work.tags, tag_fold, 4);
        let mut updates: Vec<(SoftDislikeTargetKind, String, String, f64, bool)> =
            Vec::with_capacity(2 + rare_tags.len());
        updates.push((
            SoftDislikeTargetKind::Work,
            work.work_id.to_string(),
            work.title.clone(),
            1.0,
            true,
        ));
        if work.author_id > 0 {
            updates.push((
                SoftDislikeTargetKind::Author,
                work.author_id.to_string(),
                work.author_name.clone(),
                WORK_AUTHOR_SOFT_PENALTY,
                false,
            ));
        }
        for (key, display) in rare_tags {
            updates.push((
                SoftDislikeTargetKind::Tag,
                key,
                display,
                WORK_TAG_SOFT_PENALTY,
                false,
            ));
        }

        let mut previous_rows = Vec::new();
        let mut touched_keys = Vec::with_capacity(updates.len());

        self.db.with_tx(|tx| {
            for (kind, key, label, delta, replace) in updates {
                touched_keys.push((kind, key.clone()));
                let existing = tx
                    .query_row(
                        "SELECT content_type, target_kind, target_key, display_label, penalty, created_at
                         FROM rec_soft_dislikes
                         WHERE account_id = ?1 AND content_type = ?2 AND target_kind = ?3 AND target_key = ?4
                         LIMIT 1",
                        params![account_id, content_type.as_str(), kind.as_str(), key],
                        |row| Ok(soft_dislike_from_row(row)),
                    )
                    .optional()?
                    .transpose()?;

                let mut next_penalty = delta;
                if let Some(prev) = existing {
                    if !replace {
                        next_penalty = (prev.penalty + delta).min(MAX_SOFT_PENALTY);
                    }
                    previous_rows.push(prev);
                }

                tx.execute(
                    "INSERT OR REPLACE INTO rec_soft_dislikes
                     (account_id, content_type, target_kind, target_key, display_label, penalty, created_at)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                    params![
                        account_id,
                        content_type.as_str(),
                        kind.as_str(),
                        key,
                        label,
                        next_penalty,
                        now_micros,
                    ],
                )?;
            }
            Ok(())
        })?;

        Ok(SoftDislikeUndoToken {
            account_id: account_id.to_owned(),
            content_type,
            touched_keys,
            previous_rows,
        })
    }

    pub fn undo_soft_dislike(&self, token: &SoftDislikeUndoToken) -> StorageResult<()> {
        validate_account_id(&token.account_id)?;
        self.db.with_tx(|tx| {
            for (kind, key) in &token.touched_keys {
                tx.execute(
                    "DELETE FROM rec_soft_dislikes
                     WHERE account_id = ?1 AND content_type = ?2 AND target_kind = ?3 AND target_key = ?4",
                    params![
                        token.account_id,
                        token.content_type.as_str(),
                        kind.as_str(),
                        key,
                    ],
                )?;
            }
            for prev in &token.previous_rows {
                tx.execute(
                    "INSERT OR REPLACE INTO rec_soft_dislikes
                     (account_id, content_type, target_kind, target_key, display_label, penalty, created_at)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                    params![
                        token.account_id,
                        prev.content_type.as_str(),
                        prev.target_kind.as_str(),
                        prev.target_key,
                        prev.display_label,
                        prev.penalty,
                        prev.created_at_micros,
                    ],
                )?;
            }
            Ok(())
        })
    }

    pub fn remove_soft_dislike(
        &self,
        account_id: &str,
        target_kind: SoftDislikeTargetKind,
        target_key: &str,
        content_type: RecommendationContentType,
    ) -> StorageResult<Option<SoftDislikeEntry>> {
        validate_account_id(account_id)?;
        self.db.with_tx(|tx| {
            let existing = tx
                .query_row(
                    "SELECT content_type, target_kind, target_key, display_label, penalty, created_at
                     FROM rec_soft_dislikes
                     WHERE account_id = ?1 AND content_type = ?2 AND target_kind = ?3 AND target_key = ?4
                     LIMIT 1",
                    params![account_id, content_type.as_str(), target_kind.as_str(), target_key],
                    |row| Ok(soft_dislike_from_row(row)),
                )
                .optional()?
                .transpose()?;
            if existing.is_some() {
                tx.execute(
                    "DELETE FROM rec_soft_dislikes
                     WHERE account_id = ?1 AND content_type = ?2 AND target_kind = ?3 AND target_key = ?4",
                    params![account_id, content_type.as_str(), target_kind.as_str(), target_key],
                )?;
            }
            Ok(existing)
        })
    }

    pub fn upsert_soft_dislike(
        &self,
        account_id: &str,
        entry: &SoftDislikeEntry,
    ) -> StorageResult<()> {
        validate_account_id(account_id)?;
        self.db.with_conn(|conn| {
            conn.execute(
                "INSERT OR REPLACE INTO rec_soft_dislikes
                 (account_id, content_type, target_kind, target_key, display_label, penalty, created_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                params![
                    account_id,
                    entry.content_type.as_str(),
                    entry.target_kind.as_str(),
                    entry.target_key,
                    entry.display_label,
                    entry.penalty,
                    entry.created_at_micros,
                ],
            )?;
            Ok(())
        })
    }

    pub fn load_soft_dislikes(
        &self,
        account_id: &str,
        content_type: Option<RecommendationContentType>,
    ) -> StorageResult<Vec<SoftDislikeEntry>> {
        validate_account_id(account_id)?;
        self.db
            .with_conn(|conn| load_soft_dislikes_conn(conn, account_id, content_type))
    }

    pub fn load_disliked_work_ids(
        &self,
        account_id: &str,
        content_type: RecommendationContentType,
        now_micros: i64,
    ) -> StorageResult<HashSet<i64>> {
        validate_account_id(account_id)?;
        let cutoff = now_micros.saturating_sub(WORK_DISLIKE_TTL_DAYS * MICROSECONDS_PER_DAY);
        self.db.with_conn(|conn| {
            let mut stmt = conn.prepare(
                "SELECT target_key FROM rec_soft_dislikes
                 WHERE account_id = ?1 AND content_type = ?2 AND target_kind = ?3 AND created_at >= ?4",
            )?;
            let mapped = stmt.query_map(
                params![
                    account_id,
                    content_type.as_str(),
                    SoftDislikeTargetKind::Work.as_str(),
                    cutoff,
                ],
                |row| row.get::<_, String>(0),
            )?;
            let mut ids = HashSet::new();
            for key in mapped {
                if let Ok(id) = key?.parse::<i64>() {
                    ids.insert(id);
                }
            }
            Ok(ids)
        })
    }

    pub fn add_suppression(
        &self,
        account_id: &str,
        item: &ProfileSuppression,
    ) -> StorageResult<()> {
        validate_account_id(account_id)?;
        self.db.with_conn(|conn| {
            conn.execute(
                "INSERT OR REPLACE INTO rec_profile_suppressions
                 (account_id, content_type, target_kind, target_key, display_label, created_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
                params![
                    account_id,
                    item.content_type.as_str(),
                    item.target_kind.as_str(),
                    item.target_key,
                    item.display_label,
                    item.created_at_micros,
                ],
            )?;
            Ok(())
        })
    }

    pub fn remove_suppression(
        &self,
        account_id: &str,
        target_kind: ProfileSuppressionKind,
        target_key: &str,
        content_type: RecommendationContentType,
    ) -> StorageResult<usize> {
        validate_account_id(account_id)?;
        self.db.with_conn(|conn| {
            let deleted = conn.execute(
                "DELETE FROM rec_profile_suppressions
                 WHERE account_id = ?1 AND content_type = ?2 AND target_kind = ?3 AND target_key = ?4",
                params![
                    account_id,
                    content_type.as_str(),
                    target_kind.as_str(),
                    target_key,
                ],
            )?;
            Ok(deleted)
        })
    }

    pub fn load_suppressions(
        &self,
        account_id: &str,
        content_type: Option<RecommendationContentType>,
    ) -> StorageResult<Vec<ProfileSuppression>> {
        validate_account_id(account_id)?;
        self.db
            .with_conn(|conn| load_suppressions_conn(conn, account_id, content_type))
    }

    pub fn record_entity_impressions(
        &self,
        account_id: &str,
        entities: &[ImpressionEntityInput],
        content_type: RecommendationContentType,
        now_micros: i64,
    ) -> StorageResult<()> {
        validate_account_id(account_id)?;
        let valid: Vec<&ImpressionEntityInput> =
            entities.iter().filter(|e| e.work_id > 0).collect();
        if valid.is_empty() {
            return Ok(());
        }
        let added = valid.len();
        self.db.with_tx_after_commit(
            |tx| {
                let mut stmt = tx.prepare(
                    "INSERT INTO rec_impressions
                       (account_id, content_type, work_id, author_id, tags_text, last_shown_at, show_count)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, 1)
                     ON CONFLICT(account_id, content_type, work_id) DO UPDATE SET
                       author_id = CASE WHEN excluded.author_id > 0 THEN excluded.author_id ELSE author_id END,
                       tags_text = COALESCE(excluded.tags_text, tags_text),
                       last_shown_at = excluded.last_shown_at,
                       show_count = show_count + 1",
                )?;
                for entity in valid {
                    stmt.execute(params![
                        account_id,
                        content_type.as_str(),
                        entity.work_id,
                        entity.author_id,
                        encode_recommendation_tags(&entity.tags),
                        now_micros,
                    ])?;
                }
                drop(stmt);
                self.maybe_prune_impressions(tx, account_id, content_type, added)
            },
            |next_bound| {
                self.impression_count_bounds
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .insert((account_id.to_owned(), content_type), next_bound);
            },
        )
    }

    pub fn load_recent_impression_details(
        &self,
        account_id: &str,
        content_type: RecommendationContentType,
        cutoff_micros: i64,
    ) -> StorageResult<Vec<ImpressionRecord>> {
        validate_account_id(account_id)?;
        self.db.with_conn(|conn| {
            load_recent_impressions_conn(conn, account_id, content_type, cutoff_micros)
        })
    }

    pub fn read_seed_cache_json(
        &self,
        account_id: &str,
        seed_work_id: i64,
        now_micros: i64,
    ) -> StorageResult<Option<String>> {
        validate_account_id(account_id)?;
        self.db.with_conn(|conn| {
            let row: Option<(i64, String)> = conn
                .query_row(
                    "SELECT fetched_at, payload_json
                     FROM rec_seed_cache
                     WHERE account_id = ?1 AND seed_work_id = ?2
                     LIMIT 1",
                    params![account_id, seed_work_id],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .optional()?;
            let Some((fetched_at, payload_json)) = row else {
                return Ok(None);
            };
            if now_micros.saturating_sub(fetched_at) > SEED_CACHE_TTL_MICROS {
                return Ok(None);
            }
            Ok(Some(payload_json))
        })
    }

    pub fn write_seed_cache_json(
        &self,
        account_id: &str,
        seed_work_id: i64,
        payload_json: &str,
        now_micros: i64,
    ) -> StorageResult<()> {
        validate_account_id(account_id)?;
        self.db.with_tx(|tx| {
            tx.execute(
                "INSERT OR REPLACE INTO rec_seed_cache
                 (account_id, seed_work_id, fetched_at, payload_json)
                 VALUES (?1, ?2, ?3, ?4)",
                params![account_id, seed_work_id, now_micros, payload_json],
            )?;
            tx.execute(
                "DELETE FROM rec_seed_cache
                 WHERE account_id = ?1
                   AND seed_work_id NOT IN (
                     SELECT seed_work_id FROM rec_seed_cache
                     WHERE account_id = ?2
                     ORDER BY fetched_at DESC
                     LIMIT ?3
                   )",
                params![
                    account_id,
                    account_id,
                    MAX_SEED_CACHE_ENTRIES_PER_ACCOUNT as i64
                ],
            )?;
            Ok(())
        })
    }

    pub fn read_account_meta(&self, account_id: &str) -> StorageResult<RecommendationAccountMeta> {
        validate_account_id(account_id)?;
        self.db.with_conn(|conn| {
            let row = conn
                .query_row(
                    "SELECT bookmark_warmup_at, last_rebuilt_at
                     FROM rec_account_meta
                     WHERE account_id = ?1
                     LIMIT 1",
                    params![account_id],
                    |r| {
                        Ok(RecommendationAccountMeta {
                            bookmark_warmup_at_micros: r.get(0)?,
                            last_rebuilt_at_micros: r.get(1)?,
                        })
                    },
                )
                .optional()?;
            Ok(row.unwrap_or_default())
        })
    }

    pub fn mark_bookmark_warmup(&self, account_id: &str, now_micros: i64) -> StorageResult<()> {
        validate_account_id(account_id)?;
        self.db.with_conn(|conn| {
            conn.execute(
                "INSERT INTO rec_account_meta (account_id, bookmark_warmup_at)
                 VALUES (?1, ?2)
                 ON CONFLICT(account_id) DO UPDATE SET
                   bookmark_warmup_at = excluded.bookmark_warmup_at",
                params![account_id, now_micros],
            )?;
            Ok(())
        })
    }

    pub fn clear_ephemeral_caches(&self, account_id: &str) -> StorageResult<()> {
        validate_account_id(account_id)?;
        self.db.with_tx_after_commit(
            |tx| {
                for table in [SEED_CACHE_TABLE, IMPRESSIONS_TABLE, ACCOUNT_META_TABLE] {
                    let sql = format!("DELETE FROM {table} WHERE account_id = ?1");
                    tx.execute(&sql, params![account_id])?;
                }
                Ok(())
            },
            |()| self.invalidate_account_bounds(account_id, false),
        )
    }

    pub fn clear_account_data(&self, account_id: &str, now_micros: i64) -> StorageResult<()> {
        validate_account_id(account_id)?;
        self.db.with_tx_after_commit(
            |tx| {
                for table in [
                    SIGNALS_TABLE,
                    SOFT_DISLIKES_TABLE,
                    SUPPRESSIONS_TABLE,
                    IMPRESSIONS_TABLE,
                    SEED_CACHE_TABLE,
                ] {
                    let sql = format!("DELETE FROM {table} WHERE account_id = ?1");
                    tx.execute(&sql, params![account_id])?;
                }
                tx.execute(
                    "INSERT INTO rec_account_meta (account_id, bookmark_warmup_at, last_rebuilt_at)
                     VALUES (?1, ?2, ?3)
                     ON CONFLICT(account_id) DO UPDATE SET
                       bookmark_warmup_at = excluded.bookmark_warmup_at,
                       last_rebuilt_at = excluded.last_rebuilt_at",
                    params![account_id, now_micros, now_micros],
                )?;
                Ok(())
            },
            |()| self.invalidate_account_bounds(account_id, true),
        )
    }

    /// Replaces `'dwell'` and `'watch_later'` signals atomically while keeping
    /// explicit bookmark/download/warmup signals, soft dislikes, and suppressions.
    pub fn rebuild_signals_from_sources(
        &self,
        account_id: &str,
        rebuilt: &[RecommendationSignal],
        now_micros: i64,
    ) -> StorageResult<usize> {
        validate_account_id(account_id)?;
        self.db.with_tx_after_commit(
            |tx| {
                tx.execute(
                    "DELETE FROM rec_signal_events
                     WHERE account_id = ?1 AND content_type = 'illust'
                       AND signal_kind IN ('dwell', 'watch_later')",
                    params![account_id],
                )?;
                let mut stmt = tx.prepare(
                    "INSERT OR REPLACE INTO rec_signal_events
                     (account_id, content_type, work_subtype, work_id, author_id, author_name,
                      signal_kind, weight, tags_text, occurred_at)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
                )?;
                for signal in rebuilt {
                    stmt.execute(params![
                        signal.account_id,
                        signal.content_type.as_str(),
                        signal.work_subtype.as_str(),
                        signal.work_id,
                        signal.author_id,
                        signal.author_name,
                        signal.signal_kind.as_str(),
                        signal.weight,
                        encode_recommendation_tags(&signal.tags),
                        signal.occurred_at_micros,
                    ])?;
                }
                drop(stmt);
                let next_bound = self.maybe_prune_signals(
                    tx,
                    account_id,
                    RecommendationContentType::Illust,
                    rebuilt.len(),
                    true,
                )?;
                tx.execute(
                    "INSERT INTO rec_account_meta (account_id, last_rebuilt_at)
                     VALUES (?1, ?2)
                     ON CONFLICT(account_id) DO UPDATE SET
                       last_rebuilt_at = excluded.last_rebuilt_at",
                    params![account_id, now_micros],
                )?;
                Ok(next_bound)
            },
            |next_bound| {
                self.signal_count_bounds
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .insert(
                        (account_id.to_owned(), RecommendationContentType::Illust),
                        next_bound,
                    );
                rebuilt.len()
            },
        )
    }

    pub fn export_backup(&self, account_id: &str) -> StorageResult<RecommendationBackupData> {
        validate_account_id(account_id)?;
        self.db.with_conn(|conn| {
            let soft_dislikes = load_soft_dislikes_conn(conn, account_id, None)?;
            let suppressions = load_suppressions_conn(conn, account_id, None)?;
            Ok(RecommendationBackupData {
                soft_dislikes,
                suppressions,
            })
        })
    }

    pub fn merge_backup(
        &self,
        account_id: &str,
        data: &RecommendationBackupData,
    ) -> StorageResult<()> {
        validate_account_id(account_id)?;
        if data.is_empty() {
            return Ok(());
        }
        self.db.with_tx(|tx| {
            for item in &data.soft_dislikes {
                tx.execute(
                    "INSERT INTO rec_soft_dislikes
                       (account_id, content_type, target_kind, target_key, display_label, penalty, created_at)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
                     ON CONFLICT(account_id, content_type, target_kind, target_key) DO UPDATE SET
                       display_label = CASE WHEN excluded.created_at >= created_at THEN excluded.display_label ELSE display_label END,
                       penalty = MAX(penalty, excluded.penalty),
                       created_at = MAX(created_at, excluded.created_at)",
                    params![
                        account_id,
                        item.content_type.as_str(),
                        item.target_kind.as_str(),
                        item.target_key,
                        item.display_label,
                        item.penalty,
                        item.created_at_micros,
                    ],
                )?;
            }
            for item in &data.suppressions {
                tx.execute(
                    "INSERT INTO rec_profile_suppressions
                       (account_id, content_type, target_kind, target_key, display_label, created_at)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                     ON CONFLICT(account_id, content_type, target_kind, target_key) DO UPDATE SET
                       display_label = CASE WHEN excluded.created_at >= created_at THEN excluded.display_label ELSE display_label END,
                       created_at = MAX(created_at, excluded.created_at)",
                    params![
                        account_id,
                        item.content_type.as_str(),
                        item.target_kind.as_str(),
                        item.target_key,
                        item.display_label,
                        item.created_at_micros,
                    ],
                )?;
            }
            Ok(())
        })
    }

    pub fn replace_backup(
        &self,
        account_id: &str,
        data: &RecommendationBackupData,
    ) -> StorageResult<()> {
        validate_account_id(account_id)?;
        self.db.with_tx(|tx| {
            tx.execute(
                "DELETE FROM rec_soft_dislikes WHERE account_id = ?1",
                params![account_id],
            )?;
            tx.execute(
                "DELETE FROM rec_profile_suppressions WHERE account_id = ?1",
                params![account_id],
            )?;
            for item in &data.soft_dislikes {
                tx.execute(
                    "INSERT OR REPLACE INTO rec_soft_dislikes
                     (account_id, content_type, target_kind, target_key, display_label, penalty, created_at)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                    params![
                        account_id,
                        item.content_type.as_str(),
                        item.target_kind.as_str(),
                        item.target_key,
                        item.display_label,
                        item.penalty,
                        item.created_at_micros,
                    ],
                )?;
            }
            for item in &data.suppressions {
                tx.execute(
                    "INSERT OR REPLACE INTO rec_profile_suppressions
                     (account_id, content_type, target_kind, target_key, display_label, created_at)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
                    params![
                        account_id,
                        item.content_type.as_str(),
                        item.target_kind.as_str(),
                        item.target_key,
                        item.display_label,
                        item.created_at_micros,
                    ],
                )?;
            }
            Ok(())
        })
    }

    /// Directly synthesizes `TasteProfile` from `recommendation.db` inside Rust
    /// without marshaling up to 2,000 raw signal rows across FFI.
    pub fn build_profile_from_db(
        &self,
        account_id: &str,
        content_type: RecommendationContentType,
        now_micros: i64,
        tag_fold: Option<&TagFoldTable>,
        mutes: Option<&MuteFilter>,
    ) -> StorageResult<TasteProfile> {
        validate_account_id(account_id)?;
        let (signals, dislikes, suppressions) = self.db.with_conn(|conn| {
            let s =
                load_recent_signals_conn(conn, account_id, content_type, MAX_SIGNALS_PER_ACCOUNT)?;
            let d = load_soft_dislikes_conn(conn, account_id, Some(content_type))?;
            let p = load_suppressions_conn(conn, account_id, Some(content_type))?;
            Ok((s, d, p))
        })?;
        Ok(build_taste_profile(
            &signals,
            &dislikes,
            &suppressions,
            now_micros,
            tag_fold,
            mutes,
        ))
    }

    /// Synthesizes both `TasteProfile` and `NegativeSkipEvidence` directly from
    /// `recommendation.db` in one native call.
    #[allow(clippy::too_many_arguments)]
    pub fn build_profile_and_skip_from_db(
        &self,
        account_id: &str,
        content_type: RecommendationContentType,
        now_micros: i64,
        impression_window_micros: i64,
        recent_viewed_ids: &HashSet<i64>,
        tag_fold: Option<&TagFoldTable>,
        mutes: Option<&MuteFilter>,
    ) -> StorageResult<(TasteProfile, NegativeSkipEvidence, Vec<ImpressionRecord>)> {
        validate_account_id(account_id)?;
        let cutoff = now_micros.saturating_sub(impression_window_micros);
        let (signals, dislikes, suppressions, impressions) = self.db.with_conn(|conn| {
            let s =
                load_recent_signals_conn(conn, account_id, content_type, MAX_SIGNALS_PER_ACCOUNT)?;
            let d = load_soft_dislikes_conn(conn, account_id, Some(content_type))?;
            let p = load_suppressions_conn(conn, account_id, Some(content_type))?;
            let imp = load_recent_impressions_conn(conn, account_id, content_type, cutoff)?;
            Ok((s, d, p, imp))
        })?;
        let profile = build_taste_profile(
            &signals,
            &dislikes,
            &suppressions,
            now_micros,
            tag_fold,
            mutes,
        );
        let mut engaged = profile.positive_work_ids.clone();
        engaged.extend(recent_viewed_ids.iter().copied());
        let skip = build_negative_skip_evidence(&impressions, &engaged, &profile, tag_fold);
        Ok((profile, skip, impressions))
    }
}

fn count_signals_tx(
    tx: &Transaction<'_>,
    account_id: &str,
    content_type: RecommendationContentType,
) -> StorageResult<usize> {
    let mut stmt = tx.prepare(
        "SELECT COUNT(*) FROM rec_signal_events
         WHERE account_id = ?1 AND content_type = ?2",
    )?;
    let count: i64 = stmt.query_row(params![account_id, content_type.as_str()], |r| r.get(0))?;
    Ok(usize::try_from(count.max(0)).unwrap_or(usize::MAX))
}

fn count_impressions_tx(
    tx: &Transaction<'_>,
    account_id: &str,
    content_type: RecommendationContentType,
) -> StorageResult<usize> {
    let mut stmt = tx.prepare(
        "SELECT COUNT(*) FROM rec_impressions
         WHERE account_id = ?1 AND content_type = ?2",
    )?;
    let count: i64 = stmt.query_row(params![account_id, content_type.as_str()], |r| r.get(0))?;
    Ok(usize::try_from(count.max(0)).unwrap_or(usize::MAX))
}

fn prune_signals(
    tx: &Transaction<'_>,
    account_id: &str,
    content_type: RecommendationContentType,
    max_signals: usize,
) -> StorageResult<usize> {
    let mut stmt = tx.prepare(
        "DELETE FROM rec_signal_events
         WHERE id IN (
           SELECT id FROM rec_signal_events
           WHERE account_id = ?1 AND content_type = ?2
           ORDER BY occurred_at DESC, id DESC
           LIMIT -1 OFFSET ?3
         )",
    )?;
    let deleted = stmt.execute(params![
        account_id,
        content_type.as_str(),
        max_signals as i64
    ])?;
    Ok(deleted)
}

fn prune_impressions(
    tx: &Transaction<'_>,
    account_id: &str,
    content_type: RecommendationContentType,
    max_impressions: usize,
) -> StorageResult<usize> {
    let mut stmt = tx.prepare(
        "DELETE FROM rec_impressions
         WHERE rowid IN (
           SELECT rowid FROM rec_impressions
           WHERE account_id = ?1 AND content_type = ?2
           ORDER BY last_shown_at DESC
           LIMIT -1 OFFSET ?3
         )",
    )?;
    let deleted = stmt.execute(params![
        account_id,
        content_type.as_str(),
        max_impressions as i64
    ])?;
    Ok(deleted)
}

fn load_recent_signals_conn(
    conn: &rusqlite::Connection,
    account_id: &str,
    content_type: RecommendationContentType,
    limit: usize,
) -> StorageResult<Vec<RecommendationSignal>> {
    let mut stmt = conn.prepare(
        "SELECT account_id, content_type, work_subtype, work_id, author_id,
                author_name, signal_kind, weight, tags_text, occurred_at
         FROM rec_signal_events
         WHERE account_id = ?1 AND content_type = ?2
         ORDER BY occurred_at DESC, id DESC
         LIMIT ?3",
    )?;
    let mut rows = stmt.query(params![account_id, content_type.as_str(), limit as i64])?;
    let mut out = Vec::new();
    while let Some(row) = rows.next()? {
        let ct_raw: String = row.get(1)?;
        let ct = RecommendationContentType::from_storage(&ct_raw).ok_or_else(|| {
            StorageError::CorruptData(format!("unknown recommendation content type: {ct_raw}"))
        })?;
        let subtype_raw: String = row.get(2)?;
        let kind_raw: String = row.get(6)?;
        let kind = RecommendationSignalKind::from_storage(&kind_raw).ok_or_else(|| {
            StorageError::CorruptData(format!("unknown recommendation signal kind: {kind_raw}"))
        })?;
        let tags_raw: Option<String> = row.get(8)?;
        out.push(RecommendationSignal {
            account_id: row.get(0)?,
            content_type: ct,
            work_subtype: WorkSubtype::from_storage(&subtype_raw),
            work_id: row.get(3)?,
            author_id: row.get::<_, Option<i64>>(4)?.unwrap_or(0),
            author_name: row.get::<_, Option<String>>(5)?.unwrap_or_default(),
            signal_kind: kind,
            weight: row.get(7)?,
            tags: split_recommendation_tags(tags_raw.as_deref()),
            occurred_at_micros: row.get(9)?,
        });
    }
    Ok(out)
}

fn load_soft_dislikes_conn(
    conn: &rusqlite::Connection,
    account_id: &str,
    content_type: Option<RecommendationContentType>,
) -> StorageResult<Vec<SoftDislikeEntry>> {
    let mut out = Vec::new();
    match content_type {
        None => {
            let mut stmt = conn.prepare(
                "SELECT content_type, target_kind, target_key, display_label, penalty, created_at
                 FROM rec_soft_dislikes
                 WHERE account_id = ?1
                 ORDER BY created_at DESC",
            )?;
            let mut rows = stmt.query(params![account_id])?;
            while let Some(row) = rows.next()? {
                out.push(soft_dislike_from_row(row)?);
            }
        }
        Some(ct) => {
            let mut stmt = conn.prepare(
                "SELECT content_type, target_kind, target_key, display_label, penalty, created_at
                 FROM rec_soft_dislikes
                 WHERE account_id = ?1 AND content_type = ?2
                 ORDER BY created_at DESC",
            )?;
            let mut rows = stmt.query(params![account_id, ct.as_str()])?;
            while let Some(row) = rows.next()? {
                out.push(soft_dislike_from_row(row)?);
            }
        }
    }
    Ok(out)
}

fn load_suppressions_conn(
    conn: &rusqlite::Connection,
    account_id: &str,
    content_type: Option<RecommendationContentType>,
) -> StorageResult<Vec<ProfileSuppression>> {
    let mut out = Vec::new();
    match content_type {
        None => {
            let mut stmt = conn.prepare(
                "SELECT content_type, target_kind, target_key, display_label, created_at
                 FROM rec_profile_suppressions
                 WHERE account_id = ?1
                 ORDER BY created_at DESC",
            )?;
            let mut rows = stmt.query(params![account_id])?;
            while let Some(row) = rows.next()? {
                out.push(suppression_from_row(row)?);
            }
        }
        Some(ct) => {
            let mut stmt = conn.prepare(
                "SELECT content_type, target_kind, target_key, display_label, created_at
                 FROM rec_profile_suppressions
                 WHERE account_id = ?1 AND content_type = ?2
                 ORDER BY created_at DESC",
            )?;
            let mut rows = stmt.query(params![account_id, ct.as_str()])?;
            while let Some(row) = rows.next()? {
                out.push(suppression_from_row(row)?);
            }
        }
    }
    Ok(out)
}

fn load_recent_impressions_conn(
    conn: &rusqlite::Connection,
    account_id: &str,
    content_type: RecommendationContentType,
    cutoff_micros: i64,
) -> StorageResult<Vec<ImpressionRecord>> {
    let mut stmt = conn.prepare(
        "SELECT work_id, show_count, author_id, tags_text
         FROM rec_impressions
         WHERE account_id = ?1 AND content_type = ?2 AND last_shown_at >= ?3",
    )?;
    let mapped = stmt.query_map(
        params![account_id, content_type.as_str(), cutoff_micros],
        |row| {
            let tags_raw: Option<String> = row.get(3)?;
            Ok(ImpressionRecord {
                work_id: row.get(0)?,
                show_count: row.get(1)?,
                author_id: row.get::<_, Option<i64>>(2)?.unwrap_or(0),
                tags: split_recommendation_tags(tags_raw.as_deref()),
            })
        },
    )?;
    let mut out = Vec::new();
    for item in mapped {
        out.push(item?);
    }
    Ok(out)
}

fn soft_dislike_from_row(row: &rusqlite::Row<'_>) -> StorageResult<SoftDislikeEntry> {
    let ct_raw: String = row.get(0)?;
    let ct = RecommendationContentType::from_storage(&ct_raw).ok_or_else(|| {
        StorageError::CorruptData(format!("unknown recommendation content type: {ct_raw}"))
    })?;
    let kind_raw: String = row.get(1)?;
    let kind = SoftDislikeTargetKind::from_storage(&kind_raw).ok_or_else(|| {
        StorageError::CorruptData(format!("unknown soft dislike target kind: {kind_raw}"))
    })?;
    Ok(SoftDislikeEntry {
        content_type: ct,
        target_kind: kind,
        target_key: row.get(2)?,
        display_label: row.get::<_, Option<String>>(3)?.unwrap_or_default(),
        penalty: row.get(4)?,
        created_at_micros: row.get(5)?,
    })
}

fn suppression_from_row(row: &rusqlite::Row<'_>) -> StorageResult<ProfileSuppression> {
    let ct_raw: String = row.get(0)?;
    let ct = RecommendationContentType::from_storage(&ct_raw).ok_or_else(|| {
        StorageError::CorruptData(format!("unknown recommendation content type: {ct_raw}"))
    })?;
    let kind_raw: String = row.get(1)?;
    let kind = ProfileSuppressionKind::from_storage(&kind_raw).ok_or_else(|| {
        StorageError::CorruptData(format!("unknown profile suppression kind: {kind_raw}"))
    })?;
    Ok(ProfileSuppression {
        content_type: ct,
        target_kind: kind,
        target_key: row.get(2)?,
        display_label: row.get::<_, Option<String>>(3)?.unwrap_or_default(),
        created_at_micros: row.get(4)?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::Arc;
    use std::thread;

    #[test]
    fn with_tx_after_commit_skips_callback_on_rollback() {
        let store = RecommendationStore::open_in_memory();
        let called = AtomicBool::new(false);
        let res: StorageResult<()> = store.db.with_tx_after_commit(
            |_tx| Err(StorageError::InvalidArgument("abort".to_owned())),
            |()| {
                called.store(true, Ordering::SeqCst);
            },
        );
        assert!(res.is_err());
        assert!(!called.load(Ordering::SeqCst));
    }

    #[test]
    fn concurrent_writes_keep_count_bounds_monotonic_and_caps_exact() {
        let store = Arc::new(RecommendationStore::open_in_memory());
        let account = "u-concurrent";

        // Drive concurrent signal inserts/batches/deletes past MAX_SIGNALS_PER_ACCOUNT
        // and concurrent impression writes past MAX_IMPRESSIONS_PER_ACCOUNT.
        let mut handles = Vec::new();
        for worker in 0..4i64 {
            let store = Arc::clone(&store);
            handles.push(thread::spawn(move || {
                let base_signal = worker * 600 + 1;
                let batch: Vec<RecommendationSignal> = (0..550i64)
                    .map(|i| RecommendationSignal {
                        account_id: account.to_owned(),
                        content_type: RecommendationContentType::Illust,
                        work_subtype: WorkSubtype::Illust,
                        work_id: base_signal + i,
                        author_id: 10 + worker,
                        author_name: String::new(),
                        signal_kind: RecommendationSignalKind::Dwell,
                        weight: 1.0,
                        tags: Vec::new(),
                        occurred_at_micros: (base_signal + i) * 1000,
                    })
                    .collect();
                store.record_signals_batch(&batch).unwrap();
                for i in 550..560i64 {
                    store
                        .record_signal(&RecommendationSignal {
                            account_id: account.to_owned(),
                            content_type: RecommendationContentType::Illust,
                            work_subtype: WorkSubtype::Illust,
                            work_id: base_signal + i,
                            author_id: 10 + worker,
                            author_name: String::new(),
                            signal_kind: RecommendationSignalKind::Bookmark,
                            weight: 2.0,
                            tags: Vec::new(),
                            occurred_at_micros: (base_signal + i) * 1000,
                        })
                        .unwrap();
                }
                let _ = store
                    .remove_signals_for_work(
                        account,
                        RecommendationContentType::Illust,
                        base_signal,
                        &[RecommendationSignalKind::Dwell],
                    )
                    .unwrap();

                let base_imp = worker * 450 + 1;
                let imps: Vec<ImpressionEntityInput> = (0..420i64)
                    .map(|i| ImpressionEntityInput {
                        work_id: base_imp + i,
                        author_id: 1,
                        tags: Vec::new(),
                    })
                    .collect();
                store
                    .record_entity_impressions(
                        account,
                        &imps,
                        RecommendationContentType::Illust,
                        (worker + 1) * 10_000,
                    )
                    .unwrap();
            }));
        }
        for handle in handles {
            handle.join().unwrap();
        }

        let (actual_signals, actual_impressions) = store
            .db
            .with_tx(|tx| {
                Ok((
                    count_signals_tx(tx, account, RecommendationContentType::Illust)?,
                    count_impressions_tx(tx, account, RecommendationContentType::Illust)?,
                ))
            })
            .unwrap();
        assert!(actual_signals <= MAX_SIGNALS_PER_ACCOUNT);
        assert!(actual_impressions <= MAX_IMPRESSIONS_PER_ACCOUNT);

        let key = (account.to_owned(), RecommendationContentType::Illust);
        let signal_bound = store
            .signal_count_bounds
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(&key)
            .copied();
        if let Some(bound) = signal_bound {
            assert!(
                bound >= actual_signals,
                "signal bound {bound} fell below actual rows {actual_signals}"
            );
        }
        let impression_bound = store
            .impression_count_bounds
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(&key)
            .copied();
        if let Some(bound) = impression_bound {
            assert!(
                bound >= actual_impressions,
                "impression bound {bound} fell below actual rows {actual_impressions}"
            );
        }
    }
}
