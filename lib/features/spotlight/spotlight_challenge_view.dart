import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/ui/ui.dart';
import '../../app/widgets/feed/feed_states.dart';
import '../../app/widgets/web_navigation_guard.dart';
import '../../core/platform/android_intent_channel.dart';
import '../../core/platform/dev_webview_environment.dart';
import '../../core/platform/platform_caps.dart';
import '../../core/settings/settings_controller.dart';
import '../../core/spotlight/article_parser.dart';
import '../../core/spotlight/spotlight_article_controller.dart';
import '../../core/spotlight/spotlight_models.dart';
import '../../core/spotlight/spotlight_repository.dart';
import '../../l10n/context.dart';
import '../../app/icons/app_icons.dart';

enum _ChallengePhase { verifying, interactive, failed, unsupported }

/// Loads a pixivision article through the browser engine when Cloudflare
/// answers plain HTTP with a managed challenge.
///
/// The page first loads in a headless WebView (the way Mihon's Cloudflare
/// interceptor clears challenges off-screen) while the native loading state
/// stays visible. If the challenge has not cleared after
/// [automaticTimeout], it needs a tap: the same WebView is handed to an
/// on-screen widget so the user can finish it. Either way the rendered
/// article's HTML goes through the regular parser and [contentBuilder].
class SpotlightChallengeView extends ConsumerStatefulWidget {
  const SpotlightChallengeView({
    super.key,
    required this.uri,
    required this.contentBuilder,
  });

  /// Already validated by [PixivSpotlightRepository.articleUri].
  final Uri uri;
  final Widget Function(SpotlightArticleBody body) contentBuilder;

  static const automaticTimeout = Duration(seconds: 15);

  /// How often the document is probed while the challenge runs; page-finish
  /// events alone miss challenges that swap the document by script.
  static const probeInterval = Duration(seconds: 1);

  @override
  ConsumerState<SpotlightChallengeView> createState() =>
      _SpotlightChallengeViewState();
}

class _SpotlightChallengeViewState
    extends ConsumerState<SpotlightChallengeView> {
  /// True once the article element is in the document and Cloudflare's
  /// challenge options object is gone. Cheap, so it can run every second;
  /// the full HTML is read only once this passes.
  static const _articleReadyProbe =
      "document.querySelector('article') !== null && "
      "typeof window._cf_chl_opt === 'undefined'";

  HeadlessInAppWebView? _headless;
  InAppWebViewController? _controller;
  final _back = WebViewBackController();
  Timer? _timeout;
  Timer? _probe;
  var _phase = _ChallengePhase.verifying;
  SpotlightArticleBody? _body;
  var _attempt = 0;
  var _probing = false;

  /// Set once the headless WebView moved into the on-screen widget, which
  /// then owns (and disposes) it.
  var _handedOver = false;
  late WebNavigationGuard _guard;

  static bool _stopsMainFrame(String rawUrl) {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return true;
    return uri.scheme.toLowerCase() != 'https' ||
        uri.host.toLowerCase() != 'www.pixivision.net';
  }

  static bool _isVerifiedArticleUrl(String? rawUrl) {
    if (rawUrl == null || rawUrl.isEmpty) return false;
    try {
      PixivSpotlightRepository.articleUri(rawUrl);
      return true;
    } on Object {
      return false;
    }
  }

  InAppWebViewSettings _buildSettings() => InAppWebViewSettings(
    javaScriptEnabled: true,
    useShouldOverrideUrlLoading: _guard.beforeLoad,
    allowFileAccess: false,
    allowContentAccess: false,
    userAgent: PixivSpotlightRepository.articleUserAgent,
    // The desktop document, zoomed out to fit the phone while the user
    // completes a challenge.
    useWideViewPort: true,
    loadWithOverviewMode: true,
    supportZoom: true,
    builtInZoomControls: true,
    displayZoomControls: false,
  );

  @override
  void initState() {
    super.initState();
    _guard = WebNavigationGuard(
      ref.read(platformCapsProvider),
      _stopsMainFrame,
    );
    _begin();
  }

  @override
  void dispose() {
    _stopTimers();
    _back.dispose();
    _releaseHeadless();
    super.dispose();
  }

  void _begin() {
    _back.attach(null);
    if (!ref.read(platformCapsProvider).supportsInAppWebView) {
      _phase = _ChallengePhase.unsupported;
      _handedOver = false;
      _controller = null;
      return;
    }
    if (DevWebViewEnvironmentHolder.isUnavailableInDevWindows()) {
      _phase = _ChallengePhase.failed;
      _handedOver = false;
      _controller = null;
      return;
    }
    final languageTag = ref.read(settingsProvider).value?.languageTag;
    _phase = _ChallengePhase.verifying;
    _handedOver = false;
    _controller = null;
    _headless = HeadlessInAppWebView(
      webViewEnvironment: DevWebViewEnvironmentHolder.resolveForWebView(),
      initialUrlRequest: URLRequest(
        url: WebUri.uri(widget.uri),
        headers: {'Accept-Language': languageTag ?? 'zh-CN'},
      ),
      initialSettings: _buildSettings(),
      shouldOverrideUrlLoading: _guard.shouldOverrideUrlLoading,
      onLoadStart: _guard.onLoadStart,
      onUpdateVisitedHistory: (controller, url, _) {
        if (!_guard.beforeLoad) _guard.stopAsStarted(controller, url);
      },
      onWebViewCreated: (controller) => _controller = controller,
      onLoadStop: (controller, _) => unawaited(_inspect()),
      onReceivedError: _onReceivedError,
    );
    unawaited(_headless!.run());
    _timeout = Timer(SpotlightChallengeView.automaticTimeout, _promote);
    _probe = Timer.periodic(
      SpotlightChallengeView.probeInterval,
      (_) => unawaited(_inspect()),
    );
  }

  void _onReceivedError(
    InAppWebViewController controller,
    WebResourceRequest request,
    WebResourceError error,
  ) {
    if (request.isForMainFrame == false) return;
    _fail();
  }

  Future<void> _inspect() async {
    final controller = _controller;
    if (controller == null || _probing || _body != null) return;
    if (_phase == _ChallengePhase.failed) return;
    _probing = true;
    try {
      final currentUrl = await controller.getUrl();
      if (!_isVerifiedArticleUrl(currentUrl?.toString())) return;
      final ready = await controller.evaluateJavascript(
        source: _articleReadyProbe,
      );
      if (ready != true) return;
      final html = await controller.evaluateJavascript(
        source: 'document.documentElement.outerHTML',
      );
      if (html is! String || !mounted) return;
      final body = parseSpotlightArticle(html);
      _stopTimers();
      ref.read(spotlightWebSessionProvider.notifier).markVerified();
      setState(() => _body = body);
      _releaseHeadless();
    } on Object {
      // Mid-navigation the controller can reject a script while the
      // challenge swaps documents; the next probe or the timeout decides.
    } finally {
      _probing = false;
    }
  }

  /// The challenge did not clear on its own: show the same WebView.
  void _promote() {
    if (!mounted || _body != null || _phase != _ChallengePhase.verifying) {
      return;
    }
    setState(() => _phase = _ChallengePhase.interactive);
  }

  void _fail() {
    if (!mounted || _body != null) return;
    _stopTimers();
    _back.attach(null);
    setState(() => _phase = _ChallengePhase.failed);
    _releaseHeadless();
  }

  void _retry() {
    _releaseHeadless();
    setState(() {
      _attempt++;
      _begin();
    });
  }

  void _stopTimers() {
    _timeout?.cancel();
    _probe?.cancel();
  }

  /// Disposes the headless WebView unless the on-screen widget took it over;
  /// that widget disposes it when it leaves the tree.
  void _releaseHeadless() {
    final headless = _headless;
    _headless = null;
    if (headless != null && !_handedOver) unawaited(headless.dispose());
  }

  void _openInBrowser() => unawaited(
    ref.read(outboundUrlOpenerProvider).openExternal(widget.uri.toString()),
  );

  @override
  Widget build(BuildContext context) {
    if (_body case final body?) return widget.contentBuilder(body);
    return switch (_phase) {
      _ChallengePhase.verifying => _verifying(context),
      _ChallengePhase.interactive => _interactive(context),
      _ChallengePhase.failed => _failed(context),
      _ChallengePhase.unsupported => _unsupported(context),
    };
  }

  Widget _verifying(BuildContext context) => Stack(
    children: [
      const FeedLoading(),
      Positioned(
        left: ParfaitSpacing.lg,
        right: ParfaitSpacing.lg,
        bottom: ParfaitSpacing.xl,
        child: SafeArea(
          top: false,
          child: Text(
            context.l10n.spotlightChallengeVerifying,
            textAlign: TextAlign.center,
            style: ParfaitTheme.of(context).typography.bodySmall,
          ),
        ),
      ),
    ],
  );

  Widget _interactive(BuildContext context) {
    final l10n = context.l10n;
    final actions = [
      ParfaitButton.quiet(
        onPressed: _openInBrowser,
        child: Text(l10n.openInBrowser),
      ),
      ParfaitButton.quiet(onPressed: _fail, child: Text(l10n.cancel)),
    ];
    return webViewPopScope(
      back: _back,
      child: Column(
        children: [
          ColoredBox(
            color: ParfaitTheme.of(context).colors.surfaces.group,
            child: Padding(
              // The last label, not its 8dp quiet padding, ends on the margin.
              padding: const EdgeInsetsDirectional.fromSTEB(
                ParfaitSpacing.lg,
                ParfaitSpacing.sm,
                ParfaitSpacing.sm,
                ParfaitSpacing.sm,
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  if (constraints.maxWidth < 400) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(l10n.spotlightChallengeManual),
                        Wrap(alignment: WrapAlignment.end, children: actions),
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: Text(l10n.spotlightChallengeManual)),
                      ...actions,
                    ],
                  );
                },
              ),
            ),
          ),
          Expanded(
            child: InAppWebView(
              key: ValueKey(_attempt),
              webViewEnvironment:
                  DevWebViewEnvironmentHolder.resolveForWebView(),
              headlessWebView: _headless,
              initialSettings: _buildSettings(),
              shouldOverrideUrlLoading: _guard.shouldOverrideUrlLoading,
              onLoadStart: _guard.onLoadStart,
              onUpdateVisitedHistory: (controller, url, _) {
                if (!_guard.beforeLoad) _guard.stopAsStarted(controller, url);
                unawaited(_back.sync());
              },
              onWebViewCreated: (controller) {
                _handedOver = true;
                _controller = controller;
                _back.attach(controller);
              },
              onLoadStop: (controller, _) {
                unawaited(_inspect());
                unawaited(_back.sync());
              },
              onReceivedError: _onReceivedError,
            ),
          ),
        ],
      ),
    );
  }

  Widget _failed(BuildContext context) {
    final l10n = context.l10n;
    return SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(ParfaitSpacing.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                AppIcons.globeOff,
                size: 48,
                color: ParfaitTheme.of(context).colors.textSecondary,
              ),
              const SizedBox(height: ParfaitSpacing.md),
              Text(l10n.spotlightChallengeFailed, textAlign: TextAlign.center),
              const SizedBox(height: ParfaitSpacing.md),
              StateActionButton(label: l10n.retry, onPressed: _retry),
              ParfaitButton.quiet(
                icon: AppIcons.externalLink,
                onPressed: _openInBrowser,
                child: Text(l10n.openInBrowser),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _unsupported(BuildContext context) {
    final l10n = context.l10n;
    return SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(ParfaitSpacing.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                AppIcons.externalLink,
                size: 48,
                color: ParfaitTheme.of(context).colors.textSecondary,
              ),
              const SizedBox(height: ParfaitSpacing.md),
              Text(
                l10n.spotlightExternalBrowserHint,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: ParfaitSpacing.lg),
              ParfaitButton.primary(
                icon: AppIcons.externalLink,
                onPressed: _openInBrowser,
                child: Text(l10n.openInBrowser),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
