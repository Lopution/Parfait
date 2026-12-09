import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:parfait_native/parfait_native.dart' as native;

import 'network_contracts.dart';

typedef ContentRange = ({int start, int end, int? total});

ContentRange? parseContentRange(String? value) {
  if (value == null) return null;
  final parsed = native.netParseContentRange(value: value);
  return parsed == null
      ? null
      : (start: parsed.start, end: parsed.end, total: parsed.total);
}

class RangeResponse {
  RangeResponse({
    required this.statusCode,
    required this.headers,
    required this.body,
    required this.close,
  });

  factory RangeResponse.fromHttp(http.StreamedResponse response) =>
      RangeResponse(
        statusCode: response.statusCode,
        headers: response.headers,
        body: response.stream,
        close: () async {
          try {
            await response.stream.listen(null).cancel();
          } on StateError {
            // Already listened to: its subscriber tears it down.
          }
        },
      );

  final int statusCode;
  final Map<String, String> headers;
  final Stream<List<int>> body;
  final Future<void> Function() close;

  ContentRange? get contentRange => parseContentRange(headers['content-range']);
}

typedef ContinuationOpen =
    Future<RangeResponse> Function(
      int start, {
      String? ifRange,
      required NetworkCancelSignal cancel,
      required bool elsewhere,
    });

class ContinuedFetchMismatch implements Exception {
  const ContinuedFetchMismatch(this.message);
  final String message;

  @override
  String toString() => 'ContinuedFetchMismatch: $message';
}

class ContinuedFetchCancelled implements Exception {
  const ContinuedFetchCancelled();

  @override
  String toString() => 'ContinuedFetchCancelled';
}

/// Fetches the rest of a file on one connection at a time (`NET-15`, `NET-16`),
/// backed by Rust's `parfait-net::policy::ContinuedFetchTracker`.
class ContinuedFetch {
  ContinuedFetch({
    required ContinuationOpen open,
    this.stallAfter = ImageStall.body,
    this.maxContinuations = defaultContinuations,
    DateTime Function()? clock,
  }) : assert(maxContinuations >= 0),
       _open = open,
       _clock = clock ?? DateTime.now;

  static const defaultContinuations = 4;
  static const _tick = Duration(milliseconds: 500);

  final ContinuationOpen _open;
  final DateTime Function() _clock;
  final Duration stallAfter;
  final int maxContinuations;

  late final StreamController<List<int>> _output;
  native.NativeContinuedFetchTracker? _tracker;
  RangeResponse? _first;
  _Connection? _live;
  var _paused = false;
  var _closed = false;
  var _started = false;
  Timer? _ticker;

  int get _nowMs => _clock().millisecondsSinceEpoch;

  Stream<List<int>> continueFrom(
    RangeResponse first, {
    NetworkCancelSignal? cancel,
  }) {
    assert(!_started, 'ContinuedFetch serves one transfer');
    _started = true;
    try {
      _tracker = native.policyContinuedTrackerNew(
        statusCode: first.statusCode,
        contentRange: first.headers['content-range'],
        etag: first.headers['etag'],
        stallAfterMs: stallAfter.inMilliseconds,
        headersStallMs: ImageStall.headers.inMilliseconds,
        maxContinuations: maxContinuations,
        nowMs: _nowMs,
      );
    } on native.PolicyFfiError {
      throw ArgumentError.value(first.statusCode, 'first', 'not a sized 206');
    }
    _first = first;
    _output = StreamController<List<int>>(
      onListen: _start,
      onPause: () => _setPaused(true),
      onResume: () => _setPaused(false),
      onCancel: _shutdown,
    );
    unawaited(cancel?.whenCancel.then((_) => close()));
    return _output.stream;
  }

  void close() {
    if (!_started || _closed) return;
    _fail(const ContinuedFetchCancelled());
  }

  void _start() {
    if (_closed) return;
    _ticker = Timer.periodic(_tick, (_) {
      if (!_closed &&
          _tracker != null &&
          native.policyContinuedTrackerIsStalled(
            tracker: _tracker!,
            nowMs: _nowMs,
          )) {
        _continueAfter(const _Stalled());
      }
    });
    _attach(_live = _Connection(), _first!);
    _first = null;
  }

  void _attach(_Connection connection, RangeResponse response) {
    final tracker = _tracker;
    if (tracker == null || _closed) return;
    connection.response = response;
    native.policyContinuedTrackerMarkAttached(tracker: tracker, nowMs: _nowMs);
    connection.subscription = response.body.listen(
      (chunk) {
        if (connection != _live || _closed || _tracker == null) return;
        final res = native.policyContinuedTrackerOnChunk(
          tracker: _tracker!,
          len: chunk.length,
          nowMs: _nowMs,
        );
        if (res.decision == native.ContinuedChunkDecisionDto.mismatch) {
          _fail(ContinuedFetchMismatch(res.message ?? 'response overshoot'));
          return;
        }
        _output.add(chunk);
      },
      onError: (Object error, StackTrace stack) {
        if (connection == _live) _continueAfter(error, stack);
      },
      onDone: () {
        if (connection != _live || _closed || _tracker == null) return;
        if (native.policyContinuedTrackerOnEof(tracker: _tracker!)) {
          unawaited(_output.close());
          _shutdown();
        } else {
          _continueAfter(
            const NetworkFailureException(NetworkFailureKind.reset),
          );
        }
      },
      cancelOnError: true,
    );
    if (_paused) connection.subscription!.pause();
  }

  void _continueAfter(Object error, [StackTrace? stack]) {
    if (_closed || _tracker == null) return;
    final plan = native.policyContinuedTrackerPlanContinuation(
      tracker: _tracker!,
      nowMs: _nowMs,
    );
    if (plan.exhausted) {
      _fail(
        error is _WholeFile ? ContinuedFetchMismatch(error.message) : error,
        stack,
      );
      return;
    }
    unawaited(_live!.abort());
    final conn = _live = _Connection();
    unawaited(
      _open(
        plan.startByte,
        ifRange: plan.ifRange,
        cancel: conn.cancel,
        elsewhere: plan.elsewhere,
      ).then(
        (response) {
          if (conn != _live || _closed || _tracker == null) {
            unawaited(_closeQuietly(response));
            return;
          }
          conn.response = response;
          final d = native.policyContinuedTrackerOnResponse(
            tracker: _tracker!,
            statusCode: response.statusCode,
            contentRange: response.headers['content-range'],
          );
          switch (d.kind) {
            case native.ContinuedResponseDecisionKindDto.accept:
              _attach(conn, response);
            case native.ContinuedResponseDecisionKindDto.retryElsewhere:
              _continueAfter(_WholeFile(d.message ?? 'got whole file'));
            case native.ContinuedResponseDecisionKindDto.mismatch:
              _fail(ContinuedFetchMismatch(d.message ?? 'mismatch'));
          }
        },
        onError: (Object e, StackTrace st) {
          if (conn == _live) _continueAfter(e, st);
        },
      ),
    );
  }

  void _setPaused(bool paused) {
    _paused = paused;
    if (_tracker != null && !_closed) {
      native.policyContinuedTrackerSetPaused(
        tracker: _tracker!,
        paused: paused,
        nowMs: _nowMs,
      );
    }
    if (paused) {
      _live?.subscription?.pause();
    } else {
      _live?.subscription?.resume();
    }
  }

  void _fail(Object error, [StackTrace? stack]) {
    if (_closed) return;
    _output.addError(error, stack);
    unawaited(_output.close());
    _shutdown();
  }

  void _shutdown() {
    if (_closed) return;
    _closed = true;
    _ticker?.cancel();
    final tracker = _tracker;
    _tracker = null;
    if (tracker != null) {
      native.policyContinuedTrackerClose(tracker: tracker);
      tracker.dispose();
    }
    final live = _live;
    _live = null;
    if (live != null) unawaited(live.abort());
    final first = _first;
    _first = null;
    if (first != null) unawaited(_closeQuietly(first));
  }
}

Future<void> _closeQuietly(RangeResponse response) async {
  try {
    await response.close();
  } on Object {
    // Torn down mid-transfer; ignore close errors.
  }
}

class _Stalled implements Exception {
  const _Stalled();
}

class _WholeFile implements Exception {
  const _WholeFile(this.message);
  final String message;
}

class _ConnectionCancel implements NetworkCancelSignal {
  final _completer = Completer<void>();
  @override
  bool get isCancelled => _completer.isCompleted;
  @override
  Future<void> get whenCancel => _completer.future;
  void cancel() {
    if (!_completer.isCompleted) _completer.complete();
  }
}

class _Connection {
  final cancel = _ConnectionCancel();
  RangeResponse? response;
  StreamSubscription<List<int>>? subscription;

  Future<void> abort() async {
    cancel.cancel();
    subscription?.cancel().ignore();
    if (response case final r?) await _closeQuietly(r);
  }
}
