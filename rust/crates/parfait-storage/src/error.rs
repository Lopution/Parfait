//! Structured errors for `parfait-storage`.

use std::fmt;

/// Typed storage failure crossing `parfait-storage` boundaries.
#[derive(Debug)]
pub enum StorageError {
    /// Connection was already closed (or closed while opening).
    Closed {
        db_name: &'static str,
        message: String,
    },
    /// Database `user_version` is newer than this build supports (`SQLITE-02`).
    DowngradeRefused {
        db_name: &'static str,
        found_version: i32,
        supported_version: i32,
    },
    /// Caller violated a storage boundary precondition (e.g. empty account ID).
    InvalidArgument(String),
    /// Stored row violated domain invariants (`HIST-02`: never fabricate data).
    CorruptData(String),
    /// Underlying SQLite error.
    Sqlite(rusqlite::Error),
    /// Filesystem I/O error while creating parent directories or deleting cache DBs.
    Io(std::io::Error),
}

impl fmt::Display for StorageError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Closed { message, .. } => f.write_str(message),
            Self::DowngradeRefused {
                db_name,
                found_version,
                supported_version,
            } => write!(
                f,
                "{db_name} is schema {found_version}; this build reads up to {supported_version}"
            ),
            Self::InvalidArgument(msg) | Self::CorruptData(msg) => f.write_str(msg),
            Self::Sqlite(err) => write!(f, "sqlite error: {err}"),
            Self::Io(err) => write!(f, "storage io error: {err}"),
        }
    }
}

impl std::error::Error for StorageError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Sqlite(err) => Some(err),
            Self::Io(err) => Some(err),
            _ => None,
        }
    }
}

impl From<rusqlite::Error> for StorageError {
    fn from(value: rusqlite::Error) -> Self {
        Self::Sqlite(value)
    }
}

impl From<std::io::Error> for StorageError {
    fn from(value: std::io::Error) -> Self {
        Self::Io(value)
    }
}

pub type StorageResult<T> = Result<T, StorageError>;

pub(crate) fn validate_account_id(account_id: &str) -> StorageResult<()> {
    if account_id.trim().is_empty() {
        return Err(StorageError::InvalidArgument(
            "account_id must not be empty".to_owned(),
        ));
    }
    Ok(())
}

pub(crate) fn validate_positive_id(id: i64, field: &str) -> StorageResult<()> {
    if id <= 0 {
        return Err(StorageError::InvalidArgument(format!(
            "{field} must be positive, got {id}"
        )));
    }
    Ok(())
}
