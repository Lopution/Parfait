/// Watchlist (追更) mutation entry point — toggles series following with
/// the same offline-queue contract as bookmark/follow actions.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../actionqueue/action_models.dart';
import '../mutation/mutation_models.dart';
import '../mutation/toggle_mutation_actions.dart';
import 'watchlist_models.dart';
import 'watchlist_repository.dart';
import 'watchlist_store.dart';

class _WatchlistActions {
  _WatchlistActions(this._ref);

  final Ref _ref;

  /// Flips the shown value at once and settles on the server one request
  /// at a time — the [_BookmarkActions.toggle] rules, without Undo.
  Future<void> toggle(WatchlistKey key) {
    final store = _ref.read(watchlistStoreProvider.notifier);
    return dispatchToggle(
      _ref,
      store,
      key,
      dedupeKey: key.dedupeKey,
      onStart: (wish) async {
        Future<bool> request(bool target) async {
          final operation = target
              ? store.beginAdd(key)
              : store.beginDelete(key);
          return operation != null && await _run(store, operation);
        }

        await settleToggle(
          first: () => request(wish),
          request: request,
          nextWish: () => store.entryOf(key)?.wish,
        );
      },
    );
  }

  /// True when the server confirmed [operation].
  Future<bool> _run(WatchlistStore store, WatchlistOp operation) {
    final repository = _ref.read(watchlistRepositoryProvider);
    return runToggleOperation(
      _ref,
      store,
      operation,
      execute: () => switch (operation.kind) {
        WatchlistOpKind.add => repository.add(
          operation.key,
          cancelToken: operation.cancelToken,
        ),
        WatchlistOpKind.delete => repository.delete(
          operation.key,
          cancelToken: operation.cancelToken,
        ),
      },
      offlineAction: (
        type: switch (operation.kind) {
          WatchlistOpKind.add => ActionTypes.watchlistAdd,
          WatchlistOpKind.delete => ActionTypes.watchlistDelete,
        },
        dedupeKey: operation.key.dedupeKey,
        payload: {
          'seriesType': operation.key.type.apiValue,
          'seriesId': operation.key.seriesId,
        },
      ),
    );
  }
}

final watchlistActionsProvider = Provider<_WatchlistActions>((ref) {
  return _WatchlistActions(ref);
});
