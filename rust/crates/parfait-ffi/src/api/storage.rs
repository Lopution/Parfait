//! FRB FFI surface for `parfait-storage` (all 6 SQLite databases + direct
//! `recommendation.db` -> `parfait-core::recommend` profile synthesis).
//!
//! Exposes paired synchronous (`#[frb(sync)]`, for `FLUTTER_TEST` microtask
//! execution inside `FakeAsync` / `testWidgets`) and `tokio::task::spawn_blocking`
//! async entry points (for non-blocking production disk I/O).

use std::collections::HashSet;
use std::fmt;
use std::path::PathBuf;
use std::sync::Arc;

use flutter_rust_bridge::frb;
use parfait_core::recommend::{MuteFilter, TagFoldTable};
use parfait_storage::{
    migrate_legacy_db_file, ActionStore, DatabaseTarget, FeedStore, HistoryStore, LocalNovelStore,
    ReadRawOutcome, RecommendationStore, StorageDatabase, StorageError, WatchLaterRow,
    WatchLaterStore, RAW_SCHEMA,
};

use crate::api::recommend::{
    RecContentTypeDto, RecImpressionDto, RecMuteFilterDto, RecNegativeSkipEvidenceDto,
    RecTagFoldDto, RecTasteProfileDto,
};
use crate::storage_dispatch::{dispatch_call, StorageHandle};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StorageDbKindDto {
    Actions,
    Feeds,
    WatchLater,
    LocalNovels,
    History,
    Recommendation,
    Raw,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StorageFfiErrorKind {
    Closed,
    DowngradeRefused,
    InvalidArgument,
    CorruptData,
    Sqlite,
    Io,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StorageFfiError {
    pub kind: StorageFfiErrorKind,
    pub message: String,
}

impl fmt::Display for StorageFfiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for StorageFfiError {}

impl From<StorageError> for StorageFfiError {
    fn from(err: StorageError) -> Self {
        let kind = match &err {
            StorageError::Closed { .. } => StorageFfiErrorKind::Closed,
            StorageError::DowngradeRefused { .. } => StorageFfiErrorKind::DowngradeRefused,
            StorageError::InvalidArgument(_) => StorageFfiErrorKind::InvalidArgument,
            StorageError::CorruptData(_) => StorageFfiErrorKind::CorruptData,
            StorageError::Sqlite(_) => StorageFfiErrorKind::Sqlite,
            StorageError::Io(_) => StorageFfiErrorKind::Io,
        };
        Self {
            kind,
            message: err.to_string(),
        }
    }
}

/// Opaque handle owning one `parfait-storage` SQLite store instance.
#[frb(opaque)]
pub struct NativeStorageDb {
    inner: Arc<StorageHandle>,
}

/// Combined output returned directly from `recommendation.db` without
/// marshaling up to 2,000 raw signals across FFI.
#[derive(Debug, Clone, PartialEq)]
pub struct RecDbProfileAndSkipOutputDto {
    pub profile: RecTasteProfileDto,
    pub skip_evidence: RecNegativeSkipEvidenceDto,
    pub impressions: Vec<RecImpressionDto>,
}

/// Outcome discriminator for [`storage_feeds_read_raw_sync`] / [`storage_feeds_read_raw_async`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FeedReadRawOutcomeKindDto {
    Hit,
    Miss,
    Discarded,
}

/// Raw `feed_snapshots` row transferred directly across FRB without an outer JSON envelope.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FeedRawSnapshotDto {
    pub ids_json: String,
    pub entities_json: String,
    pub cursor: Option<String>,
    pub saved_at_ms: i64,
    pub snapshot_version: i64,
}

/// Typed outcome returned by [`storage_feeds_read_raw_sync`] / [`storage_feeds_read_raw_async`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FeedReadRawOutcomeDto {
    pub kind: FeedReadRawOutcomeKindDto,
    pub snapshot: Option<FeedRawSnapshotDto>,
}

/// One `watch_later_entries` row transferred directly across FRB without an
/// outer JSON envelope (`payload_json` stays raw JSON for `DataWorker` decode).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WatchLaterRowDto {
    pub illust_id: i64,
    pub added_at_ms: i64,
    pub payload_json: String,
}

fn open_handle(
    kind: StorageDbKindDto,
    path: Option<String>,
) -> Result<StorageHandle, StorageFfiError> {
    let target = match path {
        Some(p) if !p.is_empty() && p != ":memory:" => DatabaseTarget::File(PathBuf::from(p)),
        _ => DatabaseTarget::InMemory,
    };
    let handle = match kind {
        StorageDbKindDto::Actions => {
            StorageHandle::Actions(Arc::new(ActionStore::open(target, None)))
        }
        StorageDbKindDto::Feeds => StorageHandle::Feeds(Arc::new(FeedStore::open(target))),
        StorageDbKindDto::WatchLater => {
            StorageHandle::WatchLater(Arc::new(WatchLaterStore::open(target)))
        }
        StorageDbKindDto::LocalNovels => {
            StorageHandle::LocalNovels(Arc::new(LocalNovelStore::open(target)))
        }
        StorageDbKindDto::History => StorageHandle::History(Arc::new(HistoryStore::open(target))),
        StorageDbKindDto::Recommendation => {
            StorageHandle::Recommendation(Arc::new(RecommendationStore::open(target)))
        }
        StorageDbKindDto::Raw => {
            StorageHandle::Raw(Arc::new(StorageDatabase::new(target, RAW_SCHEMA)))
        }
    };
    handle.database().ensure_open()?;
    Ok(handle)
}

#[frb(sync)]
pub fn storage_open_sync(
    kind: StorageDbKindDto,
    path: Option<String>,
) -> Result<NativeStorageDb, StorageFfiError> {
    let handle = open_handle(kind, path)?;
    Ok(NativeStorageDb {
        inner: Arc::new(handle),
    })
}

pub async fn storage_open_async(
    kind: StorageDbKindDto,
    path: Option<String>,
) -> Result<NativeStorageDb, StorageFfiError> {
    let handle = tokio::task::spawn_blocking(move || open_handle(kind, path))
        .await
        .map_err(|e| StorageFfiError {
            kind: StorageFfiErrorKind::Io,
            message: format!("storage open worker failed: {e}"),
        })??;
    Ok(NativeStorageDb {
        inner: Arc::new(handle),
    })
}

#[frb(sync)]
pub fn storage_close_sync(db: &NativeStorageDb) {
    db.inner.close();
}

pub async fn storage_close_async(db: &NativeStorageDb) {
    let handle = Arc::clone(&db.inner);
    let _ = tokio::task::spawn_blocking(move || handle.close()).await;
}

#[frb(sync)]
pub fn storage_is_closed_sync(db: &NativeStorageDb) -> bool {
    db.inner.is_closed()
}

#[frb(sync)]
pub fn storage_migrate_legacy_file_sync(
    from_path: String,
    to_path: String,
) -> Result<bool, StorageFfiError> {
    migrate_legacy_db_file(
        PathBuf::from(from_path).as_path(),
        PathBuf::from(to_path).as_path(),
    )
    .map_err(Into::into)
}

pub async fn storage_migrate_legacy_file_async(
    from_path: String,
    to_path: String,
) -> Result<bool, StorageFfiError> {
    tokio::task::spawn_blocking(move || {
        migrate_legacy_db_file(
            PathBuf::from(from_path).as_path(),
            PathBuf::from(to_path).as_path(),
        )
    })
    .await
    .map_err(|e| StorageFfiError {
        kind: StorageFfiErrorKind::Io,
        message: format!("storage migrate worker failed: {e}"),
    })?
    .map_err(Into::into)
}

fn migrate_legacy_actions_inner(
    actions: &StorageHandle,
    legacy_feeds: &StorageHandle,
) -> Result<(), StorageFfiError> {
    let StorageHandle::Actions(action_store) = actions else {
        return Err(StorageFfiError {
            kind: StorageFfiErrorKind::InvalidArgument,
            message: "expected actions database handle".to_owned(),
        });
    };
    let StorageHandle::Feeds(feed_store) = legacy_feeds else {
        return Err(StorageFfiError {
            kind: StorageFfiErrorKind::InvalidArgument,
            message: "expected feeds database handle".to_owned(),
        });
    };
    action_store
        .migrate_legacy_actions(feed_store)
        .map_err(Into::into)
}

#[frb(sync)]
pub fn storage_actions_migrate_legacy_sync(
    actions_db: &NativeStorageDb,
    legacy_feeds_db: &NativeStorageDb,
) -> Result<(), StorageFfiError> {
    migrate_legacy_actions_inner(&actions_db.inner, &legacy_feeds_db.inner)
}

pub async fn storage_actions_migrate_legacy_async(
    actions_db: &NativeStorageDb,
    legacy_feeds_db: &NativeStorageDb,
) -> Result<(), StorageFfiError> {
    let a = Arc::clone(&actions_db.inner);
    let f = Arc::clone(&legacy_feeds_db.inner);
    tokio::task::spawn_blocking(move || migrate_legacy_actions_inner(&a, &f))
        .await
        .map_err(|e| StorageFfiError {
            kind: StorageFfiErrorKind::Io,
            message: format!("legacy action migration worker failed: {e}"),
        })?
}

#[frb(sync)]
pub fn storage_call_sync(
    db: &NativeStorageDb,
    request_json: String,
) -> Result<String, StorageFfiError> {
    dispatch_call(&db.inner, &request_json).map_err(Into::into)
}

pub async fn storage_call_async(
    db: &NativeStorageDb,
    request_json: String,
) -> Result<String, StorageFfiError> {
    let handle = Arc::clone(&db.inner);
    tokio::task::spawn_blocking(move || dispatch_call(&handle, &request_json))
        .await
        .map_err(|e| StorageFfiError {
            kind: StorageFfiErrorKind::Io,
            message: format!("storage worker failed: {e}"),
        })?
        .map_err(Into::into)
}

fn build_profile_from_db_inner(
    handle: &StorageHandle,
    account_id: &str,
    content_type: RecContentTypeDto,
    now_micros: i64,
    tag_fold: Option<RecTagFoldDto>,
    mutes: Option<RecMuteFilterDto>,
) -> Result<RecTasteProfileDto, StorageFfiError> {
    let StorageHandle::Recommendation(store) = handle else {
        return Err(StorageFfiError {
            kind: StorageFfiErrorKind::InvalidArgument,
            message: "expected recommendation database handle".to_owned(),
        });
    };
    let fold = tag_fold.map(TagFoldTable::from);
    let mute_filter = mutes.map(MuteFilter::from);
    store
        .build_profile_from_db(
            account_id,
            content_type.into(),
            now_micros,
            fold.as_ref(),
            mute_filter.as_ref(),
        )
        .map(Into::into)
        .map_err(Into::into)
}

#[frb(sync)]
pub fn storage_rec_build_profile_sync(
    db: &NativeStorageDb,
    account_id: String,
    content_type: RecContentTypeDto,
    now_micros: i64,
    tag_fold: Option<RecTagFoldDto>,
    mutes: Option<RecMuteFilterDto>,
) -> Result<RecTasteProfileDto, StorageFfiError> {
    build_profile_from_db_inner(
        &db.inner,
        &account_id,
        content_type,
        now_micros,
        tag_fold,
        mutes,
    )
}

pub async fn storage_rec_build_profile_async(
    db: &NativeStorageDb,
    account_id: String,
    content_type: RecContentTypeDto,
    now_micros: i64,
    tag_fold: Option<RecTagFoldDto>,
    mutes: Option<RecMuteFilterDto>,
) -> Result<RecTasteProfileDto, StorageFfiError> {
    let handle = Arc::clone(&db.inner);
    tokio::task::spawn_blocking(move || {
        build_profile_from_db_inner(
            &handle,
            &account_id,
            content_type,
            now_micros,
            tag_fold,
            mutes,
        )
    })
    .await
    .map_err(|e| StorageFfiError {
        kind: StorageFfiErrorKind::Io,
        message: format!("recommendation profile worker failed: {e}"),
    })?
}

#[allow(clippy::too_many_arguments)]
fn build_profile_and_skip_from_db_inner(
    handle: &StorageHandle,
    account_id: &str,
    content_type: RecContentTypeDto,
    now_micros: i64,
    impression_window_micros: i64,
    recent_viewed_ids: Vec<i64>,
    tag_fold: Option<RecTagFoldDto>,
    mutes: Option<RecMuteFilterDto>,
) -> Result<RecDbProfileAndSkipOutputDto, StorageFfiError> {
    let StorageHandle::Recommendation(store) = handle else {
        return Err(StorageFfiError {
            kind: StorageFfiErrorKind::InvalidArgument,
            message: "expected recommendation database handle".to_owned(),
        });
    };
    let viewed: HashSet<i64> = recent_viewed_ids.into_iter().collect();
    let fold = tag_fold.map(TagFoldTable::from);
    let mute_filter = mutes.map(MuteFilter::from);
    let (profile, skip, impressions) = store.build_profile_and_skip_from_db(
        account_id,
        content_type.into(),
        now_micros,
        impression_window_micros,
        &viewed,
        fold.as_ref(),
        mute_filter.as_ref(),
    )?;
    Ok(RecDbProfileAndSkipOutputDto {
        profile: profile.into(),
        skip_evidence: skip.into(),
        impressions: impressions
            .into_iter()
            .map(|r| RecImpressionDto {
                work_id: r.work_id,
                show_count: r.show_count,
                author_id: r.author_id,
                tags: r.tags,
            })
            .collect(),
    })
}

#[frb(sync)]
#[allow(clippy::too_many_arguments)]
pub fn storage_rec_build_profile_and_skip_sync(
    db: &NativeStorageDb,
    account_id: String,
    content_type: RecContentTypeDto,
    now_micros: i64,
    impression_window_micros: i64,
    recent_viewed_ids: Vec<i64>,
    tag_fold: Option<RecTagFoldDto>,
    mutes: Option<RecMuteFilterDto>,
) -> Result<RecDbProfileAndSkipOutputDto, StorageFfiError> {
    build_profile_and_skip_from_db_inner(
        &db.inner,
        &account_id,
        content_type,
        now_micros,
        impression_window_micros,
        recent_viewed_ids,
        tag_fold,
        mutes,
    )
}

#[allow(clippy::too_many_arguments)]
pub async fn storage_rec_build_profile_and_skip_async(
    db: &NativeStorageDb,
    account_id: String,
    content_type: RecContentTypeDto,
    now_micros: i64,
    impression_window_micros: i64,
    recent_viewed_ids: Vec<i64>,
    tag_fold: Option<RecTagFoldDto>,
    mutes: Option<RecMuteFilterDto>,
) -> Result<RecDbProfileAndSkipOutputDto, StorageFfiError> {
    let handle = Arc::clone(&db.inner);
    tokio::task::spawn_blocking(move || {
        build_profile_and_skip_from_db_inner(
            &handle,
            &account_id,
            content_type,
            now_micros,
            impression_window_micros,
            recent_viewed_ids,
            tag_fold,
            mutes,
        )
    })
    .await
    .map_err(|e| StorageFfiError {
        kind: StorageFfiErrorKind::Io,
        message: format!("recommendation profile+skip worker failed: {e}"),
    })?
}

fn feeds_read_raw_inner(
    handle: &StorageHandle,
    account_id: &str,
    feed_key: &str,
    now_ms: i64,
    max_age_ms: i64,
) -> Result<FeedReadRawOutcomeDto, StorageFfiError> {
    let StorageHandle::Feeds(store) = handle else {
        return Err(StorageFfiError {
            kind: StorageFfiErrorKind::InvalidArgument,
            message: "expected feeds database handle".to_owned(),
        });
    };
    let outcome = store.read_raw(account_id, feed_key, now_ms, max_age_ms)?;
    Ok(match outcome {
        ReadRawOutcome::Hit(s) => FeedReadRawOutcomeDto {
            kind: FeedReadRawOutcomeKindDto::Hit,
            snapshot: Some(FeedRawSnapshotDto {
                ids_json: s.ids_json,
                entities_json: s.entities_json,
                cursor: s.cursor,
                saved_at_ms: s.saved_at_ms,
                snapshot_version: s.snapshot_version,
            }),
        },
        ReadRawOutcome::Miss => FeedReadRawOutcomeDto {
            kind: FeedReadRawOutcomeKindDto::Miss,
            snapshot: None,
        },
        ReadRawOutcome::Discarded => FeedReadRawOutcomeDto {
            kind: FeedReadRawOutcomeKindDto::Discarded,
            snapshot: None,
        },
    })
}

#[frb(sync)]
pub fn storage_feeds_read_raw_sync(
    db: &NativeStorageDb,
    account_id: String,
    feed_key: String,
    now_ms: i64,
    max_age_ms: i64,
) -> Result<FeedReadRawOutcomeDto, StorageFfiError> {
    feeds_read_raw_inner(&db.inner, &account_id, &feed_key, now_ms, max_age_ms)
}

pub async fn storage_feeds_read_raw_async(
    db: &NativeStorageDb,
    account_id: String,
    feed_key: String,
    now_ms: i64,
    max_age_ms: i64,
) -> Result<FeedReadRawOutcomeDto, StorageFfiError> {
    let handle = Arc::clone(&db.inner);
    tokio::task::spawn_blocking(move || {
        feeds_read_raw_inner(&handle, &account_id, &feed_key, now_ms, max_age_ms)
    })
    .await
    .map_err(|e| StorageFfiError {
        kind: StorageFfiErrorKind::Io,
        message: format!("feeds read worker failed: {e}"),
    })?
}

#[allow(clippy::too_many_arguments)]
fn feeds_write_encoded_inner(
    handle: &StorageHandle,
    account_id: &str,
    feed_key: &str,
    ids_json: &str,
    entities_json: &str,
    cursor: Option<&str>,
    saved_at_ms: i64,
    snapshot_version: i64,
    max_entries_per_account: i64,
) -> Result<(), StorageFfiError> {
    let StorageHandle::Feeds(store) = handle else {
        return Err(StorageFfiError {
            kind: StorageFfiErrorKind::InvalidArgument,
            message: "expected feeds database handle".to_owned(),
        });
    };
    let cap = usize::try_from(max_entries_per_account.max(0)).unwrap_or(usize::MAX);
    store
        .write_encoded(
            account_id,
            feed_key,
            ids_json,
            entities_json,
            cursor,
            saved_at_ms,
            snapshot_version,
            cap,
        )
        .map_err(Into::into)
}

#[frb(sync)]
#[allow(clippy::too_many_arguments)]
pub fn storage_feeds_write_encoded_sync(
    db: &NativeStorageDb,
    account_id: String,
    feed_key: String,
    ids_json: String,
    entities_json: String,
    cursor: Option<String>,
    saved_at_ms: i64,
    snapshot_version: i64,
    max_entries_per_account: i64,
) -> Result<(), StorageFfiError> {
    feeds_write_encoded_inner(
        &db.inner,
        &account_id,
        &feed_key,
        &ids_json,
        &entities_json,
        cursor.as_deref(),
        saved_at_ms,
        snapshot_version,
        max_entries_per_account,
    )
}

#[allow(clippy::too_many_arguments)]
pub async fn storage_feeds_write_encoded_async(
    db: &NativeStorageDb,
    account_id: String,
    feed_key: String,
    ids_json: String,
    entities_json: String,
    cursor: Option<String>,
    saved_at_ms: i64,
    snapshot_version: i64,
    max_entries_per_account: i64,
) -> Result<(), StorageFfiError> {
    let handle = Arc::clone(&db.inner);
    tokio::task::spawn_blocking(move || {
        feeds_write_encoded_inner(
            &handle,
            &account_id,
            &feed_key,
            &ids_json,
            &entities_json,
            cursor.as_deref(),
            saved_at_ms,
            snapshot_version,
            max_entries_per_account,
        )
    })
    .await
    .map_err(|e| StorageFfiError {
        kind: StorageFfiErrorKind::Io,
        message: format!("feeds write worker failed: {e}"),
    })?
}

fn rec_read_seed_cache_json_inner(
    handle: &StorageHandle,
    account_id: &str,
    seed_work_id: i64,
    now_micros: i64,
) -> Result<Option<String>, StorageFfiError> {
    let StorageHandle::Recommendation(store) = handle else {
        return Err(StorageFfiError {
            kind: StorageFfiErrorKind::InvalidArgument,
            message: "expected recommendation database handle".to_owned(),
        });
    };
    store
        .read_seed_cache_json(account_id, seed_work_id, now_micros)
        .map_err(Into::into)
}

#[frb(sync)]
pub fn storage_rec_read_seed_cache_json_sync(
    db: &NativeStorageDb,
    account_id: String,
    seed_work_id: i64,
    now_micros: i64,
) -> Result<Option<String>, StorageFfiError> {
    rec_read_seed_cache_json_inner(&db.inner, &account_id, seed_work_id, now_micros)
}

pub async fn storage_rec_read_seed_cache_json_async(
    db: &NativeStorageDb,
    account_id: String,
    seed_work_id: i64,
    now_micros: i64,
) -> Result<Option<String>, StorageFfiError> {
    let handle = Arc::clone(&db.inner);
    tokio::task::spawn_blocking(move || {
        rec_read_seed_cache_json_inner(&handle, &account_id, seed_work_id, now_micros)
    })
    .await
    .map_err(|e| StorageFfiError {
        kind: StorageFfiErrorKind::Io,
        message: format!("recommendation seed cache read worker failed: {e}"),
    })?
}

fn rec_write_seed_cache_json_inner(
    handle: &StorageHandle,
    account_id: &str,
    seed_work_id: i64,
    payload_json: &str,
    now_micros: i64,
) -> Result<(), StorageFfiError> {
    let StorageHandle::Recommendation(store) = handle else {
        return Err(StorageFfiError {
            kind: StorageFfiErrorKind::InvalidArgument,
            message: "expected recommendation database handle".to_owned(),
        });
    };
    store
        .write_seed_cache_json(account_id, seed_work_id, payload_json, now_micros)
        .map_err(Into::into)
}

#[frb(sync)]
pub fn storage_rec_write_seed_cache_json_sync(
    db: &NativeStorageDb,
    account_id: String,
    seed_work_id: i64,
    payload_json: String,
    now_micros: i64,
) -> Result<(), StorageFfiError> {
    rec_write_seed_cache_json_inner(
        &db.inner,
        &account_id,
        seed_work_id,
        &payload_json,
        now_micros,
    )
}

pub async fn storage_rec_write_seed_cache_json_async(
    db: &NativeStorageDb,
    account_id: String,
    seed_work_id: i64,
    payload_json: String,
    now_micros: i64,
) -> Result<(), StorageFfiError> {
    let handle = Arc::clone(&db.inner);
    tokio::task::spawn_blocking(move || {
        rec_write_seed_cache_json_inner(
            &handle,
            &account_id,
            seed_work_id,
            &payload_json,
            now_micros,
        )
    })
    .await
    .map_err(|e| StorageFfiError {
        kind: StorageFfiErrorKind::Io,
        message: format!("recommendation seed cache write worker failed: {e}"),
    })?
}

fn watch_later_list_inner(
    handle: &StorageHandle,
    account_id: &str,
) -> Result<Vec<WatchLaterRowDto>, StorageFfiError> {
    let StorageHandle::WatchLater(store) = handle else {
        return Err(StorageFfiError {
            kind: StorageFfiErrorKind::InvalidArgument,
            message: "expected watch-later database handle".to_owned(),
        });
    };
    let rows = store.list(account_id)?;
    Ok(rows
        .into_iter()
        .map(|row| WatchLaterRowDto {
            illust_id: row.illust_id,
            added_at_ms: row.added_at_ms,
            payload_json: row.payload_json,
        })
        .collect())
}

#[frb(sync)]
pub fn storage_watch_later_list_sync(
    db: &NativeStorageDb,
    account_id: String,
) -> Result<Vec<WatchLaterRowDto>, StorageFfiError> {
    watch_later_list_inner(&db.inner, &account_id)
}

pub async fn storage_watch_later_list_async(
    db: &NativeStorageDb,
    account_id: String,
) -> Result<Vec<WatchLaterRowDto>, StorageFfiError> {
    let handle = Arc::clone(&db.inner);
    tokio::task::spawn_blocking(move || watch_later_list_inner(&handle, &account_id))
        .await
        .map_err(|e| StorageFfiError {
            kind: StorageFfiErrorKind::Io,
            message: format!("watch-later list worker failed: {e}"),
        })?
}

fn watch_later_add_inner(
    handle: &StorageHandle,
    account_id: &str,
    illust_id: i64,
    added_at_ms: i64,
    payload_json: &str,
) -> Result<(), StorageFfiError> {
    let StorageHandle::WatchLater(store) = handle else {
        return Err(StorageFfiError {
            kind: StorageFfiErrorKind::InvalidArgument,
            message: "expected watch-later database handle".to_owned(),
        });
    };
    store
        .add(account_id, illust_id, added_at_ms, payload_json)
        .map_err(Into::into)
}

#[frb(sync)]
pub fn storage_watch_later_add_sync(
    db: &NativeStorageDb,
    account_id: String,
    illust_id: i64,
    added_at_ms: i64,
    payload_json: String,
) -> Result<(), StorageFfiError> {
    watch_later_add_inner(
        &db.inner,
        &account_id,
        illust_id,
        added_at_ms,
        &payload_json,
    )
}

pub async fn storage_watch_later_add_async(
    db: &NativeStorageDb,
    account_id: String,
    illust_id: i64,
    added_at_ms: i64,
    payload_json: String,
) -> Result<(), StorageFfiError> {
    let handle = Arc::clone(&db.inner);
    tokio::task::spawn_blocking(move || {
        watch_later_add_inner(&handle, &account_id, illust_id, added_at_ms, &payload_json)
    })
    .await
    .map_err(|e| StorageFfiError {
        kind: StorageFfiErrorKind::Io,
        message: format!("watch-later add worker failed: {e}"),
    })?
}

fn watch_later_restore_all_inner(
    handle: &StorageHandle,
    account_id: &str,
    entries: Vec<WatchLaterRowDto>,
) -> Result<(), StorageFfiError> {
    let StorageHandle::WatchLater(store) = handle else {
        return Err(StorageFfiError {
            kind: StorageFfiErrorKind::InvalidArgument,
            message: "expected watch-later database handle".to_owned(),
        });
    };
    let rows: Vec<WatchLaterRow> = entries
        .into_iter()
        .map(|entry| WatchLaterRow {
            illust_id: entry.illust_id,
            added_at_ms: entry.added_at_ms,
            payload_json: entry.payload_json,
        })
        .collect();
    store.restore_all(account_id, &rows).map_err(Into::into)
}

#[frb(sync)]
pub fn storage_watch_later_restore_all_sync(
    db: &NativeStorageDb,
    account_id: String,
    entries: Vec<WatchLaterRowDto>,
) -> Result<(), StorageFfiError> {
    watch_later_restore_all_inner(&db.inner, &account_id, entries)
}

pub async fn storage_watch_later_restore_all_async(
    db: &NativeStorageDb,
    account_id: String,
    entries: Vec<WatchLaterRowDto>,
) -> Result<(), StorageFfiError> {
    let handle = Arc::clone(&db.inner);
    tokio::task::spawn_blocking(move || {
        watch_later_restore_all_inner(&handle, &account_id, entries)
    })
    .await
    .map_err(|e| StorageFfiError {
        kind: StorageFfiErrorKind::Io,
        message: format!("watch-later restore worker failed: {e}"),
    })?
}
