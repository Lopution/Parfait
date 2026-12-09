/// Shared optimistic-toggle action execution and offline-queue redirection
/// (`BookmarkActions`, `FollowActions`, `WatchlistActions`). Must never import
/// or reference entity stores (`STORE-04`).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../actionqueue/action_bootstrap.dart';
import '../actionqueue/action_models.dart';
import '../network/api_error.dart';
import 'mutation_models.dart';
import 'optimistic_toggle_store.dart';

/// Runs an optimistic toggle settling loop ([settleToggle]) while carrying a
/// restorable snapshot [R] from delete → add (e.g. preserving private
/// visibility and tags when tapping back mid-delete). Returns the removed
/// payload when the final settled operation was a confirmed delete.
Future<R?> settleRestorableToggle<R>({
  required bool wish,
  R? restore,
  required Future<bool> Function(R? restore) add,
  required Future<bool> Function(void Function(R? removed) onRemoved) delete,
  required bool? Function() nextWish,
}) async {
  var removed = restore;
  Future<bool> request(bool target) {
    if (!target) return delete((value) => removed = value);
    final restored = removed;
    removed = null;
    return add(restored);
  }

  final settled = await settleToggle(
    first: () => request(wish),
    request: request,
    nextWish: nextWish,
  );
  return settled ? removed : null;
}

/// Offline action-queue payload descriptor for a toggle mutation.
typedef OfflineToggleAction = ({
  String type,
  String dedupeKey,
  Map<String, Object?> payload,
});

/// Dispatches a toggle for [key] without inserting an extra microtask on the
/// settled or in-flight paths (`STORE-06`, `STORE-07`): settled entries invoke
/// [onStart] synchronously; in-flight entries record `wish` synchronously;
/// queued offline entries drop the pending queue row and cancel the operation.
Future<R?> dispatchToggle<
  K,
  E extends ToggleMutationEntry<Op>,
  Op extends ToggleMutationOp<K>,
  R
>(
  Ref ref,
  OptimisticToggleStore<K, E, Op> store,
  K key, {
  required String dedupeKey,
  required Future<R?> Function(bool wish) onStart,
}) {
  final entry = store.entryOf(key);
  final wish = !(entry?.shown ?? false);
  if (entry == null || !entry.isUnsettled) return onStart(wish);
  final operation = entry.pending;
  if (operation == null || !entry.isQueued) {
    store.want(key, wish);
    return Future<R?>.value();
  }
  return ref
      .read(actionQueueProvider)
      .dropPending(owner: operation.accountId, dedupeKey: dedupeKey)
      .then((dropped) {
        if (dropped) store.cancel(operation);
        return null;
      });
}

/// Executes [execute] for [operation], committing + pumping the offline queue
/// on success, durably enqueueing connectivity failures for replay, and
/// rolling back cancellations or permanent failures. Returns true when
/// confirmed by the server.
Future<bool> runToggleOperation<
  K,
  E extends ToggleMutationEntry<Op>,
  Op extends ToggleMutationOp<K>
>(
  Ref ref,
  OptimisticToggleStore<K, E, Op> store,
  Op operation, {
  required Future<void> Function() execute,
  required OfflineToggleAction offlineAction,
  void Function()? onCommitted,
}) async {
  try {
    await execute();
    store.commit(operation);
    onCommitted?.call();
    // A completed mutation is connectivity evidence — piggyback a queue drain
    // so earlier offline intents replay immediately.
    pumpActionQueue(ref);
    return true;
  } on ApiCancelled {
    store.fail(operation, const ApiCancelled());
  } on ApiError catch (error) {
    if (isConnectivityError(error) &&
        await _enqueueOffline(ref, operation.accountId, offlineAction)) {
      store.markQueued(operation);
    } else {
      store.fail(operation, error);
    }
  } on Object catch (error) {
    // Unexpected failures must never leave a pending entry stuck; the error
    // stays observable in the store entry and the UI.
    store.fail(operation, error);
  }
  return false;
}

Future<bool> _enqueueOffline(
  Ref ref,
  String owner,
  OfflineToggleAction action,
) async {
  try {
    await ref
        .read(actionQueueProvider)
        .enqueue(
          owner: owner,
          type: action.type,
          dedupeKey: action.dedupeKey,
          payload: action.payload,
        );
    return true;
  } on Object {
    return false;
  }
}
