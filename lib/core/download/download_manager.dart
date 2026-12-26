/// Typed download jobs, streaming sinks, progress, and durable recovery.
/// [DownloadManager] owns job lifecycle; platform sinks own final output.
/// See `backend/downloads.md`.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' show Random;

import 'download_custom_executor.dart';
import 'download_destination.dart';
import 'download_manager_adapters.dart';
import 'download_recovery_runner.dart';
import 'download_request.dart';
import 'download_sink.dart';
import 'download_task.dart';
import 'download_transfer_runner.dart';
import 'download_transport.dart';

export 'download_custom_executor.dart'
    show
        DownloadTargetExecutor,
        DownloadTargetProgressCallback,
        classifyDownloadFailure;
export 'download_manager_adapters.dart'
    show
        DownloadRemoval,
        DownloadSubmissionContextForTarget,
        DownloadSubmissionContextProvider;

/// Per-task progress snapshot emission interval (R5 throttle).
const Duration _kProgressThrottle = Duration(milliseconds: 200);

/// Application-level download manager (PRD R1–R7).
///
/// The manager owns the job state machine and output cleanup boundary. A
/// caller may use the legacy unowned mode for local/unit adapters, while the
/// app-scoped provider enables [requireOwnedSubmissions] and supplies the
/// account/credential/network snapshot for every product download.
class DownloadManager {
  DownloadManager({
    required DownloadTransport transport,
    required DownloadSinkFactory sinkFactory,
    int maxConcurrent = 3,
    Duration progressThrottle = _kProgressThrottle,
    DownloadSubmissionContextProvider? submissionContext,
    DownloadSubmissionContextForTarget? submissionContextForTarget,
    DownloadRecoveryStore? recoveryStore,
    this.requireOwnedSubmissions = false,
    this.enforceDefaultDestination = true,
    Future<File?> Function(Uri url)? cacheLookup,
    bool continueStalls = false,
    DownloadTargetExecutor? customExecutor,
    DateTime Function()? now,
  }) : _maxConcurrent = maxConcurrent,
       _rt = DownloadRuntime(
         transport: transport,
         sinkFactory: sinkFactory,
         recoveryStore: recoveryStore ?? MemoryDownloadRecoveryStore(),
         progressThrottle: progressThrottle,
         now: now ?? DateTime.now,
         cacheLookup: cacheLookup,
         continueStalls: continueStalls,
         customExecutor: customExecutor,
         submissionContext: submissionContext,
         submissionContextForTarget: submissionContextForTarget,
       );

  final DownloadRuntime _rt;
  final bool requireOwnedSubmissions;

  /// MediaStore-backed app downloads keep the public destination contract.
  /// Internal app-private jobs (such as a signed updater APK) may opt out
  /// while retaining the same owner/revision checks.
  final bool enforceDefaultDestination;

  int _maxConcurrent;
  int get maxConcurrent => _maxConcurrent;

  /// Applies a new concurrency limit; running tasks are untouched and the
  /// scheduler enforces the new cap for every subsequent dispatch (R1/AC).
  set maxConcurrent(int value) {
    if (value < 1) {
      throw ArgumentError.value(value, 'maxConcurrent', 'must be >= 1');
    }
    _maxConcurrent = value;
    _schedule();
  }

  late final _transferRunner = DownloadTransferRunner(_rt, schedule: _schedule);
  Future<DownloadRecoveryReport>? _recoveryInFlight;
  final Set<Future<void>> _activeRuns = {};

  /// Sequence numbers restart with every process, while ids live on in the
  /// recovery store: a per-launch token keeps a new group or job from
  /// reusing the id of a recovered one (two downloads made in different
  /// launches once merged into one group).
  final String _launch = Random.secure().nextInt(1 << 32).toRadixString(36);
  var _nextSeq = 0;
  var _nextGroupSeq = 0;

  /// Terminal events, exactly one per task attempt-completion (R3).
  Stream<DownloadEvent> get events => _rt.events.stream;

  /// State changes include recovery and progress updates, which are not
  /// terminal events but still need to refresh task-list consumers.
  Stream<void> get changes => _rt.changes.stream;

  /// Monotonic counter bumped on job add, remove, or status change (never on
  /// progress-only byte ticks).
  int get statusRevision => _rt.statusRevision;

  /// O(1) membership check without allocating a snapshot list.
  bool containsJobId(String id) => _rt.jobsById.containsKey(id);

  /// Snapshots for one artwork id without scanning unrelated jobs.
  List<DownloadTaskSnapshot> tasksForIllust(int illustId) {
    final jobs = _rt.jobsByIllust[illustId];
    if (jobs == null || jobs.isEmpty) return const [];
    return [for (final job in jobs) job.snapshot];
  }

  /// Active and retained ugoira GIF export snapshots without scanning images.
  Iterable<DownloadTaskSnapshot> get ugoiraTasks =>
      _rt.ugoiraJobs.values.map((job) => job.snapshot);

  /// Read-only snapshots for UI lists (progress values are throttled).
  List<DownloadTaskSnapshot> get tasks =>
      _rt.jobs.values.map((job) => job.snapshot).toList(growable: false);

  /// Live active, failed, and total counts without allocating snapshot lists.
  ({int active, int failed, int total}) get stats {
    var active = 0;
    var failed = 0;
    for (final job in _rt.jobs.values) {
      final status = job.snapshot.status;
      if (!isTerminal(status)) {
        active++;
      } else if (status == DownloadStatus.failed) {
        failed++;
      }
    }
    return (active: active, failed: failed, total: _rt.jobs.length);
  }

  List<DownloadGroupSnapshot> get groups =>
      _rt.groups.values.map(_groupSnapshot).toList(growable: false);

  DownloadTaskSnapshot? taskById(String id) => _rt.findById(id)?.snapshot;

  DownloadGroupSnapshot? groupById(String id) {
    final group = _rt.groups[id];
    return group == null ? null : _groupSnapshot(group);
  }

  /// Submits one request with an immutable account/target/policy boundary.
  /// Returns the existing non-terminal task when the full identity (including
  /// owner and policy revision) matches.
  DownloadTaskSnapshot submit(
    DownloadRequest request, {
    String? groupId,
    DownloadSubmissionContext? context,
  }) => _submit(request, groupId: groupId, context: context);

  /// [frozenName] is the file name fixed at the original submission; [retry]
  /// passes it because a recovered request lacks the template inputs to
  /// recompute it (C8). A fresh submit computes the name from the request.
  /// [predecessor] is the retired attempt whose kept output this one takes
  /// over.
  DownloadTaskSnapshot _submit(
    DownloadRequest request, {
    String? frozenName,
    String? groupId,
    DownloadSubmissionContext? context,
    DownloadJob? predecessor,
    bool deferEffects = false,
  }) {
    _checkUsable();
    validateDownloadUrl(request.url, target: request.target);
    final ownerContext = context ?? _rt.resolveContext(request.target);
    if (requireOwnedSubmissions && ownerContext == null) {
      throw const DownloadOwnershipException(
        'an authenticated submission boundary is required',
      );
    }
    if (ownerContext != null &&
        (ownerContext.accountId.isEmpty ||
            (enforceDefaultDestination &&
                !ownerContext.destination.isBuiltin))) {
      throw const DownloadOwnershipException(
        'submission destination or account owner is invalid',
      );
    }
    final key = downloadIdentityKey(request, ownerContext);
    final existing = _rt.jobs[key];
    if (existing != null && !isTerminal(existing.snapshot.status)) {
      return existing.snapshot;
    }

    // A terminal attempt is replaced by the new submission. Preserve its
    // resumable output and frozen name so a retry-like fresh request can
    // continue the same bytes without leaving the old record in its group.
    if (existing != null) _retire(existing);
    final previous = predecessor ?? existing;
    final kept = previous?.resumeAnchor;
    // Kept output lives in its own account's destination: another boundary
    // starts a new file, and the old one is dropped.
    final sameBoundary =
        previous?.submission.accountId == ownerContext?.accountId &&
        previous?.submission.destination.identity ==
            (ownerContext?.destination ?? DownloadDestination.builtin).identity;
    if (kept != null && !sameBoundary) {
      unawaited(_transferRunner.drop(previous!, kept));
    }
    final resumed = kept != null && sameBoundary ? previous : null;
    final name = frozenName ?? resumed?.displayName ?? request.displayName;
    validateDisplayName(name);

    final id =
        'download_${request.illustId}_${request.pageIndex}_${_launch}_$_nextSeq';
    _nextSeq++;
    final snapshot = DownloadSubmissionSnapshot(
      snapshotId: 'submission_$id',
      jobId: id,
      groupId: groupId,
      request: request,
      accountId: ownerContext?.accountId,
      submittedAt: _rt.now().toUtc(),
      destination: ownerContext?.destination ?? DownloadDestination.builtin,
      displayName: name,
    );
    final owner = DownloadOutputOwner(
      // The kept output carries its first attempt's marker, and the
      // platform reopens it only under that marker.
      ownerId: resumed?.owner.ownerId ?? 'output_$id',
      jobId: id,
      accountId: snapshot.accountId,
    );
    final job = DownloadJob(
      id: id,
      key: key,
      request: request,
      displayName: name,
      submission: snapshot,
      owner: owner,
    );
    // The anchor must be attached before _schedule() runs the job: the runner
    // reads it synchronously before its first await (D8).
    job.resumeAnchor = resumed?.resumeAnchor;
    _rt.putJob(job);
    _rt.persist(job);
    if (!deferEffects) {
      _rt.notifyChange();
      _schedule();
    }
    return job.snapshot;
  }

  /// Creates an explicit group for Download All and Ugoira-style multi-step
  /// work. All children capture one submission context before any dispatch.
  DownloadGroupSubmission submitGroup(
    List<DownloadRequest> requests, {
    DownloadSubmissionContext? context,
  }) {
    _checkUsable();
    if (requests.isEmpty) {
      throw ArgumentError('a download group must contain a request');
    }
    final resolvedGroupId = 'download_group_${_launch}_${_nextGroupSeq++}';
    final children = [
      for (final request in requests)
        _submit(
          request,
          groupId: resolvedGroupId,
          context: context ?? _rt.resolveContext(request.target),
          deferEffects: true,
        ),
    ];
    final newChildren = [
      for (final child in children)
        if (child.submission?.groupId == resolvedGroupId) child,
    ];
    if (newChildren.isEmpty) {
      return DownloadGroupSubmission(
        group: null,
        tasks: List.unmodifiable(children),
      );
    }
    final submission = newChildren.first.submission;
    if (submission == null) {
      throw StateError('new download group child has no submission snapshot');
    }
    _rt.groups[resolvedGroupId] = DownloadGroupRecord(
      id: resolvedGroupId,
      jobIds: [for (final child in newChildren) child.id],
      submission: submission,
    );
    final result = DownloadGroupSubmission(
      group: _groupSnapshot(_rt.groups[resolvedGroupId]!),
      tasks: List.unmodifiable(children),
    );
    _rt.notifyChange();
    _schedule();
    return result;
  }

  /// Pauses a queued or running task and preserves its written bytes when the
  /// sink supports resume (D8). A paused task lands in
  /// [DownloadStatus.retryable] — never `canceled` — and the next [retry]
  /// attempt may append via `Range`. Pause is distinct from [cancel], which
  /// still aborts and deletes partial output.
  Future<void> pause(String taskId) async {
    final job = _rt.findById(taskId);
    if (job == null || isTerminal(job.snapshot.status)) return;
    switch (job.snapshot.status) {
      case DownloadStatus.queued:
        _rt.transition(
          job,
          DownloadStatus.retryable,
          job.snapshot.copyWith(
            error: 'download paused',
            failureKind: DownloadFailureKind.paused,
          ),
        );
      case DownloadStatus.running:
        job.pauseRequested = true;
        job.cancelToken.cancel();
      default:
        return;
    }
  }

  /// Cancels a queued/retryable task immediately or asks a running transfer
  /// to unwind. Once finalization has started, cancellation cannot make an
  /// already-visible output disappear; the finalization result wins.
  /// Cancellation deletes preserved partial output — it is not a pause.
  Future<void> cancel(String taskId) async {
    final job = _rt.findById(taskId);
    if (job == null || isTerminal(job.snapshot.status)) return;
    switch (job.snapshot.status) {
      case DownloadStatus.queued:
      case DownloadStatus.retryable:
        final kept = job.resumeAnchor;
        job.resumeAnchor = null;
        _rt.transition(job, DownloadStatus.canceled);
        _rt.complete(job, DownloadEvent.canceled(job.snapshot));
        _schedule();
        if (kept != null) await _transferRunner.drop(job, kept);
      case DownloadStatus.running:
        // A pause still unwinding gives way: the exit must not keep bytes.
        job.pauseRequested = false;
        _rt.transition(job, DownloadStatus.canceling);
        job.cancelToken.cancel();
      case DownloadStatus.canceling:
      case DownloadStatus.finalizing:
        job.cancelToken.cancel();
      default:
        return;
    }
  }

  /// Retries failed/canceled/recovered work as a new attempt. A new immutable
  /// snapshot is captured, so changing account or policy cannot reuse the old
  /// attempt's owner boundary.
  DownloadTaskSnapshot? retry(String taskId) {
    final job = _rt.findById(taskId);
    if (job == null ||
        (job.snapshot.status != DownloadStatus.failed &&
            job.snapshot.status != DownloadStatus.canceled &&
            job.snapshot.status != DownloadStatus.retryable)) {
      return null;
    }
    final groupId = job.snapshot.groupId;
    _retire(job);
    final retried = _submit(
      job.request,
      frozenName: job.displayName,
      groupId: groupId,
      predecessor: job,
    );
    if (groupId != null && retried.submission?.groupId == groupId) {
      final group = _rt.groups[groupId] ??= DownloadGroupRecord(
        id: groupId,
        jobIds: [],
        submission: retried.submission!,
      );
      if (!group.jobIds.contains(retried.id)) group.jobIds.add(retried.id);
    }
    return retried;
  }

  Future<void> _forEachGroupChild(
    String groupId,
    Future<void> Function(String id) action,
  ) async {
    final group = _rt.groups[groupId];
    if (group == null) return;
    for (final id in List.of(group.jobIds)) {
      await action(id);
    }
  }

  /// Pauses every non-terminal child of a group (D8). Each child follows
  /// the same [pause] semantics: resumable outputs keep their anchor and
  /// land in `retryable`, never `canceled`.
  Future<void> pauseGroup(String groupId) => _forEachGroupChild(groupId, pause);

  /// Retries every failed/canceled/retryable child of a group. Running and
  /// succeeded children are left alone — [retry] rejects them already.
  void resumeGroup(String groupId) {
    final group = _rt.groups[groupId];
    if (group == null) return;
    // retry() replaces the child id inside group.jobIds — iterate a copy.
    for (final id in List.of(group.jobIds)) {
      retry(id);
    }
  }

  /// Cancels every non-terminal child of a group. Cancellation still
  /// deletes preserved partial output — it is not a pause.
  Future<void> cancelGroup(String groupId) =>
      _forEachGroupChild(groupId, cancel);

  /// Removes the terminal tasks among [taskIds] from the list along with
  /// their durable records. In-flight work is not history — non-terminal and
  /// unknown ids are skipped; [cancel] must land first. Preserved output and
  /// finished files stay on disk, so [restore] can put the records back.
  DownloadRemoval dismissAll(Iterable<String> taskIds) {
    final targets = <DownloadJob>[
      for (final id in taskIds.toSet())
        if (_rt.findById(id) case final job?
            when isTerminal(job.snapshot.status))
          job,
    ];
    if (targets.isEmpty) return const DownloadRemoval.fromJobs([]);
    // Positions are read before anything moves, so restore can replay them
    // in ascending order.
    final jobIndex = {for (final (i, key) in _rt.jobs.keys.indexed) key: i};
    final groupIndex = {for (final (i, id) in _rt.groups.keys.indexed) id: i};
    final removed = [
      for (final job in targets)
        RemovedDownloadJob(
          job: job,
          index: jobIndex[job.key]!,
          group: switch (_rt.groups[job.snapshot.groupId]) {
            null => null,
            final group => (
              id: group.id,
              submission: group.submission,
              index: groupIndex[group.id]!,
              position: group.jobIds.indexOf(job.id),
            ),
          },
        ),
    ];
    for (final entry in removed) {
      _retire(entry.job);
    }
    _rt.notifyChange();
    return DownloadRemoval.fromJobs(removed);
  }

  /// Puts back what [dismissAll] removed: each task at its old place in the
  /// list and in its own group, its record written again.
  void restore(DownloadRemoval removal) {
    if (_rt.disposed || removal.isEmpty) return;
    final restored = [
      for (final removed in removal.jobs)
        if (!_rt.jobs.containsKey(removed.job.key)) removed,
    ];
    if (restored.isEmpty) return;
    insertEntriesInOrder(_rt.jobs, [
      for (final removed in restored)
        (removed.index, MapEntry(removed.job.key, removed.job)),
    ]);
    for (final removed in restored) {
      _rt.jobsById[removed.job.id] = removed.job;
      _rt.indexJob(removed.job);
      _rt.trackJobStatus(removed.job.id, null, removed.job.snapshot.status);
    }
    final missingGroups = {
      for (final removed in restored)
        if (removed.group case final group?
            when !_rt.groups.containsKey(group.id))
          group.id: group,
    };
    insertEntriesInOrder(_rt.groups, [
      for (final group in missingGroups.values)
        (
          group.index,
          MapEntry(
            group.id,
            DownloadGroupRecord(
              id: group.id,
              jobIds: [],
              submission: group.submission,
            ),
          ),
        ),
    ]);
    final grouped = [
      for (final removed in restored)
        if (removed.group != null) removed,
    ]..sort((a, b) => a.group!.position.compareTo(b.group!.position));
    for (final removed in grouped) {
      final jobIds = _rt.groups[removed.group!.id]!.jobIds;
      jobIds.insert(
        removed.group!.position.clamp(0, jobIds.length),
        removed.job.id,
      );
    }
    for (final removed in restored) {
      _rt.persist(removed.job);
    }
    _rt.notifyChange();
  }

  /// Removes a task from its lookup map, group membership and durable store.
  void _retire(DownloadJob job) {
    final removed = _rt.jobs.remove(job.key);
    if (removed != null) {
      _rt.unindexJob(removed);
      _rt.trackJobStatus(removed.id, removed.snapshot.status, null);
    }
    _rt.jobsById.remove(job.id);
    final groupId = job.snapshot.groupId;
    final group = groupId == null ? null : _rt.groups[groupId];
    if (group != null) {
      group.jobIds.remove(job.id);
      if (group.jobIds.isEmpty) _rt.groups.remove(groupId);
    }
    _rt.persistRemove(job.id);
  }

  /// Scans durable metadata after process start. Only a complete record whose
  /// account and destination still match the current context becomes
  /// [DownloadStatus.retryable]. Recovery never auto-retries a transfer or
  /// post-process operation.
  Future<DownloadRecoveryReport> recover({
    DownloadSubmissionContext? currentContext,
  }) {
    final existing = _recoveryInFlight;
    if (existing != null) return existing;
    final future = runDownloadRecovery(_rt, currentContext: currentContext);
    _recoveryInFlight = future;
    unawaited(
      future.whenComplete(() {
        _recoveryInFlight = null;
      }),
    );
    return future;
  }

  /// Waits for queued metadata writes. Tests and lifecycle owners use this to
  /// make a restart fixture deterministic.
  Future<void> flushPersistence() => _rt.flushPersistence();

  /// Cancels active work whose owner no longer matches the current account or
  /// policy boundary. The run is reported as [DownloadStatus.orphaned] after
  /// its own sink cleanup, so an account switch cannot silently reuse it.
  void invalidateStaleSubmissions() {
    for (final job in _rt.jobs.values) {
      if (isTerminal(job.snapshot.status) || !job.submission.isOwned) continue;
      final context = _rt.resolveContext(job.submission.request.target);
      if (context == null || !sameDownloadContext(job.submission, context)) {
        job.ownerInvalidated = true;
        job.cancelToken.cancel();
      }
    }
  }

  void _schedule() {
    if (_rt.disposed) return;
    while (_rt.activeCount < _maxConcurrent && _rt.queuedIds.isNotEmpty) {
      final job = _rt.jobsById[_rt.queuedIds.removeFirst()];
      if (job == null || job.snapshot.status != DownloadStatus.queued) continue;
      _start(job);
    }
  }

  void _start(DownloadJob job) {
    final future = _transferRunner.run(job);
    _activeRuns.add(future);
    unawaited(
      future.then<void>(
        (_) => _activeRuns.remove(future),
        onError: (Object _, StackTrace _) {
          _activeRuns.remove(future);
        },
      ),
    );
  }

  DownloadGroupSnapshot _groupSnapshot(DownloadGroupRecord group) =>
      buildDownloadGroupSnapshot(group, _rt.findById);

  void _checkUsable() {
    if (_rt.disposed) throw StateError('download manager is disposed');
  }

  Future<void> dispose() async {
    if (_rt.disposed) return;
    _rt.disposed = true;
    for (final job in _rt.jobs.values.toList(growable: false)) {
      // Disposal is no user cancel: kept bytes stay with a paused task (a
      // queued one carrying them pauses), for the next manager to resume.
      if (job.snapshot.status == DownloadStatus.retryable) continue;
      if (job.snapshot.status == DownloadStatus.queued) {
        if (job.resumeAnchor != null) {
          await pause(job.id);
        } else {
          _rt.transition(job, DownloadStatus.canceled);
          _rt.complete(job, DownloadEvent.canceled(job.snapshot));
        }
      } else if (!isTerminal(job.snapshot.status)) {
        // Disposal prefers preserving resumable bytes: if the transport
        // unwinds cooperatively before teardown, the detach path persists a
        // resume anchor for the next process (D8).
        job.pauseRequested = true;
        job.cancelToken.cancel();
      }
    }
    // Do not make disposal depend on a transport honoring cancellation.
    await flushPersistence();
    await _rt.events.close();
    await _rt.changes.close();
    final transport = _rt.transport;
    if (transport is DisposableDownloadTransport) {
      await (transport as DisposableDownloadTransport).dispose();
    }
  }
}
