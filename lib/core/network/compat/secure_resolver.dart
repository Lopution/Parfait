import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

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

/// Optional capability exposed by resolvers that can query HTTPS records.
/// Keeping it separate from [SecureResolver] means test/static resolvers and
/// future DNS implementations do not need to fake ECH support just to serve
/// address answers.
abstract interface class EchConfigResolver {
  Future<EchConfigResult> lookupEchConfig(
    String frontHost, {
    required NetworkRevision revision,
    NetworkCancelSignal? cancelSignal,
  });
}

/// Result of an ECH config lookup: the raw ECH config list bytes plus the
/// record TTL (already clamped) and the front host's connect addresses
/// (from the HTTPS RR's ipv4hint — the only clean source for the ECH
/// connection target; system DNS / mainland DoH answers for the target
/// host are polluted).
class EchConfigResult {
  EchConfigResult({
    required List<int> echConfig,
    required this.ttl,
    List<InternetAddress> frontAddresses = const [],
  }) : echConfig = Uint8List.fromList(echConfig),
       frontAddresses = List<InternetAddress>.unmodifiable(frontAddresses);

  /// A private copy is kept so a caller cannot mutate the resolver's cached
  /// config bytes after a successful lookup.
  final Uint8List echConfig;
  final Duration ttl;

  /// Connect target IPs for the ECH front (outer SNI host). Empty when the
  /// HTTPS RR carries no ipv4hint; the policy then falls back to resolving
  /// the front host itself.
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

/// Resolver backed by the platform's configured DNS resolver. It is the
/// default because it preserves the user's ordinary direct network path; the
/// resolved addresses are only used for a strict connection attempt whose
/// request URI still owns TLS SNI and HTTP Host.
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
    final lookup = InternetAddress.lookup(
      host,
      type: InternetAddressType.any,
    ).timeout(lookupTimeout);
    final addresses = await raceResolverCancellation(lookup, cancelSignal);
    final safe = addresses
        .where(isPublicNetworkAddress)
        .toList(growable: false);
    if (safe.isEmpty) {
      throw const SecureResolutionException('no public DNS address');
    }
    return ResolvedHost(
      host: host,
      addresses: safe,
      dnsSource: DnsSource.system,
      revision: revision,
    );
  }

  @override
  Future<void> dispose() async {}
}

/// DoH (RFC 8484) resolver speaking `application/dns-message` over HTTPS.
///
/// Bootstrap properties (pinned by the design and the registry):
///
/// - Endpoint URLs use IP-literal hosts (e.g. `https://1.1.1.1/dns-query`),
///   so no system DNS round trip is needed before the first query, and the
///   endpoint certificate carries an `iPAddress` SAN — hostname verification
///   succeeds normally; no certificate compromise is involved.
/// - `resolve()` only accepts a canonical name from the caller; in this
///   codebase the only caller is [NetworkAccessPolicy.resolve], which
///   receives a [PixivDestination] already constrained by
///   [PixivDestinationRegistry], so the resolver cannot become a generic
///   open resolver through the production wiring.
/// - Endpoints are tried in order; a failing endpoint moves the next call
///   to the next endpoint (bounded circuit breaker).
/// - Responses are bounded (size cap), time-bounded, cancellable, and TTLs
///   are clamped to [maxTtl]. Only public addresses are returned.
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
       _client = client ?? staticMappedDohClient(hostOverrides),
       _ownsClient = client == null,
       _endpoints = List.of(endpointUrls),
       _echEndpoints = List.of(echEndpointUrls ?? endpointUrls);

  /// DNS-bootstrap-free endpoint resolution: maps an endpoint's hostname to
  /// fixed public IPs (e.g. Cloudflare DoH `1dot1dot1dot1.cloudflare-dns.com`
  /// → `104.16.248.249`). Cloudflare Anycast serves every domain on any of
  /// its IPs, so the DoH request's real SNI is still `cloudflare-dns.com`
  /// while the TCP peer is the static IP — no polluted system-DNS round trip
  /// and no resolver recursion.
  final Map<String, List<InternetAddress>> hostOverrides;

  /// Endpoint hosts on the local network the app may not reach: a query
  /// to one fails at once and the next endpoint is tried.
  final Set<String> blockedHosts;

  /// Maximum accepted response body size (hard cap against amplification).
  final int maxResponseBytes;

  /// TTL clamp: DNS answers above this are reported as this value.
  final Duration maxTtl;

  /// TTL floor: answers below this are reported as this value.
  final Duration minTtl;

  final Duration requestTimeout;
  final int maxAddresses;

  /// A failing endpoint is skipped for this long before being retried.
  final Duration endpointFailureWindow;

  final DateTime Function() clock;

  final http.Client _client;
  final bool _ownsClient;
  final List<String> _endpoints;

  /// ECH HTTPS-RR endpoints. The ECH config is queried through Alibaba
  /// DNS (`lookup_alidns_https_ech`), which is reachable inside the wall
  /// while the Cloudflare anycast endpoints are not; `cloudflare-ech.com`
  /// answers are not poisoned there (only *.pixiv.net A records are).
  final List<String> _echEndpoints;
  int _echEndpointCursor = 0;
  final Map<String, DateTime> _endpointFailedAt = {};
  late final _addressSlot = _DohCacheSlot<ResolvedHost>(
    maxEntries: _maxAddressCacheEntries,
    copy: _copyResolved,
    ttlOf: (r) => r.ttl,
    rebindResult: _rebindResolved,
  );
  late final _echSlot = _DohCacheSlot<EchConfigResult>(
    maxEntries: _maxEchCacheEntries,
    copy: _copyEchResult,
    ttlOf: (r) => r.ttl,
  );
  static const int _maxAddressCacheEntries = 32;
  static const int _maxEchCacheEntries = 16;
  int _endpointCursor = 0;
  bool _disposed = false;
  int _nextQueryId = 0;
  String? _reboundInitialIdentity;

  NetworkRevision _effectiveRevision(NetworkRevision revision) =>
      _reboundInitialIdentity != null &&
          revision.value == 0 &&
          revision.networkIdentity == 'initial'
      ? NetworkRevision(0, networkIdentity: _reboundInitialIdentity!)
      : revision;

  /// Returns a fresh cached ECH config for [frontHost] at [revision], or null.
  EchConfigResult? cachedEchConfig(String frontHost, NetworkRevision revision) {
    if (_disposed) return null;
    return _echSlot.getFresh(_DnsCacheKey(frontHost, revision), clock());
  }

  /// Pre-populates the ECH cache (e.g. from the main isolate into the image worker).
  void seedEchConfig(
    String frontHost,
    NetworkRevision revision,
    EchConfigResult result,
  ) {
    if (_disposed || result.echConfig.isEmpty) return;
    _echSlot.remember(
      _DnsCacheKey(frontHost, revision),
      _copyEchResult(result),
      clock(),
    );
  }

  /// Re-keys cached and in-flight `0/initial` DNS & ECH entries in place when
  /// the first real network identity arrives at cold start.
  void rebindInitialIdentity(String identity) {
    if (_disposed || identity == 'initial') return;
    _reboundInitialIdentity = identity;
    final rebound = NetworkRevision(0, networkIdentity: identity);
    _addressSlot.rebindInitial(rebound);
    _echSlot.rebindInitial(rebound);
  }

  Future<T> _lookupCachedOrShared<T>(
    _DohCacheSlot<T> slot,
    String host, {
    required NetworkRevision revision,
    required NetworkCancelSignal? cancelSignal,
    required Future<T> Function() fetchUncached,
  }) async {
    validateDnsName(host);
    _checkUsable();
    if (cancelSignal?.isCancelled ?? false) {
      throw const NetworkFailureException(NetworkFailureKind.cancelled);
    }

    final key = _DnsCacheKey(host, revision);
    final cached = slot.getFresh(key, clock());
    if (cached != null) return cached;

    // Every caller of the same host and revision shares one DNS flight. A
    // caller's cancel ends only its own wait; the flight completes and is
    // cached for the others.
    final flight = slot.share(
      key,
      effectiveRevision: _effectiveRevision,
      fetch: fetchUncached,
      now: clock,
      isDisposed: () => _disposed,
    );
    return slot.copy(await raceResolverCancellation(flight, cancelSignal));
  }

  @override
  Future<ResolvedHost> resolve(
    String host, {
    required NetworkRevision revision,
    NetworkCancelSignal? cancelSignal,
  }) => _lookupCachedOrShared(
    _addressSlot,
    host,
    revision: revision,
    cancelSignal: cancelSignal,
    fetchUncached: () => _queryWithFailover(
      endpoints: _endpoints,
      cursor: _endpointCursor,
      setCursor: (next) => _endpointCursor = next,
      query: (endpoint) => _query(endpoint, host, revision),
    ),
  );

  Future<T> _queryWithFailover<T>({
    required List<String> endpoints,
    required int cursor,
    required void Function(int) setCursor,
    required Future<T> Function(String endpoint) query,
  }) async {
    final candidates = <String>[
      for (var i = 0; i < endpoints.length; i++)
        if (_isEndpointHealthy(endpoints[(cursor + i) % endpoints.length]))
          endpoints[(cursor + i) % endpoints.length],
    ];
    if (candidates.isEmpty) {
      // All endpoints are in their failure window: try the primary anyway
      // so the resolver degrades to "last resort probe" instead of a hard
      // block when the network genuinely changed.
      candidates.add(endpoints[cursor % endpoints.length]);
    }

    Object? lastError;
    for (final endpoint in candidates) {
      try {
        final result = await query(endpoint);
        _markEndpointHealthy(endpoint);
        return result;
      } on Object catch (error) {
        lastError = error;
        _markEndpointFailed(endpoint);
      }
    }
    setCursor((cursor + 1) % endpoints.length);
    throw lastError ??
        const SecureResolutionException('all DoH endpoints failed');
  }

  static ResolvedHost _copyResolved(ResolvedHost result) => ResolvedHost(
    host: result.host,
    addresses: result.addresses,
    dnsSource: result.dnsSource,
    revision: result.revision,
    ttl: result.ttl,
  );

  static ResolvedHost _rebindResolved(
    ResolvedHost result,
    NetworkRevision revision,
  ) => ResolvedHost(
    host: result.host,
    addresses: result.addresses,
    dnsSource: result.dnsSource,
    revision: revision,
    ttl: result.ttl,
  );

  Uri _validateEndpointUri(String endpoint) {
    final uri = validateDohEndpointUri(endpoint);
    if (uri == null) {
      throw const SecureResolutionException('invalid DoH endpoint');
    }
    final endpointHost = uri.host.toLowerCase();
    if (blockedHosts.contains(uri.host) ||
        blockedHosts.contains(endpointHost)) {
      throw LocalNetworkBlocked(uri.host);
    }
    return uri;
  }

  Duration _clampTtl(Duration ttl) {
    if (ttl < minTtl) return minTtl;
    if (ttl > maxTtl) return maxTtl;
    return ttl;
  }

  Future<DnsResponse> _sendDohMessage(
    String endpoint,
    String name,
    int type,
  ) async {
    final endpointUri = _validateEndpointUri(endpoint);
    final id = _nextQueryId++ & 0xffff;
    final payload = encodeQuery(id: id, name: name, type: type);

    final request = http.Request('POST', endpointUri)
      ..headers['content-type'] = 'application/dns-message'
      ..headers['accept'] = 'application/dns-message'
      ..bodyBytes = payload;

    final response = await _client.send(request).timeout(requestTimeout);
    if (response.statusCode != 200) {
      await response.stream.drain<void>().timeout(requestTimeout);
      throw SecureResolutionException(
        'DoH endpoint $endpoint HTTP ${response.statusCode}',
      );
    }
    final body = await response.stream
        .fold<List<int>>(<int>[], (acc, chunk) {
          if (acc.length + chunk.length > maxResponseBytes) {
            throw const SecureResolutionException('DoH response too large');
          }
          acc.addAll(chunk);
          return acc;
        })
        .timeout(requestTimeout);
    if (body.length > maxResponseBytes) {
      throw const SecureResolutionException('DoH response too large');
    }

    final message = decodeResponse(Uint8List.fromList(body));
    if (message.id != id) {
      throw const SecureResolutionException('DoH response id mismatch');
    }
    if (message.isTruncated) {
      throw const SecureResolutionException('DoH response truncated');
    }
    if (!message.isOk) {
      throw SecureResolutionException('DoH rcode ${message.rcode}');
    }
    return message;
  }

  Future<ResolvedHost> _query(
    String endpoint,
    String host,
    NetworkRevision revision,
  ) async {
    final message = await _sendDohMessage(endpoint, host, 1);
    final addresses = <InternetAddress>[];
    for (final answer in message.addressAnswers) {
      final address = answer.address!;
      if (!isPublicNetworkAddress(address)) continue;
      addresses.add(address);
      if (addresses.length >= maxAddresses) break;
    }
    if (addresses.isEmpty) {
      throw const SecureResolutionException('DoH returned no public address');
    }

    var ttl = const Duration(seconds: 30);
    if (message.addressAnswers.isNotEmpty) {
      final rawTtl = message.addressAnswers
          .map((answer) => answer.ttl)
          .reduce((a, b) => a < b ? a : b);
      ttl = Duration(seconds: rawTtl);
    }
    return ResolvedHost(
      host: host,
      addresses: addresses,
      dnsSource: DnsSource.doh,
      revision: revision,
      ttl: _clampTtl(ttl),
    );
  }

  /// Queries the HTTPS RR (type 65) for [frontHost] and extracts the
  /// `ech` SvcParam (key 5). Reuses the same endpoint rotation, failure
  /// window, cancellation, size cap and TTL clamping as [resolve].
  ///
  /// Throws [SecureResolutionException] when the query fails, the record
  /// has no `ech` parameter, or the config cannot be parsed. Callers decide
  /// whether an ECH tier is available — this method never silently falls
  /// back to plain TLS.
  @override
  Future<EchConfigResult> lookupEchConfig(
    String frontHost, {
    required NetworkRevision revision,
    NetworkCancelSignal? cancelSignal,
  }) => _lookupCachedOrShared(
    _echSlot,
    frontHost,
    revision: revision,
    cancelSignal: cancelSignal,
    fetchUncached: () {
      _checkUsable();
      return _queryWithFailover(
        endpoints: _echEndpoints,
        cursor: _echEndpointCursor,
        setCursor: (next) => _echEndpointCursor = next,
        query: (endpoint) => _queryEch(endpoint, frontHost),
      );
    },
  );

  static EchConfigResult _copyEchResult(EchConfigResult result) =>
      EchConfigResult(
        echConfig: result.echConfig,
        ttl: result.ttl,
        frontAddresses: result.frontAddresses,
      );

  Future<EchConfigResult> _queryEch(String endpoint, String frontHost) async {
    final message = await _sendDohMessage(endpoint, frontHost, 65);
    Uint8List? echConfig;
    int? ttlSeconds;
    List<InternetAddress> frontAddresses = const [];
    for (final answer in message.answers) {
      if (answer.type != 65 || answer.rdata == null) continue;
      final config = echConfigFromHttpsRdata(answer.rdata!);
      if (config != null) {
        echConfig = config;
        ttlSeconds = answer.ttl;
        // ipv4hint from the same RR: Cloudflare publishes the anycast IPs
        // the ECH front is served on (bypasses polluted answers for the
        // target host).
        final hints = ipv4HintFromHttpsRdata(answer.rdata!);
        if (hints.isNotEmpty) frontAddresses = hints;
        break;
      }
    }
    if (echConfig == null || echConfig.isEmpty) {
      throw const SecureResolutionException(
        'DoH response has no usable ech SvcParam',
      );
    }

    return EchConfigResult(
      echConfig: echConfig,
      ttl: _clampTtl(Duration(seconds: ttlSeconds ?? 30)),
      frontAddresses: frontAddresses,
    );
  }

  bool _isEndpointHealthy(String endpoint) {
    final failedAt = _endpointFailedAt[endpoint];
    if (failedAt == null) return true;
    return clock().difference(failedAt) >= endpointFailureWindow;
  }

  void _markEndpointFailed(String endpoint) {
    _endpointFailedAt[endpoint] = clock();
  }

  void _markEndpointHealthy(String endpoint) {
    _endpointFailedAt.remove(endpoint);
  }

  void _checkUsable() {
    if (_disposed) throw StateError('DoH resolver is disposed');
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _addressSlot.clear();
    _echSlot.clear();
    if (_ownsClient) {
      _client.close();
    }
  }
}

class _DnsCacheKey {
  const _DnsCacheKey(this.host, this.revision);

  final String host;
  final NetworkRevision revision;

  bool get isInitial =>
      revision.value == 0 && revision.networkIdentity == 'initial';

  @override
  bool operator ==(Object other) =>
      other is _DnsCacheKey &&
      other.host == host &&
      other.revision.value == revision.value &&
      other.revision.networkIdentity == revision.networkIdentity;

  @override
  int get hashCode =>
      Object.hash(host, revision.value, revision.networkIdentity);
}

class _TimedCacheEntry<T> {
  _TimedCacheEntry(this.result, this.createdAt, this.ttl);

  final T result;
  final DateTime createdAt;
  final Duration ttl;

  bool isUsable(DateTime now) =>
      !now.isBefore(createdAt) && now.difference(createdAt) < ttl;
}

class _DohCacheSlot<T> {
  _DohCacheSlot({
    required this.maxEntries,
    required this.copy,
    required this.ttlOf,
    this.rebindResult,
  });

  final int maxEntries;
  final T Function(T) copy;
  final Duration Function(T) ttlOf;
  final T Function(T, NetworkRevision)? rebindResult;
  final Map<_DnsCacheKey, _TimedCacheEntry<T>> _cache = {};
  final Map<_DnsCacheKey, Future<T>> _inflight = {};

  T? getFresh(_DnsCacheKey key, DateTime now) {
    final cached = _cache[key];
    if (cached == null) return null;
    if (!cached.isUsable(now)) {
      _cache.remove(key);
      return null;
    }
    return copy(cached.result);
  }

  void remember(_DnsCacheKey key, T result, DateTime now) {
    _cache[key] = _TimedCacheEntry(result, now, ttlOf(result));
    _cache.removeWhere((_, entry) => !entry.isUsable(now));
    if (_cache.length <= maxEntries) return;
    final oldest = _cache.entries.toList()
      ..sort((a, b) => a.value.createdAt.compareTo(b.value.createdAt));
    for (final entry in oldest.take(_cache.length - maxEntries)) {
      _cache.remove(entry.key);
    }
  }

  Future<T> share(
    _DnsCacheKey key, {
    required NetworkRevision Function(NetworkRevision) effectiveRevision,
    required Future<T> Function() fetch,
    required DateTime Function() now,
    required bool Function() isDisposed,
  }) {
    final pending = _inflight[key];
    if (pending != null) return pending;
    late final Future<T> flight;
    flight = () async {
      try {
        final result = await fetch();
        final effRev = effectiveRevision(key.revision);
        final effectiveKey = _DnsCacheKey(key.host, effRev);
        final effectiveResult = effRev == key.revision || rebindResult == null
            ? result
            : rebindResult!(result, effRev);
        if (!isDisposed()) remember(effectiveKey, effectiveResult, now());
        return effectiveResult;
      } finally {
        final effKey = _DnsCacheKey(key.host, effectiveRevision(key.revision));
        if (identical(_inflight[key], flight)) {
          unawaited(_inflight.remove(key));
        }
        if (identical(_inflight[effKey], flight)) {
          unawaited(_inflight.remove(effKey));
        }
      }
    }();
    _inflight[key] = flight;
    return flight;
  }

  void rebindInitial(NetworkRevision rebound) {
    for (final entry in _cache.entries.toList(growable: false)) {
      if (!entry.key.isInitial) continue;
      _cache.remove(entry.key);
      final result = rebindResult == null
          ? entry.value.result
          : rebindResult!(entry.value.result, rebound);
      _cache[_DnsCacheKey(entry.key.host, rebound)] = _TimedCacheEntry(
        result,
        entry.value.createdAt,
        entry.value.ttl,
      );
    }
    for (final entry in _inflight.entries.toList(growable: false)) {
      if (!entry.key.isInitial) continue;
      unawaited(_inflight.remove(entry.key));
      _inflight[_DnsCacheKey(entry.key.host, rebound)] = entry.value;
    }
  }

  void clear() {
    _cache.clear();
    _inflight.clear();
  }
}

/// A deterministic resolver useful for local integration and unit tests.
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
