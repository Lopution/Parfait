import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:parfait_native/parfait_native.dart' as native;

import '../../settings/network_endpoint_validation.dart';
import '../local_network_address.dart';
import 'dns_message.dart';
import 'network_contracts.dart';
import 'secure_resolver_support.dart';

export 'secure_resolver_support.dart' show isPublicNetworkAddress;

abstract interface class SecureResolver {
  Future<ResolvedHost> resolve(
    String host, {
    required NetworkRevision revision,
    NetworkCancelSignal? cancelSignal,
  });

  Future<void> dispose();
}

abstract interface class EchConfigResolver {
  Future<EchConfigResult> lookupEchConfig(
    String frontHost, {
    required NetworkRevision revision,
    NetworkCancelSignal? cancelSignal,
  });
}

class EchConfigResult {
  EchConfigResult({
    required List<int> echConfig,
    required this.ttl,
    List<InternetAddress> frontAddresses = const [],
  }) : echConfig = Uint8List.fromList(echConfig),
       frontAddresses = List<InternetAddress>.unmodifiable(frontAddresses);

  final Uint8List echConfig;
  final Duration ttl;
  final List<InternetAddress> frontAddresses;
}

class ResolvedHost {
  ResolvedHost({
    required this.host,
    required List<InternetAddress> addresses,
    required this.dnsSource,
    required this.revision,
    this.ttl = const Duration(seconds: 30),
  }) : addresses = List.unmodifiable(addresses);

  final String host;
  final List<InternetAddress> addresses;
  final DnsSource dnsSource;
  final NetworkRevision revision;
  final Duration ttl;
}

/// Resolver backed by `parfait-net::resolver::SystemSecureResolver`.
class SystemSecureResolver implements SecureResolver {
  const SystemSecureResolver({this.lookupTimeout = const Duration(seconds: 8)});

  final Duration lookupTimeout;

  @override
  Future<ResolvedHost> resolve(
    String host, {
    required NetworkRevision revision,
    NetworkCancelSignal? cancelSignal,
  }) async {
    validateDnsName(host);
    if (cancelSignal?.isCancelled ?? false) {
      throw const NetworkFailureException(NetworkFailureKind.cancelled);
    }
    if (!native.ParfaitTransport.isLiveEnabled) {
      throw StateError('ParfaitTransport.init() has not been called');
    }
    return _runNative(
      cancelSignal,
      (token) => native.policySystemResolve(
        host: host,
        revisionValue: revision.value,
        networkIdentity: revision.networkIdentity,
        timeoutMs: lookupTimeout.inMilliseconds,
        cancelToken: token,
      ),
      _resolvedFromDto,
    );
  }

  @override
  Future<void> dispose() async {}
}

/// DoH (RFC 8484) resolver speaking `application/dns-message` over HTTPS.
///
/// Production (`client == null`) runs directly on Rust's
/// `parfait-net::resolver::DohResolver`; injecting an explicit fake [client]
/// activates the compact test adapter.
class DohResolver implements SecureResolver, EchConfigResolver {
  DohResolver({
    required List<String> endpointUrls,
    http.Client? client,
    this.hostOverrides = const {},
    List<String>? echEndpointUrls,
    this.blockedHosts = const {},
    this.maxResponseBytes = 64 * 1024,
    this.maxTtl = const Duration(minutes: 10),
    this.minTtl = const Duration(seconds: 5),
    this.requestTimeout = const Duration(seconds: 8),
    this.maxAddresses = 8,
    this.endpointFailureWindow = const Duration(seconds: 30),
    this.clock = DateTime.now,
  }) : assert(endpointUrls.isNotEmpty, 'at least one DoH endpoint required'),
       _native = client == null
           ? native.policyDohResolverNew(
               configJson: jsonEncode({
                 'endpointUrls': endpointUrls,
                 'echEndpointUrls': echEndpointUrls ?? endpointUrls,
                 'hostOverrides': {
                   for (final e in hostOverrides.entries)
                     e.key: [for (final a in e.value) a.address],
                 },
                 'blockedHosts': blockedHosts.toList(growable: false),
                 'maxResponseBytes': maxResponseBytes,
                 'minTtlMs': minTtl.inMilliseconds,
                 'maxTtlMs': maxTtl.inMilliseconds,
                 'requestTimeoutMs': requestTimeout.inMilliseconds,
                 'maxAddresses': maxAddresses,
                 'endpointFailureWindowMs':
                     endpointFailureWindow.inMilliseconds,
               }),
             )
           : null,
       _client = client,
       _endpoints = List.of(endpointUrls),
       _echEndpoints = List.of(echEndpointUrls ?? endpointUrls);

  final Map<String, List<InternetAddress>> hostOverrides;
  final Set<String> blockedHosts;
  final int maxResponseBytes;
  final Duration maxTtl;
  final Duration minTtl;
  final Duration requestTimeout;
  final int maxAddresses;
  final Duration endpointFailureWindow;
  final DateTime Function() clock;

  final native.NativeDohResolver? _native;
  final http.Client? _client;
  final List<String> _endpoints;
  final List<String> _echEndpoints;
  bool _disposed = false;
  int _cursor = 0;
  int _echCursor = 0;
  int _nextId = 0;
  String? _reboundIdentity;
  final _failedAt = <String, DateTime>{};
  final _cache = <String, ({Object value, DateTime at, Duration ttl})>{};
  final _inflight = <String, Future<Object>>{};

  native.NativeDohResolver? get nativeHandle => _disposed ? null : _native;

  String _cacheKey(String prefix, String host, NetworkRevision rev) =>
      '$prefix|$host|${rev.value}|${rev.networkIdentity}';

  bool _fresh(DateTime at, Duration ttl) {
    final now = clock();
    return !now.isBefore(at) && now.difference(at) < ttl;
  }

  EchConfigResult? cachedEchConfig(String frontHost, NetworkRevision revision) {
    if (_disposed) return null;
    if (_native case final handle?) {
      final raw =
          native.ParfaitPolicyHttp.dohControl(handle, 'cached_ech', {
                'frontHost': frontHost,
                'revisionValue': revision.value,
                'networkIdentity': revision.networkIdentity,
              })
              as Map<String, Object?>?;
      if (raw == null) return null;
      return EchConfigResult(
        echConfig: (raw['echConfig']! as List).cast<int>(),
        ttl: Duration(milliseconds: (raw['ttlMs']! as num).toInt()),
        frontAddresses: [
          for (final ip in (raw['frontAddresses']! as List).cast<String>())
            ?InternetAddress.tryParse(ip),
        ],
      );
    }
    final key = _cacheKey('e', frontHost, revision);
    final hit = _cache[key];
    if (hit == null || !_fresh(hit.at, hit.ttl)) {
      _cache.remove(key);
      return null;
    }
    return _copyEch(hit.value as EchConfigResult);
  }

  void seedEchConfig(
    String frontHost,
    NetworkRevision revision,
    EchConfigResult result,
  ) {
    if (_disposed || result.echConfig.isEmpty) return;
    if (_native case final handle?) {
      native.ParfaitPolicyHttp.dohControl(handle, 'seed_ech', {
        'frontHost': frontHost,
        'revisionValue': revision.value,
        'networkIdentity': revision.networkIdentity,
        'echConfig': result.echConfig,
        'ttlMs': result.ttl.inMilliseconds,
        'frontAddresses': [for (final a in result.frontAddresses) a.address],
      });
      return;
    }
    _cache[_cacheKey('e', frontHost, revision)] = (
      value: _copyEch(result),
      at: clock(),
      ttl: result.ttl,
    );
  }

  void rebindInitialIdentity(String identity) {
    if (_disposed || identity == 'initial') return;
    if (_native case final handle?) {
      native.ParfaitPolicyHttp.dohControl(handle, 'rebind_initial_identity', {
        'identity': identity,
      });
      return;
    }
    _reboundIdentity = identity;
    final rebound = NetworkRevision(0, networkIdentity: identity);
    for (final e in _cache.entries.toList(growable: false)) {
      if (!e.key.endsWith('|0|initial')) continue;
      _cache.remove(e.key);
      final nextKey =
          '${e.key.substring(0, e.key.length - 'initial'.length)}$identity';
      final value = switch (e.value.value) {
        final ResolvedHost r => ResolvedHost(
          host: r.host,
          addresses: r.addresses,
          dnsSource: r.dnsSource,
          revision: rebound,
          ttl: r.ttl,
        ),
        final other => other,
      };
      _cache[nextKey] = (value: value, at: e.value.at, ttl: e.value.ttl);
    }
  }

  @override
  Future<ResolvedHost> resolve(
    String host, {
    required NetworkRevision revision,
    NetworkCancelSignal? cancelSignal,
  }) => _dispatch<native.ResolvedHostDto, ResolvedHost>(
    prefix: 'a',
    host: host,
    revision: revision,
    cancelSignal: cancelSignal,
    nativeCall: (h, token) => native.policyDohResolve(
      resolver: h,
      host: host,
      revisionValue: revision.value,
      networkIdentity: revision.networkIdentity,
      cancelToken: token,
    ),
    mapDto: _resolvedFromDto,
    ttlOf: (r) => r.ttl,
    copy: (r) => ResolvedHost(
      host: r.host,
      addresses: r.addresses,
      dnsSource: r.dnsSource,
      revision: r.revision,
      ttl: r.ttl,
    ),
    fetchTest: () => _testFailover(
      _endpoints,
      _cursor,
      (n) => _cursor = n,
      (ep) => _testQueryA(ep, host, revision),
    ),
  );

  @override
  Future<EchConfigResult> lookupEchConfig(
    String frontHost, {
    required NetworkRevision revision,
    NetworkCancelSignal? cancelSignal,
  }) => _dispatch<native.EchConfigResultDto, EchConfigResult>(
    prefix: 'e',
    host: frontHost,
    revision: revision,
    cancelSignal: cancelSignal,
    nativeCall: (h, token) => native.policyDohLookupEch(
      resolver: h,
      frontHost: frontHost,
      revisionValue: revision.value,
      networkIdentity: revision.networkIdentity,
      cancelToken: token,
    ),
    mapDto: _echFromDto,
    ttlOf: (r) => r.ttl,
    copy: _copyEch,
    fetchTest: () => _testFailover(
      _echEndpoints,
      _echCursor,
      (n) => _echCursor = n,
      (ep) => _testQueryHttps(ep, frontHost),
    ),
  );

  Future<T> _dispatch<D, T extends Object>({
    required String prefix,
    required String host,
    required NetworkRevision revision,
    required NetworkCancelSignal? cancelSignal,
    required Future<D> Function(
      native.NativeDohResolver handle,
      native.NativeCancelToken token,
    )
    nativeCall,
    required T Function(D dto) mapDto,
    required Duration Function(T) ttlOf,
    required T Function(T) copy,
    required Future<T> Function() fetchTest,
  }) async {
    if (_disposed) throw StateError('DoH resolver is disposed');
    if (_native case final handle?) {
      validateDnsName(host);
      if (cancelSignal?.isCancelled ?? false) {
        throw const NetworkFailureException(NetworkFailureKind.cancelled);
      }
      if (prefix == 'e') {
        final hit = cachedEchConfig(host, revision);
        if (hit != null) return hit as T;
      }
      if (!native.ParfaitTransport.isLiveEnabled) {
        throw StateError('ParfaitTransport.init() has not been called');
      }
      return _runNative(cancelSignal, (t) => nativeCall(handle, t), mapDto);
    }
    return _testLookup<T>(
      prefix: prefix,
      host: host,
      revision: revision,
      cancelSignal: cancelSignal,
      ttlOf: ttlOf,
      copy: copy,
      fetch: fetchTest,
    );
  }

  Future<T> _testLookup<T extends Object>({
    required String prefix,
    required String host,
    required NetworkRevision revision,
    required NetworkCancelSignal? cancelSignal,
    required Duration Function(T) ttlOf,
    required T Function(T) copy,
    required Future<T> Function() fetch,
  }) async {
    validateDnsName(host);
    if (cancelSignal?.isCancelled ?? false) {
      throw const NetworkFailureException(NetworkFailureKind.cancelled);
    }
    final key = _cacheKey(prefix, host, revision);
    final hit = _cache[key];
    if (hit != null && _fresh(hit.at, hit.ttl)) return copy(hit.value as T);
    _cache.remove(key);
    final existing = _inflight[key];
    if (existing != null) {
      return copy(await raceResolverCancellation(existing, cancelSignal) as T);
    }
    late final Future<Object> flight;
    flight = () async {
      try {
        final raw = await fetch();
        final effRev =
            _reboundIdentity != null &&
                revision.value == 0 &&
                revision.networkIdentity == 'initial'
            ? NetworkRevision(0, networkIdentity: _reboundIdentity!)
            : revision;
        if (!_disposed) {
          _cache[_cacheKey(prefix, host, effRev)] = (
            value: raw,
            at: clock(),
            ttl: ttlOf(raw),
          );
        }
        return raw;
      } finally {
        if (identical(_inflight[key], flight)) unawaited(_inflight.remove(key));
      }
    }();
    _inflight[key] = flight;
    return copy(await raceResolverCancellation(flight, cancelSignal) as T);
  }

  Future<T> _testFailover<T>(
    List<String> list,
    int cursor,
    void Function(int) setCursor,
    Future<T> Function(String) query,
  ) async {
    final now = clock();
    final cands = [
      for (var i = 0; i < list.length; i++)
        if (_failedAt[list[(cursor + i) % list.length]] == null ||
            now.difference(_failedAt[list[(cursor + i) % list.length]]!) >=
                endpointFailureWindow)
          list[(cursor + i) % list.length],
    ];
    if (cands.isEmpty) cands.add(list[cursor % list.length]);
    Object? last;
    for (final ep in cands) {
      try {
        final res = await query(ep);
        _failedAt.remove(ep);
        return res;
      } on Object catch (error) {
        last = error;
        _failedAt[ep] = clock();
      }
    }
    setCursor((cursor + 1) % list.length);
    throw last ?? const SecureResolutionException('all DoH endpoints failed');
  }

  Future<DnsResponse> _testSend(String endpoint, String name, int type) async {
    final uri = validateDohEndpointUri(endpoint);
    if (uri == null) {
      throw const SecureResolutionException('invalid DoH endpoint');
    }
    if (blockedHosts.contains(uri.host) ||
        blockedHosts.contains(uri.host.toLowerCase())) {
      throw LocalNetworkBlocked(uri.host);
    }
    final id = _nextId++ & 0xffff;
    final req = http.Request('POST', uri)
      ..headers['content-type'] = 'application/dns-message'
      ..headers['accept'] = 'application/dns-message'
      ..bodyBytes = encodeQuery(id: id, name: name, type: type);
    final resp = await _client!.send(req).timeout(requestTimeout);
    if (resp.statusCode != 200) {
      await resp.stream.drain<void>().timeout(requestTimeout);
      throw SecureResolutionException(
        'DoH endpoint $endpoint HTTP ${resp.statusCode}',
      );
    }
    final body = await resp.stream
        .fold<List<int>>(<int>[], (acc, chunk) {
          if (acc.length + chunk.length > maxResponseBytes) {
            throw const SecureResolutionException('DoH response too large');
          }
          acc.addAll(chunk);
          return acc;
        })
        .timeout(requestTimeout);
    final msg = decodeResponse(Uint8List.fromList(body));
    if (msg.id != id || msg.isTruncated || !msg.isOk) {
      throw SecureResolutionException(
        'DoH invalid response rcode=${msg.rcode}',
      );
    }
    return msg;
  }

  Future<ResolvedHost> _testQueryA(
    String ep,
    String host,
    NetworkRevision rev,
  ) async {
    final msg = await _testSend(ep, host, 1);
    final addrs = [
      for (final a in msg.addressAnswers)
        if (isPublicNetworkAddress(a.address!)) a.address!,
    ].take(maxAddresses).toList(growable: false);
    if (addrs.isEmpty) {
      throw const SecureResolutionException('DoH returned no public address');
    }
    final ttl = msg.addressAnswers
        .map((a) => a.ttl)
        .reduce((a, b) => a < b ? a : b);
    return ResolvedHost(
      host: host,
      addresses: addrs,
      dnsSource: DnsSource.doh,
      revision: rev,
      ttl: _clamp(Duration(seconds: ttl)),
    );
  }

  Future<EchConfigResult> _testQueryHttps(String ep, String frontHost) async {
    final msg = await _testSend(ep, frontHost, 65);
    for (final a in msg.answers) {
      if (a.type != 65 || a.rdata == null) continue;
      final cfg = echConfigFromHttpsRdata(a.rdata!);
      if (cfg != null && cfg.isNotEmpty) {
        return EchConfigResult(
          echConfig: cfg,
          ttl: _clamp(Duration(seconds: a.ttl)),
          frontAddresses: ipv4HintFromHttpsRdata(a.rdata!),
        );
      }
    }
    throw const SecureResolutionException(
      'DoH response has no usable ech SvcParam',
    );
  }

  Duration _clamp(Duration d) =>
      d < minTtl ? minTtl : (d > maxTtl ? maxTtl : d);

  static EchConfigResult _copyEch(EchConfigResult r) => EchConfigResult(
    echConfig: r.echConfig,
    ttl: r.ttl,
    frontAddresses: r.frontAddresses,
  );

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (_native case final handle?) {
      native.policyDohDispose(resolver: handle);
      handle.dispose();
    }
    _cache.clear();
    _inflight.clear();
  }
}

Future<T> _runNative<D, T>(
  NetworkCancelSignal? cancelSignal,
  Future<D> Function(native.NativeCancelToken token) call,
  T Function(D dto) map,
) async {
  final cancel = bindNativeCancel(cancelSignal);
  try {
    return map(await call(cancel.token));
  } on native.PolicyFfiError catch (error) {
    throw mapPolicyFfiError(error);
  } finally {
    cancel.release();
  }
}

ResolvedHost _resolvedFromDto(native.ResolvedHostDto dto) => ResolvedHost(
  host: dto.host,
  addresses: [for (final raw in dto.addresses) ?InternetAddress.tryParse(raw)],
  dnsSource: dnsSourceFromDto(dto.dnsSource),
  revision: NetworkRevision(
    dto.revisionValue,
    networkIdentity: dto.networkIdentity,
  ),
  ttl: Duration(milliseconds: dto.ttlMs),
);

EchConfigResult _echFromDto(native.EchConfigResultDto dto) => EchConfigResult(
  echConfig: dto.echConfig,
  ttl: Duration(milliseconds: dto.ttlMs),
  frontAddresses: [
    for (final raw in dto.frontAddresses) ?InternetAddress.tryParse(raw),
  ],
);

/// Deterministic resolver useful for local integration and unit tests.
class StaticSecureResolver implements SecureResolver {
  StaticSecureResolver({
    required this.addresses,
    this.dnsSource = DnsSource.system,
  });

  final List<InternetAddress> addresses;
  final DnsSource dnsSource;

  @override
  Future<ResolvedHost> resolve(
    String host, {
    required NetworkRevision revision,
    NetworkCancelSignal? cancelSignal,
  }) async {
    validateDnsName(host);
    if (cancelSignal?.isCancelled ?? false) {
      throw const NetworkFailureException(NetworkFailureKind.cancelled);
    }
    final safe = addresses
        .where(isPublicNetworkAddress)
        .toList(growable: false);
    if (safe.isEmpty) {
      throw const SecureResolutionException('no public static address');
    }
    return ResolvedHost(
      host: host,
      addresses: safe,
      dnsSource: dnsSource,
      revision: revision,
    );
  }

  @override
  Future<void> dispose() async {}
}
