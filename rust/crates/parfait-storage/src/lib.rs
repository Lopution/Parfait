//! Flutter-independent local SQLite storage engine for Parfait's 6 databases:
//! - `actions.db` (v1 + legacy `feeds.db` `action_queue` migration)
//! - `history.db` (v4, `foreign_keys = ON`, outbox)
//! - `feeds.db` (v4, delete-on-downgrade cache)
//! - `watchlater.db` (v1, implicit `rowid` same-ms ordering)
//! - `local_novels.db` (v3, encoding + Pixiv offline-link columns)
//! - `recommendation.db` (v2, 6 tables, `foreign_keys = ON`, direct `parfait-core::recommend` bridge)

pub mod actions;
pub mod connection;
pub mod error;
pub mod feeds;
pub mod history;
pub mod local_novels;
pub mod recommendation;
pub mod watch_later;

pub use actions::{ActionDraft, ActionStatus, ActionStore, RecoverResult, StoredAction};
pub use connection::{
    migrate_legacy_db_file, DatabaseTarget, DowngradePolicy, SchemaSpec, StorageDatabase,
    RAW_SCHEMA,
};
pub use error::{StorageError, StorageResult};
pub use feeds::{FeedStore, RawFeedSnapshot, ReadRawOutcome};
pub use history::{
    escape_like, normalize_history_query, tokenize_history_query, HistoryContentType,
    HistoryCursor, HistoryPageResult, HistoryRecord, HistorySnapshot, HistoryStore, OutboxHint,
    PixivHistoryOutboxEntry,
};
pub use local_novels::{LocalNovelRow, LocalNovelStore, NewLocalNovel, UpdatePixivNovel};
pub use recommendation::{
    ImpressionEntityInput, RecommendationAccountMeta, RecommendationBackupData,
    RecommendationStore, SoftDislikeUndoToken, SoftDislikeWorkInput,
};
pub use watch_later::{WatchLaterRow, WatchLaterStore};
