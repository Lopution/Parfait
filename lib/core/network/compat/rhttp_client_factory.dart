import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:parfait_native/parfait_native.dart' as native;

import 'network_contracts.dart';

/// Maps a [NetworkRoute] to a native `parfait-net` (`hyper` + `rustls`)
/// client.
///
/// This is the transport replacement point: one factory takes the only
/// functional decision — which DNS source, which TLS presentation, whether
/// certificate verification stays on (always true against bundled WebPKI
/// roots), and how long the tier may spend before the ladder moves on — for a
/// given tier.
///
/// Every client is created via [native.ParfaitHttpClient.createSync]. The Rust
/// transport client is stateless per handle: DNS resolution and ECH discovery
/// live in the injected `SecureResolver` (`DohResolver` on the Dart side),
/// while `ParfaitNetworkPolicy` consumes its results and owns route memory.
abstract final class RhttpClientFactory {
  /// Connection budget for the `direct` tier.
  ///
  /// Inside the wall `direct` is a guaranteed loss: system DNS answers for
  /// pixiv hosts are polluted, so the attempt either blackholes or the
  /// real-SNI handshake is reset. It must fail fast enough that the ladder
  /// still has room for the tiers that can actually succeed. Outside the wall
  /// it connects in well under a second, so a short budget costs nothing.
  ///
  /// Measured on a mainland device (2026-08-30): with no timeout configured
  /// at all, the direct attempt hung on a polluted address until the API
  /// client's outer 20s budget fired, and the `ech` / `dohRealSni` tiers were
  /// never reached — confirmed by packet capture (only one plaintext UDP DNS
  /// query on the wire, zero DoH/ECH connections).
  static const directConnectTimeout = Duration(seconds: 3);

  /// Connection budget for the fallback tiers (ech / dohRealSni / noSni…).
  ///
  /// Larger than [directConnectTimeout] because these are the paths expected
  /// to succeed; on the same mainland device the ECH front handshake
  /// completed in ~0.54s and DoH answered in ~0.11s.
  static const fallbackConnectTimeout = Duration(seconds: 4);

  /// Connection budget for an image mirror's `direct` tier, the path a
  /// mirror is expected to answer on (see [timeoutsFor]).
  ///
  /// Measured from a mainland home network (2026-10-14): about half of the
  /// SYNs to Cloudflare-hosted mirrors were lost, so a connect took 0.4 s
  /// or, after one retransmit, 1.3 s, and 3 of 20 test requests timed out
  /// on a 3 s or 4 s budget. SYNs go out at 0, 1, 3 and 7 s; this budget
  /// lets the fourth one land.
  static const mirrorDirectConnectTimeout = Duration(seconds: 8);

  /// Total budget for the `direct` tier on non-streaming exits.
  static const directRequestTimeout = Duration(seconds: 5);

  /// Total budget for a fallback tier on non-streaming exits.
  ///
  /// The ladder runs at most three tiers within the API client's single
  /// [PixivHttpClient.defaultRequestTimeout] (20s) budget, so the worst case
  /// is [directRequestTimeout] + 2 × [fallbackRequestTimeout] = 19s and the
  /// outer timeout stays the backstop it was meant to be rather than the
  /// thing that fires first.
  static const fallbackRequestTimeout = Duration(seconds: 7);

  /// Builds one pooled client for [route]. [canonicalHost] is the canonical
  /// Pixiv host from the registry; it is what the request URL carries (and
  /// therefore what SNI / Host / certificate hostname verification use).
  ///
  /// [purpose] selects the time budget shape and the HTTP version: image and
  /// download exits stream their body, so they get a connect budget only,
  /// and they run over HTTP/1.1 ([httpVersionFor]).
  static http.Client create(
    NetworkRoute route,
    String canonicalHost,
    PixivDestinationPurpose purpose,
  ) {
    if (!native.ParfaitTransport.isLiveEnabled) {
      throw StateError('ParfaitTransport.init() has not been called');
    }
    final config = settingsFor(
      route,
      destinationHost: canonicalHost,
      purpose: purpose,
    );
    return native.ParfaitHttpClient.createSync(
      config: config,
      buffered: !_isStreaming(purpose),
    );
  }

  /// The native [native.TransportClientConfig] for [route]. Pure mapping;
  /// unit-tested offline without touching native FFI.
  static native.TransportClientConfig settingsFor(
    NetworkRoute route, {
    required String destinationHost,
    required PixivDestinationPurpose purpose,
  }) {
    _checkRoute(route);
    final tlsMode = switch (route.kind) {
      NetworkRouteKind.ech => native.TransportTlsMode.ech,
      NetworkRouteKind.noSni ||
      NetworkRouteKind.bootstrapNoSni => native.TransportTlsMode.noSni,
      NetworkRouteKind.direct ||
      NetworkRouteKind.dohRealSni => native.TransportTlsMode.realSni,
    };
    final address = route.address;
    return native.TransportClientConfig(
      httpVersion: httpVersionFor(purpose),
      tlsMode: tlsMode,
      echConfigList: route.kind == NetworkRouteKind.ech
          ? Uint8List.fromList(route.echConfig!)
          : null,
      dnsOverrides: address == null
          ? const {}
          : {
              destinationHost: [address.address],
            },
      timeouts: timeoutsFor(
        route,
        destinationHost: destinationHost,
        purpose: purpose,
      ),
    );
  }

  /// The HTTP version for a [purpose] exit.
  ///
  /// Images and downloads use HTTP/1.1: every concurrent transfer gets its
  /// own connection. Over HTTP/2 the whole image pipeline shared one
  /// connection, so a single lossy or throttled flow stalled every image at
  /// once — measured on a mainland network (2026-10-03, 30 feed thumbnails,
  /// 8 in flight), one h2 connection gave a 605 KB/s median and dropped to
  /// 81 KB/s, while the HTTP/1.1 pool held a 1.2 MB/s median and never fell
  /// below 832 KB/s. Abandoning an HTTP/1.1 body also closes its connection,
  /// so a throttled connection is never handed to the next request.
  ///
  /// Every other exit lets rustls/hyper negotiate HTTP/2 or HTTP/1.1 via ALPN.
  /// Forcing `prior_knowledge` HTTP/2 breaks perfectly valid Pixiv edges that
  /// do not advertise h2.
  static native.TransportHttpVersion httpVersionFor(
    PixivDestinationPurpose purpose,
  ) => purpose == PixivDestinationPurpose.image
      ? native.TransportHttpVersion.http1Only
      : native.TransportHttpVersion.negotiate;

  /// The time budget for [route] on a [purpose] exit.
  ///
  /// Streaming exits (images, downloads) get **no** total timeout: a total
  /// timeout covers the whole request including the body, so setting it would
  /// abort a large transfer mid-download. Their protection is the connect
  /// budget plus the ladder's own failure classification.
  ///
  /// An image mirror's direct tier is the path expected to succeed (the
  /// ladder tries it first), so it gets [mirrorDirectConnectTimeout]
  /// instead of the fast-fail budget.
  static native.TransportTimeoutConfig timeoutsFor(
    NetworkRoute route, {
    required String destinationHost,
    required PixivDestinationPurpose purpose,
  }) {
    final isDirect = route.kind == NetworkRouteKind.direct;
    return native.TransportTimeoutConfig(
      connectTimeout: !isDirect
          ? fallbackConnectTimeout
          : isImageMirror(purpose, destinationHost)
          ? mirrorDirectConnectTimeout
          : directConnectTimeout,
      timeout: _isStreaming(purpose)
          ? null
          : (isDirect ? directRequestTimeout : fallbackRequestTimeout),
    );
  }

  /// Whether the exit streams a response body whose size is unbounded.
  static bool _isStreaming(PixivDestinationPurpose purpose) =>
      purpose == PixivDestinationPurpose.image;

  static void _checkRoute(NetworkRoute route) {
    if (route.kind == NetworkRouteKind.ech &&
        (route.echConfig == null || route.echConfig!.isEmpty)) {
      throw ArgumentError('ECH route without usable echConfig');
    }
    if (route.kind != NetworkRouteKind.direct && route.address == null) {
      throw ArgumentError('strict route must carry a connect address');
    }
    if (route.kind == NetworkRouteKind.direct && route.address != null) {
      throw ArgumentError('direct route must not carry an address');
    }
  }
}
