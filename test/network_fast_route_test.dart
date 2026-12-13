import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/core/network/compat/auto_image_source.dart';
import 'package:parfait/core/network/compat/network_contracts.dart';
import 'package:parfait/core/network/compat/network_fast_route_store.dart';
import 'package:parfait/core/network/compat/network_policy.dart';
import 'package:parfait/core/network/compat/pixiv_network_factory.dart';
import 'package:parfait/core/network/compat/route_kind_store.dart';
import 'package:parfait/core/network/native_runtime_gate.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/settings_world.dart' show RecordingClient;
import 'helpers/test_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('image host addresses survive a restart; other hosts drop', () async {
    final preferences = SharedPreferencesAsync();
    await preferences.setString(
      PixivFastRouteStore.storageKey,
      jsonEncode({'i.pximg.net': '1.2.3.44', 'app-api.pixiv.net': '1.2.3.45'}),
    );
    final store = PixivFastRouteStore(preferences: preferences);

    expect((await store.addressFor('i.pximg.net'))?.address, '1.2.3.44');
    expect((await store.addressFor('s.pximg.net'))?.address, '210.140.139.133');
    expect(await store.addressFor('app-api.pixiv.net'), isNull);
  });

  test('a learned route that fails to save completes quietly', () async {
    installPreferencesForTest(StringWriteFailingPreferences());
    final preferences = SharedPreferencesAsync();

    await PixivFastRouteStore(
      preferences: preferences,
    ).remember('i.pximg.net', InternetAddress('1.2.3.4'));
    await RouteKindStore(
      preferences: preferences,
    ).remember('wifi:home', 'image', NetworkRouteKind.ech.name);
    await AutoImageSource(
      preferences: preferences,
    ).remember('wifi:home', 'i.pixiv.re', measuredAt: DateTime(2026));
  });

  test('a route that failed to save is saved when learned again', () async {
    installPreferencesForTest(StringWriteFailingPreferences(failures: 2));
    final preferences = SharedPreferencesAsync();
    final fast = PixivFastRouteStore(preferences: preferences);
    final kinds = RouteKindStore(preferences: preferences);
    final ech = NetworkRouteKind.ech.name;

    for (var learned = 0; learned < 2; learned++) {
      await fast.remember('i.pximg.net', InternetAddress('1.2.3.4'));
      await kinds.remember('wifi:home', 'image', ech);
    }

    final restarted = PixivFastRouteStore(preferences: preferences);
    expect((await restarted.learned())['i.pximg.net']?.address, '1.2.3.4');
    expect(
      await RouteKindStore(preferences: preferences).kindsFor('wifi:home'),
      {'image': ech},
    );
  });

  test('a warm-up the native transport fails completes quietly', () async {
    final ready = NativeRuntimeGate.ready;
    NativeRuntimeGate.ready = Future<void>.error(
      StateError('native transport did not load'),
    )..ignore();
    addTearDown(() => NativeRuntimeGate.ready = ready);
    final policy = NetworkAccessPolicy(
      fastRouteStore: PixivFastRouteStore(
        preferences: SharedPreferencesAsync(),
      ),
      transportOverride: PolicyTransportOverride.client(RecordingClient()),
    );
    addTearDown(policy.dispose);

    await PixivNetworkFactory(policy).warmUp();
  });

  test('persisted bootstrap preference for API is dropped on warmUp', () async {
    final routeKinds = RouteKindStore(preferences: SharedPreferencesAsync());
    await routeKinds.remember('initial', 'cloudflare', 'bootstrapNoSni');
    final policy = NetworkAccessPolicy(
      fastRouteStore: PixivFastRouteStore(
        preferences: SharedPreferencesAsync(),
      ),
      routeKindStore: routeKinds,
      bootstrapNoSniEnabled: true,
    );
    addTearDown(policy.dispose);
    await policy.warmUp();
    await pumpEventQueue();
    expect(
      policy.rememberedGroupRouteKind(
        PixivDestinationPurpose.appApi,
        'app-api.pixiv.net',
      ),
      isNull,
      reason: 'a persisted bootstrap preference is dropped on seeding',
    );
  });
}
