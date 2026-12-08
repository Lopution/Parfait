/// Shared optimistic boolean toggle mutation base (`BookmarkStore`,
/// `FollowStore`, `WatchlistStore`). Owns account-boundary fencing, O(1)
/// per-key notification fan-out, and pending/queued/commit/fail/cancel/remote
/// transitions without referencing any entity store (`STORE-04`).
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/api_error.dart';
import '../network/pixiv_http_client.dart';
import 'account_scoped_mutation_store.dart';
import 'keyed_state_listeners.dart';
import 'mutation_models.dart';

/// Shared handle for an in-flight boolean toggle mutation.
@immutable
abstract class ToggleMutationOp<K> {
  const ToggleMutationOp({required this.envelope});

  /// Canonical target key in the owning store map.
  K get toggleKey;

  final MutationEnvelope envelope;

  /// Target confirmed boolean value (`true` for add, `false` for delete).
  bool get targetValue;

  int get revision => envelope.revision;

  String get accountId => envelope.accountId;

  CancelToken get cancelToken => envelope.cancelToken;

  bool get isCancelled => envelope.isCancelled;
}

/// Shared confirmed + optimistic lifecycle state for one toggleable target.
@immutable
abstract class ToggleMutationEntry<Op> {
  const ToggleMutationEntry({
    this.pending,
    this.wish,
    this.error,
    this.confirmedRevision,
    this.status = MutationStatus.idle,
  });

  /// Last confirmed server value. Never flipped before commit; UI reads
  /// [shown].
  bool get confirmedValue;

  /// Operation in flight or queued offline, if any.
  final Op? pending;

  /// Latest user choice while unsettled; null once confirmed or rolled back.
  final bool? wish;

  /// Failure of the most recent operation, cleared on the next begin/commit.
  final Object? error;

  /// Store revision at the last locally confirmed change; older remote
  /// snapshots are ignored.
  final int? confirmedRevision;

  final MutationStatus status;

  /// What the UI shows: the user's wish immediately, the confirmed value after.
  bool get shown => wish ?? confirmedValue;

  /// In flight or queued offline.
  bool get isPending =>
      pending != null &&
      (status == MutationStatus.pending || status == MutationStatus.queued);

  bool get isQueued => status == MutationStatus.queued && pending != null;

  /// A request is pending or a wish still awaits its follow-up request;
  /// remote snapshots must not overwrite either.
  bool get isUnsettled => isPending || wish != null;

  /// True when settled cleanly with no pending op or error.
  bool get isSettledClean =>
      (status == MutationStatus.idle || status == MutationStatus.confirmed) &&
      pending == null &&
      error == null;
}

/// Canonical, account-scoped optimistic toggle mutation store.
///
/// Subclasses provide domain-specific entry constructors and entity-mirroring
/// hooks (`onEntryConfirmed`) while sharing the full ledger/wish/rollback/
/// offline-queue/remote-merge state machine.
abstract class OptimisticToggleStore<
  K,
  E extends ToggleMutationEntry<Op>,
  Op extends ToggleMutationOp<K>
>
    extends Notifier<Map<K, E>>
    with AccountScopedMutationStore<Map<K, E>>, KeyedStateListeners<K> {
  /// Optional mirror callback set by entity stores so confirmed changes
  /// propagate without a provider dependency cycle (`STORE-04`).
  void Function(K key, bool value)? onConfirmed;

  @override
  Map<K, E> build() {
    initAccountBoundary();
    if (hasKeyListeners) {
      final buildRef = ref;
      scheduleMicrotask(() {
        if (buildRef.mounted) notifyAllKeys();
      });
    }
    return {};
  }

  E? entryOf(K key) => state[key];

  @protected
  void put(K key, E entry) {
    state = {...state, key: entry};
    notifyKey(key);
  }

  /// Builds the pending entry written when [operation] begins.
  @protected
  E buildPendingEntry(E? previous, Op operation);

  /// Returns a copy of [entry] with updated [wish] (or cleared when
  /// [clearWish] is true).
  @protected
  E withWish(E entry, bool wish, {required bool clearWish});

  /// Returns a copy of [entry] with [status] updated (used for `queued`).
  @protected
  E withStatus(E entry, MutationStatus status);

  /// Builds the confirmed entry when [operation] commits.
  @protected
  E buildCommittedEntry(Op operation, {required bool? wish});

  /// Builds the rolled-back entry when [previous]'s pending operation fails,
  /// is cancelled, or its account boundary invalidates.
  @protected
  E buildRolledBackEntry(
    E previous, {
    required MutationStatus status,
    Object? error,
  });

  /// Hook invoked after [commit] updates state, before [onConfirmed].
  @protected
  void onEntryConfirmed(K key, bool value) {}

  @protected
  Op? beginOperation(
    K key, {
    required String entityType,
    required String entityId,
    required String operation,
    required String ownerId,
    required Op Function(MutationEnvelope envelope) createOp,
  }) {
    final boundary = requireBoundary();
    final envelope = ledger.begin(
      boundary: boundary,
      entityType: entityType,
      entityId: entityId,
      operation: operation,
      ownerId: ownerId,
    );
    if (envelope == null) return null;
    final op = createOp(envelope);
    put(key, buildPendingEntry(state[key], op));
    return op;
  }

  /// Records a tap on an unsettled [key]: the shown value follows [wish] at
  /// once while the in-flight request finishes; between requests, wishing back
  /// to the confirmed value ends the follow-up.
  void want(K key, bool wish) {
    final entry = state[key];
    if (entry == null || !entry.isUnsettled) return;
    final settled = !entry.isPending && wish == entry.confirmedValue;
    put(key, withWish(entry, wish, clearWish: settled));
  }

  /// [operation] failed on connectivity and now waits in the offline queue.
  void markQueued(Op operation) {
    final entry = state[operation.toggleKey];
    if (entry?.pending?.envelope != operation.envelope) return;
    put(operation.toggleKey, withStatus(entry!, MutationStatus.queued));
  }

  /// Confirms only the still-owned operation; a wish made meanwhile survives
  /// when it differs from the committed value for the follow-up request.
  void commit(Op operation) {
    if (!ownsOperation(operation)) return;
    final added = operation.targetValue;
    final wish = state[operation.toggleKey]?.wish;
    ledger.finish(operation.envelope);
    put(
      operation.toggleKey,
      buildCommittedEntry(operation, wish: wish == added ? null : wish),
    );
    onEntryConfirmed(operation.toggleKey, added);
    onConfirmed?.call(operation.toggleKey, added);
  }

  /// Ends [operation] and rolls back to the last confirmed value, silently
  /// when cancelled or when the user already tapped away from the target.
  void fail(Op operation, Object error) {
    if (!ownsOperation(operation)) return;
    final previous = state[operation.toggleKey];
    final cancelled =
        error is ApiCancelled ||
        operation.isCancelled ||
        previous?.wish != operation.targetValue;
    if (cancelled) {
      ledger.discard(operation.envelope, MutationDiscardReason.cancelled);
    } else {
      ledger.finish(operation.envelope);
    }
    if (previous == null || previous.pending?.envelope != operation.envelope) {
      return;
    }
    put(
      operation.toggleKey,
      buildRolledBackEntry(
        previous,
        status: cancelled ? MutationStatus.cancelled : MutationStatus.failed,
        error: cancelled ? null : error,
      ),
    );
  }

  /// Explicitly cancels a pending or queued operation.
  bool cancel(Op operation) {
    if (!ownsOperation(operation)) return false;
    ledger.discard(operation.envelope, MutationDiscardReason.cancelled);
    final previous = state[operation.toggleKey];
    if (previous?.pending?.envelope != operation.envelope) return false;
    put(
      operation.toggleKey,
      buildRolledBackEntry(previous!, status: MutationStatus.cancelled),
    );
    return true;
  }

  @protected
  void settleQueuedValue(K key, bool value, void Function() fallbackRemote) {
    final pending = state[key]?.pending;
    if (pending != null &&
        pending.targetValue == value &&
        ownsOperation(pending)) {
      commit(pending);
      return;
    }
    fallbackRemote();
  }

  @protected
  void failQueuedValue(K key, bool value, Object error) {
    final entry = state[key];
    final pending = entry?.pending;
    if (entry == null ||
        !entry.isQueued ||
        pending == null ||
        pending.targetValue != value) {
      return;
    }
    fail(pending, error);
  }

  /// Checks whether [entry] can accept a remote observation at
  /// [snapshotRevision] without regressing unsettled or newer local state.
  @protected
  bool canAcceptRemoteSnapshot(E? entry, int? snapshotRevision) {
    if (snapshotRevision != null && snapshotRevision < boundaryRevision) {
      return false;
    }
    if (entry == null) return true;
    if (entry.isUnsettled) return false;
    final confirmed = entry.confirmedRevision;
    return snapshotRevision == null ||
        confirmed == null ||
        snapshotRevision >= confirmed;
  }

  /// Merges a batch of remote observations in one state write and one
  /// per-changed-key notification wave (`STORE-02`).
  @protected
  void applyRemoteBatch<Snap>(
    Iterable<Snap> snapshots, {
    int? snapshotRevision,
    required K Function(Snap snapshot) keyOf,
    required E? Function(E? existing, Snap snapshot, int? snapshotRevision)
    merge,
  }) {
    if (snapshotRevision != null && snapshotRevision < boundaryRevision) {
      return;
    }
    Map<K, E>? next;
    List<K>? changed;
    for (final snapshot in snapshots) {
      final key = keyOf(snapshot);
      final merged = merge((next ?? state)[key], snapshot, snapshotRevision);
      if (merged != null) {
        (next ??= {...state})[key] = merged;
        (changed ??= <K>[]).add(key);
      }
    }
    if (next != null) {
      state = next;
      notifyKeys(changed!);
    }
  }

  @protected
  bool ownsOperation(Op operation) => ownsMutation(
    operation.envelope,
    isPendingOwner: () =>
        state[operation.toggleKey]?.pending?.envelope == operation.envelope,
    onBoundaryCancelled: () => _setCancelled(operation),
  );

  @override
  void settlePendingOnBoundaryInvalidated() {
    Map<K, E>? next;
    List<K>? changed;
    for (final item in state.entries) {
      if (!item.value.isUnsettled) continue;
      (next ??= {...state})[item.key] = buildRolledBackEntry(
        item.value,
        status: MutationStatus.cancelled,
      );
      (changed ??= <K>[]).add(item.key);
    }
    if (next != null) {
      state = next;
      notifyKeys(changed!);
    }
  }

  void _setCancelled(Op operation) {
    final previous = state[operation.toggleKey];
    if (previous?.pending?.envelope != operation.envelope) return;
    put(
      operation.toggleKey,
      buildRolledBackEntry(previous!, status: MutationStatus.cancelled),
    );
  }
}
