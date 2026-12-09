/// Single-job transfer execution, sink open/resume/detach/drop, continued
/// fetch opening, streaming progress, finalization, and failure unwinding for
/// `DownloadManager` (`DL-01`, `DL-06`, `DL-08`, `DL-09`).
library;

import 'dart:async';

import '../log.dart';
import '../logging/crash_log.dart';
import '../network/compat/continued_fetch.dart';
import '../network/compat/network_contracts.dart';
import '../network/pixiv_headers.dart';
import 'download_custom_executor.dart';
import 'download_manager_adapters.dart';
import 'download_sink.dart';
import 'download_task.dart';
import 'download_transport.dart';
import 'pixiv_download_transport.dart';

class DownloadTransferRunner {
  DownloadTransferRunner(this._rt, {required void Function() schedule})
    : _schedule = schedule;

  final DownloadRuntime _rt;
  final void Function() _schedule;

  /// Deletions of kept output still in flight. An attempt waits for them
  /// before opening its own: a desktop `.part` file is named after the
  /// download, so a late deletion could take the new attempt's file. The
  /// files are the process's, so the queue is too: a manager rebuilt while
  /// its predecessor still deletes must wait as well. Null while idle, so
  /// no future outlives the zone that made it.
  static Future<void>? _drops;
  static var _dropsInFlight = 0;

  Future<void> run(DownloadJob job) async {
    job.cancelToken = DownloadCancelToken();
    _rt.transition(job, DownloadStatus.running);
    DownloadSink? sink;
    DownloadResponse? response;
    var responseClosed = false;
    late Future<void> Function() closeResponse;
    closeResponse = () async {
      if (responseClosed) return;
      responseClosed = true;
      final current = response;
      response = null;
      if (current == null) return;
      try {
        await current.close();
      } catch (_) {
        // Closing a drained/canceled transport must not mask its task result.
      }
    };
    var resumeOffset = 0;
    try {
      final drops = _drops;
      if (drops != null) await drops;
      _rt.checkOwner(job);
      final isCustom = isCustomDownloadTarget(job.request.target);
      final anchor = isCustom ? null : job.resumeAnchor;
      if (anchor != null) {
        sink = await _resumeSink(job, anchor);
        if (sink != null) {
          resumeOffset = anchor.storedBytes;
        }
      }
      sink = await _prepareSink(job, sink);
      _rt.checkOwner(job);
      if (isCustom) {
        final executor = _rt.customExecutor;
        if (executor == null) {
          throw StateError(
            'no custom executor configured for ${job.request.target.name}',
          );
        }
        await _runCustomAndFinalize(job, sink, executor);
        return;
      }
      var openedResponse = await _open(job, resumeOffset);
      response = openedResponse;
      if (job.cancelToken.isCancelled) {
        throw const DownloadCancelledException();
      }
      if (resumeOffset > 0 &&
          (openedResponse.statusCode == 200 ||
              openedResponse.statusCode == 416)) {
        // The server ignored or rejected the Range request: appending its
        // full body would corrupt the preserved bytes, so the stale output
        // is discarded and the transfer restarts clean (D8).
        await closeResponse();
        await _discardSink(sink);
        sink = null;
        resumeOffset = 0;
        job.resumeAnchor = null;
        _rt.persist(job);
        sink = await _prepareSink(job, null);
        openedResponse = await _open(job, 0);
        response = openedResponse;
        if (job.cancelToken.isCancelled) {
          throw const DownloadCancelledException();
        }
      }
      if (openedResponse.statusCode < 200 || openedResponse.statusCode >= 300) {
        throw DownloadHttpStatusException(
          openedResponse.statusCode,
          job.request.url,
          retryAfter: retryAfterFromResponse(openedResponse),
        );
      }
      await _streamAndFinalize(
        job,
        sink,
        openedResponse,
        closeResponse,
        resumeOffset: resumeOffset,
      );
    } on DownloadCancelledException {
      await _handleCancellation(job, sink, closeResponse);
    } on DownloadOwnershipException catch (error) {
      await _handleOwnershipFailure(job, sink, closeResponse, error);
    } catch (error) {
      await _handleGenericFailure(job, sink, closeResponse, error);
    } finally {
      if (!responseClosed) await closeResponse();
      _schedule();
    }
  }

  /// Deletes kept output by reopening it under [job]'s owner: once its
  /// attempt has ended, nothing else holds a handle to those bytes.
  Future<void> drop(DownloadJob job, ResumeAnchor kept) {
    _dropsInFlight++;
    return _drops = (_drops ?? Future<void>.value())
        .then((_) async => _discardSink(await _resumeSink(job, kept)))
        .whenComplete(() {
          if (--_dropsInFlight == 0) _drops = null;
        });
  }

  Future<void> _runCustomAndFinalize(
    DownloadJob job,
    DownloadSink sink,
    DownloadTargetExecutor executor,
  ) async {
    await executor(
      request: job.request,
      snapshot: job.submission,
      sink: sink,
      cancelToken: job.cancelToken,
      checkOwner: () => _rt.checkOwner(job),
      onProgress: ({int? receivedBytes, int? totalBytes}) {
        _rt.notifyProgress(
          job,
          job.snapshot.copyWith(
            receivedBytes: receivedBytes ?? job.snapshot.receivedBytes,
            totalBytes: totalBytes ?? job.snapshot.totalBytes,
          ),
        );
      },
    );
    await _finalizeAndComplete(job, sink);
  }

  Future<void> _streamAndFinalize(
    DownloadJob job,
    DownloadSink sink,
    DownloadResponse response,
    Future<void> Function() closeResponse, {
    int resumeOffset = 0,
  }) async {
    _rt.checkOwner(job);
    final contentLength = response.contentLength;
    _rt.notifyProgress(
      job,
      job.snapshot.copyWith(
        // A 206 body carries only the remaining bytes; the task's total and
        // received counts stay measured against the whole file (D8).
        totalBytes: contentLength == null ? null : resumeOffset + contentLength,
        receivedBytes: resumeOffset,
      ),
    );

    var received = resumeOffset;
    var lastEmit = _rt.now();
    await for (final chunk in response.stream) {
      if (job.cancelToken.isCancelled) {
        throw const DownloadCancelledException();
      }
      _rt.checkOwner(job);
      await sink.write(chunk);
      received += chunk.length;
      final now = _rt.now();
      if (now.difference(lastEmit) >= _rt.progressThrottle) {
        lastEmit = now;
        _rt.notifyProgress(job, job.snapshot.copyWith(receivedBytes: received));
      }
    }
    _rt.notifyProgress(job, job.snapshot.copyWith(receivedBytes: received));
    await closeResponse();
    await _finalizeAndComplete(job, sink);
  }

  Future<void> _finalizeAndComplete(DownloadJob job, DownloadSink sink) async {
    if (job.cancelToken.isCancelled) {
      throw const DownloadCancelledException();
    }
    _rt.checkOwner(job);
    _rt.transition(job, DownloadStatus.finalizing);
    final uri = Uri.parse(await sink.finalize());
    // Once finalize has started, a late cancellation cannot undo a visible
    // MediaStore row. Report the one durable result rather than lying about
    // cleanup.
    job.pendingOutputId = null;
    job.resumeAnchor = null;
    _rt.transition(
      job,
      DownloadStatus.succeeded,
      job.snapshot.copyWith(
        finalUri: uri,
        error: null,
        failureKind: null,
        retryAfter: null,
      ),
    );
    _rt.complete(job, DownloadEvent.succeeded(job.snapshot));
  }

  Future<void> _handleCancellation(
    DownloadJob job,
    DownloadSink? sink,
    Future<void> Function() closeResponse,
  ) async {
    await _finishOutput(job, sink, preserve: job.pauseRequested);
    await closeResponse();
    if (job.pauseRequested && !job.ownerInvalidated) {
      _finishPause(job);
    } else {
      await _dropAnchor(job);
      _completeCancellation(job, orphaned: job.ownerInvalidated);
    }
  }

  void _finishPause(DownloadJob job) {
    _rt.transition(
      job,
      DownloadStatus.retryable,
      job.snapshot.copyWith(
        error: 'download paused',
        failureKind: DownloadFailureKind.paused,
      ),
    );
  }

  void _completeCancellation(DownloadJob job, {bool orphaned = false}) {
    if (orphaned) {
      _rt.transition(
        job,
        DownloadStatus.orphaned,
        job.snapshot.copyWith(
          error: 'download owner changed while task was active',
          failureKind: DownloadFailureKind.ownership,
        ),
      );
      _rt.complete(
        job,
        DownloadEvent.orphaned(job.snapshot, job.snapshot.error),
      );
    } else {
      _rt.transition(
        job,
        DownloadStatus.canceled,
        job.snapshot.copyWith(
          error: 'download canceled',
          failureKind: DownloadFailureKind.canceled,
        ),
      );
      _rt.complete(job, DownloadEvent.canceled(job.snapshot));
    }
  }

  Future<void> _handleOwnershipFailure(
    DownloadJob job,
    DownloadSink? sink,
    Future<void> Function() closeResponse,
    DownloadOwnershipException error,
  ) async {
    await _finishOutput(job, sink, preserve: false);
    await closeResponse();
    _rt.transition(
      job,
      DownloadStatus.orphaned,
      job.snapshot.copyWith(
        error: error.toString(),
        failureKind: DownloadFailureKind.ownership,
      ),
    );
    _reportFailure(job);
    _rt.complete(job, DownloadEvent.orphaned(job.snapshot, job.snapshot.error));
  }

  /// The raw error of a task that just failed goes to the crash log
  /// (ERR-02): its row shows only the localized reason.
  void _reportFailure(DownloadJob job) =>
      CrashLog.report('download ${job.snapshot.illustId}', job.snapshot.error!);

  Future<void> _handleGenericFailure(
    DownloadJob job,
    DownloadSink? sink,
    Future<void> Function() closeResponse,
    Object error,
  ) async {
    final failureKind = classifyDownloadFailure(error);
    // Some transports surface socket teardown as a generic transport
    // error instead of DownloadCancelledException. Once cancellation has
    // been requested before finalization, the user/owner boundary still
    // wins over that secondary teardown error.
    final cancelled =
        job.cancelToken.isCancelled &&
        job.snapshot.status != DownloadStatus.finalizing;
    // Network failures preserve bytes for a byte-level resume (D8); every
    // other failure class keeps the abort-and-delete semantics.
    await _finishOutput(
      job,
      sink,
      preserve: cancelled
          ? job.pauseRequested
          : failureKind == DownloadFailureKind.network,
    );
    await closeResponse();
    // A cancel can also land while a failure is keeping the bytes.
    if (cancelled ||
        job.cancelToken.isCancelled &&
            job.snapshot.status != DownloadStatus.finalizing) {
      if (job.pauseRequested && !job.ownerInvalidated) {
        _finishPause(job);
      } else {
        await _dropAnchor(job);
        _completeCancellation(job, orphaned: job.ownerInvalidated);
      }
    } else {
      _rt.transition(
        job,
        DownloadStatus.failed,
        job.snapshot.copyWith(
          error: safeDownloadError(error),
          failureKind: failureKind,
          retryAfter: retryAfterFromError(error),
        ),
      );
      _reportFailure(job);
      _rt.complete(job, DownloadEvent.failed(job.snapshot, job.snapshot.error));
    }
  }

  Future<DownloadSink> _prepareSink(
    DownloadJob job,
    DownloadSink? existing,
  ) async {
    final sink = existing ?? await _beginSink(job);
    if (job.cancelToken.isCancelled) {
      throw const DownloadCancelledException();
    }
    if (sink is DownloadSinkOutputMetadata) {
      job.pendingOutputId =
          (sink as DownloadSinkOutputMetadata).pendingOutputId;
      _rt.persist(job);
    }
    return sink;
  }

  Future<DownloadSink> _beginSink(DownloadJob job) {
    final factory = _rt.sinkFactory;
    if (factory is OwnedDownloadSinkFactory) {
      return (factory as OwnedDownloadSinkFactory).beginOwned(
        job.request,
        job.displayName,
        job.owner,
        destination: job.submission.destination,
      );
    }
    return factory.begin(
      job.request,
      job.displayName,
      destination: job.submission.destination,
    );
  }

  /// Reopens a preserved partial output for appending (D8). Returns null —
  /// meaning the caller must begin fresh — when the factory cannot resume,
  /// the platform output vanished, or the platform byte count disagrees
  /// with the durable record (the anchor is stale and gets discarded).
  Future<DownloadSink?> _resumeSink(
    DownloadJob job,
    ResumeAnchor anchor,
  ) async {
    final factory = _rt.sinkFactory;
    if (factory is! ResumableDownloadSinkFactory) {
      job.resumeAnchor = null;
      return null;
    }
    DownloadSink? sink;
    try {
      sink = await (factory as ResumableDownloadSinkFactory).resumeOwned(
        anchor,
        job.owner,
      );
    } on Object catch (error) {
      log('download resume open failed: ${CrashLog.describe(error)}');
      job.resumeAnchor = null;
      return null;
    }
    if (sink is! ResumableDownloadSink ||
        sink.storedBytes != anchor.storedBytes) {
      // The preserved byte count cannot be proven against the durable
      // record — appending would corrupt the output. Discard the anchor
      // and fall through to a fresh begin; this is a graceful downgrade,
      // not an error path.
      await _discardSink(sink);
      job.resumeAnchor = null;
      return null;
    }
    return sink;
  }

  Future<DownloadResponse> _open(DownloadJob job, int resumeOffset) async {
    final lookup = _rt.cacheLookup;
    if (lookup != null) {
      try {
        final cached = await lookup(job.request.url);
        if (cached != null && await cached.exists()) {
          // A resume anchor means the sink already holds the head of this
          // file; the cached copy supplies only the missing tail so the
          // byte accounting stays identical to a 206 continuation.
          return await FileDownloadResponse.open(cached, resumeOffset);
        }
      } on Object catch (error) {
        // Cache lookup is best-effort — a corrupt store or an unavailable
        // image worker never blocks the network path.
        log('DownloadManager cache lookup failed: $error');
      }
    }
    final headers = PixivHeaders.image(userAgent: true);
    if (_rt.continueStalls) return _openContinued(job, resumeOffset, headers);
    if (resumeOffset > 0) {
      headers['Range'] = 'bytes=$resumeOffset-';
    }
    return _rt.transport.open(
      job.request.url,
      headers: headers,
      cancelToken: job.cancelToken,
    );
  }

  /// Asks for the file from [resumeOffset]. A sized 206 is continued when
  /// it stalls; any other status goes back to [run] unchanged, so a server
  /// ignoring `Range` (200) or rejecting it (416) keeps its existing
  /// handling.
  Future<DownloadResponse> _openContinued(
    DownloadJob job,
    int resumeOffset,
    Map<String, String> headers,
  ) async {
    final url = job.request.url;
    final pin = ImageRoutePin(resuming: resumeOffset > 0);
    final first = await _openOn(
      pin,
      url,
      headers: {...headers, 'Range': 'bytes=$resumeOffset-'},
      cancelToken: job.cancelToken,
    );
    if (first.statusCode != 206) return first;
    final firstRange = rangeResponseFromDownload(first);
    final range = firstRange.contentRange;
    final total = range?.total;
    if (range == null || total == null || range.start != resumeOffset) {
      // Without the file size, or from another offset, these bytes cannot
      // be continued or appended.
      await firstRange.close().catchError((Object _) {});
      throw ContinuedFetchMismatch(
        'asked bytes=$resumeOffset-, got '
        '${firstRange.headers['content-range']}',
      );
    }
    final fetch = ContinuedFetch(
      open: (start, {ifRange, required cancel, required elsewhere}) =>
          _openRest(
            elsewhere ? ImageRoutePin.awayFrom(pin) : pin,
            url,
            headers,
            start,
            ifRange: ifRange,
            cancel: cancel,
          ),
    );
    return ContinuedDownloadResponse(
      fetch,
      firstRange,
      contentLength: total - resumeOffset,
      cancel: job.cancelToken,
    );
  }

  /// The file from [start] to its end on a new connection, closed through
  /// [cancel].
  Future<RangeResponse> _openRest(
    ImageRoutePin pin,
    Uri url,
    Map<String, String> headers,
    int start, {
    String? ifRange,
    required NetworkCancelSignal cancel,
  }) async {
    final token = DownloadCancelToken();
    unawaited(cancel.whenCancel.then((_) => token.cancel()));
    final response = await _openOn(
      pin,
      url,
      headers: {...headers, 'Range': 'bytes=$start-', 'If-Range': ?ifRange},
      cancelToken: token,
    );
    return rangeResponseFromDownload(response);
  }

  /// Opens one request of a transfer on [pin]'s route, where the transport
  /// routes pixiv's images.
  Future<DownloadResponse> _openOn(
    ImageRoutePin pin,
    Uri url, {
    required Map<String, String> headers,
    required DownloadCancelToken cancelToken,
  }) => switch (_rt.transport) {
    final RoutedDownloadTransport routed => routed.openOn(
      url,
      headers: headers,
      cancelToken: cancelToken,
      pin: pin,
    ),
    final transport => transport.open(
      url,
      headers: headers,
      cancelToken: cancelToken,
    ),
  };

  /// Ends the sink once: preserves written bytes as a [ResumeAnchor] when
  /// [preserve] is set and the sink supports detach (D8), otherwise aborts
  /// and deletes exactly like the legacy path.
  Future<void> _finishOutput(
    DownloadJob job,
    DownloadSink? sink, {
    required bool preserve,
  }) async {
    if (job.cleanupStarted) return;
    job.cleanupStarted = true;
    if (preserve && sink is ResumableDownloadSink) {
      try {
        final anchor = await sink.detach();
        if (anchor != null) {
          job.resumeAnchor = anchor;
          _rt.persist(job);
          return;
        }
      } catch (_) {
        // Detach failure must not mask the original task result; fall
        // through to abort so half-written output is not kept blindly.
      }
    }
    await _discardSink(sink);
  }

  /// A cancel can land while a pause is already keeping the bytes (its
  /// detach in flight); the canceled task must not keep them.
  Future<void> _dropAnchor(DownloadJob job) async {
    final kept = job.resumeAnchor;
    if (kept == null) return;
    job.resumeAnchor = null;
    await drop(job, kept);
  }

  Future<void> _discardSink(DownloadSink? sink) async {
    if (sink == null) return;
    try {
      await sink.abort();
    } catch (_) {
      // Cleanup cannot mask the original failure. The durable owner record
      // remains available for a later platform-level orphan scan.
    }
  }
}
