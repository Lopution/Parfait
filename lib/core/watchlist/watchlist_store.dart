/// Account-scoped confirmed/pending watchlist (追更) state and mutation
/// ownership — same contract as [BookmarkStore]/[FollowStore].
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mutation/mutation_models.dart';
import '../mutation/optimistic_toggle_store.dart';
import '../series/series_store.dart';
import '../settings/preference_keys.dart';
import '../settings/shared_preferences.dart';
import 'watchlist_models.dart';

/// Canonical, account-scoped watchlist mutation store.
///
/// Series pages and the watchlist tab observe confirmed state here. Each
/// pending operation is fenced by the account boundary that created it;
/// connectivity failures are queued by the action layer and replayed
/// through [settleQueued].
class WatchlistStore
    extends OptimisticToggleStore<WatchlistKey, WatchlistEntry, WatchlistOp> {
  WatchlistOp? beginAdd(WatchlistKey key) => _begin(key, WatchlistOpKind.add);

  WatchlistOp? beginDelete(WatchlistKey key) =>
      _begin(key, WatchlistOpKind.delete);

  WatchlistOp? _begin(WatchlistKey key, WatchlistOpKind kind) => beginOperation(
    key,
    entityType: 'watchlist:${key.type.apiValue}',
    entityId: '${key.type.apiValue}:${key.seriesId}',
    operation: 'watchlist.${kind.name}',
    ownerId: 'watchlist:${key.type.apiValue}:${key.seriesId}',
    createOp: (envelope) =>
        WatchlistOp(key: key, envelope: envelope, kind: kind),
  );

  @override
  WatchlistEntry buildPendingEntry(
    WatchlistEntry? previous,
    WatchlistOp operation,
  ) => WatchlistEntry(
    added: previous?.added ?? false,
    pending: operation,
    wish: operation.targetValue,
    confirmedRevision: previous?.confirmedRevision,
    status: MutationStatus.pending,
  );

  @override
  WatchlistEntry withWish(
    WatchlistEntry entry,
    bool wish, {
    required bool clearWish,
  }) => entry.copyWith(wish: wish, clearWish: clearWish);

  @override
  WatchlistEntry withStatus(WatchlistEntry entry, MutationStatus status) =>
      entry.copyWith(status: status);

  @override
  WatchlistEntry buildCommittedEntry(
    WatchlistOp operation, {
    required bool? wish,
  }) => WatchlistEntry(
    added: operation.targetValue,
    wish: wish,
    confirmedRevision: operation.revision,
    status: MutationStatus.confirmed,
  );

  @override
  WatchlistEntry buildRolledBackEntry(
    WatchlistEntry previous, {
    required MutationStatus status,
    Object? error,
  }) => WatchlistEntry(
    added: previous.added,
    error: error,
    confirmedRevision: previous.confirmedRevision,
    status: status,
  );

  @override
  void onEntryConfirmed(WatchlistKey key, bool value) => _mirror(key, value);

  /// Settles an offline-replayed intent — identical contract to
  /// [BookmarkStore.settleQueued].
  void settleQueued(WatchlistKey key, {required bool added}) =>
      settleQueuedValue(key, added, () => observeRemote(key, added: added));

  /// Rolls back a queued offline intent whose background replay failed
  /// permanently so the entry leaves `MutationStatus.queued` and accepts
  /// subsequent taps and remote snapshots.
  void failQueued(
    WatchlistKey key, {
    required bool added,
    required Object error,
  }) => failQueuedValue(key, added, error);

  /// Merges a remote watch state (series-detail `watchlist_added`) without
  /// letting a pending or older local confirmation regress.
  void observeRemote(
    WatchlistKey key, {
    required bool? added,
    int? snapshotRevision,
  }) {
    if (added == null) return;
    final entry = state[key];
    if (!canAcceptRemoteSnapshot(entry, snapshotRevision)) return;
    put(
      key,
      WatchlistEntry(
        added: added,
        confirmedRevision: entry?.confirmedRevision,
        status: MutationStatus.idle,
      ),
    );
    _mirror(key, added);
  }

  /// Keeps the illust-series store's `watchlistAdded` flag in step with
  /// every confirmed watch change (online commit, queued replay, remote
  /// observe). Novel series have no canonical store — the series bar reads
  /// this store's entry ahead of the detail flag.
  void _mirror(WatchlistKey key, bool added) {
    if (key.type != WatchlistType.manga) return;
    ref
        .read(illustSeriesStoreProvider.notifier)
        .markWatchlist(key.seriesId, added);
  }
}

final watchlistStoreProvider =
    NotifierProvider<WatchlistStore, Map<WatchlistKey, WatchlistEntry>>(
      WatchlistStore.new,
    );

/// Local "already seen" cursor for the new-content badge: the newest
/// `latest_content_id` the user opened on this device, per account, series
/// type and series id. A series never opened reads as unseen.
class WatchlistReadCursor {
  WatchlistReadCursor(this._preferences);

  final SharedPreferencesAsync _preferences;

  static String _key(String accountId, WatchlistKey key) =>
      PreferenceKeys.watchlistReadCursor(
        accountId,
        key.type.apiValue,
        key.seriesId,
      );

  /// The latest content id the user has opened locally; null = never seen.
  Future<int?> read(String accountId, WatchlistKey key) async {
    final value = await _preferences.getInt(_key(accountId, key));
    return value == null || value <= 0 ? null : value;
  }

  /// Marks the series as seen up to [latestContentId] — writes only move
  /// the cursor forward so reopening an older work never revives a badge.
  Future<void> markSeen(
    String accountId,
    WatchlistKey key,
    int latestContentId,
  ) async {
    final current = await read(accountId, key);
    if (current != null && current >= latestContentId) return;
    await _preferences.setInt(_key(accountId, key), latestContentId);
  }
}

final watchlistReadCursorProvider = Provider<WatchlistReadCursor>((ref) {
  return WatchlistReadCursor(ref.watch(sharedPreferencesProvider));
});
