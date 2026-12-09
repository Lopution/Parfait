//! Shared lazy SQLite connection lifecycle, PRAGMA setup, atomic migrations,
//! and downgrade policy (`SQLITE-01`, `SQLITE-02`).

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use rusqlite::{Connection, OpenFlags, ToSql, Transaction, TransactionBehavior};

use crate::error::{StorageError, StorageResult};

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
    state: Mutex<ConnectionState>,
}

impl StorageDatabase {
    pub fn new(target: DatabaseTarget, spec: SchemaSpec) -> Self {
        Self {
            target,
            spec,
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
        self.with_conn(|conn| {
            let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let out = f(&tx)?;
            tx.commit()?;
            Ok(out)
        })
    }

    /// Idempotently closes the connection; safe even when never opened or after a failed open.
    pub fn close(&self) {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        *guard = ConnectionState::Closed;
    }

    pub fn is_closed(&self) -> bool {
        let guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        matches!(*guard, ConnectionState::Closed)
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
}

fn open_and_migrate(target: &DatabaseTarget, spec: SchemaSpec) -> StorageResult<Connection> {
    let mut conn = open_raw(target)?;
    // Set busy_timeout first (in-memory setting, no disk writes) so checking
    // user_version respects SQLITE-01 without mutating a future-version file
    // if DowngradePolicy::Refuse triggers.
    conn.pragma_update(None, "busy_timeout", 5000)?;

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

fn configure_connection(
    conn: &Connection,
    target: &DatabaseTarget,
    spec: SchemaSpec,
) -> StorageResult<()> {
    // SQLITE-01: configure busy_timeout and disk WAL + synchronous=NORMAL
    // BEFORE caller onConfigure (PRAGMA foreign_keys = ON).
    conn.pragma_update(None, "busy_timeout", 5000)?;
    if matches!(target, DatabaseTarget::File(_)) {
        let _: String = conn.query_row("PRAGMA journal_mode = WAL", [], |row| row.get(0))?;
        conn.pragma_update(None, "synchronous", "NORMAL")?;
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
