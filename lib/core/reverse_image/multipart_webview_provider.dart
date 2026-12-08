import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import '../network/pixiv_http_client.dart';
import 'image_input.dart';
import 'reverse_image_provider.dart';

/// Shared anonymous multipart-POST → HTML/redirect WebView provider base used
/// by headless reverse-image engines ([IqdbWebViewProvider],
/// [SauceNaoWebViewProvider]).
///
/// Subclasses supply only engine identity, input validation, allowed redirect
/// hosts, MIME normalization, and engine-specific HTML classification; the
/// upload, timeout, cancellation, bounded body read, redirect guard, and HTTP
/// error mapping live once here.
abstract class MultipartHtmlReverseImageProvider
    implements ReverseImageProvider {
  MultipartHtmlReverseImageProvider({
    http.Client? client,
    DateTime Function() now = DateTime.now,
    required this.observedAt,
  }) : _client = client ?? http.Client(),
       _now = now;

  /// Hard bound on a server-rendered result page; a challenge/error page
  /// beyond this is still a visible failure, never an empty success.
  static const int defaultMaxResultPageBytes = 4 * 1024 * 1024;

  /// Bound on a redirect target URL length.
  static const int defaultMaxRedirectUrlLength = 2048;

  final http.Client _client;
  final DateTime Function() _now;
  final String observedAt;

  String get engineLabel;
  Uri get endpointUri;
  String get rateLimitMessage => '$engineLabel rate limit reached';

  bool isAllowedResultHost(String host);

  ReverseImageSearchFailure? validateInput(OwnedReverseImageInput input) =>
      null;

  ReverseImageSearchFailure? validateFileSize(int size) => null;

  String mediaTypeFor(String mimeType);

  ReverseImageSearchOutcome? classifyHtml(String html);

  static const _cancelled = ReverseImageSearchFailure(
    code: ReverseImageProviderFailureCode.cancelled,
    message: 'reverse image search was cancelled',
  );

  @override
  Future<ReverseImageSearchOutcome> search(
    OwnedReverseImageInput input, {
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled ?? false) return _cancelled;
    if (validateInput(input) case final failure?) return failure;

    final file = File(input.info.path);
    final int size;
    try {
      final stat = await file.stat();
      if (stat.size <= 0) {
        return const ReverseImageSearchFailure(
          code: ReverseImageProviderFailureCode.malformedResponse,
          message: 'temporary image is empty',
        );
      }
      size = stat.size;
    } on FileSystemException {
      return const ReverseImageSearchFailure(
        code: ReverseImageProviderFailureCode.malformedResponse,
        message: 'temporary image is no longer readable',
      );
    }
    if (validateFileSize(size) case final failure?) return failure;

    final request = http.MultipartRequest('POST', endpointUri)
      ..files.add(
        http.MultipartFile(
          'file',
          file.openRead(),
          size,
          filename: 'reverse.png',
          contentType: MediaType.parse(mediaTypeFor(input.info.mimeType)),
        ),
      );
    final response = await _send(request, cancelToken);
    if (response == null) {
      if (cancelToken?.isCancelled ?? false) return _cancelled;
      return const ReverseImageSearchFailure(
        code: ReverseImageProviderFailureCode.network,
        message: 'reverse image search timed out',
        retryable: true,
      );
    }
    switch (response.statusCode) {
      case 200:
        final body = <int>[];
        try {
          await for (final chunk in response.stream) {
            if (body.length > defaultMaxResultPageBytes - chunk.length) {
              return ReverseImageSearchFailure(
                code: ReverseImageProviderFailureCode.malformedResponse,
                message: '$engineLabel returned an unusable result page',
              );
            }
            body.addAll(chunk);
          }
        } on Object {
          return ReverseImageSearchFailure(
            code: ReverseImageProviderFailureCode.malformedResponse,
            message: '$engineLabel returned an unusable result page',
          );
        }
        if (body.isEmpty || body.length > defaultMaxResultPageBytes) {
          return ReverseImageSearchFailure(
            code: ReverseImageProviderFailureCode.malformedResponse,
            message: '$engineLabel returned an unusable result page',
          );
        }
        final contentType = response.headers['content-type'] ?? '';
        if (!contentType.toLowerCase().contains('text/html')) {
          return ReverseImageSearchFailure(
            code: ReverseImageProviderFailureCode.malformedResponse,
            message: '$engineLabel did not return a result page',
          );
        }
        final html = utf8.decode(body, allowMalformed: true);
        final classified = classifyHtml(html);
        if (classified != null) return classified;
        return ReverseImageSearchWebView(
          html: html,
          observedAt: _now().toIso8601String(),
        );
      case 301:
      case 302:
      case 303:
      case 307:
      case 308:
        final location = response.headers['location'];
        final uri = location == null || location.isEmpty
            ? null
            : Uri.tryParse(location);
        if (uri == null ||
            uri.scheme != 'https' ||
            uri.host.isEmpty ||
            !isAllowedResultHost(uri.host) ||
            uri.userInfo.isNotEmpty ||
            uri.hasFragment ||
            uri.toString().length > defaultMaxRedirectUrlLength) {
          return ReverseImageSearchFailure(
            code: ReverseImageProviderFailureCode.malformedResponse,
            message: '$engineLabel redirect is not accessible',
          );
        }
        return ReverseImageSearchWebView(
          resultUrl: uri,
          observedAt: _now().toIso8601String(),
        );
      case 429:
        return ReverseImageSearchFailure(
          code: ReverseImageProviderFailureCode.rateLimited,
          message: rateLimitMessage,
          retryable: true,
          retryAfter: ReverseImageChallengeDetector.retryAfter(
            response.headers['retry-after'],
          ),
        );
      case 403:
        return ReverseImageSearchFailure(
          code: ReverseImageProviderFailureCode.challenge,
          message: '$engineLabel rejected anonymous search',
        );
      default:
        return ReverseImageSearchFailure(
          code: ReverseImageProviderFailureCode.providerUnavailable,
          message: '$engineLabel unavailable (HTTP ${response.statusCode})',
          retryable: true,
        );
    }
  }

  Future<http.StreamedResponse?> _send(
    http.BaseRequest request,
    CancelToken? cancelToken,
  ) async {
    try {
      final response = await _client
          .send(request)
          .timeout(const Duration(seconds: 25));
      if (cancelToken?.isCancelled ?? false) {
        unawaited(response.stream.listen((_) {}, onError: (_) {}).cancel());
        return null;
      }
      return response;
    } on Object {
      return null;
    }
  }
}
