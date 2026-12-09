import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:parfait/core/network/compat/dns_message.dart';
import 'package:parfait/core/network/compat/network_contracts.dart';
import 'package:parfait/core/network/compat/network_policy.dart';
import 'package:parfait/core/network/compat/secure_resolver.dart';
import 'package:parfait/core/network/compat/secure_resolver_support.dart';
import 'package:parfait/core/network/local_network_address.dart';

/// Scripted DoH server standing in for `https://1.1.1.1/dns-query`.
class _FakeDohServer {
  _FakeDohServer({
    String address = '1.1.1.1',
    this.statusCode = 200,
    this.rcode = 0,
  }) : ip = InternetAddress(address);

  final InternetAddress ip;
  String? host;
  final int statusCode;
  final int rcode;
  int ttl = 60;
  final requests = <http.Request>[];
  Completer<void>? block;
  Duration delay = Duration.zero;
  Uint8List? httpsEchRdata;
  int httpsTtl = 60;

  Future<http.StreamedResponse> handle(http.Request request) async {
    requests.add(request);
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    if (block != null) await block!.future;
    if (statusCode != 200) {
      return http.StreamedResponse(
        const Stream.empty(),
        statusCode,
        request: request,
      );
    }
    final query = decodeResponse(request.bodyBytes);
    final id = query.id;
    final name = query.question?.name ?? '';
    final qtype = query.question?.type ?? 1;
    final flags = 0x8180 | (rcode & 0x0f);
    final answer = qtype == 65
        ? (httpsEchRdata == null ? null : _rr(65, httpsTtl, httpsEchRdata!))
        : _rr(
            1,
            ttl,
            ip.rawAddress.isNotEmpty ? ip.rawAddress : const [9, 9, 9, 9],
          );
    return http.StreamedResponse(
      Stream.value([
        ..._header(id, flags, 1, answer == null ? 0 : 1),
        ..._question(name, type: qtype),
        ...?answer,
      ]),
      200,
      request: request,
    );
  }
}

List<int> _u16(int v) => [(v >> 8) & 0xff, v & 0xff];

List<int> _u32(int v) => [
  (v >> 24) & 0xff,
  (v >> 16) & 0xff,
  (v >> 8) & 0xff,
  v & 0xff,
];

List<int> _labels(String name) => [
  for (final label in name.split('.')) ...[label.length, ...label.codeUnits],
  0,
];

List<int> _rr(int type, int ttl, List<int> rdata) => [
  0xc0,
  0x0c,
  ..._u16(type),
  0,
  1,
  ..._u32(ttl),
  ..._u16(rdata.length),
  ...rdata,
];

/// HTTPS RDATA with the `ech` SvcParam (key 5).
Uint8List _echRdata(List<int> echBytes) => Uint8List.fromList([
  0,
  1,
  ..._labels('cloudflare-ech.com'),
  0,
  5,
  ..._u16(echBytes.length),
  ...echBytes,
]);

List<int> _header(int id, int flags, int qd, int an) => [
  ..._u16(id),
  ..._u16(flags),
  ..._u16(qd),
  ..._u16(an),
  0,
  0,
  0,
  0,
];

List<int> _question(String name, {int type = 1}) => [
  ..._labels(name),
  ..._u16(type),
  0,
  1,
];

class _DohServerClient extends http.BaseClient {
  _DohServerClient(this.servers);

  final List<_FakeDohServer> servers;
  final requests = <http.Request>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final req = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..bodyBytes = await request.finalize().toBytes();
    requests.add(req);
    final server = servers.firstWhere(
      (s) =>
          request.url.host == s.ip.address ||
          (s.host != null && request.url.host == s.host),
      orElse: () => throw StateError('unexpected endpoint ${request.url}'),
    );
    return server.handle(req);
  }
}

const _revision = NetworkRevision(0);

DohResolver _resolver(
  http.Client client, {
  List<String> endpoints = const ['https://1.1.1.1/dns-query'],
  List<String>? echEndpoints,
  Set<String> blockedHosts = const {},
  DateTime Function() clock = DateTime.now,
  Duration requestTimeout = const Duration(seconds: 5),
  int maxResponseBytes = 65536,
}) {
  final resolver = DohResolver(
    endpointUrls: endpoints,
    echEndpointUrls: echEndpoints,
    blockedHosts: blockedHosts,
    client: client,
    clock: clock,
    requestTimeout: requestTimeout,
    maxResponseBytes: maxResponseBytes,
  );
  addTearDown(resolver.dispose);
  return resolver;
}

/// The two lookups most tests make, at [_revision].
extension on DohResolver {
  Future<ResolvedHost> pixiv() =>
      resolve('app-api.pixiv.net', revision: _revision);

  Future<EchConfigResult> ech() =>
      lookupEchConfig('cloudflare-ech.com', revision: _revision);
}

void main() {
  test('resolves a host to its public address via DoH wire format', () async {
    final server = _FakeDohServer(address: '1.1.1.1');
    final client = _DohServerClient([server]);
    final resolver = _resolver(client);

    final result = await resolver.pixiv();

    expect(result.addresses.single.address, server.ip.address);
    expect(result.dnsSource, DnsSource.doh);
    expect(result.host, 'app-api.pixiv.net');
    expect(result.ttl, const Duration(seconds: 60));
    // Wire-level check: a proper RFC 8484 POST.
    final wire = server.requests.single;
    expect(wire.method, 'POST');
    expect(wire.headers['content-type'], 'application/dns-message');
    expect(wire.url.host, '1.1.1.1');
    expect(wire.url.path, '/dns-query');
    final query = decodeResponse(wire.bodyBytes);
    expect(query.question?.name, 'app-api.pixiv.net');
    expect(query.question?.type, 1);
  });

  test('TTL is clamped to the configured bounds', () async {
    final tiny = _FakeDohServer(address: '1.1.1.1')..ttl = 1;
    final huge = _FakeDohServer(address: '1.1.1.1')..ttl = 3600 * 24 * 30;
    await _expectTtl(tiny, const Duration(seconds: 5));
    await _expectTtl(huge, const Duration(minutes: 10));
  });

  test(
    'caches address answers until TTL and returns defensive copies',
    () async {
      final base = DateTime(2026, 8, 31, 12);
      var now = base;
      final server = _FakeDohServer()..ttl = 30;
      final resolver = _resolver(_DohServerClient([server]), clock: () => now);

      final first = await resolver.pixiv();
      final cached = await resolver.pixiv();

      expect(cached.addresses.single.address, '1.1.1.1');
      expect(identical(first.addresses, cached.addresses), isFalse);
      expect(server.requests, hasLength(1));

      now = base.add(const Duration(seconds: 31));
      await resolver.pixiv();
      expect(server.requests, hasLength(2));
    },
  );

  test('concurrent address lookups share one wire query; a cancel ends '
      'only its own wait', () async {
    final gate = Completer<void>();
    final server = _FakeDohServer(address: '1.1.1.1')..block = gate;
    final resolver = _resolver(_DohServerClient([server]));
    final cancel = _TestCancelSignal();

    final cancelled = resolver.resolve(
      'app-api.pixiv.net',
      revision: _revision,
      cancelSignal: cancel,
    );
    final first = resolver.resolve(
      'app-api.pixiv.net',
      revision: _revision,
      cancelSignal: _TestCancelSignal(),
    );
    final second = resolver.pixiv();
    await Future<void>.delayed(Duration.zero);
    expect(server.requests, hasLength(1));

    cancel.cancel();
    await expectLater(cancelled, throwsA(isA<NetworkFailureException>()));
    gate.complete();
    final results = await Future.wait([first, second]);
    expect(results[0].addresses, results[1].addresses);
    expect(server.requests, hasLength(1));
  });

  test('fails over to the next endpoint in order', () async {
    final broken = _FakeDohServer(address: '1.1.1.1', statusCode: 503);
    final healthy = _FakeDohServer(address: '8.8.8.8');
    final client = _DohServerClient([broken, healthy]);
    final resolver = _resolver(
      client,
      endpoints: ['https://1.1.1.1/dns-query', 'https://8.8.8.8/dns-query'],
    );

    final result = await resolver.pixiv();
    expect(result.addresses.single.address, healthy.ip.address);
    expect(broken.requests, hasLength(1));
    // The failing endpoint is remembered and temporarily skipped.
    final again = await resolver.resolve('i.pximg.net', revision: _revision);
    expect(again.addresses.single.address, healthy.ip.address);
    expect(broken.requests, hasLength(1));
    expect(healthy.requests, hasLength(2));
  });

  test('a blocked local endpoint is skipped without a request', () async {
    final local = _FakeDohServer(address: '192.168.1.2');
    final public = _FakeDohServer(address: '8.8.8.8');
    final resolver = _resolver(
      _DohServerClient([local, public]),
      endpoints: const [
        'https://192.168.1.2/dns-query',
        'https://8.8.8.8/dns-query',
      ],
      blockedHosts: const {'192.168.1.2'},
    );

    final result = await resolver.pixiv();
    expect(result.addresses.single.address, public.ip.address);
    expect(local.requests, isEmpty);
  });

  test(
    'rejects http, userinfo, and loopback endpoints and blocks ECH hosts',
    () async {
      final fake = _FakeDohServer(address: '192.168.1.2');
      final client = _DohServerClient([fake]);
      for (final bad in const [
        'http://1.1.1.1/dns-query',
        'https://user:pass@1.1.1.1/dns-query',
        'https://127.0.0.1/dns-query',
        'https://[::1]/dns-query',
        'https://[::ffff:127.0.0.1]/dns-query',
        'https://localhost/dns-query',
      ]) {
        final resolver = _resolver(client, endpoints: [bad]);
        await expectLater(
          resolver.pixiv(),
          throwsA(isA<SecureResolutionException>()),
          reason: bad,
        );
        await expectLater(
          resolver.ech(),
          throwsA(isA<SecureResolutionException>()),
          reason: 'ech:$bad',
        );
      }

      final blockedEch = _resolver(
        client,
        endpoints: const ['https://192.168.1.2/dns-query'],
        blockedHosts: const {'192.168.1.2'},
      );
      await expectLater(blockedEch.ech(), throwsA(isA<LocalNetworkBlocked>()));
      expect(fake.requests, isEmpty);
    },
  );

  test('all endpoints down raises SecureResolutionException', () async {
    final client = _DohServerClient([
      _FakeDohServer(address: '1.1.1.1', statusCode: 500),
      _FakeDohServer(address: '8.8.8.8', statusCode: 500),
    ]);
    final resolver = _resolver(
      client,
      endpoints: ['https://1.1.1.1/dns-query', 'https://8.8.8.8/dns-query'],
    );

    await expectLater(
      resolver.pixiv(),
      throwsA(isA<SecureResolutionException>()),
    );
  });

  test('non-OK rcode is rejected as a resolution failure', () async {
    final nxdomain = _FakeDohServer(address: '1.1.1.1', rcode: 3);
    final resolver = _resolver(_DohServerClient([nxdomain]));

    await expectLater(
      resolver.pixiv(),
      throwsA(isA<SecureResolutionException>()),
    );
  });

  test('unresolvable hosts are rejected before any network I/O', () async {
    final server = _FakeDohServer(address: '1.1.1.1');
    final client = _DohServerClient([server]);
    final resolver = _resolver(client);

    await expectLater(
      resolver.resolve('127.0.0.1', revision: _revision),
      throwsA(isA<SecureResolutionException>()),
    );
    expect(client.requests, isEmpty);
  });

  test(
    'policy wiring: default resolver is DoH and scoped by registry',
    () async {
      final server = _FakeDohServer(address: '1.1.1.1');
      final policy = NetworkAccessPolicy(
        dohEndpoints: ['https://1.1.1.1/dns-query'],
        clientFactory: (route, canonicalHost, _) => _RouteAwareClient(route),
      );
      // Inject a scripted doh client via a custom resolver instead: the
      // policy itself uses its own DohResolver; to observe the resolver we
      // need the injected client. Use the real DohResolver with scripted
      // client through policy construction.
      await policy.dispose();
      final resolver = DohResolver(
        endpointUrls: ['https://1.1.1.1/dns-query'],
        client: _DohServerClient([server]),
      );
      final scoped = NetworkAccessPolicy(resolver: resolver);
      addTearDown(scoped.dispose);

      // Any allowed Pixiv host passes through.
      final destination = scoped.registry.require(
        Uri.parse('https://app-api.pixiv.net/v1/illust/prime'),
        PixivDestinationPurpose.appApi,
      );
      final result = await scoped.resolve(destination);
      expect(result.dnsSource, DnsSource.doh);
      expect(result.addresses.single.address, server.ip.address);

      // A non-Pixiv host never reaches the resolver via the registry.
      expect(
        () => scoped.registry.require(
          Uri.parse('https://evil.example.com/'),
          PixivDestinationPurpose.appApi,
        ),
        throwsA(isA<PixivDestinationException>()),
      );
    },
  );

  test('requests time out and surface as a resolution failure', () async {
    final server = _FakeDohServer()..delay = const Duration(milliseconds: 200);
    final resolver = _resolver(
      _DohServerClient([server]),
      requestTimeout: const Duration(milliseconds: 20),
    );
    await expectLater(resolver.pixiv(), throwsA(isA<TimeoutException>()));
  });

  test('oversized responses are rejected', () async {
    // A fake server that returns a body larger than the cap.
    final resolver = _resolver(_HugeClient(), maxResponseBytes: 512);
    await expectLater(
      resolver.pixiv(),
      throwsA(isA<SecureResolutionException>()),
    );
  });
  test('policy default DoH endpoints map Cloudflare anycast IPs', () {
    // The bootstrap contract: default DoH endpoints are domain URLs whose
    // hostnames have static anycast IP mappings.
    // Asserting the wiring here catches a regression where the policy stops
    // pinning DC IPs and silently re-enters polluted system-DNS resolution.
    final policy = NetworkAccessPolicy();
    addTearDown(policy.dispose);
    final resolver = policy.resolver;
    expect(resolver, isA<DohResolver>());
    final doh = resolver as DohResolver;
    // Quick reflection-free check: the effective endpoint list is the
    // Cloudflare/Google domain form (IP literals would re-enter recursion).
    // hostOverrides is a public field; assert the main host is covered.
    expect(
      doh.hostOverrides.keys,
      contains('1dot1dot1dot1.cloudflare-dns.com'),
    );
    expect(
      doh.hostOverrides['1dot1dot1dot1.cloudflare-dns.com']!.first.address,
      '104.16.248.249',
    );
  });
  group('lookupEchConfig', () {
    test(
      'uses the dedicated ECH endpoints (Alicdn) instead of the A-record ones',
      () async {
        final echServer = _FakeDohServer(address: '223.5.5.5')
          ..host = 'dns.alidns.com'
          ..httpsEchRdata = _echRdata([0xfe, 0x0d])
          ..httpsTtl = 60;
        final aServer = _FakeDohServer();
        final resolver = _resolver(
          _DohServerClient([echServer, aServer]),
          echEndpoints: const ['https://dns.alidns.com/dns-query'],
        );

        final result = await resolver.ech();

        expect(result.echConfig, [0xfe, 0x0d]);
        // The ECH query went to the alidns endpoint, while the A-record query
        // still uses the original endpoint list.
        expect((await resolver.pixiv()).addresses.single.address, '1.1.1.1');
      },
    );

    test('extracts ech config from an HTTPS RR answer', () async {
      final server = _FakeDohServer(address: '1.1.1.1')
        ..httpsEchRdata = _echRdata([0xfe, 0x0d, 1, 2, 3])
        ..httpsTtl = 120;
      final resolver = _resolver(_DohServerClient([server]));

      final result = await resolver.ech();

      expect(result.echConfig, [0xfe, 0x0d, 1, 2, 3]);
      expect(result.ttl, const Duration(seconds: 120));
      final wire = server.requests.single;
      final query = decodeResponse(wire.bodyBytes);
      expect(query.question?.name, 'cloudflare-ech.com');
      expect(query.question?.type, 65);
    });

    test('TTL is clamped for ECH config like addresses', () async {
      final huge = _FakeDohServer(address: '1.1.1.1')
        ..httpsEchRdata = _echRdata([1])
        ..httpsTtl = 3600 * 24 * 30;
      final resolver = _resolver(_DohServerClient([huge]));

      final result = await resolver.ech();
      expect(result.ttl, const Duration(minutes: 10));
    });

    test('caches ECH config until TTL and returns defensive copies', () async {
      final base = DateTime(2026, 8, 31, 12);
      var now = base;
      final server = _FakeDohServer()
        ..httpsEchRdata = _echRdata([1, 2, 3])
        ..httpsTtl = 30;
      final resolver = _resolver(_DohServerClient([server]), clock: () => now);

      final first = await resolver.ech();
      first.echConfig[0] = 99;
      final cached = await resolver.ech();

      expect(cached.echConfig, [1, 2, 3]);
      expect(server.requests, hasLength(1));

      now = base.add(const Duration(seconds: 31));
      await resolver.ech();
      expect(server.requests, hasLength(2));
    });

    test('revision change invalidates ECH config cache', () async {
      final server = _FakeDohServer(address: '1.1.1.1')
        ..httpsEchRdata = _echRdata([1, 2, 3]);
      final resolver = _resolver(_DohServerClient([server]));

      await resolver.ech();
      await resolver.lookupEchConfig(
        'cloudflare-ech.com',
        revision: const NetworkRevision(8, networkIdentity: 'cellular'),
      );

      expect(server.requests, hasLength(2));
    });

    test('concurrent ECH lookups share one wire query, cancellable or '
        'not', () async {
      final gate = Completer<void>();
      final server = _FakeDohServer(address: '1.1.1.1')
        ..httpsEchRdata = _echRdata([1, 2, 3])
        ..block = gate;
      final resolver = _resolver(_DohServerClient([server]));
      final cancel = _TestCancelSignal();
      Future<EchConfigResult> lookup(NetworkCancelSignal signal) =>
          resolver.lookupEchConfig(
            'cloudflare-ech.com',
            revision: _revision,
            cancelSignal: signal,
          );

      final cancelled = lookup(cancel);
      final first = lookup(_TestCancelSignal());
      final second = resolver.ech();
      await Future<void>.delayed(Duration.zero);
      expect(server.requests, hasLength(1));

      cancel.cancel();
      await expectLater(cancelled, throwsA(isA<NetworkFailureException>()));
      gate.complete();
      final results = await Future.wait([first, second]);
      expect(results[0].echConfig, results[1].echConfig);
      await resolver.ech();
      expect(server.requests, hasLength(1), reason: 'answered and cached');
    });

    test(
      'no ech SvcParam → SecureResolutionException (no silent fallback)',
      () async {
        final server = _FakeDohServer(address: '1.1.1.1'); // httpsEchRdata null
        final resolver = _resolver(_DohServerClient([server]));

        await expectLater(
          resolver.ech(),
          throwsA(isA<SecureResolutionException>()),
        );
      },
    );

    test('endpoint failover applies to ECH lookups', () async {
      final broken = _FakeDohServer(statusCode: 503);
      final healthy = _FakeDohServer(address: '8.8.8.8')
        ..httpsEchRdata = _echRdata([9, 9]);
      final resolver = _resolver(
        _DohServerClient([broken, healthy]),
        endpoints: const [
          'https://1.1.1.1/dns-query',
          'https://8.8.8.8/dns-query',
        ],
      );

      final result = await resolver.ech();
      expect(result.echConfig, [9, 9]);
      expect(broken.requests, hasLength(1));
    });
  });

  group('native parfait-net FFI seam', () {
    test(
      'native DohResolver seeds, rebinds, validates names, cancels, and disposes',
      () async {
        final resolver = DohResolver(
          endpointUrls: const ['https://1.1.1.1/dns-query'],
          blockedHosts: const {'192.168.1.2'},
        );
        expect(resolver.nativeHandle, isNotNull);

        resolver.seedEchConfig(
          'cloudflare-ech.com',
          _revision,
          EchConfigResult(
            echConfig: const [0xfe, 0x0d, 1, 2],
            ttl: const Duration(minutes: 5),
            frontAddresses: [InternetAddress('104.16.248.249')],
          ),
        );
        final cached = resolver.cachedEchConfig(
          'cloudflare-ech.com',
          _revision,
        );
        expect(cached?.echConfig, const [0xfe, 0x0d, 1, 2]);
        expect(cached?.frontAddresses.single.address, '104.16.248.249');

        resolver.rebindInitialIdentity('wifi');
        final rebound = resolver.cachedEchConfig(
          'cloudflare-ech.com',
          const NetworkRevision(0, networkIdentity: 'wifi'),
        );
        expect(rebound?.echConfig, const [0xfe, 0x0d, 1, 2]);

        await expectLater(
          resolver.resolve('127.0.0.1', revision: _revision),
          throwsA(isA<SecureResolutionException>()),
        );

        final cancelled = _TestCancelSignal()..cancel();
        await expectLater(
          resolver.resolve(
            'app-api.pixiv.net',
            revision: _revision,
            cancelSignal: cancelled,
          ),
          throwsA(
            isA<NetworkFailureException>().having(
              (e) => e.kind,
              'kind',
              NetworkFailureKind.cancelled,
            ),
          ),
        );

        await expectLater(
          resolver.resolve('app-api.pixiv.net', revision: _revision),
          throwsA(isA<StateError>()),
        );

        await resolver.dispose();
        expect(resolver.nativeHandle, isNull);
        await expectLater(
          resolver.resolve('app-api.pixiv.net', revision: _revision),
          throwsA(isA<StateError>()),
        );
      },
    );

    test(
      'native SystemSecureResolver validates DNS names and honours cancellation',
      () async {
        const resolver = SystemSecureResolver();
        await expectLater(
          resolver.resolve('127.0.0.1', revision: _revision),
          throwsA(isA<SecureResolutionException>()),
        );
        final cancelled = _TestCancelSignal()..cancel();
        await expectLater(
          resolver.resolve(
            'app-api.pixiv.net',
            revision: _revision,
            cancelSignal: cancelled,
          ),
          throwsA(
            isA<NetworkFailureException>().having(
              (e) => e.kind,
              'kind',
              NetworkFailureKind.cancelled,
            ),
          ),
        );
        await expectLater(
          resolver.resolve('app-api.pixiv.net', revision: _revision),
          throwsA(isA<StateError>()),
        );
      },
    );

    test(
      'native NetworkAccessPolicy enforces blocked hosts, diagnostics, and dispose',
      () async {
        final policy = NetworkAccessPolicy(
          registry: PixivDestinationRegistry(
            extraImageHosts: const {'proxy.local'},
          ),
          localNetworkBlockedHosts: const {'proxy.local'},
        );
        final dest = policy.registry.require(
          Uri.parse('https://proxy.local/img.jpg'),
          PixivDestinationPurpose.image,
        );
        await expectLater(
          policy.executeNativeRequest(
            destination: dest,
            request: http.Request('GET', dest.uri),
            cancelSignal: null,
            background: false,
            pin: null,
            track: null,
          ),
          throwsA(isA<LocalNetworkBlocked>()),
        );

        policy.recordFailure(
          host: 'app-api.pixiv.net',
          purpose: PixivDestinationPurpose.appApi,
          route: NetworkRoute.direct(policy.revision),
          error: const NetworkFailureException(NetworkFailureKind.connect),
          latency: const Duration(milliseconds: 25),
        );
        expect(policy.diagnostics.events, hasLength(1));
        expect(policy.diagnostics.events.single.host, 'app-api.pixiv.net');
        expect(
          policy.diagnostics.events.single.failure,
          NetworkFailureKind.connect,
        );

        policy.diagnostics.clear();
        expect(policy.diagnostics.events, isEmpty);

        // Late cancel after token release must not touch a disposed opaque.
        final lateSignal = _TestCancelSignal();
        final bound = bindNativeCancel(lateSignal);
        bound.release();
        lateSignal.cancel();
        await Future<void>.delayed(Duration.zero);

        await policy.dispose();
        await expectLater(
          policy.executeNativeRequest(
            destination: dest,
            request: http.Request('GET', dest.uri),
            cancelSignal: null,
            background: false,
            pin: null,
            track: null,
          ),
          throwsA(isA<StateError>()),
        );
      },
    );
  });
}

Future<void> _expectTtl(_FakeDohServer server, Duration expected) async {
  final resolver = _resolver(_DohServerClient([server]));
  final result = await resolver.pixiv();
  expect(result.ttl, expected);
}

class _TestCancelSignal implements NetworkCancelSignal {
  final _completer = Completer<void>();
  bool _cancelled = false;

  void cancel() {
    _cancelled = true;
    if (!_completer.isCompleted) _completer.complete();
  }

  @override
  bool get isCancelled => _cancelled;

  @override
  Future<void> get whenCancel => _completer.future;
}

class _RouteAwareClient extends http.BaseClient {
  _RouteAwareClient(this.route);

  final NetworkRoute route;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    throw StateError('unexpected real send in policy test');
  }
}

class _HugeClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return http.StreamedResponse(
      Stream<List<int>>.value(List.filled(4096, 0xab)),
      200,
      request: request,
    );
  }
}
