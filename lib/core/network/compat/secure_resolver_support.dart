import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:parfait_native/parfait_native.dart' as native;

import 'network_contracts.dart';

Future<T> raceResolverCancellation<T>(
  Future<T> operation,
  NetworkCancelSignal? cancelSignal,
) {
  if (cancelSignal == null) return operation;
  return Future.any<T>([
    operation,
    cancelSignal.whenCancel.then<T>(
      (_) => throw const NetworkFailureException(NetworkFailureKind.cancelled),
    ),
  ]);
}

void validateDnsName(String host) {
  if (host.isEmpty ||
      host.endsWith('.') ||
      host != host.toLowerCase() ||
      host.codeUnits.any((value) => value > 0x7f) ||
      InternetAddress.tryParse(host) != null) {
    throw const SecureResolutionException('unsafe DNS name');
  }
}

/// A dart:io client whose connectionFactory steers known endpoint hosts to
/// static IPs while keeping the URI's real hostname (SNI, Host header,
/// certificate chain and hostname verification all unchanged). Pinned by
/// test/tls_sni_behaviour_test.dart: a raw connectionFactory socket skips
/// TLS entirely, so every steered socket MUST be wrapped in
/// `SecureSocket.secure(socket, host: url.host)`.
http.Client staticMappedDohClient(
  Map<String, List<InternetAddress>> overrides,
) {
  final client = HttpClient();
  client.findProxy = (_) => 'DIRECT';
  if (overrides.isNotEmpty) {
    client.connectionFactory = (url, proxyHost, proxyPort) {
      if (url.scheme.toLowerCase() != 'https') {
        throw const SocketException('non-https DoH endpoint rejected');
      }
      final addresses = overrides[url.host];
      if (addresses == null || addresses.isEmpty) {
        if (proxyHost != null || proxyPort != null) {
          throw const SocketException('proxy route rejected');
        }
        return Socket.startConnect(url.host, url.port).then(
          (rawTask) => ConnectionTask.fromSocket<Socket>(
            rawTask.socket.then<Socket>(
              (socket) => SecureSocket.secure(socket, host: url.host),
            ),
            rawTask.cancel,
          ),
        );
      }
      if (proxyHost != null || proxyPort != null) {
        throw const SocketException('proxy route rejected');
      }
      return Socket.startConnect(addresses.first, url.port).then(
        (rawTask) => ConnectionTask.fromSocket<Socket>(
          rawTask.socket.then<Socket>(
            (socket) => SecureSocket.secure(socket, host: url.host),
          ),
          rawTask.cancel,
        ),
      );
    };
  }
  return IOClient(client);
}

bool isPublicNetworkAddress(InternetAddress address) =>
    native.netIsPublicNetworkIp(rawBytes: address.rawAddress);
