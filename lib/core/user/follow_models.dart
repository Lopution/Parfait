import 'package:flutter/foundation.dart';

import '../mutation/mutation_models.dart';
import '../mutation/optimistic_toggle_store.dart';

/// Visibility used when adding a Pixiv follow relationship.
enum FollowRestrict { public, private }

String followRestrictWire(FollowRestrict restrict) =>
    restrict == FollowRestrict.private ? 'private' : 'public';

/// One remote follow observation: what a payload claims for [userId].
typedef FollowSnapshot = ({
  int userId,
  bool? followed,
  FollowRestrict? restrict,
});

enum FollowOperationKind { add, delete }

/// A single follow mutation and its revision gate.
@immutable
class FollowOperation extends ToggleMutationOp<int> {
  const FollowOperation({
    required this.userId,
    required super.envelope,
    required this.kind,
    required this.restrict,
  });

  final int userId;
  final FollowOperationKind kind;
  final FollowRestrict restrict;

  @override
  int get toggleKey => userId;

  @override
  bool get targetValue => kind == FollowOperationKind.add;

  @override
  String toString() =>
      'FollowOperation(#$revision ${kind.name} user:$userId ${restrict.name})';
}

/// Confirmed and pending follow state for one user.
@immutable
class FollowEntry extends ToggleMutationEntry<FollowOperation> {
  const FollowEntry({
    required this.followed,
    this.restrict,
    super.pending,
    super.wish,
    super.error,
    super.confirmedRevision,
    super.status,
  });

  /// The last confirmed server value. It does not change while an operation
  /// is in flight; the UI shows [shown] instead.
  final bool followed;
  final FollowRestrict? restrict;

  @override
  bool get confirmedValue => followed;

  FollowEntry copyWith({
    bool? followed,
    FollowRestrict? restrict,
    FollowOperation? pending,
    bool? wish,
    Object? error,
    int? confirmedRevision,
    MutationStatus? status,
    bool clearRestrict = false,
    bool clearPending = false,
    bool clearWish = false,
    bool clearError = false,
  }) {
    return FollowEntry(
      followed: followed ?? this.followed,
      restrict: clearRestrict ? null : (restrict ?? this.restrict),
      pending: clearPending ? null : (pending ?? this.pending),
      wish: clearWish ? null : (wish ?? this.wish),
      error: clearError ? null : (error ?? this.error),
      confirmedRevision: confirmedRevision ?? this.confirmedRevision,
      status: status ?? this.status,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FollowEntry &&
          followed == other.followed &&
          restrict == other.restrict &&
          pending == other.pending &&
          wish == other.wish &&
          error == other.error &&
          confirmedRevision == other.confirmedRevision &&
          status == other.status;

  @override
  int get hashCode => Object.hash(
    followed,
    restrict,
    pending,
    wish,
    error,
    confirmedRevision,
    status,
  );

  @override
  String toString() =>
      'FollowEntry(followed: $followed, wish: $wish, restrict: $restrict, '
      'pending: $pending, status: $status, error: $error, '
      'confirmed: $confirmedRevision)';
}
