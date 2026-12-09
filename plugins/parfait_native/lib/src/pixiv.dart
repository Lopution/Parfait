import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'policy.dart';
import 'rust/api/pixiv.dart';

/// Ergonomic JSON-control and async-execution helpers over Rust's
/// `parfait-net::pixiv` FFI endpoints.
abstract final class ParfaitPixivBridge {
  /// Executes a JSON-encoded synchronous control command on [service].
  static Map<String, dynamic> oauthControl(
    NativeOAuthService service,
    String op, [
    Map<String, Object?>? args,
  ]) =>
      jsonDecode(
            pixivOauthControlSync(
              service: service,
              requestJson: jsonEncode({'op': op, ...?args}),
            ),
          )
          as Map<String, dynamic>;

  /// Executes an async native OAuth grant (`exchange_code` / `refresh_session`)
  /// wired to an optional cancellation signal.
  static Future<Map<String, dynamic>> oauthExecute(
    NativeOAuthService service,
    String op,
    Map<String, Object?> args, {
    bool isCancelled = false,
    Future<void>? whenCancel,
  }) async {
    final cancel = ParfaitPolicyHttp.bindCancel(
      isCancelled: isCancelled,
      whenCancel: whenCancel,
    );
    try {
      final raw = await pixivOauthExecute(
        service: service,
        requestJson: jsonEncode({'op': op, ...args}),
        cancelToken: cancel.token,
      );
      return jsonDecode(raw) as Map<String, dynamic>;
    } finally {
      cancel.release();
    }
  }

  /// Executes a JSON-encoded synchronous control command on [client].
  static Map<String, dynamic> clientControl(
    NativePixivClient client,
    String op, [
    Map<String, Object?>? args,
  ]) =>
      jsonDecode(
            pixivClientControlSync(
              client: client,
              requestJson: jsonEncode({'op': op, ...?args}),
            ),
          )
          as Map<String, dynamic>;

  /// Executes a buffered Pixiv App API request through Rust's
  /// `PixivClientCore` (with Rust GET coalescing + `X-Client-Time`/`X-Client-Hash`).
  static Future<
    ({http.Response response, bool isAuthFailure, String? errorBodyDetail})
  >
  clientExecute({
    required NativePixivClient client,
    required String method,
    required Uri uri,
    required Uint8List body,
    String? contentType,
    required String accessToken,
    String? acceptLanguage,
    bool isCancelled = false,
    Future<void>? whenCancel,
  }) async {
    final cancel = ParfaitPolicyHttp.bindCancel(
      isCancelled: isCancelled,
      whenCancel: whenCancel,
    );
    try {
      final res = await pixivClientExecute(
        client: client,
        request: PixivApiRequestDto(
          method: method,
          url: uri.toString(),
          body: body,
          contentType: contentType,
          accessToken: accessToken,
          acceptLanguage: acceptLanguage,
        ),
        cancelToken: cancel.token,
      );
      return (
        response: http.Response.bytes(
          res.body,
          res.statusCode,
          headers: ParfaitPolicyHttp.foldHeaders(res.headers),
          isRedirect: false,
          persistentConnection: true,
        ),
        isAuthFailure: res.isAuthFailure,
        errorBodyDetail: res.errorBodyDetail,
      );
    } finally {
      cancel.release();
    }
  }

  /// Decodes a JSON list of `[key, value]` pairs returned by Rust control ops.
  static Map<String, String> decodePairs(Object? raw) {
    final out = <String, String>{};
    if (raw is List) {
      for (final item in raw) {
        if (item is List && item.length == 2) {
          out[item[0] as String] = item[1] as String;
        }
      }
    }
    return out;
  }
}
