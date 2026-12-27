//! Shared lazy SQLite connection lifecycle, PRAGMA setup, atomic migrations,
//! and downgrade policy (`SQLITE-01`, `SQLITE-02`).

use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use rusqlite::types::{Value, ValueRef};
use rusqlite::{
    params_from_iter, Connection, ErrorCode, OpenFlags, ToSql, Transaction, TransactionBehavior,
};

use crate::error::{StorageError, StorageResult};

/// Schema spec for raw diagnostic/test connections that never enforce or mutate
/// `PRAGMA user_version` automatically.
pub const RAW_SCHEMA: SchemaSpec = SchemaSpec {
    db_name: "raw.db",
    closed_message: "database is closed",
    schema_version: 0,
    foreign_keys: false,
    downgrade_policy: DowngradePolicy::Refuse,
    on_create: |_| Ok(()),
    on_upgrade: |_, _, _| Ok(()),
    ensure_indexes: None,
};

/// Where a database connection lives.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DatabaseTarget {
    /// Isolated private `:memory:` database (`TEST-07`).
    InMemory,
    /// Persistent on-disk SQLite file (with WAL + synchronous=NORMAL).
    File(PathBuf),
}

/// Behavior when opening a database whose `PRAGMA user_version` exceeds this build.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DowngradePolicy {
    /// Refuse to open without mutating the file (`SQLITE-02`).
    Refuse,
    /// Delete the database (plus WAL/SHM/journal sidecars) and recreate afresh (`feeds.db`).
    DeleteAndRecreate,
}

/// Static schema & configuration contract for one database owner.
#[derive(Clone, Copy)]
pub struct SchemaSpec {
    pub db_name: &'static str,
    pub closed_message: &'static str,
    pub schema_version: i32,
    pub foreign_keys: bool,
    pub downgrade_policy: DowngradePolicy,
    pub on_create: fn(&Transaction<'_>) -> StorageResult<()>,
    pub on_upgrade: fn(&Transaction<'_>, i32, i32) -> StorageResult<()>,
    /// Optional idempotent secondary-index check run after version validation
    /// and migrations so existing same-version DBs gain new indexes without
    /// mutating `user_version` or touching future-version files.
    pub ensure_indexes: Option<fn(&mut Connection) -> StorageResult<()>>,
}

enum ConnectionState {
    Unopened,
    Open(Connection),
    Closed,
}

/// Owns one lazy, mutex-serialized SQLite connection enforcing `SQLITE-01` & `SQLITE-02`.
pub struct StorageDatabase {
    target: DatabaseTarget,
    spec: SchemaSpec,
    closed: AtomicBool,
    state: Mutex<ConnectionState>,
}

impl StorageDatabase {
    pub fn new(target: DatabaseTarget, spec: SchemaSpec) -> Self {
        Self {
            target,
            spec,
            closed: AtomicBool::new(false),
            state: Mutex::new(ConnectionState::Unopened),
        }
    }

    pub fn in_memory(spec: SchemaSpec) -> Self {
        Self::new(DatabaseTarget::InMemory, spec)
    }

    pub fn file(path: impl Into<PathBuf>, spec: SchemaSpec) -> Self {
        Self::new(DatabaseTarget::File(path.into()), spec)
    }

    pub fn target(&self) -> &DatabaseTarget {
        &self.target
    }

    pub fn spec(&self) -> SchemaSpec {
        self.spec
    }

    /// Forces the lazy connection open (useful for readiness checks and tests).
    pub fn ensure_open(&self) -> StorageResult<()> {
        self.with_conn(|_| Ok(()))
    }

    /// Runs `f` against the lazily opened SQLite connection.
    pub fn with_conn<F, R>(&self, f: F) -> StorageResult<R>
    where
        F: FnOnce(&mut Connection) -> StorageResult<R>,
    {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        match &mut *guard {
            ConnectionState::Closed => {
                return Err(StorageError::Closed {
                    db_name: self.spec.db_name,
                    message: self.spec.closed_message.to_owned(),
                });
            }
            ConnectionState::Open(conn) => return f(conn),
            ConnectionState::Unopened => {}
        }

        let conn = open_and_migrate(&self.target, self.spec)?;
        *guard = ConnectionState::Open(conn);
        let ConnectionState::Open(conn) = &mut *guard else {
            unreachable!("connection just installed");
        };
        f(conn)
    }

    /// Runs `f` inside an atomic `BEGIN IMMEDIATE` transaction, committing on `Ok`.
    pub fn with_tx<F, R>(&self, f: F) -> StorageResult<R>
    where
        F: FnOnce(&Transaction<'_>) -> StorageResult<R>,
    {
        self.with_tx_after_commit(f, |out| out)
    }

    /// Runs `f` inside an atomic `BEGIN IMMEDIATE` transaction, commits on
    /// `Ok`, and invokes `after_commit` before releasing the connection lock
    /// so in-memory caches derived from committed rows stay strictly
    /// serialized with subsequent transactions.
    pub(crate) fn with_tx_after_commit<T, U, F, A>(&self, f: F, after_commit: A) -> StorageResult<U>
    where
        F: FnOnce(&Transaction<'_>) -> StorageResult<T>,
        A: FnOnce(T) -> U,
    {
        self.with_conn(|conn| {
            let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let out = f(&tx)?;
            tx.commit()?;
            Ok(after_commit(out))
        })
    }

    /// Idempotently closes the connection; safe even when never opened or after a failed open.
    pub fn close(&self) {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        *guard = ConnectionState::Closed;
        self.closed.store(true, Ordering::Release);
    }

    pub fn is_closed(&self) -> bool {
        self.closed.load(Ordering::Acquire)
    }

    /// Returns `EXPLAIN QUERY PLAN` detail rows for index verification tests.
    pub fn explain_query_plan(
        &self,
        sql: &str,
        params: &[&dyn ToSql],
    ) -> StorageResult<Vec<String>> {
        self.with_conn(|conn| {
            let plan_sql = format!("EXPLAIN QUERY PLAN {sql}");
            let mut stmt = conn.prepare(&plan_sql)?;
            let rows = stmt.query_map(params, |row| row.get::<_, String>(3))?;
            let mut details = Vec::new();
            for row in rows {
                details.push(row?);
            }
            Ok(details)
        })
    }

    /// Executes a raw SQL batch (used by diagnostic/test fixtures).
    pub fn raw_exec_batch(&self, sql: &str) -> StorageResult<()> {
        self.with_conn(|conn| {
            conn.execute_batch(sql)?;
            Ok(())
        })
    }

    /// Executes one parameterized SQL statement and returns `last_insert_rowid`.
    pub fn raw_exec_params(&self, sql: &str, params_json: Option<&str>) -> StorageResult<i64> {
        let bound = parse_json_params(params_json)?;
        self.with_conn(|conn| {
            conn.execute(sql, params_from_iter(bound.iter()))?;
            Ok(conn.last_insert_rowid())
        })
    }

    /// Executes one SQL query (or PRAGMA returning rows) and serializes rows as
    /// a JSON array of column-keyed objects.
    pub fn raw_query_json(&self, sql: &str, params_json: Option<&str>) -> StorageResult<String> {
        let bound = parse_json_params(params_json)?;
        self.with_conn(|conn| {
            let mut stmt = conn.prepare(sql)?;
            let col_names: Vec<String> = stmt.column_names().map(str::to_owned).collect();
            let mut rows = stmt.query(params_from_iter(bound.iter()))?;
            let mut out = Vec::new();
            while let Some(row) = rows.next()? {
                let mut map = serde_json::Map::with_capacity(col_names.len());
                for (i, name) in col_names.iter().enumerate() {
                    let val = match row.get_ref(i)? {
                        ValueRef::Null => serde_json::Value::Null,
                        ValueRef::Integer(n) => serde_json::Value::from(n),
                        ValueRef::Real(f) => serde_json::Value::from(f),
                        ValueRef::Text(b) => {
                            serde_json::Value::String(String::from_utf8_lossy(b).into_owned())
                        }
                        ValueRef::Blob(b) => serde_json::Value::Array(
                            b.iter()
                                .map(|&byte| serde_json::Value::from(byte))
                                .collect(),
                        ),
                    };
                    map.insert(name.clone(), val);
                }
                out.push(serde_json::Value::Object(map));
            }
            serde_json::to_string(&out).map_err(|e| StorageError::CorruptData(e.to_string()))
        })
    }
}

static MIGRATE_TEMP_SEQ: AtomicU64 = AtomicU64::new(0);

/// Safely migrates an existing desktop SQLite file from `from` to `to` if `to`
/// does not exist yet: checkpoints any WAL frames into `from`, copies to a
/// unique sibling temporary file, fsyncs, and installs into `to` without
/// overwriting an existing destination.
#[optimize(size)]
pub fn migrate_legacy_db_file(from: &Path, to: &Path) -> StorageResult<bool> {
    if to.exists() || !from.exists() {
        return Ok(false);
    }
    if let Some(parent) = to.parent() {
        if !parent.as_os_str().is_empty() {
            fs::create_dir_all(parent)?;
        }
    }
    // Fold any legacy WAL frames into the main DB file before copying.
    // Fail loudly if opening fails or checkpointing is incomplete so
    // uncheckpointed `-wal` commits are never silently dropped.
    {
        let flags = OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX;
        let conn = Connection::open_with_flags(from, flags)?;
        conn.pragma_update(None, "busy_timeout", 5000)?;
        let (busy, log, checkpointed): (i32, i32, i32) =
            conn.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |row| {
                Ok((row.get(0)?, row.get(1)?, row.get(2)?))
            })?;
        if busy != 0 || (log > 0 && checkpointed < log) {
            return Err(StorageError::Io(io::Error::other(format!(
                "incomplete WAL checkpoint for {}: busy={busy}, log={log}, checkpointed={checkpointed}",
                from.display()
            ))));
        }
    }
    let seq = MIGRATE_TEMP_SEQ.fetch_add(1, Ordering::Relaxed);
    let mut tmp_name = to.as_os_str().to_os_string();
    tmp_name.push(format!(".migrating.{}.{seq}.tmp", std::process::id()));
    let tmp_path = PathBuf::from(tmp_name);

    let copy_and_sync = || -> io::Result<()> {
        fs::copy(from, &tmp_path)?;
        let file = fs::OpenOptions::new().write(true).open(&tmp_path)?;
        file.sync_all()?;
        Ok(())
    };
    if let Err(err) = copy_and_sync() {
        let _ = fs::remove_file(&tmp_path);
        return Err(StorageError::Io(err));
    }

    #[cfg(unix)]
    {
        let link_res = fs::hard_link(&tmp_path, to);
        let _ = fs::remove_file(&tmp_path);
        match link_res {
            Ok(()) => Ok(true),
            Err(err) if err.kind() == io::ErrorKind::AlreadyExists => Ok(false),
            Err(err) => Err(StorageError::Io(err)),
        }
    }
    #[cfg(not(unix))]
    {
        if to.exists() {
            let _ = fs::remove_file(&tmp_path);
            return Ok(false);
        }
        match fs::rename(&tmp_path, to) {
            Ok(()) => Ok(true),
            Err(err) if err.kind() == io::ErrorKind::AlreadyExists => {
                let _ = fs::remove_file(&tmp_path);
                Ok(false)
            }
            Err(err) => {
                let _ = fs::remove_file(&tmp_path);
                Err(StorageError::Io(err))
            }
        }
    }
}

fn parse_json_params(params_json: Option<&str>) -> StorageResult<Vec<Value>> {
    let Some(raw) = params_json else {
        return Ok(Vec::new());
    };
    if raw.trim().is_empty() {
        return Ok(Vec::new());
    }
    let parsed: serde_json::Value =
        serde_json::from_str(raw).map_err(|e| StorageError::InvalidArgument(e.to_string()))?;
    let arr = parsed.as_array().ok_or_else(|| {
        StorageError::InvalidArgument("params_json must be a JSON array".to_owned())
    })?;
    let mut out = Vec::with_capacity(arr.len());
    for item in arr {
        let val = match item {
            serde_json::Value::Null => Value::Null,
            serde_json::Value::Bool(b) => Value::Integer(if *b { 1 } else { 0 }),
            serde_json::Value::Number(n) => {
                if let Some(i) = n.as_i64() {
                    Value::Integer(i)
                } else if let Some(f) = n.as_f64() {
                    Value::Real(f)
                } else {
                    return Err(StorageError::InvalidArgument(
                        "unsupported numeric param".to_owned(),
                    ));
                }
            }
            serde_json::Value::String(s) => Value::Text(s.clone()),
            _ => {
                return Err(StorageError::InvalidArgument(
                    "SQL parameter must be null, bool, number, or string".to_owned(),
                ));
            }
        };
        out.push(val);
    }
    Ok(out)
}

fn open_and_migrate(target: &DatabaseTarget, spec: SchemaSpec) -> StorageResult<Connection> {
    let mut conn = open_raw(target)?;
    // Set busy_timeout first (in-memory setting, no disk writes) so checking
    // user_version respects SQLITE-01 without mutating a future-version file
    // if DowngradePolicy::Refuse triggers.
    conn.pragma_update(None, "busy_timeout", 5000)?;

    if spec.schema_version <= 0 {
        configure_connection(&conn, target, spec)?;
        return Ok(conn);
    }

    let current_version: i32 = conn.query_row("PRAGMA user_version", [], |row| row.get(0))?;
    if current_version > spec.schema_version {
        match spec.downgrade_policy {
            DowngradePolicy::Refuse => {
                drop(conn);
                return Err(StorageError::DowngradeRefused {
                    db_name: spec.db_name,
                    found_version: current_version,
                    supported_version: spec.schema_version,
                });
            }
            DowngradePolicy::DeleteAndRecreate => {
                drop(conn);
                if let DatabaseTarget::File(path) = target {
                    remove_db_files(path)?;
                }
                conn = open_raw(target)?;
                configure_connection(&conn, target, spec)?;
                migrate_under_immediate_lock(&mut conn, spec)?;
                return Ok(conn);
            }
        }
    }

    configure_connection(&conn, target, spec)?;

    if current_version < spec.schema_version {
        migrate_under_immediate_lock(&mut conn, spec)?;
    }

    if let Some(ensure_indexes) = spec.ensure_indexes {
        ensure_indexes(&mut conn)?;
    }

    Ok(conn)
}

/// Acquires `BEGIN IMMEDIATE` and re-reads `PRAGMA user_version` under the
/// write lock so concurrent fresh opens or upgrades never race (`SQLITE-01`).
fn migrate_under_immediate_lock(conn: &mut Connection, spec: SchemaSpec) -> StorageResult<()> {
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let locked_version: i32 = tx.query_row("PRAGMA user_version", [], |row| row.get(0))?;
    if locked_version > spec.schema_version {
        drop(tx);
        return Err(StorageError::DowngradeRefused {
            db_name: spec.db_name,
            found_version: locked_version,
            supported_version: spec.schema_version,
        });
    }
    if locked_version == 0 {
        (spec.on_create)(&tx)?;
        tx.pragma_update(None, "user_version", spec.schema_version)?;
    } else if locked_version < spec.schema_version {
        (spec.on_upgrade)(&tx, locked_version, spec.schema_version)?;
        tx.pragma_update(None, "user_version", spec.schema_version)?;
    }
    tx.commit()?;
    Ok(())
}

fn open_raw(target: &DatabaseTarget) -> StorageResult<Connection> {
    // Mutex<ConnectionState> serializes all access per connection, so NO_MUTEX
    // avoids redundant internal SQLite mutex locks while preserving full safety.
    let flags = OpenFlags::SQLITE_OPEN_READ_WRITE
        | OpenFlags::SQLITE_OPEN_CREATE
        | OpenFlags::SQLITE_OPEN_NO_MUTEX;
    match target {
        DatabaseTarget::InMemory => Ok(Connection::open_in_memory_with_flags(flags)?),
        DatabaseTarget::File(path) => {
            if let Some(parent) = path.parent() {
                if !parent.as_os_str().is_empty() {
                    fs::create_dir_all(parent)?;
                }
            }
            Ok(Connection::open_with_flags(path, flags)?)
        }
    }
}

static WAL_RETRY_JITTER: AtomicU64 = AtomicU64::new(0);

/// Enables WAL mode on an on-disk database, retrying transient `SQLITE_BUSY`
/// errors during concurrent fresh-file opens.
///
/// SQLite immediately returns `SQLITE_BUSY` (bypassing `busy_timeout`) when
/// two connections concurrently hold SHARED locks and attempt the rollback-to-
/// WAL exclusive header transition. Checking `PRAGMA journal_mode` first skips
/// the exclusive lock completely once WAL is active, and a jittered retry
/// resolves concurrent first-open collisions cleanly.
fn enable_wal_mode(conn: &Connection) -> StorageResult<()> {
    let deadline = Instant::now() + Duration::from_millis(5000);
    let mut attempt: u32 = 0;
    loop {
        match conn.query_row("PRAGMA journal_mode", [], |row| row.get::<_, String>(0)) {
            Ok(mode) if mode.eq_ignore_ascii_case("wal") => return Ok(()),
            Ok(_) => {}
            Err(rusqlite::Error::SqliteFailure(err, _))
                if err.code == ErrorCode::DatabaseBusy && Instant::now() < deadline =>
            {
                sleep_wal_retry(&mut attempt);
                continue;
            }
            Err(err) => return Err(StorageError::Sqlite(err)),
        }

        match conn.query_row("PRAGMA journal_mode = WAL", [], |row| {
            row.get::<_, String>(0)
        }) {
            Ok(_) => return Ok(()),
            Err(rusqlite::Error::SqliteFailure(err, _))
                if err.code == ErrorCode::DatabaseBusy && Instant::now() < deadline =>
            {
                sleep_wal_retry(&mut attempt);
            }
            Err(err) => return Err(StorageError::Sqlite(err)),
        }
    }
}

fn sleep_wal_retry(attempt: &mut u32) {
    *attempt = attempt.saturating_add(1);
    let jitter = WAL_RETRY_JITTER.fetch_add(1, Ordering::Relaxed) % 7;
    let delay_ms = (3 + jitter + u64::from((*attempt).min(8)) * 4).min(50);
    std::thread::sleep(Duration::from_millis(delay_ms));
}

fn configure_connection(
    conn: &Connection,
    target: &DatabaseTarget,
    spec: SchemaSpec,
) -> StorageResult<()> {
    // SQLITE-01: configure busy_timeout and disk WAL + synchronous=NORMAL
    // BEFORE caller onConfigure (PRAGMA foreign_keys = ON).
    conn.pragma_update(None, "busy_timeout", 5000)?;
    conn.pragma_update(None, "temp_store", "MEMORY")?;
    conn.pragma_update(None, "cache_size", -4000_i64)?;
    if matches!(target, DatabaseTarget::File(_)) {
        enable_wal_mode(conn)?;
        conn.pragma_update(None, "synchronous", "NORMAL")?;
        // Keep WAL checkpoints small (~1 MiB) and bound idle WAL size (~4 MiB)
        // so background commits never stall Android flash storage on multi-MB
        // monolithic checkpoints.
        conn.pragma_update(None, "wal_autocheckpoint", 250)?;
        conn.pragma_update(None, "journal_size_limit", 4 * 1024 * 1024_i64)?;
    }
    if spec.foreign_keys {
        conn.pragma_update(None, "foreign_keys", "ON")?;
    }
    Ok(())
}

fn remove_db_files(path: &Path) -> StorageResult<()> {
    let base = path.as_os_str().to_os_string();
    let suffixes = ["", "-wal", "-shm", "-journal"];
    for suffix in suffixes {
        let mut candidate = base.clone();
        candidate.push(suffix);
        let p = PathBuf::from(candidate);
        match fs::remove_file(&p) {
            Ok(()) => {}
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => {}
            Err(err) => return Err(StorageError::Io(err)),
        }
    }
    Ok(())
}
