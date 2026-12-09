/// Internal runtime state, response adapters, and pure state helpers for
/// `DownloadManager` and its recovery/transfer runners.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';

import '../log.dart';
import '../logging/crash_log.dart';
import '../network/compat/continued_fetch.dart';
import '../network/compat/network_contracts.dart';
import 'download_custom_executor.dart';
import 'download_request.dart';
import 'download_sink.dart';
import 'download_task.dart';
import 'download_transport.dart';
import 'pixiv_download_transport.dart';

typedef DownloadSubmissionContextProvider =
    DownloadSubmissionContext? Function();

typedef DownloadSubmissionContextForTarget =
    DownloadSubmissionContext? Function(DownloadTarget target);

class DownloadOwnershipException implements Exception {
  const DownloadOwnershipException(this.message);

  final String message;

  @override
  String toString() => 'DownloadOwnershipException: $message';
}

/// Mutable package-internal state shared between `DownloadManager`,
/// `DownloadTransferRunner`, and `runDownloadRecovery`.
class DownloadRuntime {
  DownloadRuntime({
    required this.transport,
    required this.sinkFactory,
    required this.recoveryStore,
    required this.progressThrottle,
    required this.now,
    this.cacheLookup,
    this.continueStalls = false,
    this.customExecutor,
    this.submissionContext,
    this.submissionContextForTarget,
  });

  final DownloadTransport transport;
  final DownloadSinkFactory sinkFactory;
  final DownloadRecoveryStore recoveryStore;
  final Duration progressThrottle;
  final DateTime Function() now;
  final Future<File?> Function(Uri url)? cacheLookup;
  final bool continueStalls;
  final DownloadTargetExecutor? customExecutor;
  final DownloadSubmissionContextProvider? submissionContext;
  final DownloadSubmissionContextForTarget? submissionContextForTarget;

  final Map<String, DownloadJob> jobs = {};
  final Map<String, DownloadJob> jobsById = {};
  final Map<String, DownloadGroupRecord> groups = {};
  final Queue<String> queuedIds = Queue<String>();
  var activeCount = 0;
  var disposed = false;

  late final DownloadPersistenceCoalescer persistence =
      DownloadPersistenceCoalescer(
        recoveryStore,
        onError: (error) => log(
          'download recovery persistence failed: ${CrashLog.describe(error)}',
        ),
      );

  final StreamController<DownloadEvent> events =
      StreamController<DownloadEvent>.broadcast();
  final StreamController<void> changes = StreamController<void>.broadcast();

  DownloadSubmissionContext? resolveContext(DownloadTarget target) =>
      submissionContextForTarget?.call(target) ?? submissionContext?.call();

  DownloadJob? findById(String taskId) => jobsById[taskId];

  bool isLive(DownloadRecoveryRecord record) =>
      findById(record.jobId) != null ||
      jobs.containsKey(record.dedupeKey) ||
      ownerLive(record.owner.ownerId);

  bool ownerLive(String? ownerId) =>
      ownerId != null && jobs.values.any((job) => job.owner.ownerId == ownerId);

  void trackJobStatus(String id, DownloadStatus? prev, DownloadStatus? next) {
    final wasActive = prev != null && isActiveDownloadStatus(prev);
    final nowActive = next != null && isActiveDownloadStatus(next);
    if (wasActive != nowActive) activeCount += nowActive ? 1 : -1;
    if (prev != DownloadStatus.queued && next == DownloadStatus.queued) {
      queuedIds.addLast(id);
    }
  }

  void putJob(DownloadJob job) {
    trackJobStatus(job.id, jobs[job.key]?.snapshot.status, job.snapshot.status);
    jobs[job.key] = job;
    jobsById[job.id] = job;
  }

  void checkOwner(DownloadJob job) {
    final snapshot = job.submission;
    if (!snapshot.isOwned ||
        (submissionContext == null && submissionContextForTarget == null)) {
      return;
    }
    final current = resolveContext(snapshot.request.target);
    if (current == null || !sameDownloadContext(snapshot, current)) {
      job.ownerInvalidated = true;
      throw const DownloadOwnershipException(
        'submission owner changed before output write/finalize',
      );
    }
  }

  void transition(
    DownloadJob job,
    DownloadStatus next, [
    DownloadTaskSnapshot? snapshot,
  ]) {
    final current = job.snapshot.status;
    if (current == next) {
      if (snapshot != null) update(job, snapshot.copyWith(status: next));
      return;
    }
    if (!isAllowedDownloadTransition(current, next)) {
      throw StateError(
        'invalid download transition ${current.name} -> ${next.name}',
      );
    }
    update(job, (snapshot ?? job.snapshot).copyWith(status: next));
  }

  /// Updates the in-memory snapshot and notifies listeners without rewriting
  /// the durable recovery store (used for high-frequency streaming progress).
  void notifyProgress(DownloadJob job, DownloadTaskSnapshot snapshot) {
    job.applySnapshot(snapshot.copyWith(resumeAnchor: job.resumeAnchor));
    notifyChange();
  }

  void update(DownloadJob job, DownloadTaskSnapshot snapshot) {
    trackJobStatus(job.id, job.snapshot.status, snapshot.status);
    job.applySnapshot(snapshot.copyWith(resumeAnchor: job.resumeAnchor));
    notifyChange();
    persist(job);
  }

  void notifyChange() {
    if (!changes.isClosed) changes.add(null);
  }

  /// Emits the single terminal event for [job]; guarded so duplicate
  /// callbacks/finalizers can never produce two terminal events.
  void complete(DownloadJob job, DownloadEvent event) {
    if (job.terminalEmitted) return;
    job.terminalEmitted = true;
    persist(job);
    if (!events.isClosed) events.add(event);
  }

  void persist(DownloadJob job) =>
      persistence.upsert(downloadRecoveryRecordOf(job));

  void persistRemove(String jobId) => persistence.remove(jobId);

  Future<void> flushPersistence() => persistence.flush();

  void registerRecoveredGroup(DownloadJob job) {
    final groupId = job.submission.groupId;
    if (groupId == null || groupId.isEmpty) return;
    final group = groups[groupId];
    if (group == null) {
      groups[groupId] = DownloadGroupRecord(
        id: groupId,
        jobIds: [job.id],
        submission: job.submission,
      );
    } else if (!group.jobIds.contains(job.id)) {
      group.jobIds.add(job.id);
    }
  }
}

String safeDownloadError(Object error) {
  if (error is DownloadHttpStatusException) {
    return 'HTTP ${error.statusCode} download failure';
  }
  return CrashLog.describe(error);
}

Duration? retryAfterFromResponse(DownloadResponse response) {
  if (response is! DownloadResponseMetadata) return null;
  return parseRetryAfterHeader((response as DownloadResponseMetadata).headers);
}

Duration? retryAfterFromError(Object error) {
  if (error is DownloadHttpStatusException) return error.retryAfter;
  return null;
}

Duration? parseRetryAfterHeader(Map<String, String> headers) {
  String? value;
  for (final entry in headers.entries) {
    if (entry.key.toLowerCase() == 'retry-after') {
      value = entry.value.trim();
      break;
    }
  }
  if (value == null || value.isEmpty) return null;
  final seconds = int.tryParse(value);
  if (seconds != null && seconds >= 0 && seconds <= 86400) {
    return Duration(seconds: seconds);
  }
  final date = DateTime.tryParse(value);
  if (date == null) return null;
  final delta = date.toUtc().difference(DateTime.now().toUtc());
  return delta.isNegative ? Duration.zero : delta;
}

RangeResponse rangeResponseFromDownload(DownloadResponse response) =>
    RangeResponse(
      statusCode: response.statusCode,
      headers: switch (response) {
        final DownloadResponseMetadata metadata => {
          for (final entry in metadata.headers.entries)
            entry.key.toLowerCase(): entry.value,
        },
        _ => const {},
      },
      body: response.stream,
      close: response.close,
    );

/// A sized 206 continued when it stalls. It reads like one 206 for the rest
/// of the file: [contentLength] counts from the resume offset to the end
/// and [headers] are the first response's.
class ContinuedDownloadResponse
    implements DownloadResponse, DownloadResponseMetadata {
  ContinuedDownloadResponse(
    this._fetch,
    RangeResponse first, {
    required this.contentLength,
    required NetworkCancelSignal cancel,
  }) : headers = first.headers,
       stream = _fetch
           .continueFrom(first, cancel: cancel)
           .handleError(
             (Object _) => throw const DownloadCancelledException(),
             test: (error) => error is ContinuedFetchCancelled,
           );

  final ContinuedFetch _fetch;

  @override
  int get statusCode => 206;

  @override
  final int contentLength;

  @override
  final Map<String, String> headers;

  @override
  final Stream<List<int>> stream;

  @override
  Future<void> close() async => _fetch.close();
}

/// A download response served from a file already in the image disk cache.
/// `offset` mirrors an HTTP Range continuation: the stream yields only the
/// bytes the resumed sink is missing, and [contentLength] reports the tail
/// length so total/received accounting matches the transport path.
class FileDownloadResponse implements DownloadResponse {
  FileDownloadResponse(this._file, this._offset);

  final File _file;
  final int _offset;

  @override
  int get statusCode => 200;

  int? _contentLength;

  @override
  int? get contentLength => _contentLength;

  @override
  Stream<List<int>> get stream => _file.openRead(_offset);

  /// Resolves the tail length lazily is not possible here — the manager
  /// reads [contentLength] before listening, so length is captured eagerly
  /// by [open].
  static Future<FileDownloadResponse> open(File file, int offset) async {
    final length = await file.length();
    final clamped = offset.clamp(0, length);
    return FileDownloadResponse(file, clamped)
      .._contentLength = length - clamped;
  }

  @override
  Future<void> close() async {}
}

class DownloadJob {
  DownloadJob({
    required this.id,
    required this.key,
    required this.request,
    required this.displayName,
    required this.submission,
    required this.owner,
    DownloadTaskSnapshot? snapshot,
  }) : snapshot =
           snapshot ??
           DownloadTaskSnapshot(
             id: id,
             illustId: request.illustId,
             pageIndex: request.pageIndex,
             url: request.url,
             target: request.target.name,
             displayName: displayName,
             status: DownloadStatus.queued,
             submission: submission,
             outputOwner: owner,
           );

  final String id;
  final String key;
  final DownloadRequest request;
  final String displayName;
  final DownloadSubmissionSnapshot submission;
  final DownloadOutputOwner owner;

  DownloadCancelToken cancelToken = DownloadCancelToken();
  DownloadTaskSnapshot snapshot;
  var terminalEmitted = false;
  var cleanupStarted = false;
  int? pendingOutputId;
  var ownerInvalidated = false;

  /// Durable token for preserved partial output (D8); mirrored into every
  /// snapshot when state updates so the UI sees the same value the record has.
  ResumeAnchor? resumeAnchor;

  /// A pause was requested; the next cancellation unwind preserves bytes
  /// and lands in `retryable` instead of `canceled`.
  var pauseRequested = false;

  void applySnapshot(DownloadTaskSnapshot value) {
    snapshot = value;
  }
}

/// What `DownloadManager.dismissAll` removed, kept so
/// `DownloadManager.restore` can put it back. Opaque outside the download
/// package.
final class DownloadRemoval {
  const DownloadRemoval.fromJobs(this.jobs);

  final List<RemovedDownloadJob> jobs;

  /// Ids of the tasks that were removed.
  List<String> get taskIds => [for (final removed in jobs) removed.job.id];

  int get count => jobs.length;
  bool get isEmpty => jobs.isEmpty;
}

/// A removed task and where it sat: its index in the task list and, for a
/// group child, its group (enough to bring the group back), the group's
/// index among groups and the task's position in it.
final class RemovedDownloadJob {
  const RemovedDownloadJob({
    required this.job,
    required this.index,
    required this.group,
  });

  final DownloadJob job;
  final int index;
  final ({
    String id,
    DownloadSubmissionSnapshot submission,
    int index,
    int position,
  })?
  group;
}

class DownloadGroupRecord {
  DownloadGroupRecord({
    required this.id,
    required this.jobIds,
    required this.submission,
  });

  final String id;
  final List<String> jobIds;
  final DownloadSubmissionSnapshot submission;
}

bool sameDownloadContext(
  DownloadSubmissionSnapshot snapshot,
  DownloadSubmissionContext context,
) {
  // C4: only the stable owner identity (account + destination) matters;
  // a token refresh inside the account never orphans a legitimate task.
  return snapshot.accountId == context.accountId &&
      snapshot.destination.identity == context.destination.identity;
}

String downloadIdentityKey(
  DownloadRequest request,
  DownloadSubmissionContext? context,
) {
  final owner = context == null
      ? 'unowned'
      : '${context.accountId}|${context.destination.identity}';
  return '${request.dedupeKey}|$owner';
}

bool isActiveDownloadStatus(DownloadStatus s) =>
    s == DownloadStatus.running ||
    s == DownloadStatus.canceling ||
    s == DownloadStatus.finalizing;

bool isAllowedDownloadTransition(DownloadStatus from, DownloadStatus to) =>
    switch (from) {
      DownloadStatus.queued =>
        to == DownloadStatus.running ||
            to == DownloadStatus.canceled ||
            to == DownloadStatus.retryable ||
            to == DownloadStatus.orphaned,
      DownloadStatus.running =>
        to == DownloadStatus.canceling ||
            to == DownloadStatus.finalizing ||
            to == DownloadStatus.failed ||
            to == DownloadStatus.canceled ||
            to == DownloadStatus.retryable ||
            to == DownloadStatus.orphaned,
      DownloadStatus.canceling =>
        to == DownloadStatus.canceled ||
            to == DownloadStatus.failed ||
            to == DownloadStatus.orphaned,
      DownloadStatus.finalizing =>
        to == DownloadStatus.succeeded ||
            to == DownloadStatus.failed ||
            to == DownloadStatus.canceled ||
            to == DownloadStatus.orphaned,
      DownloadStatus.retryable =>
        to == DownloadStatus.queued ||
            to == DownloadStatus.canceled ||
            to == DownloadStatus.orphaned,
      DownloadStatus.succeeded ||
      DownloadStatus.failed ||
      DownloadStatus.canceled ||
      DownloadStatus.orphaned => false,
    };

DownloadRecoveryRecord downloadRecoveryRecordOf(DownloadJob job) {
  return DownloadRecoveryRecord(
    jobId: job.id,
    dedupeKey: job.key,
    snapshot: job.submission,
    owner: job.owner,
    status: job.snapshot.status,
    receivedBytes: job.snapshot.receivedBytes,
    totalBytes: job.snapshot.totalBytes,
    pendingMediaStoreId: job.pendingOutputId,
    finalUri: job.snapshot.finalUri?.toString(),
    error: job.snapshot.error,
    failureKind: job.snapshot.failureKind,
    retryAfter: job.snapshot.retryAfter,
    resumeAnchor: job.resumeAnchor,
  );
}

DownloadJob recoveredDownloadJobOf(
  DownloadRecoveryRecord record, {
  required DownloadStatus status,
  required String? error,
  required DownloadFailureKind? failureKind,
}) {
  final snapshot = DownloadTaskSnapshot(
    id: record.jobId,
    illustId: record.snapshot.illustId,
    pageIndex: record.snapshot.pageIndex,
    url: record.snapshot.sourceUrl,
    target: record.snapshot.target.name,
    displayName: record.snapshot.displayName,
    status: status,
    receivedBytes: record.receivedBytes,
    totalBytes: record.totalBytes,
    error: error,
    failureKind: failureKind,
    retryAfter: record.retryAfter,
    finalUri: record.finalUri == null ? null : Uri.tryParse(record.finalUri!),
    submission: record.snapshot,
    outputOwner: record.owner,
    resumeAnchor: record.resumeAnchor,
  );
  final job = DownloadJob(
    id: record.jobId,
    key: record.dedupeKey,
    request: record.snapshot.request,
    displayName: record.snapshot.displayName,
    submission: record.snapshot,
    owner: record.owner,
    snapshot: snapshot,
  );
  job.pendingOutputId = record.pendingMediaStoreId;
  job.resumeAnchor = record.resumeAnchor;
  return job;
}

DownloadGroupSnapshot buildDownloadGroupSnapshot(
  DownloadGroupRecord group,
  DownloadJob? Function(String id) findById,
) {
  final children = [
    for (final id in group.jobIds) findById(id)?.snapshot,
  ].whereType<DownloadTaskSnapshot>().toList(growable: false);
  assert(children.isNotEmpty, 'download groups must contain a task');
  final childStatuses = [for (final child in children) child.status];
  var receivedBytes = 0;
  var totalBytes = 0;
  var totalsKnown = children.isNotEmpty;
  var succeededCount = 0;
  for (final child in children) {
    receivedBytes += child.receivedBytes;
    final total = child.totalBytes;
    if (total == null) {
      totalsKnown = false;
    } else {
      totalBytes += total;
    }
    if (child.status == DownloadStatus.succeeded) succeededCount++;
  }
  return DownloadGroupSnapshot(
    id: group.id,
    jobIds: List.unmodifiable(group.jobIds),
    submission: group.submission,
    status: aggregateDownloadGroupStatus(childStatuses),
    childCount: children.length,
    succeededCount: succeededCount,
    receivedBytes: receivedBytes,
    totalBytes: totalsKnown ? totalBytes : null,
  );
}

/// Inserts [items] into [map] at their old indexes. Replayed in ascending
/// order, each lands where it was as long as nothing else moved.
void insertEntriesInOrder<V>(
  Map<String, V> map,
  List<(int, MapEntry<String, V>)> items,
) {
  if (items.isEmpty) return;
  final entries = map.entries.toList();
  for (final (index, entry) in [
    ...items,
  ]..sort((a, b) => a.$1.compareTo(b.$1))) {
    entries.insert(index.clamp(0, entries.length), entry);
  }
  map
    ..clear()
    ..addEntries(entries);
}
