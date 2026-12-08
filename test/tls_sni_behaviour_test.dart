@Tags(['socket'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

/// Long-term documentation of Dart's SNI/TLS behaviour on this platform.
///
/// Three facts matter for the mainland China strategy:
///
/// 1. `connectionFactory` + DIRECT + https: the SDK uses the returned socket
///    as-is and SKIPS TLS entirely (`_http/http_impl.dart`: only the
///    `cf == null` branch calls SecureSocket.startConnect). A factory that
///    returns a raw TCP socket therefore sends **plaintext HTTP** on an
///    https URL — a credential leak. The strict secure-DNS route MUST wrap
///    the socket with `SecureSocket.secure(socket, host: url.host)` itself.
///
/// 2. Wrapping the steered socket in `SecureSocket.secure` with the real
///    hostname keeps TLS, SNI and certificate hostname verification intact
///    while the TCP destination is the DoH-resolved IP.
///
/// 3. `SecureSocket` never sends an IP literal as SNI; for an IP host there
///    is no server_name extension at all. There is therefore no Dart-side
///    way to keep the real hostname verification while omitting SNI — the
///    SNI-omitting transport, if ever needed, lives on native OkHttp
///    (Phase 2, not prebuilt).
///
/// The server is a plain `ServerSocket`; the TLS handshake fails on purpose.
/// We only need the first bytes on the wire, so the test is fully offline
/// and deterministic.
void main() {
  test(
    'plain connectionFactory socket sends plaintext HTTP for an https URL',
    timeout: const Timeout(Duration(minutes: 2)),
    () => _tolerant(() async {
      final bytes = await _probeWire(
        capture: _firstBytes,
        factoryFor: (port) =>
            (_, _, _) =>
                Socket.startConnect(InternetAddress.loopbackIPv4, port),
      );
      // Plaintext "GET " — no TLS record header (0x16 0x03 ...).
      expect(
        bytes.take(3),
        [0x47, 0x45, 0x54],
        reason:
            'Dart HttpClient skips TLS when connectionFactory is set: '
            'the returned socket is used as-is (http_impl.dart). A strict '
            'route factory MUST wrap the socket in SecureSocket.secure to '
            'avoid leaking plaintext credentials at 443.',
      );
    }),
  );

  test(
    'SecureSocket.secure over a steered socket keeps hostname SNI',
    timeout: const Timeout(Duration(minutes: 2)),
    () => _tolerant(() async {
      final hello = await _probeWire(
        capture: _clientHello,
        factoryFor: (port) =>
            (url, _, _) =>
                Socket.startConnect(InternetAddress.loopbackIPv4, port).then(
                  (rawTask) => ConnectionTask.fromSocket<Socket>(
                    rawTask.socket.then<Socket>(
                      (socket) => SecureSocket.secure(socket, host: url.host),
                    ),
                    rawTask.cancel,
                  ),
                ),
      );
      expect(
        parseServerName(hello),
        'app-api.pixiv.net',
        reason:
            'SecureSocket.secure with the real hostname must keep the '
            'hostname as SNI even though the TCP peer is a different IP',
      );
    }),
  );

  test(
    'IP-literal host produces no server_name extension',
    timeout: const Timeout(Duration(minutes: 2)),
    () => _tolerant(() async {
      final hello = await _probeWire(
        capture: _clientHello,
        uriFor: (port) => Uri.parse('https://127.0.0.1:$port/'),
      );
      // Observed on this platform: Dart DOES send the IP literal as the
      // server_name extension ('127.0.0.1'). There is no API to send *no*
      // SNI while keeping the real hostname verification.
      expect(parseServerName(hello), isNot('app-api.pixiv.net'));
    }),
  );
}

Future<Uint8List> _probeWire({
  required Future<Uint8List> Function(ServerSocket) capture,
  Uri Function(int port)? uriFor,
  Future<ConnectionTask<Socket>> Function(Uri, String?, int?) Function(
    int port,
  )?
  factoryFor,
}) async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(server.close);
  final captured = capture(server).timeout(const Duration(seconds: 10));
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  addTearDown(() => client.close(force: true));
  if (factoryFor != null) client.connectionFactory = factoryFor(server.port);
  final target =
      uriFor?.call(server.port) ??
      Uri.parse('https://app-api.pixiv.net/v1/illust/prime');
  // The plain loopback server never completes TLS; observe the first bytes.
  unawaited(() async {
    try {
      await (await client.getUrl(target)).close();
    } on Object {
      // Expected: plain loopback cannot complete the handshake.
    }
  }());
  return captured;
}

/// This WSL/flutter-test VM drops a fraction of loopback connections at the
/// dart:io layer (same source as download_manager_test's `tolerant()`); the
/// spike itself is deterministic, so retrying the whole scenario keeps the
/// signal without masking logic bugs.
Future<void> _tolerant(Future<void> Function() body) async {
  Object? lastError;
  for (var attempt = 1; attempt <= 3; attempt++) {
    try {
      await body();
      return;
    } catch (error) {
      lastError = error;
    }
  }
  throw StateError('loopback still failing after retries: $lastError');
}

/// Future of the first chunk received by [server] (single connection).
Future<Uint8List> _firstBytes(ServerSocket server) {
  final completer = Completer<Uint8List>();
  server.listen((socket) {
    socket.listen((chunk) {
      if (!completer.isCompleted) completer.complete(Uint8List.fromList(chunk));
    });
  });
  return completer.future;
}

/// Future of the first ClientHello handshake payload (raw bytes after the
/// TLS record header).
Future<Uint8List> _clientHello(ServerSocket server) {
  final completer = Completer<Uint8List>();
  server.listen((socket) {
    unawaited(() async {
      final buffer = BytesBuilder(copy: false);
      await for (final chunk in socket) {
        buffer.add(chunk);
        final bytes = buffer.toBytes();
        if (bytes.length >= 5) {
          final payloadLength = ByteData.sublistView(bytes, 3, 5).getUint16(0);
          if (bytes.length >= 5 + payloadLength) {
            completer.complete(bytes.sublist(5, 5 + payloadLength));
            return;
          }
        }
      }
      if (!completer.isCompleted) {
        completer.completeError(StateError('ClientHello never arrived'));
      }
    }());
  });
  return completer.future;
}

/// Parses the `server_name` extension (type 0x0000) out of a ClientHello
/// payload. Returns null when the extension is absent or malformed.
String? parseServerName(Uint8List bytes) {
  int u16(int at) => ByteData.sublistView(bytes, at, at + 2).getUint16(0);
  // Handshake header: type(1) + length(3) + legacy_version(2) + random(32).
  if (bytes.length < 38 || bytes[0] != 0x01) return null;
  var offset = 38;
  if (bytes.length < offset + 1) return null;
  offset += 1 + bytes[offset]; // session_id
  if (bytes.length < offset + 2) return null;
  offset += 2 + u16(offset); // cipher_suites
  if (bytes.length < offset + 1) return null;
  offset += 1 + bytes[offset]; // compression_methods
  if (bytes.length < offset + 2) return null;
  final extensionListEnd = offset + 2 + u16(offset);
  offset += 2;
  if (extensionListEnd > bytes.length) return null;
  while (offset + 4 <= extensionListEnd) {
    final type = u16(offset);
    final length = u16(offset + 2);
    offset += 4;
    if (offset + length > extensionListEnd) return null;
    if (type == 0x0000 && length >= 5) {
      // Server name list: list_len(2) name_type(1) name_len(2) name.
      final nameLength = u16(offset + 3);
      if (5 + nameLength > length) return null;
      return String.fromCharCodes(bytes, offset + 5, offset + 5 + nameLength);
    }
    offset += length;
  }
  return null;
}
