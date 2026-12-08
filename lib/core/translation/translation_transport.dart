import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Failure classification surfaced wherever a translation is shown. Callers
/// never fall back to a different provider on their own; a failure stays
/// visible.
enum TranslationFailureKind {
  disabled,
  notConfigured,

  /// Credentials were refused, or a web login session has expired.
  invalidCredentials,
  rateLimited,
  network,

  /// The endpoint is on the local network and the app may not reach it.
  localNetwork,
  malformed,
  unsupportedLanguage,

  /// The provider declined this content (moderation).
  rejected,
  other,
}

class TranslationUnavailable implements Exception {
  const TranslationUnavailable(this.kind);

  final TranslationFailureKind kind;

  @override
  String toString() => 'TranslationUnavailable($kind)';
}

class TranslationError implements Exception {
  const TranslationError(
    this.reason, [
    this.kind = TranslationFailureKind.other,
  ]);

  final String reason;
  final TranslationFailureKind kind;

  @override
  String toString() => 'TranslationError($reason)';
}

/// Resolved at request scope from secure storage: a cleared credential is
/// observed immediately on the next tap, never reused from a cached state.
abstract interface class TranslationTransport {
  Future<String> translate(String text, {required String targetLanguage});

  /// Translates every entry of [texts]; the result has the same length and
  /// order. Entries must be non-blank.
  Future<List<String>> translateAll(
    List<String> texts, {
    required String targetLanguage,
  });
}

/// Engines without a native batch call translate one text at a time, in
/// order, so a batch costs exactly as many requests as it has entries.
mixin SequentialBatchTranslation implements TranslationTransport {
  @override
  Future<List<String>> translateAll(
    List<String> texts, {
    required String targetLanguage,
  }) async {
    final results = <String>[];
    for (final text in texts) {
      results.add(await translate(text, targetLanguage: targetLanguage));
    }
    return results;
  }
}

final _bcp47TargetPattern = RegExp(r'^[a-z]{2,3}(?:-[a-z]{2,4})?$');

/// Trims [text], rejecting empty inputs and optional UTF-8 byte overflows.
String requireTranslationSource(String text, {int? maxBytes}) {
  final source = text.trim();
  if (source.isEmpty) {
    throw const TranslationError('empty source text');
  }
  if (maxBytes != null && utf8.encode(source).length > maxBytes) {
    throw const TranslationError('source text is too long');
  }
  return source;
}

/// Validates and normalizes a BCP-47 language tag (e.g. `zh-cn`, `en`).
String validateBcp47Target(String targetLanguage) {
  final target = targetLanguage.trim().toLowerCase();
  if (!_bcp47TargetPattern.hasMatch(target)) {
    throw const TranslationError(
      'invalid target language',
      TranslationFailureKind.unsupportedLanguage,
    );
  }
  return target;
}

/// Executes an HTTP translation request with shared timeout and transport-error
/// mapping.
Future<http.Response> sendTranslationRequest(
  Future<http.Response> Function() run,
  Duration timeout,
) async {
  try {
    return await run().timeout(timeout);
  } on TimeoutException {
    throw const TranslationError(
      'translation timed out',
      TranslationFailureKind.network,
    );
  } on SocketException {
    throw const TranslationError(
      'translation network failure',
      TranslationFailureKind.network,
    );
  } on http.ClientException {
    throw const TranslationError(
      'translation network failure',
      TranslationFailureKind.network,
    );
  }
}

/// Validates HTTP status, optional response byte ceiling, and UTF-8 JSON body.
dynamic decodeTranslationJsonResponse(
  http.Response response, {
  required String providerLabel,
  int? maxResponseBytes,
  String? authErrorMessage,
  bool checkSizeBeforeStatus = false,
}) {
  void checkSize() {
    if (maxResponseBytes != null &&
        response.bodyBytes.length > maxResponseBytes) {
      throw TranslationError(
        '$providerLabel response too large',
        TranslationFailureKind.malformed,
      );
    }
  }

  if (checkSizeBeforeStatus) checkSize();
  if (authErrorMessage != null &&
      (response.statusCode == 401 || response.statusCode == 403)) {
    throw TranslationError(
      authErrorMessage,
      TranslationFailureKind.invalidCredentials,
    );
  }
  if (response.statusCode == 429) {
    throw TranslationError(
      '$providerLabel rate limited',
      TranslationFailureKind.rateLimited,
    );
  }
  if (response.statusCode < 200 || response.statusCode >= 300) {
    throw TranslationError(
      '$providerLabel http failure',
      TranslationFailureKind.network,
    );
  }
  if (!checkSizeBeforeStatus) checkSize();
  try {
    return jsonDecode(utf8.decode(response.bodyBytes));
  } on FormatException {
    throw const TranslationError(
      'malformed response',
      TranslationFailureKind.malformed,
    );
  }
}

/// Extracts trimmed `choices[0].message.content` from an OpenAI-compatible
/// chat-completions payload.
String? extractChatCompletionContent(
  Object? decoded, {
  String? truncatedErrorMessage,
}) {
  if (decoded is! Map<String, dynamic>) return null;
  final choices = decoded['choices'];
  if (choices is! List || choices.isEmpty) return null;
  final first = choices.first;
  if (first is! Map<String, dynamic>) return null;
  if (truncatedErrorMessage != null && first['finish_reason'] == 'length') {
    throw TranslationError(
      truncatedErrorMessage,
      TranslationFailureKind.malformed,
    );
  }
  final message = first['message'];
  if (message is! Map<String, dynamic>) return null;
  final content = message['content'];
  if (content is! String) return null;
  final trimmed = content.trim();
  return trimmed.isEmpty ? null : trimmed;
}
