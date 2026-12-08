import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/dev_workbench/dev_workbench_bridge.dart';
import 'package:parfait/core/image/image_worker_providers.dart';
import 'package:parfait/core/network/dev_transport_override.dart';
import 'package:parfait/core/platform/desktop_window_channel.dart';

import '../helpers/fake_account.dart';
import '../helpers/image_network.dart';
import '../helpers/platform_channels.dart';
import '../helpers/waits.dart';

void main() {
  testWidgets(
    'DevWorkbenchHost validates commands, tracks pushed routes, non-client regions, top-most findBounds, and cleans synthetic loopback account on live switch',
    (tester) async {
      mockMethodChannel(
        const MethodChannel(kDesktopWindowChannelName),
        (_) async => null,
      );

      final windowHost = MethodChannelDesktopWindowHost();
      addTearDown(windowHost.dispose);

      final router = GoRouter(
        initialLocation: '/recommended',
        routes: [
          GoRoute(
            path: '/recommended',
            builder: (_, _) => Column(
              children: [
                const Text('DuplicateLabel', key: ValueKey('shared_key')),
                const Text('007'),
                const Text('ViewportPrefer'),
                Transform.translate(
                  offset: const Offset(4000, 0),
                  child: const Text('OffscreenOnly'),
                ),
                Transform.translate(
                  offset: const Offset(4000, 0),
                  child: const Text('ViewportPrefer'),
                ),
                const Offstage(
                  offstage: true,
                  child: Text(
                    'HiddenOffstage',
                    key: ValueKey('hidden_offstage'),
                  ),
                ),
                const Visibility(
                  visible: false,
                  maintainState: true,
                  child: Text('HiddenVis', key: ValueKey('hidden_vis')),
                ),
                const TickerMode(
                  enabled: false,
                  child: Text('HiddenTicker', key: ValueKey('hidden_ticker')),
                ),
                Text.rich(
                  const TextSpan(
                    text: 'Rich',
                    children: [TextSpan(text: 'Label')],
                  ),
                  key: const ValueKey('rich_key'),
                ),
              ],
            ),
          ),
          GoRoute(
            path: '/illust/:id',
            builder: (_, state) => Align(
              alignment: Alignment.bottomRight,
              child: Text(
                'DuplicateLabel',
                key: ValueKey(
                  state.pathParameters['id'] == '900001'
                      ? 'shared_key'
                      : 'target_title',
                ),
              ),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      final hostKey = GlobalKey<DevWorkbenchHostState>();
      final options = DevClientOptions(
        profileName: 'wb',
        initialSourceMode: DevDataSourceMode.loopback,
        loopbackOrigin: Uri.parse('http://127.0.0.1:18490'),
        freshOnboarding: true,
        exposeVmExtensions: false,
      );

      final credentialStore = FakeCredentialStore();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...accountProviderOverrides(credentialStore: credentialStore),
            imageWorkerProvider.overrideWithValue(stalledImageWorker()),
            desktopWindowHostProvider.overrideWithValue(windowHost),
            devTransportProvider.overrideWith(
              () => DevTransportNotifier(options.initialTransportConfig),
            ),
          ],
          child: DevWorkbenchHost(
            key: hostKey,
            router: router,
            options: options,
            child: MaterialApp.router(routerConfig: router),
          ),
        ),
      );
      await tester.pump();

      final state = hostKey.currentState!;
      Future<Map<String, Object?>> cmd(
        String name, [
        Map<String, Object?> args = const {},
      ]) => state.dispatchDebugCommand(name, args);
      Future<Map<String, Object?>> findBounds(String kind, String query) =>
          cmd('findBounds', {'kind': kind, 'query': query});
      Future<Map<String, Object?>> pumpCmd(
        String name, [
        Map<String, Object?> args = const {},
      ]) async {
        Map<String, Object?>? result;
        unawaited(cmd(name, args).then((r) => result = r));
        await pumpUntil(tester, () => result != null);
        return result!;
      }

      for (final badPath in ['https://evil.com', '/foo/../secret']) {
        await expectLater(
          cmd('navigate', {'path': badPath}),
          throwsArgumentError,
        );
      }

      // Report non-client regions and verify snapshot outputs window + nonClientRegions.
      await windowHost.setTitleBarMetrics(
        titleBarHeight: 36,
        regions: const [
          DesktopTitleBarRegion(
            rect: Rect.fromLTWH(0, 0, 600, 36),
            kind: 'caption',
          ),
          DesktopTitleBarRegion(
            rect: Rect.fromLTWH(600, 0, 46, 36),
            kind: 'maximize',
          ),
        ],
      );

      // Offstage / Visibility(false) / TickerMode(false) must be ignored; Text.rich matches.
      for (final (query, expected) in const [
        ('HiddenOffstage', false),
        ('HiddenVis', false),
        ('HiddenTicker', false),
        ('RichLabel', true),
        ('007', true),
      ]) {
        expect((await findBounds('text', query))['found'], expected);
      }
      final offscreenOnly = await findBounds('text', 'OffscreenOnly');
      expect(offscreenOnly['found'], isTrue);
      expect((offscreenOnly['centerX'] as num) > 1000, isTrue);

      final viewportPrefer = await findBounds('text', 'ViewportPrefer');
      expect(viewportPrefer['found'], isTrue);
      expect((viewportPrefer['centerX'] as num) < 1000, isTrue);

      final baseBounds = await findBounds('key', 'shared_key');
      expect(baseBounds['found'], isTrue);

      // Push route onto stack: snapshot['route'] reflects top pushed location and
      // findBounds picks the top-most painted match instead of the occluded page underneath.
      unawaited(router.push('/illust/900001'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      final snap = await cmd('snapshot');
      expect(snap['route'], '/illust/900001');
      final nonClient = snap['nonClientRegions'] as Map<String, Object?>;
      expect(nonClient['titleBarHeight'], 36.0);
      expect((nonClient['dragRegions'] as List), hasLength(1));
      expect((nonClient['interactiveRegions'] as List), hasLength(1));
      expect((snap['window'] as Map<String, Object?>)['titleBarHeight'], 36.0);

      final topBounds = await findBounds('key', 'shared_key');
      expect(topBounds['found'], isTrue);
      expect((topBounds['y'] as num) > (baseBounds['y'] as num), isTrue);

      // Loopback sign-in writes synthetic 900001 account; switching to live clears it.
      final signInRes = await pumpCmd('loopbackSignIn');
      expect(signInRes['accountId'], '900001');
      expect(await credentialStore.read('900001'), isNotNull);
      expect((await cmd('snapshot'))['hasUsableAccount'], isTrue);

      await pumpCmd('setSourceMode', {'mode': 'live'});
      final afterLive = await cmd('snapshot');
      expect(afterLive['sourceMode'], 'live');
      expect(afterLive['hasUsableAccount'], isFalse);
      expect(await credentialStore.read('900001'), isNull);

      await expectLater(cmd('loopbackSignIn'), throwsStateError);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
