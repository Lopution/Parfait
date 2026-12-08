import 'reverse_image_engine.dart';
import 'image_input.dart';
import 'multipart_webview_provider.dart';
import 'reverse_image_provider.dart';

/// IQDB zero-config headless provider.
///
/// IQDB is the only major reverse-image engine without Cloudflare in front
/// (verified 2026-09-16), so a plain multipart POST to `https://iqdb.org/`
/// returns the service-rendered result page directly. Documented input
/// limits are stricter than the global ones — JPEG/PNG/GIF, 8192 KiB,
/// 7500×7500 — and are enforced by [ReverseImageEngineSpecs.iqdb] before any
/// request is sent.
///
/// The provider never parses HTML, never keeps image bytes in long-lived
/// memory and never sends Pixiv credentials or identifiers.
class IqdbWebViewProvider extends MultipartHtmlReverseImageProvider {
  IqdbWebViewProvider({
    super.client,
    super.now,
    super.observedAt = '2026-09-16',
  });

  static const _spec = ReverseImageEngineSpecs.iqdb;

  static const int maxResultPageBytes =
      MultipartHtmlReverseImageProvider.defaultMaxResultPageBytes;

  static const int maxRedirectUrlLength =
      MultipartHtmlReverseImageProvider.defaultMaxRedirectUrlLength;

  @override
  String get engineLabel => 'IQDB';

  @override
  Uri get endpointUri => Uri.parse(_spec.uploadEndpoint!);

  @override
  ReverseImageProviderCapability get capability =>
      ReverseImageProviderCapability(
        name: 'IQDB (anonymous WebView search)',
        kind: ReverseImageProviderKind.interactiveWebView,
        enabled: true,
        observedAt: observedAt,
        reason:
            'IQDB accepts anonymous uploads; the result page is '
            'service-rendered and shown in a controlled WebView',
      );

  @override
  ReverseImageSearchFailure? validateInput(OwnedReverseImageInput input) =>
      _spec.supportsInput(input.info)
      ? null
      : const ReverseImageSearchFailure(
          code: ReverseImageProviderFailureCode.unsupportedInput,
          message: 'image does not satisfy IQDB constraints',
        );

  @override
  bool isAllowedResultHost(String host) =>
      _spec.webViewHosts.contains(host.toLowerCase());

  /// A 200 HTML response can still be a challenge or a no-match page. IQDB's
  /// no-match page renders "No relevant matches" — an explicit empty success
  /// so the UI shows "no results" instead of a red failure.
  @override
  ReverseImageSearchOutcome? classifyHtml(String html) {
    if (ReverseImageChallengeDetector.isChallengeHtml(html)) {
      return const ReverseImageSearchFailure(
        code: ReverseImageProviderFailureCode.challenge,
        message: 'IQDB returned a challenge page',
      );
    }
    final normalized = html.toLowerCase();
    if (normalized.contains('no relevant matches') ||
        normalized.contains('no matches')) {
      return const ReverseImageSearchSuccess();
    }
    return null;
  }

  @override
  String mediaTypeFor(String mimeType) {
    final normalized = mimeType.trim().toLowerCase();
    // IQDB only documents JPEG/PNG/GIF; anything else was already rejected by
    // supportsInput, so this fallback is unreachable in practice.
    return switch (normalized) {
      'image/jpeg' || 'image/png' || 'image/gif' => normalized,
      _ => 'image/png',
    };
  }
}
