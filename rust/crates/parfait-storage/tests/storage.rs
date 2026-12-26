use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;

use parfait_core::recommend::{
    MuteFilter, ProfileSuppression, ProfileSuppressionKind, RecommendationContentType,
    RecommendationSignal, RecommendationSignalKind, SoftDislikeEntry, SoftDislikeTargetKind,
    TagFoldTable, WorkSubtype, MICROSECONDS_PER_DAY, SIGNAL_HALF_LIFE_DAYS,
};
use parfait_storage::{
    ActionDraft, ActionStatus, ActionStore, FeedStore, HistoryContentType, HistoryCursor,
    HistoryRecord, HistorySnapshot, HistoryStore, ImpressionEntityInput, LocalNovelStore,
    NewLocalNovel, ReadRawOutcome, RecommendationBackupData, RecommendationStore,
    SoftDislikeWorkInput, StorageError, UpdatePixivNovel, WatchLaterRow, WatchLaterStore,
};
use rusqlite::Connection;

static TEST_DIR_SEQ: AtomicUsize = AtomicUsize::new(0);

struct TempDirGuard {
    path: PathBuf,
}

impl TempDirGuard {
    fn new(label: &str) -> Self {
        let id = TEST_DIR_SEQ.fetch_add(1, Ordering::Relaxed);
        let path = std::env::temp_dir().join(format!(
            "parfait-storage-test-{}-{label}-{id}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&path);
        std::fs::create_dir_all(&path).expect("create temp test dir");
        Self { path }
    }

    fn join(&self, name: &str) -> PathBuf {
        self.path.join(name)
    }
}

impl Drop for TempDirGuard {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

#[allow(clippy::too_many_arguments)]
fn make_history_record(
    account_id: &str,
    content_type: HistoryContentType,
    content_id: i64,
    viewed_at_micros: i64,
    title: &str,
    author_name: &str,
    author_id: Option<i64>,
    tags_text: Option<&str>,
) -> HistoryRecord {
    HistoryRecord {
        row_id: None,
        account_id: account_id.to_owned(),
        content_type,
        content_id,
        last_viewed_at_micros: viewed_at_micros,
        snapshot: HistorySnapshot {
            title: title.to_owned(),
            author_name: author_name.to_owned(),
            author_id,
            cover_url: Some("https://i.pximg.net/c/1.jpg".to_owned()),
            content_version: None,
            anchor_paragraph_id: None,
            anchor_offset: None,
            tags_text: tags_text.map(str::to_owned),
        },
        visible_duration_ms: 5_000,
        snapshot_version: 1,
    }
}

fn make_signal(
    account_id: &str,
    work_id: i64,
    author_id: i64,
    kind: RecommendationSignalKind,
    weight: f64,
    tags: &[&str],
    occurred_at_micros: i64,
) -> RecommendationSignal {
    RecommendationSignal {
        account_id: account_id.to_owned(),
        content_type: RecommendationContentType::Illust,
        work_subtype: WorkSubtype::Illust,
        work_id,
        author_id,
        author_name: format!("author-{author_id}"),
        signal_kind: kind,
        weight,
        tags: tags.iter().map(|s| (*s).to_owned()).collect(),
        occurred_at_micros,
    }
}

#[test]
fn lifecycle_pragmas_memory_isolation_and_close() {
    let dir = TempDirGuard::new("pragmas");

    let disk_history = HistoryStore::open_file(dir.join("history.db"));
    disk_history.database().ensure_open().unwrap();
    disk_history
        .database()
        .with_conn(|conn| {
            let busy: i64 = conn.query_row("PRAGMA busy_timeout", [], |r| r.get(0))?;
            let mode: String = conn.query_row("PRAGMA journal_mode", [], |r| r.get(0))?;
            let sync: i64 = conn.query_row("PRAGMA synchronous", [], |r| r.get(0))?;
            let fk: i64 = conn.query_row("PRAGMA foreign_keys", [], |r| r.get(0))?;
            let temp_store: i64 = conn.query_row("PRAGMA temp_store", [], |r| r.get(0))?;
            let cache_size: i64 = conn.query_row("PRAGMA cache_size", [], |r| r.get(0))?;
            let ver: i32 = conn.query_row("PRAGMA user_version", [], |r| r.get(0))?;
            assert_eq!(busy, 5000);
            assert_eq!(mode.to_lowercase(), "wal");
            assert_eq!(sync, 1); // NORMAL
            assert_eq!(fk, 1);
            assert_eq!(temp_store, 2); // MEMORY
            assert_eq!(cache_size, -4000);
            assert_eq!(ver, 4);
            Ok(())
        })
        .unwrap();

    let mem_rec = RecommendationStore::open_in_memory();
    mem_rec
        .database()
        .with_conn(|conn| {
            let busy: i64 = conn.query_row("PRAGMA busy_timeout", [], |r| r.get(0))?;
            let mode: String = conn.query_row("PRAGMA journal_mode", [], |r| r.get(0))?;
            let fk: i64 = conn.query_row("PRAGMA foreign_keys", [], |r| r.get(0))?;
            let ver: i32 = conn.query_row("PRAGMA user_version", [], |r| r.get(0))?;
            assert_eq!(busy, 5000);
            assert_eq!(mode.to_lowercase(), "memory");
            assert_eq!(fk, 1);
            assert_eq!(ver, 2);
            Ok(())
        })
        .unwrap();

    // Non-FK DBs still respect busy_timeout and schema version.
    let mem_actions = ActionStore::open_in_memory();
    mem_actions
        .database()
        .with_conn(|conn| {
            let busy: i64 = conn.query_row("PRAGMA busy_timeout", [], |r| r.get(0))?;
            let ver: i32 = conn.query_row("PRAGMA user_version", [], |r| r.get(0))?;
            assert_eq!(busy, 5000);
            assert_eq!(ver, 1);
            Ok(())
        })
        .unwrap();

    // TEST-07: Two in-memory instances are completely isolated.
    let wl1 = WatchLaterStore::open_in_memory();
    let wl2 = WatchLaterStore::open_in_memory();
    wl1.add("acc", 101, 1000, r#"{"id":101}"#).unwrap();
    assert_eq!(wl1.list("acc").unwrap().len(), 1);
    assert!(wl2.list("acc").unwrap().is_empty());

    // Idempotent close + post-close Closed error.
    wl1.close();
    wl1.close();
    assert!(wl1.database().is_closed());
    let err = wl1.list("acc").unwrap_err();
    assert!(matches!(
        err,
        StorageError::Closed {
            db_name: "watchlater.db",
            ..
        }
    ));
}

#[test]
fn downgrade_refused_for_user_dbs_and_delete_recreate_for_feeds() {
    let dir = TempDirGuard::new("downgrade");

    let seed_future = |name: &str, version: i32| -> PathBuf {
        let p = dir.join(name);
        let conn = Connection::open(&p).unwrap();
        conn.execute_batch(&format!(
            "CREATE TABLE sentinel (v TEXT);
             INSERT INTO sentinel VALUES ('preserve-me');
             PRAGMA user_version = {version};"
        ))
        .unwrap();
        p
    };

    // All 5 user DBs refuse downgrade with exact message and leave file untouched.
    let p_actions = seed_future("actions.db", 99);
    let err = ActionStore::open_file(&p_actions, None)
        .database()
        .ensure_open()
        .unwrap_err();
    assert_eq!(
        err.to_string(),
        "actions.db is schema 99; this build reads up to 1"
    );

    let p_history = seed_future("history.db", 99);
    let err = HistoryStore::open_file(&p_history)
        .database()
        .ensure_open()
        .unwrap_err();
    assert_eq!(
        err.to_string(),
        "history.db is schema 99; this build reads up to 4"
    );

    let p_wl = seed_future("watchlater.db", 99);
    let err = WatchLaterStore::open_file(&p_wl)
        .database()
        .ensure_open()
        .unwrap_err();
    assert_eq!(
        err.to_string(),
        "watchlater.db is schema 99; this build reads up to 1"
    );

    let p_novels = seed_future("local_novels.db", 99);
    let err = LocalNovelStore::open_file(&p_novels)
        .database()
        .ensure_open()
        .unwrap_err();
    assert_eq!(
        err.to_string(),
        "local_novels.db is schema 99; this build reads up to 3"
    );

    let p_rec = seed_future("recommendation.db", 99);
    let err = RecommendationStore::open_file(&p_rec)
        .database()
        .ensure_open()
        .unwrap_err();
    assert_eq!(
        err.to_string(),
        "recommendation.db is schema 99; this build reads up to 2"
    );

    // Sentinel row in history.db is completely untouched.
    let verify = Connection::open(&p_history).unwrap();
    let kept: String = verify
        .query_row("SELECT v FROM sentinel", [], |r| r.get(0))
        .unwrap();
    assert_eq!(kept, "preserve-me");
    let ver: i32 = verify
        .query_row("PRAGMA user_version", [], |r| r.get(0))
        .unwrap();
    assert_eq!(ver, 99);

    // feeds.db deletes and recreates cleanly on downgrade.
    let p_feeds = seed_future("feeds.db", 99);
    let feeds = FeedStore::open_file(&p_feeds);
    feeds.database().ensure_open().unwrap();
    feeds
        .database()
        .with_conn(|conn| {
            let ver: i32 = conn.query_row("PRAGMA user_version", [], |r| r.get(0))?;
            assert_eq!(ver, 4);
            let sentinel_exists: i64 = conn.query_row(
                "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'sentinel'",
                [],
                |r| r.get(0),
            )?;
            assert_eq!(sentinel_exists, 0);
            Ok(())
        })
        .unwrap();
}

#[test]
fn schema_upgrade_paths_preserve_existing_rows() {
    let dir = TempDirGuard::new("upgrades");

    // 1. history.db v1 -> v4
    let p_hist = dir.join("history_v1.db");
    {
        let conn = Connection::open(&p_hist).unwrap();
        conn.execute_batch(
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
                visible_duration_ms INTEGER NOT NULL DEFAULT 0
            );
            CREATE UNIQUE INDEX history_records_identity
            ON history_records (account_id, content_type, content_id);
            CREATE INDEX history_records_order
            ON history_records (account_id, last_viewed_at DESC, id DESC);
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
            ON pixiv_history_outbox (account_id, next_attempt_at, last_viewed_at);
            INSERT INTO history_records
              (account_id, content_type, content_id, last_viewed_at, title, author_name)
            VALUES ('u1', 'illust', 42, 1000, 'Old Art', 'Alice');
            PRAGMA user_version = 1;",
        )
        .unwrap();
    }
    let hist = HistoryStore::open_file(&p_hist);
    let rec = hist
        .find("u1", HistoryContentType::Illust, 42)
        .unwrap()
        .expect("preserved v1 row");
    assert_eq!(rec.snapshot.title, "Old Art");
    assert_eq!(rec.snapshot_version, 1);
    assert_eq!(rec.snapshot.tags_text, None);

    // 2. local_novels.db v1 -> v3
    let p_novels = dir.join("novels_v1.db");
    {
        let conn = Connection::open(&p_novels).unwrap();
        conn.execute_batch(
            "CREATE TABLE local_novels (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                author TEXT,
                path TEXT NOT NULL UNIQUE,
                char_count INTEGER NOT NULL DEFAULT 0,
                imported_at INTEGER NOT NULL,
                read_offset INTEGER
            );
            INSERT INTO local_novels (title, path, char_count, imported_at)
            VALUES ('Legacy Novel', '/tmp/a.txt', 1200, 5000);
            PRAGMA user_version = 1;",
        )
        .unwrap();
    }
    let novels = LocalNovelStore::open_file(&p_novels);
    let rows = novels.list().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].title, "Legacy Novel");
    assert_eq!(rows[0].encoding, None);
    assert_eq!(rows[0].pixiv_novel_id, None);

    // 3. recommendation.db v1 -> v2 (including idempotency when columns already exist)
    let p_rec = dir.join("rec_v1.db");
    {
        let conn = Connection::open(&p_rec).unwrap();
        conn.execute_batch(
            "CREATE TABLE rec_signal_events (
                id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
                account_id TEXT NOT NULL,
                content_type TEXT NOT NULL,
                work_subtype TEXT NOT NULL DEFAULT 'unknown',
                work_id INTEGER NOT NULL,
                author_id INTEGER NOT NULL DEFAULT 0,
                author_name TEXT NOT NULL DEFAULT '',
                signal_kind TEXT NOT NULL,
                weight REAL NOT NULL,
                tags_text TEXT,
                occurred_at INTEGER NOT NULL
            );
            CREATE TABLE rec_soft_dislikes (
                account_id TEXT NOT NULL, content_type TEXT NOT NULL,
                target_kind TEXT NOT NULL, target_key TEXT NOT NULL,
                display_label TEXT NOT NULL DEFAULT '', penalty REAL NOT NULL,
                created_at INTEGER NOT NULL,
                PRIMARY KEY (account_id, content_type, target_kind, target_key)
            );
            CREATE TABLE rec_profile_suppressions (
                account_id TEXT NOT NULL, content_type TEXT NOT NULL,
                target_kind TEXT NOT NULL, target_key TEXT NOT NULL,
                display_label TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL,
                PRIMARY KEY (account_id, content_type, target_kind, target_key)
            );
            CREATE TABLE rec_impressions (
                account_id TEXT NOT NULL,
                content_type TEXT NOT NULL,
                work_id INTEGER NOT NULL,
                last_shown_at INTEGER NOT NULL,
                show_count INTEGER NOT NULL DEFAULT 1,
                PRIMARY KEY (account_id, content_type, work_id)
            );
            CREATE TABLE rec_seed_cache (
                account_id TEXT NOT NULL, seed_work_id INTEGER NOT NULL,
                fetched_at INTEGER NOT NULL, payload_json TEXT NOT NULL,
                PRIMARY KEY (account_id, seed_work_id)
            );
            CREATE TABLE rec_account_meta (
                account_id TEXT NOT NULL PRIMARY KEY,
                bookmark_warmup_at INTEGER, last_rebuilt_at INTEGER
            );
            INSERT INTO rec_impressions (account_id, content_type, work_id, last_shown_at, show_count)
            VALUES ('u1', 'illust', 77, 1000000, 3);
            PRAGMA user_version = 1;",
        )
        .unwrap();
    }
    let rec_store = RecommendationStore::open_file(&p_rec);
    let imps = rec_store
        .load_recent_impression_details("u1", RecommendationContentType::Illust, 0)
        .unwrap();
    assert_eq!(imps.len(), 1);
    assert_eq!(imps[0].work_id, 77);
    assert_eq!(imps[0].show_count, 3);
    assert_eq!(imps[0].author_id, 0);
    assert!(imps[0].tags.is_empty());
}

#[test]
fn actions_queue_lifecycle_and_legacy_feeds_multiset_migration() {
    let dir = TempDirGuard::new("actions");
    let feeds_path = dir.join("feeds.db");
    let actions_path = dir.join("actions.db");

    // Seed legacy feeds.db v2 containing duplicate rows and NULL/non-NULL next_attempt_at.
    {
        let conn = Connection::open(&feeds_path).unwrap();
        conn.execute_batch(
            "CREATE TABLE feed_snapshots (
                account_id TEXT NOT NULL, feed_key TEXT NOT NULL,
                ids TEXT NOT NULL, entities TEXT NOT NULL, cursor TEXT,
                saved_at INTEGER NOT NULL, snapshot_version INTEGER NOT NULL DEFAULT 1,
                PRIMARY KEY (account_id, feed_key)
            );
            CREATE TABLE action_queue (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                owner TEXT NOT NULL, type TEXT NOT NULL, dedupe_key TEXT NOT NULL,
                payload TEXT NOT NULL, status TEXT NOT NULL,
                attempt INTEGER NOT NULL DEFAULT 0, next_attempt_at INTEGER,
                created_at INTEGER NOT NULL
            );
            INSERT INTO action_queue (owner, type, dedupe_key, payload, status, attempt, next_attempt_at, created_at)
            VALUES
              ('u1', 'bookmark', 'b:1', '{\"id\":1}', 'pending', 0, NULL, 100),
              ('u1', 'bookmark', 'b:1', '{\"id\":1}', 'pending', 0, NULL, 100),
              ('u1', 'follow', 'f:2', '{\"id\":2}', 'pending', 1, 5000, 200);
            PRAGMA user_version = 2;",
        )
        .unwrap();
    }

    let feeds = Arc::new(FeedStore::open_file(&feeds_path));
    // Upgrading feeds.db v2 -> v4 keeps legacy action_queue intact until ActionStore runs.
    feeds.database().ensure_open().unwrap();

    let actions = ActionStore::open_file(&actions_path, Some(Arc::clone(&feeds)));
    let migrated = actions.list_for("u1").unwrap();
    assert_eq!(
        migrated.len(),
        3,
        "multiset preserves both identical rows + third row"
    );
    assert_eq!(migrated[0].next_attempt_at_ms, None);
    assert_eq!(migrated[1].next_attempt_at_ms, None);
    assert_eq!(migrated[2].next_attempt_at_ms, Some(5000));

    // Legacy action_queue table was dropped from feeds.db.
    feeds
        .database()
        .with_conn(|conn| {
            let cnt: i64 = conn.query_row(
                "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'action_queue'",
                [],
                |r| r.get(0),
            )?;
            assert_eq!(cnt, 0);
            Ok(())
        })
        .unwrap();

    // Re-running migration explicitly is a no-op.
    actions.migrate_legacy_actions(&feeds).unwrap();
    assert_eq!(actions.list_for("u1").unwrap().len(), 3);

    // Queue lifecycle: enqueue replaces pending/failed but preserves running, recover drops superseded.
    actions.clear_account("u1").unwrap();
    let id1 = actions
        .enqueue(&ActionDraft {
            owner: "u1".to_owned(),
            action_type: "bookmark".to_owned(),
            dedupe_key: "k1".to_owned(),
            payload: "v1".to_owned(),
            status: ActionStatus::Pending,
            attempt: 0,
            next_attempt_at_ms: None,
            created_at_ms: 10,
        })
        .unwrap();
    assert!(actions.mark_running(id1).unwrap());
    assert!(!actions.mark_running(id1).unwrap());

    // Enqueue same dedupe_key while id1 is running -> id1 kept, id2 added as pending.
    let id2 = actions
        .enqueue(&ActionDraft {
            owner: "u1".to_owned(),
            action_type: "bookmark".to_owned(),
            dedupe_key: "k1".to_owned(),
            payload: "v2".to_owned(),
            status: ActionStatus::Pending,
            attempt: 0,
            next_attempt_at_ms: Some(1000),
            created_at_ms: 20,
        })
        .unwrap();
    assert_eq!(actions.list_for("u1").unwrap().len(), 2);

    // Standalone running action without newer pending gets reset.
    let id3 = actions
        .enqueue(&ActionDraft {
            owner: "u1".to_owned(),
            action_type: "follow".to_owned(),
            dedupe_key: "k2".to_owned(),
            payload: "v3".to_owned(),
            status: ActionStatus::Pending,
            attempt: 0,
            next_attempt_at_ms: None,
            created_at_ms: 30,
        })
        .unwrap();
    assert!(actions.mark_running(id3).unwrap());

    let rec = actions.recover_interrupted().unwrap();
    assert_eq!(rec.dropped, 1);
    assert_eq!(rec.reset, 1);

    assert_eq!(actions.next_pending_at("u1").unwrap(), Some(0));
    assert_eq!(actions.next_ready("u1", 500).unwrap().unwrap().id, id3);
    actions.delete(id3).unwrap();
    assert_eq!(actions.next_ready("u1", 500).unwrap(), None);
    assert_eq!(actions.next_ready("u1", 1000).unwrap().unwrap().id, id2);
    assert_eq!(actions.count_pending("u1").unwrap(), 1);
    actions.mark_failed(id2).unwrap();
    assert_eq!(actions.count_pending("u1").unwrap(), 0);
    assert_eq!(actions.clear_non_running("u1").unwrap(), 1);
}

#[test]
fn history_pagination_search_outbox_corrupt_and_index_plans() {
    let store = HistoryStore::open_in_memory();

    // Insert records including LIKE special characters, full-width spaces, and numeric IDs.
    let r1 = make_history_record(
        "acc",
        HistoryContentType::Illust,
        101,
        1_000,
        "100% pure_sky\\art",
        "Hokusai",
        Some(888),
        Some("landscape\x1fblue"),
    );
    let r2 = make_history_record(
        "acc",
        HistoryContentType::Illust,
        202,
        2_000,
        "ordinary sky",
        "Alice",
        Some(999),
        Some("portrait\x1fred"),
    );
    let r3 = make_history_record(
        "acc",
        HistoryContentType::Novel,
        303,
        2_000,
        "Starlight Chronicle",
        "Bob",
        Some(777),
        Some("sci-fi"),
    );
    store.upsert(&r1).unwrap();
    store.upsert(&r2).unwrap();
    store.upsert(&r3).unwrap();

    // Keyset pagination across ties on last_viewed_at (ordered by last_viewed_at DESC, id DESC).
    let p1 = store.page("acc", None, None, None, 2).unwrap();
    assert!(p1.has_more);
    assert_eq!(p1.records.len(), 2);
    assert_eq!(p1.records[0].content_id, 303);
    assert_eq!(p1.records[1].content_id, 202);
    let cursor = HistoryCursor {
        viewed_at_micros: p1.records[1].last_viewed_at_micros,
        row_id: p1.records[1].row_id.unwrap(),
    };
    let p2 = store.page("acc", None, None, Some(cursor), 2).unwrap();
    assert!(!p2.has_more);
    assert_eq!(p2.records.len(), 1);
    assert_eq!(p2.records[0].content_id, 101);

    // Literal LIKE escape (`%`, `_`, `\`) + full-width space multi-token AND.
    let escaped = store
        .page("acc", None, Some("100%\u{3000}pure_sky\\art"), None, 10)
        .unwrap();
    assert_eq!(escaped.records.len(), 1);
    assert_eq!(escaped.records[0].content_id, 101);

    // Numeric ID UNION matches both content_id and author_id.
    let by_author = store.page("acc", None, Some("888"), None, 10).unwrap();
    assert_eq!(by_author.records.len(), 1);
    assert_eq!(by_author.records[0].content_id, 101);

    // merge_all keeps newer timestamp only.
    let older_r1 = make_history_record(
        "acc",
        HistoryContentType::Illust,
        101,
        500,
        "Stale",
        "X",
        None,
        None,
    );
    let newer_r2 = make_history_record(
        "acc",
        HistoryContentType::Illust,
        202,
        5_000,
        "Updated Sky",
        "Alice",
        Some(999),
        None,
    );
    let written = store.merge_all("acc", &[older_r1, newer_r2]).unwrap();
    assert_eq!(written, 1);
    assert_eq!(
        store
            .find("acc", HistoryContentType::Illust, 101)
            .unwrap()
            .unwrap()
            .snapshot
            .title,
        "100% pure_sky\\art"
    );
    assert_eq!(
        store
            .find("acc", HistoryContentType::Illust, 202)
            .unwrap()
            .unwrap()
            .snapshot
            .title,
        "Updated Sky"
    );

    // Atomic commit_view + outbox accumulation + CAS ack + backoff + hint.
    let v1 = make_history_record(
        "acc",
        HistoryContentType::Illust,
        404,
        10_000,
        "New",
        "Auth",
        None,
        None,
    );
    store.commit_view(&v1, true, true, 1500).unwrap();
    let v2 = make_history_record(
        "acc",
        HistoryContentType::Illust,
        404,
        12_000,
        "New",
        "Auth",
        None,
        None,
    );
    store.commit_view(&v2, true, true, 2500).unwrap();

    let pending = store.pending_outbox("acc", 15_000, 10).unwrap();
    assert_eq!(pending.len(), 1);
    assert_eq!(pending[0].duration_ms, 4000);
    assert_eq!(store.outbox_hint("acc").unwrap().ready_count, 1);

    // Stale CAS entry must not delete.
    let mut stale = pending[0].clone();
    stale.duration_ms = 1500;
    assert_eq!(store.delete_outbox_cas(&stale).unwrap(), 0);
    // Backoff hides entry until next_attempt_at_micros.
    store
        .record_outbox_failure("acc", HistoryContentType::Illust, 404, 1, 20_000)
        .unwrap();
    assert!(store.pending_outbox("acc", 15_000, 10).unwrap().is_empty());
    assert_eq!(
        store.outbox_hint("acc").unwrap().next_at_micros,
        Some(20_000)
    );
    assert_eq!(store.delete_outbox_cas(&pending[0]).unwrap(), 1);

    // Verify EXPLAIN QUERY PLAN uses all 5 expected indexes.
    let p_order = store
        .database()
        .explain_query_plan(
            "SELECT id FROM history_records WHERE account_id = ?1 ORDER BY last_viewed_at DESC, id DESC LIMIT 30",
            &[&"acc"],
        )
        .unwrap();
    assert!(
        p_order.iter().any(|s| s.contains("history_records_order")),
        "{p_order:?}"
    );

    let p_type = store
        .database()
        .explain_query_plan(
            "SELECT id FROM history_records WHERE account_id = ?1 AND content_type = ?2 ORDER BY last_viewed_at DESC, id DESC LIMIT 30",
            &[&"acc", &"illust"],
        )
        .unwrap();
    assert!(
        p_type
            .iter()
            .any(|s| s.contains("history_records_type_order")),
        "{p_type:?}"
    );

    let p_author = store
        .database()
        .explain_query_plan(
            "SELECT id FROM history_records WHERE account_id = ?1 AND author_id = ?2",
            &[&"acc", &888i64],
        )
        .unwrap();
    assert!(
        p_author
            .iter()
            .any(|s| s.contains("history_records_author")),
        "{p_author:?}"
    );

    let p_ident = store
        .database()
        .explain_query_plan(
            "SELECT id FROM history_records WHERE account_id = ?1 AND content_type = ?2 AND content_id = ?3",
            &[&"acc", &"illust", &101i64],
        )
        .unwrap();
    assert!(
        p_ident
            .iter()
            .any(|s| s.contains("history_records_identity")),
        "{p_ident:?}"
    );

    let p_account_content = store
        .database()
        .explain_query_plan(
            "SELECT id FROM history_records WHERE account_id = ?1 AND content_id = ?2",
            &[&"acc", &101i64],
        )
        .unwrap();
    assert!(
        p_account_content
            .iter()
            .any(|s| s.contains("history_records_account_content")),
        "{p_account_content:?}"
    );

    let p_outbox = store
        .database()
        .explain_query_plan(
            "SELECT content_id FROM pixiv_history_outbox WHERE account_id = ?1 AND next_attempt_at <= ?2",
            &[&"acc", &20_000i64],
        )
        .unwrap();
    assert!(
        p_outbox
            .iter()
            .any(|s| s.contains("pixiv_history_outbox_ready")),
        "{p_outbox:?}"
    );

    // Corrupt row check via PRAGMA ignore_check_constraints = ON.
    store
        .database()
        .with_conn(|conn| {
            conn.execute_batch(
                "PRAGMA ignore_check_constraints = ON;
                 INSERT INTO history_records
                   (account_id, content_type, content_id, last_viewed_at, title, author_name)
                 VALUES ('bad', 'manga', 99, 1000, 'Bad', 'Who');
                 PRAGMA ignore_check_constraints = OFF;",
            )?;
            Ok(())
        })
        .unwrap();
    let err = store.all("bad").unwrap_err();
    assert!(matches!(err, StorageError::CorruptData(_)), "{err:?}");

    // delete_all & replace_all
    assert_eq!(
        store
            .delete_all(
                "acc",
                &[
                    (HistoryContentType::Illust, 101),
                    (HistoryContentType::Illust, 101)
                ]
            )
            .unwrap(),
        1
    );
    store.replace_all("acc", &[r3]).unwrap();
    assert_eq!(store.count("acc", None).unwrap(), 1);
}

#[test]
fn feeds_watchlater_and_local_novels_contracts() {
    // 1. feeds.db TTL, corrupt discard, LRU eviction, and index plan.
    let feeds = FeedStore::open_in_memory();
    for i in 1..=6 {
        feeds
            .write_encoded("u1", &format!("k{i}"), "[1]", "[]", None, i * 1000, 1, 4)
            .unwrap();
    }
    // Only k3..k6 remain after max=4 LRU eviction.
    assert_eq!(
        feeds.read_raw("u1", "k1", 6500, 10_000).unwrap(),
        ReadRawOutcome::Miss
    );
    assert_eq!(
        feeds.read_raw("u1", "k2", 6500, 10_000).unwrap(),
        ReadRawOutcome::Miss
    );
    assert!(matches!(
        feeds.read_raw("u1", "k6", 6500, 10_000).unwrap(),
        ReadRawOutcome::Hit(_)
    ));
    // TTL expiration deletes and returns Discarded.
    assert_eq!(
        feeds.read_raw("u1", "k3", 50_000, 10_000).unwrap(),
        ReadRawOutcome::Discarded
    );
    assert_eq!(
        feeds.read_raw("u1", "k3", 50_000, 10_000).unwrap(),
        ReadRawOutcome::Miss
    );
    // Type-corrupted row is discarded.
    feeds
        .database()
        .with_conn(|conn| {
            conn.execute(
                "INSERT OR REPLACE INTO feed_snapshots
                 (account_id, feed_key, ids, entities, cursor, saved_at, snapshot_version)
                 VALUES ('u1', 'bad', '[]', '[]', NULL, 'not-an-int', 1)",
                [],
            )?;
            Ok(())
        })
        .unwrap();
    assert_eq!(
        feeds.read_raw("u1", "bad", 100, 10_000).unwrap(),
        ReadRawOutcome::Discarded
    );
    let plan = feeds
        .database()
        .explain_query_plan(
            "SELECT feed_key FROM feed_snapshots WHERE account_id = ?1 ORDER BY saved_at DESC LIMIT -1 OFFSET 4",
            &[&"u1"],
        )
        .unwrap();
    assert!(
        plan.iter().any(|s| s.contains("feed_snapshots_lru")),
        "{plan:?}"
    );

    // 2. watchlater.db same-millisecond INSERT OR REPLACE rowid DESC tiebreak.
    let wl = WatchLaterStore::open_in_memory();
    wl.add("u1", 10, 1000, r#"{"id":10}"#).unwrap();
    wl.add("u1", 20, 1000, r#"{"id":20}"#).unwrap();
    // Re-adding 10 at the same ms gets a larger implicit rowid -> moves ahead of 20!
    wl.add("u1", 10, 1000, r#"{"id":10,"v":2}"#).unwrap();
    let rows = wl.list("u1").unwrap();
    assert_eq!(
        rows.iter().map(|r| r.illust_id).collect::<Vec<_>>(),
        vec![10, 20]
    );
    wl.remove_all("u1", &[10]).unwrap();
    assert_eq!(wl.list("u1").unwrap().len(), 1);
    wl.restore_all(
        "u1",
        &[WatchLaterRow {
            illust_id: 30,
            added_at_ms: 2000,
            payload_json: r#"{"id":30}"#.to_owned(),
        }],
    )
    .unwrap();
    assert_eq!(wl.list("u1").unwrap()[0].illust_id, 30);
    wl.clear("u1").unwrap();
    assert!(wl.list("u1").unwrap().is_empty());

    // 3. local_novels.db CRUD + Pixiv novel/series queries + read_offset.
    let novels = LocalNovelStore::open_in_memory();
    let id1 = novels
        .insert(&NewLocalNovel {
            title: "Chapter 1".to_owned(),
            author: Some("Author A".to_owned()),
            path: "/novels/1.txt".to_owned(),
            char_count: 500,
            imported_at_ms: 1000,
            read_offset: None,
            encoding: Some("utf-8".to_owned()),
            pixiv_novel_id: Some(7001),
            pixiv_series_id: Some(900),
            pixiv_series_title: Some("Saga".to_owned()),
        })
        .unwrap();
    let id2 = novels
        .insert(&NewLocalNovel {
            title: "Series Bundle".to_owned(),
            author: None,
            path: "/novels/saga.txt".to_owned(),
            char_count: 5000,
            imported_at_ms: 2000,
            read_offset: Some(120),
            encoding: Some("utf-8".to_owned()),
            pixiv_novel_id: None,
            pixiv_series_id: Some(900),
            pixiv_series_title: Some("Saga".to_owned()),
        })
        .unwrap();
    assert_eq!(
        novels.find_by_pixiv_novel_id(7001).unwrap().unwrap().id,
        id1
    );
    assert_eq!(
        novels.find_by_pixiv_series_only(900).unwrap().unwrap().id,
        id2
    );
    novels.update_read_offset(id1, 250).unwrap();
    assert_eq!(novels.get(id1).unwrap().unwrap().read_offset, Some(250));
    novels
        .update_pixiv_novel(&UpdatePixivNovel {
            id: id1,
            title: "Chapter 1 Revised".to_owned(),
            author: Some("Author A".to_owned()),
            char_count: 550,
            imported_at_ms: 3000,
            read_offset: Some(250),
            encoding: Some("utf-8".to_owned()),
            pixiv_novel_id: Some(7001),
            pixiv_series_id: Some(900),
            pixiv_series_title: Some("Saga".to_owned()),
        })
        .unwrap();
    assert_eq!(novels.get(id1).unwrap().unwrap().title, "Chapter 1 Revised");
    assert_eq!(novels.delete(id2).unwrap(), 1);
    assert_eq!(novels.list().unwrap().len(), 1);

    let p_list = novels
        .database()
        .explain_query_plan(
            "SELECT id FROM local_novels ORDER BY imported_at DESC, id DESC",
            &[],
        )
        .unwrap();
    assert!(
        p_list
            .iter()
            .any(|s| s.contains("local_novels_imported_order"))
            && !p_list.iter().any(|s| s.contains("TEMP B-TREE")),
        "{p_list:?}"
    );
    let p_novel = novels
        .database()
        .explain_query_plan(
            "SELECT id FROM local_novels WHERE pixiv_novel_id = ?1 LIMIT 1",
            &[&7001i64],
        )
        .unwrap();
    assert!(
        p_novel
            .iter()
            .any(|s| s.contains("local_novels_pixiv_novel")),
        "{p_novel:?}"
    );
    let p_series = novels
        .database()
        .explain_query_plan(
            "SELECT id FROM local_novels WHERE pixiv_novel_id IS NULL AND pixiv_series_id = ?1 LIMIT 1",
            &[&900i64],
        )
        .unwrap();
    assert!(
        p_series
            .iter()
            .any(|s| s.contains("local_novels_pixiv_series")),
        "{p_series:?}"
    );
}

#[test]
fn recommendation_store_signals_undo_ttl_backup_and_profile_bridge() {
    let store = RecommendationStore::open_in_memory();
    let day = MICROSECONDS_PER_DAY;
    let t0 = 1_700_000_000_000_000i64;

    // 1. Dwell max-decayed weight & metadata preservation.
    store
        .record_signal(&make_signal(
            "u1",
            100,
            10,
            RecommendationSignalKind::Dwell,
            4.0,
            &["cyberpunk", "original"],
            t0,
        ))
        .unwrap();
    let t_half = t0 + (SIGNAL_HALF_LIFE_DAYS as i64) * day;
    // Lower new dwell weight with empty metadata preserves decayed old weight (~2.0) and metadata!
    store
        .record_signal(&RecommendationSignal {
            account_id: "u1".to_owned(),
            content_type: RecommendationContentType::Illust,
            work_subtype: WorkSubtype::Unknown,
            work_id: 100,
            author_id: 0,
            author_name: String::new(),
            signal_kind: RecommendationSignalKind::Dwell,
            weight: 0.5,
            tags: vec![],
            occurred_at_micros: t_half,
        })
        .unwrap();
    let loaded = store
        .load_recent_signals("u1", RecommendationContentType::Illust, 10)
        .unwrap();
    assert_eq!(loaded.len(), 1);
    assert!((loaded[0].weight - 2.0).abs() < 1e-9);
    assert_eq!(loaded[0].author_id, 10);
    assert_eq!(loaded[0].tags, vec!["cyberpunk", "original"]);

    // 2. Soft dislike transactional add + accumulate + undo restores exact prior state.
    let w1 = SoftDislikeWorkInput {
        work_id: 201,
        title: "Work 201".to_owned(),
        author_id: 55,
        author_name: "Artist55".to_owned(),
        tags: vec!["mecha".to_owned(), "original".to_owned()],
    };
    let tok1 = store
        .add_soft_dislike_for_work("u1", &w1, RecommendationContentType::Illust, t_half, None)
        .unwrap();
    let tok2 = store
        .add_soft_dislike_for_work(
            "u1",
            &SoftDislikeWorkInput {
                work_id: 202,
                title: "Work 202".to_owned(),
                author_id: 55,
                author_name: "Artist55".to_owned(),
                tags: vec!["mecha".to_owned()],
            },
            RecommendationContentType::Illust,
            t_half + day,
            None,
        )
        .unwrap();
    let dislikes = store
        .load_soft_dislikes("u1", Some(RecommendationContentType::Illust))
        .unwrap();
    let author_pen = dislikes
        .iter()
        .find(|d| d.target_kind == SoftDislikeTargetKind::Author && d.target_key == "55")
        .unwrap()
        .penalty;
    assert!((author_pen - 2.4).abs() < 1e-9);

    // Undo tok2 restores author penalty back to 1.2 and removes work 202.
    store.undo_soft_dislike(&tok2).unwrap();
    let after_undo = store
        .load_soft_dislikes("u1", Some(RecommendationContentType::Illust))
        .unwrap();
    let author_pen_after = after_undo
        .iter()
        .find(|d| d.target_kind == SoftDislikeTargetKind::Author && d.target_key == "55")
        .unwrap()
        .penalty;
    assert!((author_pen_after - 1.2).abs() < 1e-9);
    assert!(!after_undo.iter().any(|d| d.target_key == "202"));
    // Work 201 TTL check: visible within 90d, hidden after 91d.
    assert!(store
        .load_disliked_work_ids("u1", RecommendationContentType::Illust, t_half + 89 * day)
        .unwrap()
        .contains(&201));
    assert!(!store
        .load_disliked_work_ids("u1", RecommendationContentType::Illust, t_half + 91 * day)
        .unwrap()
        .contains(&201));
    store.undo_soft_dislike(&tok1).unwrap();
    assert!(store
        .load_soft_dislikes("u1", Some(RecommendationContentType::Illust))
        .unwrap()
        .is_empty());

    // 3. Seed cache 6h TTL + 24-entry LRU eviction.
    for i in 1..=26 {
        store
            .write_seed_cache_json("u1", i, &format!("[{i}]"), t_half + i * 1_000_000)
            .unwrap();
    }
    assert_eq!(
        store
            .read_seed_cache_json("u1", 1, t_half + 30_000_000)
            .unwrap(),
        None,
        "oldest seed evicted beyond 24"
    );
    assert_eq!(
        store
            .read_seed_cache_json("u1", 26, t_half + 30_000_000)
            .unwrap(),
        Some("[26]".to_owned())
    );
    assert_eq!(
        store
            .read_seed_cache_json("u1", 26, t_half + 26 * 1_000_000 + 7 * 3600 * 1_000_000)
            .unwrap(),
        None,
        "expired beyond 6h TTL"
    );

    // 4. Impressions UPSERT + build_profile_and_skip_from_db direct bridge.
    store
        .record_signal(&make_signal(
            "u1",
            101,
            10,
            RecommendationSignalKind::Bookmark,
            4.5,
            &["cyberpunk", "neon"],
            t_half,
        ))
        .unwrap();
    let imp_entity = ImpressionEntityInput {
        work_id: 500,
        author_id: 88,
        tags: vec!["mecha".to_owned()],
    };
    for step in 0..3 {
        store
            .record_entity_impressions(
                "u1",
                std::slice::from_ref(&imp_entity),
                RecommendationContentType::Illust,
                t_half + step * 1_000,
            )
            .unwrap();
    }
    store
        .record_entity_impressions(
            "u1",
            &[
                ImpressionEntityInput {
                    work_id: 501,
                    author_id: 88,
                    tags: vec!["mecha".to_owned()],
                },
                ImpressionEntityInput {
                    work_id: 502,
                    author_id: 88,
                    tags: vec!["mecha".to_owned()],
                },
            ],
            RecommendationContentType::Illust,
            t_half + 4_000,
        )
        .unwrap();

    let fold = TagFoldTable::new();
    let mutes = MuteFilter::default();
    let direct_profile = store
        .build_profile_from_db(
            "u1",
            RecommendationContentType::Illust,
            t_half,
            Some(&fold),
            Some(&mutes),
        )
        .unwrap();
    let (profile, skip, imps) = store
        .build_profile_and_skip_from_db(
            "u1",
            RecommendationContentType::Illust,
            t_half,
            14 * day,
            &HashSet::new(),
            Some(&fold),
            Some(&mutes),
        )
        .unwrap();
    assert_eq!(direct_profile, profile);
    assert!(profile.tag_weights.contains_key("cyberpunk"));
    assert!(profile.author_weights.contains_key(&10));
    assert_eq!(imps.len(), 3);
    assert_eq!(
        imps.iter().find(|i| i.work_id == 500).unwrap().show_count,
        3
    );
    assert!(skip.author_skip_rates.get(&88).copied().unwrap_or(0.0) > 0.0);

    // 5. rebuild_signals_from_sources keeps Bookmark while replacing Dwell.
    store
        .rebuild_signals_from_sources(
            "u1",
            &[make_signal(
                "u1",
                999,
                20,
                RecommendationSignalKind::WatchLater,
                3.0,
                &["watercolor"],
                t_half,
            )],
            t_half + 100,
        )
        .unwrap();
    let after_rebuild = store
        .load_recent_signals("u1", RecommendationContentType::Illust, 10)
        .unwrap();
    assert!(after_rebuild
        .iter()
        .any(|s| s.work_id == 101 && s.signal_kind == RecommendationSignalKind::Bookmark));
    assert!(after_rebuild
        .iter()
        .any(|s| s.work_id == 999 && s.signal_kind == RecommendationSignalKind::WatchLater));
    assert!(!after_rebuild
        .iter()
        .any(|s| s.work_id == 100 && s.signal_kind == RecommendationSignalKind::Dwell));
    assert_eq!(
        store
            .read_account_meta("u1")
            .unwrap()
            .last_rebuilt_at_micros,
        Some(t_half + 100)
    );

    // 6. Backup export/merge/replace + clear_ephemeral_caches vs clear_account_data.
    store
        .add_suppression(
            "u1",
            &ProfileSuppression {
                content_type: RecommendationContentType::Illust,
                target_kind: ProfileSuppressionKind::Tag,
                target_key: "spam".to_owned(),
                display_label: "spam".to_owned(),
                created_at_micros: t_half,
            },
        )
        .unwrap();
    let backup = RecommendationBackupData {
        soft_dislikes: vec![SoftDislikeEntry {
            content_type: RecommendationContentType::Illust,
            target_kind: SoftDislikeTargetKind::Tag,
            target_key: "gore".to_owned(),
            display_label: "gore".to_owned(),
            penalty: 2.0,
            created_at_micros: t_half,
        }],
        suppressions: vec![],
    };
    store.merge_backup("u1", &backup).unwrap();
    let exported = store.export_backup("u1").unwrap();
    assert_eq!(exported.soft_dislikes.len(), 1);
    assert_eq!(exported.suppressions.len(), 1);

    store.clear_ephemeral_caches("u1").unwrap();
    assert_eq!(
        store
            .read_account_meta("u1")
            .unwrap()
            .last_rebuilt_at_micros,
        None
    );
    assert_eq!(store.export_backup("u1").unwrap().soft_dislikes.len(), 1);

    store.clear_account_data("u1", t_half + 500).unwrap();
    assert!(store.export_backup("u1").unwrap().is_empty());
    assert_eq!(
        store
            .read_account_meta("u1")
            .unwrap()
            .bookmark_warmup_at_micros,
        Some(t_half + 500)
    );
}

#[test]
fn concurrent_multithread_wal_access_without_busy() {
    let dir = TempDirGuard::new("concurrent");
    let store = Arc::new(HistoryStore::open_file(dir.join("history.db")));
    store.database().ensure_open().unwrap();

    std::thread::scope(|s| {
        for t in 0..4 {
            let store = Arc::clone(&store);
            s.spawn(move || {
                for i in 1..=25 {
                    let cid = (t * 100 + i) as i64;
                    let rec = make_history_record(
                        "acc",
                        HistoryContentType::Illust,
                        cid,
                        cid * 1000,
                        &format!("Work {cid}"),
                        "Artist",
                        Some(t as i64 + 1),
                        Some("tag"),
                    );
                    store.commit_view(&rec, true, true, 1000).unwrap();
                    let _ = store.page("acc", None, None, None, 10).unwrap();
                }
            });
        }
    });

    assert_eq!(store.count("acc", None).unwrap(), 100);
    assert_eq!(store.outbox_hint("acc").unwrap().count, 100);
}

#[test]
fn concurrent_fresh_file_open_and_legacy_migration_serialize_cleanly() {
    let dir = TempDirGuard::new("fresh-concurrent");
    let history_path = dir.join("fresh_history.db");
    let barrier = Arc::new(std::sync::Barrier::new(6));

    std::thread::scope(|s| {
        for t in 0..6 {
            let p = history_path.clone();
            let b = Arc::clone(&barrier);
            s.spawn(move || {
                let store = HistoryStore::open_file(p);
                b.wait();
                store.database().ensure_open().unwrap();
                let rec = make_history_record(
                    "acc",
                    HistoryContentType::Illust,
                    (t + 1) as i64,
                    ((t + 1) * 1000) as i64,
                    &format!("Fresh {t}"),
                    "Artist",
                    Some(t as i64 + 1),
                    None,
                );
                store.upsert(&rec).unwrap();
            });
        }
    });

    let verify = HistoryStore::open_file(&history_path);
    assert_eq!(verify.count("acc", None).unwrap(), 6);

    // Concurrent first-open calls on one ActionStore run legacy migration single-flight.
    let feeds_path = dir.join("legacy_feeds.db");
    let actions_path = dir.join("actions_concurrent.db");
    {
        let conn = Connection::open(&feeds_path).unwrap();
        conn.execute_batch(
            "CREATE TABLE feed_snapshots (
                account_id TEXT NOT NULL, feed_key TEXT NOT NULL,
                ids TEXT NOT NULL, entities TEXT NOT NULL, cursor TEXT,
                saved_at INTEGER NOT NULL, snapshot_version INTEGER NOT NULL DEFAULT 1,
                PRIMARY KEY (account_id, feed_key)
            );
            CREATE TABLE action_queue (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                owner TEXT NOT NULL, type TEXT NOT NULL, dedupe_key TEXT NOT NULL,
                payload TEXT NOT NULL, status TEXT NOT NULL,
                attempt INTEGER NOT NULL DEFAULT 0, next_attempt_at INTEGER,
                created_at INTEGER NOT NULL
            );
            INSERT INTO action_queue (owner, type, dedupe_key, payload, status, attempt, next_attempt_at, created_at)
            VALUES ('u1', 'bookmark', 'k:1', '{\"id\":1}', 'pending', 0, NULL, 100);
            PRAGMA user_version = 2;",
        )
        .unwrap();
    }
    let feeds = Arc::new(FeedStore::open_file(&feeds_path));
    let actions = Arc::new(ActionStore::open_file(
        &actions_path,
        Some(Arc::clone(&feeds)),
    ));
    let migrate_barrier = Arc::new(std::sync::Barrier::new(4));
    std::thread::scope(|s| {
        for _ in 0..4 {
            let a = Arc::clone(&actions);
            let b = Arc::clone(&migrate_barrier);
            s.spawn(move || {
                b.wait();
                let rows = a.list_for("u1").unwrap();
                assert_eq!(rows.len(), 1);
            });
        }
    });
}

#[test]
fn migrate_legacy_db_file_checkpoints_wal_and_is_idempotent() {
    let dir = TempDirGuard::new("legacy-handoff");
    let src = dir.join("legacy/watchlater.db");
    let dst = dir.join("support/databases/watchlater.db");
    std::fs::create_dir_all(src.parent().unwrap()).unwrap();

    // Missing source is a clean no-op.
    assert!(!parfait_storage::migrate_legacy_db_file(&src, &dst).unwrap());
    assert!(!dst.exists());

    // Populate a WAL-mode legacy DB and leave active WAL frames before closing.
    {
        let store = WatchLaterStore::open_file(&src);
        store.add("u1", 77, 1000, r#"{"id":77}"#).unwrap();
        store.add("u1", 88, 2000, r#"{"id":88}"#).unwrap();
        store.close();
    }

    assert!(parfait_storage::migrate_legacy_db_file(&src, &dst).unwrap());
    assert!(dst.exists());
    assert!(!dst.with_extension("migrating.tmp").exists());

    // Re-running when target already exists is a no-op and keeps target intact.
    {
        let target = WatchLaterStore::open_file(&dst);
        let rows = target.list("u1").unwrap();
        assert_eq!(
            rows.iter().map(|r| r.illust_id).collect::<Vec<_>>(),
            vec![88, 77]
        );
        target.add("u1", 99, 3000, r#"{"id":99}"#).unwrap();
        target.close();
    }
    assert!(!parfait_storage::migrate_legacy_db_file(&src, &dst).unwrap());
    {
        let target = WatchLaterStore::open_file(&dst);
        assert_eq!(target.list("u1").unwrap().len(), 3);
    }

    // Non-WAL (DELETE journal mode) database migrates cleanly (`log = -1, checkpointed = -1`).
    let delete_src = dir.join("legacy/delete_mode.db");
    let delete_dst = dir.join("support/databases/delete_mode.db");
    {
        let conn = Connection::open(&delete_src).unwrap();
        conn.execute_batch("CREATE TABLE kv (k TEXT PRIMARY KEY); INSERT INTO kv VALUES ('ok');")
            .unwrap();
    }
    assert!(parfait_storage::migrate_legacy_db_file(&delete_src, &delete_dst).unwrap());
    assert!(delete_dst.exists());

    // An open WAL transaction blocking `PRAGMA wal_checkpoint(TRUNCATE)` fails loudly
    // and leaves `to` absent instead of silently dropping uncheckpointed WAL frames.
    let busy_src = dir.join("legacy/busy_wal.db");
    let busy_dst = dir.join("support/databases/busy_wal.db");
    {
        let store = WatchLaterStore::open_file(&busy_src);
        store.add("u1", 1, 1000, r#"{"id":1}"#).unwrap();
        store.close();
    }
    let blocker = Connection::open(&busy_src).unwrap();
    blocker
        .execute_batch(
            "BEGIN IMMEDIATE;
             INSERT INTO watch_later_entries (account_id, illust_id, added_at, payload)
             VALUES ('u1', 2, 2000, '{\"id\":2}');",
        )
        .unwrap();
    let err = parfait_storage::migrate_legacy_db_file(&busy_src, &busy_dst).unwrap_err();
    assert!(
        matches!(err, StorageError::Io(_)),
        "expected StorageError::Io on blocked WAL checkpoint, got {err:?}"
    );
    assert!(
        !busy_dst.exists(),
        "destination must not be created when WAL checkpoint fails"
    );
    blocker.execute_batch("ROLLBACK;").unwrap();
    drop(blocker);

    // Once the blocker releases, migration succeeds cleanly without leftover temp files.
    assert!(parfait_storage::migrate_legacy_db_file(&busy_src, &busy_dst).unwrap());
    assert!(busy_dst.exists());
    let leftovers: Vec<_> = std::fs::read_dir(busy_dst.parent().unwrap())
        .unwrap()
        .filter_map(|e| e.ok())
        .filter(|e| e.file_name().to_string_lossy().contains(".migrating."))
        .collect();
    assert!(leftovers.is_empty(), "leftover temp files: {leftovers:?}");
}

#[test]
fn storage_is_closed_stays_false_until_active_query_drops_and_bounds_wal() {
    use parfait_storage::{StorageDatabase, RAW_SCHEMA};
    use std::sync::Barrier;

    let tmp = TempDirGuard::new("wal_bounds");
    let path = tmp.join("wal_bounds.db");
    let db = Arc::new(StorageDatabase::file(&path, RAW_SCHEMA));

    // Verify bounded WAL pragmas are applied on on-disk databases.
    let (autocheckpoint, size_limit): (i64, i64) = db
        .with_conn(|conn| {
            let ac: i64 = conn.query_row("PRAGMA wal_autocheckpoint", [], |r| r.get(0))?;
            let jl: i64 = conn.query_row("PRAGMA journal_size_limit", [], |r| r.get(0))?;
            Ok((ac, jl))
        })
        .unwrap();
    assert_eq!(autocheckpoint, 250);
    assert_eq!(size_limit, 4 * 1024 * 1024);

    // Hold the connection mutex in one thread while another calls close():
    // lock-free is_closed() must remain false until close() acquires the lock
    // and drops the SQLite handle.
    let entered = Arc::new(Barrier::new(2));
    let release = Arc::new(Barrier::new(2));
    let db_holder = Arc::clone(&db);
    let entered_h = Arc::clone(&entered);
    let release_h = Arc::clone(&release);
    let holder = std::thread::spawn(move || {
        db_holder
            .with_conn(|_| {
                entered_h.wait();
                release_h.wait();
                Ok(())
            })
            .unwrap();
    });

    entered.wait();
    let closer_started = Arc::new(Barrier::new(2));
    let closer_started_t = Arc::clone(&closer_started);
    let db_closer = Arc::clone(&db);
    let closer = std::thread::spawn(move || {
        closer_started_t.wait();
        db_closer.close();
    });
    // Wait until the closer thread is running and about to block on the mutex.
    closer_started.wait();
    for _ in 0..8 {
        std::thread::yield_now();
    }
    std::thread::sleep(std::time::Duration::from_millis(10));
    assert!(
        !db.is_closed(),
        "is_closed() must stay false while with_conn holds the connection"
    );
    release.wait();
    holder.join().unwrap();
    closer.join().unwrap();
    assert!(db.is_closed());
}

#[test]
fn recommendation_recent_index_and_legacy_v2_upgrade_avoid_temp_btree_and_enforce_caps() {
    let dir = TempDirGuard::new("rec-index-upgrade");
    let rec_path = dir.join("rec_legacy_v2.db");
    {
        let conn = Connection::open(&rec_path).unwrap();
        conn.execute_batch(
            "CREATE TABLE rec_signal_events (
                id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
                account_id TEXT NOT NULL,
                content_type TEXT NOT NULL,
                work_subtype TEXT NOT NULL DEFAULT 'unknown',
                work_id INTEGER NOT NULL,
                author_id INTEGER NOT NULL DEFAULT 0,
                author_name TEXT NOT NULL DEFAULT '',
                signal_kind TEXT NOT NULL,
                weight REAL NOT NULL,
                tags_text TEXT,
                occurred_at INTEGER NOT NULL
            );
            CREATE UNIQUE INDEX rec_signal_events_identity
            ON rec_signal_events (account_id, content_type, work_id, signal_kind);
            CREATE INDEX rec_signal_events_recent
            ON rec_signal_events (account_id, content_type, occurred_at DESC);
            CREATE TABLE rec_soft_dislikes (
                account_id TEXT NOT NULL, content_type TEXT NOT NULL,
                target_kind TEXT NOT NULL, target_key TEXT NOT NULL,
                display_label TEXT NOT NULL DEFAULT '', penalty REAL NOT NULL,
                created_at INTEGER NOT NULL,
                PRIMARY KEY (account_id, content_type, target_kind, target_key)
            );
            CREATE TABLE rec_profile_suppressions (
                account_id TEXT NOT NULL, content_type TEXT NOT NULL,
                target_kind TEXT NOT NULL, target_key TEXT NOT NULL,
                display_label TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL,
                PRIMARY KEY (account_id, content_type, target_kind, target_key)
            );
            CREATE TABLE rec_impressions (
                account_id TEXT NOT NULL, content_type TEXT NOT NULL,
                work_id INTEGER NOT NULL, author_id INTEGER NOT NULL DEFAULT 0,
                tags_text TEXT, last_shown_at INTEGER NOT NULL,
                show_count INTEGER NOT NULL DEFAULT 1,
                PRIMARY KEY (account_id, content_type, work_id)
            );
            CREATE INDEX rec_impressions_lru
            ON rec_impressions (account_id, content_type, last_shown_at DESC);
            CREATE TABLE rec_seed_cache (
                account_id TEXT NOT NULL, seed_work_id INTEGER NOT NULL,
                fetched_at INTEGER NOT NULL, payload_json TEXT NOT NULL,
                PRIMARY KEY (account_id, seed_work_id)
            );
            CREATE TABLE rec_account_meta (
                account_id TEXT NOT NULL PRIMARY KEY,
                bookmark_warmup_at INTEGER, last_rebuilt_at INTEGER
            );
            PRAGMA user_version = 2;",
        )
        .unwrap();
    }

    let store = RecommendationStore::open_file(&rec_path);
    store.database().ensure_open().unwrap();
    let plan = store
        .database()
        .explain_query_plan(
            "SELECT id FROM rec_signal_events
             WHERE account_id = ?1 AND content_type = ?2
             ORDER BY occurred_at DESC, id DESC
             LIMIT -1 OFFSET 2000",
            &[&"u1", &"illust"],
        )
        .unwrap();
    assert!(
        plan.iter().any(|s| s.contains("rec_signal_events_recent"))
            && !plan.iter().any(|s| s.contains("TEMP B-TREE")),
        "expected covering rec_signal_events_recent without temp B-tree: {plan:?}"
    );

    // Exact cap enforcement via gated pruning: 2005 signals prune to exactly 2000.
    let base_ts = 1_700_000_000_000_000i64;
    let batch: Vec<_> = (1..=2005i64)
        .map(|i| {
            make_signal(
                "u1",
                i,
                i,
                RecommendationSignalKind::Bookmark,
                3.0,
                &["tag"],
                base_ts + i,
            )
        })
        .collect();
    store.record_signals_batch(&batch).unwrap();
    let loaded = store
        .load_recent_signals("u1", RecommendationContentType::Illust, 2500)
        .unwrap();
    assert_eq!(loaded.len(), 2000);
    assert_eq!(loaded[0].work_id, 2005);
    assert_eq!(loaded[1999].work_id, 6);

    // One more individual write still maintains exact 2000 cap.
    store
        .record_signal(&make_signal(
            "u1",
            2006,
            2006,
            RecommendationSignalKind::Bookmark,
            3.0,
            &["tag"],
            base_ts + 2006,
        ))
        .unwrap();
    let loaded_after = store
        .load_recent_signals("u1", RecommendationContentType::Illust, 2500)
        .unwrap();
    assert_eq!(loaded_after.len(), 2000);
    assert_eq!(loaded_after[0].work_id, 2006);
    assert_eq!(loaded_after[1999].work_id, 7);
}

#[test]
fn actions_ensure_indexes_upgrades_legacy_v1_without_version_bump_and_removes_temp_btrees() {
    let dir = TempDirGuard::new("actions-ensure-indexes");
    let actions_path = dir.join("actions.db");

    // Seed an existing v1 database with only the legacy `aq_ready` index.
    {
        let conn = Connection::open(&actions_path).unwrap();
        conn.execute_batch(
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
            ON action_queue(owner, status, next_attempt_at);
            PRAGMA user_version = 1;",
        )
        .unwrap();
    }

    let store = ActionStore::open_file(&actions_path, None);
    store.database().ensure_open().unwrap();
    let ver: i32 = store
        .database()
        .with_conn(|c| Ok(c.query_row("PRAGMA user_version", [], |r| r.get(0))?))
        .unwrap();
    assert_eq!(ver, 1);

    let next_ready_plan = store
        .database()
        .explain_query_plan(
            "SELECT id, owner, type, dedupe_key, payload, status, attempt, next_attempt_at, created_at
             FROM action_queue
             WHERE owner = ?1 AND status = ?2 AND (next_attempt_at IS NULL OR next_attempt_at <= ?3)
             ORDER BY id ASC
             LIMIT 1",
            &[&"u1", &"pending", &1_000i64],
        )
        .unwrap();
    assert!(
        next_ready_plan.iter().any(|s| s.contains("aq_ready_id"))
            && !next_ready_plan.iter().any(|s| s.contains("TEMP B-TREE")),
        "expected aq_ready_id without TEMP B-TREE for next_ready: {next_ready_plan:?}"
    );

    let list_for_plan = store
        .database()
        .explain_query_plan(
            "SELECT id, owner, type, dedupe_key, payload, status, attempt, next_attempt_at, created_at
             FROM action_queue
             WHERE owner = ?1
             ORDER BY id ASC",
            &[&"u1"],
        )
        .unwrap();
    assert!(
        list_for_plan.iter().any(|s| s.contains("aq_owner_id"))
            && !list_for_plan.iter().any(|s| s.contains("TEMP B-TREE")),
        "expected aq_owner_id without TEMP B-TREE for list_for: {list_for_plan:?}"
    );

    let dedupe_plan = store
        .database()
        .explain_query_plan(
            "DELETE FROM action_queue
             WHERE owner = ?1 AND dedupe_key = ?2 AND status = ?3",
            &[&"u1", &"k1", &"pending"],
        )
        .unwrap();
    assert!(
        dedupe_plan.iter().any(|s| s.contains("aq_dedupe")),
        "expected aq_dedupe for delete_pending: {dedupe_plan:?}"
    );

    let recover_update_plan = store
        .database()
        .explain_query_plan(
            "UPDATE action_queue SET status = ?1 WHERE status = 'running'",
            &[&"pending"],
        )
        .unwrap();
    assert!(
        recover_update_plan.iter().any(|s| s.contains("aq_running")),
        "expected partial index aq_running for recover_interrupted: {recover_update_plan:?}"
    );

    let next_pending_plan = store
        .database()
        .explain_query_plan(
            "SELECT MIN(COALESCE(next_attempt_at, 0)) AS due
             FROM action_queue
             WHERE owner = ?1 AND status = ?2",
            &[&"u1", &"pending"],
        )
        .unwrap();
    assert!(
        next_pending_plan
            .iter()
            .any(|s| s.contains("COVERING INDEX")),
        "expected covering index for next_pending_at: {next_pending_plan:?}"
    );
}

#[test]
fn history_ensure_indexes_upgrades_outbox_order_without_version_bump_or_temp_btree() {
    let dir = TempDirGuard::new("history-outbox-index");
    let history_path = dir.join("history.db");

    // Seed an existing v4 history.db with the old `(account_id, next_attempt_at, last_viewed_at)`
    // index column order.
    {
        let conn = Connection::open(&history_path).unwrap();
        conn.execute_batch(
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
            CREATE INDEX history_records_type_order
            ON history_records (account_id, content_type, last_viewed_at DESC, id DESC);
            CREATE INDEX history_records_author
            ON history_records (account_id, author_id, last_viewed_at DESC, id DESC);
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
            ON pixiv_history_outbox (account_id, next_attempt_at, last_viewed_at);
            PRAGMA user_version = 4;",
        )
        .unwrap();
    }

    let store = HistoryStore::open_file(&history_path);
    store.database().ensure_open().unwrap();
    let ver: i32 = store
        .database()
        .with_conn(|c| Ok(c.query_row("PRAGMA user_version", [], |r| r.get(0))?))
        .unwrap();
    assert_eq!(ver, 4);

    let pending_plan = store
        .database()
        .explain_query_plan(
            "SELECT account_id, content_type, content_id, duration_ms,
                    last_viewed_at, attempts, next_attempt_at
             FROM pixiv_history_outbox
             WHERE account_id = ?1 AND (next_attempt_at IS NULL OR next_attempt_at <= ?2)
             ORDER BY last_viewed_at ASC
             LIMIT ?3",
            &[&"u1", &1_000i64, &50i64],
        )
        .unwrap();
    assert!(
        pending_plan
            .iter()
            .any(|s| s.contains("pixiv_history_outbox_ready"))
            && !pending_plan.iter().any(|s| s.contains("TEMP B-TREE")),
        "expected pixiv_history_outbox_ready without TEMP B-TREE: {pending_plan:?}"
    );

    let hint_plan = store
        .database()
        .explain_query_plan(
            "SELECT COUNT(*) AS cnt,
                    COALESCE(SUM(CASE WHEN next_attempt_at IS NULL THEN 1 ELSE 0 END), 0) AS ready_cnt,
                    MIN(next_attempt_at) AS next_at
             FROM pixiv_history_outbox
             WHERE account_id = ?1",
            &[&"u1"],
        )
        .unwrap();
    assert!(
        hint_plan
            .iter()
            .any(|s| s.contains("COVERING INDEX pixiv_history_outbox_ready")),
        "expected covering pixiv_history_outbox_ready for outbox_hint: {hint_plan:?}"
    );
}
