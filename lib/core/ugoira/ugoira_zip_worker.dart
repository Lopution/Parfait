import 'dart:async';
import 'dart:isolate';

/// Shared persistent isolate host for ugoira GIF encoding.
/// Manages spawn, ready handshake, pending request dispatch, error/exit
/// propagation, and idempotent disposal.
class UgoiraIsolateHost<R> {
  UgoiraIsolateHost({
    required void Function(List<Object>) entryPoint,
    required List<Object> args,
    required Object Function() disposedError,
    required Object Function(Object? message) workerError,
    required Object Function() unexpectedExitError,
    required void Function(Object? message, Map<int, Completer<R>> pending)
    decodeReply,
    bool sendNullOnDispose = false,
  }) : _disposedError = disposedError,
       _workerError = workerError,
       _unexpectedExitError = unexpectedExitError,
       _decodeReply = decodeReply,
       _sendNullOnDispose = sendNullOnDispose {
    _ready.future.ignore();
    _responses.listen(_handleMessage);
    _errors.listen((m) => _fail(_workerError(m), StackTrace.current));
    _exits.listen((_) {
      if (!_disposed) _fail(_unexpectedExitError(), StackTrace.current);
    });
    unawaited(_spawn(entryPoint, args));
  }

  final Object Function() _disposedError;
  final Object Function(Object? message) _workerError;
  final Object Function() _unexpectedExitError;
  final void Function(Object? message, Map<int, Completer<R>> pending)
  _decodeReply;
  final bool _sendNullOnDispose;
  final _responses = ReceivePort();
  final _errors = ReceivePort();
  final _exits = ReceivePort();
  final _ready = Completer<SendPort>();
  SendPort? _port;
  final _pending = <int, Completer<R>>{};
  Isolate? _isolate;
  Object? _terminalError;
  StackTrace? _terminalStack;
  var _nextId = 0;
  var _disposed = false;

  Future<void> _spawn(
    void Function(List<Object>) entryPoint,
    List<Object> args,
  ) async {
    try {
      final isolate = await Isolate.spawn<List<Object>>(
        entryPoint,
        <Object>[_responses.sendPort, ...args],
        onError: _errors.sendPort,
        onExit: _exits.sendPort,
        errorsAreFatal: true,
      );
      if (_disposed) {
        isolate.kill(priority: Isolate.immediate);
        return;
      }
      _isolate = isolate;
    } catch (error, stackTrace) {
      _fail(error, stackTrace);
    }
  }

  Future<R> request(Object Function(int id) buildMessage) async {
    _throwIfClosed();
    final port = await _ready.future;
    _throwIfClosed();
    final id = _nextId++;
    final completer = Completer<R>();
    _pending[id] = completer;
    port.send(buildMessage(id));
    return completer.future;
  }

  void _throwIfClosed() {
    if (_disposed) throw _disposedError();
    if (_terminalError case final error?) {
      Error.throwWithStackTrace(error, _terminalStack!);
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (_sendNullOnDispose) _port?.send(null);
    _isolate?.kill(priority: Isolate.immediate);
    _fail(_disposedError(), StackTrace.current);
  }

  void _handleMessage(Object? message) {
    if (message is SendPort) {
      _port = message;
      if (!_ready.isCompleted) _ready.complete(message);
      return;
    }
    _decodeReply(message, _pending);
  }

  void _fail(Object error, StackTrace stackTrace) {
    if (_terminalError == null) {
      _terminalError = error;
      _terminalStack = stackTrace;
    }
    _port = null;
    _responses.close();
    _errors.close();
    _exits.close();
    if (!_ready.isCompleted) _ready.completeError(error, stackTrace);
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(error, stackTrace);
    }
    _pending.clear();
  }
}
