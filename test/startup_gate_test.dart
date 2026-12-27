import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:parfait/app/motion/motion_tokens.dart';
import 'package:parfait/app/motion/theme_cross_fade.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/core/auth/account.dart';
import 'package:parfait/core/auth/account_repository.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/auth/credential.dart';
import 'package:parfait/core/auth/credential_store.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/core/settings/preference_keys.dart';
import 'package:parfait/features/home/home_page.dart';
import 'package:parfait/features/login/login_page.dart';
import 'package:parfait/app/startup_gate.dart';
import 'package:parfait/features/onboarding/user_agreement_page.dart';
import 'package:parfait/features/onboarding/welcome_page.dart';

import 'dart:async';

import 'helpers/fake_account.dart';
import 'helpers/fake_settings.dart';
import 'helpers/fake_webview.dart';
import 'helpers/localized_app.dart';
import 'helpers/pixiv_router.dart';
import 'helpers/test_preferences.dart';

import 'package:parfait/app/icons/app_icons.dart';

const _guided = AppSettings(
  guideCompleted: true,
  languageTag: 'zh-CN',
  themeCode: AppSettings.systemTheme,
);

const _signedIn = AccountMetadataSnapshot(
  accounts: [Account(id: '100', userId: 100, name: 'tester')],
  currentId: '100',
);

/// The gate over [snapshot] stored, or over metadata no build can parse.
Future<Widget> _wrap({
  AppSettings settings = _guided,
  AccountMetadataSnapshot snapshot = const AccountMetadataSnapshot(
    accounts: [],
  ),
  bool brokenStore = false,
  bool corruptMetadata = false,
  String? initialLocation,
  bool settingsPending = false,
  GoRouter? router,
}) async {
  if (corruptMetadata) {
    await seedCorruptAccounts();
  } else {
    await seedAccounts(snapshot.accounts, currentId: snapshot.currentId);
  }
  router ??= pixivRouter(
    initialLocation ?? (settings.guideCompleted ? '/recommended' : '/welcome'),
  );
  return localizedRouterApp(
    router,
    overrides: [
      credentialStoreProvider.overrideWithValue(
        brokenStore
            ? const _FailingCredentialStore()
            : FakeCredentialStore(
                values: {
                  for (final account in snapshot.accounts)
                    account.id: Credential(
                      accessToken: 'a-${account.id}',
                      refreshToken: 'r-${account.id}',
                    ),
                },
              ),
      ),
    ],
    builder: (context, child) => StartupGate(
      settings: settings,
      router: router!,
      settingsPending: settingsPending,
      child: child!,
    ),
  );
}

class _FailingCredentialStore implements CredentialStore {
  const _FailingCredentialStore();

  @override
  Future<Credential?> read(String accountId) async =>
      throw CredentialStoreException('read', accountId, 'broken');

  @override
  Future<void> write(String accountId, Credential credential) async {}

  @override
  Future<void> delete(String accountId) async {}
}

void main() {
  testWidgets('guide not completed shows the welcome shell', (tester) async {
    await tester.pumpWidget(await _wrap(settings: AppSettings.defaults()));

    expect(find.byType(WelcomePage), findsOneWidget);
    expect(find.text('感谢使用 Parfait'), findsOneWidget);
    expect(find.text('开始'), findsOneWidget);
  });

  testWidgets(
    'login remains visible while first account hydration is pending',
    (tester) async {
      final preferences = GatedPreferences(
        keys: {PreferenceKeys.accounts, PreferenceKeys.accountsCurrent},
      );
      installPreferencesForTest(preferences);
      await seedSettings(_guided);
      final wrapped = await _wrap(initialLocation: '/login');
      preferences
        ..reads = 0
        ..readGate = Completer<void>().future;
      await tester.pumpWidget(wrapped);
      await tester.pumpAndSettle();

      // A slow secure/metadata read must not replace the actionable login
      // surface with StartupGate's full-screen spinner.
      expect(preferences.reads, isPositive, reason: 'accounts are loading');
      expect(find.widgetWithText(ParfaitButton, '登录'), findsOneWidget);
    },
  );

  testWidgets('signed-in cold start from /splash never shows welcome', (
    tester,
  ) async {
    await tester.pumpWidget(
      await _wrap(snapshot: _signedIn, initialLocation: '/splash'),
    );
    // The pending surface is the neutral splash — never WelcomePage.
    expect(find.byType(SplashPage), findsOneWidget);
    expect(find.byType(WelcomePage), findsNothing);

    await tester.pumpAndSettle();
    expect(find.byType(HomePage), findsOneWidget);
    expect(find.byType(WelcomePage), findsNothing);
  });

  testWidgets('guide completed with a usable account shows home', (
    tester,
  ) async {
    await tester.pumpWidget(await _wrap(snapshot: _signedIn));
    await tester.pumpAndSettle();

    expect(find.byType(HomePage), findsOneWidget);
    // The fifth destination is Me; the profile opens from its card.
    expect(find.byIcon(AppIcons.user), findsOneWidget);
  });

  testWidgets('reauth-required current account falls back to login', (
    tester,
  ) async {
    await tester.pumpWidget(
      await _wrap(
        snapshot: const AccountMetadataSnapshot(
          accounts: [
            Account(
              id: '100',
              userId: 100,
              name: 'tester',
              authState: AccountAuthState.reauthRequired,
            ),
          ],
          currentId: '100',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(LoginPage), findsOneWidget);
  });

  testWidgets('unreadable credentials fall back to the re-auth flow', (
    tester,
  ) async {
    await tester.pumpWidget(
      await _wrap(snapshot: _signedIn, brokenStore: true),
    );
    await tester.pumpAndSettle();

    // Keystore failure degrades the account to re-auth required; the gate
    // must not pretend a usable session exists.
    expect(find.byType(LoginPage), findsOneWidget);
    expect(find.byType(HomePage), findsNothing);
  });

  testWidgets('user agreement pushed from login stays reachable', (
    tester,
  ) async {
    final router = pixivRouter('/login');
    await tester.pumpWidget(
      localizedRouterApp(
        router,
        overrides: [
          credentialStoreProvider.overrideWithValue(
            FakeCredentialStore(values: const {}),
          ),
        ],
        builder: (context, child) =>
            StartupGate(settings: _guided, router: router, child: child!),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(LoginPage), findsOneWidget);

    // Pushing the agreement page must not trap the gate: returning a
    // spinner instead of `child` unmounts the Router, whose provider
    // listener is then gone and the gate's scheduled go() can never be
    // consumed — a permanent deadlock on the loading page.
    unawaited(router.push<void>('/user-agreement'));
    await tester.pumpAndSettle();

    expect(find.byType(UserAgreementPage), findsOneWidget);
    expect(find.byType(ParfaitSpinner), findsNothing);
    expect(router.state.uri.path, '/user-agreement');

    // Back lands on the login page the agreement was pushed from.
    router.pop();
    await tester.pumpAndSettle();
    expect(find.byType(LoginPage), findsOneWidget);
  });

  testWidgets('add account survives the gate rebuilding under it', (
    tester,
  ) async {
    final router = pixivRouter('/recommended');
    await tester.pumpWidget(await _wrap(snapshot: _signedIn, router: router));
    await tester.pumpAndSettle();
    unawaited(router.push<void>('/login'));
    await tester.pumpAndSettle();
    final accounts = ProviderScope.containerOf(
      tester.element(find.byType(LoginPage)),
    ).read(accountStoreProvider.notifier);

    // A reload passes through loading to a new value, as a token refresh
    // or a settings write rebuilding the gate mid-OAuth does.
    await accounts.reload();
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/login');
    expect(find.byType(LoginPage), findsOneWidget);

    // Once the WebView reports the account, the login closes back to the
    // page that opened it.
    InAppWebViewPlatform.instance = FakeInAppWebViewPlatform();
    await tester.tap(
      find.byWidgetPredicate((w) => w is ParfaitButton && w.large).last,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('我已开启代理'));
    await tester.pumpAndSettle();
    router.pop(true);
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/recommended');
  });

  testWidgets('an image shared into a cold start stays open until back', (
    tester,
  ) async {
    // Android pushes the share over the splash before the account loads.
    InAppWebViewPlatform.instance = FakeInAppWebViewPlatform();
    final preferences = GatedPreferences();
    installPreferencesForTest(preferences);
    final router = pixivRouter('/splash');
    final wrapped = await _wrap(snapshot: _signedIn, router: router);
    final reading = Completer<void>();
    preferences.readGate = reading.future;
    await tester.pumpWidget(wrapped);
    await tester.pump();
    unawaited(router.push<void>('/reverse-image'));
    await tester.pump();
    reading.complete();
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/reverse-image');

    // Back lands on the splash, which is never a destination.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(HomePage), findsOneWidget);
  });

  testWidgets('corrupt metadata surfaces a retryable error', (tester) async {
    await tester.pumpWidget(await _wrap(corruptMetadata: true));
    await tester.pumpAndSettle();

    expect(find.text('读取账号状态失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    // Retry is the error page's primary action — a filled button, not a
    // low-emphasis text button.
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is ParfaitButton &&
            w.variant == ParfaitButtonVariant.primary &&
            find
                .descendant(of: find.byWidget(w), matching: find.text('重试'))
                .evaluate()
                .isNotEmpty,
      ),
      findsOneWidget,
    );
    expect(find.byType(LoginPage), findsNothing);
    expect(find.byType(HomePage), findsNothing);
  });

  testWidgets(
    'the warm-up runs in-viewport behind the app and keeps it mounted',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: PipelineWarmup(child: _MountProbe())),
      );
      final probe = tester.state(find.byType(_MountProbe));
      final warmups = find.descendant(
        of: find.byType(PipelineWarmup),
        matching: find.byType(Positioned),
      );
      final activeWarmups = tester.widgetList<Positioned>(warmups).toList();
      expect(activeWarmups, isNotEmpty);
      expect(
        activeWarmups.every((w) => (w.left ?? -1) >= 0 && (w.top ?? -1) >= 0),
        isTrue,
      );
      for (var frame = 0; frame < 4; frame++) {
        await tester.pump();
      }

      expect(warmups, findsNothing);
      expect(tester.state(find.byType(_MountProbe)), same(probe));
    },
  );

  testWidgets(
    'SplashPage stays clean on fast starts and surfaces delayed stall cue with liveRegion',
    (tester) async {
      await tester.pumpWidget(localizedApp(home: const SplashPage()));
      expect(find.byType(ParfaitSpinner), findsNothing);
      expect(find.text('启动较慢，正在准备本地数据…'), findsNothing);

      await tester.pump(SplashPage.stallDelay);

      final spinner = tester.widget<ParfaitSpinner>(
        find.byType(ParfaitSpinner),
      );
      expect(spinner.semanticsLabel, '正在加载');
      expect(find.text('启动较慢，正在准备本地数据…'), findsOneWidget);
      expect(
        find.ancestor(
          of: find.text('启动较慢，正在准备本地数据…'),
          matching: find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.liveRegion == true,
          ),
        ),
        findsOneWidget,
      );

      // Re-mount and dispose before stallDelay without advancing the clock so
      // the binding's `!timersPending` invariant catches any uncancelled timer.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(localizedApp(home: const SplashPage()));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'ThemeCrossFade skips snapshot capture on cold-start hydration and fades live switches',
    (tester) async {
      Widget build(Brightness brightness, {required bool enabled}) =>
          Directionality(
            textDirection: TextDirection.ltr,
            child: ThemeCrossFade(
              themeKey: brightness,
              duration: MotionTokens.themeChange,
              curve: MotionTokens.themeChangeCurve,
              enabled: enabled,
              child: ColoredBox(
                color: brightness == Brightness.light
                    ? Colors.white
                    : Colors.black,
                child: const SizedBox.square(dimension: 120),
              ),
            ),
          );

      final snapshotOverlay = find.descendant(
        of: find.byType(ThemeCrossFade),
        matching: find.byType(CustomPaint),
      );

      // Pending settings (enabled: false) -> hydrated settings (enabled: true)
      // switches directly without a splash snapshot overlay.
      await tester.pumpWidget(build(Brightness.light, enabled: false));
      await tester.pumpWidget(build(Brightness.dark, enabled: true));
      await tester.pump(const Duration(milliseconds: 50));
      expect(snapshotOverlay, findsNothing);

      // Subsequent user-initiated theme switch captures & fades the snapshot.
      await tester.pumpWidget(build(Brightness.light, enabled: true));
      await tester.pump(const Duration(milliseconds: 50));
      expect(snapshotOverlay, findsOneWidget);
      await tester.pumpAndSettle();
      expect(snapshotOverlay, findsNothing);
    },
  );

  testWidgets(
    'signed-in go(/login/callback) rescued by StartupGate does not duplicate StatefulNavigationShell key',
    (tester) async {
      final router = pixivRouter('/recommended');
      await tester.pumpWidget(await _wrap(snapshot: _signedIn, router: router));
      await tester.pumpAndSettle();
      expect(find.byType(HomePage), findsOneWidget);

      router.go('/login/callback');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(HomePage), findsOneWidget);

      // Also verify when the shell sits below a pushed root overlay (/me).
      unawaited(router.push('/me'));
      await tester.pumpAndSettle();
      router.go('/login/callback');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(HomePage), findsOneWidget);
    },
  );
}

class _MountProbe extends StatefulWidget {
  const _MountProbe();

  @override
  State<_MountProbe> createState() => _MountProbeState();
}

class _MountProbeState extends State<_MountProbe> {
  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
