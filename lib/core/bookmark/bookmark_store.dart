/// Account-scoped confirmed/pending bookmark state and mutation ownership.
/// [BookmarkStore] is the sole shared owner of bookmark flags; widgets invoke
/// its typed actions. See `backend/stores.md`.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../mutation/account_scoped_mutation_store.dart';
import '../mutation/keyed_state_listeners.dart';
import '../mutation/mutation_models.dart';
import '../network/api_error.dart';
import 'bookmark_models.dart';

/// Canonical, account-scoped bookmark mutation store.
///
/// Every operation carries the account/credential/network boundary at which
/// it was created. The shared ledger owns dedupe, cancellation and stale
/// response telemetry; this store owns only confirmed bookmark state and the
/// UI-visible lifecycle.
class BookmarkStore extends Notifier<Map<BookmarkKey, BookmarkEntry>>
    with
        AccountScopedMutationStore<Map<BookmarkKey, BookmarkEntry>>,
        KeyedStateListeners<BookmarkKey> {
  @override
  Map<BookmarkKey, BookmarkEntry> build() {
    initAccountBoundary();
    if (hasKeyListeners) {
      final buildRef = ref;
      scheduleMicrotask(() {
        if (buildRef.mounted) notifyAllKeys();
      });
    }
    return {};
  }

  void _put(BookmarkKey key, BookmarkEntry entry) {
    state = {...state, key: entry};
    notifyKey(key);
  }

  BookmarkEntry? entryOf(BookmarkKey key) => state[key];

  BookmarkOp? beginAdd(
    BookmarkKey key,
    BookmarkRestrict restrict, {
    List<String> tags = const [],
  }) => _begin(key, BookmarkOpKind.add, restrict, tags);

  BookmarkOp? beginDelete(BookmarkKey key) =>
      _begin(key, BookmarkOpKind.delete, BookmarkRestrict.public, const []);

  BookmarkOp? _begin(
    BookmarkKey key,
    BookmarkOpKind kind,
    BookmarkRestrict restrict,
    List<String> tags,
  ) {
    final boundary = requireBoundary();
    final envelope = ledger.begin(
      boundary: boundary,
      entityType: key.type.name,
      entityId: '${key.type.name}:${key.id}',
      operation: 'bookmark.${kind.name}',
      ownerId: 'bookmark:${key.type.name}:${key.id}',
    );
    if (envelope == null) return null;
    final previous = state[key];
    final operation = BookmarkOp(
      key: key,
      envelope: envelope,
      kind: kind,
      restrict: restrict,
      tags: tags,
    );
    _put(
      key,
      BookmarkEntry(
        bookmarked: previous?.bookmarked ?? false,
        restrict: previous?.restrict,
        tags: previous?.tags ?? const [],
        pending: operation,
        wish: kind == BookmarkOpKind.add,
        confirmedRevision: previous?.confirmedRevision,
        status: MutationStatus.pending,
      ),
    );
    return operation;
  }

  /// Records a tap on an unsettled [key]: the shown value follows [wish] at
  /// once while the request in flight carries on; the actions follow up once
  /// it settles. Between requests, a wish back to the confirmed value ends
  /// the follow-up.
  void want(BookmarkKey key, bool wish) {
    final entry = state[key];
    if (entry == null || !entry.isUnsettled) return;
    final settled = !entry.isPending && wish == entry.bookmarked;
    _put(key, entry.copyWith(wish: wish, clearWish: settled));
  }

  /// [operation] failed on connectivity and now waits in the offline queue.
  void markQueued(BookmarkOp operation) {
    final entry = state[operation.key];
    if (entry?.pending?.envelope != operation.envelope) return;
    _put(operation.key, entry!.copyWith(status: MutationStatus.queued));
  }

  /// Confirms only the still-owned operation. A late result from a
  /// superseded, switched, refreshed or disposed owner cannot update state.
  /// A wish the user made meanwhile survives when it differs from the
  /// committed value, for the follow-up request.
  void commit(BookmarkOp operation) {
    if (!_owns(operation)) return;
    final added = operation.kind == BookmarkOpKind.add;
    final wish = state[operation.key]?.wish;
    ledger.finish(operation.envelope);
    _put(
      operation.key,
      BookmarkEntry(
        bookmarked: added,
        restrict: added ? operation.restrict : null,
        tags: added ? operation.tags : const [],
        wish: wish == added ? null : wish,
        confirmedRevision: operation.revision,
        status: MutationStatus.confirmed,
      ),
    );
    onConfirmed?.call(operation.key, added);
  }

  /// Ends the operation and rolls the shown value back to the last
  /// confirmed one, with a visible failure — unless the user had already
  /// tapped away from the operation's target, which makes the failure moot.
  void fail(BookmarkOp operation, Object error) {
    if (!_owns(operation)) return;
    final previous = state[operation.key];
    final cancelled =
        error is ApiCancelled ||
        operation.isCancelled ||
        previous?.wish != (operation.kind == BookmarkOpKind.add);
    if (cancelled) {
      ledger.discard(operation.envelope, MutationDiscardReason.cancelled);
    } else {
      ledger.finish(operation.envelope);
    }
    if (previous == null || previous.pending?.envelope != operation.envelope) {
      return;
    }
    _put(
      operation.key,
      BookmarkEntry(
        bookmarked: previous.bookmarked,
        restrict: previous.restrict,
        tags: previous.tags,
        error: cancelled ? null : error,
        confirmedRevision: previous.confirmedRevision,
        status: cancelled ? MutationStatus.cancelled : MutationStatus.failed,
      ),
    );
  }

  /// Explicitly cancels a pending operation owned by a page/lifecycle.
  bool cancel(BookmarkOp operation) {
    if (!_owns(operation)) return false;
    ledger.discard(operation.envelope, MutationDiscardReason.cancelled);
    final previous = state[operation.key];
    if (previous?.pending?.envelope != operation.envelope) return false;
    _put(
      operation.key,
      BookmarkEntry(
        bookmarked: previous!.bookmarked,
        restrict: previous.restrict,
        tags: previous.tags,
        confirmedRevision: previous.confirmedRevision,
        status: MutationStatus.cancelled,
      ),
    );
    return true;
  }

  /// Settles an offline-replayed intent. When the pending operation that
  /// produced the queued action is still owned, it commits through the
  /// normal ledger path; otherwise the confirmed value merges like a remote
  /// snapshot (process restarted, or a newer pending op owns the key).
  void settleQueued(
    BookmarkKey key, {
    required bool bookmarked,
    BookmarkRestrict? restrict,
    List<String> tags = const [],
  }) {
    final pending = state[key]?.pending;
    if (pending != null &&
        (pending.kind == BookmarkOpKind.add) == bookmarked &&
        _owns(pending)) {
      commit(pending);
      return;
    }
    observeRemote(key, bookmarked: bookmarked, restrict: restrict);
  }

  /// Rolls back a queued offline intent whose background replay failed
  /// permanently so the entry leaves `MutationStatus.queued` and accepts
  /// subsequent taps and remote snapshots.
  void failQueued(
    BookmarkKey key, {
    required bool bookmarked,
    required Object error,
  }) {
    final entry = state[key];
    final pending = entry?.pending;
    if (entry == null ||
        !entry.isQueued ||
        pending == null ||
        (pending.kind == BookmarkOpKind.add) != bookmarked) {
      return;
    }
    fail(pending, error);
  }

  /// Merges a remote bookmark snapshot. Pending/local-confirmed state is
  /// protected by the same revision boundary used by the request owner.
  void observeRemote(
    BookmarkKey key, {
    bool? bookmarked,
    BookmarkRestrict? restrict,
    int? snapshotRevision,
  }) => observeRemoteAll([
    (key: key, bookmarked: bookmarked, restrict: restrict),
  ], snapshotRevision: snapshotRevision);

  /// [observeRemote] for a whole payload under one state write. A feed page
  /// carries ~30 snapshots; a write per snapshot copied the entire map and
  /// woke every bookmark listener once per work, on the frame the page
  /// landed. Snapshots that change nothing skip the write altogether.
  void observeRemoteAll(
    Iterable<BookmarkSnapshot> snapshots, {
    int? snapshotRevision,
  }) {
    if (snapshotRevision != null && snapshotRevision < boundaryRevision) {
      return;
    }
    Map<BookmarkKey, BookmarkEntry>? next;
    List<BookmarkKey>? changed;
    for (final snapshot in snapshots) {
      final merged = _mergeRemote(
        (next ?? state)[snapshot.key],
        snapshot,
        snapshotRevision,
      );
      if (merged != null) {
        (next ??= {...state})[snapshot.key] = merged;
        (changed ??= <BookmarkKey>[]).add(snapshot.key);
      }
    }
    if (next != null) {
      state = next;
      notifyKeys(changed!);
    }
  }

  /// The entry [snapshot] settles [entry] to — null when the revision gate
  /// rejects it or it would leave the entry as it is.
  static BookmarkEntry? _mergeRemote(
    BookmarkEntry? entry,
    BookmarkSnapshot snapshot,
    int? snapshotRevision,
  ) {
    final (key: _, :bookmarked, :restrict) = snapshot;
    if (bookmarked == null && restrict == null) return null;
    if (entry != null) {
      if (entry.isUnsettled) return null;
      final confirmed = entry.confirmedRevision;
      if (snapshotRevision != null &&
          confirmed != null &&
          snapshotRevision < confirmed) {
        return null;
      }
    }
    final nextBookmarked = bookmarked ?? entry?.bookmarked ?? false;
    final nextRestrict = restrict ?? entry?.restrict;
    if (entry == null && !nextBookmarked && nextRestrict == null) {
      return null;
    }
    if (entry != null &&
        (entry.status == MutationStatus.idle ||
            entry.status == MutationStatus.confirmed) &&
        entry.pending == null &&
        entry.error == null &&
        entry.bookmarked == nextBookmarked &&
        entry.restrict == nextRestrict) {
      return null;
    }
    return BookmarkEntry(
      bookmarked: nextBookmarked,
      restrict: nextRestrict,
      tags: entry?.tags ?? const [],
      confirmedRevision: entry?.confirmedRevision,
      status: MutationStatus.idle,
    );
  }

  bool _owns(BookmarkOp operation) => ownsMutation(
    operation.envelope,
    isPendingOwner: () =>
        state[operation.key]?.pending?.envelope == operation.envelope,
    onBoundaryCancelled: () => _setCancelled(operation),
  );

  @override
  void settlePendingOnBoundaryInvalidated() {
    Map<BookmarkKey, BookmarkEntry>? next;
    List<BookmarkKey>? changed;
    for (final item in state.entries) {
      if (!item.value.isUnsettled) continue;
      (next ??= {...state})[item.key] = BookmarkEntry(
        bookmarked: item.value.bookmarked,
        restrict: item.value.restrict,
        tags: item.value.tags,
        confirmedRevision: item.value.confirmedRevision,
        status: MutationStatus.cancelled,
      );
      (changed ??= <BookmarkKey>[]).add(item.key);
    }
    if (next != null) {
      state = next;
      notifyKeys(changed!);
    }
  }

  void _setCancelled(BookmarkOp operation) {
    final previous = state[operation.key];
    if (previous?.pending?.envelope != operation.envelope) return;
    _put(
      operation.key,
      BookmarkEntry(
        bookmarked: previous!.bookmarked,
        restrict: previous.restrict,
        tags: previous.tags,
        confirmedRevision: previous.confirmedRevision,
        status: MutationStatus.cancelled,
      ),
    );
  }

  /// Set by illustStoreProvider so confirmed changes mirror into the shared
  /// entity map without a provider cycle.
  void Function(BookmarkKey key, bool bookmarked)? onConfirmed;
}

final bookmarkStoreProvider =
    NotifierProvider<BookmarkStore, Map<BookmarkKey, BookmarkEntry>>(
      BookmarkStore.new,
    );
