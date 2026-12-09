import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;

import 'ugoira_zip.dart';

/// Shared persistent isolate host for ugoira ZIP reading and GIF encoding.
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

/// Persistent, cancellable Dart worker isolate that reads, bounds-inflates,
/// and CRC32-verifies ZIP entries off the Flutter UI isolate, returning frame
/// bytes via [TransferableTypedData] without extra copies.
class UgoiraZipWorker {
  UgoiraZipWorker(this.path)
    : _host = UgoiraIsolateHost<Uint8List>(
        entryPoint: _ugoiraZipWorkerMain,
        args: <Object>[path],
        disposedError: () => StateError('ugoira archive is disposed'),
        workerError: (m) => UgoiraArchiveException('archive worker failed: $m'),
        unexpectedExitError: () =>
            const UgoiraArchiveException('archive worker exited unexpectedly'),
        decodeReply: _decodeReply,
        sendNullOnDispose: true,
      );

  final String path;
  final UgoiraIsolateHost<Uint8List> _host;

  Future<Uint8List> readEntry(UgoiraZipEntry entry) => _host.request(
    (id) => <Object>[
      id,
      entry.dataOffset,
      entry.compressedSize,
      entry.uncompressedSize,
      entry.compressionMethod,
      entry.crc32,
    ],
  );

  Future<void> dispose() => _host.dispose();

  static void _decodeReply(
    Object? message,
    Map<int, Completer<Uint8List>> pending,
  ) {
    if (message is! List || message.length < 2) return;
    final id = message[0];
    if (id is! int) return;
    final completer = pending.remove(id);
    if (completer == null || completer.isCompleted) return;
    if (message[1] == true &&
        message.length >= 3 &&
        message[2] is TransferableTypedData) {
      completer.complete(
        (message[2] as TransferableTypedData).materialize().asUint8List(),
      );
    } else {
      final err = message.length >= 3 ? '${message[2]}' : 'archive read failed';
      completer.completeError(UgoiraArchiveException(err));
    }
  }
}

void _ugoiraZipWorkerMain(List<Object> args) {
  final parentPort = args[0] as SendPort;
  final path = args[1] as String;
  final commands = ReceivePort();
  parentPort.send(commands.sendPort);

  RandomAccessFile? raf;
  commands.listen((raw) {
    if (raw == null) {
      try {
        raf?.closeSync();
      } on Object {
        // Best-effort close on worker shutdown.
      }
      raf = null;
      commands.close();
      return;
    }
    if (raw is! List || raw.length < 6) return;
    final id = raw[0] as int;
    final dataOffset = raw[1] as int;
    final compressedSize = raw[2] as int;
    final uncompressedSize = raw[3] as int;
    final method = raw[4] as int;
    final expectedCrc = raw[5] as int;
    try {
      final file = raf ??= File(path).openSync();
      file.setPositionSync(dataOffset);
      final compressed = file.readSync(compressedSize);
      if (compressed.length != compressedSize) {
        throw const UgoiraArchiveException('archive read was truncated');
      }
      final Uint8List decoded;
      switch (method) {
        case 0:
          decoded = compressed;
        case 8:
          decoded = SafeZipIndex.inflateCapped(compressed, uncompressedSize);
        default:
          throw const UgoiraArchiveException('compression method rejected');
      }
      if (decoded.length != uncompressedSize) {
        throw const UgoiraArchiveException(
          'entry size does not match metadata',
        );
      }
      if (getCrc32(decoded) != expectedCrc) {
        throw const UgoiraArchiveException('entry CRC mismatch');
      }
      parentPort.send(<Object>[
        id,
        true,
        TransferableTypedData.fromList([decoded]),
      ]);
    } on UgoiraArchiveException catch (error) {
      parentPort.send(<Object>[id, false, error.message]);
    } catch (error) {
      parentPort.send(<Object>[
        id,
        false,
        'frame decompression failed: $error',
      ]);
    }
  });
}
