//! Strongly-typed command dispatcher bridging `api/storage.rs` to all 6
//! `parfait-storage` stores without multiplying FRB codegen boilerplate.

use std::collections::HashMap;
use std::sync::Arc;

use parfait_core::recommend::{
    ImpressionRecord, ProfileSuppression, ProfileSuppressionKind, RecommendationContentType,
    RecommendationSignal, RecommendationSignalKind, SoftDislikeEntry, SoftDislikeTargetKind,
    TagFoldTable, WorkSubtype,
};
use parfait_storage::{
    ActionDraft, ActionStatus, ActionStore, FeedStore, HistoryContentType, HistoryCursor,
    HistoryRecord, HistorySnapshot, HistoryStore, ImpressionEntityInput, LocalNovelRow,
    LocalNovelStore, NewLocalNovel, PixivHistoryOutboxEntry, RawFeedSnapshot, ReadRawOutcome,
    RecommendationBackupData, RecommendationStore, SoftDislikeUndoToken, SoftDislikeWorkInput,
    StorageDatabase, StorageError, StorageResult, StoredAction, UpdatePixivNovel, WatchLaterRow,
    WatchLaterStore,
};
use serde::{Deserialize, Serialize};

pub(crate) enum StorageHandle {
    Actions(Arc<ActionStore>),
    Feeds(Arc<FeedStore>),
    WatchLater(Arc<WatchLaterStore>),
    LocalNovels(Arc<LocalNovelStore>),
    History(Arc<HistoryStore>),
    Recommendation(Arc<RecommendationStore>),
    Raw(Arc<StorageDatabase>),
}

impl StorageHandle {
    pub(crate) fn database(&self) -> &StorageDatabase {
        match self {
            Self::Actions(s) => s.database(),
            Self::Feeds(s) => s.database(),
            Self::WatchLater(s) => s.database(),
            Self::LocalNovels(s) => s.database(),
            Self::History(s) => s.database(),
            Self::Recommendation(s) => s.database(),
            Self::Raw(db) => db,
        }
    }

    pub(crate) fn close(&self) {
        self.database().close();
    }

    pub(crate) fn is_closed(&self) -> bool {
        self.database().is_closed()
    }
}

#[inline]
fn to_usize(v: i64) -> usize {
    usize::try_from(v.max(0)).unwrap_or(usize::MAX)
}

fn json_ok<T: Serialize>(value: &T) -> StorageResult<String> {
    serde_json::to_string(value).map_err(|e| StorageError::CorruptData(e.to_string()))
}

fn wrong_handle(expected: &str) -> StorageError {
    StorageError::InvalidArgument(format!("operation requires {expected} database handle"))
}

fn parse_history_content_type(raw: &str) -> StorageResult<HistoryContentType> {
    HistoryContentType::from_storage(raw)
}

fn parse_rec_content_type(raw: &str) -> StorageResult<RecommendationContentType> {
    RecommendationContentType::from_storage(raw)
        .ok_or_else(|| StorageError::InvalidArgument(format!("unknown content_type: {raw}")))
}

fn parse_rec_signal_kind(raw: &str) -> StorageResult<RecommendationSignalKind> {
    RecommendationSignalKind::from_storage(raw)
        .ok_or_else(|| StorageError::InvalidArgument(format!("unknown signal_kind: {raw}")))
}

fn parse_soft_dislike_kind(raw: &str) -> StorageResult<SoftDislikeTargetKind> {
    SoftDislikeTargetKind::from_storage(raw)
        .ok_or_else(|| StorageError::InvalidArgument(format!("unknown target_kind: {raw}")))
}

fn parse_suppression_kind(raw: &str) -> StorageResult<ProfileSuppressionKind> {
    ProfileSuppressionKind::from_storage(raw)
        .ok_or_else(|| StorageError::InvalidArgument(format!("unknown target_kind: {raw}")))
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
enum StorageOp {
    // Diagnostic / test hooks (shared by all DB kinds)
    RawExecBatch {
        sql: String,
    },
    RawExecParams {
        sql: String,
        params_json: Option<String>,
    },
    RawQuery {
        sql: String,
        params_json: Option<String>,
    },

    // actions.db
    ActionsEnqueue {
        owner: String,
        action_type: String,
        dedupe_key: String,
        payload: String,
        status: String,
        attempt: i64,
        next_attempt_at_ms: Option<i64>,
        created_at_ms: i64,
    },
    ActionsNextReady {
        owner: String,
        now_ms: i64,
    },
    ActionsMarkRunning {
        id: i64,
    },
    ActionsMarkPending {
        id: i64,
        attempt: Option<i64>,
        next_attempt_at_ms: Option<i64>,
    },
    ActionsMarkFailed {
        id: i64,
    },
    ActionsDelete {
        id: i64,
    },
    ActionsDeletePending {
        owner: String,
        dedupe_key: String,
    },
    ActionsRecoverInterrupted,
    ActionsNextPendingAt {
        owner: String,
    },
    ActionsListFor {
        owner: String,
    },
    ActionsCountPending {
        owner: String,
    },
    ActionsClearNonRunning {
        owner: String,
    },
    ActionsClearAccount {
        owner: String,
    },

    // feeds.db
    FeedsReadRaw {
        account_id: String,
        feed_key: String,
        now_ms: i64,
        max_age_ms: i64,
    },
    FeedsDiscardCorrupt {
        account_id: String,
        feed_key: String,
    },
    FeedsWriteEncoded {
        account_id: String,
        feed_key: String,
        ids_json: String,
        entities_json: String,
        cursor: Option<String>,
        saved_at_ms: i64,
        snapshot_version: i64,
        max_entries_per_account: i64,
    },
    FeedsClearAccount {
        account_id: String,
    },

    // watchlater.db
    WatchLaterList {
        account_id: String,
    },
    WatchLaterAdd {
        account_id: String,
        illust_id: i64,
        added_at_ms: i64,
        payload_json: String,
    },
    WatchLaterRestoreAll {
        account_id: String,
        entries: Vec<WatchLaterWire>,
    },
    WatchLaterRemoveAll {
        account_id: String,
        illust_ids: Vec<i64>,
    },
    WatchLaterClear {
        account_id: String,
    },

    // local_novels.db
    LocalNovelsList,
    LocalNovelsGet {
        id: i64,
    },
    LocalNovelsFindByPixivNovelId {
        pixiv_novel_id: i64,
    },
    LocalNovelsFindByPixivSeriesOnly {
        pixiv_series_id: i64,
    },
    LocalNovelsInsert {
        title: String,
        author: Option<String>,
        path: String,
        char_count: i64,
        imported_at_ms: i64,
        read_offset: Option<i64>,
        encoding: Option<String>,
        pixiv_novel_id: Option<i64>,
        pixiv_series_id: Option<i64>,
        pixiv_series_title: Option<String>,
    },
    LocalNovelsUpdatePixiv {
        id: i64,
        title: String,
        author: Option<String>,
        char_count: i64,
        imported_at_ms: i64,
        read_offset: Option<i64>,
        encoding: Option<String>,
        pixiv_novel_id: Option<i64>,
        pixiv_series_id: Option<i64>,
        pixiv_series_title: Option<String>,
    },
    LocalNovelsDelete {
        id: i64,
    },
    LocalNovelsUpdateReadOffset {
        id: i64,
        offset: i64,
    },

    // history.db
    HistoryUpsert {
        record: HistoryRecordWire,
    },
    HistoryPage {
        account_id: String,
        content_type: Option<String>,
        query: Option<String>,
        after_viewed_at_micros: Option<i64>,
        after_row_id: Option<i64>,
        limit: i64,
    },
    HistoryAll {
        account_id: String,
    },
    HistoryFind {
        account_id: String,
        content_type: String,
        content_id: i64,
    },
    HistoryCount {
        account_id: String,
        content_type: Option<String>,
    },
    HistoryDelete {
        account_id: String,
        content_type: String,
        content_id: i64,
    },
    HistoryDeleteAll {
        account_id: String,
        keys: Vec<HistoryKeyWire>,
    },
    HistoryMergeAll {
        account_id: String,
        records: Vec<HistoryRecordWire>,
    },
    HistoryClear {
        account_id: String,
    },
    HistoryReplaceAll {
        account_id: String,
        records: Vec<HistoryRecordWire>,
    },
    HistoryClearOutbox {
        account_id: String,
    },
    HistoryCommitView {
        record: HistoryRecordWire,
        write_local: bool,
        enqueue_pixiv: bool,
        unsubmitted_pixiv_duration_ms: i64,
    },
    HistoryRecentContentIds {
        account_id: String,
        content_type: String,
        since_micros: i64,
    },
    HistoryPendingOutbox {
        account_id: String,
        now_micros: i64,
        limit: i64,
    },
    HistoryDeleteOutboxCas {
        entry: OutboxWire,
    },
    HistoryRecordOutboxFailure {
        account_id: String,
        content_type: String,
        content_id: i64,
        attempts: i64,
        next_attempt_at_micros: i64,
    },
    HistoryOutboxHint {
        account_id: String,
    },

    // recommendation.db
    RecRecordSignal {
        signal: RecSignalWire,
    },
    RecRecordSignalsBatch {
        signals: Vec<RecSignalWire>,
    },
    RecRemoveSignalsForWork {
        account_id: String,
        content_type: String,
        work_id: i64,
        signal_kinds: Vec<String>,
    },
    RecRemoveSignalsForWorks {
        account_id: String,
        content_type: String,
        work_ids: Vec<i64>,
        signal_kind: String,
    },
    RecRemoveSignalsByKind {
        account_id: String,
        content_type: String,
        signal_kind: String,
    },
    RecLoadRecentSignals {
        account_id: String,
        content_type: String,
        limit: i64,
    },
    RecAddSoftDislikeForWork {
        account_id: String,
        work_id: i64,
        title: String,
        author_id: i64,
        author_name: String,
        tags: Vec<String>,
        content_type: String,
        now_micros: i64,
        translated_to_canonical: Option<HashMap<String, String>>,
        canonical_display: Option<HashMap<String, String>>,
    },
    RecUndoSoftDislike {
        token: SoftDislikeUndoTokenWire,
    },
    RecRemoveSoftDislike {
        account_id: String,
        target_kind: String,
        target_key: String,
        content_type: String,
    },
    RecUpsertSoftDislike {
        account_id: String,
        entry: SoftDislikeWire,
    },
    RecLoadSoftDislikes {
        account_id: String,
        content_type: Option<String>,
    },
    RecLoadDislikedWorkIds {
        account_id: String,
        content_type: String,
        now_micros: i64,
    },
    RecAddSuppression {
        account_id: String,
        item: SuppressionWire,
    },
    RecRemoveSuppression {
        account_id: String,
        target_kind: String,
        target_key: String,
        content_type: String,
    },
    RecLoadSuppressions {
        account_id: String,
        content_type: Option<String>,
    },
    RecRecordEntityImpressions {
        account_id: String,
        entities: Vec<ImpressionEntityWire>,
        content_type: String,
        now_micros: i64,
    },
    RecRecordImpressions {
        account_id: String,
        work_ids: Vec<i64>,
        content_type: String,
        now_micros: i64,
    },
    RecLoadRecentImpressionDetails {
        account_id: String,
        content_type: String,
        cutoff_micros: i64,
    },
    RecReadSeedCacheJson {
        account_id: String,
        seed_work_id: i64,
        now_micros: i64,
    },
    RecWriteSeedCacheJson {
        account_id: String,
        seed_work_id: i64,
        payload_json: String,
        now_micros: i64,
    },
    RecReadAccountMeta {
        account_id: String,
    },
    RecMarkBookmarkWarmup {
        account_id: String,
        now_micros: i64,
    },
    RecClearEphemeralCaches {
        account_id: String,
    },
    RecClearAccountData {
        account_id: String,
        now_micros: i64,
    },
    RecRebuildSignalsFromSources {
        account_id: String,
        rebuilt: Vec<RecSignalWire>,
        now_micros: i64,
    },
    RecExportBackup {
        account_id: String,
    },
    RecMergeBackup {
        account_id: String,
        data: RecBackupWire,
    },
    RecReplaceBackup {
        account_id: String,
        data: RecBackupWire,
    },
}

#[derive(Serialize)]
struct ActionRowWire {
    id: i64,
    owner: String,
    action_type: String,
    dedupe_key: String,
    payload: String,
    status: &'static str,
    attempt: i64,
    next_attempt_at_ms: Option<i64>,
    created_at_ms: i64,
}

impl From<StoredAction> for ActionRowWire {
    fn from(a: StoredAction) -> Self {
        Self {
            id: a.id,
            owner: a.owner,
            action_type: a.action_type,
            dedupe_key: a.dedupe_key,
            payload: a.payload,
            status: a.status.as_str(),
            attempt: a.attempt,
            next_attempt_at_ms: a.next_attempt_at_ms,
            created_at_ms: a.created_at_ms,
        }
    }
}

#[derive(Serialize)]
struct FeedRawWire {
    ids_json: String,
    entities_json: String,
    cursor: Option<String>,
    saved_at_ms: i64,
    snapshot_version: i64,
}

impl From<RawFeedSnapshot> for FeedRawWire {
    fn from(s: RawFeedSnapshot) -> Self {
        Self {
            ids_json: s.ids_json,
            entities_json: s.entities_json,
            cursor: s.cursor,
            saved_at_ms: s.saved_at_ms,
            snapshot_version: s.snapshot_version,
        }
    }
}

#[derive(Serialize, Deserialize)]
struct WatchLaterWire {
    illust_id: i64,
    added_at_ms: i64,
    payload_json: String,
}

impl From<WatchLaterRow> for WatchLaterWire {
    fn from(r: WatchLaterRow) -> Self {
        Self {
            illust_id: r.illust_id,
            added_at_ms: r.added_at_ms,
            payload_json: r.payload_json,
        }
    }
}

impl From<WatchLaterWire> for WatchLaterRow {
    fn from(w: WatchLaterWire) -> Self {
        Self {
            illust_id: w.illust_id,
            added_at_ms: w.added_at_ms,
            payload_json: w.payload_json,
        }
    }
}

#[derive(Serialize)]
struct LocalNovelWire {
    id: i64,
    title: String,
    author: Option<String>,
    path: String,
    char_count: i64,
    imported_at_ms: i64,
    read_offset: Option<i64>,
    encoding: Option<String>,
    pixiv_novel_id: Option<i64>,
    pixiv_series_id: Option<i64>,
    pixiv_series_title: Option<String>,
}

impl From<LocalNovelRow> for LocalNovelWire {
    fn from(r: LocalNovelRow) -> Self {
        Self {
            id: r.id,
            title: r.title,
            author: r.author,
            path: r.path,
            char_count: r.char_count,
            imported_at_ms: r.imported_at_ms,
            read_offset: r.read_offset,
            encoding: r.encoding,
            pixiv_novel_id: r.pixiv_novel_id,
            pixiv_series_id: r.pixiv_series_id,
            pixiv_series_title: r.pixiv_series_title,
        }
    }
}

#[derive(Deserialize)]
struct HistoryKeyWire {
    content_type: String,
    content_id: i64,
}

#[derive(Serialize, Deserialize)]
struct HistoryRecordWire {
    row_id: Option<i64>,
    account_id: String,
    content_type: String,
    content_id: i64,
    last_viewed_at_micros: i64,
    title: String,
    author_name: String,
    author_id: Option<i64>,
    cover_url: Option<String>,
    content_version: Option<String>,
    anchor_paragraph_id: Option<String>,
    anchor_offset: Option<i64>,
    visible_duration_ms: i64,
    snapshot_version: i64,
    tags_text: Option<String>,
}

impl From<HistoryRecord> for HistoryRecordWire {
    fn from(r: HistoryRecord) -> Self {
        Self {
            row_id: r.row_id,
            account_id: r.account_id,
            content_type: r.content_type.as_str().to_owned(),
            content_id: r.content_id,
            last_viewed_at_micros: r.last_viewed_at_micros,
            title: r.snapshot.title,
            author_name: r.snapshot.author_name,
            author_id: r.snapshot.author_id,
            cover_url: r.snapshot.cover_url,
            content_version: r.snapshot.content_version,
            anchor_paragraph_id: r.snapshot.anchor_paragraph_id,
            anchor_offset: r.snapshot.anchor_offset,
            visible_duration_ms: r.visible_duration_ms,
            snapshot_version: r.snapshot_version,
            tags_text: r.snapshot.tags_text,
        }
    }
}

impl TryFrom<HistoryRecordWire> for HistoryRecord {
    type Error = StorageError;
    fn try_from(w: HistoryRecordWire) -> StorageResult<Self> {
        Ok(Self {
            row_id: w.row_id,
            account_id: w.account_id,
            content_type: parse_history_content_type(&w.content_type)?,
            content_id: w.content_id,
            last_viewed_at_micros: w.last_viewed_at_micros,
            snapshot: HistorySnapshot {
                title: w.title,
                author_name: w.author_name,
                author_id: w.author_id,
                cover_url: w.cover_url,
                content_version: w.content_version,
                anchor_paragraph_id: w.anchor_paragraph_id,
                anchor_offset: w.anchor_offset,
                tags_text: w.tags_text,
            },
            visible_duration_ms: w.visible_duration_ms,
            snapshot_version: w.snapshot_version,
        })
    }
}

#[derive(Serialize, Deserialize)]
struct OutboxWire {
    account_id: String,
    content_type: String,
    content_id: i64,
    duration_ms: i64,
    last_viewed_at_micros: i64,
    attempts: i64,
    next_attempt_at_micros: Option<i64>,
}

impl From<PixivHistoryOutboxEntry> for OutboxWire {
    fn from(e: PixivHistoryOutboxEntry) -> Self {
        Self {
            account_id: e.account_id,
            content_type: e.content_type.as_str().to_owned(),
            content_id: e.content_id,
            duration_ms: e.duration_ms,
            last_viewed_at_micros: e.last_viewed_at_micros,
            attempts: e.attempts,
            next_attempt_at_micros: e.next_attempt_at_micros,
        }
    }
}

impl TryFrom<OutboxWire> for PixivHistoryOutboxEntry {
    type Error = StorageError;
    fn try_from(w: OutboxWire) -> StorageResult<Self> {
        Ok(Self {
            account_id: w.account_id,
            content_type: parse_history_content_type(&w.content_type)?,
            content_id: w.content_id,
            duration_ms: w.duration_ms,
            last_viewed_at_micros: w.last_viewed_at_micros,
            attempts: w.attempts,
            next_attempt_at_micros: w.next_attempt_at_micros,
        })
    }
}

#[derive(Serialize, Deserialize)]
struct RecSignalWire {
    account_id: String,
    content_type: String,
    work_subtype: String,
    work_id: i64,
    author_id: i64,
    author_name: String,
    signal_kind: String,
    weight: f64,
    tags: Vec<String>,
    occurred_at_micros: i64,
}

impl From<RecommendationSignal> for RecSignalWire {
    fn from(s: RecommendationSignal) -> Self {
        Self {
            account_id: s.account_id,
            content_type: s.content_type.as_str().to_owned(),
            work_subtype: s.work_subtype.as_str().to_owned(),
            work_id: s.work_id,
            author_id: s.author_id,
            author_name: s.author_name,
            signal_kind: s.signal_kind.as_str().to_owned(),
            weight: s.weight,
            tags: s.tags,
            occurred_at_micros: s.occurred_at_micros,
        }
    }
}

impl TryFrom<RecSignalWire> for RecommendationSignal {
    type Error = StorageError;
    fn try_from(w: RecSignalWire) -> StorageResult<Self> {
        Ok(Self {
            account_id: w.account_id,
            content_type: parse_rec_content_type(&w.content_type)?,
            work_subtype: WorkSubtype::from_storage(&w.work_subtype),
            work_id: w.work_id,
            author_id: w.author_id,
            author_name: w.author_name,
            signal_kind: parse_rec_signal_kind(&w.signal_kind)?,
            weight: w.weight,
            tags: w.tags,
            occurred_at_micros: w.occurred_at_micros,
        })
    }
}

#[derive(Serialize, Deserialize)]
struct SoftDislikeWire {
    content_type: String,
    target_kind: String,
    target_key: String,
    display_label: String,
    penalty: f64,
    created_at_micros: i64,
}

impl From<SoftDislikeEntry> for SoftDislikeWire {
    fn from(e: SoftDislikeEntry) -> Self {
        Self {
            content_type: e.content_type.as_str().to_owned(),
            target_kind: e.target_kind.as_str().to_owned(),
            target_key: e.target_key,
            display_label: e.display_label,
            penalty: e.penalty,
            created_at_micros: e.created_at_micros,
        }
    }
}

impl TryFrom<SoftDislikeWire> for SoftDislikeEntry {
    type Error = StorageError;
    fn try_from(w: SoftDislikeWire) -> StorageResult<Self> {
        Ok(Self {
            content_type: parse_rec_content_type(&w.content_type)?,
            target_kind: parse_soft_dislike_kind(&w.target_kind)?,
            target_key: w.target_key,
            display_label: w.display_label,
            penalty: w.penalty,
            created_at_micros: w.created_at_micros,
        })
    }
}

#[derive(Serialize, Deserialize)]
struct SoftDislikeUndoTokenWire {
    account_id: String,
    content_type: String,
    touched_keys: Vec<(String, String)>,
    previous_rows: Vec<SoftDislikeWire>,
}

impl From<SoftDislikeUndoToken> for SoftDislikeUndoTokenWire {
    fn from(t: SoftDislikeUndoToken) -> Self {
        Self {
            account_id: t.account_id,
            content_type: t.content_type.as_str().to_owned(),
            touched_keys: t
                .touched_keys
                .into_iter()
                .map(|(k, v)| (k.as_str().to_owned(), v))
                .collect(),
            previous_rows: t.previous_rows.into_iter().map(Into::into).collect(),
        }
    }
}

impl TryFrom<SoftDislikeUndoTokenWire> for SoftDislikeUndoToken {
    type Error = StorageError;
    fn try_from(w: SoftDislikeUndoTokenWire) -> StorageResult<Self> {
        let mut touched_keys = Vec::with_capacity(w.touched_keys.len());
        for (k, v) in w.touched_keys {
            touched_keys.push((parse_soft_dislike_kind(&k)?, v));
        }
        let mut previous_rows = Vec::with_capacity(w.previous_rows.len());
        for row in w.previous_rows {
            previous_rows.push(row.try_into()?);
        }
        Ok(Self {
            account_id: w.account_id,
            content_type: parse_rec_content_type(&w.content_type)?,
            touched_keys,
            previous_rows,
        })
    }
}

#[derive(Serialize, Deserialize)]
struct SuppressionWire {
    content_type: String,
    target_kind: String,
    target_key: String,
    display_label: String,
    created_at_micros: i64,
}

impl From<ProfileSuppression> for SuppressionWire {
    fn from(s: ProfileSuppression) -> Self {
        Self {
            content_type: s.content_type.as_str().to_owned(),
            target_kind: s.target_kind.as_str().to_owned(),
            target_key: s.target_key,
            display_label: s.display_label,
            created_at_micros: s.created_at_micros,
        }
    }
}

impl TryFrom<SuppressionWire> for ProfileSuppression {
    type Error = StorageError;
    fn try_from(w: SuppressionWire) -> StorageResult<Self> {
        Ok(Self {
            content_type: parse_rec_content_type(&w.content_type)?,
            target_kind: parse_suppression_kind(&w.target_kind)?,
            target_key: w.target_key,
            display_label: w.display_label,
            created_at_micros: w.created_at_micros,
        })
    }
}

#[derive(Deserialize)]
struct ImpressionEntityWire {
    work_id: i64,
    author_id: i64,
    tags: Vec<String>,
}

#[derive(Serialize)]
struct ImpressionWire {
    work_id: i64,
    show_count: i64,
    author_id: i64,
    tags: Vec<String>,
}

impl From<ImpressionRecord> for ImpressionWire {
    fn from(r: ImpressionRecord) -> Self {
        Self {
            work_id: r.work_id,
            show_count: r.show_count,
            author_id: r.author_id,
            tags: r.tags,
        }
    }
}

#[derive(Serialize, Deserialize)]
struct RecBackupWire {
    soft_dislikes: Vec<SoftDislikeWire>,
    suppressions: Vec<SuppressionWire>,
}

impl From<RecommendationBackupData> for RecBackupWire {
    fn from(b: RecommendationBackupData) -> Self {
        Self {
            soft_dislikes: b.soft_dislikes.into_iter().map(Into::into).collect(),
            suppressions: b.suppressions.into_iter().map(Into::into).collect(),
        }
    }
}

impl TryFrom<RecBackupWire> for RecommendationBackupData {
    type Error = StorageError;
    fn try_from(w: RecBackupWire) -> StorageResult<Self> {
        let mut soft_dislikes = Vec::with_capacity(w.soft_dislikes.len());
        for item in w.soft_dislikes {
            soft_dislikes.push(item.try_into()?);
        }
        let mut suppressions = Vec::with_capacity(w.suppressions.len());
        for item in w.suppressions {
            suppressions.push(item.try_into()?);
        }
        Ok(Self {
            soft_dislikes,
            suppressions,
        })
    }
}

pub(crate) fn dispatch_call(handle: &StorageHandle, request_json: &str) -> StorageResult<String> {
    let op: StorageOp = serde_json::from_str(request_json)
        .map_err(|e| StorageError::InvalidArgument(format!("invalid storage op: {e}")))?;

    match op {
        StorageOp::RawExecBatch { sql } => {
            handle.database().raw_exec_batch(&sql)?;
            Ok("null".to_owned())
        }
        StorageOp::RawExecParams { sql, params_json } => {
            let rowid = handle
                .database()
                .raw_exec_params(&sql, params_json.as_deref())?;
            json_ok(&serde_json::json!({ "rowid": rowid }))
        }
        StorageOp::RawQuery { sql, params_json } => handle
            .database()
            .raw_query_json(&sql, params_json.as_deref()),

        // --- actions.db ---
        StorageOp::ActionsEnqueue {
            owner,
            action_type,
            dedupe_key,
            payload,
            status,
            attempt,
            next_attempt_at_ms,
            created_at_ms,
        } => {
            let StorageHandle::Actions(store) = handle else {
                return Err(wrong_handle("actions"));
            };
            let id = store.enqueue(&ActionDraft {
                owner,
                action_type,
                dedupe_key,
                payload,
                status: ActionStatus::from_db(&status)?,
                attempt,
                next_attempt_at_ms,
                created_at_ms,
            })?;
            json_ok(&id)
        }
        StorageOp::ActionsNextReady { owner, now_ms } => {
            let StorageHandle::Actions(store) = handle else {
                return Err(wrong_handle("actions"));
            };
            let row = store.next_ready(&owner, now_ms)?.map(ActionRowWire::from);
            json_ok(&row)
        }
        StorageOp::ActionsMarkRunning { id } => {
            let StorageHandle::Actions(store) = handle else {
                return Err(wrong_handle("actions"));
            };
            json_ok(&store.mark_running(id)?)
        }
        StorageOp::ActionsMarkPending {
            id,
            attempt,
            next_attempt_at_ms,
        } => {
            let StorageHandle::Actions(store) = handle else {
                return Err(wrong_handle("actions"));
            };
            store.mark_pending(id, attempt, next_attempt_at_ms)?;
            Ok("null".to_owned())
        }
        StorageOp::ActionsMarkFailed { id } => {
            let StorageHandle::Actions(store) = handle else {
                return Err(wrong_handle("actions"));
            };
            store.mark_failed(id)?;
            Ok("null".to_owned())
        }
        StorageOp::ActionsDelete { id } => {
            let StorageHandle::Actions(store) = handle else {
                return Err(wrong_handle("actions"));
            };
            store.delete(id)?;
            Ok("null".to_owned())
        }
        StorageOp::ActionsDeletePending { owner, dedupe_key } => {
            let StorageHandle::Actions(store) = handle else {
                return Err(wrong_handle("actions"));
            };
            json_ok(&store.delete_pending(&owner, &dedupe_key)?)
        }
        StorageOp::ActionsRecoverInterrupted => {
            let StorageHandle::Actions(store) = handle else {
                return Err(wrong_handle("actions"));
            };
            let res = store.recover_interrupted()?;
            json_ok(&serde_json::json!({ "reset": res.reset, "dropped": res.dropped }))
        }
        StorageOp::ActionsNextPendingAt { owner } => {
            let StorageHandle::Actions(store) = handle else {
                return Err(wrong_handle("actions"));
            };
            json_ok(&store.next_pending_at(&owner)?)
        }
        StorageOp::ActionsListFor { owner } => {
            let StorageHandle::Actions(store) = handle else {
                return Err(wrong_handle("actions"));
            };
            let rows: Vec<ActionRowWire> = store
                .list_for(&owner)?
                .into_iter()
                .map(Into::into)
                .collect();
            json_ok(&rows)
        }
        StorageOp::ActionsCountPending { owner } => {
            let StorageHandle::Actions(store) = handle else {
                return Err(wrong_handle("actions"));
            };
            json_ok(&store.count_pending(&owner)?)
        }
        StorageOp::ActionsClearNonRunning { owner } => {
            let StorageHandle::Actions(store) = handle else {
                return Err(wrong_handle("actions"));
            };
            json_ok(&store.clear_non_running(&owner)?)
        }
        StorageOp::ActionsClearAccount { owner } => {
            let StorageHandle::Actions(store) = handle else {
                return Err(wrong_handle("actions"));
            };
            store.clear_account(&owner)?;
            Ok("null".to_owned())
        }

        // --- feeds.db ---
        StorageOp::FeedsReadRaw {
            account_id,
            feed_key,
            now_ms,
            max_age_ms,
        } => {
            let StorageHandle::Feeds(store) = handle else {
                return Err(wrong_handle("feeds"));
            };
            let out = match store.read_raw(&account_id, &feed_key, now_ms, max_age_ms)? {
                ReadRawOutcome::Hit(s) => {
                    serde_json::json!({ "outcome": "hit", "snapshot": FeedRawWire::from(s) })
                }
                ReadRawOutcome::Miss => serde_json::json!({ "outcome": "miss" }),
                ReadRawOutcome::Discarded => serde_json::json!({ "outcome": "discarded" }),
            };
            json_ok(&out)
        }
        StorageOp::FeedsDiscardCorrupt {
            account_id,
            feed_key,
        } => {
            let StorageHandle::Feeds(store) = handle else {
                return Err(wrong_handle("feeds"));
            };
            store.discard_corrupt(&account_id, &feed_key)?;
            Ok("null".to_owned())
        }
        StorageOp::FeedsWriteEncoded {
            account_id,
            feed_key,
            ids_json,
            entities_json,
            cursor,
            saved_at_ms,
            snapshot_version,
            max_entries_per_account,
        } => {
            let StorageHandle::Feeds(store) = handle else {
                return Err(wrong_handle("feeds"));
            };
            store.write_encoded(
                &account_id,
                &feed_key,
                &ids_json,
                &entities_json,
                cursor.as_deref(),
                saved_at_ms,
                snapshot_version,
                to_usize(max_entries_per_account),
            )?;
            Ok("null".to_owned())
        }
        StorageOp::FeedsClearAccount { account_id } => {
            let StorageHandle::Feeds(store) = handle else {
                return Err(wrong_handle("feeds"));
            };
            store.clear_account(&account_id)?;
            Ok("null".to_owned())
        }

        // --- watchlater.db ---
        StorageOp::WatchLaterList { account_id } => {
            let StorageHandle::WatchLater(store) = handle else {
                return Err(wrong_handle("watchlater"));
            };
            let rows: Vec<WatchLaterWire> = store
                .list(&account_id)?
                .into_iter()
                .map(Into::into)
                .collect();
            json_ok(&rows)
        }
        StorageOp::WatchLaterAdd {
            account_id,
            illust_id,
            added_at_ms,
            payload_json,
        } => {
            let StorageHandle::WatchLater(store) = handle else {
                return Err(wrong_handle("watchlater"));
            };
            store.add(&account_id, illust_id, added_at_ms, &payload_json)?;
            Ok("null".to_owned())
        }
        StorageOp::WatchLaterRestoreAll {
            account_id,
            entries,
        } => {
            let StorageHandle::WatchLater(store) = handle else {
                return Err(wrong_handle("watchlater"));
            };
            let rows: Vec<WatchLaterRow> = entries.into_iter().map(Into::into).collect();
            store.restore_all(&account_id, &rows)?;
            Ok("null".to_owned())
        }
        StorageOp::WatchLaterRemoveAll {
            account_id,
            illust_ids,
        } => {
            let StorageHandle::WatchLater(store) = handle else {
                return Err(wrong_handle("watchlater"));
            };
            store.remove_all(&account_id, &illust_ids)?;
            Ok("null".to_owned())
        }
        StorageOp::WatchLaterClear { account_id } => {
            let StorageHandle::WatchLater(store) = handle else {
                return Err(wrong_handle("watchlater"));
            };
            store.clear(&account_id)?;
            Ok("null".to_owned())
        }

        // --- local_novels.db ---
        StorageOp::LocalNovelsList => {
            let StorageHandle::LocalNovels(store) = handle else {
                return Err(wrong_handle("local_novels"));
            };
            let rows: Vec<LocalNovelWire> = store.list()?.into_iter().map(Into::into).collect();
            json_ok(&rows)
        }
        StorageOp::LocalNovelsGet { id } => {
            let StorageHandle::LocalNovels(store) = handle else {
                return Err(wrong_handle("local_novels"));
            };
            json_ok(&store.get(id)?.map(LocalNovelWire::from))
        }
        StorageOp::LocalNovelsFindByPixivNovelId { pixiv_novel_id } => {
            let StorageHandle::LocalNovels(store) = handle else {
                return Err(wrong_handle("local_novels"));
            };
            json_ok(
                &store
                    .find_by_pixiv_novel_id(pixiv_novel_id)?
                    .map(LocalNovelWire::from),
            )
        }
        StorageOp::LocalNovelsFindByPixivSeriesOnly { pixiv_series_id } => {
            let StorageHandle::LocalNovels(store) = handle else {
                return Err(wrong_handle("local_novels"));
            };
            json_ok(
                &store
                    .find_by_pixiv_series_only(pixiv_series_id)?
                    .map(LocalNovelWire::from),
            )
        }
        StorageOp::LocalNovelsInsert {
            title,
            author,
            path,
            char_count,
            imported_at_ms,
            read_offset,
            encoding,
            pixiv_novel_id,
            pixiv_series_id,
            pixiv_series_title,
        } => {
            let StorageHandle::LocalNovels(store) = handle else {
                return Err(wrong_handle("local_novels"));
            };
            let id = store.insert(&NewLocalNovel {
                title,
                author,
                path,
                char_count,
                imported_at_ms,
                read_offset,
                encoding,
                pixiv_novel_id,
                pixiv_series_id,
                pixiv_series_title,
            })?;
            json_ok(&id)
        }
        StorageOp::LocalNovelsUpdatePixiv {
            id,
            title,
            author,
            char_count,
            imported_at_ms,
            read_offset,
            encoding,
            pixiv_novel_id,
            pixiv_series_id,
            pixiv_series_title,
        } => {
            let StorageHandle::LocalNovels(store) = handle else {
                return Err(wrong_handle("local_novels"));
            };
            store.update_pixiv_novel(&UpdatePixivNovel {
                id,
                title,
                author,
                char_count,
                imported_at_ms,
                read_offset,
                encoding,
                pixiv_novel_id,
                pixiv_series_id,
                pixiv_series_title,
            })?;
            Ok("null".to_owned())
        }
        StorageOp::LocalNovelsDelete { id } => {
            let StorageHandle::LocalNovels(store) = handle else {
                return Err(wrong_handle("local_novels"));
            };
            json_ok(&store.delete(id)?)
        }
        StorageOp::LocalNovelsUpdateReadOffset { id, offset } => {
            let StorageHandle::LocalNovels(store) = handle else {
                return Err(wrong_handle("local_novels"));
            };
            store.update_read_offset(id, offset)?;
            Ok("null".to_owned())
        }

        // --- history.db ---
        StorageOp::HistoryUpsert { record } => {
            let StorageHandle::History(store) = handle else {
                return Err(wrong_handle("history"));
            };
            let core_rec: HistoryRecord = record.try_into()?;
            store.upsert(&core_rec)?;
            Ok("null".to_owned())
        }
        StorageOp::HistoryPage {
            account_id,
            content_type,
            query,
            after_viewed_at_micros,
            after_row_id,
            limit,
        } => {
            let StorageHandle::History(store) = handle else {
                return Err(wrong_handle("history"));
            };
            let ct = content_type
                .as_deref()
                .map(parse_history_content_type)
                .transpose()?;
            let after = match (after_viewed_at_micros, after_row_id) {
                (Some(viewed_at_micros), Some(row_id)) => Some(HistoryCursor {
                    viewed_at_micros,
                    row_id,
                }),
                _ => None,
            };
            let page = store.page(&account_id, ct, query.as_deref(), after, to_usize(limit))?;
            let records: Vec<HistoryRecordWire> =
                page.records.into_iter().map(Into::into).collect();
            json_ok(&serde_json::json!({ "records": records, "has_more": page.has_more }))
        }
        StorageOp::HistoryAll { account_id } => {
            let StorageHandle::History(store) = handle else {
                return Err(wrong_handle("history"));
            };
            let rows: Vec<HistoryRecordWire> = store
                .all(&account_id)?
                .into_iter()
                .map(Into::into)
                .collect();
            json_ok(&rows)
        }
        StorageOp::HistoryFind {
            account_id,
            content_type,
            content_id,
        } => {
            let StorageHandle::History(store) = handle else {
                return Err(wrong_handle("history"));
            };
            let ct = parse_history_content_type(&content_type)?;
            json_ok(
                &store
                    .find(&account_id, ct, content_id)?
                    .map(HistoryRecordWire::from),
            )
        }
        StorageOp::HistoryCount {
            account_id,
            content_type,
        } => {
            let StorageHandle::History(store) = handle else {
                return Err(wrong_handle("history"));
            };
            let ct = content_type
                .as_deref()
                .map(parse_history_content_type)
                .transpose()?;
            json_ok(&store.count(&account_id, ct)?)
        }
        StorageOp::HistoryDelete {
            account_id,
            content_type,
            content_id,
        } => {
            let StorageHandle::History(store) = handle else {
                return Err(wrong_handle("history"));
            };
            let ct = parse_history_content_type(&content_type)?;
            json_ok(&store.delete(&account_id, ct, content_id)?)
        }
        StorageOp::HistoryDeleteAll { account_id, keys } => {
            let StorageHandle::History(store) = handle else {
                return Err(wrong_handle("history"));
            };
            let mut parsed = Vec::with_capacity(keys.len());
            for k in keys {
                parsed.push((parse_history_content_type(&k.content_type)?, k.content_id));
            }
            json_ok(&store.delete_all(&account_id, &parsed)?)
        }
        StorageOp::HistoryMergeAll {
            account_id,
            records,
        } => {
            let StorageHandle::History(store) = handle else {
                return Err(wrong_handle("history"));
            };
            let mut parsed = Vec::with_capacity(records.len());
            for r in records {
                parsed.push(r.try_into()?);
            }
            json_ok(&store.merge_all(&account_id, &parsed)?)
        }
        StorageOp::HistoryClear { account_id } => {
            let StorageHandle::History(store) = handle else {
                return Err(wrong_handle("history"));
            };
            store.clear(&account_id)?;
            Ok("null".to_owned())
        }
        StorageOp::HistoryReplaceAll {
            account_id,
            records,
        } => {
            let StorageHandle::History(store) = handle else {
                return Err(wrong_handle("history"));
            };
            let mut parsed = Vec::with_capacity(records.len());
            for r in records {
                parsed.push(r.try_into()?);
            }
            store.replace_all(&account_id, &parsed)?;
            Ok("null".to_owned())
        }
        StorageOp::HistoryClearOutbox { account_id } => {
            let StorageHandle::History(store) = handle else {
                return Err(wrong_handle("history"));
            };
            store.clear_outbox(&account_id)?;
            Ok("null".to_owned())
        }
        StorageOp::HistoryCommitView {
            record,
            write_local,
            enqueue_pixiv,
            unsubmitted_pixiv_duration_ms,
        } => {
            let StorageHandle::History(store) = handle else {
                return Err(wrong_handle("history"));
            };
            let core_rec: HistoryRecord = record.try_into()?;
            store.commit_view(
                &core_rec,
                write_local,
                enqueue_pixiv,
                unsubmitted_pixiv_duration_ms,
            )?;
            Ok("null".to_owned())
        }
        StorageOp::HistoryRecentContentIds {
            account_id,
            content_type,
            since_micros,
        } => {
            let StorageHandle::History(store) = handle else {
                return Err(wrong_handle("history"));
            };
            let ct = parse_history_content_type(&content_type)?;
            let ids: Vec<i64> = store
                .recent_content_ids(&account_id, ct, since_micros)?
                .into_iter()
                .collect();
            json_ok(&ids)
        }
        StorageOp::HistoryPendingOutbox {
            account_id,
            now_micros,
            limit,
        } => {
            let StorageHandle::History(store) = handle else {
                return Err(wrong_handle("history"));
            };
            let rows: Vec<OutboxWire> = store
                .pending_outbox(&account_id, now_micros, to_usize(limit))?
                .into_iter()
                .map(Into::into)
                .collect();
            json_ok(&rows)
        }
        StorageOp::HistoryDeleteOutboxCas { entry } => {
            let StorageHandle::History(store) = handle else {
                return Err(wrong_handle("history"));
            };
            let core_entry: PixivHistoryOutboxEntry = entry.try_into()?;
            json_ok(&store.delete_outbox_cas(&core_entry)?)
        }
        StorageOp::HistoryRecordOutboxFailure {
            account_id,
            content_type,
            content_id,
            attempts,
            next_attempt_at_micros,
        } => {
            let StorageHandle::History(store) = handle else {
                return Err(wrong_handle("history"));
            };
            let ct = parse_history_content_type(&content_type)?;
            store.record_outbox_failure(
                &account_id,
                ct,
                content_id,
                attempts,
                next_attempt_at_micros,
            )?;
            Ok("null".to_owned())
        }
        StorageOp::HistoryOutboxHint { account_id } => {
            let StorageHandle::History(store) = handle else {
                return Err(wrong_handle("history"));
            };
            let hint = store.outbox_hint(&account_id)?;
            json_ok(&serde_json::json!({
                "count": hint.count,
                "ready_count": hint.ready_count,
                "next_at_micros": hint.next_at_micros,
            }))
        }

        // --- recommendation.db ---
        StorageOp::RecRecordSignal { signal } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let core_sig: RecommendationSignal = signal.try_into()?;
            store.record_signal(&core_sig)?;
            Ok("null".to_owned())
        }
        StorageOp::RecRecordSignalsBatch { signals } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let mut parsed = Vec::with_capacity(signals.len());
            for s in signals {
                parsed.push(s.try_into()?);
            }
            store.record_signals_batch(&parsed)?;
            Ok("null".to_owned())
        }
        StorageOp::RecRemoveSignalsForWork {
            account_id,
            content_type,
            work_id,
            signal_kinds,
        } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let ct = parse_rec_content_type(&content_type)?;
            let mut kinds = Vec::with_capacity(signal_kinds.len());
            for k in &signal_kinds {
                kinds.push(parse_rec_signal_kind(k)?);
            }
            json_ok(&store.remove_signals_for_work(&account_id, ct, work_id, &kinds)?)
        }
        StorageOp::RecRemoveSignalsForWorks {
            account_id,
            content_type,
            work_ids,
            signal_kind,
        } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let ct = parse_rec_content_type(&content_type)?;
            let kind = parse_rec_signal_kind(&signal_kind)?;
            json_ok(&store.remove_signals_for_works(&account_id, ct, &work_ids, kind)?)
        }
        StorageOp::RecRemoveSignalsByKind {
            account_id,
            content_type,
            signal_kind,
        } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let ct = parse_rec_content_type(&content_type)?;
            let kind = parse_rec_signal_kind(&signal_kind)?;
            json_ok(&store.remove_signals_by_kind(&account_id, ct, kind)?)
        }
        StorageOp::RecLoadRecentSignals {
            account_id,
            content_type,
            limit,
        } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let ct = parse_rec_content_type(&content_type)?;
            let rows: Vec<RecSignalWire> = store
                .load_recent_signals(&account_id, ct, to_usize(limit))?
                .into_iter()
                .map(Into::into)
                .collect();
            json_ok(&rows)
        }
        StorageOp::RecAddSoftDislikeForWork {
            account_id,
            work_id,
            title,
            author_id,
            author_name,
            tags,
            content_type,
            now_micros,
            translated_to_canonical,
            canonical_display,
        } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let ct = parse_rec_content_type(&content_type)?;
            let fold = match (translated_to_canonical, canonical_display) {
                (Some(t), Some(d)) => Some(TagFoldTable::from_entries(
                    t.into_iter().collect(),
                    d.into_iter().collect(),
                )),
                _ => None,
            };
            let token = store.add_soft_dislike_for_work(
                &account_id,
                &SoftDislikeWorkInput {
                    work_id,
                    title,
                    author_id,
                    author_name,
                    tags,
                },
                ct,
                now_micros,
                fold.as_ref(),
            )?;
            json_ok(&SoftDislikeUndoTokenWire::from(token))
        }
        StorageOp::RecUndoSoftDislike { token } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let core_tok: SoftDislikeUndoToken = token.try_into()?;
            store.undo_soft_dislike(&core_tok)?;
            Ok("null".to_owned())
        }
        StorageOp::RecRemoveSoftDislike {
            account_id,
            target_kind,
            target_key,
            content_type,
        } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let kind = parse_soft_dislike_kind(&target_kind)?;
            let ct = parse_rec_content_type(&content_type)?;
            json_ok(
                &store
                    .remove_soft_dislike(&account_id, kind, &target_key, ct)?
                    .map(SoftDislikeWire::from),
            )
        }
        StorageOp::RecUpsertSoftDislike { account_id, entry } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let core_entry: SoftDislikeEntry = entry.try_into()?;
            store.upsert_soft_dislike(&account_id, &core_entry)?;
            Ok("null".to_owned())
        }
        StorageOp::RecLoadSoftDislikes {
            account_id,
            content_type,
        } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let ct = content_type
                .as_deref()
                .map(parse_rec_content_type)
                .transpose()?;
            let rows: Vec<SoftDislikeWire> = store
                .load_soft_dislikes(&account_id, ct)?
                .into_iter()
                .map(Into::into)
                .collect();
            json_ok(&rows)
        }
        StorageOp::RecLoadDislikedWorkIds {
            account_id,
            content_type,
            now_micros,
        } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let ct = parse_rec_content_type(&content_type)?;
            let ids: Vec<i64> = store
                .load_disliked_work_ids(&account_id, ct, now_micros)?
                .into_iter()
                .collect();
            json_ok(&ids)
        }
        StorageOp::RecAddSuppression { account_id, item } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let core_item: ProfileSuppression = item.try_into()?;
            store.add_suppression(&account_id, &core_item)?;
            Ok("null".to_owned())
        }
        StorageOp::RecRemoveSuppression {
            account_id,
            target_kind,
            target_key,
            content_type,
        } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let kind = parse_suppression_kind(&target_kind)?;
            let ct = parse_rec_content_type(&content_type)?;
            json_ok(&store.remove_suppression(&account_id, kind, &target_key, ct)?)
        }
        StorageOp::RecLoadSuppressions {
            account_id,
            content_type,
        } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let ct = content_type
                .as_deref()
                .map(parse_rec_content_type)
                .transpose()?;
            let rows: Vec<SuppressionWire> = store
                .load_suppressions(&account_id, ct)?
                .into_iter()
                .map(Into::into)
                .collect();
            json_ok(&rows)
        }
        StorageOp::RecRecordEntityImpressions {
            account_id,
            entities,
            content_type,
            now_micros,
        } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let ct = parse_rec_content_type(&content_type)?;
            let mapped: Vec<ImpressionEntityInput> = entities
                .into_iter()
                .map(|e| ImpressionEntityInput {
                    work_id: e.work_id,
                    author_id: e.author_id,
                    tags: e.tags,
                })
                .collect();
            store.record_entity_impressions(&account_id, &mapped, ct, now_micros)?;
            Ok("null".to_owned())
        }
        StorageOp::RecRecordImpressions {
            account_id,
            work_ids,
            content_type,
            now_micros,
        } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let ct = parse_rec_content_type(&content_type)?;
            store.record_impressions(&account_id, &work_ids, ct, now_micros)?;
            Ok("null".to_owned())
        }
        StorageOp::RecLoadRecentImpressionDetails {
            account_id,
            content_type,
            cutoff_micros,
        } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let ct = parse_rec_content_type(&content_type)?;
            let rows: Vec<ImpressionWire> = store
                .load_recent_impression_details(&account_id, ct, cutoff_micros)?
                .into_iter()
                .map(Into::into)
                .collect();
            json_ok(&rows)
        }
        StorageOp::RecReadSeedCacheJson {
            account_id,
            seed_work_id,
            now_micros,
        } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            json_ok(&store.read_seed_cache_json(&account_id, seed_work_id, now_micros)?)
        }
        StorageOp::RecWriteSeedCacheJson {
            account_id,
            seed_work_id,
            payload_json,
            now_micros,
        } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            store.write_seed_cache_json(&account_id, seed_work_id, &payload_json, now_micros)?;
            Ok("null".to_owned())
        }
        StorageOp::RecReadAccountMeta { account_id } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let meta = store.read_account_meta(&account_id)?;
            json_ok(&serde_json::json!({
                "bookmark_warmup_at_micros": meta.bookmark_warmup_at_micros,
                "last_rebuilt_at_micros": meta.last_rebuilt_at_micros,
            }))
        }
        StorageOp::RecMarkBookmarkWarmup {
            account_id,
            now_micros,
        } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            store.mark_bookmark_warmup(&account_id, now_micros)?;
            Ok("null".to_owned())
        }
        StorageOp::RecClearEphemeralCaches { account_id } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            store.clear_ephemeral_caches(&account_id)?;
            Ok("null".to_owned())
        }
        StorageOp::RecClearAccountData {
            account_id,
            now_micros,
        } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            store.clear_account_data(&account_id, now_micros)?;
            Ok("null".to_owned())
        }
        StorageOp::RecRebuildSignalsFromSources {
            account_id,
            rebuilt,
            now_micros,
        } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let mut parsed = Vec::with_capacity(rebuilt.len());
            for s in rebuilt {
                parsed.push(s.try_into()?);
            }
            json_ok(&store.rebuild_signals_from_sources(&account_id, &parsed, now_micros)?)
        }
        StorageOp::RecExportBackup { account_id } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            json_ok(&RecBackupWire::from(store.export_backup(&account_id)?))
        }
        StorageOp::RecMergeBackup { account_id, data } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let core_data: RecommendationBackupData = data.try_into()?;
            store.merge_backup(&account_id, &core_data)?;
            Ok("null".to_owned())
        }
        StorageOp::RecReplaceBackup { account_id, data } => {
            let StorageHandle::Recommendation(store) = handle else {
                return Err(wrong_handle("recommendation"));
            };
            let core_data: RecommendationBackupData = data.try_into()?;
            store.replace_backup(&account_id, &core_data)?;
            Ok("null".to_owned())
        }
    }
}
