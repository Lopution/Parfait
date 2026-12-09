import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../mutation/mutation_models.dart';
import '../mutation/optimistic_toggle_store.dart';
import 'follow_models.dart';

/// Canonical, account-scoped follow mutation state.
///
/// User cards and profile headers observe confirmed state here. Each pending
/// operation is fenced by the account, credential and network revision that
/// created it; a late response can therefore never update another account.
class FollowStore
    extends OptimisticToggleStore<int, FollowEntry, FollowOperation> {
  FollowOperation? beginAdd(
    int userId, {
    FollowRestrict restrict = FollowRestrict.public,
  }) => _begin(userId, FollowOperationKind.add, restrict);

  FollowOperation? beginDelete(int userId) =>
      _begin(userId, FollowOperationKind.delete, FollowRestrict.public);

  FollowOperation? _begin(
    int userId,
    FollowOperationKind kind,
    FollowRestrict restrict,
  ) {
    if (userId <= 0) throw const FormatException('userId must be positive');
    return beginOperation(
      userId,
      entityType: 'user',
      entityId: '$userId',
      operation: 'follow.${kind.name}',
      ownerId: 'follow:$userId',
      createOp: (envelope) => FollowOperation(
        userId: userId,
        envelope: envelope,
        kind: kind,
        restrict: restrict,
      ),
    );
  }

  @override
  FollowEntry rebuildEntry(
    FollowEntry? previous, {
    required FollowOperation? pending,
    required bool? wish,
    required Object? error,
    required MutationStatus status,
  }) => FollowEntry(
    followed: previous?.followed ?? false,
    restrict: previous?.restrict,
    pending: pending,
    wish: wish,
    error: error,
    confirmedRevision: previous?.confirmedRevision,
    status: status,
  );

  @override
  FollowEntry buildCommittedEntry(
    FollowOperation operation, {
    required bool? wish,
  }) {
    final added = operation.targetValue;
    return FollowEntry(
      followed: added,
      restrict: added ? operation.restrict : null,
      wish: wish,
      confirmedRevision: operation.revision,
      status: MutationStatus.confirmed,
    );
  }

  /// Settles an offline-replayed intent. When the pending operation that
  /// produced the queued action is still owned, it commits through the
  /// normal ledger path; otherwise the confirmed value merges like a remote
  /// snapshot (process restarted, or a newer pending op owns the entry).
  void settleQueued(
    int userId, {
    required bool followed,
    FollowRestrict? restrict,
  }) => settleQueuedValue(
    userId,
    followed,
    () => observeRemote(userId, followed: followed, restrict: restrict),
  );

  /// Rolls back a queued offline intent whose background replay failed
  /// permanently so the entry leaves `MutationStatus.queued` and accepts
  /// subsequent taps and remote snapshots.
  void failQueued(
    int userId, {
    required bool followed,
    required Object error,
  }) => failQueuedValue(userId, followed, error);

  /// Merges relationship state from a remote user payload without allowing a
  /// pending or older local confirmation to regress it.
  void observeRemote(
    int userId, {
    required bool? followed,
    FollowRestrict? restrict,
    int? snapshotRevision,
  }) => observeRemoteAll([
    (userId: userId, followed: followed, restrict: restrict),
  ], snapshotRevision: snapshotRevision);

  /// [observeRemote] for a whole payload under one state write.
  void observeRemoteAll(
    Iterable<FollowSnapshot> snapshots, {
    int? snapshotRevision,
  }) => applyRemoteBatch(
    snapshots,
    snapshotRevision: snapshotRevision,
    keyOf: (snapshot) => snapshot.userId,
    merge: (entry, snapshot, rev) => mergeRestrictedRemote(
      entry,
      confirmed: snapshot.followed,
      restrict: snapshot.restrict,
      existingRestrict: entry?.restrict,
      snapshotRevision: rev,
      clearRestrictWhenFalse: true,
      build: (followed, restrict) => FollowEntry(
        followed: followed,
        restrict: restrict,
        confirmedRevision: entry?.confirmedRevision,
        status: MutationStatus.idle,
      ),
    ),
  );
}

final followStoreProvider =
    NotifierProvider<FollowStore, Map<int, FollowEntry>>(FollowStore.new);
