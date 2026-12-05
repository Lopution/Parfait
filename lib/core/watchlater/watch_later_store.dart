import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/account_store.dart';
import '../entity/illust_entity.dart';
import '../errors/no_retry.dart';
import '../network/data_worker.dart';
import '../platform/app_storage_paths.dart';
import '../recommendation/recommendation_providers.dart';
import 'watch_later_database.dart';
import 'watch_later_repository.dart';

final watchLaterDatabaseProvider = Provider<WatchLaterDatabase>((ref) {
  final database = WatchLaterDatabase(
    databasePath: ref
        .watch(appStoragePathsProvider)
        .databasePath(WatchLaterDatabase.databaseName),
  );
  ref.onDispose(database.close);
  return database;
});

/// What [WatchLaterStore.removeAll] took off whose list.
typedef WatchLaterRemoval = ({String accountId, List<WatchLaterEntry> entries});

final watchLaterRepositoryProvider = Provider<WatchLaterRepository>((ref) {
  return WatchLaterRepository(
    database: ref.watch(watchLaterDatabaseProvider),
    worker: ref.watch(dataWorkerProvider),
  );
});

/// Account-scoped watch-later list, newest first. Pure-local: the store
/// talks to SQLite only, so the feature works without connectivity and an
/// account switch just rebuilds with the new account's rows.
class WatchLaterStore extends AsyncNotifier<List<WatchLaterEntry>> {
  @override
  Future<List<WatchLaterEntry>> build() {
    final accountId = ref.watch(
      accountStoreProvider.select((async) => async.value?.usableCurrent?.id),
    );
    if (accountId == null) return Future.value(const <WatchLaterEntry>[]);
    return ref.read(watchLaterRepositoryProvider).list(accountId);
  }

  String? get _accountId =>
      ref.read(accountStoreProvider).value?.usableCurrent?.id;

  /// Idempotent: re-adding refreshes the timestamp. Returns false when no
  /// account is logged in (nothing to key the row to).
  Future<bool> add(IllustEntity entity) async {
    final accountId = _accountId;
    if (accountId == null) return false;
    final repository = ref.read(watchLaterRepositoryProvider);
    final addedAt = await repository.add(accountId, entity);
    ref
        .read(recommendationSignalBridgeProvider)
        .recordWatchLaterAdded(accountId: accountId, entity: entity);
    if (_accountId == accountId) {
      final current = state.value;
      if (current != null) {
        state = AsyncData([
          WatchLaterEntry(addedAt: addedAt, entity: entity),
          for (final entry in current)
            if (entry.entity.id != entity.id) entry,
        ]);
      } else {
        ref.invalidateSelf();
      }
    }
    return true;
  }

  /// Removes [illustIds] from [accountId] (or the current account when omitted)
  /// in one transaction. When [accountId] is supplied after an async delay,
  /// passing [entries] captured before the delay removes strictly from that
  /// account without touching another account's rows; without [entries], a
  /// mismatch against the current account is refused safely.
  Future<WatchLaterRemoval?> removeAll(
    Iterable<int> illustIds, {
    String? accountId,
    List<WatchLaterEntry>? entries,
  }) async {
    final activeAccountId = _accountId;
    final targetAccountId = accountId ?? activeAccountId;
    if (targetAccountId == null) return null;
    final ids = illustIds.toSet();
    final List<WatchLaterEntry> source;
    if (entries != null) {
      source = entries;
    } else if (activeAccountId == targetAccountId) {
      source = state.value ?? const <WatchLaterEntry>[];
    } else {
      return null;
    }
    final toRemove = [
      for (final entry in source)
        if (ids.contains(entry.entity.id)) entry,
    ];
    if (toRemove.isEmpty) return null;
    await ref.read(watchLaterRepositoryProvider).removeAll(targetAccountId, [
      for (final entry in toRemove) entry.entity.id,
    ]);
    ref
        .read(recommendationSignalBridgeProvider)
        .recordWatchLaterRemoved(
          accountId: targetAccountId,
          illustIds: [for (final entry in toRemove) entry.entity.id],
        );
    if (_accountId == targetAccountId) {
      final current = state.value;
      if (current != null) {
        state = AsyncData([
          for (final entry in current)
            if (!ids.contains(entry.entity.id)) entry,
        ]);
      } else {
        ref.invalidateSelf();
      }
    }
    return (accountId: targetAccountId, entries: toRemove);
  }

  /// Undo for [removeAll]: re-inserts the entries with their original
  /// `addedAt`, so they land back at their old positions. Returns false —
  /// and restores nothing — once another account (or none) is current:
  /// the entries belong to the account they were removed from.
  Future<bool> restoreAll(WatchLaterRemoval removal) async {
    if (_accountId != removal.accountId) return false;
    await ref
        .read(watchLaterRepositoryProvider)
        .restoreAll(removal.accountId, removal.entries);
    ref
        .read(recommendationSignalBridgeProvider)
        .recordWatchLaterAddedBatch(
          accountId: removal.accountId,
          entities: [for (final entry in removal.entries) entry.entity],
        );
    if (_accountId == removal.accountId) {
      final current = state.value;
      if (current != null) {
        final restoredIds = {for (final e in removal.entries) e.entity.id};
        final merged = [
          for (final entry in current)
            if (!restoredIds.contains(entry.entity.id)) entry,
          ...removal.entries,
        ]..sort((a, b) => b.addedAt.compareTo(a.addedAt));
        state = AsyncData(merged);
      } else {
        ref.invalidateSelf();
      }
    }
    return true;
  }

  Future<void> clear() async {
    final accountId = _accountId;
    if (accountId == null) return;
    await ref.read(watchLaterRepositoryProvider).clear(accountId);
    ref
        .read(recommendationSignalBridgeProvider)
        .recordWatchLaterCleared(accountId);
    if (_accountId == accountId) {
      state = const AsyncData(<WatchLaterEntry>[]);
    }
  }

  bool contains(int illustId) {
    return (state.value ?? const <WatchLaterEntry>[]).any(
      (entry) => entry.entity.id == illustId,
    );
  }
}

final watchLaterStoreProvider =
    AsyncNotifierProvider<WatchLaterStore, List<WatchLaterEntry>>(
      WatchLaterStore.new,
      retry: noRetry,
    );
