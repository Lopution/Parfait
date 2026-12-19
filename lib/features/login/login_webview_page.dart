import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/motion/app_overlays.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/app_snack_bar.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/web_navigation_guard.dart';
import '../../core/auth/account.dart';
import '../../core/auth/account_store.dart';
import '../../core/auth/account_transfer.dart';
import '../../core/auth/account_transfer_service.dart';
import '../../core/auth/oauth_service.dart';
import '../../core/logging/crash_log.dart';
import '../../core/network/local_network_address.dart';
import '../../core/platform/dev_webview_environment.dart';
import '../../core/platform/local_network.dart';
import '../../core/platform/platform_caps.dart';
import '../../core/profile/web_profile_session.dart';

import '../../l10n/context.dart';
import 'login_navigation_decision.dart';
import 'login_webview_error_card.dart';
import '../../app/icons/app_icons.dart';
import '../../app/icons/ui_icons.dart';

/// OAuth login WebView.
///
/// Loads the Pixiv authorize URL for a fresh one-use PKCE session and only
/// treats an exact `pixiv://account?code=...` redirect as a completed login.
///
/// Where the login page navigates in between is Pixiv's business: its own
/// oauth host, a captcha vendor, or a third-party identity provider. The
/// security boundary is the PKCE session and the exact callback match, not a
/// host allowlist — an allowlist can only lag behind Pixiv and break sign-in.
///
/// The callback is caught where [WebNavigationGuard] catches navigations;
/// where that is as a navigation starts (Windows), server-side 302s can skip
/// the event, so the history update runs the same decision as a fallback:
/// the code is already in the URL by then and `pixiv://` cannot load inside
/// the WebView anyway.
class LoginWebViewPage extends ConsumerStatefulWidget {
  const LoginWebViewPage({
    super.key,
    required this.oauthService,
    this.create = false,
    this.title = 'Pixiv',
    this.launchExternal,
    this.stallTimeout = initialLoadStallTimeout,
  });

  /// Main-frame load timeout before surfacing the recoverable fallback card
  /// so a stalled WebView or reCAPTCHA hang never leaves users stranded.
  static const initialLoadStallTimeout = Duration(seconds: 12);

  final OAuthService oauthService;

  /// When true, loads the signup page directly (beta56 register flow).
  final bool create;
  final String title;

  /// Optional external browser launcher hook, primarily for tests.
  final Future<bool> Function(Uri url)? launchExternal;

  /// Initial main-frame stall threshold (injectable for tests).
  final Duration stallTimeout;

  @override
  ConsumerState<LoginWebViewPage> createState() => _LoginWebViewPageState();
}

class _LoginWebViewPageState extends ConsumerState<LoginWebViewPage>
    with WidgetsBindingObserver {
  InAppWebViewController? _controller;
  final _back = WebViewBackController();
  late final WebNavigationGuard _guard;
  final TextEditingController _callbackController = TextEditingController();
  bool _exchanging = false;
  double? _progress;
  String? _error;
  String? _callbackError;

  /// Raw error the card records and copies as diagnostics; `null` when
  /// [_error] is a crafted message with nothing technical behind it.
  Object? _errorDetails;

  /// Whether [_error] describes a state the page cannot navigate out of.
  /// Recoverable errors leave the PKCE session alive so the user can keep
  /// using the same login page.
  bool _fatal = false;
  bool _webView2Missing = false;
  String? _sessionId;

  /// The page a load before any other loads: the signup page or the
  /// current session's authorize URL.
  late Uri _startUrl;

  /// Whether a page has started loading; until then a reload has nothing
  /// to reload and loads [_startUrl] instead.
  bool _loaded = false;
  bool _authCookiesCleared = false;
  Timer? _stallTimer;

  static final Uri _webView2InstallUri = Uri.parse(
    'https://developer.microsoft.com/microsoft-edge/webview2/',
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final caps = ref.read(platformCapsProvider);
    // Signup has no PKCE session; login with PKCE happens afterwards.
    _guard = WebNavigationGuard(
      caps,
      widget.create ? (_) => false : _decideNavigation,
    );
    if (widget.create) {
      _startUrl = Uri.parse('https://accounts.pixiv.net/signup');
    } else {
      // Create exactly one PKCE session for this page. Calling
      // beginSession() while only reading the URL discards the verifier
      // that the next call would need, making the visible authorize URL and
      // exchange state diverge.
      final session = widget.oauthService.beginSession();
      _sessionId = session.sessionId;
      _startUrl = session.authorizeUrl;
    }
    if (caps.isWindows) unawaited(_probeWebView2());
    if (!caps.supportsInAppWebView) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_openExternalBrowser());
      });
    }
  }

  /// WebView2 is a runtime dependency, not bundled: on systems without it
  /// the platform view fails late and silently, so probe up front and show
  /// an actionable install prompt instead.
  Future<void> _probeWebView2() async {
    String? version;
    try {
      version = await WebViewEnvironment.getAvailableVersion();
    } on Object {
      version = null;
    }
    if (!mounted) return;
    final missing = version == null;
    if (missing != _webView2Missing) {
      if (missing) _back.attach(null);
      setState(() => _webView2Missing = missing);
    }
  }

  /// Loads [url], or reloads the current page when it is null.
  ///
  /// The page connects through the system proxy, which may sit on the
  /// local network: without the permission the load would hang until it
  /// times out, so the card reports it at once instead. Every load and
  /// reload checks again; the proxy or the grant may have changed.
  Future<void> _load(Uri? url) async {
    try {
      await ref.read(localNetworkGateProvider).ensureProxy();
    } on LocalNetworkBlocked catch (error) {
      if (!mounted) return;
      _reportRecoverable(context.l10n.errorLocalNetwork, error: error);
      return;
    }
    final controller = _controller;
    if (!mounted || controller == null) return;
    if (url == null) {
      _armStallTimer();
      return controller.reload();
    }
    if (!_authCookiesCleared) {
      _authCookiesCleared = true;
      try {
        await ref.read(webProfileSessionProvider).clearPixivAuthSession();
      } on Object {
        // Non-fatal: login still proceeds if WebView cookie storage is absent.
      }
      if (!mounted || _controller == null) return;
    }
    _loaded = true;
    _armStallTimer();
    await controller.loadUrl(urlRequest: URLRequest(url: WebUri.uri(url)));
  }

  void _armStallTimer() {
    _stallTimer?.cancel();
    if (widget.stallTimeout <= Duration.zero) return;
    _stallTimer = Timer(widget.stallTimeout, () {
      if (!mounted || _fatal || _exchanging || _error != null) return;
      _reportRecoverable(context.l10n.loginWebViewStalled);
    });
  }

  void _cancelStallTimer() {
    _stallTimer?.cancel();
    _stallTimer = null;
  }

  @override
  void dispose() {
    _cancelStallTimer();
    WidgetsBinding.instance.removeObserver(this);
    // Cancellation and page disposal must never leave a live verifier behind,
    // except when handing off to `/login/callback` (e.g. under reduced motion).
    widget.oauthService.discardSession(sessionId: _sessionId, forDispose: true);
    _callbackController.dispose();
    _back.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Leaving the foreground is a normal part of signing in: reading a mail
    // verification code, an identity provider's account chooser, password
    // autofill and a full-screen IME all report inactive/paused/hidden.
    // Discarding the PKCE session there makes the login unusable on return.
    // Only a detached engine can no longer complete the flow.
    if (state != AppLifecycleState.detached) return;
    _abortLogin(context.l10n.loginPageClosed);
  }

  /// Applies [decideLoginNavigation]; returns true when the navigation must
  /// be stopped (callback consumed or invalid).
  bool _decideNavigation(String rawUrl) {
    switch (decideLoginNavigation(widget.oauthService, rawUrl)) {
      case LoginNavExchange(:final code):
        _cancelStallTimer();
        unawaited(_exchange(code));
        return true;
      case LoginNavAbort(:final reason):
        _cancelStallTimer();
        // The callback was consumed with unusable parameters; the verifier
        // cannot be reused for another attempt.
        _abortLogin(context.l10n.loginCallbackInvalid, error: reason);
        return true;
      case LoginNavAllow() || LoginNavIgnore():
        return false;
    }
  }

  void _onReceivedError(
    InAppWebViewController controller,
    WebResourceRequest request,
    WebResourceError error,
  ) {
    // WebView surfaces subresource failures through this callback as well.
    // Only a main-frame failure is worth reporting, and it stays retryable.
    if (request.isForMainFrame == false) return;
    _cancelStallTimer();
    // '<type> <host>' says which host produced the failure without echoing
    // the full URL into the card's details.
    _reportRecoverable(
      context.l10n.loginPageLoadFailed,
      error: describeWebViewFailure(error.type, request.url),
    );
  }

  void _onReceivedHttpError(
    InAppWebViewController controller,
    WebResourceRequest request,
    WebResourceResponse response,
  ) {
    // Android reports HTTP errors for every resource, not just the document.
    // A failed tracker, stylesheet or captcha asset must not discard an
    // otherwise usable PKCE session.
    if (request.isForMainFrame == false) return;
    _cancelStallTimer();
    // A main-document 4xx is routinely a form-validation or risk-control
    // response that the user can retry in place.
    _reportRecoverable(
      context.l10n.loginNetworkError(
        describeWebViewFailure(response.statusCode ?? 'unknown', request.url),
      ),
    );
  }

  void _clearError({bool clearFatal = false, bool startExchanging = false}) =>
      setState(() {
        if (startExchanging) _exchanging = true;
        if (clearFatal) _fatal = false;
        _error = null;
        _errorDetails = null;
      });

  Future<void> _exchange(String code) async {
    if (_exchanging) return;
    _clearError(startExchanging: true);
    try {
      final result = await widget.oauthService.exchangeCode(code);
      if (!mounted) return;
      await ref
          .read(accountStoreProvider.notifier)
          .upsertAccount(
            Account(
              id: result.accountId,
              userId: result.profile.userId,
              name: result.profile.name,
              mailAddress: result.profile.mailAddress,
              profileImageUrl: result.profile.profileImageUrl,
              isPremium: result.profile.isPremium,
            ),
            result.credential,
            // Leaving the page cancels the login, while the save waits too.
            stillWanted: () => mounted,
          );
      if (!mounted) return;
      // The StartupGate reacts to the new usable account and shows Home.
      context.pop(true);
    } on Object catch (error, stackTrace) {
      // The authorization code was already consumed by this exchange.
      CrashLog.record(error, stackTrace);
      // Left during the exchange: dispose discarded the session already.
      if (!mounted) return;
      _abortLogin(context.l10n.loginFailed, error: error);
    }
  }

  /// Ends the login attempt. The PKCE verifier is discarded, so the session
  /// must be rebuilt in place ([_restartLogin]) before sign-in can complete.
  void _abortLogin(String message, {Object? error}) {
    widget.oauthService.discardSession();
    if (!mounted) return;
    setState(() {
      _exchanging = false;
      _error = message;
      _errorDetails = error;
      _fatal = true;
    });
  }

  /// Reports a transient problem without touching the PKCE session. A
  /// form-validation status code or a failed page load must not turn into a
  /// permanently dead WebView.
  void _reportRecoverable(String message, {Object? error}) {
    if (!mounted || _fatal) return;
    setState(() {
      _error = message;
      _errorDetails = error;
    });
  }

  /// Reloads the current document in place. For a recoverable error this
  /// retries the failed page; in signup mode there is no PKCE session, so
  /// it is also the fatal card's only restart action. Clearing `_fatal`
  /// with the card keeps `_reportRecoverable` reporting errors after the
  /// reload — a stale fatal flag would swallow them silently.
  void _reload() {
    _clearError(clearFatal: true);
    unawaited(_load(_loaded ? null : _startUrl));
  }

  /// Restarts the OAuth attempt without leaving the page: beginSession()
  /// discards the dead verifier and the fresh authorize URL is loaded into
  /// the same WebView (or opened externally when no WebView exists).
  void _restartLogin() {
    final session = widget.oauthService.beginSession();
    _sessionId = session.sessionId;
    final authorizeUrl = session.authorizeUrl;
    setState(() {
      _exchanging = false;
      _error = null;
      _errorDetails = null;
      _fatal = false;
      _authCookiesCleared = false;
      _startUrl = authorizeUrl;
    });
    if (!ref.read(platformCapsProvider).supportsInAppWebView) {
      unawaited(_openExternalBrowser());
      return;
    }
    unawaited(_load(authorizeUrl));
  }

  Future<bool> _defaultLaunchExternal(Uri url) =>
      launchUrl(url, mode: LaunchMode.externalApplication);

  Future<void> _openExternalBrowser() async {
    bool launched;
    try {
      launched = await (widget.launchExternal ?? _defaultLaunchExternal)(
        _startUrl,
      );
    } on Object {
      launched = false;
    }
    if (!mounted || launched) return;
    showAppSnackBar(context, context.l10n.loginBrowserLaunchFailed);
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (!mounted || text == null || text.trim().isEmpty) return;
    _callbackController.text = text.trim();
    if (_callbackError != null) setState(() => _callbackError = null);
  }

  VoidCallback? _manualCallbackAction(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final isUrl =
        trimmed.startsWith('pixiv://') ||
        trimmed.startsWith('https://') ||
        trimmed.startsWith('http://');
    if (!isUrl && tryParseTransferInput(trimmed) != null) {
      // Bare refresh_token, peer JSON export, or Parfait envelope: exchange
      // via refreshSession without touching or aborting the active PKCE session.
      return () => unawaited(_importManualToken(trimmed));
    }
    final uri = normalizeManualPixivCallbackUri(trimmed);
    return uri == null ? null : () => _decideNavigation(uri.toString());
  }

  void _submitManualCallback(String raw) {
    final action = _manualCallbackAction(raw);
    if (action == null) {
      if (mounted) {
        setState(() => _callbackError = context.l10n.loginCallbackInvalid);
      }
      return;
    }
    if (_callbackError != null) setState(() => _callbackError = null);
    action();
  }

  Future<void> _importManualToken(String raw) async {
    if (_exchanging) return;
    _cancelStallTimer();
    _clearError(startExchanging: true);
    try {
      await ref.read(accountTransferServiceProvider).importText(raw);
      if (!mounted) return;
      context.pop(true);
    } on AccountTransferException catch (error) {
      if (!mounted) return;
      setState(() => _exchanging = false);
      final l10n = context.l10n;
      final message = switch (error.code) {
        AccountTransferErrorCode.credentialInvalid =>
          l10n.accountTransferCredentialInvalid,
        AccountTransferErrorCode.verificationUnavailable =>
          l10n.accountTransferVerificationUnavailable,
        AccountTransferErrorCode.storageFailure =>
          l10n.accountTransferStorageFailure,
        _ => l10n.accountTransferCorrupt,
      };
      showAppSnackBar(context, message);
    } on Object catch (error, stackTrace) {
      CrashLog.record(error, stackTrace);
      if (!mounted) return;
      setState(() => _exchanging = false);
      showAppSnackBar(context, context.l10n.loginFailed);
    }
  }

  Widget _callbackField(
    BuildContext context, {
    bool autofocus = false,
    bool enabled = true,
    String? errorText,
    required VoidCallback onClearError,
    required ValueChanged<String> onSubmitted,
  }) => ParfaitTextField(
    controller: _callbackController,
    autofocus: autofocus,
    enabled: enabled,
    hintText: context.l10n.loginCallbackHint,
    errorText: errorText,
    onChanged: (_) => onClearError(),
    suffix: ParfaitButton.iconCircle(
      icon: AppIcons.paste,
      tooltip: context.l10n.loginPasteCallback,
      onPressed: enabled
          ? () => unawaited(
              _pasteFromClipboard().then((_) {
                if (context.mounted) onClearError();
              }),
            )
          : null,
    ),
    onSubmitted: onSubmitted,
  );

  Future<void> _showManualCallbackDialog(BuildContext context) async {
    String? errorText;
    final action = await showAppDialog<VoidCallback>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          void submit(String raw) {
            final parsed = _manualCallbackAction(raw);
            if (parsed == null) {
              setDialogState(
                () => errorText = dialogContext.l10n.loginCallbackInvalid,
              );
              return;
            }
            Navigator.of(dialogContext).pop(parsed);
          }

          return ParfaitDialog(
            title: Text(dialogContext.l10n.loginPasteCallback),
            content: _callbackField(
              dialogContext,
              autofocus: true,
              errorText: errorText,
              onClearError: () {
                if (errorText != null) setDialogState(() => errorText = null);
              },
              onSubmitted: submit,
            ),
            actions: [
              ParfaitButton.quiet(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text(dialogContext.l10n.cancel),
              ),
              ParfaitButton.primary(
                onPressed: () => submit(_callbackController.text),
                child: Text(dialogContext.l10n.loginCompleteButton),
              ),
            ],
          );
        },
      ),
    );
    if (action != null && mounted) action();
  }

  Widget _webView() => InAppWebView(
    webViewEnvironment: DevWebViewEnvironmentHolder.resolveForWebView(),
    // No initialUrlRequest: the first load goes through [_load] and its
    // local network check like every other.
    initialSettings: _guard.settings,
    onWebViewCreated: (controller) {
      _controller = controller;
      _back.attach(controller);
      unawaited(_load(_startUrl));
    },
    shouldOverrideUrlLoading: _guard.shouldOverrideUrlLoading,
    onLoadStart: _guard.onLoadStart,
    onLoadStop: (controller, url) {
      _cancelStallTimer();
      unawaited(_back.sync());
    },
    onUpdateVisitedHistory: (controller, url, isReload) {
      if (!_guard.beforeLoad) _guard.stopAsStarted(controller, url);
      unawaited(_back.sync());
    },
    onProgressChanged: (controller, progress) {
      if (progress >= 100) _cancelStallTimer();
      if (mounted) setState(() => _progress = progress / 100.0);
    },
    onReceivedError: _onReceivedError,
    onReceivedHttpError: _onReceivedHttpError,
  );

  Widget _devWebViewErrorView(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      spacing: ParfaitSpacing.md,
      children: [
        const Icon(AppIcons.globeOff, size: 56),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: ParfaitSpacing.xl),
          child: Text(
            '${DevWebViewEnvironmentHolder.initError ?? 'Dev WebView2 environment unavailable'}',
            textAlign: TextAlign.center,
          ),
        ),
        ParfaitButton.primary(
          onPressed: _openExternalBrowser,
          icon: AppIcons.externalLink,
          child: Text(context.l10n.openInBrowser),
        ),
      ],
    ),
  );

  Widget _centeredScroll(
    double maxWidth,
    double spacing,
    List<Widget> children,
  ) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(ParfaitSpacing.xl),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: spacing,
          children: children,
        ),
      ),
    ),
  );

  void _openManualCallbackDialog() =>
      unawaited(_showManualCallbackDialog(context));

  Widget _webView2Prompt(BuildContext context) =>
      _centeredScroll(440, ParfaitSpacing.sm, [
        const Icon(AppIcons.globeOff, size: 56),
        Text(context.l10n.loginWebView2Missing, textAlign: TextAlign.center),
        const SizedBox(height: ParfaitSpacing.sm),
        ParfaitButton.primary(
          icon: AppIcons.externalLink,
          onPressed: () => unawaited(
            launchUrl(
              _webView2InstallUri,
              mode: LaunchMode.externalApplication,
            ),
          ),
          child: Text(context.l10n.loginInstallWebView2),
        ),
        ParfaitButton.tonal(
          icon: AppIcons.externalLink,
          onPressed: _openExternalBrowser,
          child: Text(context.l10n.openInBrowser),
        ),
        if (!widget.create)
          ParfaitButton.tonal(
            icon: AppIcons.paste,
            onPressed: _exchanging ? null : _openManualCallbackDialog,
            child: Text(context.l10n.loginPasteCallback),
          ),
        ParfaitButton.quiet(
          icon: UiIcons.refresh,
          onPressed: () => unawaited(_probeWebView2()),
          child: Text(context.l10n.retry),
        ),
      ]);

  Widget _externalBrowserView(BuildContext context) {
    final l10n = context.l10n;
    return _centeredScroll(480, ParfaitSpacing.md, [
      const Icon(AppIcons.externalLink, size: 56),
      Text(
        l10n.loginExternalTitle,
        style: ParfaitTheme.typographyOf(context).titleLarge,
        textAlign: TextAlign.center,
      ),
      Text(l10n.loginExternalDescription, textAlign: TextAlign.center),
      ParfaitButton.primary(
        onPressed: _openExternalBrowser,
        icon: AppIcons.externalLink,
        child: Text(l10n.openInBrowser),
      ),
      if (widget.create)
        ParfaitButton.tonal(
          onPressed: () => context.pushReplacement('/login/web'),
          child: Text(l10n.login),
        )
      else ...[
        const SizedBox(height: ParfaitSpacing.sm),
        _callbackField(
          context,
          enabled: !_exchanging,
          errorText: _callbackError,
          onClearError: () {
            if (_callbackError != null) setState(() => _callbackError = null);
          },
          onSubmitted: _submitManualCallback,
        ),
        ParfaitButton.tonal(
          loading: _exchanging,
          onPressed: _exchanging
              ? null
              : () => _submitManualCallback(_callbackController.text),
          child: Text(l10n.loginCompleteButton),
        ),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final supportsWebView = ref
        .watch(platformCapsProvider)
        .supportsInAppWebView;
    final webViewActive =
        supportsWebView &&
        !DevWebViewEnvironmentHolder.isUnavailableInDevWindows() &&
        !_webView2Missing;
    return webViewPopScope(
      back: _back,
      enabled: webViewActive && !_fatal && !_exchanging,
      isEnabled: () => mounted && !_webView2Missing && !_fatal && !_exchanging,
      onGoBack: () {
        if (mounted && _error != null && !_fatal) _clearError();
      },
      child: ParfaitScaffold(
        appBar: AppTopBar(
          title: Text(widget.title),
          actions: [
            ParfaitButton.iconCircle(
              icon: AppIcons.externalLink,
              tooltip: context.l10n.openInBrowser,
              onPressed: _openExternalBrowser,
            ),
            if (supportsWebView && !widget.create)
              ParfaitButton.iconCircle(
                icon: AppIcons.paste,
                tooltip: context.l10n.loginPasteCallback,
                onPressed: _exchanging ? null : _openManualCallbackDialog,
              ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(2),
            child: _progress != null && _progress! < 1.0
                ? ParfaitProgressBar(value: _progress, height: 2)
                : const SizedBox(height: ParfaitSpacing.xxs),
          ),
        ),
        body: Stack(
          children: [
            if (!supportsWebView)
              _externalBrowserView(context)
            else if (DevWebViewEnvironmentHolder.isUnavailableInDevWindows())
              _devWebViewErrorView(context)
            else if (_webView2Missing)
              _webView2Prompt(context)
            else
              _webView(),
            if (_exchanging && supportsWebView)
              // This opaque black scrim is a deliberate replica loading
              // surface, independent of the app theme brightness.
              const ColoredBox(
                color: Color(0x61000000),
                child: Center(child: ParfaitSpinner()),
              ),
            // Shared error surface — the card owns the action-set contract:
            // recoverable → reload + dismiss; fatal → restart the dead PKCE
            // session in place (signup mode has no session, so it can only
            // reload the document).
            if (_error != null)
              LoginWebViewErrorCard(
                message: _error!,
                error: _errorDetails,
                fatal: _fatal,
                signup: widget.create,
                onReload: _reload,
                onRestart: _restartLogin,
                onOpenInBrowser: _openExternalBrowser,
                onPasteCallback: widget.create
                    ? null
                    : _openManualCallbackDialog,
                onDismiss: _clearError,
              ),
          ],
        ),
      ),
    );
  }
}
