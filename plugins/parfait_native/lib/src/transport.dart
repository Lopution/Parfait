import 'dart:async';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

import 'parfait_native.dart';
import 'rust/api/transport.dart';

/// Live transport initialization gate for Parfait's native `parfait-net` stack.
///
/// Kept separate from [ParfaitNative.isInitialized] so unit/widget tests can
/// load synchronous `parfait-core` FFI codecs without accidentally enabling
/// live outbound sockets (`RhttpClientFactory.create` checks [isLiveEnabled]).
abstract final class ParfaitTransport {
  static bool _liveEnabled = false;

  /// Whether [init] has completed in the current isolate.
  static bool get isLiveEnabled => _liveEnabled;

  /// Initializes [ParfaitNative] and enables live native transport clients.
  static Future<void> init({ExternalLibrary? externalLibrary}) async {
    await ParfaitNative.init(externalLibrary: externalLibrary);
    _liveEnabled = true;
  }
}

/// HTTP wire protocol negotiation mode (`NET-05`).
enum TransportHttpVersion {
  /// Strictly HTTP/1.1 (dedicated connection per transfer for images/downloads).
  http1Only,

  /// ALPN negotiate HTTP/2 or HTTP/1.1 (API/OAuth/web/DoH).
  negotiate,

  /// Force HTTP/2 prior knowledge (diagnostics/tests).
  http2PriorKnowledge,
}

/// TLS ClientHello presentation (`NET-01`, `NET-07`).
enum TransportTlsMode {
  /// Plaintext SNI matching the canonical request host.
  realSni,

  /// Encrypted ClientHello (outer SNI from ECHConfigList, inner = canonical host).
  ech,

  /// Empty SNI (origin hosts only); certificate chain and hostname still verify.
  noSni,
}

/// Connect and optional total request budgets for a native transport client.
@immutable
class TransportTimeoutConfig {
  const TransportTimeoutConfig({this.connectTimeout, this.timeout});

  final Duration? connectTimeout;

  /// Total request budget (headers + body). Leave `null` for streaming exits.
  final Duration? timeout;

  @override
  bool operator ==(Object other) =>
      other is TransportTimeoutConfig &&
      other.connectTimeout == connectTimeout &&
      other.timeout == timeout;

  @override
  int get hashCode => Object.hash(connectTimeout, timeout);
}

/// Immutable configuration for a pooled [ParfaitTransportClient].
///
/// Certificate verification against bundled Mozilla WebPKI roots is always on
/// (`RHTTP-07`) and redirects are never followed automatically (`NET-02`).
@immutable
class TransportClientConfig {
  const TransportClientConfig({
    this.httpVersion = TransportHttpVersion.negotiate,
    this.tlsMode = TransportTlsMode.realSni,
    this.echConfigList,
    this.dnsOverrides = const {},
    this.timeouts = const TransportTimeoutConfig(),
  });

  final TransportHttpVersion httpVersion;
  final TransportTlsMode tlsMode;
  final Uint8List? echConfigList;
  final Map<String, List<String>> dnsOverrides;
  final TransportTimeoutConfig timeouts;

  /// Every native client verifies the certificate chain and hostname against
  /// bundled WebPKI roots; opting out is structurally impossible (`RHTTP-07`).
  bool get verifyCertificates => true;

  /// Redirects are never followed by the transport (`NET-02`).
  bool get followRedirects => false;

  /// Converts this config into its FRB DTO, validating invariants upfront.
  TransportClientConfigDto toDto() {
    if (tlsMode == TransportTlsMode.ech &&
        (echConfigList == null || echConfigList!.isEmpty)) {
      throw ArgumentError('ECH mode requires a non-empty echConfigList');
    }
    if (timeouts.connectTimeout case final d? when d.isNegative) {
      throw ArgumentError.value(d, 'connectTimeout', 'must be non-negative');
    }
    if (timeouts.timeout case final d? when d.isNegative) {
      throw ArgumentError.value(d, 'timeout', 'must be non-negative');
    }
    return TransportClientConfigDto(
      httpVersion: switch (httpVersion) {
        TransportHttpVersion.http1Only => TransportHttpVersionDto.http1Only,
        TransportHttpVersion.negotiate => TransportHttpVersionDto.negotiate,
        TransportHttpVersion.http2PriorKnowledge =>
          TransportHttpVersionDto.http2PriorKnowledge,
      },
      tlsMode: switch (tlsMode) {
        TransportTlsMode.realSni => TransportTlsModeDto.realSni,
        TransportTlsMode.ech => TransportTlsModeDto.ech,
        TransportTlsMode.noSni => TransportTlsModeDto.noSni,
      },
      echConfigList: tlsMode == TransportTlsMode.ech ? echConfigList : null,
      dnsOverrides: [
        for (final entry in dnsOverrides.entries)
          TransportDnsOverrideDto(host: entry.key, addresses: entry.value),
      ],
      connectTimeoutMs: timeouts.connectTimeout?.inMilliseconds,
      timeoutMs: timeouts.timeout?.inMilliseconds,
    );
  }
}

/// Cooperative cancellation token shared with one native transport request.
class TransportCancelToken {
  bool _cancelled = false;
  void Function()? _onCancel;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final callback = _onCancel;
    _onCancel = null;
    callback?.call();
  }

  void _bind(void Function() onCancel) {
    if (_cancelled) {
      onCancel();
      return;
    }
    _onCancel = onCancel;
  }

  void _unbind() {
    _onCancel = null;
  }
}

/// Buffered HTTP response returned by [ParfaitTransportClient.requestBytes].
@immutable
class TransportResponse {
  const TransportResponse({
    required this.statusCode,
    required this.headers,
    required this.body,
  });

  final int statusCode;
  final List<(String, String)> headers;
  final Uint8List body;

  Map<String, String> get headerMap => _foldHeaders(headers);
}

/// Streaming HTTP response returned by [ParfaitTransportClient.requestStream].
@immutable
class TransportStreamResponse {
  const TransportStreamResponse({
    required this.statusCode,
    required this.headers,
    required this.body,
  });

  final int statusCode;
  final List<(String, String)> headers;
  final Stream<Uint8List> body;

  Map<String, String> get headerMap => _foldHeaders(headers);
}

/// Base class for structured transport failures from `parfait-net`.
///
/// Messages never include request URLs, headers, or credential material
/// (`NET-13`, `ERR-06`).
sealed class TransportException implements Exception {
  const TransportException(this.message);

  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// Structural TLS certificate chain or hostname verification failure (`NET-07`).
final class TransportInvalidCertificateException extends TransportException {
  const TransportInvalidCertificateException(super.message);
}

/// Connect or total request timeout expired.
final class TransportTimeoutException extends TransportException {
  const TransportTimeoutException([super.message = 'request timed out']);
}

/// Request cancelled cooperatively via [TransportCancelToken] or client close.
final class TransportCancelException extends TransportException {
  const TransportCancelException([super.message = 'request cancelled']);
}

/// Socket/DNS/TLS-reset/transport-IO failure.
final class TransportConnectionException extends TransportException {
  const TransportConnectionException(super.message);
}

/// Malformed request URI/method/headers or HTTP framing/gzip error.
final class TransportProtocolException extends TransportException {
  const TransportProtocolException(super.message);
}

/// Request attempted after the client was disposed.
final class TransportClientDisposedException extends TransportException {
  const TransportClientDisposedException([
    super.message = 'transport client disposed',
  ]);
}

/// Fallback transport error kind.
final class TransportUnknownException extends TransportException {
  const TransportUnknownException(super.message);
}

/// Maps an FRB error kind + message onto the sealed [TransportException] tree.
TransportException transportExceptionFromKind(
  TransportErrorKindDto kind,
  String message,
) => switch (kind) {
  TransportErrorKindDto.invalidCertificate =>
    TransportInvalidCertificateException(message),
  TransportErrorKindDto.timeout => TransportTimeoutException(message),
  TransportErrorKindDto.cancel => TransportCancelException(message),
  TransportErrorKindDto.connection => TransportConnectionException(message),
  TransportErrorKindDto.protocol => TransportProtocolException(message),
  TransportErrorKindDto.clientDisposed => TransportClientDisposedException(
    message,
  ),
  TransportErrorKindDto.other => TransportUnknownException(message),
};

/// `package:http` [http.ClientException] carrying the structured
/// [TransportException] so classifiers never guess from error strings.
class TransportWrappedClientException extends http.ClientException {
  TransportWrappedClientException(
    super.message,
    super.uri,
    this.transportException,
  );

  final TransportException transportException;

  @override
  String toString() => transportException.toString();
}

/// `package:http` [http.RequestAbortedException] carrying the structured
/// cancellation [TransportException].
class TransportWrappedRequestAbortedException
    extends http.RequestAbortedException {
  TransportWrappedRequestAbortedException(super.uri, this.transportException);

  final TransportException transportException;

  @override
  String toString() => transportException.toString();
}

/// Pooled native HTTP/TLS client backed by `parfait-net`.
abstract interface class ParfaitTransportClient {
  /// Synchronously constructs a pooled native client for [config].
  factory ParfaitTransportClient.createSync({
    TransportClientConfig config = const TransportClientConfig(),
  }) => _FfiTransportClient.createSync(config);

  bool get isDisposed;

  /// Sends a request and buffers the decoded response body in one FFI call.
  Future<TransportResponse> requestBytes({
    required String method,
    required String url,
    Map<String, String> headers = const {},
    Uint8List? body,
    TransportCancelToken? cancelToken,
  });

  /// Sends a request, resolves once headers arrive, and streams decoded chunks.
  Future<TransportStreamResponse> requestStream({
    required String method,
    required String url,
    Map<String, String> headers = const {},
    Uint8List? body,
    TransportCancelToken? cancelToken,
  });

  /// Marks the client disposed and optionally cancels in-flight requests.
  void dispose({bool cancelRunningRequests = true});
}

final class _FfiTransportClient implements ParfaitTransportClient {
  _FfiTransportClient._(this._native);

  factory _FfiTransportClient.createSync(TransportClientConfig config) {
    final dto = config.toDto();
    try {
      return _FfiTransportClient._(transportClientCreateSync(config: dto));
    } on TransportFfiError catch (e, st) {
      Error.throwWithStackTrace(
        transportExceptionFromKind(e.kind, e.message),
        st,
      );
    }
  }

  final NativeTransportClient _native;
  bool _disposed = false;

  @override
  bool get isDisposed => _disposed;

  @override
  Future<TransportResponse> requestBytes({
    required String method,
    required String url,
    Map<String, String> headers = const {},
    Uint8List? body,
    TransportCancelToken? cancelToken,
  }) async {
    if (_disposed) {
      throw const TransportClientDisposedException();
    }
    if (cancelToken?.isCancelled ?? false) {
      throw const TransportCancelException();
    }
    final nativeToken = transportCancelTokenNew();
    var cleanedUp = false;
    void cleanup() {
      if (cleanedUp) return;
      cleanedUp = true;
      cancelToken?._unbind();
      nativeToken.dispose();
    }

    cancelToken?._bind(() {
      if (!cleanedUp) {
        transportCancelTokenCancel(token: nativeToken);
      }
    });

    try {
      final resp = await transportRequestBytes(
        client: _native,
        request: _buildRequestDto(
          method: method,
          url: url,
          headers: headers,
          body: body,
        ),
        cancelToken: nativeToken,
      );
      return TransportResponse(
        statusCode: resp.statusCode,
        headers: [for (final h in resp.headers) (h.name, h.value)],
        body: resp.body,
      );
    } on TransportFfiError catch (e, st) {
      Error.throwWithStackTrace(
        transportExceptionFromKind(e.kind, e.message),
        st,
      );
    } finally {
      cleanup();
    }
  }

  @override
  Future<TransportStreamResponse> requestStream({
    required String method,
    required String url,
    Map<String, String> headers = const {},
    Uint8List? body,
    TransportCancelToken? cancelToken,
  }) {
    if (_disposed) {
      return Future<TransportStreamResponse>.error(
        const TransportClientDisposedException(),
      );
    }
    if (cancelToken?.isCancelled ?? false) {
      return Future<TransportStreamResponse>.error(
        const TransportCancelException(),
      );
    }

    final nativeToken = transportCancelTokenNew();
    var cleanedUp = false;
    var bodyCancelled = false;

    void cancelNative() {
      if (!cleanedUp) {
        transportCancelTokenCancel(token: nativeToken);
      }
    }

    void cleanup() {
      if (cleanedUp) return;
      cleanedUp = true;
      cancelToken?._unbind();
      nativeToken.dispose();
    }

    cancelToken?._bind(cancelNative);

    final rawStream = transportRequestStream(
      client: _native,
      request: _buildRequestDto(
        method: method,
        url: url,
        headers: headers,
        body: body,
      ),
      cancelToken: nativeToken,
    );

    final headCompleter = Completer<TransportStreamResponse>();
    late final StreamSubscription<TransportStreamEventDto> rawSub;
    late final StreamController<Uint8List> bodyController;

    bodyController = StreamController<Uint8List>(
      onPause: () => rawSub.pause(),
      onResume: () => rawSub.resume(),
      onCancel: () {
        // Non-blocking cancel: wake tokio::select! immediately and drop any
        // late chunks/errors from the unwinding Rust stream (NET-18).
        bodyCancelled = true;
        cancelNative();
        unawaited(rawSub.cancel().whenComplete(cleanup));
      },
    );

    void failStream(Object error, [StackTrace? st]) {
      if (!headCompleter.isCompleted) {
        headCompleter.completeError(error, st);
        if (!bodyController.isClosed) {
          unawaited(bodyController.close());
        }
        return;
      }
      if (!bodyCancelled && !bodyController.isClosed) {
        bodyController.addError(error, st);
        unawaited(bodyController.close());
      }
    }

    rawSub = rawStream.listen(
      (event) {
        switch (event.kind) {
          case TransportStreamEventKindDto.head:
            if (!headCompleter.isCompleted) {
              headCompleter.complete(
                TransportStreamResponse(
                  statusCode: event.statusCode ?? 0,
                  headers: [
                    for (final h in event.headers ?? const [])
                      (h.name, h.value),
                  ],
                  body: bodyController.stream,
                ),
              );
            }
          case TransportStreamEventKindDto.chunk:
            final chunk = event.chunk;
            if (chunk != null && !bodyCancelled && !bodyController.isClosed) {
              bodyController.add(chunk);
            }
          case TransportStreamEventKindDto.error:
            final mapped = transportExceptionFromKind(
              event.errorKind ?? TransportErrorKindDto.other,
              event.errorMessage ?? 'transport stream failed',
            );
            failStream(mapped);
        }
      },
      onError: (Object error, StackTrace st) {
        final mapped = error is TransportFfiError
            ? transportExceptionFromKind(error.kind, error.message)
            : TransportUnknownException('$error');
        failStream(mapped, st);
      },
      onDone: () {
        cleanup();
        if (!headCompleter.isCompleted) {
          headCompleter.completeError(
            const TransportConnectionException(
              'stream closed before response headers',
            ),
          );
        }
        if (!bodyController.isClosed) {
          unawaited(bodyController.close());
        }
      },
    );

    return headCompleter.future;
  }

  @override
  void dispose({bool cancelRunningRequests = true}) {
    if (_disposed) return;
    _disposed = true;
    transportClientDisposeSync(
      client: _native,
      cancelRunning: cancelRunningRequests,
    );
    _native.dispose();
  }
}

/// `package:http` [http.BaseClient] adapter over [ParfaitTransportClient].
///
/// When [buffered] is `true`, requests use [ParfaitTransportClient.requestBytes]
/// so JSON/API/OAuth/DoH bodies cross FFI in one hop (`NET-05`). When `false`,
/// responses stream chunks incrementally for images and downloads.
class ParfaitHttpClient extends http.BaseClient {
  ParfaitHttpClient.of(this.client, {this.buffered = false});

  factory ParfaitHttpClient.createSync({
    TransportClientConfig config = const TransportClientConfig(),
    bool buffered = false,
  }) => ParfaitHttpClient.of(
    ParfaitTransportClient.createSync(config: config),
    buffered: buffered,
  );

  final ParfaitTransportClient client;
  final bool buffered;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    TransportCancelToken? cancelToken;
    if (request case http.Abortable(abortTrigger: final trigger?)) {
      cancelToken = TransportCancelToken();
      unawaited(trigger.then((_) => cancelToken?.cancel()));
    }

    try {
      final bodyBytes = await request.finalize().toBytes();
      if (cancelToken?.isCancelled ?? false) {
        throw const TransportCancelException();
      }
      if (buffered) {
        final response = await client.requestBytes(
          method: request.method.toUpperCase(),
          url: request.url.toString(),
          headers: request.headers,
          body: bodyBytes,
          cancelToken: cancelToken,
        );
        final headers = response.headerMap;
        return http.StreamedResponse(
          Stream<List<int>>.value(response.body),
          response.statusCode,
          contentLength:
              int.tryParse(headers['content-length'] ?? '') ??
              response.body.length,
          request: request,
          headers: headers,
          isRedirect: false,
          persistentConnection: true,
        );
      }

      final response = await client.requestStream(
        method: request.method.toUpperCase(),
        url: request.url.toString(),
        headers: request.headers,
        body: bodyBytes,
        cancelToken: cancelToken,
      );
      final headers = response.headerMap;
      return http.StreamedResponse(
        response.body.handleError((Object error, StackTrace st) {
          _rethrowWrapped(error, st, request.url);
        }),
        response.statusCode,
        contentLength: switch (headers['content-length']) {
          final String s => int.tryParse(s),
          null => null,
        },
        request: request,
        headers: headers,
        isRedirect: false,
        persistentConnection: true,
      );
    } on http.ClientException {
      rethrow;
    } on Object catch (error, st) {
      if (error is Error) rethrow;
      _rethrowWrapped(error, st, request.url);
    }
  }

  @override
  void close() => client.dispose(cancelRunningRequests: true);
}

Never _rethrowWrapped(Object error, StackTrace st, Uri url) {
  if (error is TransportCancelException) {
    Error.throwWithStackTrace(
      TransportWrappedRequestAbortedException(url, error),
      st,
    );
  }
  if (error is TransportException) {
    Error.throwWithStackTrace(
      TransportWrappedClientException(error.toString(), url, error),
      st,
    );
  }
  Error.throwWithStackTrace(http.ClientException(error.toString(), url), st);
}

TransportRequestDto _buildRequestDto({
  required String method,
  required String url,
  required Map<String, String> headers,
  required Uint8List? body,
}) => TransportRequestDto(
  method: method,
  url: url,
  headers: [
    for (final entry in headers.entries)
      TransportHeaderDto(name: entry.key, value: entry.value),
  ],
  body: body ?? Uint8List(0),
);

Map<String, String> _foldHeaders(List<(String, String)> raw) {
  final out = <String, String>{};
  for (final (name, value) in raw) {
    final lower = name.toLowerCase();
    final existing = out[lower];
    out[lower] = existing == null ? value : '$existing, $value';
  }
  return out;
}
