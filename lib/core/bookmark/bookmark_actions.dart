import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../actionqueue/action_bootstrap.dart';
import '../actionqueue/action_models.dart';
import '../entity/illust_store.dart';
import '../mutation/mutation_boundary.dart';
import '../mutation/mutation_models.dart';
import '../mutation/toggle_mutation_actions.dart';
import '../novel/novel_store.dart';
import '../recommendation/recommendation_providers.dart';
import '../settings/settings_controller.dart';
import 'bookmark_models.dart';
import 'bookmark_repository.dart';
import 'bookmark_store.dart';

/// What an unbookmark removed — enough to put it back exactly, visibility
/// and tags included.
@immutable
class RemovedBookmark {
  const RemovedBookmark({
    required this.key,
    required this.restrict,
    this.tags = const [],
  });

  final BookmarkKey key;
  final BookmarkRestrict restrict;
  final List<String> tags;
}

/// The offline queue's coalescing key for [key]: a queued add and a later
/// delete replace each other.
String _dedupeKey(BookmarkKey key) => 'bookmark:${key.type.name}:${key.id}';

/// UI-facing bookmark actions: store begin → repository call → commit/fail.
///
/// Widgets never call the repository or mutate the store directly (design
/// §Architecture); suppressions surface as a null op and simply do nothing.
class _BookmarkActions {
  _BookmarkActions(this._ref);

  final Ref _ref;

  /// What the last unbookmark of each work removed, and on which account.
  /// Tapping the heart again puts the bookmark back as it was — a private
  /// one stays private and its tags return — so a removal needs no Undo
  /// prompt. Session memory; the oldest entry goes past [_maxRemembered].
  final _removed = <BookmarkKey, (String account, RemovedBookmark removed)>{};
  static const _maxRemembered = 100;

  /// Short-press behaviour (beta56 changeBookmarkState): flips the shown
  /// value at once — bookmarked → delete, not bookmarked → add — and
  /// settles on the server one request at a time ([settleToggle]). An add
  /// restores what this account's last delete of the work removed, and is
  /// public otherwise — including after a delete whose removed state could
  /// not be read.
  Future<void> toggle(BookmarkKey key) async {
    final store = _ref.read(bookmarkStoreProvider.notifier);
    final entry = store.entryOf(key);
    final wish = !(entry?.shown ?? false);
    if (entry != null && entry.isUnsettled) {
      await redirectToggleTap(
        _ref,
        store,
        entry,
        key,
        wish,
        dedupeKey: _dedupeKey(key),
      );
      return;
    }
    final account = readMutationBoundary(_ref)?.accountId;
    final remembered = _removed.remove(key);
    final removed = await _settle(
      store,
      key,
      wish: wish,
      restore: wish && remembered != null && remembered.$1 == account
          ? remembered.$2
          : null,
    );
    if (removed == null || account == null) return;
    _removed[key] = (account, removed);
    if (_removed.length > _maxRemembered) _removed.remove(_removed.keys.first);
  }

  List<String> _defaultWorkTags(BookmarkKey key) {
    final Iterable<String> raw = switch (key.type) {
      BookmarkEntityType.illust =>
        _ref.read(illustStoreProvider).get(key.id)?.tags.map((t) => t.name) ??
            const [],
      BookmarkEntityType.novel =>
        _ref.read(novelStoreProvider)[key.id]?.tags.map((t) => t.name) ??
            const [],
    };
    final tags = <String>[];
    final seen = <String>{};
    for (final item in raw) {
      final name = item.trim();
      if (name.isEmpty || !seen.add(name)) continue;
      tags.add(name);
      if (tags.length >= kMaxBookmarkTags) break;
    }
    return tags;
  }

  /// Requests [wish], then follows the user's later taps ([settleToggle]).
  /// An add puts back [restore] — or what the delete before it removed, so
  /// tapping back mid-delete keeps a private bookmark private — and uses the
  /// configured bookmark defaults otherwise. Returns what the last request
  /// removed when it was a confirmed delete.
  Future<RemovedBookmark?> _settle(
    BookmarkStore store,
    BookmarkKey key, {
    required bool wish,
    RemovedBookmark? restore,
  }) async {
    var removed = restore;
    Future<bool> request(bool target) async {
      if (!target) return _delete(store, key, (value) => removed = value);
      final restored = removed;
      removed = null;
      final BookmarkRestrict restrict =
          restored?.restrict ?? _ref.read(defaultBookmarkRestrictProvider);
      final tags =
          restored?.tags ??
          (_ref.read(bookmarkAttachWorkTagsProvider)
              ? _defaultWorkTags(key)
              : const <String>[]);
      final op = store.beginAdd(key, restrict, tags: tags);
      return op != null && await _run(store, op);
    }

    final settled = await settleToggle(
      first: () => request(wish),
      request: request,
      nextWish: () => store.entryOf(key)?.wish,
    );
    return settled ? removed : null;
  }

  /// Deletes [key], reporting what it removes to [onRemoved] before the
  /// request so a later tap can restore it.
  Future<bool> _delete(
    BookmarkStore store,
    BookmarkKey key,
    void Function(RemovedBookmark? removed) onRemoved,
  ) async {
    final entry = store.entryOf(key);
    final op = store.beginDelete(key);
    if (op == null) return false;
    final local = entry == null ? null : _confirmedLocally(key, entry);
    onRemoved(local ?? await _fetchRemoved(key, op));
    return _run(store, op);
  }

  /// The local entry is exact only right after an add confirmed in this
  /// session: remote observations carry the visibility but never the tags.
  static RemovedBookmark? _confirmedLocally(
    BookmarkKey key,
    BookmarkEntry entry,
  ) {
    final restrict = entry.restrict;
    if (restrict == null ||
        entry.status != MutationStatus.confirmed ||
        entry.confirmedRevision == null) {
      return null;
    }
    return RemovedBookmark(key: key, restrict: restrict, tags: entry.tags);
  }

  /// Reads visibility and tags from the server before the delete; null
  /// when that fails — the delete still goes ahead, with nothing to restore.
  Future<RemovedBookmark?> _fetchRemoved(BookmarkKey key, BookmarkOp op) async {
    try {
      final detail = await _ref
          .read(bookmarkRepositoryProvider)
          .fetchDetail(key, cancelToken: op.cancelToken);
      final restrict = detail.restrict;
      if (!detail.isBookmarked || restrict == null) return null;
      return RemovedBookmark(
        key: key,
        restrict: restrict,
        tags: [
          for (final tag in detail.tags)
            if (tag.isRegistered) tag.name,
        ],
      );
    } on Object {
      return null;
    }
  }

  /// Sheet confirm: add (or overwrite an existing bookmark — the
  /// server treats add as replace) with the chosen restrict and full tag
  /// set. Taps on the heart meanwhile are followed up like [toggle]'s. An
  /// unsettled entry suppresses the request.
  Future<void> addWithRestrict(
    BookmarkKey key,
    BookmarkRestrict restrict, {
    List<String> tags = const [],
  }) async {
    final store = _ref.read(bookmarkStoreProvider.notifier);
    if (store.entryOf(key)?.isUnsettled ?? false) return;
    // The sheet's choice replaces whatever a delete left to restore.
    _removed.remove(key);
    await _settle(
      store,
      key,
      wish: true,
      restore: RemovedBookmark(key: key, restrict: restrict, tags: tags),
    );
  }

  /// True when the server confirmed [op].
  Future<bool> _run(BookmarkStore store, BookmarkOp op) {
    final repository = _ref.read(bookmarkRepositoryProvider);
    return runToggleOperation(
      _ref,
      store,
      op,
      execute: () => switch ((op.key.type, op.kind)) {
        (BookmarkEntityType.illust, BookmarkOpKind.add) => repository.addIllust(
          op.key.id,
          op.restrict,
          tags: op.tags,
          cancelToken: op.cancelToken,
        ),
        (BookmarkEntityType.illust, BookmarkOpKind.delete) =>
          repository.deleteIllust(op.key.id, cancelToken: op.cancelToken),
        (BookmarkEntityType.novel, BookmarkOpKind.add) => repository.addNovel(
          op.key.id,
          op.restrict,
          tags: op.tags,
          cancelToken: op.cancelToken,
        ),
        (BookmarkEntityType.novel, BookmarkOpKind.delete) =>
          repository.deleteNovel(op.key.id, cancelToken: op.cancelToken),
      },
      onCommitted: op.key.type == BookmarkEntityType.illust
          ? () {
              final bridge = _ref.read(recommendationSignalBridgeProvider);
              if (op.kind == BookmarkOpKind.add) {
                bridge.recordBookmarkAdded(
                  accountId: op.accountId,
                  illustId: op.key.id,
                );
              } else {
                bridge.recordBookmarkRemoved(
                  accountId: op.accountId,
                  illustId: op.key.id,
                );
              }
            }
          : null,
      offlineAction: (
        type: op.kind == BookmarkOpKind.add
            ? ActionTypes.bookmarkAdd
            : ActionTypes.bookmarkDelete,
        dedupeKey: _dedupeKey(op.key),
        payload: {
          'entity': op.key.type.name,
          'id': op.key.id,
          if (op.kind == BookmarkOpKind.add) ...{
            'restrict': op.restrict.name,
            'tags': op.tags,
          },
        },
      ),
    );
  }

  /// Enqueues offline-durable add-bookmark actions for every unique [key] in
  /// [keys] into `ActionQueue`, skipping entries that have an active pending
  /// operation in `BookmarkStore`, and triggers an immediate queue pump.
  Future<int> enqueueBatchAdd(
    Iterable<BookmarkKey> keys,
    BookmarkRestrict restrict, {
    List<String> tags = const [],
  }) async {
    final store = _ref.read(bookmarkStoreProvider.notifier);
    final queue = _ref.read(actionQueueProvider);
    final seen = <BookmarkKey>{};
    var queued = 0;
    for (final key in keys) {
      if (!seen.add(key)) continue;
      final op = store.beginAdd(key, restrict, tags: tags);
      if (op == null) continue;
      try {
        await queue.enqueue(
          owner: op.accountId,
          type: ActionTypes.bookmarkAdd,
          dedupeKey: _dedupeKey(key),
          payload: {
            'entity': key.type.name,
            'id': key.id,
            'restrict': restrict.name,
            'tags': tags,
          },
        );
        store.markQueued(op);
        if (key.type == BookmarkEntityType.illust) {
          _ref
              .read(recommendationSignalBridgeProvider)
              .recordBookmarkAdded(accountId: op.accountId, illustId: key.id);
        }
        queued += 1;
      } catch (error) {
        store.fail(op, error);
      }
    }
    if (queued > 0) {
      pumpActionQueue(_ref);
    }
    return queued;
  }
}

final bookmarkActionsProvider = Provider<_BookmarkActions>((ref) {
  return _BookmarkActions(ref);
});
