/// Shared initial/refresh/load-more state machine for account-scoped feeds.
/// [PagedFeedController] owns cursor and generation commits; concrete feeds
/// supply typed repositories. See `backend/paging.md`.
library;

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/account_store.dart';
import '../entity/illust_entity.dart';
import '../entity/illust_store.dart';
import '../network/api_error.dart';
import '../network/data_worker.dart';
import '../network/pixiv_http_client.dart';
import '../mute/mute_models.dart';
import '../mute/mute_predicate.dart';
import '../mute/mute_store.dart';
import '../novel/novel_entity.dart';
import '../novel/novel_store.dart';
import '../settings/local_block_filter.dart';
import '../settings/settings_controller.dart';
import 'feed_paging_policy.dart';
import 'feed_request_context.dart';
import 'feed_snapshot_codec.dart';
import 'feed_snapshot_store.dart';

export 'feed_paging_policy.dart';
export 'feed_request_context.dart';
export 'feed_snapshot_codec.dart';

/// Independent states for the three load phases of a paginated feed.
enum FeedPhase { idle, loading, error }

/// Snapshot of a paged feed's UI state.
///
/// `ids` reference entities in the shared [IllustStore]; this state never
/// duplicates entity payloads.
class PagedFeedState {
  const PagedFeedState({
    this.ids = const [],
    this.initialPhase = FeedPhase.loading,
    this.refreshPhase = FeedPhase.idle,
    this.loadMorePhase = FeedPhase.idle,
    this.initialError,
    this.loadMoreError,
    this.exhausted = false,
    this.loadMorePaused = false,
  });

  final List<int> ids;
  final FeedPhase initialPhase;
  final FeedPhase refreshPhase;
  final FeedPhase loadMorePhase;

  /// Error of the very first load (page renders an error + retry screen).
  final ApiError? initialError;

  /// Error of the most recent load-more attempt (banner + retry at the tail).
  final ApiError? loadMoreError;

  /// True when the server has no further pages.
  final bool exhausted;

  /// Automatic paging spent its budget ([FeedPagingPolicy.maxAutoPages]);
  /// the tail offers "continue" and scrolling alone no longer pages.
  final bool loadMorePaused;

  bool get showInitialSpinner => initialPhase == FeedPhase.loading;

  bool get showInitialError => initialPhase == FeedPhase.error;

  bool get showLoadMoreSpinner => loadMorePhase == FeedPhase.loading;

  bool get showLoadMoreError => loadMorePhase == FeedPhase.error;

  bool get showRefreshSpinner => refreshPhase == FeedPhase.loading;

  bool get isEmptyAndReady =>
      initialPhase == FeedPhase.idle && ids.isEmpty && !showInitialError;

  /// Nothing to show although the server has more: the local filters hid
  /// every work loaded so far. Pages show `FeedAllHidden`, not "no results".
  bool get isAllHidden => isEmptyAndReady && !exhausted;

  static const _unset = Object();

  PagedFeedState copyWith({
    List<int>? ids,
    FeedPhase? initialPhase,
    FeedPhase? refreshPhase,
    FeedPhase? loadMorePhase,
    Object? initialError = _unset,
    Object? loadMoreError = _unset,
    bool? exhausted,
    bool? loadMorePaused,
  }) {
    return PagedFeedState(
      ids: ids ?? this.ids,
      initialPhase: initialPhase ?? this.initialPhase,
      refreshPhase: refreshPhase ?? this.refreshPhase,
      loadMorePhase: loadMorePhase ?? this.loadMorePhase,
      initialError: identical(initialError, _unset)
          ? this.initialError
          : initialError as ApiError?,
      loadMoreError: identical(loadMoreError, _unset)
          ? this.loadMoreError
          : loadMoreError as ApiError?,
      exhausted: exhausted ?? this.exhausted,
      loadMorePaused: loadMorePaused ?? this.loadMorePaused,
    );
  }
}

/// Base controller for ID-based paginated feeds.
///
/// - initial load: spinner -> data | error (retry re-runs initial).
/// - refresh: re-fetches page one; existing content stays visible on
///   failure (refreshPhase surfaces the failure), success resets the cursor
///   and de-duplicates.
/// - load more: appends with cross-page ID de-duplication; errors surface as
///   loadMoreError without touching existing content; exhausted stops fetches.
/// - every next cursor goes through [validateCursor] before being stored.
abstract class PagedFeedController extends AsyncNotifier<PagedFeedState> {
  /// Stable identity of the feed family and all of its selectors: its mode,
  /// query, filter or profile. The key is copied into every request context
  /// and never inferred from a late response, and it names the feed's
  /// snapshot: two lists that differ never share a key.
  String get feedKey;

  /// Fetches and parses one page without committing shared state.
  ///
  /// This is the single required fetch hook (C12): every feed implements its
  /// own transport, cancellation and commit. The former cursor-only
  /// [fetchPage] contract is gone — a subclass must never throw
  /// `UnimplementedError('use fetchPageForContext')` to disown it.
  Future<FeedPage> fetchPageForContext(FeedRequestContext context);

  /// Whether discovery-list filtering (C9) applies to this feed. Feed
  /// subclasses that render discovery content (recommended, ranking, search,
  /// user works) return true and implement [filterPageIds] with the shared
  /// predicate; bookmark/history/detail paths leave this false.
  bool get localFilterEnabled => false;

  /// Whether [PagedFeedState.ids] are novel ids: the filters then read the
  /// page's novels and the novel store, never an illust sharing the id.
  bool get novelIds => false;

  /// Applies the C9 predicate to one server page. Only called when
  /// [localFilterEnabled] is true. Entities unavailable in the shared store
  /// are kept (no evidence to hide them).
  List<int> filterPageIds(
    List<int> ids, {
    Map<int, IllustEntity>? incomingIllusts,
    Map<int, NovelEntity>? incomingNovels,
  }) {
    final settings = ref.read(settingsProvider).value;
    if (settings == null) return ids;
    final blockR18 = settings.enableLocalBlockR18;
    final blockAI = settings.enableLocalBlockAI;
    // Mute hits are only filtered here when the user chose "hide". In blur
    // mode the card renders the muted variant instead and the id stays.
    final mutes = settings.hideMuted ? ref.read(effectiveMutesProvider) : null;
    final bool Function(int id) hidden;
    if (novelIds) {
      final store = ref.read(novelStoreProvider);
      hidden = (id) => switch (incomingNovels?[id] ?? store[id]) {
        null => false,
        final novel =>
          isNovelLocallyBlocked(novel, blockR18: blockR18, blockAI: blockAI) ||
              (mutes != null && novelMuteHitFor(novel, mutes) != null),
      };
    } else {
      final store = ref.read(illustStoreProvider);
      hidden = (id) => switch (incomingIllusts?[id] ?? store.get(id)) {
        null => false,
        final illust =>
          isLocallyBlocked(illust, blockR18: blockR18, blockAI: blockAI) ||
              (mutes != null && muteHitFor(illust, mutes) != null),
      };
    }
    return [
      for (final id in ids)
        if (!hidden(id)) id,
    ];
  }

  /// Pace and budget of automatic paging. Feeds read from local storage
  /// return [FeedPagingPolicy.unlimited].
  FeedPagingPolicy get pagingPolicy => FeedPagingPolicy.standard;

  /// Feeds that support snapshot cold-start override this with their entity
  /// codec. With a codec, [build] first renders the persisted page-one view
  /// (ids + entities from `feed_snapshots`) and schedules a background
  /// [refresh]; feeds without a codec keep the pure network path.
  FeedSnapshotCodec? get snapshotCodec => null;

  /// Ids persisted per snapshot write; the rest of the list is refetched.
  static const _snapshotIdCap = 60;

  /// Minimum visible items after filtering. When a server page leaves fewer
  /// visible items, the controller keeps fetching subsequent pages (bounded
  /// by [filterMaxRefillPages]) until the threshold or the server's end.
  int get filterMinVisible => 0;

  /// Hard cap on consecutive refill requests; prevents an unbounded fetch
  /// loop when a high block rate leaves every page short.
  int get filterMaxRefillPages => 3;

  /// Fetches the page and, for filtered discovery feeds, refills from
  /// subsequent pages until [filterMinVisible] is reached or the server is
  /// exhausted. Refill pages share the parent request's cancellation token
  /// and generation but never flip the commit gate's active context: the
  /// caller still commits through the original [context].
  ///
  /// A [paced] fetch (load-more) holds each refill hop to the paging
  /// interval and counts it against the paging budget. A cursor a refill
  /// would follow is checked as a page's own: rejected, or repeated within
  /// this fetch or the feed, it fails the fetch with [ApiParseError]. The
  /// cursors it followed join the feed's when the page commits.
  Future<FeedPage> fetchRelevantPage(
    FeedRequestContext context, {
    bool paced = false,
  }) async {
    final page = await fetchPageForContext(context);
    if (!localFilterEnabled || filterMinVisible <= 0) return page;
    var visible = filterPageIds(
      page.ids,
      incomingIllusts: page.incomingIllusts,
      incomingNovels: page.incomingNovels,
    );
    // Nothing was filtered out: a short server page is the server's own
    // shape and must not trigger refill (which would change pagination for
    // users who never enable blocking).
    if (visible.length >= page.ids.length) {
      return page;
    }
    if (visible.length >= filterMinVisible) {
      return FeedPage(
        ids: visible,
        nextCursor: page.nextCursor,
        commit: page.commit,
      );
    }
    var nextCursor = _validateCursor(page.nextCursor, context);
    final requested = {?context.cursor};
    final commits = <FeedPageCommit?>[page.commit];
    for (
      var refill = 1;
      visible.length < filterMinVisible &&
          nextCursor != null &&
          refill <= filterMaxRefillPages;
      refill++
    ) {
      final refillContext = FeedRequestContext(
        feedKey: context.feedKey,
        accountId: context.accountId,
        generation: context.generation,
        page: context.page + refill,
        cursor: nextCursor,
        cancelToken: context.cancelToken,
      );
      if (paced) {
        _notePage();
        await _awaitPageSlot();
        if (!_isContextActive(context) || context.isCancelled) break;
      }
      final FeedPage nextPage;
      try {
        nextPage = await fetchPageForContext(refillContext);
      } on ApiCancelled {
        break;
      } on ApiError {
        // A failed hop, network or parse: keep what was already fetched.
        // Its cursor stays next, so the next load-more requests it as a
        // page, and a lasting failure shows there with a retry. A rejected
        // or repeated next cursor has no such place to resume, so it throws.
        break;
      }
      if (!_isContextActive(context) || context.isCancelled) break;
      requested.add(nextCursor);
      nextCursor = _validateCursor(
        nextPage.nextCursor,
        refillContext,
        requested: requested,
      );
      visible = _dedupe(
        filterPageIds(
          nextPage.ids,
          incomingIllusts: nextPage.incomingIllusts,
          incomingNovels: nextPage.incomingNovels,
        ),
        visible,
      );
      commits.add(nextPage.commit);
    }
    return FeedPage(
      ids: visible,
      nextCursor: nextCursor,
      commit: (finalContext) {
        for (final commit in commits) {
          commit?.call(finalContext);
        }
        // The cursors this refill followed belong to the feed once it
        // commits: a later page pointing back at one repeats it.
        requested.forEach(_recordCursor);
      },
    );
  }

  /// Validates a server-provided cursor (e.g. the next_url allowlist).
  /// Throw to reject; the feed surfaces the error instead of requesting.
  String? validateCursor(String? rawCursor) => rawCursor;

  String? _nextCursor;
  int _page = 0;

  /// Automatic pages fetched in the current burst, and when the last one
  /// returned (null: none since the first load or refresh).
  int _autoPages = 0;
  DateTime? _lastPageAt;
  static const _maxCommittedCursors = 128;
  final List<String> _committedCursors = <String>[];
  bool _disposed = false;
  bool _cancelRequested = false;
  final FeedCommitGate _commitGate = FeedCommitGate();

  /// Current valid cursor (visible for subclass/tests).
  String? get nextCursor => _nextCursor;

  /// Bounded telemetry for responses discarded at the commit boundary.
  List<FeedDiscardEvent> get discardEvents => _commitGate.discardEvents;

  @override
  Future<PagedFeedState> build() async {
    // Depend on the complete account boundary so a family instance cannot
    // retain a cursor/entity list across account or credential changes. This
    // is intentionally a synchronous watch: authenticated repositories may
    // await account hydration themselves, but this feed build must not await a
    // dependency that can invalidate the build while it is suspended.
    ref.watch(
      accountStoreProvider.select((async) {
        final account = async.asData?.value;
        return account?.current?.id;
      }),
    );
    // C9 R1.4: a settings change in the filter section must invalidate
    // discovery feeds so the next visit already reflects the new rules.
    final (_, _, hideMuted) = ref.watch(
      settingsProvider.select(
        (async) => (
          async.value?.enableLocalBlockR18 ?? false,
          async.value?.enableLocalBlockAI ?? false,
          async.value?.hideMuted ?? false,
        ),
      ),
    );
    // Hide-mode feeds react to mute changes without resetting loaded pages:
    // monotonic additions filter loaded IDs in memory, while removals (unmutes)
    // invalidate so previously hidden works can reappear. Blur-mode feeds keep
    // the ids and each card watches the store itself.
    if (localFilterEnabled && hideMuted) {
      ref.listen<MuteFilterSnapshot>(effectiveMutesProvider, (prev, next) {
        if (prev == null || prev == next) return;
        if (!_isMuteNarrowing(prev, next)) {
          ref.invalidateSelf();
          return;
        }
        final current = state.asData?.value;
        if (current == null ||
            current.showInitialSpinner ||
            current.ids.isEmpty) {
          return;
        }
        final filtered = filterPageIds(current.ids);
        if (filtered.length != current.ids.length) {
          state = AsyncData(current.copyWith(ids: filtered));
        }
      });
    }
    // Do not await AccountStore here. Public feeds may be rendered before
    // account hydration completes, while authenticated repositories already
    // await the same account future before sending. The watched boundary
    // invalidates this request if hydration changes the snapshot before its
    // page can commit.
    _disposed = false;
    _cancelRequested = false;
    _nextCursor = null;
    _page = 0;
    _resetPaging();
    _committedCursors.clear();
    // Every build: a rebuild runs the previous build's callbacks and drops
    // them, and the final dispose runs only this build's.
    ref.onDispose(() {
      _disposed = true;
      _commitGate.dispose();
    });
    // The snapshot read must complete before a generation is opened: no
    // request context exists during the read, so nothing can commit over a
    // restored page, and an invalidated build never reaches _beginRequest
    // with a stale generation. Feeds without a codec keep the fully
    // synchronous pre-fetch path — no suspension point is added.
    final codec = snapshotCodec;
    // This build's claim. The controller instance outlives a rebuild (an
    // account switch), which also resets the flags below, so only the
    // claim tells a superseded build: it must not restore, refresh or open
    // a generation over the next build's request.
    final claim = AccountClaim(ref);
    if (codec != null && claim.accountId != null) {
      final restored = await _restoreSnapshot(codec, claim);
      if (!claim.holds) {
        return const PagedFeedState(initialPhase: FeedPhase.idle);
      }
      if (restored != null) {
        // Content is already visible; refresh revalidates it in the
        // background without blocking the first frame on the network.
        _scheduleSnapshotRefresh();
        return restored;
      }
      if (_disposed || _cancelRequested) {
        return const PagedFeedState(initialPhase: FeedPhase.idle);
      }
    }
    final generation = _commitGate.beginGeneration();
    final context = _beginRequest(
      generation: generation,
      page: 1,
      cursor: null,
    );
    try {
      final page = await fetchRelevantPage(context);
      final nextCursor = _validateCursor(page.nextCursor, context);
      if (!_commitPage(context, page)) {
        return const PagedFeedState(initialPhase: FeedPhase.idle);
      }
      _recordCursor(nextCursor);
      _nextCursor = nextCursor;
      _page = 1;
      final ids = _dedupe(page.ids, const []);
      _persistSnapshot(ids);
      return PagedFeedState(
        ids: ids,
        initialPhase: FeedPhase.idle,
        exhausted: _nextCursor == null,
      );
    } on ApiCancelled {
      _discardContext(context);
      return const PagedFeedState(initialPhase: FeedPhase.idle);
    } on ApiError catch (error) {
      if (!_isContextActive(context)) {
        _discardContext(context);
        return const PagedFeedState(initialPhase: FeedPhase.idle);
      }
      return PagedFeedState(initialPhase: FeedPhase.error, initialError: error);
    } finally {
      _commitGate.finish(context);
    }
  }

  /// Reloads page one (pull-to-refresh).
  Future<void> refresh() async {
    final current = state.requireValue;
    if (current.showRefreshSpinner || current.showInitialSpinner) return;
    state = AsyncData(
      current.copyWith(
        refreshPhase: FeedPhase.loading,
        loadMorePhase: FeedPhase.idle,
        loadMoreError: null,
      ),
    );
    final generation = _commitGate.beginGeneration();
    _page = 0;
    _resetPaging();
    _committedCursors.clear();
    final context = _beginRequest(
      generation: generation,
      page: 1,
      cursor: null,
    );
    try {
      final page = await fetchRelevantPage(context);
      final nextCursor = _validateCursor(page.nextCursor, context);
      if (!_commitPage(context, page)) {
        _restoreRefreshPhaseIfCurrent(context);
        return;
      }
      _recordCursor(nextCursor);
      _nextCursor = nextCursor;
      _page = 1;
      final ids = _dedupe(page.ids, const []);
      _persistSnapshot(ids);
      state = AsyncData(
        PagedFeedState(
          ids: ids,
          initialPhase: FeedPhase.idle,
          refreshPhase: FeedPhase.idle,
          exhausted: _nextCursor == null,
        ),
      );
    } on ApiCancelled {
      if (_isContextActive(context)) {
        _commitGate.discard(
          context,
          accountId: _accountIdFor(context),
          reason: FeedDiscardReason.cancelled,
        );
        state = AsyncData(_latest.copyWith(refreshPhase: FeedPhase.idle));
      } else {
        _discardContext(context);
        _restoreRefreshPhaseIfCurrent(context);
      }
    } on ApiError catch (error) {
      if (!_isContextActive(context)) {
        _discardContext(context);
        _restoreRefreshPhaseIfCurrent(context);
        return;
      }
      // Refresh failure keeps existing content and cursor; the spinner stops
      // and the phase signals the failure to the UI.
      _stateError = error;
      state = AsyncData(
        _latest.copyWith(
          refreshPhase: FeedPhase.error,
          loadMorePhase: FeedPhase.idle,
          loadMoreError: null,
        ),
      );
    } finally {
      _commitGate.finish(context);
    }
  }

  ApiError? _stateError;

  static bool _isMuteNarrowing(
    MuteFilterSnapshot prev,
    MuteFilterSnapshot next,
  ) =>
      prev.tags.every(next.tags.contains) &&
      prev.users.keys.every(next.users.containsKey) &&
      prev.workIds.every(next.workIds.contains);

  /// Whether an unconsumed refresh error is waiting to be surfaced.
  bool get hasRefreshError => _stateError != null;

  /// The last refresh error, if any (UI may show a transient banner).
  ApiError? consumeRefreshError() {
    final error = _stateError;
    _stateError = null;
    return error;
  }

  /// Loads the next page; no-op while loading or exhausted. Paging is held
  /// to [pagingPolicy]: the tail spins out the interval since the previous
  /// page, and once the budget is spent the feed pauses
  /// ([PagedFeedState.loadMorePaused]) until a pause in reading or
  /// [retryLoadMore].
  Future<void> loadMore() => _loadMore(userInitiated: false);

  Future<void> _loadMore({required bool userInitiated}) async {
    var current = state.requireValue;
    if (current.exhausted ||
        current.showLoadMoreSpinner ||
        current.showRefreshSpinner ||
        current.showInitialSpinner ||
        current.showInitialError) {
      return;
    }
    if (_nextCursor == null) {
      state = AsyncData(current.copyWith(exhausted: true));
      return;
    }
    final policy = pagingPolicy;
    final lastPageAt = _lastPageAt;
    if (userInitiated ||
        (lastPageAt != null &&
            clock.now().difference(lastPageAt) >= policy.burstIdleReset)) {
      _autoPages = 0;
    }
    if (_autoPages >= policy.maxAutoPages) {
      if (!current.loadMorePaused) {
        state = AsyncData(current.copyWith(loadMorePaused: true));
      }
      return;
    }
    current = current.copyWith(loadMorePaused: false);
    state = AsyncData(
      current.copyWith(loadMorePhase: FeedPhase.loading, loadMoreError: null),
    );
    final generation = _commitGate.generation;
    await _awaitPageSlot();
    // A refresh, cancel or teardown during the wait owns the feed now.
    if (_disposed ||
        _commitGate.generation != generation ||
        !(state.asData?.value.showLoadMoreSpinner ?? false)) {
      return;
    }
    final cursor = _nextCursor;
    final context = _beginRequest(
      generation: generation,
      page: _page + 1,
      cursor: cursor,
    );
    try {
      final page = await fetchRelevantPage(context, paced: true);
      _notePage();
      final nextCursor = _validateCursor(page.nextCursor, context);
      final committed = _commitLoadMore(context, page, nextCursor, current.ids);
      if (!committed) _restoreLoadMorePhaseIfCurrent(context);
    } on ApiCancelled {
      if (_isContextActive(context)) {
        _commitGate.discard(
          context,
          accountId: _accountIdFor(context),
          reason: FeedDiscardReason.cancelled,
        );
        state = AsyncData(_latest.copyWith(loadMorePhase: FeedPhase.idle));
      } else {
        _discardContext(context);
        _restoreLoadMorePhaseIfCurrent(context);
      }
    } on ApiError catch (error) {
      _notePage();
      if (!_isContextActive(context)) {
        _discardContext(context);
        _restoreLoadMorePhaseIfCurrent(context);
        return;
      }
      state = AsyncData(
        _latest.copyWith(loadMorePhase: FeedPhase.error, loadMoreError: error),
      );
    } finally {
      _commitGate.finish(context);
    }
  }

  void _resetPaging() {
    _autoPages = 0;
    _lastPageAt = null;
  }

  /// Counts one automatic page against the budget, returned now.
  void _notePage() {
    _autoPages++;
    _lastPageAt = clock.now();
  }

  /// Waits out the rest of [FeedPagingPolicy.minPageInterval] since the
  /// previous automatic page; the first page after a load or refresh
  /// goes at once.
  Future<void> _awaitPageSlot() async {
    final lastPageAt = _lastPageAt;
    if (lastPageAt == null) return;
    final wait =
        pagingPolicy.minPageInterval - clock.now().difference(lastPageAt);
    if (wait > Duration.zero) await Future<void>.delayed(wait);
  }

  /// Retry the initial load: an ordinary rebuild, with its own ref, so a
  /// switch during it fences it like any build. Plain loading first keeps
  /// the spinner up; an invalidate alone refreshes behind the old error.
  Future<void> retryInitial() async {
    state = const AsyncLoading<PagedFeedState>();
    ref.invalidateSelf();
    try {
      await future;
    } on Object {
      // The state carries the failure; the retry button's future must not.
    }
  }

  /// The user asked for the next page: retry a failed load-more, or
  /// continue after the paging budget ran out. Grants a fresh budget.
  Future<void> retryLoadMore() => _loadMore(userInitiated: true);

  /// Cancels the active request and returns a loading phase to idle without
  /// discarding already loaded IDs or the last valid cursor.
  void cancel() {
    _commitGate.cancelActive();
    // A cancel that lands while build() is still reading the snapshot has no
    // context to cancel yet; the flag suppresses the fetch that would
    // otherwise start right after the read.
    _cancelRequested = true;
    final current = state.asData?.value;
    if (current == null) return;
    state = AsyncData(
      current.copyWith(
        initialPhase: current.showInitialSpinner
            ? FeedPhase.idle
            : current.initialPhase,
        refreshPhase: current.showRefreshSpinner
            ? FeedPhase.idle
            : current.refreshPhase,
        loadMorePhase: current.showLoadMoreSpinner
            ? FeedPhase.idle
            : current.loadMorePhase,
      ),
    );
  }

  FeedRequestContext _beginRequest({
    required int generation,
    required int page,
    required String? cursor,
  }) {
    return _commitGate.beginRequest(
      feedKey: feedKey,
      accountId: _accountId,
      generation: generation,
      page: page,
      cursor: cursor,
      cancelToken: CancelToken(),
    );
  }

  bool _commitPage(FeedRequestContext context, FeedPage page) {
    return _commitGate.commit(
      context,
      accountId: _accountIdFor(context),
      disposed: _disposed,
      action: () => page.commit?.call(context),
    );
  }

  /// Commits a fetched next page and publishes the merged list; false when
  /// the commit gate rejected the page. The ids [loaded] when the request
  /// began count as seen: one removed meanwhile stays gone though the page
  /// repeats it.
  bool _commitLoadMore(
    FeedRequestContext context,
    FeedPage page,
    String? nextCursor,
    List<int> loaded,
  ) {
    if (!_commitPage(context, page)) return false;
    _recordCursor(nextCursor);
    _nextCursor = nextCursor;
    _page = context.page;
    state = AsyncData(
      PagedFeedState(
        ids: _dedupe(page.ids, _latest.ids, seen: loaded),
        initialPhase: FeedPhase.idle,
        loadMorePhase: FeedPhase.idle,
        exhausted: _nextCursor == null,
      ),
    );
    return true;
  }

  /// The feed as it is now. A request writes its outcome onto this, not
  /// onto the feed it read when it started: a record deleted or a comment
  /// posted meanwhile came back or went with the page.
  PagedFeedState get _latest => state.requireValue;

  bool _isContextActive(FeedRequestContext context) {
    return !_disposed && _commitGate.isActive(context, accountId: _accountId);
  }

  void _restoreRefreshPhaseIfCurrent(FeedRequestContext context) {
    if (_disposed || !_commitGate.isCurrent(context)) return;
    final current = state.asData?.value;
    if (current == null || !current.showRefreshSpinner) return;
    state = AsyncData(current.copyWith(refreshPhase: FeedPhase.idle));
  }

  void _restoreLoadMorePhaseIfCurrent(FeedRequestContext context) {
    if (_disposed || !_commitGate.isCurrent(context)) return;
    final current = state.asData?.value;
    if (current == null || !current.showLoadMoreSpinner) return;
    state = AsyncData(current.copyWith(loadMorePhase: FeedPhase.idle));
  }

  void _discardContext(FeedRequestContext context) {
    _commitGate.discard(
      context,
      accountId: _accountIdFor(context),
      disposed: _disposed,
    );
  }

  /// Checks a page's next cursor; [requested] holds the cursors a refill
  /// already followed in the same fetch.
  String? _validateCursor(
    String? rawCursor,
    FeedRequestContext context, {
    Set<String> requested = const {},
  }) {
    if (rawCursor == null || rawCursor.isEmpty) return null;
    final cursor = validateCursor(rawCursor);
    if (cursor == null) {
      // validateCursor returning null for a non-empty cursor is a reject.
      throw const ApiParseError('cursor rejected by allowlist');
    }
    if (cursor == context.cursor ||
        requested.contains(cursor) ||
        _committedCursors.contains(cursor)) {
      throw const ApiParseError('cursor repeated by page response');
    }
    return cursor;
  }

  void _recordCursor(String? cursor) {
    if (cursor == null || _committedCursors.contains(cursor)) return;
    if (_committedCursors.length == _maxCommittedCursors) {
      _committedCursors.removeAt(0);
    }
    _committedCursors.add(cursor);
  }

  List<int> _dedupe(
    List<int> incoming,
    List<int> existing, {
    List<int> seen = const [],
  }) {
    final known = {...seen, ...existing};
    final result = List<int>.of(existing);
    for (final id in incoming) {
      if (known.add(id)) {
        result.add(id);
      }
    }
    return result;
  }

  String? get _accountId =>
      ref.read(accountStoreProvider).asData?.value.current?.id;

  String? _accountIdFor(FeedRequestContext context) =>
      _disposed ? context.accountId : _accountId;

  /// Reads the persisted page-one view of this feed, if any. A hit merges
  /// its entities back into the shared store and returns an idle state with
  /// the stored cursor so load-more continues where the snapshot left off.
  /// Only called when a codec and the claim's account are both present.
  Future<PagedFeedState?> _restoreSnapshot(
    FeedSnapshotCodec codec,
    AccountClaim claim,
  ) async {
    final store = ref.read(feedSnapshotStoreProvider);
    final RawFeedSnapshot? raw;
    try {
      raw = await store.readRaw(claim.accountId!, feedKey);
    } on Object {
      return null;
    }
    if (raw == null || !claim.holds || _disposed || _cancelRequested) {
      return null;
    }
    if (raw.snapshotVersion != codec.snapshotVersion) return null;
    final DecodedFeedSnapshot decoded;
    try {
      decoded = await ref.read(dataWorkerProvider).run(decodeFeedSnapshot, (
        codec: codec,
        idsJson: raw.idsJson,
        entitiesJson: raw.entitiesJson,
      ), label: 'snapshot decode');
    } on Object {
      return null;
    }
    if (!claim.holds || _disposed || _cancelRequested) return null;
    if (decoded.corrupt) {
      unawaited(
        store.discardCorrupt(claim.accountId!, feedKey).onError((_, _) {}),
      );
      return null;
    }
    if (decoded.ids.isEmpty && decoded.rawIdCount > 0) return null;
    if (decoded.entities.isNotEmpty) {
      codec.mergeEntities(claim.ref, decoded.entities);
    }
    final ids = localFilterEnabled ? filterPageIds(decoded.ids) : decoded.ids;
    _nextCursor = raw.cursor;
    _recordCursor(raw.cursor);
    _page = 1;
    return PagedFeedState(
      ids: ids,
      initialPhase: FeedPhase.idle,
      exhausted: raw.cursor == null,
    );
  }

  void _scheduleSnapshotRefresh() {
    // Runs on the next event-loop turn: by then Riverpod has published the
    // restored state, so refresh() observes it instead of the loading phase.
    Timer.run(() {
      if (_disposed || _cancelRequested || !state.hasValue) return;
      unawaited(refresh());
    });
  }

  /// Persists the committed page-one view after a successful initial load or
  /// refresh. Only the store lookup runs here; encoding runs on the data
  /// worker. Failures are swallowed — a snapshot that fails to write only
  /// means the next cold start takes the network path again.
  void _persistSnapshot(List<int> ids) {
    final codec = snapshotCodec;
    final accountId = _accountId;
    if (codec == null || accountId == null || ids.isEmpty || _disposed) return;
    final capped = ids.length > _snapshotIdCap
        ? ids.sublist(0, _snapshotIdCap)
        : ids;
    final entities = codec.lookupEntities(ref, capped);
    if (entities.isEmpty) return;
    final store = ref.read(feedSnapshotStoreProvider);
    final key = feedKey;
    final cursor = _nextCursor;
    unawaited(
      ref
          .read(dataWorkerProvider)
          .run(encodeFeedSnapshot, (
            codec: codec,
            ids: capped,
            entities: entities,
          ), label: 'snapshot encode ${capped.length}')
          .then(
            (encoded) => store.writeEncoded(
              accountId,
              key,
              encoded,
              cursor: cursor,
              snapshotVersion: codec.snapshotVersion,
            ),
          )
          .onError((_, _) {}),
    );
  }
}
