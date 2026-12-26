/// Pixiv API transport, authentication refresh, and API error classification.
/// [PixivHttpClient] owns Pixiv requests; policy and client providers own
/// route/client construction. See `backend/network.md`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:parfait_native/parfait_native.dart' as native;

import '../auth/credential.dart';
import '../auth/token_refresh_gate.dart';
import 'api_error.dart';
import 'compat/network_contracts.dart';
import 'compat/network_policy.dart';
import 'compat/pixiv_network_factory.dart';
import 'data_worker.dart';
import 'local_network_address.dart';
import 'request_account.dart';

/// Cooperative cancellation signal for Pixiv requests.
class CancelToken implements NetworkCancelSignal {
  final Completer<void> _cancelled = Completer<void>();
  bool _isCancelled = false;

  @override
  bool get isCancelled => _isCancelled;

  @override
  Future<void> get whenCancel => _cancelled.future;

  void cancel() {
    if (_isCancelled) return;
    _isCancelled = true;
    if (!_cancelled.isCompleted) _cancelled.complete();
  }
}

/// Pure-Dart authentication and session boundary for [PixivHttpClient].
abstract interface class PixivAuthSession {
  Future<String?> usableCurrentAccountId();
  Future<String?> readAccessToken(String accountId);
  Future<RefreshOutcome> refreshAccount(String accountId);
  Future<void> markReauthRequired(String accountId);
}

Map<String, dynamic> _decodeJsonObject(Uint8List bytes) {
  final decoded = jsonDecode(utf8.decode(bytes));
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('response is not a JSON object');
  }
  return decoded;
}

T Function(Uint8List bytes) _decodeThen<T>(
  T Function(Map<String, dynamic> json) parse,
) =>
    (bytes) => parse(_decodeJsonObject(bytes));

Map<String, dynamic> _asIs(Map<String, dynamic> json) => json;

/// Strict, cancellable Pixiv App API client backed by Rust
/// `parfait-net::pixiv::PixivClientCore` (`NET-06`, `NET-08`, `NET-09`, `NET-13`).
class PixivHttpClient {
  PixivHttpClient({
    http.Client? client,
    required PixivAuthSession authSession,
    TokenRefreshGate? refreshGate,
    String languageTag = 'zh-CN',
    this.requestTimeout = defaultRequestTimeout,
    DataWorker dataWorker = const InlineDataWorker(),
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null,
       _languageTag = languageTag,
       _dataWorker = dataWorker,
       _authSession = authSession,
       _refreshGate = refreshGate ?? TokenRefreshGate(),
       _nativePolicy =
           client is PixivPolicyHttpClient && client.policy.usesNativeTransport
           ? client.policy
           : null {
    final ms = requestTimeout.inMilliseconds;
    final configJson = jsonEncode({
      'languageTag': _languageTag,
      'requestTimeoutMs': ms < 0 ? 0 : ms,
    });
    _native = _nativePolicy != null
        ? native.pixivClientNewWithPolicy(
            configJson: configJson,
            policy: _nativePolicy.nativeHandle,
          )
        : native.pixivClientNew(configJson: configJson);
  }

  static const Duration defaultRequestTimeout = Duration(seconds: 20);
  static const int maxRetries = 1;
  static const rateLimitCooldown = Duration(seconds: 10);

  final http.Client _client;
  final bool _ownsClient;
  final PixivAuthSession _authSession;
  final TokenRefreshGate _refreshGate;
  final DataWorker _dataWorker;
  final NetworkAccessPolicy? _nativePolicy;
  late final native.NativePixivClient _native;
  DataWorker get dataWorker => _dataWorker;
  String _languageTag;
  bool _disposed = false;
  String get languageTag => _languageTag;
  final Duration requestTimeout;
  final Map<String, Future<http.Response>> _getFlights = {};
  final Set<String> _accountsWithReadCooldown = {};

  void setLanguageTag(String tag) {
    if (_languageTag == tag || _disposed) return;
    _ctl('set_language_tag', {'languageTag': _languageTag = tag});
  }

  void clearRateLimitCooldown([String? accountId]) {
    if (accountId == null) {
      _accountsWithReadCooldown.clear();
    } else {
      _accountsWithReadCooldown.remove(accountId);
    }
    if (!_disposed) _ctl('clear_429_cooldown', {'accountId': ?accountId});
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _ctl('dispose');
    if (_ownsClient) _client.close();
  }

  void _checkOpen([CancelToken? t]) {
    if (_disposed || (t?.isCancelled ?? false)) throw const ApiCancelled();
  }

  Map<String, dynamic> _ctl(String op, [Map<String, Object?>? args]) =>
      native.ParfaitPixivBridge.clientControl(_native, op, args);

  Future<Map<String, dynamic>> getJson(Uri uri, {CancelToken? cancelToken}) =>
      getParsed(uri, _asIs, cancelToken: cancelToken);

  Future<T> getParsed<T>(
    Uri uri,
    T Function(Map<String, dynamic> json) parse, {
    CancelToken? cancelToken,
  }) async {
    final response = await get(uri, cancelToken: cancelToken);
    final bytes = response.bodyBytes;
    final T parsed;
    try {
      parsed = await _dataWorker.run(
        _decodeThen(parse),
        bytes,
        label: 'parse ${bytes.length ~/ 1024}KB',
      );
    } on Object catch (error) {
      _checkOpen(cancelToken);
      if (error is FormatException) throw ApiParseError(error);
      rethrow;
    }
    if (cancelToken?.isCancelled ?? false) throw const ApiCancelled();
    return parsed;
  }

  Future<Map<String, dynamic>> getJsonWithCredential(
    Uri uri, {
    required Credential credential,
    CancelToken? cancelToken,
  }) async {
    PixivDestinationRegistry().require(uri, PixivDestinationPurpose.appApi);
    final response = await _issue(
      uri,
      'GET',
      const {},
      credential.accessToken,
      cancelToken: cancelToken,
    );
    if (_isAuthFailure(response)) {
      throw const ApiUnauthorized('supplied credential was rejected');
    }
    if (response.statusCode == 429) {
      throw ApiRateLimited(_parseRetryAfter(response.headers));
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiHttpError(response.statusCode, _errorBodyDetail(response));
    }
    try {
      return _decodeJsonObject(response.bodyBytes);
    } on FormatException catch (error) {
      throw ApiParseError(error);
    }
  }

  Future<http.Response> get(Uri uri, {CancelToken? cancelToken}) =>
      _send(uri, method: 'GET', cancelToken: cancelToken);

  Future<http.Response> post(
    Uri uri, {
    Map<String, String> body = const {},
    CancelToken? cancelToken,
    bool allowAuthReplay = false,
  }) => _send(
    uri,
    method: 'POST',
    body: body,
    cancelToken: cancelToken,
    allowAuthReplay: allowAuthReplay,
  );

  Future<http.Response> postMultipart(
    Uri uri, {
    Map<String, String> fields = const {},
    List<PixivMultipartFile> files = const [],
    CancelToken? cancelToken,
    bool allowAuthReplay = false,
  }) {
    final boundary = '----parfait${DateTime.now().microsecondsSinceEpoch}';
    return _send(
      uri,
      method: 'POST',
      bodyBytes: _buildMultipartBody(boundary, fields, files),
      contentType: 'multipart/form-data; boundary=$boundary',
      cancelToken: cancelToken,
      allowAuthReplay: allowAuthReplay,
    );
  }

  static Uint8List _buildMultipartBody(
    String boundary,
    Map<String, String> fields,
    List<PixivMultipartFile> files,
  ) {
    final b = BytesBuilder();
    for (final e in fields.entries) {
      b.add(
        utf8.encode(
          '--$boundary\r\nContent-Disposition: form-data; name="${e.key}"\r\n\r\n${e.value}\r\n',
        ),
      );
    }
    for (final f in files) {
      b
        ..add(
          utf8.encode(
            '--$boundary\r\nContent-Disposition: form-data; name="${f.name}"; '
            'filename="${f.filename}"\r\nContent-Type: ${f.contentType}\r\n\r\n',
          ),
        )
        ..add(f.bytes)
        ..add(const [13, 10]);
    }
    b.add(utf8.encode('--$boundary--\r\n'));
    return b.takeBytes();
  }

  Future<http.Response> _send(
    Uri uri, {
    required String method,
    Map<String, String> body = const {},
    Uint8List? bodyBytes,
    String? contentType,
    CancelToken? cancelToken,
    bool allowAuthReplay = true,
  }) async {
    _checkOpen(cancelToken);
    final (:accountId, accessToken: firstToken) = await _requireContext(
      owner: requestAccount(),
    );
    _checkOpen(cancelToken);
    if (method == 'GET') _throwIfReadsCoolingDown(accountId);
    var usedToken = firstToken;
    var response = await _issue(
      uri,
      method,
      body,
      usedToken,
      bodyBytes: bodyBytes,
      contentType: contentType,
      cancelToken: cancelToken,
    );

    var retries = 0;
    while (_isAuthFailure(response) && retries < maxRetries) {
      final storedToken = await _authSession.readAccessToken(accountId);
      final outcome = await _refreshGate.refresh(
        accountId: accountId,
        staleToken: usedToken,
        currentToken: storedToken,
        perform: () => _authSession.refreshAccount(accountId),
      );
      _checkOpen(cancelToken);
      switch (outcome) {
        case AlreadyRefreshed(:final accessToken) ||
            Refreshed(:final accessToken):
          usedToken = accessToken;
        case RefreshFailed():
          await _authSession.markReauthRequired(accountId);
          throw const ApiUnauthorized('token refresh failed');
      }
      retries += 1;
      if (!allowAuthReplay) {
        throw const ApiUnauthorized(
          'authentication refreshed; mutation replay suppressed',
        );
      }
      response = await _issue(
        uri,
        method,
        body,
        usedToken,
        bodyBytes: bodyBytes,
        contentType: contentType,
        cancelToken: cancelToken,
      );
    }

    if (response.statusCode == 401) {
      throw const ApiUnauthorized('authentication failed after retry');
    }
    if (_isAuthFailure(response)) {
      throw const ApiUnauthorized('oauth invalid_grant after retry');
    }
    if (response.statusCode == 429) {
      if (!_disposed) _accountsWithReadCooldown.add(accountId);
      final retryMs = _disposed
          ? _parseRetryAfter(response.headers)?.inMilliseconds
          : (_ctl('record_429', {
                      'accountId': accountId,
                      'retryAfterHeader': response.headers['retry-after'],
                      'nowMs': clock.now().millisecondsSinceEpoch,
                    })['retryAfterMs']
                    as num?)
                ?.toInt();
      throw ApiRateLimited(
        retryMs == null ? null : Duration(milliseconds: retryMs),
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiHttpError(response.statusCode, _errorBodyDetail(response));
    }
    return response;
  }

  void _throwIfReadsCoolingDown(String accountId) {
    if (_disposed || !_accountsWithReadCooldown.contains(accountId)) return;
    final res = _ctl('check_read_cooldown', {
      'accountId': accountId,
      'nowMs': clock.now().millisecondsSinceEpoch,
    });
    if (res['remainingMs'] case final num rem when rem > 0) {
      throw ApiRateLimited(Duration(milliseconds: rem.toInt()));
    }
    _accountsWithReadCooldown.remove(accountId);
  }

  String? _errorBodyDetail(http.Response response) {
    if (_disposed) return null;
    try {
      final body = utf8.decode(response.bodyBytes);
      if (body.isEmpty) return null;
      return _ctl('sanitize_error_body', {'bodyUtf8': body})['detail']
          as String?;
    } on FormatException {
      return null;
    }
  }

  static bool _isAuthFailure(http.Response response) {
    final statusCode = response.statusCode;
    if (statusCode == 401) return true;
    if (statusCode != 400) return false;
    return native.authIsAuthFailure(
      statusCode: statusCode,
      body: response.bodyBytes,
    );
  }

  Future<http.Response> _issue(
    Uri uri,
    String method,
    Map<String, String> body,
    String accessToken, {
    Uint8List? bodyBytes,
    String? contentType,
    CancelToken? cancelToken,
  }) async {
    if (_nativePolicy case final policy?) {
      final isPost = method == 'POST';
      final payload = !isPost
          ? Uint8List(0)
          : bodyBytes ??
                Uint8List.fromList(
                  utf8.encode(Uri(queryParameters: body).query),
                );
      await policy.prepareNativeExit();
      _checkOpen(cancelToken);
      try {
        return await native.ParfaitPixivBridge.clientExecute(
          client: _native,
          method: method,
          uri: uri,
          body: payload,
          contentType: isPost && bodyBytes == null
              ? 'application/x-www-form-urlencoded; charset=utf-8'
              : contentType,
          accessToken: accessToken,
          acceptLanguage: _languageTag,
          isCancelled: cancelToken?.isCancelled ?? false,
          whenCancel: cancelToken?.whenCancel,
        );
      } on native.PixivFfiError catch (error) {
        throw mapFfiError(error);
      } finally {
        policy.drainNativeSideEffects();
      }
    }
    if (method != 'GET' || cancelToken != null) {
      return _issueMock(
        uri,
        method,
        body,
        accessToken,
        bodyBytes: bodyBytes,
        contentType: contentType,
        cancelToken: cancelToken,
      );
    }
    final key = '$uri\x00$accessToken\x00$_languageTag';
    final pending = _getFlights[key];
    if (pending != null) return pending;
    final future = _issueMock(uri, method, body, accessToken);
    _getFlights[key] = future;
    void forget() {
      if (identical(_getFlights[key], future)) {
        unawaited(_getFlights.remove(key));
      }
    }

    unawaited(future.then<void>((_) => forget(), onError: (_, _) => forget()));
    return future;
  }

  Future<http.Response> _issueMock(
    Uri uri,
    String method,
    Map<String, String> body,
    String accessToken, {
    Uint8List? bodyBytes,
    String? contentType,
    CancelToken? cancelToken,
  }) async {
    _checkOpen(cancelToken);
    final request =
        http.AbortableRequest(
            method,
            uri,
            abortTrigger: cancelToken?.whenCancel,
          )
          ..headers.addAll(
            native.ParfaitPixivBridge.decodePairs(
              _ctl('api_headers', {'accessToken': accessToken})['headers'],
            ),
          );
    if (method == 'POST') {
      if (bodyBytes != null) {
        request.bodyBytes = bodyBytes;
        if (contentType != null) request.headers['content-type'] = contentType;
      } else {
        request.bodyFields = body;
      }
    }
    final completer = Completer<http.Response>();
    void fail(Object e, [StackTrace? s]) {
      if (!completer.isCompleted) completer.completeError(e, s);
    }

    final timer = Timer(requestTimeout, () => fail(const ApiTimeout()));
    cancelToken?.whenCancel.then((_) => fail(const ApiCancelled())).ignore();
    _client
        .send(request)
        .then(http.Response.fromStream)
        .then(
          (v) => completer.isCompleted ? null : completer.complete(v),
          onError: fail,
        )
        .ignore();
    try {
      return await completer.future;
    } on ApiError {
      rethrow;
    } on Object catch (error) {
      if (error is Error) rethrow;
      if (error is http.ClientException ||
          error is SocketException ||
          error is TlsException) {
        throw ApiNetworkError(error);
      }
      throw _normalizeTransportError(error);
    } finally {
      timer.cancel();
    }
  }

  @visibleForTesting
  static Object mapFfiError(native.PixivFfiError e) {
    final fk = e.failureKind;
    if (e.kind == native.PixivFfiErrorKindDto.localNetworkBlocked ||
        fk == native.PixivNetworkFailureKindDto.localNetworkBlocked) {
      return ApiNetworkError(LocalNetworkBlocked(e.message));
    }
    return switch (e.kind) {
      native.PixivFfiErrorKindDto.disposed => StateError(e.message),
      native.PixivFfiErrorKindDto.cancelled => const ApiCancelled(),
      native.PixivFfiErrorKindDto.timeout => const ApiTimeout(),
      native.PixivFfiErrorKindDto.unauthorized => ApiUnauthorized(e.message),
      native.PixivFfiErrorKindDto.rateLimited => ApiRateLimited(
        e.retryAfterMs == null ? null : Duration(milliseconds: e.retryAfterMs!),
      ),
      native.PixivFfiErrorKindDto.http => ApiHttpError(
        e.statusCode ?? 0,
        e.message,
      ),
      native.PixivFfiErrorKindDto.format => ApiParseError(e.message),
      _ => switch (fk) {
        native.PixivNetworkFailureKindDto.cancelled => const ApiCancelled(),
        native.PixivNetworkFailureKindDto.timeout => const ApiTimeout(),
        _ => ApiNetworkError(e),
      },
    };
  }

  static ApiError _normalizeTransportError(
    Object error,
  ) => switch (TransportFailureClassifier.classify(error).kind) {
    NetworkFailureKind.cancelled => const ApiCancelled(),
    NetworkFailureKind.timeout => const ApiTimeout(),
    NetworkFailureKind.auth => const ApiUnauthorized(
      'authentication rejected by transport',
    ),
    NetworkFailureKind.rateLimit => const ApiRateLimited(null),
    NetworkFailureKind.http || NetworkFailureKind.redirect => switch (error) {
      ApiHttpError(:final statusCode) ||
      NetworkRedirectException(:final statusCode) => ApiHttpError(statusCode),
      _ => ApiNetworkError(error),
    },
    NetworkFailureKind.parse => ApiParseError(error),
    _ => ApiNetworkError(error),
  };

  Future<({String accountId, String accessToken})> _requireContext({
    String? owner,
  }) async {
    final accountId = await _authSession.usableCurrentAccountId();
    if (owner != null && accountId != owner) throw const ApiCancelled();
    final accessToken = accountId == null
        ? null
        : await _authSession.readAccessToken(accountId);
    if (accountId == null || accessToken == null) {
      throw const ApiUnauthorized('no signed-in account');
    }
    return (accountId: accountId, accessToken: accessToken);
  }

  static Duration? _parseRetryAfter(Map<String, String> headers) {
    final seconds = int.tryParse(headers['retry-after'] ?? '');
    return seconds == null ? null : Duration(seconds: seconds);
  }

  /// Throws unless [response] answers an App API write as done: a 2xx
  /// status whose body, when there is one, is JSON reporting no failure
  /// (`is_success: false`, or an `error`), delegated to Rust
  /// `validate_post_response_json`.
  void ensurePostSuccess(http.Response response) {
    final args = <String, Object?>{'statusCode': response.statusCode};
    if (response.statusCode >= 200 && response.statusCode < 300) {
      try {
        args['body'] = utf8.decode(response.bodyBytes);
      } on FormatException catch (error) {
        throw ApiParseError(error);
      }
    }
    final res = _ctl('validate_post_response', args);
    if (res['ok'] == true) return;
    if (res['errorKind'] == 'parse') {
      throw ApiParseError(
        FormatException(res['message'] as String? ?? 'invalid JSON'),
      );
    }
    throw ApiHttpError(
      (res['statusCode'] as num?)?.toInt() ?? response.statusCode,
      res['detail'] as String?,
    );
  }
}

/// A single file part of a multipart/form-data POST.
class PixivMultipartFile {
  const PixivMultipartFile({
    required this.name,
    required this.filename,
    required this.bytes,
    required this.contentType,
  });

  final String name;
  final String filename;
  final List<int> bytes;
  final String contentType;
}
