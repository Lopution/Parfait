/// Durable launch recovery and pending platform-output reconciliation for
/// `DownloadManager` (`DL-02`, `DL-03`).
library;

import '../log.dart';
import '../logging/crash_log.dart';
import '../platform/android_platform_interfaces.dart';
import 'download_custom_executor.dart';
import 'download_manager_adapters.dart';
import 'download_request.dart';
import 'download_sink.dart';
import 'download_task.dart';

Future<DownloadRecoveryReport> runDownloadRecovery(
  DownloadRuntime rt, {
  required DownloadSubmissionContext? currentContext,
}) async {
  await rt.flushPersistence();
  List<DownloadRecoveryRecord> loadedRecords;
  try {
    loadedRecords = await rt.recoveryStore.load();
  } on Object catch (error) {
    log('download recovery load failed: ${CrashLog.describe(error)}');
    return DownloadRecoveryReport(error: error);
  }

  Object? recoveryError;
  final pendingItems = <PendingMediaStoreItem>[];
  if (rt.sinkFactory is RecoverableDownloadSinkFactory) {
    final recoverableFactory = rt.sinkFactory as RecoverableDownloadSinkFactory;
    try {
      pendingItems.addAll(await recoverableFactory.listPending());
    } on Object catch (error) {
      log('download recovery pending scan failed: ${CrashLog.describe(error)}');
      recoveryError = error;
    }
  }
  final pendingByOwner = {for (final item in pendingItems) ?item.ownerId: item};

  final retryable = <String>[], orphaned = <String>[], restored = <String>[];
  final skipped = <String>[], supersededJobIds = <String>[];
  final orphanedPending = <int>{}, cleanupFailedPending = <int>{};
  final matchedPending = <int>{}, cleanupFailed = <String>{};

  // A crash or an upgrade can leave more than one durable attempt for the
  // same identity. Keep the newest submission and retire older records
  // before rebuilding jobs or groups, so stale groups cannot reappear.
  final latestByDedupeKey = <String, DownloadRecoveryRecord>{};
  for (final record in loadedRecords) {
    final current = latestByDedupeKey[record.dedupeKey];
    if (current == null ||
        !record.snapshot.submittedAt.isBefore(current.snapshot.submittedAt)) {
      latestByDedupeKey[record.dedupeKey] = record;
    }
  }
  // A retry carries its predecessor's marker on: a superseded record
  // sharing it with a newer attempt or a live job no longer owns the row.
  final heldOwners = {
    for (final record in latestByDedupeKey.values) record.owner.ownerId,
  };
  Future<bool> reconcilePending(
    DownloadRecoveryRecord record, {
    bool allowCleanup = true,
  }) async {
    final pendingId =
        record.pendingMediaStoreId ?? pendingByOwner[record.owner.ownerId]?.id;
    if (pendingId != null) matchedPending.add(pendingId);
    var cleanupOk = true;
    if (pendingId != null &&
        allowCleanup &&
        record.status != DownloadStatus.succeeded &&
        !_keepsOutput(record)) {
      cleanupOk = await _cleanupPendingOutput(
        rt.sinkFactory,
        pendingId,
        record.owner,
      );
      if (!cleanupOk) {
        cleanupFailed.add(record.jobId);
        cleanupFailedPending.add(pendingId);
      }
    }
    if (record.status == DownloadStatus.succeeded && pendingId != null) {
      // A successful durable record must never cause a pending row to be
      // deleted speculatively; surface the contradictory row instead.
      orphanedPending.add(pendingId);
    }
    return cleanupOk;
  }

  final records = <DownloadRecoveryRecord>[];
  for (final record in loadedRecords) {
    if (identical(latestByDedupeKey[record.dedupeKey], record)) {
      records.add(record);
      continue;
    }
    await reconcilePending(
      record,
      allowCleanup:
          !heldOwners.contains(record.owner.ownerId) &&
          !rt.ownerLive(record.owner.ownerId),
    );
    rt.persistRemove(record.jobId);
    supersededJobIds.add(record.jobId);
  }
  final recordsByOwner = {for (final r in records) r.owner.ownerId: r};
  var anyRestored = false;
  for (final record in records) {
    if (rt.isLive(record)) {
      skipped.add(record.jobId);
      continue;
    }
    final hasPendingOutput =
        record.pendingMediaStoreId != null ||
        pendingByOwner.containsKey(record.owner.ownerId);
    final cleanupOk = hasPendingOutput ? await reconcilePending(record) : true;
    // The cleanup may have awaited; a retry may have taken the identity since.
    if (hasPendingOutput && rt.isLive(record)) {
      skipped.add(record.jobId);
      continue;
    }

    // Without a usable account there is no UI owner boundary to restore,
    // but known pending rows can still be cleaned through their exact
    // opaque owner. The durable record remains for a later signed-in scan.
    final request = record.snapshot.request;
    final recordContext = currentContext ?? rt.resolveContext(request.target);
    if (recordContext == null) continue;
    void orphan(String error, {bool persist = false, bool notify = true}) {
      final job = recoveredDownloadJobOf(
        record,
        status: DownloadStatus.orphaned,
        error: error,
        failureKind: DownloadFailureKind.ownership,
      );
      if (cleanupOk) job.pendingOutputId = null;
      rt.putJob(job);
      if (notify) rt.notifyChange();
      rt.registerRecoveredGroup(job);
      if (persist) rt.persist(job);
      rt.complete(job, DownloadEvent.orphaned(job.snapshot, error));
      orphaned.add(record.jobId);
    }

    try {
      validateDownloadUrl(request.url, target: request.target);
      validateDisplayName(record.snapshot.displayName);
    } on Object catch (error) {
      orphan('recovery record rejected: ${error.runtimeType}');
      continue;
    }

    final owned =
        record.snapshot.jobId == record.jobId &&
        record.owner.jobId == record.jobId &&
        sameDownloadContext(record.snapshot, recordContext) &&
        record.owner.accountId == recordContext.accountId;
    final pending = !isTerminal(record.status);
    if (pending && !owned) {
      orphan('recovery output owner does not match the current account');
      continue;
    }

    final finalizationInterrupted =
        record.status == DownloadStatus.finalizing ||
        (pending && isCustomDownloadTarget(request.target));
    if (finalizationInterrupted) {
      orphan(
        'process restarted during output finalization; output state requires inspection',
        persist: true,
        notify: false,
      );
      anyRestored = true;
      continue;
    }
    final status = pending ? DownloadStatus.retryable : record.status;
    final job = recoveredDownloadJobOf(
      record,
      status: status,
      error: pending
          ? cleanupFailed.contains(record.jobId)
                ? 'process restarted; pending output cleanup needs attention'
                : 'process restarted; explicit retry is required'
          : record.error,
      failureKind: record.failureKind,
    );
    if (cleanupOk) job.pendingOutputId = null;
    rt.putJob(job);
    anyRestored = true;
    rt.registerRecoveredGroup(job);
    if (pending || (cleanupOk && record.pendingMediaStoreId != null)) {
      rt.persist(job);
    }
    if (pending) {
      retryable.add(record.jobId);
    } else {
      restored.add(record.jobId);
      if (isTerminal(status)) job.terminalEmitted = true;
    }
  }
  if (anyRestored) rt.notifyChange();

  // Rows without a matching durable owner record are never deleted. A
  // process may have crashed before the Dart metadata write completed, so
  // the only safe outcome is an observable orphan for later inspection.
  for (final item in pendingItems) {
    if (matchedPending.contains(item.id)) continue;
    final ownerId = item.ownerId;
    if (rt.ownerLive(ownerId)) continue;
    final record = ownerId == null ? null : recordsByOwner[ownerId];
    if (record == null || record.status == DownloadStatus.succeeded) {
      orphanedPending.add(item.id);
      continue;
    }
    final cleanupOk = await _cleanupPendingOutput(
      rt.sinkFactory,
      item.id,
      record.owner,
    );
    if (!cleanupOk) {
      cleanupFailed.add(record.jobId);
      cleanupFailedPending.add(item.id);
    }
  }
  return DownloadRecoveryReport(
    retryableJobIds: retryable,
    orphanedJobIds: orphaned,
    orphanedPendingOutputIds: orphanedPending.toList(growable: false),
    restoredJobIds: restored,
    skippedJobIds: skipped,
    supersededJobIds: supersededJobIds,
    cleanupFailedJobIds: cleanupFailed.toList(growable: false),
    cleanupFailedPendingOutputIds: cleanupFailedPending.toList(growable: false),
    error: recoveryError,
  );
}

/// A live resume anchor keeps its pending row on purpose: the row IS the
/// resume payload (D8), not interrupted output to clean. A canceled
/// record's anchor is left over from a cancel that died mid-cleanup.
bool _keepsOutput(DownloadRecoveryRecord record) =>
    record.resumeAnchor != null && record.status != DownloadStatus.canceled;

Future<bool> _cleanupPendingOutput(
  DownloadSinkFactory factory,
  int id,
  DownloadOutputOwner owner,
) async {
  if (factory is! RecoverableDownloadSinkFactory) return false;
  try {
    final recoverable = factory as RecoverableDownloadSinkFactory;
    return await recoverable.cleanupPending(id, owner: owner);
  } on Object catch (error) {
    log('download pending output cleanup failed: ${CrashLog.describe(error)}');
    return false;
  }
}
