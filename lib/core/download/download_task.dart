import 'package:meta/meta.dart';

import 'download_recovery.dart';
import 'resume_anchor.dart';

export 'download_recovery.dart'
    show
        DownloadFailureKind,
        DownloadOutputOwner,
        DownloadPersistenceCoalescer,
        DownloadRecoveryDataException,
        DownloadRecoveryRecord,
        DownloadRecoveryReport,
        DownloadRecoveryStore,
        DownloadStatus,
        DownloadSubmissionContext,
        DownloadSubmissionSnapshot,
        MemoryDownloadRecoveryStore,
        PreferencesDownloadRecoveryStore;

export 'resume_anchor.dart' show ResumeAnchor, ResumeAnchorKind;

/// Terminal-state helper for the download lifecycle. `canceling` remains
/// observable while a running task unwinds; `retryable` waits for user action
/// and `orphaned` is terminal when ownership cannot be proven.
bool isTerminal(DownloadStatus status) => switch (status) {
  DownloadStatus.succeeded ||
  DownloadStatus.failed ||
  DownloadStatus.canceled ||
  DownloadStatus.orphaned => true,
  DownloadStatus.queued ||
  DownloadStatus.running ||
  DownloadStatus.finalizing ||
  DownloadStatus.canceling ||
  DownloadStatus.retryable => false,
};

/// Immutable snapshot handed to the UI (read-only view of one task).
@immutable
class DownloadTaskSnapshot {
  const DownloadTaskSnapshot({
    required this.id,
    required this.illustId,
    required this.pageIndex,
    required this.url,
    required this.target,
    required this.displayName,
    required this.status,
    this.receivedBytes = 0,
    this.totalBytes,
    this.error,
    this.failureKind,
    this.retryAfter,
    this.finalUri,
    this.submission,
    this.outputOwner,
    this.resumeAnchor,
  });

  final String id;
  final int illustId;
  final int pageIndex;
  final Uri url;
  final String target;
  final String displayName;
  final DownloadStatus status;
  final int receivedBytes;

  /// Null when the server sent no content-length (R5 未知长度).
  final int? totalBytes;
  final String? error;
  final DownloadFailureKind? failureKind;
  final Duration? retryAfter;
  final Uri? finalUri;

  /// Immutable account/target/destination/policy boundary captured at submit.
  final DownloadSubmissionSnapshot? submission;

  /// Opaque owner for temporary output and pending MediaStore state.
  final DownloadOutputOwner? outputOwner;

  /// Durable token for preserved partial output (D8). Non-null on a
  /// retryable/failed task whose bytes survived a pause or network failure;
  /// the next attempt may append via `Range` instead of restarting.
  final ResumeAnchor? resumeAnchor;

  String? get groupId => submission?.groupId;

  /// 0..1 when the total length is known, otherwise null.
  double? get progress {
    final total = totalBytes;
    if (total == null || total == 0) return null;
    if (receivedBytes >= total) return 1.0;
    return receivedBytes / total;
  }

  DownloadTaskSnapshot copyWith({
    DownloadStatus? status,
    int? receivedBytes,
    Object? totalBytes = _sentinel,
    Object? error = _sentinel,
    Object? failureKind = _sentinel,
    Object? retryAfter = _sentinel,
    Object? finalUri = _sentinel,
    Object? submission = _sentinel,
    Object? outputOwner = _sentinel,
    Object? resumeAnchor = _sentinel,
  }) {
    return DownloadTaskSnapshot(
      id: id,
      illustId: illustId,
      pageIndex: pageIndex,
      url: url,
      target: target,
      displayName: displayName,
      status: status ?? this.status,
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: identical(totalBytes, _sentinel)
          ? this.totalBytes
          : totalBytes as int?,
      error: identical(error, _sentinel) ? this.error : error as String?,
      failureKind: identical(failureKind, _sentinel)
          ? this.failureKind
          : failureKind as DownloadFailureKind?,
      retryAfter: identical(retryAfter, _sentinel)
          ? this.retryAfter
          : retryAfter as Duration?,
      finalUri: identical(finalUri, _sentinel)
          ? this.finalUri
          : finalUri as Uri?,
      submission: identical(submission, _sentinel)
          ? this.submission
          : submission as DownloadSubmissionSnapshot?,
      outputOwner: identical(outputOwner, _sentinel)
          ? this.outputOwner
          : outputOwner as DownloadOutputOwner?,
      resumeAnchor: identical(resumeAnchor, _sentinel)
          ? this.resumeAnchor
          : resumeAnchor as ResumeAnchor?,
    );
  }

  static const _sentinel = Object();
}

/// Single terminal event per task (R3). Emitted exactly once when a task
/// reaches `succeeded`, `failed` or `canceled`.
@immutable
class DownloadEvent {
  const DownloadEvent.succeeded(this.snapshot)
    : kind = DownloadEventKind.succeeded,
      error = null;

  const DownloadEvent.failed(this.snapshot, this.error)
    : kind = DownloadEventKind.failed;

  const DownloadEvent.canceled(this.snapshot)
    : kind = DownloadEventKind.canceled,
      error = null;

  const DownloadEvent.orphaned(this.snapshot, this.error)
    : kind = DownloadEventKind.orphaned;

  final DownloadEventKind kind;
  final DownloadTaskSnapshot snapshot;
  final String? error;
}

enum DownloadEventKind { succeeded, failed, canceled, orphaned }

enum DownloadGroupStatus {
  queued,
  running,
  finalizing,
  succeeded,
  failed,
  canceled,
  retryable,
  orphaned,
}

DownloadGroupStatus aggregateDownloadGroupStatus(
  List<DownloadStatus> statuses,
) {
  if (statuses.isEmpty ||
      statuses.any((value) => value == DownloadStatus.queued)) {
    return DownloadGroupStatus.queued;
  }
  if (statuses.any((value) => value == DownloadStatus.orphaned)) {
    return DownloadGroupStatus.orphaned;
  }
  if (statuses.any((value) => value == DownloadStatus.failed)) {
    return DownloadGroupStatus.failed;
  }
  if (statuses.any((value) => value == DownloadStatus.finalizing)) {
    return DownloadGroupStatus.finalizing;
  }
  if (statuses.any(
    (value) =>
        value == DownloadStatus.running || value == DownloadStatus.canceling,
  )) {
    return DownloadGroupStatus.running;
  }
  if (statuses.any((value) => value == DownloadStatus.retryable)) {
    return DownloadGroupStatus.retryable;
  }
  if (statuses.every((value) => value == DownloadStatus.succeeded)) {
    return DownloadGroupStatus.succeeded;
  }
  return DownloadGroupStatus.canceled;
}

/// Result of one group submission. A null [group] means every request was
/// deduplicated onto a live task from an earlier submission, so no new group
/// was created. [tasks] always stays aligned with the request order.
@immutable
class DownloadGroupSubmission {
  const DownloadGroupSubmission({required this.group, required this.tasks});

  final DownloadGroupSnapshot? group;
  final List<DownloadTaskSnapshot> tasks;

  // Compatibility accessors keep existing task-list consumers source-stable
  // while they migrate to the explicit nullable [group] field.
  int get length => tasks.length;
  DownloadTaskSnapshot operator [](int index) => tasks[index];
  String get id => group?.id ?? '';
  List<String> get jobIds => group?.jobIds ?? const [];
  DownloadSubmissionSnapshot get submission =>
      group?.submission ?? tasks.first.submission!;
  DownloadGroupStatus get status => group?.status ?? DownloadGroupStatus.queued;
  int get childCount => group?.childCount ?? 0;
}

/// Read-only aggregate view for Download All/Ugoira-style submissions.
@immutable
class DownloadGroupSnapshot {
  const DownloadGroupSnapshot({
    required this.id,
    required this.jobIds,
    required this.submission,
    required this.status,
    required this.childCount,
    required this.succeededCount,
    required this.receivedBytes,
    this.totalBytes,
  });

  final String id;
  final List<String> jobIds;
  final DownloadSubmissionSnapshot submission;
  final DownloadGroupStatus status;

  /// Live children contributing to this aggregate (children whose job was
  /// already replaced by a retry still count — the group tracks the new
  /// attempt's id).
  final int childCount;
  final int succeededCount;
  final int receivedBytes;

  /// Summed child totals; null while any child's total is still unknown,
  /// which renders as an indeterminate bar.
  final int? totalBytes;

  double? get progress => totalBytes == null || totalBytes == 0
      ? null
      : receivedBytes / totalBytes!;
}
