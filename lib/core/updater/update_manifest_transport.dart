import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'update_manifest.dart';
import 'update_mirror.dart';

abstract interface class UpdateManifestTransport {
  Future<UpdateHttpResponse> fetch(Uri uri);
}

/// Optional transport extension supporting proxy prefixes and per-call
/// timeouts (used by auto failover and latency probing).
abstract interface class UpdateProxyManifestTransport
    implements UpdateManifestTransport {
  Future<UpdateHttpResponse> fetchWithOptions(
    Uri uri, {
    String? proxyPrefix,
    Duration timeout = const Duration(seconds: 20),
  });
}

class UpdateHttpResponse {
  const UpdateHttpResponse({
    required this.statusCode,
    required this.body,
    this.headers = const <String, String>{},
  });

  final int statusCode;
  final List<int> body;
  final Map<String, String> headers;
}

/// Production manifest transport. Redirects are manually bounded and every
/// hop stays on the release host allowlist (or the exact configured mirror
/// prefix wrapping a release host); it never follows arbitrary URLs.
class HttpUpdateManifestTransport implements UpdateProxyManifestTransport {
  HttpUpdateManifestTransport({
    HttpClient? client,
    Set<String> Function()? blockedHostsProvider,
  }) : _client = client ?? HttpClient(),
       _ownsClient = client == null,
       _blockedHostsProvider = blockedHostsProvider;

  final HttpClient _client;
  final bool _ownsClient;
  final Set<String> Function()? _blockedHostsProvider;

  @override
  Future<UpdateHttpResponse> fetch(Uri uri) => fetchWithOptions(uri);

  @override
  Future<UpdateHttpResponse> fetchWithOptions(
    Uri uri, {
    String? proxyPrefix,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final normalizedPrefix = proxyPrefix == null || proxyPrefix.isEmpty
        ? null
        : UpdateMirror.normalizePrefix(proxyPrefix);
    if (proxyPrefix != null &&
        proxyPrefix.isNotEmpty &&
        normalizedPrefix == null) {
      throw const UpdateTransportException('url_rejected');
    }
    var current = UpdateMirror.wrap(uri, normalizedPrefix);
    for (var hop = 0; hop <= 4; hop++) {
      _validateUri(current, proxyPrefix: normalizedPrefix);
      final request = await _client.getUrl(current).timeout(timeout);
      request
        ..followRedirects = false
        ..maxRedirects = 0
        ..headers.set(HttpHeaders.acceptHeader, 'application/json');
      final HttpClientResponse response;
      try {
        response = await request.close().timeout(timeout);
      } on TimeoutException {
        request.abort();
        rethrow;
      }
      if (response.statusCode >= 300 && response.statusCode < 400) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>();
        if (location == null || hop == 4) {
          throw const UpdateTransportException('redirect_rejected');
        }
        current = current.resolve(location);
        continue;
      }
      final List<int> body;
      try {
        body = await _readBounded(
          response,
          _responseLimit(uri),
        ).timeout(timeout);
      } on TimeoutException {
        request.abort();
        rethrow;
      }
      final headers = <String, String>{};
      response.headers.forEach((name, values) {
        headers[name] = values.join(',');
      });
      return UpdateHttpResponse(
        statusCode: response.statusCode,
        body: body,
        headers: headers,
      );
    }
    throw const UpdateTransportException('redirect_rejected');
  }

  Future<List<int>> _readBounded(
    HttpClientResponse response,
    int maximum,
  ) async {
    final builder = BytesBuilder(copy: false);
    var total = 0;
    try {
      await for (final chunk in response) {
        total += chunk.length;
        if (total > maximum) {
          throw const UpdateTransportException('response_oversize');
        }
        builder.add(chunk);
      }
    } catch (error, stackTrace) {
      try {
        await response.drain<void>();
      } on Object {
        // Preserve the bounded-read failure; the socket is already closing.
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
    return builder.takeBytes();
  }

  int _responseLimit(Uri uri) => uri.path.toLowerCase().endsWith('.sig')
      ? updateSignatureMaxBytes
      : updateManifestMaxBytes;

  void _validateUri(Uri uri, {String? proxyPrefix}) {
    final blocked = _blockedHostsProvider?.call();
    if (blocked != null && blocked.contains(uri.host.toLowerCase())) {
      throw const UpdateTransportException('local_network_blocked');
    }
    if (!UpdateMirror.isAllowedManifestUri(uri, proxyPrefix: proxyPrefix)) {
      throw const UpdateTransportException('url_rejected');
    }
  }

  Future<void> dispose() async {
    if (_ownsClient) _client.close(force: true);
  }
}

class UpdateTransportException implements Exception {
  const UpdateTransportException(this.code, {this.statusCode});

  final String code;
  final int? statusCode;

  @override
  String toString() => 'UpdateTransportException($code)';
}
