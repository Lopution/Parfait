import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:parfait_native/parfait_native.dart' as native;

import '../network/compat/network_contracts.dart';
import '../network/compat/network_policy.dart';
import '../network/compat/pixiv_network_factory.dart';
import '../network/local_network_address.dart';
import '../network/pixiv_client_identity.dart';
import 'credential.dart';
import 'pkce.dart';

/// Raised when the OAuth token exchange fails or a session is misused.
class OAuthException implements Exception {
  const OAuthException(this.message, {this.statusCode, this.cause});

  final String message;
  final int? statusCode;
  final Object? cause;

  /// True iff the token endpoint refused the grant itself (4xx except 408/429).
  bool get rejectsCredential {
    final code = statusCode;
    return code != null &&
        code >= 400 &&
        code < 500 &&
        code != 408 &&
        code != 429;
  }

  @override
  String toString() =>
      'OAuthException($message${statusCode == null ? '' : ', status: $statusCode'})';
}

/// Non-secret user profile returned by a successful token exchange.
class OAuthUserProfile {
  const OAuthUserProfile({
    required this.userId,
    required this.name,
    this.mailAddress,
    this.profileImageUrl,
    this.isPremium = false,
  });

  final int userId;
  final String name;
  final String? mailAddress;
  final String? profileImageUrl;
  final bool isPremium;
}

/// Result of a completed OAuth login.
class OAuthResult {
  const OAuthResult({
    required this.accountId,
    required this.credential,
    required this.profile,
  });

  final String accountId;
  final Credential credential;
  final OAuthUserProfile profile;
}

/// Pixiv OAuth PKCE login: session lifecycle + strict token exchange backed by
/// Rust `parfait-net::pixiv::OAuthService`.
class OAuthService {
  OAuthService({
    http.Client? client,
    Uri? tokenEndpoint,
    Uri? authorizeEndpoint,
    Duration sessionTtl = defaultSessionTtl,
    Duration exchangeTimeout = defaultExchangeTimeout,
    String languageTag = 'zh-CN',
  }) : client = client ?? http.Client(),
       _ownsClient = client == null,
       _languageTag = languageTag,
       _exchangeTimeout = exchangeTimeout,
       _nativePolicy =
           client is PixivPolicyHttpClient &&
               client.policy.usesNativeTransport &&
               tokenEndpoint == null
           ? client.policy
           : null {
    final ttlMs = sessionTtl.inMilliseconds;
    final timeoutMs = exchangeTimeout.inMilliseconds;
    final config = jsonEncode({
      'tokenEndpoint': ?tokenEndpoint?.toString(),
      'authorizeEndpoint': ?authorizeEndpoint?.toString(),
      'sessionTtlMs': ttlMs < 0 ? 0 : ttlMs,
      'exchangeTimeoutMs': timeoutMs < 0 ? 0 : timeoutMs,
      'languageTag': _languageTag,
    });
    try {
      _native = _nativePolicy != null
          ? native.pixivOauthNewWithPolicy(
              configJson: config,
              policy: _nativePolicy.nativeHandle,
            )
          : native.pixivOauthNew(configJson: config);
    } on native.PixivFfiError catch (error) {
      throw _mapError(error);
    }
  }

  static final Uri defaultAuthorizeEndpoint =
      PixivClientIdentity.webLoginEndpoint;
  static final Uri defaultTokenEndpoint =
      PixivClientIdentity.oauthTokenEndpoint;
  static const String defaultRedirectUri = PixivClientIdentity.oauthRedirectUri;
  static const String clientId = PixivClientIdentity.clientId;
  static const String clientSecret = PixivClientIdentity.clientSecret;
  static const Duration defaultSessionTtl = Duration(minutes: 10);
  static const Duration defaultExchangeTimeout = Duration(seconds: 15);

  final http.Client client;
  final bool _ownsClient;
  final Duration _exchangeTimeout;
  final NetworkAccessPolicy? _nativePolicy;
  late final native.NativeOAuthService _native;
  String _languageTag;
  bool _disposed = false;

  String get languageTag => _languageTag;

  void setLanguageTag(String tag) {
    if (_languageTag == tag || _disposed) return;
    _ctl('set_language_tag', {'languageTag': _languageTag = tag});
  }

  void dispose() {
    if (_disposed) return;
    discardSession(forDispose: true);
    _disposed = true;
    if (_ownsClient) client.close();
  }

  bool get hasLiveSession =>
      !_disposed && (_ctl('has_live_session')['live'] as bool);

  ({Uri authorizeUrl, String sessionId, String state}) beginSession() {
    final res = _ctl('begin_session');
    return (
      authorizeUrl: Uri.parse(res['authorizeUrl']! as String),
      sessionId: res['sessionId']! as String,
      state: res['state']! as String,
    );
  }

  PixivCallback validateRedirect(Uri uri) {
    final res = _ctl('validate_redirect', {'uri': uri.toString()});
    return switch (res['kind'] as String?) {
      'code' => PixivCallbackCode(
        res['code']! as String,
        state: res['state'] as String?,
      ),
      'other' => PixivCallbackOther(uri),
      _ => PixivCallbackInvalid(
        uri,
        res['reason'] as String? ?? 'invalid callback',
      ),
    };
  }

  void markCallbackHandoff() {
    if (!_disposed) _ctl('mark_callback_handoff');
  }

  Future<OAuthResult> exchangeCode(String code) async => _nativePolicy != null
      ? _executeNative('exchange_code', {'code': code})
      : _postPrepared(
          _ctl('consume_for_exchange', {'code': code}),
          isRefresh: false,
        );

  void discardSession({String? sessionId, bool forDispose = false}) {
    if (_disposed) return;
    _ctl('discard_session', {'sessionId': sessionId, 'forDispose': forDispose});
  }

  Future<OAuthResult> refreshSession(String refreshToken) async =>
      _nativePolicy != null
      ? _executeNative('refresh_session', {'refreshToken': refreshToken})
      : _postPrepared(
          _ctl('build_refresh_request', {'refreshToken': refreshToken}),
          isRefresh: true,
        );

  Future<OAuthResult> _executeNative(
    String op,
    Map<String, Object?> args,
  ) async {
    await _nativePolicy?.prepareNativeExit();
    if (_disposed) throw const OAuthException('oauth service disposed');
    try {
      return _decodeResult(
        await native.ParfaitPixivBridge.oauthExecute(_native, op, args),
      );
    } on native.PixivFfiError catch (error) {
      throw _mapError(error);
    } finally {
      _nativePolicy?.drainNativeSideEffects();
    }
  }

  Future<OAuthResult> _postPrepared(
    Map<String, dynamic> prepared, {
    required bool isRefresh,
  }) async {
    final label = isRefresh ? 'token refresh' : 'token exchange';
    final headers = native.ParfaitPixivBridge.decodePairs(prepared['headers'])
      ..removeWhere((k, _) => k.toLowerCase() == 'content-type');
    final fields = native.ParfaitPixivBridge.decodePairs(
      prepared['formFields'],
    );
    try {
      final response = await client
          .post(
            Uri.parse(prepared['url']! as String),
            headers: headers,
            body: fields,
          )
          .timeout(_exchangeTimeout);
      return _decodeResult(
        _ctl('parse_token_response', {
          'statusCode': response.statusCode,
          'body': response.body,
          'isRefresh': isRefresh,
        }),
      );
    } on OAuthException {
      rethrow;
    } on TimeoutException {
      throw OAuthException('$label timed out');
    } on FormatException catch (error) {
      throw OAuthException('$label response is not valid JSON', cause: error);
    } on Object catch (error) {
      if (error is SocketException ||
          error is http.ClientException ||
          error is NetworkFailureException) {
        throw OAuthException('$label network error', cause: error);
      }
      rethrow;
    }
  }

  Map<String, dynamic> _ctl(String op, [Map<String, Object?>? args]) {
    if (_disposed) throw const OAuthException('oauth service disposed');
    try {
      return native.ParfaitPixivBridge.oauthControl(_native, op, args);
    } on native.PixivFfiError catch (error) {
      throw _mapError(error);
    }
  }

  static OAuthResult _decodeResult(Map<String, dynamic> json) => OAuthResult(
    accountId: json['accountId']! as String,
    credential: Credential(
      accessToken: json['accessToken']! as String,
      refreshToken: json['refreshToken']! as String,
    ),
    profile: OAuthUserProfile(
      userId: (json['userId']! as num).toInt(),
      name: json['name']! as String,
      mailAddress: json['mailAddress'] as String?,
      profileImageUrl: json['profileImageUrl'] as String?,
      isPremium: json['isPremium'] as bool? ?? false,
    ),
  );

  static Object _mapError(native.PixivFfiError error) => switch (error.kind) {
    native.PixivFfiErrorKindDto.disposed => StateError(error.message),
    native.PixivFfiErrorKindDto.localNetworkBlocked => LocalNetworkBlocked(
      error.message,
    ),
    _ => OAuthException(
      error.message,
      statusCode: error.statusCode,
      cause: error,
    ),
  };
}
