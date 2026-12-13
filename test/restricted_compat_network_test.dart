import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/core/network/compat/network_contracts.dart';
import 'package:parfait/core/network/compat/network_policy.dart';
import 'package:parfait/core/network/compat/network_providers.dart';
import 'package:parfait/core/platform/platform_caps.dart';
import 'package:parfait_native/parfait_native.dart' as native;

import 'helpers/platform_channels.dart';
import 'helpers/restricted_compat_support.dart';
import 'helpers/waits.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'destination registry accepts only canonical Pixiv hosts and purposes',
    () {
      final registry = PixivDestinationRegistry();

      for (final (url, purpose, host) in const [
        (
          'https://app-api.pixiv.net/v1/illust/recommended',
          PixivDestinationPurpose.appApi,
          'app-api.pixiv.net',
        ),
        (
          'https://oauth.secure.pixiv.net/auth/token',
          PixivDestinationPurpose.oauth,
          'oauth.secure.pixiv.net',
        ),
        (
          'https://accounts.pixiv.net/signup',
          PixivDestinationPurpose.accountsWeb,
          'accounts.pixiv.net',
        ),
      ]) {
        expect(registry.require(Uri.parse(url), purpose).canonicalHost, host);
      }

      for (final raw in const [
        'https://evil.pixiv.net/v1/illust/recommended',
        'https://app-api.pixiv.net.evil.example/v1/illust/recommended',
        'https://app-api.pixiv.net./v1/illust/recommended',
        'https://127.0.0.1/v1/illust/recommended',
        'https://app-api.pixiv.net:8443/v1/illust/recommended',
        'http://app-api.pixiv.net/v1/illust/recommended',
        'https://user:pass@app-api.pixiv.net/v1/illust/recommended',
        'https://app-api.pixiv.net/v1/illust/recommended#token',
      ]) {
        expect(
          () =>
              registry.require(Uri.parse(raw), PixivDestinationPurpose.appApi),
          throwsA(isA<PixivDestinationException>()),
          reason: raw,
        );
      }
      expect(
        () => registry.require(
          Uri.parse('https://app-api.pixiv.net/auth/token'),
          PixivDestinationPurpose.oauth,
        ),
        throwsA(isA<PixivDestinationException>()),
      );
    },
  );

  test(
    'transport classifier keeps security and protocol failures terminal',
    () {
      for (final (error, kind) in [
        (
          SocketException('Failed host lookup: app-api.pixiv.net'),
          NetworkFailureKind.dns,
        ),
        (SocketException('Connection refused'), NetworkFailureKind.connect),
        (
          HandshakeException('CERTIFICATE_VERIFY_FAILED'),
          NetworkFailureKind.tlsHandshake,
        ),
        (
          NetworkFailureException(NetworkFailureKind.cancelled),
          NetworkFailureKind.cancelled,
        ),
        (
          HandshakeException('Connection closed during handshake'),
          NetworkFailureKind.tlsHandshake,
        ),
      ]) {
        expect(TransportFailureClassifier.classify(error).kind, kind);
      }
      for (final (error, eligible) in [
        (SocketException('Connection reset by peer'), true),
        (HandshakeException('Connection closed during handshake'), true),
        (HandshakeException('certificate mismatch'), true),
        (NetworkFailureException(NetworkFailureKind.auth), false),
      ]) {
        expect(TransportFailureClassifier.isFallbackEligible(error), eligible);
      }
    },
  );

  test('rhttp structured exceptions map without textual security guesses', () {
    final uri = Uri.parse('https://app-api.pixiv.net/v1/illust/prime');
    for (final (inner, kind) in [
      (
        const native.TransportInvalidCertificateException('hostname mismatch'),
        NetworkFailureKind.certificateMismatch,
      ),
      (const native.TransportTimeoutException(), NetworkFailureKind.timeout),
      (
        const native.TransportConnectionException('handshake reset'),
        NetworkFailureKind.reset,
      ),
      (const native.TransportCancelException(), NetworkFailureKind.cancelled),
    ]) {
      expect(
        TransportFailureClassifier.classify(
          native.TransportWrappedClientException('ignored', uri, inner),
        ).kind,
        kind,
      );
    }
  });

  test(
    'diagnostics contain route metadata but no URL or credential material',
    () {
      final diagnostics = NetworkDiagnostics(maxEvents: 4);
      diagnostics.record(
        NetworkDiagnosticEvent(
          host: 'app-api.pixiv.net',
          purpose: PixivDestinationPurpose.appApi,
          route: NetworkRouteKind.direct,
          ipFamily: NetworkIpFamily.ipv4,
          failure: NetworkFailureKind.connect,
          latency: const Duration(milliseconds: 14),
          revision: const NetworkRevision(3, networkIdentity: 'wifi'),
        ),
      );
      final rendered = '${diagnostics.events.single.toMap()}';
      expect(rendered, contains('app-api.pixiv.net'));
      expect(rendered, contains('connect'));
      expect(rendered, isNot(contains('?code=')));
      expect(rendered, isNot(contains('access_token')));
      expect(rendered, isNot(contains('cookie')));
      expect(rendered, isNot(contains('203.0.113.10')));
    },
  );

  test('on Android a data-SIM switch is a network change', () async {
    const channel = EventChannel('parfait/network_identity/events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late MockStreamHandlerEventSink identities;
    messenger.setMockStreamHandler(
      channel,
      MockStreamHandler.inline(
        onListen: (_, events) => (identities = events).success('mobile:46001'),
      ),
    );
    addTearDown(() => messenger.setMockStreamHandler(channel, null));
    final container = ProviderContainer.test(
      overrides: [
        platformCapsProvider.overrideWithValue(
          const PlatformCaps(isAndroid: true),
        ),
      ],
    );
    final policy = container.read(networkAccessPolicyProvider);

    await turnUntil(() => policy.revision.networkIdentity == 'mobile:46001');
    final before = policy.revision.value;
    identities.success('mobile:46011');
    await turnUntil(() => policy.revision.networkIdentity == 'mobile:46011');
    expect(policy.revision.value, before + 1);
  });

  test(
    'on Windows a failed first look still follows network changes',
    () async {
      const check = MethodChannel('dev.fluttercommunity.plus/connectivity');
      const changes = EventChannel(
        'dev.fluttercommunity.plus/connectivity_status',
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      MockStreamHandlerEventSink? links;
      mockMethodChannel(
        check,
        (_) async => throw PlatformException(code: 'unavailable'),
      );
      messenger.setMockStreamHandler(
        changes,
        MockStreamHandler.inline(onListen: (_, events) => links = events),
      );
      addTearDown(() => messenger.setMockStreamHandler(changes, null));
      final container = ProviderContainer.test(
        overrides: [
          platformCapsProvider.overrideWithValue(
            const PlatformCaps(isWindows: true),
          ),
        ],
      );
      final policy = container.read(networkAccessPolicyProvider);

      await turnUntil(() => links != null);
      links!.success(['mobile']);
      await turnUntil(() => policy.revision.networkIdentity == 'mobile');
    },
  );

  test('policy rejects private addresses from an injected resolver', () async {
    final resolver = hostResolver('192.168.1.10');
    final policy = NetworkAccessPolicy(resolver: resolver);
    addTearDown(policy.dispose);
    final destination = policy.registry.require(
      apiUri,
      PixivDestinationPurpose.appApi,
    );

    await expectLater(
      policy.resolve(destination),
      throwsA(isA<SecureResolutionException>()),
    );
    expect(resolver.calls, 1);
  });

  test(
    'bindInitialNetworkIdentity rebinds revision 0 in place and advances on switch',
    () async {
      final policy = NetworkAccessPolicy();
      addTearDown(policy.dispose);

      final bound = policy.bindInitialNetworkIdentity('wifi');
      expect(bound.value, 0);
      expect(bound.networkIdentity, 'wifi');

      final handover = policy.bindInitialNetworkIdentity('cellular');
      expect(handover.value, 1);
      expect(handover.networkIdentity, 'cellular');
    },
  );
}
