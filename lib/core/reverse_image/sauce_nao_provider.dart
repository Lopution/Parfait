import 'image_input.dart';
import 'multipart_webview_provider.dart';
import 'reverse_image_provider.dart';

/// SauceNAO zero-config WebView/HTML provider (D1).
///
/// The provider only uploads the owned temporary file to the public
/// `search.php` form (anonymous, no api_key) and hands the service-rendered
/// result page back to the UI as a webview outcome. It never parses HTML,
/// never extracts image bytes into long-lived memory and never sends Pixiv
/// credentials, account ids or device identifiers.
///
/// The endpoint stays exactly `https://saucenao.com/search.php`; quota
/// numbers are never hardcoded into the UI, only the observed response is
/// surfaced.
class SauceNaoWebViewProvider extends MultipartHtmlReverseImageProvider {
  SauceNaoWebViewProvider({
    super.client,
    this.endpoint = defaultEndpoint,
    super.now,
    super.observedAt = '2026-09-03',
  });

  static const String defaultEndpoint = 'https://saucenao.com/search.php';

  static const int maxResultPageBytes =
      MultipartHtmlReverseImageProvider.defaultMaxResultPageBytes;

  static const int maxRedirectUrlLength =
      MultipartHtmlReverseImageProvider.defaultMaxRedirectUrlLength;

  final String endpoint;

  @override
  String get engineLabel => 'SauceNAO';

  @override
  Uri get endpointUri => Uri.parse(endpoint);

  @override
  String get rateLimitMessage => 'SauceNAO anonymous rate limit reached';

  @override
  ReverseImageProviderCapability get capability =>
      ReverseImageProviderCapability(
        name: 'SauceNAO (anonymous WebView search)',
        kind: ReverseImageProviderKind.interactiveWebView,
        enabled: true,
        observedAt: observedAt,
        reason:
            'SauceNAO allows anonymous searches; the result page is '
            'service-rendered and shown in a controlled WebView',
      );

  @override
  ReverseImageSearchFailure? validateFileSize(int size) =>
      size > ReverseImageInputLimits.maxEncodedBytes
      ? const ReverseImageSearchFailure(
          code: ReverseImageProviderFailureCode.malformedResponse,
          message: 'temporary image exceeds the size limit',
        )
      : null;

  @override
  bool isAllowedResultHost(String host) {
    final normalized = host.toLowerCase();
    return normalized == 'saucenao.com' || normalized == 'www.saucenao.com';
  }

  /// A 200 HTML response can still be a CAPTCHA, rate-limit, or no-match
  /// page. Challenge and limit pages stay classified failures; a no-match
  /// page is an explicit empty success so the UI can show "no results"
  /// instead of a red failure.
  @override
  ReverseImageSearchOutcome? classifyHtml(String html) {
    final normalized = html.toLowerCase();
    if (normalized.contains('daily search limit') ||
        normalized.contains('search limit')) {
      return const ReverseImageSearchFailure(
        code: ReverseImageProviderFailureCode.dailyLimit,
        message: 'SauceNAO daily search limit reached',
        retryable: true,
      );
    }
    if (normalized.contains('too many requests') ||
        normalized.contains('rate limit') ||
        normalized.contains('search rate too high')) {
      return const ReverseImageSearchFailure(
        code: ReverseImageProviderFailureCode.rateLimited,
        message: 'SauceNAO anonymous rate limit reached',
        retryable: true,
        retryAfter: Duration(seconds: 30),
      );
    }
    if (ReverseImageChallengeDetector.isChallengeHtml(html)) {
      return const ReverseImageSearchFailure(
        code: ReverseImageProviderFailureCode.challenge,
        message: 'SauceNAO returned a challenge page',
      );
    }
    if (normalized.contains('no results') ||
        normalized.contains('no matches') ||
        normalized.contains('nothing found') ||
        normalized.contains('no image match') ||
        normalized.contains('没有匹配') ||
        normalized.contains('没有结果')) {
      return const ReverseImageSearchSuccess();
    }
    return null;
  }

  @override
  String mediaTypeFor(String mimeType) {
    final normalized = mimeType.trim().toLowerCase();
    return switch (normalized) {
      'image/jpeg' || 'image/png' || 'image/gif' || 'image/webp' => normalized,
      _ => 'image/png',
    };
  }
}
