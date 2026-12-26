/// Shared account-scoped `Map<int, T>` entity store base (`STORE-02`,
/// `STORE-12`).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:meta/meta.dart';

import '../auth/account_store.dart';

/// Base notifier for account-scoped entity stores keyed by integer id.
///
/// Rebuilds to an empty map whenever the active account id changes so data
/// from a previous account never leaks across an account switch.
abstract class AccountScopedEntityStore<T> extends Notifier<Map<int, T>> {
  @override
  Map<int, T> build() {
    ref.watch(accountStoreProvider.select((async) => async.value?.current?.id));
    return {};
  }

  T? get(int id) => state[id];

  List<T> getAll(Iterable<int> ids) => [
    for (final id in ids)
      if (state[id] != null) state[id]!,
  ];

  @protected
  void mergeById(
    Iterable<T> incoming,
    int Function(T entity) idOf, {
    T Function(T existing, T incoming)? merge,
  }) {
    Map<int, T>? next;
    for (final entity in incoming) {
      final id = idOf(entity);
      final existing = (next ?? state)[id];
      final merged = existing == null || merge == null
          ? entity
          : merge(existing, entity);
      if (!identical(existing, merged)) {
        (next ??= Map<int, T>.of(state))[id] = merged;
      }
    }
    if (next != null) state = next;
  }
}
