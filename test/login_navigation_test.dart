import 'dart:async';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/auth/oauth_providers.dart';
import 'package:parfait/core/auth/credential.dart';
import 'package:parfait/core/auth/oauth_service.dart';
import 'package:parfait/core/network/compat/network_contracts.dart';
import 'package:parfait/core/network/compat/network_policy.dart';
import 'package:parfait/core/network/compat/network_providers.dart';
import 'package:parfait/core/platform/platform_caps.dart';
import 'package:parfait/core/profile/web_profile_session.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/settings/settings_control.dart';
import 'package:parfait/app/widgets/web_navigation_guard.dart';
import 'package:parfait/features/login/login_page.dart';
import 'package:parfait/features/login/login_webview_error_card.dart';
import 'package:parfait/features/login/login_webview_page.dart';

import 'helpers/fake_account.dart';
import 'helpers/fake_settings.dart';
import 'helpers/fake_webview.dart';
import 'helpers/localized_app.dart';
import 'helpers/platform_channels.dart';
import 'helpers/profile_world.dart';
import 'helpers/prompt_host.dart';
import 'helpers/test_preferences.dart';

/// The login page's web view as its platform drives it.
class _WebView {
  _WebView(this.params);

  final PlatformInAppWebViewWidgetCreationParams params;
  final controller = FakeInAppWebViewController();

  /// Asks before a main-frame navigation, as Android does.
  Future<NavigationActionPolicy?> navigate(String url) async =>
      params.shouldOverrideUrlLoading!(
        controller.facade,
        NavigationAction(
          request: URLRequest(url: WebUri(url)),
          isForMainFrame: true,
        ),
      );

  void httpError(String url, int status, {bool mainFrame = true}) =>
      params.onReceivedHttpError!(
        controller.facade,
        WebResourceRequest(url: WebUri(url), isForMainFrame: mainFrame),
        WebResourceResponse(statusCode: status),
      );

  void loadError(
    String url,
    WebResourceErrorType type, {
    bool mainFrame = true,
  }) => params.onReceivedError!(
    controller.facade,
    WebResourceRequest(url: WebUri(url), isForMainFrame: mainFrame),
    WebResourceError(type: type, description: 'failed'),
  );
}

/// Counts beginSession() calls so a test can prove a fatal card restarted
/// the PKCE session instead of just reloading or closing the page.
class _SpyOAuthService extends OAuthService {
  _SpyOAuthService() : super(exchangeTimeout: Duration.zero);

  var beginCount = 0;
  Uri? lastAuthorizeUrl;

  @override
  ({Uri authorizeUrl, String sessionId, String state}) beginSession() {
    beginCount++;
    final session = super.beginSession();
    lastAuthorizeUrl = session.authorizeUrl;
    return session;
  }
}

/// Holds the token exchange until [result] completes.
const _exchanged = OAuthResult(
  accountId: '7',
  credential: Credential(accessToken: 'a', refreshToken: 'r'),
  profile: OAuthUserProfile(userId: 7, name: 'n'),
);

class _HeldExchange extends OAuthService {
  _HeldExchange() : super(exchangeTimeout: Duration.zero);

  final result = Completer<OAuthResult>();

  @override
  Future<OAuthResult> exchangeCode(String code) => result.future;
}

/// Settings storage that fails a fixed number of reads, then succeeds.
/// Retry has to be observable as a real second read, not a rebuild.
/// Taps the error card's diagnostics button and returns what it copied.
Future<String?> _copyDiagnostics(WidgetTester tester) async {
  String? copied;
  mockMethodChannel(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      copied = (call.arguments as Map)['text'] as String;
    }
    return null;
  });
  await tester.tap(find.text('复制诊断信息'));
  await tester.pump();
  return copied;
}

void main() {
  late FakeInAppWebViewPlatform platform;

  setUp(() {
    platform = FakeInAppWebViewPlatform();
    InAppWebViewPlatform.instance = platform;
  });

  Future<_WebView> pumpLoginPage(
    WidgetTester tester, {
    OAuthService? service,
    bool create = false,
    PlatformCaps? caps,
    FakeWebProfileSession? webSession,
  }) async {
    final oauth = service ?? OAuthService(exchangeTimeout: Duration.zero);
    await tester.pumpWidget(
      localizedApp(
        builder: promptHostBuilder,
        overrides: [
          ...accountProviderOverrides(),
          oauthServiceProvider.overrideWithValue(oauth),
          webProfileSessionProvider.overrideWithValue(
            webSession ?? FakeWebProfileSession(),
          ),
          platformCapsProvider.overrideWithValue(
            caps ?? const PlatformCaps(isMacOS: true),
          ),
        ],
        home: LoginWebViewPage(oauthService: oauth, create: create),
      ),
    );
    await tester.pumpAndSettle();
    final webView = _WebView(platform.lastWidget!.params);
    webView.params.onWebViewCreated!(webView.controller.facade);
    await tester.pumpAndSettle();
    return webView;
  }

  testWidgets(
    'subresource errors do not invalidate subsequent Pixiv login navigation',
    (tester) async {
      final webView = await pumpLoginPage(tester);

      webView.httpError(
        'https://s.pximg.net/accounts/assets/app.js',
        404,
        mainFrame: false,
      );
      webView.loadError(
        'https://www.recaptcha.net/recaptcha/enterprise.js',
        WebResourceErrorType.TIMEOUT,
        mainFrame: false,
      );
      await tester.pump();

      expect(
        await webView.navigate(
          'https://accounts.pixiv.net/login?prompt=select_account',
        ),
        NavigationActionPolicy.ALLOW,
      );
      expect(find.byType(LoginWebViewErrorCard), findsNothing);
    },
  );

  testWidgets('carries every destination the Pixiv login page chooses', (
    tester,
  ) async {
    final webView = await pumpLoginPage(tester);

    // Pixiv hands the flow to its own oauth host, to captcha vendors and to
    // third-party identity providers. All of it is one real login.
    const urls = [
      'https://oauth.secure.pixiv.net/auth/authorize',
      'https://accounts.google.com/o/oauth2/v2/auth',
      'https://appleid.apple.com/auth/authorize',
      'https://www.facebook.com/v23.0/dialog/oauth',
      'https://api.weibo.com/oauth2/authorize',
      'https://www.recaptcha.net/recaptcha/enterprise/anchor',
    ];
    for (final url in urls) {
      expect(
        await webView.navigate(url),
        NavigationActionPolicy.ALLOW,
        reason: url,
      );
    }
    await tester.pump();
    expect(find.byType(LoginWebViewErrorCard), findsNothing);
  });

  // The login page must survive the ordinary interruptions of a real sign-in:
  // backgrounding to read a mail code, a blocked side link, and a
  // main-document status code. None of them may kill the PKCE session.
  testWidgets('backgrounding the app keeps the login session usable', (
    tester,
  ) async {
    final webView = await pumpLoginPage(tester);

    // Reading a verification code in a mail app walks the full foreground
    // exit sequence and comes back.
    for (final state in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }

    expect(find.text('页面已暂停，请重新打开'), findsNothing);
    expect(
      await webView.navigate('https://accounts.pixiv.net/login?ref=mail'),
      NavigationActionPolicy.ALLOW,
    );
  });

  testWidgets('a main-document HTTP error stays retryable', (tester) async {
    final webView = await pumpLoginPage(tester);

    webView.httpError('https://accounts.pixiv.net/login', 400);
    await tester.pump();

    expect(find.text('网络错误（HTTP 400 accounts.pixiv.net）'), findsOneWidget);
    expect(find.text('重新打开'), findsNothing);
    expect(
      await webView.navigate('https://accounts.pixiv.net/login?retry=1'),
      NavigationActionPolicy.ALLOW,
    );
  });

  testWidgets('an invalid OAuth callback ends the attempt', (tester) async {
    final webView = await pumpLoginPage(tester);

    expect(
      await webView.navigate('pixiv://account?error=access_denied'),
      NavigationActionPolicy.CANCEL,
    );
    await tester.pump();

    // A consumed verifier cannot complete a sign-in, so the card offers to
    // restart the session in place rather than to dismiss. Browsing itself
    // is not blocked.
    expect(find.text('重新登录'), findsOneWidget);
    expect(find.text('重新打开'), findsNothing);
    expect(find.text('知道了'), findsNothing);

    // The headline is plain copy; the developer reason never shows, only
    // the diagnostics copy carries it.
    expect(find.text('登录链接或授权码无效，请重试'), findsOneWidget);
    expect(find.textContaining('missing code'), findsNothing);
    expect(await _copyDiagnostics(tester), 'missing code');
  });

  testWidgets('leaving during the token exchange drops its outcome', (
    tester,
  ) async {
    // Left while the exchange runs, or once it is back but its save waits
    // behind another account write.
    for (final (fails, queued) in [
      (true, false),
      (false, false),
      (false, true),
    ]) {
      await tester.pumpWidget(const SizedBox());
      final service = _HeldExchange();
      final preferences = GatedPreferences();
      installPreferencesForTest(preferences);
      final webView = await pumpLoginPage(tester, service: service);
      final saves = Completer<void>();
      if (queued) {
        preferences.writeGate = saves.future;
        final container = ProviderScope.containerOf(
          tester.element(find.byType(LoginWebViewPage)),
        );
        await container.read(accountStoreProvider.future);
        final store = container.read(accountStoreProvider.notifier);
        unawaited(store.updateAccount(testerAccount));
      }
      await webView.navigate('pixiv://account?code=abc');
      await tester.pump();
      if (queued) service.result.complete(_exchanged);
      await tester.pump();
      // Left the way the app leaves it: the providers stay.
      unawaited(
        tester
            .state<NavigatorState>(find.byType(Navigator))
            .pushReplacement(
              MaterialPageRoute<void>(builder: (_) => const SizedBox()),
            ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(LoginWebViewPage), findsNothing);
      if (fails) {
        service.result.completeError(StateError('exchange failed'));
      } else if (!queued) {
        service.result.complete(_exchanged);
      }
      saves.complete();
      await tester.pump();
      final reason = 'fails: $fails, queued: $queued';
      expect(tester.takeException(), isNull, reason: reason);
      expect(
        (await storedAccounts().load()).accounts,
        isEmpty,
        reason: 'leaving is a cancel; $reason',
      );
    }
  });

  testWidgets('Windows stops the callback as it starts or lands in history', (
    tester,
  ) async {
    // WebView2 is not asked before navigations (see WebNavigationGuard):
    // the page stops the callback when it starts, and when a server-side
    // redirect only shows up as a history update.
    final webView = await pumpLoginPage(
      tester,
      caps: const PlatformCaps(isWindows: true),
    );
    expect(webView.params.shouldOverrideUrlLoading, isNull);
    final facade = webView.controller.facade;

    webView.params.onLoadStart!(
      facade,
      WebUri('https://accounts.pixiv.net/login'),
    );
    expect(webView.controller.stopCount, 0);

    webView.params.onUpdateVisitedHistory!(
      facade,
      WebUri('pixiv://account?error=access_denied'),
      false,
    );
    await tester.pump();
    expect(webView.controller.stopCount, 1);
    expect(find.text('登录链接或授权码无效，请重试'), findsOneWidget);
  });

  testWidgets('a recoverable error card reloads the page in place', (
    tester,
  ) async {
    final webView = await pumpLoginPage(tester);

    webView.httpError('https://accounts.pixiv.net/login', 400);
    await tester.pump();
    expect(find.text('网络错误（HTTP 400 accounts.pixiv.net）'), findsOneWidget);

    await tester.tap(find.text('重新加载'));
    await tester.pump();

    // Reload re-runs the current document — the route stays put.
    expect(webView.controller.reloadCount, 1);
    expect(find.text('网络错误（HTTP 400 accounts.pixiv.net）'), findsNothing);
    expect(find.byType(LoginWebViewPage), findsOneWidget);
  });

  testWidgets('the fatal card restarts the PKCE session in place', (
    tester,
  ) async {
    final service = _SpyOAuthService();
    final webView = await pumpLoginPage(tester, service: service);
    final controller = webView.controller;
    expect(service.beginCount, 1);
    expect(controller.loadedUrls, ['${service.lastAuthorizeUrl}']);

    expect(
      await webView.navigate('pixiv://account?error=access_denied'),
      NavigationActionPolicy.CANCEL,
    );
    await tester.pump();
    expect(find.text('重新登录'), findsOneWidget);

    await tester.tap(find.text('重新登录'));
    await tester.pump();

    // Restart means a real second PKCE session whose fresh authorize URL is
    // loaded into the same WebView — not a page reopen.
    expect(service.beginCount, 2);
    expect(controller.loadedUrls.last, '${service.lastAuthorizeUrl}');
    expect(controller.reloadCount, 0);
    expect(find.text('重新登录'), findsNothing);
    expect(find.byType(LoginWebViewPage), findsOneWidget);
    // The new session is live: normal Pixiv navigation still proceeds.
    expect(
      await webView.navigate('https://accounts.pixiv.net/login?retry=1'),
      NavigationActionPolicy.ALLOW,
    );
  });

  testWidgets('signup mode fatal card offers reload, never a session restart', (
    tester,
  ) async {
    final webView = await pumpLoginPage(tester, create: true);
    final controller = webView.controller;
    expect(controller.loadedUrls, ['https://accounts.pixiv.net/signup']);

    // Engine detach is the fatal path reachable in signup mode. Detach
    // disables frame production, so resume before asserting the card.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();

    expect(find.text('重新登录'), findsNothing);
    expect(find.text('重新加载'), findsOneWidget);
    await tester.tap(find.text('重新加载'));
    await tester.pump();
    expect(controller.reloadCount, 1);

    // After the reload the fatal flag must be gone too — otherwise a
    // follow-up main-frame failure is swallowed by _reportRecoverable's
    // `if (_fatal) return` guard and the WebView fails silently.
    webView.loadError(
      'https://accounts.pixiv.net/signup',
      WebResourceErrorType.HOST_LOOKUP,
    );
    await tester.pump();
    expect(find.text('页面加载失败'), findsOneWidget);
  });

  testWidgets('error messages carry type and host, never the full URL', (
    tester,
  ) async {
    final webView = await pumpLoginPage(tester);

    webView.loadError(
      'https://accounts.pixiv.net/login?code=secret&state=abc',
      WebResourceErrorType.TIMEOUT,
    );
    await tester.pump();

    // The diagnostics copy is '<type> <host>': the query string must not
    // leak into it.
    expect(find.text('页面加载失败'), findsOneWidget);
    expect(await _copyDiagnostics(tester), 'TIMEOUT accounts.pixiv.net');

    // HTTP errors follow the same '<status> <host>' contract.
    await tester.tap(find.text('知道了'));
    await tester.pump();
    webView.httpError('https://accounts.pixiv.net/login?ref=x', 403);
    await tester.pump();
    expect(find.text('网络错误（HTTP 403 accounts.pixiv.net）'), findsOneWidget);
    expect(find.textContaining('ref=x'), findsNothing);
  });

  testWidgets('login compatibility switch changes the real network policy', (
    tester,
  ) async {
    final policy = NetworkAccessPolicy();
    addTearDown(policy.dispose);
    await tester.pumpWidget(
      localizedApp(
        overrides: [
          networkAccessPolicyProvider.overrideWithValue(policy),
          ...accountProviderOverrides(),
          oauthServiceProvider.overrideWithValue(
            OAuthService(exchangeTimeout: Duration.zero),
          ),
        ],
        home: LoginPage(),
      ),
    );
    await tester.pumpAndSettle();

    expect(policy.mode, NetworkMode.automatic);
    await tester.tap(find.byType(SettingsControl));
    expect(policy.mode, NetworkMode.directOnly);
  });

  group('C11: settings read failure on the login page', () {
    Widget wrap() => ProviderScope(
      // Riverpod 3 retries a failed provider build on its own backoff. That
      // is real app behaviour, but it makes the read count here ambiguous —
      // switch it off so every load is one the page actually asked for.
      retry: (retryCount, error) => null,
      overrides: [
        ...accountProviderOverrides(),
        oauthServiceProvider.overrideWithValue(
          OAuthService(exchangeTimeout: Duration.zero),
        ),
      ],
      child: localizedApp(home: LoginPage()),
    );

    testWidgets('retry performs a real second read and recovers', (
      tester,
    ) async {
      final preferences = GatedPreferences(keys: settingsKeys)
        ..readGate = (Future<void>.error(StateError('disk is gone'))..ignore());
      installPreferencesForTest(preferences);
      await tester.pumpWidget(wrap());
      await tester.pumpAndSettle();

      preferences.readGate = null;
      await tester.tapAndSettle(find.byKey(const Key('settings-load-retry')));

      expect(preferences.reads, 2, reason: 'retry re-reads storage');
      expect(find.byKey(const Key('settings-load-error')), findsNothing);
      expect(
        find.byWidgetPredicate((w) => w is ParfaitButton && w.large),
        findsNWidgets(2),
      );
    });
  });

  testWidgets(
    'non-webview platform launches system browser PKCE and exchanges pasted code',
    (tester) async {
      final launchedUrls = <Uri>[];
      final oauth = _HeldExchange();
      await tester.pumpWidget(
        localizedApp(
          builder: promptHostBuilder,
          overrides: [
            ...accountProviderOverrides(),
            oauthServiceProvider.overrideWithValue(oauth),
            platformCapsProvider.overrideWithValue(
              const PlatformCaps(isLinux: true),
            ),
          ],
          home: LoginWebViewPage(
            oauthService: oauth,
            launchExternal: (url) async {
              launchedUrls.add(url);
              return true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(launchedUrls, hasLength(1));
      expect(launchedUrls.single.host, 'app-api.pixiv.net');
      expect(platform.lastWidget, isNull);

      await tester.enterText(
        find.byType(TextField),
        'pixiv://account/login?code=linux_code_123',
      );
      await tester.tap(find.text('完成登录'));
      await tester.pump();
      expect(find.byType(ParfaitSpinner), findsOneWidget);
      oauth.result.complete(_exchanged);
      await tester.pumpAndSettle();
    },
  );

  test('WebNavigationGuard disables file and content access by default', () {
    final guard = WebNavigationGuard(
      const PlatformCaps(isAndroid: true),
      (_) => false,
    );
    expect(guard.settings.allowFileAccess, isFalse);
    expect(guard.settings.allowContentAccess, isFalse);

    final uploadGuard = WebNavigationGuard(
      const PlatformCaps(isAndroid: true),
      (_) => false,
      allowContentAccess: true,
    );
    expect(uploadGuard.settings.allowFileAccess, isFalse);
    expect(uploadGuard.settings.allowContentAccess, isTrue);
  });

  testWidgets('clears Pixiv auth cookies before initial login load', (
    tester,
  ) async {
    final session = FakeWebProfileSession('PHPSESSID=1_stale');
    final webView = await pumpLoginPage(tester, webSession: session);
    expect(session.clearAuthCount, 1);
    expect(session.cookie, isNull);
    expect(webView.controller.loadedUrls, hasLength(1));
  });

  testWidgets(
    'stalled WebView surfaces recoverable error card with browser and paste fallbacks',
    (tester) async {
      await pumpLoginPage(tester);
      await tester.pump(
        LoginWebViewPage.initialLoadStallTimeout +
            const Duration(milliseconds: 50),
      );
      expect(find.byType(LoginWebViewErrorCard), findsOneWidget);
      expect(find.text('在浏览器打开'), findsOneWidget);
      expect(find.text('粘贴登录链接或授权码'), findsOneWidget);
    },
  );

  testWidgets(
    'manual callback dialog validates inline before popping and keeps user text',
    (tester) async {
      final oauth = _HeldExchange();
      await pumpLoginPage(tester, service: oauth);
      await tester.tapAndSettle(find.byTooltip('粘贴登录链接或授权码'));
      expect(find.byType(ParfaitDialog), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'invalid-input');
      await tester.tapAndSettle(find.text('完成登录'));
      expect(find.byType(ParfaitDialog), findsOneWidget);
      expect(find.text('登录链接或授权码无效，请重试'), findsOneWidget);
      expect(find.text('invalid-input'), findsOneWidget);

      await tester.enterText(
        find.byType(TextField),
        'pixiv://account/login?code=manual_ok_123',
      );
      await tester.tap(find.text('完成登录'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(ParfaitDialog), findsNothing);
      expect(find.byType(ParfaitSpinner), findsOneWidget);
      oauth.result.complete(_exchanged);
      await tester.pumpAndSettle();
    },
  );

  testWidgets('system back navigates WebView history before popping', (
    tester,
  ) async {
    final oauth = OAuthService(exchangeTimeout: Duration.zero);
    await tester.pumpWidget(
      localizedApp(
        builder: promptHostBuilder,
        overrides: [
          ...accountProviderOverrides(),
          oauthServiceProvider.overrideWithValue(oauth),
          webProfileSessionProvider.overrideWithValue(FakeWebProfileSession()),
          platformCapsProvider.overrideWithValue(
            const PlatformCaps(isMacOS: true),
          ),
        ],
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (_) => LoginWebViewPage(oauthService: oauth),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tapAndSettle(find.text('open'));
    final webView = _WebView(platform.lastWidget!.params);
    webView.params.onWebViewCreated!(webView.controller.facade);
    await tester.pumpAndSettle();

    webView.controller.canGoBackValue = true;
    webView.params.onLoadStop!(
      webView.controller.facade,
      WebUri('https://accounts.pixiv.net/login'),
    );
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(webView.controller.goBackCount, 1);
    expect(find.byType(LoginWebViewPage), findsOneWidget);

    webView.controller.canGoBackValue = false;
    webView.params.onUpdateVisitedHistory!(
      webView.controller.facade,
      WebUri('https://accounts.pixiv.net/start'),
      false,
    );
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(LoginWebViewPage), findsNothing);
  });
}
