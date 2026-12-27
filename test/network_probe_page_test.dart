import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/core/network/compat/network_contracts.dart'
    hide NetworkMode;
import 'package:parfait/core/network/compat/network_policy.dart';
import 'package:parfait/core/network/compat/network_probe.dart';
import 'package:parfait/core/network/compat/network_providers.dart';
import 'package:parfait/core/network/compat/secure_resolver.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/core/settings/settings_controller.dart';
import 'package:parfait/features/settings/network_probe_page.dart';
import 'package:parfait/features/settings/network_settings_page.dart';

import 'helpers/fake_settings.dart';
import 'helpers/localized_app.dart';
import 'helpers/prompt_host.dart';

const _zhSettings = AppSettings(
  guideCompleted: true,
  languageTag: 'zh-CN',
  themeCode: AppSettings.systemTheme,
);

Widget _wrap(Widget child, {ProviderContainer? container}) => localizedApp(
  container: container,
  overrides: container == null ? const [] : null,
  builder: promptHostBuilder,
  body: SingleChildScrollView(child: child),
);

NetworkProbeReport _report(
  String host,
  NetworkProbeConclusion conclusion, {
  String? firstError,
}) => NetworkProbeReport(
  host: host,
  purpose: PixivDestinationPurpose.appApi,
  steps: const [],
  conclusion: conclusion,
  firstError: firstError,
);

void main() {
  testWidgets('probe overview lists counts, worst host and advice', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        NetworkProbeOverview(
          reports: {
            'app-api.pixiv.net': _report(
              'app-api.pixiv.net',
              NetworkProbeConclusion.allReachable,
            ),
            'oauth.secure.pixiv.net': _report(
              'oauth.secure.pixiv.net',
              NetworkProbeConclusion.allReachable,
            ),
            'i.pximg.net': _report(
              'i.pximg.net',
              NetworkProbeConclusion.sniBlocked,
              firstError: 'tls handshake reset',
            ),
          },
          errors: const {'panic.pixiv.net': 'boom'},
        ),
      ),
    );

    expect(find.text('探测总览'), findsOneWidget);
    // Counts row: one badge per observed conclusion plus its count, and the
    // failed-probe tally.
    expect(find.text('可访问'), findsOneWidget);
    final okText = find.text('可访问');
    expect(
      tester.widget<Text>(okText).style?.color,
      ParfaitTheme.colorsOf(tester.element(okText))
          .networkProbeSuccess
          .foreground,
    );
    expect(find.text(' ×2'), findsOneWidget);
    // The worst conclusion appears twice: the counts row and the worst row.
    expect(find.text('SNI 被封'), findsNWidgets(2));
    expect(find.text(' ×1'), findsOneWidget);
    expect(find.text('主机探测失败 ×1'), findsOneWidget);
    expect(find.textContaining('最劣'), findsOneWidget);
    expect(find.textContaining('i.pximg.net'), findsOneWidget);
    expect(find.text('真实 SNI 被封——建议把网络模式设为「兼容优先」。'), findsOneWidget);
  });

  testWidgets('before a run the probe page lists its hosts unprobed', (
    tester,
  ) async {
    await seedSettings(_zhSettings);
    await tester.pumpWidget(
      localizedApp(overrides: const [], home: const NetworkProbePage()),
    );
    await tester.pump();

    expect(find.text('开始探测'), findsOneWidget);
    // No run yet: host cards render in the not-run state and no overview.
    expect(find.text('探测总览'), findsNothing);
    expect(find.text('尚未运行'), findsWidgets);
    // The default mirror re-lists the origin image host: probe it once.
    expect(find.text('i.pximg.net'), findsOneWidget);
  });

  testWidgets(
    'NetworkProbeOverview applies compatPrefer/DoH quick actions and NetworkAdvancedSettingsPage toggles enableDoh',
    (tester) async {
      await seedSettings(
        _zhSettings.copyWith(
          networkMode: NetworkMode.automatic,
          enableDoh: false,
        ),
      );
      final container = ProviderContainer.test();
      await container.read(settingsProvider.future);
      Future<void> pumpSingle(String host, NetworkProbeConclusion c) async {
        await tester.pumpWidget(
          _wrap(
            NetworkProbeOverview(
              reports: {host: _report(host, c)},
              errors: const {},
            ),
            container: container,
          ),
        );
        await tester.pumpAndSettle();
      }

      // 1. sniBlocked offers one-tap compatPrefer switch and hides once applied.
      await pumpSingle('i.pximg.net', NetworkProbeConclusion.sniBlocked);
      expect(find.text('切换到兼容优先'), findsOneWidget);
      await tester.tapText('切换到兼容优先');
      expect(container.read(networkModeProvider), NetworkMode.compatPrefer);
      expect(find.text('切换到兼容优先'), findsNothing);

      // 2. dnsPolluted with DoH off offers one-tap DoH enable and hides once on.
      await pumpSingle('app-api.pixiv.net', NetworkProbeConclusion.dnsPolluted);
      expect(find.text('开启 DoH 解析'), findsOneWidget);
      await tester.tapText('开启 DoH 解析');
      expect(container.read(dohEnabledProvider), isTrue);
      expect(find.text('开启 DoH 解析'), findsNothing);

      // 3. NetworkAdvancedSettingsPage exposes enableDoh toggle and persists it.
      await tester.pumpWidget(
        localizedApp(
          container: container,
          builder: promptHostBuilder,
          home: const NetworkAdvancedSettingsPage(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('严格回退使用 DoH 解析'), findsOneWidget);
      await tester.tapText('严格回退使用 DoH 解析');
      expect(container.read(dohEnabledProvider), isFalse);
    },
  );

  testWidgets(
    'disposing NetworkProbePage mid-probe does not throw StateError',
    (tester) async {
      await seedSettings(_zhSettings);
      PackageInfo.setMockInitialValues(
        appName: 'Parfait',
        packageName: 'io.github.lopution.parfait',
        version: '0.1.0',
        buildNumber: '1',
        buildSignature: '',
      );
      final resolveStarted = Completer<void>();
      final releaseResolve = Completer<void>();
      var echLookups = 0;
      final resolver = _GatedEchResolver(
        onResolve: () {
          if (!resolveStarted.isCompleted) resolveStarted.complete();
          return releaseResolve.future;
        },
        onEchLookup: () => echLookups++,
      );
      final policy = NetworkAccessPolicy(resolver: resolver);
      addTearDown(policy.dispose);
      final container = ProviderContainer.test(
        overrides: [networkAccessPolicyProvider.overrideWithValue(policy)],
      );
      await container.read(settingsProvider.future);

      await tester.pumpWidget(
        localizedApp(
          container: container,
          home: NetworkProbePage(systemLookup: (_) async => const []),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('开始探测'));
      await tester.pump();
      await resolveStarted.future;

      // Dispose mid-probe while DoH is pending; releasing DoH exercises _probeRoute
      // and echConfigLookup after unmount and must never touch `ref` or throw.
      await tester.pumpWidget(const SizedBox.shrink());
      releaseResolve.complete();
      await tester.pump();
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(echLookups, 0);
    },
  );
}

final class _GatedEchResolver implements SecureResolver, EchConfigResolver {
  _GatedEchResolver({required this.onResolve, required this.onEchLookup});

  final Future<void> Function() onResolve;
  final void Function() onEchLookup;

  @override
  Future<ResolvedHost> resolve(
    String host, {
    required NetworkRevision revision,
    NetworkCancelSignal? cancelSignal,
  }) async {
    await onResolve();
    return ResolvedHost(
      host: host,
      addresses: const [],
      dnsSource: DnsSource.doh,
      revision: revision,
    );
  }

  @override
  Future<EchConfigResult> lookupEchConfig(
    String frontHost, {
    required NetworkRevision revision,
    NetworkCancelSignal? cancelSignal,
  }) async {
    onEchLookup();
    return EchConfigResult(
      echConfig: const [1, 2, 3],
      ttl: const Duration(seconds: 30),
    );
  }

  @override
  Future<void> dispose() async {}
}
