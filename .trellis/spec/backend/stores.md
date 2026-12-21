---
prefix: STORE
applies_to:
  - lib/core/entity/**
  - lib/core/bookmark/**
  - lib/core/user/**
  - lib/core/mutation/**
  - lib/core/actionqueue/**
  - lib/core/comments/**
  - lib/core/watchlist/**
  - lib/core/auth/account_lifecycle_wiring.dart
  - lib/core/auth/account_store.dart
  - lib/core/illust/**
  - lib/core/paging/**
  - lib/core/series/**
  - lib/core/novel/**
reviewed: 2026-12-09
---

# Stores, mutations and the account boundary

## Contents

- [Providers and canonical stores](#providers-and-canonical-stores)
- [Optimistic toggles](#optimistic-toggles)
- [Mutation ownership](#mutation-ownership)
- [Account boundary](#account-boundary)

## Providers and canonical stores

### STORE-01 Providers behind an error state do not retry
- **Rule:** A `FutureProvider` or throwing `AsyncNotifier` behind a page
  with its own error state and retry button sets `retry: noRetry` and is
  listed in `test/provider_retry_test.dart`. Controllers that catch into
  their state need nothing; a provider read only through `.value` or
  `hasError` keeps the default, which recovers by itself.
- **Why:** Riverpod's default retry backs off ten times (about 38 s) and
  keeps the value an `AsyncLoading` that `when` renders as loading, so
  the account page, search trends, watchlists and bookmark tags spun
  instead of showing their error.
- **Check:** `test/provider_retry_test.dart` "providers behind an error state do not retry", `test/server_display_settings_test.dart` "no usable account fails at once, without a retry backoff", `test/novel_reader_chrome_test.dart` "a failed detail reaches the error state at once"
- **Code:** `lib/core/errors/no_retry.dart`

### STORE-02 Entities have one canonical copy
- **Rule:** Illusts, users, comments, bookmark and follow state live in
  their account-scoped store; feeds hold ordered ids only. Pages never
  keep a local copy of an entity or a bookmark/follow flag. After a merge,
  read the entity back with `store.get(id)`. `BookmarkStore` and
  `FollowStore` stay sparse (omitting unseen default-`false` remote entries),
  treat matching confirmed remote merges as no-ops, dispatch O(1) per-key
  notifications (`KeyedStateListeners` / `watchKeyedEntry`) to avoid O(N)
  button selector fan-out, and entity stores (`IllustStore`, `NovelStore`,
  `UserStore`) skip redundant copies when a merge produces no field change.
  Feed/card filtering consumers watch `effectiveMutesProvider`
  (`MuteFilterSnapshot`, value-equatable) rather than full `muteStoreProvider`,
  isolating feed rebuilds from mute-management metadata (`pending`, `loading`,
  `error`).
- **Why:** Cards, the detail page and the viewer showed different data for
  the same work; dense `false` maps, full-map `.select` fan-out, and full-store
  mute subscriptions caused unnecessary O(N) rebuilds on every page load,
  bookmark/follow tap, or mute toggle.
- **Check:** `test/illust_store_test.dart` "merges entities keyed by ID without duplicates", `test/bookmark_store_test.dart` "a page of snapshots lands as one write, a repeat as none" "keyed listeners fire only for mutated keys and confirmed matches are no-ops", `test/mute_store_test.dart` "effectiveMutesProvider ignores empty hydrate and pending sync flags"
- **Code:** `lib/core/entity/illust_store.dart`, `lib/core/user/user_store.dart`, `lib/core/bookmark/bookmark_store.dart`, `lib/core/user/follow_store.dart`, `lib/core/mutation/keyed_state_listeners.dart`, `lib/core/mute/mute_store.dart`

### STORE-03 Every IllustEntity field has a merge decision per source
- **Rule:** `IllustStore.mergeAll` is the only write path for API payloads,
  and a feed payload is sparse while a detail payload is authoritative. A
  new `IllustEntity` field gets an explicit decision for both
  `EntityMergeSource.feed` and `.detail` plus a test. Current decisions:

  | Field | Feed | Detail |
  |---|---|---|
  | `isBookmarked` | `BookmarkStore` decides | `BookmarkStore` decides |
  | `user.isFollowed` | forwarded to `FollowStore`, which decides | same |
  | page URLs | keep old when empty | incoming wins |
  | `caption`, `tags` | keep old when empty | incoming, even empty |
  | `visible` | `new && old` | incoming |
  | `pageCount` | `max(new, old)` | incoming |
  | series | incoming only when the payload has the key | same |

  Merges with `fromLocalCache: true` (cold-start snapshots, cached recommendation
  seeds) never advance `receivedAt`, never overwrite entities already fetched from
  the network in this session, and only forward bookmark/follow flags for IDs not
  yet known to `BookmarkStore`/`FollowStore`.

- **Why:** Feed refreshes stripped viewer and download URLs and erased
  multi-page counts; a snapshot without the series key forgot the series.
  The parser dropped `user.is_followed`, so the detail page showed a
  followed author as not followed until their profile was opened. Without
  the `fromLocalCache` guard, cached recommendation seeds forwarded stale
  `isBookmarked: false` with `snapshotRevision: null` and overwrote locally
  confirmed bookmarks.
- **Check:** `test/illust_store_test.dart` "feed merge does not regress caption/tags/pageCount" "detail merge may overwrite empty caption/tags, visible=false, smaller pageCount" "a payload that does not mention series keeps the known one"; `test/follow_actions_test.dart` "a work's payload brings its author's follow"; `test/recommendation_mixer_test.dart` "dual-network fuses In-Network follow and related seeds, filters subtype, respects cache freshness and 429 fail-open"
- **Code:** `lib/core/entity/illust_store.dart`

### STORE-04 Mutation stores never read entity stores
- **Rule:** `BookmarkStore` and `FollowStore` push confirmed changes to
  entity stores through the `onConfirmed` callback; they never `ref.read`
  the entity store.
- **Why:** The reverse read created a Riverpod circular dependency at
  runtime.
- **Check:** `test/architecture/layering_and_hygiene_test.dart` "STORE-04 mutation stores never read or import entity stores"
- **Code:** `lib/core/user/user_store.dart`, `lib/core/user/follow_store.dart`, `lib/core/bookmark/bookmark_store.dart`, `lib/core/mutation`

### STORE-05 Detail controllers do not watch the store they write
- **Rule:** A detail controller that merges into `UserStore` or
  `IllustStore` reads its initial snapshot with `ref.read` and watches
  only the current-account boundary. A fetch into either store captures
  the revisions of the state its payload carries before the request and
  passes them to the merge: `UserStore.followRevisionNow()` for users,
  `IllustStore.revisionNow()` (bookmark and follow) for works.
- **Why:** Watching the whole store made the controller's own merge
  invalidate it: an unbounded detail-request loop. A revision read after
  the response gates nothing: a late payload undid a change confirmed
  while it was in flight.
- **Check:** manual
- **Code:** `lib/core/user`, `lib/core/illust`

### STORE-16 A page's providers go with the page
- **Rule:** A family keyed by what one page shows (a work, a user, a
  query, a series) is `autoDispose`. The page's subscriptions keep it,
  paused ones too, and a reopened page builds it again. A tab view whose
  tabs hold such a family keeps its tab bodies alive. Only the home tabs'
  families, which keep their place across visits, stay for the session;
  the check lists them. A notifier registers `ref.onDispose` in every
  `build`: a rebuild runs the previous build's callbacks and drops them.
  A request cancelled while its body parses fails as `ApiCancelled`, so
  the closed page's code never reads its disposed `ref`.
- **Why:** Kept for the session, a reopened work was never rebuilt, so
  its detail never refreshed past `illustDetailFreshness`. Profiles,
  comments and searches showed the first visit's list, and instances
  piled up. A feed that registered its dispose callback once stopped
  cancelling its request on dispose after its first rebuild. The parse
  runs on the data worker after the transport's last cancel check; a
  page closed meanwhile went on to its disposed `ref` and threw.
- **Check:** `test/provider_retry_test.dart` "only the home tab families outlive their pages", `test/illust_detail_controller_test.dart` "a fresh full list payload is Ready with no request; reopened stale, it refreshes behind it", `test/feed_generation_commit_test.dart` "dispose fences a response without reading the disposed ref, after a rebuild too", `test/pixiv_http_client_test.dart` "cancellation in flight or during the parse surfaces ApiCancelled"
- **Code:** `lib/core/paging/paged_feed_controller.dart`, `lib/features/bookmark/bookmark_tags_page.dart`, `lib/core/network/pixiv_http_client.dart`

## Optimistic toggles

### STORE-06 Show the wish, confirm only on commit
- **Rule:** Bookmark, follow and watchlist entries keep the confirmed
  value apart from `wish`; widgets render `entry.shown`. Only `commit`
  changes the confirmed value, and only confirmed changes reach entity
  stores. `fail` rolls back to the confirmed value with the classified
  error, unless the user already tapped away (then `cancelled`, silent).
- **Why:** Waiting for the server made every tap feel dead; publishing
  unconfirmed values leaked failed writes into other pages.
- **Check:** `test/bookmark_flow_test.dart` "the shown value flips before the server answers" "failure restores the confirmed icon and surfaces error (R5)" "a failure the user already tapped away from stays silent"
- **Code:** `lib/core/bookmark`, `lib/core/user/follow_store.dart`, `lib/core/watchlist`

### STORE-07 One request per target; the last tap wins
- **Rule:** A tap on an unsettled entry only records the wish; `settleToggle` sends one follow-up after commit if the wish differs, never sending the opposite request in flight. Re-adding after a delete restores deleted visibility/tags; a fresh quick-bookmark applies `defaultBookmarkRestrictProvider` and up to 10 deduplicated cached work tags when `bookmarkAttachWorkTagsProvider` is enabled. The edit sheet offers one-tap cached work tags (`BookmarkTagEditorBody`, capped at `kMaxBookmarkTags = 10`) and seeds new bookmarks from those defaults; uncategorized bookmarks stay reachable via `kUncategorizedBookmarkTag` (`'未分類'`) in `ProfileFilterBar` and `BookmarkTagsPage` even when user tags are empty.
- **Why:** Two in-flight writes can reorder on the server; tapping back mid-delete used to lose privacy, and users need default privacy, work-tag auto-attach, and uncategorized filtering.
- **Check:** `test/bookmark_flow_test.dart` "an odd number of taps sends only the first request" "an even number of taps follows up once the first answers" "tapping back mid-delete keeps a private bookmark private" "fresh toggle applies defaultBookmarkRestrict and bookmarkAttachWorkTags without overriding undo restore"; `test/bookmark_switch_button_test.dart` "bookmark sheet offers work tags and seeds new bookmarks from defaults"
- **Code:** `lib/core/mutation/mutation_models.dart`, `lib/core/bookmark/bookmark_actions.dart`, `lib/core/bookmark/bookmark_models.dart`, `lib/app/widgets/bookmark_work_tags_section.dart`, `lib/features/bookmark/bookmark_tags_page.dart`, `lib/features/profile/profile_filter_bar.dart`, `lib/features/profile/bookmark_tag_feed_page.dart`

### STORE-08 Queued intents can be taken back, running ones cannot
- **Rule:** A connectivity failure queues the intent and marks the entry
  `queued`. A tap on a queued entry calls `ActionQueue.dropPending`; a row
  already running cannot be dropped and the tap is ignored.
  `markRunning` claims only a still-pending row. When a queued row fails
  permanently (`maxAttempts` exhausted or unknown handler), `ActionQueue`
  notifies permanent-failure listeners so `action_bootstrap` rolls back the
  still-queued store entry (`failQueued`), keeping taps and remote snapshots
  unblocked while reporting the error silently (`FB-10`). `ActionQueue`
  exposes `pendingCount`, `changes`, and `clearPending` (which drops
  non-running rows while protecting `running` rows), backing a conditional
  pending-actions row (`actionQueuePendingCountProvider`) on
  `MeDashboardPage` with retry and clear actions when pending count `> 0`.
- **Why:** A row dropped after `nextReady` read it replayed anyway; silent
  permanent failures left entries stuck in `queued`, ignoring remote
  snapshots and deadlocking taps on `deletePending`; users had no way to
  inspect, retry, or clear queued offline mutations.
- **Check:** `test/action_queue_test.dart` "a dropped pending row never replays, even if already read" "pendingCount, changes stream, and clearPending protect running rows", `test/watchlist_test.dart` "a tap on a queued watch takes the intent back" "permanent replay failure rolls back queued watchlist entry", `test/action_replay_test.dart` "permanent replay failure rolls back queued bookmark and follow so taps and snapshots recover"
- **Code:** `lib/core/actionqueue`, `lib/features/settings/me_dashboard_page.dart`

### STORE-13 The queue recovers interrupted replays and wakes itself
- **Rule:** A queue's first drain (one queue per process) returns rows a
  killed process left `running` to pending with their `attempt`; one with
  a newer pending intent of the same key is deleted instead. After each
  drain an owner keeps one wake timer, due at the later of the cooldown's
  end and the first row backoff; an enqueue arms one cooldown, and so
  does a failed recovery (the next drain retries it). A network
  restore clears the cooldown and drains. Leaving an account parks it:
  the wake is cancelled and a running drain stops after its current row.
  A replay runs as its row's owner (`runAsAccount`): a request it starts
  while its owner is not the usable current account fails as
  `ApiCancelled` before any token is read, and the row returns to pending
  with no attempt and no cooldown. A
  replay that ends after its owner left settles into no store. The pump
  follows the account with `ref.listen`: the app root only reads
  it, and a provider nobody listens to is never rebuilt.
- **Why:** A replay cut short by a kill stayed `running` and the intent
  was lost; in the foreground nothing drained after a cooldown, a backoff
  or a restore. A pump that watched the account returned before it had
  loaded and was never rebuilt: no startup drain, and a wake replayed the
  old account's rows under the next one. A recovery that hit a locked
  database (SQLITE_BUSY) left the rows until the next resume. A
  switch between a row's claim and its request sent the old account's
  bookmark with the next one's token and settled it into the next one's
  store.
- **Check:** `test/action_queue_test.dart` "the first drain replays interrupted rows; newer intents win" "cooldown, backoff and a fresh enqueue wake the queue" "a failed recovery wakes the queue itself one cooldown later" "retryNow skips the cooldown; a parked owner stays asleep" "recoverInterrupted and nextPendingAt through sqlite", `test/action_replay_test.dart` "a network restore replays the queue inside its cooldown" "a cold start drains once the account has loaded" "a switched-away account never replays under the next" "a replay goes out as its owner, else waits for it"
- **Code:** `lib/core/actionqueue`

### STORE-09 Remote snapshots never overwrite unsettled entries
- **Rule:** `observeRemote` ignores a snapshot while the entry is pending
  or holds a wish, and ignores snapshots older than the last confirmation.
- **Why:** A feed refresh landing mid-request flipped the heart back.
- **Check:** `test/bookmark_store_test.dart` "a batch still gates each snapshot on its own entry", `test/bookmark_flow_test.dart` "feed merge gates a stale snapshot behind a local confirmation (R2)" "novel feed merge cannot erase a pending local bookmark"
- **Code:** `lib/core/bookmark`

## Mutation ownership

### STORE-10 Writes are owned by an account envelope
- **Rule:** Every authenticated write that can outlive a widget begins in
  `MutationLedger` with the current account; the dedupe key is
  `(accountId, entityType, entityId, operation)`, without the credential
  revision. Only a still-active envelope commits. Account switch, logout
  and owner disposal cancel active owners; a rebuilt ledger never
  resurrects pending work. An idempotent set write with no cancel path
  (mute edits, a novel's bookmark) may instead keep a pending flag per
  target that refuses a second write, and publish only under the
  `AccountClaim` it took before the request (STORE-15).
- **Why:** Late responses wrote into another account's store; a token
  refresh invalidated in-flight writes.
- **Check:** `test/mutation_ownership_test.dart` "account switch cancels owner and rejects a late bookmark response" "reopening a rebuilt ledger keeps telemetry but not pending work"
- **Code:** `lib/core/mutation`

### STORE-11 Comments publish only after the server answers
- **Rule:** Sending or deleting a comment stays pending until the API
  succeeds; no optimistic entity is published. Replies carry an explicit
  `(illustId, parentCommentId, rootCommentId)` context, because the
  replies endpoint may omit the parent. Deleting another user's comment
  fails before any request.
- **Why:** A reordered page updated the wrong thread when results were
  matched by list index.
- **Check:** `test/comments_replies_test.dart` "actions do not publish before API success and enforce owner delete" "late send completion is dropped and root delete clears descendants"
- **Code:** `lib/core/comments`

## Account boundary

### STORE-12 Account-scoped state resets before the new account renders
- **Rule:** Account-scoped stores, feed families and providers of account
  data (the bookmark sheet's prefill) watch the current account and
  reset before the new account's responses render. Feeds use
  generation and cancellation, mutations the account id, downloads the
  account id plus destination identity.
- **Why:** User ids and pending maps are not portable across accounts;
  re-keying feeds on token refresh lost tab stacks. The bookmark prefill
  kept the previous account's restrict and tags.
- **Check:** `test/bookmark_store_test.dart` "a payload fetched under account A stays out of account B", `test/mutation_ownership_test.dart` "account switch cancels owner and rejects a late bookmark response", `test/account_switch_late_payload_test.dart` "A's first loads landing after the switch stay out of B's stores"
- **Code:** `lib/core/auth/account_store.dart`

### STORE-15 Late async results write only for the account they loaded
- **Rule:** An async Notifier or provider takes its ref before its first
  await and, after it, writes its own state only while that ref is
  mounted. Writes into shared account-scoped stores (UserStore,
  NovelStore, the series, watchlist and entity stores, snapshot restores)
  also need the account it started under to be current: an
  `AccountClaim` taken before the await, checked with `holds`; so does a
  method's write to its own state (`reload`, `loadMore`, `refresh`, a
  background refresh), which a listener would otherwise see for one
  flush before the rebuild. A
  Notifier never calls `build()` by hand; a retry invalidates itself.
  `AccountStore.reload` is the exception: it is the boundary itself and
  must re-read inside its serial mutation queue.
  Bookmark and Follow stores raise a revision floor at an account
  boundary and drop snapshots taken before it; a rebuilt `IllustStore`
  is retired and ignores writes.
- **Why:** A dependent rebuilds lazily, at the next frame or at its next
  read when nothing listens, so the old ref stays mounted after a switch
  while the stores it writes to already serve the next account: account
  A's late page, profile or snapshot landed in B's stores, and a late
  reload overwrote B's state with A's.
- **Check:** `test/account_switch_late_payload_test.dart` "A's first loads landing after the switch stay out of B's stores" "A's reloads landing around B's rebuild leave B's state"; `test/feed_snapshot_cold_start_test.dart` "a snapshot read landing after a switch restores nothing"; `test/bookmark_store_test.dart` "a payload fetched under account A stays out of account B"
- **Code:** `lib/core/auth/account_store.dart`, `lib/core/entity/illust_store.dart`

### STORE-14 Account mutations run one at a time and save safely
- **Rule:** `AccountStore` runs its mutations (add, refresh save, update,
  switch, re-auth mark, removal, reload) one at a time, each reading, persisting
  and publishing before the next. A token refresh saves through
  `saveRefreshed`: only while the account is still stored, without
  selecting it or resetting the network session. `switchAccount`,
  `markReauthRequired` and `removeAccount` clear the shared WebView session
  via `WebProfileSession.clearSession()`, while `saveRefreshed` keeps it
  intact. The account list and
  the current id are two preference keys; `save` orders them so a failure
  or death between the writes leaves loadable metadata whose current id is
  the one from before or after: the current id first while the stored
  list holds it, the list first while the new list keeps the stored
  current id, otherwise cleared first and set last. Removal then drops
  the account's secret, its history outbox, its queued offline actions
  and its cached feeds, each even if one before it failed, and rethrows
  the first failure; local history and watch later stay.
- **Why:** Removing the current account wrote the list, then the current
  id: a death between them left a store that refused to load. A late
  refresh of account A made A current after the user switched to B, or
  brought A back after it was removed. A re-added account replayed the
  offline actions it had queued before its removal. Leaving WebView cookies
  across switches, re-auth or logout bled account A's web session into B.
- **Check:** `test/account_store_test.dart` "removeAccount reselects, deletes the secret, the outbox, queued actions and cached feeds, keeps local history" "a cleanup that fails leaves the others done and is surfaced" "metadata cut short at any write still loads" "a refresh saved mid-way neither revives nor reselects" "switchAccount, markReauthRequired, and removeAccount clear WebView session; saveRefreshed keeps it", `test/pixiv_http_client_test.dart` "a request keeps its account through a switch, its refresh too", `tool/dev_workbench/catalog/os_e2e_flows.json` "os.cold_restart.account_survives_restart" "os.cold_restart.preferences_file_survives"
- **Code:** `lib/core/auth/account_repository.dart`, `lib/core/auth/account_store.dart`, `lib/core/auth/account_lifecycle_wiring.dart`, `lib/core/profile/web_profile_session.dart`
