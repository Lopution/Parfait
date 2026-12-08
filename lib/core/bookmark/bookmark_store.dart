/// Account-scoped confirmed/pending bookmark state and mutation ownership.
/// [BookmarkStore] is the sole shared owner of bookmark flags; widgets invoke
/// its typed actions. See `backend/stores.md`.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../mutation/mutation_models.dart';
import '../mutation/optimistic_toggle_store.dart';
import 'bookmark_models.dart';

/// Canonical, account-scoped bookmark mutation store.
///
/// Every operation carries the account/credential/network boundary at which
/// it was created. The shared ledger owns dedupe, cancellation and stale
/// response telemetry; this store owns only confirmed bookmark state and the
/// UI-visible lifecycle.
class BookmarkStore
    extends OptimisticToggleStore<BookmarkKey, BookmarkEntry, BookmarkOp> {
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
  ) => beginOperation(
    key,
    entityType: key.type.name,
    entityId: '${key.type.name}:${key.id}',
    operation: 'bookmark.${kind.name}',
    ownerId: 'bookmark:${key.type.name}:${key.id}',
    createOp: (envelope) => BookmarkOp(
      key: key,
      envelope: envelope,
      kind: kind,
      restrict: restrict,
      tags: tags,
    ),
  );

  @override
  BookmarkEntry buildPendingEntry(
    BookmarkEntry? previous,
    BookmarkOp operation,
  ) => BookmarkEntry(
    bookmarked: previous?.bookmarked ?? false,
    restrict: previous?.restrict,
    tags: previous?.tags ?? const [],
    pending: operation,
    wish: operation.targetValue,
    confirmedRevision: previous?.confirmedRevision,
    status: MutationStatus.pending,
  );

  @override
  BookmarkEntry withWish(
    BookmarkEntry entry,
    bool wish, {
    required bool clearWish,
  }) => entry.copyWith(wish: wish, clearWish: clearWish);

  @override
  BookmarkEntry withStatus(BookmarkEntry entry, MutationStatus status) =>
      entry.copyWith(status: status);

  @override
  BookmarkEntry buildCommittedEntry(
    BookmarkOp operation, {
    required bool? wish,
  }) {
    final added = operation.targetValue;
    return BookmarkEntry(
      bookmarked: added,
      restrict: added ? operation.restrict : null,
      tags: added ? operation.tags : const [],
      wish: wish,
      confirmedRevision: operation.revision,
      status: MutationStatus.confirmed,
    );
  }

  @override
  BookmarkEntry buildRolledBackEntry(
    BookmarkEntry previous, {
    required MutationStatus status,
    Object? error,
  }) => BookmarkEntry(
    bookmarked: previous.bookmarked,
    restrict: previous.restrict,
    tags: previous.tags,
    error: error,
    confirmedRevision: previous.confirmedRevision,
    status: status,
  );

  /// Settles an offline-replayed intent. When the pending operation that
  /// produced the queued action is still owned, it commits through the
  /// normal ledger path; otherwise the confirmed value merges like a remote
  /// snapshot (process restarted, or a newer pending op owns the key).
  void settleQueued(
    BookmarkKey key, {
    required bool bookmarked,
    BookmarkRestrict? restrict,
    List<String> tags = const [],
  }) => settleQueuedValue(
    key,
    bookmarked,
    () => observeRemote(key, bookmarked: bookmarked, restrict: restrict),
  );

  /// Rolls back a queued offline intent whose background replay failed
  /// permanently so the entry leaves `MutationStatus.queued` and accepts
  /// subsequent taps and remote snapshots.
  void failQueued(
    BookmarkKey key, {
    required bool bookmarked,
    required Object error,
  }) => failQueuedValue(key, bookmarked, error);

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

  /// [observeRemote] for a whole payload under one state write. Snapshots that
  /// change nothing skip the write altogether.
  void observeRemoteAll(
    Iterable<BookmarkSnapshot> snapshots, {
    int? snapshotRevision,
  }) => applyRemoteBatch(
    snapshots,
    snapshotRevision: snapshotRevision,
    keyOf: (snapshot) => snapshot.key,
    merge: _mergeRemote,
  );

  BookmarkEntry? _mergeRemote(
    BookmarkEntry? entry,
    BookmarkSnapshot snapshot,
    int? snapshotRevision,
  ) {
    final (key: _, :bookmarked, :restrict) = snapshot;
    if (bookmarked == null && restrict == null) return null;
    if (!canAcceptRemoteSnapshot(entry, snapshotRevision)) return null;
    final nextBookmarked = bookmarked ?? entry?.bookmarked ?? false;
    final nextRestrict = restrict ?? entry?.restrict;
    if (entry == null && !nextBookmarked && nextRestrict == null) return null;
    if (entry != null &&
        entry.isSettledClean &&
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
}

final bookmarkStoreProvider =
    NotifierProvider<BookmarkStore, Map<BookmarkKey, BookmarkEntry>>(
      BookmarkStore.new,
    );
