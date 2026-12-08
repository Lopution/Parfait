/// Shared optimistic-toggle action execution and offline-queue redirection
/// (`BookmarkActions`, `FollowActions`, `WatchlistActions`). Must never import
/// or reference entity stores (`STORE-04`).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../actionqueue/action_bootstrap.dart';
import '../actionqueue/action_models.dart';
import '../network/api_error.dart';
import 'optimistic_toggle_store.dart';

/// Offline action-queue payload descriptor for a toggle mutation.
typedef OfflineToggleAction = ({
  String type,
  String dedupeKey,
  Map<String, Object?> payload,
});

/// Handles a tap while [entry] is unsettled: in flight it records [wish] so
/// `settleToggle` follows up; queued offline it drops the pending queue row
/// and cancels the operation.
Future<void> redirectToggleTap<
  K,
  E extends ToggleMutationEntry<Op>,
  Op extends ToggleMutationOp<K>
>(
  Ref ref,
  OptimisticToggleStore<K, E, Op> store,
  E entry,
  K key,
  bool wish, {
  required String dedupeKey,
}) async {
  final operation = entry.pending;
  if (operation == null || !entry.isQueued) {
    store.want(key, wish);
    return;
  }
  final dropped = await ref
      .read(actionQueueProvider)
      .dropPending(owner: operation.accountId, dedupeKey: dedupeKey);
  if (dropped) store.cancel(operation);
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
