/// Pixiv API transport, authentication refresh, and API error classification.
/// [PixivHttpClient] owns Pixiv requests; policy and client providers own
/// route/client construction. See `backend/network.md`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:rhttp/rhttp.dart' as rhttp;

import '../auth/account.dart';
import '../auth/account_store.dart';
import '../auth/oauth_providers.dart';
import '../auth/credential.dart';
import '../auth/credential_store.dart';
import '../auth/oauth_service.dart';
import '../auth/token_refresh_gate.dart';
import '../settings/settings_controller.dart';
import 'api_error.dart';
import 'compat/network_contracts.dart';
import 'compat/network_providers.dart';
import 'data_worker.dart';
import 'pixiv_headers.dart';
import 'request_account.dart';

/// Cooperative cancellation signal for Pixiv requests.
///
/// Checked before sending, before each retry and while awaiting responses.
/// Cancelling never aborts a token refresh shared with other requests.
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

/// Decodes a UTF-8 JSON object body and maps it with [parse]: the unit of
/// work a [DataWorker] runs for [PixivHttpClient.getParsed]. Top-level so
/// the closure built from it captures nothing but its arguments.
T Function(Uint8List bytes) _decodeThen<T>(
  T Function(Map<String, dynamic> json) parse,
) => (bytes) {
  final decoded = jsonDecode(utf8.decode(bytes));
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('response is not a JSON object');
  }
  return parse(decoded);
};

Map<String, dynamic> _asIs(Map<String, dynamic> json) => json;

/// Strict, cancellable Pixiv App API client shared by all features.
///
/// - Sends centralized identity headers with the current account's bearer
///   token (read from secure storage per request).
/// - On 401: compares the used token with the stored token and goes through
///   the per-account single-flight [TokenRefreshGate]; each request retries
///   at most once. Invalid refreshes mark the account re-auth-required.
/// - Transport selection stays centralized in [NetworkAccessPolicy]. The
///   production fast tier is an internal compatibility route; strict
///   routes remain available as the policy fallback. Transport errors surface
///   as [ApiNetworkError] and are never hidden.
/// - After a 429 the account is rate limited for a while, and every read
///   sent meanwhile only prolongs it: GETs fail fast with [ApiRateLimited]
///   until the Retry-After wait (or [rateLimitCooldown]) is over. POSTs
///   still go — they are the user's own actions, and the action queue
///   paces its retries by the same hint.
class PixivHttpClient {
  PixivHttpClient({
    http.Client? client,
    required AccountStore accountStore,
    required CredentialStore credentialStore,
    required OAuthService oauthService,
    TokenRefreshGate? refreshGate,
    this.languageTag = 'zh-CN',
    this.requestTimeout = defaultRequestTimeout,
    DataWorker dataWorker = const InlineDataWorker(),
  }) : _client = client ?? http.Client(),
       _dataWorker = dataWorker,
       _accountStore = accountStore,
       _credentialStore = credentialStore,
       _oauthService = oauthService,
       _refreshGate = refreshGate ?? TokenRefreshGate();

  static const Duration defaultRequestTimeout = Duration(seconds: 20);
  static const int maxRetries = 1;

  /// The read cooldown after a 429 that names no Retry-After.
  static const rateLimitCooldown = Duration(seconds: 10);

  /// Upper bound on a server-named wait, so one odd header cannot stall
  /// every read for long.
  static const maxRateLimitCooldown = Duration(minutes: 2);

  final http.Client _client;
  final AccountStore _accountStore;
  final CredentialStore _credentialStore;
  final OAuthService _oauthService;
  final TokenRefreshGate _refreshGate;

  /// Decodes and maps response bodies. The app passes the background
  /// worker ([dataWorkerProvider]); the inline default keeps tests and
  /// tools on one isolate.
  final DataWorker _dataWorker;
  DataWorker get dataWorker => _dataWorker;
  final String languageTag;
  final Duration requestTimeout;
  final Map<_GetRequestFlightKey, Future<http.Response>> _getFlights = {};

  /// When reads may go out again per account after a 429.
  final Map<String, DateTime> _readsResumeAtByAccount = {};

  Future<Map<String, dynamic>> getJson(Uri uri, {CancelToken? cancelToken}) =>
      getParsed(uri, _asIs, cancelToken: cancelToken);

  /// GETs [uri] and maps the JSON object body with [parse]. Decoding and
  /// mapping both run on the data worker, so [parse] must be a top-level or
  /// static function (e.g. `IllustEntity.parsePage`) and its result must be
  /// sendable — plain entities are. A [FormatException] from either step
  /// surfaces as [ApiParseError]; whatever the parse threw, a request
  /// cancelled by the time it ends is [ApiCancelled].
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
      if (cancelToken?.isCancelled ?? false) throw const ApiCancelled();
      if (error is FormatException) throw ApiParseError(error);
      rethrow;
    }
    // A request cancelled during the parse (its page closed) ends here,
    // whatever its body held, not in a caller that would go on with a
    // disposed owner.
    if (cancelToken?.isCancelled ?? false) throw const ApiCancelled();
    return parsed;
  }

  /// Reads an App API resource with a caller-supplied credential exactly
  /// once. This is reserved for pre-import verification: it does not use the
  /// current account, refresh, or replay the request, and it never writes the
  /// supplied credential to a store.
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
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('response is not a JSON object');
      }
      return decoded;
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

    /// C2: a non-idempotent mutation participates in the single replay
    /// entry point only when it opts in. On an explicit auth rejection
    /// (401, or 400 `invalid_grant`) the credential is refreshed and the
    /// original operation is sent at most once more; timeouts, resets and
    /// unknown outcomes never replay here (the transport ladder does not
    /// replay POSTs either). Nothing is replayed a second time.
    bool allowAuthReplay = false,
  }) => _send(
    uri,
    method: 'POST',
    body: body,
    cancelToken: cancelToken,
    allowAuthReplay: allowAuthReplay,
  );

  /// Multipart form-data POST (App API endpoints that take file parts, e.g.
  /// `v1/user/profile/edit`). Same auth/refresh/timeout/cancel contract as
  /// [post]; the replay rule is identical because the mutation semantics
  /// are identical.
  Future<http.Response> postMultipart(
    Uri uri, {
    Map<String, String> fields = const {},
    List<PixivMultipartFile> files = const [],
    CancelToken? cancelToken,
    bool allowAuthReplay = false,
  }) {
    final boundary = '----parfait${DateTime.now().microsecondsSinceEpoch}';
    final body = _buildMultipartBody(boundary, fields, files);
    return _send(
      uri,
      method: 'POST',
      bodyBytes: body,
      contentType: 'multipart/form-data; boundary=$boundary',
      cancelToken: cancelToken,
      allowAuthReplay: allowAuthReplay,
    );
  }

  static List<int> _buildMultipartBody(
    String boundary,
    Map<String, String> fields,
    List<PixivMultipartFile> files,
  ) {
    final buffer = BytesBuilder();
    for (final entry in fields.entries) {
      buffer.add(
        utf8.encode(
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="${entry.key}"\r\n\r\n'
          '${entry.value}\r\n',
        ),
      );
    }
    for (final file in files) {
      buffer.add(
        utf8.encode(
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="${file.name}"; '
          'filename="${file.filename}"\r\n'
          'Content-Type: ${file.contentType}\r\n\r\n',
        ),
      );
      buffer.add(file.bytes);
      buffer.add(utf8.encode('\r\n'));
    }
    buffer.add(utf8.encode('--$boundary--\r\n'));
    return buffer.takeBytes();
  }

  Future<http.Response> _send(
    Uri uri, {
    required String method,
    Map<String, String> body = const {},
    List<int>? bodyBytes,
    String? contentType,
    CancelToken? cancelToken,
    bool allowAuthReplay = true,
  }) async {
    if (cancelToken?.isCancelled ?? false) throw const ApiCancelled();
    // The request belongs to the account current as it starts: a refresh
    // and a replay after a switch stay that account's. A queued replay is
    // bound to its owner and is refused under any other account.
    final (:accountId, accessToken: firstToken) = await _requireContext(
      owner: requestAccount(),
    );
    if (cancelToken?.isCancelled ?? false) throw const ApiCancelled();
    if (method == 'GET') _throwIfReadsCoolingDown(accountId);
    var usedToken = firstToken;
    http.Response response = await _issue(
      uri,
      method,
      body,
      usedToken,
      bodyBytes: bodyBytes,
      contentType: contentType,
      cancelToken: cancelToken,
    );

    var retries = 0;
    // Pixiv app-api answers an EXPIRED access token with 401 on most
    // endpoints, but some (observed live: /v1/illust/recommended) surface
    // the OAuth "invalid_grant" as 400 instead. Both must trigger the
    // single-flight refresh/retry protocol; other 400 bodies are genuine
    // parameter errors and must not refresh.
    while (_isAuthFailure(response) && retries < maxRetries) {
      final storedToken = (await _credentialStore.read(accountId))?.accessToken;
      final outcome = await _refreshGate.refresh(
        accountId: accountId,
        staleToken: usedToken,
        currentToken: storedToken,
        perform: () => _doRefresh(accountId),
      );
      if (cancelToken?.isCancelled ?? false) throw const ApiCancelled();
      switch (outcome) {
        case AlreadyRefreshed(:final accessToken):
          usedToken = accessToken;
        case Refreshed(:final accessToken):
          usedToken = accessToken;
        case RefreshFailed():
          await _accountStore.markReauthRequired(accountId);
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
      // 400 invalid_grant that survived the refresh attempt.
      throw const ApiUnauthorized('oauth invalid_grant after retry');
    }
    if (response.statusCode == 429) {
      final retryAfter = _parseRetryAfter(response.headers);
      _coolDownReads(accountId, retryAfter);
      throw ApiRateLimited(retryAfter);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiHttpError(response.statusCode, _errorBodyDetail(response));
    }
    return response;
  }

  void _throwIfReadsCoolingDown(String accountId) {
    final resumeAt = _readsResumeAtByAccount[accountId];
    if (resumeAt == null) return;
    final remaining = resumeAt.difference(clock.now());
    if (remaining > Duration.zero) throw ApiRateLimited(remaining);
    _readsResumeAtByAccount.remove(accountId);
  }

  void _coolDownReads(String accountId, Duration? retryAfter) {
    final now = clock.now();
    _readsResumeAtByAccount.removeWhere((_, until) => !until.isAfter(now));
    final wait = retryAfter == null
        ? rateLimitCooldown
        : retryAfter > maxRateLimitCooldown
        ? maxRateLimitCooldown
        : retryAfter;
    if (wait <= Duration.zero) return;
    final resumeAt = now.add(wait);
    final current = _readsResumeAtByAccount[accountId];
    if (current == null || resumeAt.isAfter(current)) {
      _readsResumeAtByAccount[accountId] = resumeAt;
    }
  }

  /// Short response-body snippet for non-2xx diagnostics. The API error body
  /// is a JSON message (never contains credentials), but it is clamped and
  /// sanitized of control characters before surfacing.
  static String? _errorBodyDetail(http.Response response) {
    try {
      final body = utf8.decode(response.bodyBytes);
      if (body.isEmpty) return null;
      final sanitized = body.replaceAll(RegExp(r'[\x00-\x1f]'), ' ').trim();
      return sanitized.length <= 200
          ? sanitized
          : '${sanitized.substring(0, 200)}…';
    } on FormatException {
      return null;
    }
  }

  /// 401 always; 400 only when the OAuth error body says invalid_grant
  /// (expired token surfaced as 400 by some endpoints).
  static bool _isAuthFailure(http.Response response) {
    if (response.statusCode == 401) return true;
    if (response.statusCode != 400) return false;
    try {
      return utf8.decode(response.bodyBytes).contains('invalid_grant');
    } on FormatException {
      return false;
    }
  }

  /// Shares only uncancelled GETs. A caller with a cancellation token keeps an
  /// independent request so cancelling one view cannot cancel another view's
  /// network work. The key includes the bearer token, preventing a response
  /// from crossing an account/credential boundary during refresh.
  Future<http.Response> _issue(
    Uri uri,
    String method,
    Map<String, String> body,
    String accessToken, {
    List<int>? bodyBytes,
    String? contentType,
    CancelToken? cancelToken,
  }) {
    if (method != 'GET' || cancelToken != null) {
      return _issueOnce(
        uri,
        method,
        body,
        accessToken,
        bodyBytes: bodyBytes,
        contentType: contentType,
        cancelToken: cancelToken,
      );
    }
    final key = _GetRequestFlightKey(uri, accessToken);
    final pending = _getFlights[key];
    if (pending != null) return pending;
    final future = _issueOnce(
      uri,
      method,
      body,
      accessToken,
      cancelToken: cancelToken,
    );
    _getFlights[key] = future;
    // The entry removed is this flight, which its callers await.
    void forget() {
      if (identical(_getFlights[key], future)) {
        unawaited(_getFlights.remove(key));
      }
    }

    unawaited(
      future.then<void>(
        (_) => forget(),
        onError: (Object error, StackTrace stackTrace) => forget(),
      ),
    );
    return future;
  }

  Future<http.Response> _issueOnce(
    Uri uri,
    String method,
    Map<String, String> body,
    String accessToken, {
    List<int>? bodyBytes,
    String? contentType,
    CancelToken? cancelToken,
  }) async {
    final request =
        http.AbortableRequest(
            method,
            uri,
            abortTrigger: cancelToken?.whenCancel,
          )
          ..headers.addAll(
            PixivHeaders.api(
              languageTag: languageTag,
              accessToken: accessToken,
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
    final sendFuture = _client
        .send(request)
        .then((streamed) => http.Response.fromStream(streamed));

    final completer = Completer<http.Response>();
    unawaited(
      sendFuture.then(
        (value) {
          if (!completer.isCompleted) completer.complete(value);
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        },
      ),
    );

    final raced = completer.future.timeout(
      requestTimeout,
      onTimeout: () => throw const ApiTimeout(),
    );
    try {
      final winner = await Future.any<dynamic>([
        raced,
        if (cancelToken != null)
          cancelToken.whenCancel.then<dynamic>(
            (_) => throw const ApiCancelled(),
          ),
      ]);
      return winner as http.Response;
    } on ApiError {
      rethrow;
    } on http.ClientException catch (error) {
      throw ApiNetworkError(error);
    } on SocketException catch (error) {
      throw ApiNetworkError(error);
    } on TlsException catch (error) {
      // Certificate and handshake failures stay failures; never downgraded.
      throw ApiNetworkError(error);
    } on Object catch (error) {
      // Errors are programming bugs, not request failures — keep their
      // type observable instead of mislabelling them as network errors.
      if (error is Error) rethrow;
      // The route ladder and secure resolver raise their own exception
      // types (NetworkFailureException, SecureResolutionException,
      // redirect/probe signals, unwrapped rhttp errors). Normalize them
      // through the shared taxonomy so callers only ever see ApiError.
      throw _normalizeTransportError(error);
    }
  }

  /// Maps a raw transport-layer exception onto the [ApiError] taxonomy.
  /// Only connectivity/tls/certificate kinds collapse to ApiNetworkError;
  /// delivered verdicts keep their precise type (timeout, auth, rate
  /// limit, HTTP status, parse) so upstream retry/queue logic sees the
  /// same classification as a directly-thrown ApiError.
  static ApiError _normalizeTransportError(Object error) {
    final failure = TransportFailureClassifier.classify(error);
    return switch (failure.kind) {
      NetworkFailureKind.cancelled => const ApiCancelled(),
      NetworkFailureKind.timeout => const ApiTimeout(),
      NetworkFailureKind.auth => const ApiUnauthorized(
        'authentication rejected by transport',
      ),
      NetworkFailureKind.rateLimit => const ApiRateLimited(null),
      NetworkFailureKind.http ||
      NetworkFailureKind.redirect => switch (_statusCodeOf(error)) {
        final int code => ApiHttpError(code),
        null => ApiNetworkError(error),
      },
      NetworkFailureKind.parse => ApiParseError(error),
      _ => ApiNetworkError(error),
    };
  }

  static int? _statusCodeOf(Object error) => switch (error) {
    ApiHttpError(:final statusCode) => statusCode,
    NetworkRedirectException(:final statusCode) => statusCode,
    NetworkRouteProbeException(:final statusCode) => statusCode,
    rhttp.RhttpStatusCodeException(:final statusCode) => statusCode,
    _ => null,
  };

  /// The usable current account and its token. A request bound to an
  /// [owner] that is not that account, or with none usable, is cancelled:
  /// the owner's replay waits for it instead of failing.
  Future<({String accountId, String accessToken})> _requireContext({
    String? owner,
  }) async {
    final state = await _accountStore.resolveState();
    final account = state.usableCurrent;
    if (owner != null && account?.id != owner) throw const ApiCancelled();
    final credential = account == null
        ? null
        : await _credentialStore.read(account.id);
    if (account == null || credential == null) {
      throw const ApiUnauthorized('no signed-in account');
    }
    return (accountId: account.id, accessToken: credential.accessToken);
  }

  /// Refreshes [accountId]'s session, current or not, and saves it without
  /// making it current: the user may have switched while it ran.
  Future<RefreshOutcome> _doRefresh(String accountId) async {
    try {
      final account = await _signedIn(accountId);
      if (account == null) {
        return const RefreshFailed('account removed or signed out');
      }
      final credential = await _credentialStore.read(accountId);
      if (credential == null) {
        return const RefreshFailed('no stored credential');
      }
      final result = await _oauthService.refreshSession(
        credential.refreshToken,
      );
      final saved = await _accountStore.saveRefreshed(
        account.copyWith(
          name: result.profile.name,
          mailAddress: result.profile.mailAddress,
          profileImageUrl: result.profile.profileImageUrl,
          isPremium: result.profile.isPremium,
        ),
        result.credential,
      );
      if (!saved) return const RefreshFailed('account removed during refresh');
      return Refreshed(result.credential.accessToken);
    } on OAuthException catch (error) {
      if (error.rejectsCredential) return RefreshFailed(error);
      // The attempt failed, not the credential: fail this request and keep
      // the account signed in so the next request refreshes again.
      throw _refreshAttemptError(error);
    }
  }

  /// [accountId]'s account while it is stored and not awaiting a login.
  Future<Account?> _signedIn(String accountId) async {
    for (final account in (await _accountStore.resolveState()).accounts) {
      if (account.id == accountId) {
        return account.authState == AccountAuthState.reauthRequired
            ? null
            : account;
      }
    }
    return null;
  }

  static ApiError _refreshAttemptError(OAuthException error) =>
      switch (error.statusCode) {
        429 => const ApiRateLimited(null),
        final int code => ApiHttpError(code, error.message),
        null => ApiNetworkError(error),
      };

  Duration? _parseRetryAfter(Map<String, String> headers) {
    final seconds = int.tryParse(headers['retry-after'] ?? '');
    return seconds == null ? null : Duration(seconds: seconds);
  }
}

final pixivHttpClientProvider = Provider<PixivHttpClient>((ref) {
  final network = ref.watch(pixivNetworkFactoryProvider);
  // C10: the Pixiv API follows the UI language. The client is rebuilt when
  // the setting changes so every request carries the current language tag.
  final languageTag = ref.watch(
    settingsProvider.select((async) => async.value?.languageTag ?? 'zh-CN'),
  );
  return PixivHttpClient(
    client: network.client(PixivDestinationPurpose.appApi),
    accountStore: ref.watch(accountStoreProvider.notifier),
    credentialStore: ref.watch(credentialStoreProvider),
    oauthService: ref.watch(oauthServiceProvider),
    languageTag: languageTag,
    dataWorker: ref.watch(dataWorkerProvider),
  );
});

/// A single file part of a multipart/form-data POST. Bytes arrive
/// materialized — the caller owns IO so the client never touches the
/// filesystem.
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

class _GetRequestFlightKey {
  const _GetRequestFlightKey(this.uri, this.accessToken);

  final Uri uri;
  final String accessToken;

  @override
  bool operator ==(Object other) =>
      other is _GetRequestFlightKey &&
      other.uri == uri &&
      other.accessToken == accessToken;

  @override
  int get hashCode => Object.hash(uri, accessToken);
}

/// Throws unless [response] answers an App API write as done: a 2xx
/// status whose body, when there is one, is JSON reporting no failure
/// (`is_success: false`, or an `error`).
void ensurePostSuccess(http.Response response) {
  final statusCode = response.statusCode;
  if (statusCode < 200 || statusCode >= 300) {
    throw ApiHttpError(statusCode);
  }
  final body = utf8.decode(response.bodyBytes);
  if (body.isEmpty) return;
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException catch (error) {
    throw ApiParseError(error);
  }
  if (decoded is! Map<String, dynamic>) return;
  if (decoded['is_success'] == false) {
    throw ApiHttpError(statusCode, decoded['message']?.toString());
  }
  if (decoded['error'] case final error?) {
    throw ApiHttpError(statusCode, '$error');
  }
}
