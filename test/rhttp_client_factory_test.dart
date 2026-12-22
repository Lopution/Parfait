import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:parfait/core/network/compat/network_contracts.dart';
import 'package:parfait/core/network/compat/network_policy.dart';
import 'package:parfait/core/network/compat/rhttp_client_factory.dart';
import 'package:parfait_native/parfait_native.dart' as native;

const _revision = NetworkRevision(0);
const _ech = [0xfe, 0x0d];
final _cdn = InternetAddress('104.18.42.239');
final _echFront = InternetAddress('104.18.10.118');
final _origin = InternetAddress('210.140.139.129');
final _bootstrap = InternetAddress('210.140.139.155');
const _nonImagePurposes = [
  PixivDestinationPurpose.appApi,
  PixivDestinationPurpose.oauth,
  PixivDestinationPurpose.accountsWeb,
  PixivDestinationPurpose.pixivWeb,
];

native.TransportClientConfig _settings(
  NetworkRoute route, {
  String host = 'app-api.pixiv.net',
  PixivDestinationPurpose purpose = PixivDestinationPurpose.appApi,
}) => RhttpClientFactory.settingsFor(
  route,
  destinationHost: host,
  purpose: purpose,
);

native.TransportTimeoutConfig _timeouts(
  NetworkRoute route, {
  String host = 'app-api.pixiv.net',
  PixivDestinationPurpose purpose = PixivDestinationPurpose.appApi,
}) => RhttpClientFactory.timeoutsFor(
  route,
  destinationHost: host,
  purpose: purpose,
);

void main() {
  group('RhttpClientFactory.settingsFor', () {
    test('each route sets its SNI and ECH and keeps verification on', () {
      const ech = [0xfe, 0x0d, 1, 2, 3];
      for (final (route, image, tlsMode, echConfig) in [
        (
          NetworkRoute.direct(_revision),
          false,
          native.TransportTlsMode.realSni,
          null,
        ),
        (
          NetworkRoute.ech(_revision, _cdn, ech),
          false,
          native.TransportTlsMode.ech,
          ech,
        ),
        (
          NetworkRoute.secureDns(_revision, _cdn),
          false,
          native.TransportTlsMode.realSni,
          null,
        ),
        (
          NetworkRoute.noSni(_revision, _origin),
          true,
          native.TransportTlsMode.noSni,
          null,
        ),
        (
          NetworkRoute.bootstrapNoSni(_revision, _bootstrap),
          false,
          native.TransportTlsMode.noSni,
          null,
        ),
        // A remembered kind keeps its tier's semantics.
        (
          NetworkRoute.remembered(_revision, NetworkRouteKind.noSni, _origin),
          true,
          native.TransportTlsMode.noSni,
          null,
        ),
      ]) {
        final host = image ? 'i.pximg.net' : 'app-api.pixiv.net';
        final settings = _settings(
          route,
          host: host,
          purpose: image
              ? PixivDestinationPurpose.image
              : PixivDestinationPurpose.appApi,
        );
        final reason = route.kind.name;
        expect(settings.tlsMode, tlsMode, reason: reason);
        expect(settings.verifyCertificates, isTrue, reason: reason);
        expect(settings.echConfigList, echConfig, reason: reason);
        expect(
          settings.dnsOverrides,
          route.address == null
              ? isEmpty
              : {
                  host: [route.address!.address],
                },
          reason: reason,
        );
        // An API exit negotiates by ALPN, never forcing h2 prior knowledge.
        expect(
          settings.httpVersion,
          image
              ? native.TransportHttpVersion.http1Only
              : native.TransportHttpVersion.negotiate,
          reason: reason,
        );
      }
    });

    test('no route kind turns certificate verification off', () {
      for (final kind in NetworkRouteKind.values) {
        final route = NetworkRoute.remembered(
          _revision,
          kind,
          kind == NetworkRouteKind.direct ? null : _bootstrap,
          echConfig: kind == NetworkRouteKind.ech ? _ech : null,
        );
        final settings = _settings(
          route,
          host: 'oauth.secure.pixiv.net',
          purpose: PixivDestinationPurpose.oauth,
        );
        expect(settings.verifyCertificates, isTrue, reason: '$kind');
      }
    });

    test('throws on ECH route without config', () {
      // ECH kind without config is impossible via public factories; the
      // guard is exercised through the remembered factory with a mismatched
      // kind (simulated invalid state).
      expect(
        () => _settings(
          NetworkRoute.remembered(_revision, NetworkRouteKind.ech, _cdn),
        ),
        throwsArgumentError,
      );
    });

    test('image exits use HTTP/1.1, every other exit negotiates', () {
      // One h2 connection carried every image, so one throttled flow stalled
      // the whole feed; HTTP/1.1 gives each transfer its own connection.
      for (final route in [
        NetworkRoute.ech(_revision, _echFront, _ech),
        NetworkRoute.noSni(_revision, _origin),
        NetworkRoute.secureDns(_revision, InternetAddress('104.21.26.66')),
      ]) {
        final settings = _settings(
          route,
          host: 'i.pximg.net',
          purpose: PixivDestinationPurpose.image,
        );
        expect(
          settings.httpVersion,
          native.TransportHttpVersion.http1Only,
          reason: route.kind.name,
        );
      }
      for (final purpose in _nonImagePurposes) {
        expect(
          RhttpClientFactory.httpVersionFor(purpose),
          native.TransportHttpVersion.negotiate,
          reason: purpose.name,
        );
      }
    });

    test('redirects are disabled (manual policy owns redirect semantics)', () {
      final settings = _settings(NetworkRoute.direct(_revision));
      expect(settings.followRedirects, isFalse);
    });
  });

  // Regression: with no timeout configured, a mainland `direct` attempt hung
  // on a polluted address until the API client's outer 20s budget fired, so
  // the ech / dohRealSni tiers were never reached at all (confirmed by packet
  // capture: one plaintext UDP DNS query, zero DoH/ECH connections).
  group('RhttpClientFactory.timeoutsFor', () {
    test('every tier carries a connect budget', () {
      for (final route in [
        NetworkRoute.direct(_revision),
        NetworkRoute.secureDns(_revision, _cdn),
        NetworkRoute.ech(_revision, _echFront, _ech),
        NetworkRoute.noSni(_revision, _origin),
        NetworkRoute.bootstrapNoSni(_revision, _origin),
      ]) {
        expect(
          _timeouts(route).connectTimeout,
          isNotNull,
          reason: '${route.kind.name} must not be able to hang on connect',
        );
      }
    });

    test('direct fails faster than the fallback tiers', () {
      final direct = _timeouts(NetworkRoute.direct(_revision));
      final ech = _timeouts(NetworkRoute.ech(_revision, _echFront, _ech));
      expect(direct.connectTimeout!, lessThan(ech.connectTimeout!));
      expect(direct.timeout!, lessThan(ech.timeout!));

      final mirror = _timeouts(
        NetworkRoute.direct(_revision),
        host: 'i.pixiv.re',
        purpose: PixivDestinationPurpose.image,
      );
      expect(
        mirror.connectTimeout,
        RhttpClientFactory.mirrorDirectConnectTimeout,
        reason: 'a mirror is reached directly by design',
      );
    });

    test('the whole ladder fits inside the API request budget', () {
      // direct + two fallback tiers must complete before the outer 20s
      // timeout of PixivHttpClient fires, otherwise the ladder is cut off
      // before reaching the tier that works.
      final direct = RhttpClientFactory.directRequestTimeout;
      final fallback = RhttpClientFactory.fallbackRequestTimeout;
      expect(direct + fallback * 2, lessThan(const Duration(seconds: 20)));
    });

    test('streaming exits carry no total timeout', () {
      // A total timeout covers the body too, so it would abort a large image
      // or download mid-transfer.
      final timeouts = _timeouts(
        NetworkRoute.noSni(_revision, _origin),
        host: 'i.pximg.net',
        purpose: PixivDestinationPurpose.image,
      );
      expect(timeouts.timeout, isNull);
      expect(timeouts.connectTimeout, isNotNull);
    });

    test('non-streaming exits carry a total timeout', () {
      for (final purpose in _nonImagePurposes) {
        expect(
          _timeouts(NetworkRoute.direct(_revision), purpose: purpose).timeout,
          isNotNull,
          reason: purpose.name,
        );
      }
    });

    test('settingsFor wires the budget through', () {
      final settings = _settings(NetworkRoute.direct(_revision));
      expect(
        settings.timeouts.connectTimeout,
        RhttpClientFactory.directConnectTimeout,
      );
      expect(
        settings.timeouts.timeout,
        RhttpClientFactory.directRequestTimeout,
      );
    });

    test(
      'live network policy fails loudly before ParfaitTransport.init even when ParfaitNative is initialized',
      () async {
        expect(native.ParfaitNative.isInitialized, isTrue);
        expect(native.ParfaitTransport.isLiveEnabled, isFalse);
        final policy = NetworkAccessPolicy(dohEndpoints: const []);
        addTearDown(policy.dispose);
        final destination = policy.registry.require(
          Uri.parse('https://app-api.pixiv.net/v1/illust/detail'),
          PixivDestinationPurpose.appApi,
        );
        await expectLater(
          () => policy.executeRequest(
            destination: destination,
            request: http.Request('GET', destination.uri),
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('ParfaitTransport.init() has not been called'),
            ),
          ),
        );
      },
    );
  });
}
