import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/core/auth/account.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/auth/account_transfer.dart';
import 'package:parfait/core/auth/account_transfer_service.dart';
import 'package:parfait/core/auth/credential.dart';
import 'package:parfait/core/translation/translation_service.dart';
import 'package:parfait/core/translation/translation_credentials.dart';
import 'package:parfait/core/image/image_worker_providers.dart';
import 'package:parfait/core/network/compat/network_contracts.dart'
    show PixivDestinationPurpose, PixivDestinationRegistry;
import 'package:parfait/core/network/compat/network_policy.dart';
import 'package:parfait/core/network/compat/pixiv_network_factory.dart'
    show PixivNetworkFactory, PixivPolicyHttpClient;
import 'package:parfait/core/network/compat/network_providers.dart';
import 'package:parfait/core/download/naming_rule.dart';
import 'package:parfait/core/download/download_manager.dart';
import 'package:parfait/core/download/download_providers.dart';
import 'package:parfait/core/download/download_sink.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/core/settings/settings_controller.dart';
import 'package:parfait/core/platform/account_transfer_clipboard.dart';
import 'package:parfait/features/settings/network_settings_page.dart';
import 'package:parfait/features/settings/saf_tree_name.dart';
import 'package:parfait/features/settings/settings_page.dart';
import 'package:parfait/features/settings/me_dashboard_page.dart';
import 'package:parfait/l10n/app_localizations_zh.dart';
import 'package:parfait/app/motion/removal.dart';
import 'package:parfait/app/theme/replica_theme.dart';
import 'package:parfait/app/theme/system_colors.dart';
import 'package:parfait/app/widgets/settings/settings_choice_tile.dart';
import 'package:parfait/app/widgets/settings/theme_preview_cards.dart';

import 'helpers/download_world.dart';
import 'helpers/fake_account.dart';
import 'helpers/image_network.dart';
import 'helpers/restricted_compat_support.dart' show FakeResolver;
import 'helpers/settings_world.dart';
import 'helpers/prompt_host.dart';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:go_router/go_router.dart';
import 'package:parfait/core/network/data_worker.dart';
import 'package:parfait/app/app.dart';

import 'helpers/localized_app.dart';
import 'helpers/platform_channels.dart';
import 'helpers/view_size.dart';
import 'helpers/pixiv_router.dart';
import 'helpers/test_preferences.dart';
import 'helpers/waits.dart';

import 'package:parfait/app/icons/app_icons.dart';

class _TransferClipboard implements TransferClipboard {
  String? text;
  int writeCount = 0;
  bool sensitiveMarkSupported = true;

  @override
  Future<void> write(String value, {required Duration clearAfter}) async {
    text = value;
    writeCount++;
  }

  @override
  Future<TransferClipboardContent?> read() async => null;

  @override
  Future<bool> clearIfCurrent(String fingerprint) async => false;

  @override
  Future<TransferClipboardCapabilities> capabilities() async =>
      TransferClipboardCapabilities(
        sensitiveMarkSupported: sensitiveMarkSupported,
      );
}

class _UnusedTransferVerifier implements TransferCredentialVerifier {
  @override
  Future<VerifiedTransferAccount> verify(TransferAccountPayload payload) =>
      throw StateError('not used by export test');
  @override
  Future<VerifiedTransferAccount> verifyRefreshToken(String refreshToken) =>
      throw StateError('not used by export test');
}

/// The network settings page over the base settings and [overrides], on a
/// tall surface that builds every lazy row so ensureVisible-based scrolling
/// stays legal.
Future<void> _pumpNetworkSettings(
  WidgetTester tester, {
  List<Override> overrides = const [],
}) async {
  await seedSettings(baseTestSettings());
  await tester.pumpWidget(
    localizedApp(
      overrides: overrides,
      builder: promptHostBuilder,
      home: const NetworkSettingsPage(),
    ),
  );
  await tester.pump();
  setViewSize(tester, const Size(800, 4800));
  await tester.pump();
}

Future<void> _pumpPage(
  WidgetTester tester,
  Widget page, {
  List<Override> overrides = const [],
  Size? size,
  bool settle = true,
}) async {
  if (size != null) setViewSize(tester, size);
  await tester.pumpWidget(
    localizedApp(overrides: overrides, builder: promptHostBuilder, home: page),
  );
  await (settle ? tester.pumpAndSettle() : tester.pump());
}

Future<void> _scrollTap(WidgetTester tester, Finder finder) async {
  await _scrollCentered(tester, finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// The account settings page signed in to account 42, exporting through
/// [clipboard].
Future<void> _pumpAccountSettings(
  WidgetTester tester,
  _TransferClipboard clipboard, {
  List<Override> overrides = const [],
}) async {
  await seedAccounts([
    const Account(id: '42', userId: 42, name: 'tester'),
  ], currentId: '42');
  await seedSettings(baseTestSettings());
  await tester.pumpWidget(
    localizedApp(
      overrides: [
        ...accountProviderOverrides(
          credentialStore: FakeCredentialStore(
            values: const {
              '42': Credential(accessToken: 'access', refreshToken: 'refresh'),
            },
          ),
        ),
        accountTransferServiceProvider.overrideWith(
          (ref) => AccountTransferService(
            accountStore: ref.read(accountStoreProvider.notifier),
            credentialStore: ref.read(credentialStoreProvider),
            verifier: _UnusedTransferVerifier(),
            clipboard: clipboard,
          ),
        ),
        ...overrides,
      ],
      builder: promptHostBuilder,
      home: AccountSettingsPage(),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('settings read failures expose a retryable UI', (tester) async {
    installPreferencesForTest(
      GatedPreferences(keys: settingsKeys)
        ..readGate = (Future<void>.error(StateError('settings unavailable'))
          ..ignore()),
    );
    await _pumpPage(tester, const ThemeSettingsPage());
    expect(find.byKey(const Key('settings-load-error')), findsOneWidget);
    expect(find.byKey(const Key('settings-load-retry')), findsOneWidget);
  });

  testWidgets('account rows never show the email; each shows its own ID', (
    tester,
  ) async {
    const account = Account(
      id: '42',
      userId: 42,
      name: 'tester',
      mailAddress: 'private@example.invalid',
    );
    for (final (page, id) in const [
      (MeDashboardPage(), '用户 ID：42'),
      (AccountSettingsPage(), '账号 ID：42'),
    ]) {
      await seedAccounts(const [account], currentId: account.id);
      await seedSettings(baseTestSettings());
      await tester.pumpWidget(const SizedBox());
      await _pumpPage(
        tester,
        page,
        overrides: [
          credentialStoreProvider.overrideWithValue(
            FakeCredentialStore(
              values: const {
                '42': Credential(accessToken: 'a', refreshToken: 'r'),
              },
            ),
          ),
        ],
      );
      expect(find.text(id), findsOneWidget, reason: '$page');
      expect(find.text('private@example.invalid'), findsNothing);
    }
  });

  testWidgets(
    'account switch spins the target row and disables the list mid-commit',
    (tester) async {
      final preferences = GatedPreferences();
      installPreferencesForTest(preferences);
      await seedAccounts(const [
        Account(id: '1', userId: 1, name: 'first'),
        Account(id: '2', userId: 2, name: 'second'),
      ], currentId: '1');
      await seedSettings(baseTestSettings());
      final writing = Completer<void>();
      preferences.writeGate = writing.future;
      await _pumpPage(
        tester,
        const AccountSettingsPage(),
        overrides: [
          credentialStoreProvider.overrideWithValue(FakeCredentialStore()),
        ],
      );
      ParfaitRow row(String name) =>
          tester.widget<ParfaitRow>(find.widgetWithText(ParfaitRow, name));

      expect(
        find.ancestor(
          of: find.widgetWithText(ParfaitRow, 'first'),
          matching: find.byType(Removable),
        ),
        findsOneWidget,
      );
      expect(row('first').onTap, isNull);
      expect(row('first').selected, isTrue);

      await tester.tap(find.text('second'));
      await tester.pump();
      expect(find.byType(ParfaitSpinner), findsOneWidget);
      expect(row('first').onTap, isNull);
      expect(row('second').onTap, isNull);
      expect(
        tester
            .widgetList<IconButton>(
              find.widgetWithIcon(IconButton, AppIcons.trash),
            )
            .map((b) => b.onPressed),
        everyElement(isNull),
      );

      writing.complete();
      await tester.pumpAndSettle();
      expect(find.byType(ParfaitSpinner), findsNothing);
      expect((await storedAccounts().load()).currentId, '2');
      expect(row('second').selected, isTrue);
      expect(row('first').onTap, isNotNull);
    },
  );

  testWidgets('the dashboard badge counts downloads as they start and end', (
    tester,
  ) async {
    final gate = Completer<void>();
    final transport = FakeTransport()..responses.add(gatedResponse(gate));
    final manager = DownloadManager(
      transport: transport,
      sinkFactory: MemorySinkFactory(),
    );
    await seedSettings(baseTestSettings());
    await _pumpPage(
      tester,
      const MeDashboardPage(),
      size: const Size(400, 1600),
      settle: false,
      overrides: [
        credentialStoreProvider.overrideWithValue(FakeCredentialStore()),
        downloadManagerProvider.overrideWithValue(manager),
      ],
    );
    Finder downloadsBadge() => find.descendant(
      of: find.widgetWithText(ParfaitRow, '下载任务'),
      matching: find.byType(ParfaitBadge),
    );
    expect(downloadsBadge(), findsNothing);

    manager.submit(downloadRequest(1));
    await pumpUntil(tester, () => downloadsBadge().evaluate().isNotEmpty);
    expect(downloadsBadge(), findsOneWidget);
    expect(
      find.descendant(of: downloadsBadge(), matching: find.text('1')),
      findsOneWidget,
    );

    gate.complete();
    await pumpUntil(tester, () => downloadsBadge().evaluate().isEmpty);
    expect(downloadsBadge(), findsNothing);

    transport.responses.add(ScriptedResponse(error: Exception('disk full')));
    manager.submit(downloadRequest(2));
    await pumpUntil(tester, () => find.text('1 项失败').evaluate().isNotEmpty);
    expect(find.text('1 项失败'), findsOneWidget);
    await manager.dispose();
  });

  testWidgets('signed out, the Me header is one button to the login', (
    tester,
  ) async {
    final router = pixivRouter('/settings');
    await tester.pumpWidget(
      localizedRouterApp(
        router,
        overrides: [
          credentialStoreProvider.overrideWithValue(FakeCredentialStore()),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('账号管理'), findsNothing);
    expect(find.text('小说书签'), findsNothing);
    await tester.tap(find.text('未登录'));
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/login');
  });

  testWidgets('translation summary re-probes when the provider switches', (
    tester,
  ) async {
    final store = FakeTranslationStore()
      ..baidu = const BaiduTranslationCredentials(appId: 'id', secret: 'sec');
    await seedSettings(baseTestSettings().copyWith(translateIndex: 2));
    await _pumpPage(
      tester,
      const SettingsPage(),
      size: const Size(800, 4800),
      overrides: [
        credentialStoreProvider.overrideWithValue(FakeCredentialStore()),
        translationCredentialStoreProvider.overrideWithValue(store),
      ],
    );
    expect(find.text('百度翻译 · 已配置'), findsOneWidget);

    await ProviderScope.containerOf(tester.element(find.byType(SettingsPage)))
        .read(settingsProvider.notifier)
        .patch(
          (s) => s.copyWith(
            translateIndex: TranslationProvider.translationLlm.code,
          ),
        );
    await tester.pumpAndSettle();

    expect(find.text('自定义 LLM（OpenAI 兼容） · 未配置'), findsOneWidget);
    expect(find.textContaining('已配置'), findsNothing);
  });

  testWidgets(
    'download custom template disables save while invalid and guards drafts',
    (tester) async {
      await seedSettings(
        baseTestSettings().copyWith(
          namingRule: const NamingRule(
            preset: NamingPreset.custom,
            template: '{id}',
          ),
        ),
      );
      await _pumpPage(
        tester,
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const DownloadSettingsPage(),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
        size: const Size(800, 4000),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      VoidCallback? saveAction() => tester
          .widget<ParfaitButton>(find.widgetWithText(ParfaitButton, '保存'))
          .onPressed;
      expect(saveAction(), isNotNull);
      await tester.enterText(find.byType(TextField), 'plain-text');
      await tester.pump();
      expect(find.text('模板包含不支持的变量或非法字符'), findsOneWidget);
      expect(saveAction(), isNull);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('放弃未保存的修改？'), findsOneWidget);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(find.byType(DownloadSettingsPage), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'plain-text',
      );

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('放弃修改'));
      await tester.pumpAndSettle();
      expect(find.byType(DownloadSettingsPage), findsNothing);
    },
  );

  test('safTreeDisplayName decodes volumes and falls back honestly', () {
    final zh = AppLocalizationsZh();
    const doc = 'content://com.android.externalstorage.documents/tree';
    for (final (uri, expected) in const [
      ('$doc/primary%3ADownload%2Fpixiv', '内部存储/Download/pixiv'),
      ('$doc/1234-5678%3ADCIM', 'SD 卡（1234-5678）/DCIM'),
      ('$doc/primary%3A', '内部存储'),
      ('/home/user/Pictures', '/home/user/Pictures'),
      ('content://x/tree', 'content://x/tree'),
      ('', ''),
    ]) {
      expect(safTreeDisplayName(zh, uri), expected, reason: uri);
    }
  });

  testWidgets('export copies once after confirm; a clipboard that cannot '
      'mark it sensitive adds a warning', (tester) async {
    const warning = '此设备不支持敏感剪贴板标记（Android 13+ 才支持），凭据不会被标记为敏感内容。请尽快粘贴。';
    for (final sensitive in [true, false]) {
      final clipboard = _TransferClipboard()
        ..sensitiveMarkSupported = sensitive;
      await tester.pumpWidget(const SizedBox());
      await _pumpAccountSettings(
        tester,
        clipboard,
        overrides: [transferClipboardProvider.overrideWithValue(clipboard)],
      );

      await tester.tap(find.text('导出账号凭据'));
      await tester.pumpAndSettle();
      // The tile only opens the confirm dialog: nothing is exported yet.
      expect(clipboard.writeCount, 0);
      await tester.tap(find.widgetWithText(ParfaitButton, '复制'));
      await tester.pumpAndSettle();
      expect(clipboard.writeCount, 1);
      expect(TransferEnvelope.parse(clipboard.text!), isA<TransferEnvelope>());

      // The warning queues behind the copied toast (4s); a security
      // downgrade is never silent (R4).
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(
        find.text(warning),
        sensitive ? findsNothing : findsOneWidget,
        reason: 'sensitive mark supported: $sensitive',
      );
    }
  });

  testWidgets('network advanced accepts hostname DoH endpoints', (
    tester,
  ) async {
    // Regression: the endpoint validator required IP-literal hosts, which
    // silently rejected the Cloudflare DoH domain defaults
    // (1dot1dot1dot1.cloudflare-dns.com) as soon as the user touched the
    // field. Domain endpoints are the production default now. DoH editing
    // lives on the advanced page (D3).
    await seedSettings(baseTestSettings());
    final router = pixivRouter('/settings/network');
    await tester.pumpWidget(
      localizedRouterApp(
        router,
        overrides: [
          credentialStoreProvider.overrideWithValue(FakeCredentialStore()),
        ],
        builder: promptHostBuilder,
      ),
    );
    await tester.pumpAndSettle();

    // The mode tiles and status sections push this entry below the fold.
    await tester.scrollUntilVisible(
      find.text('高级设置'),
      400,
      scrollable: find
          .descendant(
            of: find.byType(NetworkSettingsPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('高级设置'));
    await tester.pumpAndSettle();

    // The default endpoints are domain-URL form.
    expect(
      find.textContaining('1dot1dot1dot1.cloudflare-dns.com'),
      findsWidgets,
    );
    // Replacing with another hostname endpoint must NOT show the error hint.
    await tester.enterText(
      find.byType(TextField).first,
      'https://dns.alidns.com/dns-query',
    );
    await tester.pump();
    expect(find.textContaining('Invalid'), findsNothing);
    expect(find.textContaining('格式'), findsNothing);
  });

  testWidgets('network image source selects a preset and a custom proxy', (
    tester,
  ) async {
    await _pumpNetworkSettings(tester);

    expect(find.text('pixiv.nl 镜像'), findsOneWidget);

    // The source section sits right after the network mode group.
    double dyOf(String text) => tester.getCenter(find.text(text)).dy;
    expect(dyOf('网络模式'), lessThan(dyOf('图片源')));

    await _scrollTap(tester, find.text('pixiv.cat 镜像'));
    expect((await storedSettings().load()).imageSource, 'i.pixiv.cat');

    // An insecure custom input is refused; a bare host is normalized.
    await _scrollCentered(tester, find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'http://insecure.example');
    await _scrollTap(tester, find.text('保存', skipOffstage: false));
    expect((await storedSettings().load()).imageSource, 'i.pixiv.cat');
    expect(find.textContaining('无效自定义源'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'proxy.example.com/pixiv/');
    await _scrollTap(tester, find.text('保存', skipOffstage: false));

    final saved = await storedSettings().load();
    expect(
      saved.imageSource,
      'https://proxy.example.com/pixiv',
      reason: 'the bare host input is normalized to a canonical prefix',
    );
    expect(saved.customImageSource, 'https://proxy.example.com/pixiv');

    await _scrollTap(tester, find.text('pixiv.re 镜像', skipOffstage: false));
    expect((await storedSettings().load()).imageSource, 'i.pixiv.re');

    await _scrollTap(
      tester,
      find.widgetWithText(ParfaitRow, '自定义反代', skipOffstage: false),
    );
    expect(
      (await storedSettings().load()).imageSource,
      'https://proxy.example.com/pixiv',
    );
  });

  testWidgets('effective routes list the image worker\'s hosts and route '
      'candidates too', (tester) async {
    final policy = stubNetworkPolicy();
    addTearDown(policy.dispose);
    final worker = await routedImageWorker(tester);
    await tester.runAsync(
      () => PixivPolicyHttpClient(
        policy: policy,
        purpose: PixivDestinationPurpose.appApi,
      ).get(Uri.parse('https://app-api.pixiv.net/v1/walkthrough')),
    );
    await seedSettings(baseTestSettings());
    await _pumpPage(
      tester,
      const NetworkSettingsPage(),
      size: const Size(800, 4800),
      settle: false,
      overrides: [
        networkAccessPolicyProvider.overrideWithValue(policy),
        imageWorkerProvider.overrideWithValue(worker),
      ],
    );
    await pumpIoUntil(
      tester,
      () => find.text('i.pixiv.re', skipOffstage: false).evaluate().isNotEmpty,
    );
    await _scrollCentered(tester, find.text('i.pixiv.re', skipOffstage: false));

    Finder inRow(String title, String text) => find.descendant(
      of: find.widgetWithText(ParfaitRow, title),
      matching: find.text(text),
    );
    expect(
      find.widgetWithText(ParfaitRow, 'app-api.pixiv.net'),
      findsOneWidget,
    );
    expect(inRow('app-api.pixiv.net', '图片加载'), findsNothing);
    expect(inRow('i.pixiv.re', '图片加载'), findsOneWidget);
    expect(inRow('i.pixiv.re', '空 SNI'), findsOneWidget);
    expect(
      inRow('Cloudflare 2 · HKG', '图片加载 · 每 100 KB 约 0.8 秒 · 失败 10%'),
      findsOneWidget,
    );
    expect(inRow('Cloudflare 2 · HKG', '使用中'), findsOneWidget);
    expect(inRow('Pixiv 源站', '使用中'), findsNothing);
    expect(find.textContaining('暂无路由记录'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets(
    'network image source apply-and-test applies then probes the live pipeline',
    (tester) async {
      final backend = RecordingClient();
      final policy = NetworkAccessPolicy(
        registry: PixivDestinationRegistry(
          extraImageHosts: {'proxy.example.com'},
        ),
        resolver: FakeResolver([InternetAddress('93.184.216.34')]),
        transportOverride: PolicyTransportOverride.client(backend),
      );
      await _pumpNetworkSettings(
        tester,
        overrides: [networkAccessPolicyProvider.overrideWithValue(policy)],
      );

      await _scrollCentered(tester, find.byType(TextField));
      await tester.enterText(
        find.byType(TextField),
        'https://proxy.example.com',
      );
      await _scrollTap(tester, find.text('应用并测试', skipOffstage: false));
      await tester.pump();

      expect(backend.requests, isNotEmpty);
      expect(backend.requests.map((r) => r.url.host).toSet(), {
        'proxy.example.com',
      });
      expect(
        (await storedSettings().load()).imageSource,
        'https://proxy.example.com',
      );
      expect(find.textContaining('镜像可达'), findsOneWidget);
    },
  );

  group('settings change on a pushed page', () {
    testWidgets(
      'settings change on a pushed page must not jump to /recommended',
      (tester) async {
        setViewSize(tester, const Size(390, 844));
        mockMethodChannel(
          const MethodChannel('parfait/widget'),
          (_) async => false,
        );

        await seedAccounts([
          const Account(id: '100', userId: 100, name: 't'),
        ], currentId: '100');
        await seedSettings(
          AppSettings.defaults().copyWith(guideCompleted: true),
        );
        final container = ProviderContainer.test(
          overrides: [
            ...accountProviderOverrides(
              credentialStore: FakeCredentialStore(
                values: const {
                  '100': Credential(accessToken: 'a', refreshToken: 'r'),
                },
              ),
            ),
            dataWorkerProvider.overrideWithValue(const InlineDataWorker()),
            pixivNetworkFactoryProvider.overrideWithValue(
              PixivNetworkFactory(
                NetworkAccessPolicy(
                  transportOverride: PolicyTransportOverride.client(
                    MockClient((_) async => http.Response('{}', 200)),
                  ),
                ),
              ),
            ),
            downloadManagerProvider.overrideWithValue(
              DownloadManager(
                transport: FakeTransport(),
                sinkFactory: MemorySinkFactory(),
              ),
            ),
          ],
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const ParfaitApp(),
          ),
        );
        Future<void> pumpApp() async {
          for (var i = 0; i < 10; i++) {
            await tester.pump(const Duration(milliseconds: 300));
          }
          await tester.pumpAndSettle();
        }

        await pumpApp();
        final router = GoRouter.of(
          tester.element(find.byType(Navigator).first),
        );
        router.go('/me');
        await tester.pumpAndSettle();
        unawaited(router.push('/settings/theme'));
        await tester.pumpAndSettle();
        expect(router.state.uri.path, '/settings/theme');
        expect(
          router.routeInformationProvider.value.uri.path,
          isNot('/settings/theme'),
        );

        await container.read(settingsProvider.notifier).selectTheme(1);
        await pumpApp();
        expect(router.state.uri.path, '/settings/theme');
      },
    );

    testWidgets(
      'SettingsChoiceTile exposes ListTile.selected semantics to screen readers',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            localizedApp(
              body: Column(
                children: [
                  SettingsChoiceTile(
                    title: const Text('Light'),
                    selected: true,
                    onTap: () {},
                  ),
                  SettingsChoiceTile(
                    title: const Text('Dark'),
                    selected: false,
                    onTap: () {},
                  ),
                ],
              ),
            ),
          );
          expect(
            tester.getSemantics(find.text('Light')),
            isSemantics(label: 'Light', isSelected: true),
          );
          expect(
            tester.getSemantics(find.text('Dark')),
            isSemantics(label: 'Dark', isSelected: false),
          );
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'ThemeSettingsPage preview cards select theme mode and react to OLED and floating-bar toggles',
      (tester) async {
        await seedSettings(
          baseTestSettings().copyWith(themeCode: AppSettings.systemTheme),
        );
        final systemPalette = SystemColorSchemes.fromSeed(
          const Color(0xFF0066CC),
        );
        final semantics = tester.ensureSemantics();
        try {
          await _pumpPage(
            tester,
            const ThemeSettingsPage(),
            overrides: [
              systemColorSchemesProvider.overrideWith(
                (_) async => systemPalette,
              ),
            ],
          );

          final systemCard = find.byKey(
            const ValueKey('theme-preview-${AppSettings.systemTheme}'),
          );
          final darkCard = find.byKey(
            const ValueKey('theme-preview-${AppSettings.darkTheme}'),
          );
          expect(systemCard, findsOneWidget);
          expect(darkCard, findsOneWidget);
          expect(
            tester.getSemantics(systemCard),
            isSemantics(isButton: true, isSelected: true, label: '跟随系统'),
          );

          await tester.tap(darkCard);
          await tester.pumpAndSettle();
          expect(
            tester.getSemantics(darkCard),
            isSemantics(isButton: true, isSelected: true, label: '深色'),
          );

          for (final label in const ['纯黑模式', '跟随系统取色', '悬浮胶囊底栏']) {
            await _scrollTap(tester, find.text(label));
          }
          final picker = tester.widget<ThemeModePreviewPicker>(
            find.byType(ThemeModePreviewPicker),
          );
          expect(picker.selectedThemeCode, AppSettings.darkTheme);
          expect(picker.pureBlackDarkMode, isTrue);
          expect(picker.floatingBottomBar, isFalse);
          expect(
            picker.lightAccent,
            replicaAccentFor(
              Brightness.light,
              systemAccent: systemPalette.light.primary,
            ),
          );
          expect(
            picker.darkAccent,
            replicaAccentFor(
              Brightness.dark,
              systemAccent: systemPalette.dark.primary,
              pureBlack: true,
            ),
          );
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'Theme Studio live preview switches tabs and custom color sheet commits only on confirm',
      (tester) async {
        await seedSettings(baseTestSettings());
        await _pumpPage(tester, const ThemeSettingsPage());

        expect(
          find.byKey(const ValueKey('theme-studio-phone-preview')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('theme-studio-preview-tab-1')),
        );
        await tester.pumpAndSettle();
        await _scrollTap(tester, find.text('标准'));
        await _scrollTap(
          tester,
          find.byKey(const ValueKey('theme-palette-custom-button')),
        );

        final hexField = find.byKey(const ValueKey('custom-accent-hex-input'));
        expect(hexField, findsOneWidget);
        await tester.enterText(hexField, '#2563EB');
        await tester.pump();
        final confirmBtn = find.byKey(const ValueKey('custom-accent-confirm'));
        await tester.ensureVisible(confirmBtn);
        await tester.tap(confirmBtn);
        await tester.pumpAndSettle();

        final saved = ProviderScope.containerOf(
          tester.element(find.byType(ThemeSettingsPage)),
        ).read(settingsProvider).value!;
        expect(saved.appearance.glassMode, GlassMaterialMode.standard);
        expect(saved.appearance.accentPalette, AccentPalette.custom);
        expect(saved.appearance.customAccentArgb, 0xFF2563EB);
      },
    );

    testWidgets(
      'ThemeCustomColorSheet uses adaptive dialog on wide screens, blocks invalid HEX, and shows computed WCAG contrast',
      (tester) async {
        await seedSettings(baseTestSettings());
        tester.platformDispatcher.textScaleFactorTestValue = 2.0;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await _pumpPage(
          tester,
          const ThemeSettingsPage(),
          size: const Size(1000, 800),
        );

        await _scrollTap(
          tester,
          find.byKey(const ValueKey('theme-palette-custom-button')),
        );
        expect(find.byType(ParfaitSheet), findsNothing);
        expect(find.text('AA'), findsNothing);
        final lightTokens = ParfaitColorEngine.resolve(
          brightness: Brightness.light,
          accentPalette: AccentPalette.custom,
          customAccentArgb: ParfaitPaletteSeeds.sakura.toARGB32(),
        );
        final expectedRatio = ParfaitColorEngine.contrastRatio(
          lightTokens.onAccent,
          lightTokens.accentFill,
        ).toStringAsFixed(1);
        expect(find.textContaining('$expectedRatio:1'), findsOneWidget);

        final hexField = find.byKey(const ValueKey('custom-accent-hex-input'));
        final confirmBtn = find.byKey(const ValueKey('custom-accent-confirm'));
        await tester.enterText(hexField, '#ZZZZZZ');
        await tester.pump();
        expect(find.text('请输入 6 位十六进制颜色，例如 #E05288'), findsOneWidget);
        expect(tester.widget<ParfaitButton>(confirmBtn).onPressed, isNull);

        await tester.enterText(hexField, '#000000');
        await tester.pump();
        expect(find.text('请输入 6 位十六进制颜色，例如 #E05288'), findsNothing);
        expect(tester.widget<ParfaitButton>(confirmBtn).onPressed, isNotNull);

        await tester.ensureVisible(find.text('光谱'));
        await tester.tap(find.text('光谱'));
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel('光谱'), findsNWidgets(2));
        expect(find.bySemanticsLabel('明度'), findsOneWidget);
        final spectrumSliders = tester
            .widgetList<ParfaitSlider>(find.byType(ParfaitSlider))
            .toList();
        expect(spectrumSliders.single.trackGradient, hasLength(2));

        await tester.ensureVisible(find.text('滑块'));
        await tester.tap(find.text('滑块'));
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel('色相'), findsOneWidget);
        expect(find.bySemanticsLabel('饱和度'), findsOneWidget);
        expect(find.bySemanticsLabel('明度'), findsOneWidget);
        final hsvSliders = tester
            .widgetList<ParfaitSlider>(find.byType(ParfaitSlider))
            .toList();
        expect(hsvSliders, hasLength(3));
        expect(hsvSliders[0].trackGradient, hasLength(7));
        expect(hsvSliders[1].trackGradient, hasLength(2));
        expect(hsvSliders[2].trackGradient, hasLength(2));
        await tester.ensureVisible(confirmBtn);
        await tester.tap(confirmBtn);
        await tester.pumpAndSettle();

        final saved = ProviderScope.containerOf(
          tester.element(find.byType(ThemeSettingsPage)),
        ).read(settingsProvider).value!;
        expect(saved.appearance.customAccentArgb, 0xFF000000);
        expect(tester.takeException(), isNull);
      },
    );
  });
}

Future<void> _scrollCentered(WidgetTester tester, Finder finder) async {
  await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
  await tester.pumpAndSettle();
}
