/// Canonical comment entities, root/reply indexes, and comment mutations.
/// [CommentStore] owns the thread state while repositories own API parsing.
/// See `backend/stores.md`.
library;

import 'dart:collection';

import 'package:meta/meta.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../entity/comment_entity.dart';
import '../mutation/account_scoped_mutation_store.dart';
import '../mutation/mutation_models.dart';
import '../network/api_error.dart';
import 'comment_models.dart';

/// Canonical comment state. Feeds contain only IDs; the entity payload and
/// thread indexes live here so root/reply pages observe one copy of a
/// comment.
@immutable
class _CommentStoreState {
  const _CommentStoreState({
    this.entities = const {},
    this.rootIdsByWork = const {},
    this.replyIdsByRoot = const {},
    this.mutations = const {},
  });

  final Map<int, CommentEntity> entities;
  final Map<String, List<int>> rootIdsByWork;
  final Map<int, List<int>> replyIdsByRoot;
  final Map<String, CommentMutation> mutations;

  CommentEntity? get(int commentId) => entities[commentId];

  List<int> idsFor(CommentFeedQuery query) => query.isReplies
      ? replyIdsByRoot[query.rootCommentId] ?? const []
      : rootIdsByWork[query.workKey] ?? const [];

  _CommentStoreState copyWith({
    Map<int, CommentEntity>? entities,
    Map<String, List<int>>? rootIdsByWork,
    Map<int, List<int>>? replyIdsByRoot,
    Map<String, CommentMutation>? mutations,
  }) => _CommentStoreState(
    entities: entities ?? this.entities,
    rootIdsByWork: rootIdsByWork ?? this.rootIdsByWork,
    replyIdsByRoot: replyIdsByRoot ?? this.replyIdsByRoot,
    mutations: mutations ?? this.mutations,
  );
}

/// Account-scoped canonical store for comment entities, thread indexes and
/// mutation ownership.
class _CommentStore extends Notifier<_CommentStoreState>
    with AccountScopedMutationStore<_CommentStoreState> {
  @override
  _CommentStoreState build() {
    initAccountBoundary();
    return _CommentStoreState();
  }

  CommentEntity? get(int commentId) => state.get(commentId);

  List<int> idsFor(CommentFeedQuery query) => state.idsFor(query);

  CommentMutation? mutationFor(String key) => state.mutations[key];

  /// Merges a remote page into the selected root/reply index. Duplicate IDs
  /// are ignored in the ordered index while payloads are merged canonically.
  void mergePage(CommentFeedQuery query, Iterable<CommentEntity> comments) {
    final currentIds = state.idsFor(query);
    Map<int, CommentEntity>? nextEntities;
    List<int>? nextIds;
    for (final incoming in comments) {
      if (!_belongsToQuery(query, incoming)) continue;
      final existing = (nextEntities ?? state.entities)[incoming.id];
      final merged = existing == null ? incoming : existing.merge(incoming);
      if (!identical(existing, merged)) {
        (nextEntities ??= Map.of(state.entities))[incoming.id] = merged;
      }
      if (!(nextIds ?? currentIds).contains(incoming.id)) {
        (nextIds ??= List.of(currentIds)).add(incoming.id);
      }
    }
    if (nextEntities == null && nextIds == null) return;
    final entities = nextEntities == null
        ? state.entities
        : UnmodifiableMapView<int, CommentEntity>(nextEntities);
    state = nextIds == null
        ? state.copyWith(entities: entities)
        : _withThread(entities, query, nextIds);
  }

  /// Inserts a confirmed comment at the front of its correct thread.
  void prepend(CommentFeedQuery query, CommentEntity comment) {
    if (!_belongsToQuery(query, comment)) return;
    final existing = state.entities[comment.id];
    final merged = existing == null ? comment : existing.merge(comment);
    final entities = identical(existing, merged)
        ? state.entities
        : UnmodifiableMapView<int, CommentEntity>({
            ...state.entities,
            comment.id: merged,
          });
    final ids = List.of(state.idsFor(query))
      ..remove(comment.id)
      ..insert(0, comment.id);
    state = _withThread(entities, query, ids);
  }

  /// Starts a send operation. One pending send is allowed per exact parent
  /// key, so a repeated tap cannot create duplicate server requests.
  CommentSendOperation? beginSend({
    required int workId,
    CommentWorkKind kind = CommentWorkKind.illust,
    int? parentCommentId,
    int? rootCommentId,
  }) {
    _requirePositive(workId, 'workId');
    _optionalPositive(parentCommentId, 'parentCommentId');
    _optionalPositive(rootCommentId, 'rootCommentId');
    if (rootCommentId == null && parentCommentId != null) {
      throw const FormatException('root send cannot have a parent id');
    }
    final boundary = requireBoundary();
    final envelope = ledger.begin(
      boundary: boundary,
      entityType: 'comment',
      entityId: '${kind.name}:$workId:${parentCommentId ?? 'root'}',
      operation: 'comment.send',
      ownerId: 'comment-send:${kind.name}:$workId:${parentCommentId ?? 'root'}',
    );
    if (envelope == null) return null;
    final operation = CommentSendOperation(
      workId: workId,
      kind: kind,
      parentCommentId: parentCommentId,
      rootCommentId: rootCommentId,
      envelope: envelope,
    );
    _setMutation(
      operation.key,
      CommentMutation(kind: CommentMutationKind.send, envelope: envelope),
    );
    return operation;
  }

  void commitSend(CommentSendOperation operation, CommentEntity comment) {
    if (!_owns(
      operation.envelope,
      key: operation.key,
      kind: CommentMutationKind.send,
    )) {
      return;
    }
    final normalized = comment.copyWith(
      workId: operation.workId,
      kind: operation.kind,
      parentCommentId: operation.parentCommentId,
      rootCommentId: operation.rootCommentId ?? comment.id,
    );
    ledger.finish(operation.envelope);
    _setMutation(
      operation.key,
      CommentMutation(
        kind: CommentMutationKind.send,
        envelope: operation.envelope,
        status: MutationStatus.confirmed,
      ),
    );
    final query = operation.rootCommentId == null
        ? CommentFeedQuery.root(workId: operation.workId, kind: operation.kind)
        : CommentFeedQuery.replies(
            workId: operation.workId,
            kind: operation.kind,
            rootCommentId: operation.rootCommentId!,
          );
    prepend(query, normalized);
    if (operation.rootCommentId != null) {
      updateReplyCount(operation.rootCommentId!, delta: 1);
    }
  }

  void failSend(CommentSendOperation operation, Object error) => _failMutation(
    key: operation.key,
    envelope: operation.envelope,
    kind: CommentMutationKind.send,
    error: error,
  );

  bool cancelSend(CommentSendOperation operation) {
    if (!_owns(
      operation.envelope,
      key: operation.key,
      kind: CommentMutationKind.send,
    )) {
      return false;
    }
    ledger.discard(operation.envelope, MutationDiscardReason.cancelled);
    _setMutation(
      operation.key,
      CommentMutation(
        kind: CommentMutationKind.send,
        envelope: operation.envelope,
        status: MutationStatus.cancelled,
      ),
    );
    return true;
  }

  /// Starts a delete operation keyed by the server comment ID.
  CommentDeleteOperation? beginDelete(int commentId) {
    _requirePositive(commentId, 'commentId');
    final boundary = requireBoundary();
    final envelope = ledger.begin(
      boundary: boundary,
      entityType: 'comment',
      entityId: '$commentId',
      operation: 'comment.delete',
      ownerId: 'comment-delete:$commentId',
    );
    if (envelope == null) return null;
    final operation = CommentDeleteOperation(
      commentId: commentId,
      envelope: envelope,
    );
    _setMutation(
      operation.key,
      CommentMutation(kind: CommentMutationKind.delete, envelope: envelope),
    );
    return operation;
  }

  void commitDelete(CommentDeleteOperation operation) {
    if (!_owns(
      operation.envelope,
      key: operation.key,
      kind: CommentMutationKind.delete,
    )) {
      return;
    }
    final target = state.entities[operation.commentId];
    ledger.finish(operation.envelope);
    _setMutation(
      operation.key,
      CommentMutation(
        kind: CommentMutationKind.delete,
        envelope: operation.envelope,
        status: MutationStatus.confirmed,
      ),
    );
    if (target == null) return;
    _removeEntity(target);
  }

  void failDelete(CommentDeleteOperation operation, Object error) =>
      _failMutation(
        key: operation.key,
        envelope: operation.envelope,
        kind: CommentMutationKind.delete,
        error: error,
      );

  void _failMutation({
    required String key,
    required MutationEnvelope envelope,
    required CommentMutationKind kind,
    required Object error,
  }) {
    if (!_owns(envelope, key: key, kind: kind)) return;
    final cancelled = error is ApiCancelled || envelope.cancelToken.isCancelled;
    if (cancelled) {
      ledger.discard(envelope, MutationDiscardReason.cancelled);
    } else {
      ledger.finish(envelope);
    }
    _setMutation(
      key,
      CommentMutation(
        kind: kind,
        envelope: envelope,
        status: cancelled ? MutationStatus.cancelled : MutationStatus.failed,
        error: cancelled ? null : error,
      ),
    );
  }

  /// Removes a confirmed entity and, for a root, every reply in the same
  /// thread. The reply count is changed only for a reply deletion.
  void remove(CommentEntity comment) => _removeEntity(comment);

  void updateReplyCount(int rootCommentId, {required int delta}) {
    _requirePositive(rootCommentId, 'rootCommentId');
    final root = state.entities[rootCommentId];
    if (root == null || !root.isRoot) return;
    final nextCount = (root.replyCount + delta).clamp(0, 1 << 30);
    final entities = UnmodifiableMapView<int, CommentEntity>({
      ...state.entities,
      rootCommentId: root.copyWith(
        replyCount: nextCount,
        hasReplies: nextCount > 0,
      ),
    });
    state = state.copyWith(entities: entities);
  }

  bool _owns(
    MutationEnvelope envelope, {
    required String key,
    required CommentMutationKind kind,
  }) => ownsMutation(
    envelope,
    isPendingOwner: () {
      final mutation = state.mutations[key];
      return mutation != null &&
          mutation.envelope == envelope &&
          mutation.kind == kind &&
          mutation.pending;
    },
    onBoundaryCancelled: () {
      if (state.mutations[key]?.envelope != envelope) return;
      _setMutation(
        key,
        CommentMutation(
          kind: kind,
          envelope: envelope,
          status: MutationStatus.cancelled,
        ),
      );
    },
  );

  @override
  void settlePendingOnBoundaryInvalidated() {
    Map<String, CommentMutation>? next;
    for (final entry in state.mutations.entries) {
      final mutation = entry.value;
      if (!mutation.pending) continue;
      (next ??= Map<String, CommentMutation>.of(
        state.mutations,
      ))[entry.key] = CommentMutation(
        kind: mutation.kind,
        envelope: mutation.envelope,
        status: MutationStatus.cancelled,
      );
    }
    if (next == null) return;
    state = state.copyWith(mutations: UnmodifiableMapView(next));
  }

  static const int _maxSettledMutations = 64;

  void _setMutation(String key, CommentMutation mutation) {
    final next = Map<String, CommentMutation>.of(state.mutations)
      ..remove(key)
      ..[key] = mutation;
    var settled = 0;
    for (final entry in next.values) {
      if (!entry.pending) settled++;
    }
    if (settled > _maxSettledMutations) {
      var excess = settled - _maxSettledMutations;
      next.removeWhere((_, entry) {
        if (excess <= 0 || entry.pending) return false;
        excess--;
        return true;
      });
    }
    state = state.copyWith(mutations: UnmodifiableMapView(next));
  }

  void _removeEntity(CommentEntity target) {
    final removeIds = <int>{target.id};
    if (target.isRoot) {
      for (final item in state.entities.values) {
        if (item.rootCommentId == target.id) removeIds.add(item.id);
      }
    }
    final entities = Map<int, CommentEntity>.of(state.entities)
      ..removeWhere((id, _) => removeIds.contains(id));
    if (!target.isRoot) {
      final root = state.entities[target.rootCommentId];
      if (root != null && root.replyCount > 0) {
        entities[root.id] = root.copyWith(
          replyCount: root.replyCount - 1,
          hasReplies: root.replyCount > 1,
        );
      }
    }
    state = state.copyWith(
      entities: UnmodifiableMapView(entities),
      rootIdsByWork: _stripIndex(state.rootIdsByWork, removeIds),
      replyIdsByRoot: _stripIndex(
        state.replyIdsByRoot,
        removeIds,
        dropEmpty: true,
      ),
    );
  }

  _CommentStoreState _withThread(
    Map<int, CommentEntity> entities,
    CommentFeedQuery query,
    List<int> ids,
  ) {
    final frozen = List<int>.unmodifiable(ids);
    return state.copyWith(
      entities: entities,
      rootIdsByWork: query.isReplies
          ? null
          : UnmodifiableMapView({
              ...state.rootIdsByWork,
              query.workKey: frozen,
            }),
      replyIdsByRoot: query.isReplies
          ? UnmodifiableMapView({
              ...state.replyIdsByRoot,
              query.rootCommentId!: frozen,
            })
          : null,
    );
  }

  static Map<K, List<int>> _stripIndex<K>(
    Map<K, List<int>> source,
    Set<int> removeIds, {
    bool dropEmpty = false,
  }) {
    Map<K, List<int>>? next;
    for (final e in source.entries) {
      final drop = dropEmpty && removeIds.contains(e.key);
      if (!drop && !e.value.any(removeIds.contains)) continue;
      next ??= Map.of(source);
      final kept = drop
          ? const <int>[]
          : [
              for (final id in e.value)
                if (!removeIds.contains(id)) id,
            ];
      if (drop || (dropEmpty && kept.isEmpty)) {
        next.remove(e.key);
      } else {
        next[e.key] = List.unmodifiable(kept);
      }
    }
    return next == null ? source : UnmodifiableMapView(next);
  }

  bool _belongsToQuery(CommentFeedQuery query, CommentEntity comment) {
    if (comment.workId != query.workId || comment.kind != query.kind) {
      return false;
    }
    if (query.isReplies) {
      return !comment.isRoot && comment.rootCommentId == query.rootCommentId;
    }
    return comment.isRoot;
  }

  static void _requirePositive(int value, String field) {
    if (value <= 0) throw FormatException('$field must be positive');
  }

  static void _optionalPositive(int? value, String field) {
    if (value != null && value <= 0) {
      throw FormatException('$field must be positive');
    }
  }
}

final commentStoreProvider =
    NotifierProvider<_CommentStore, _CommentStoreState>(_CommentStore.new);
