import 'dart:async';
import 'dart:collection';
import 'dart:io';

import '../../log.dart';
import '../local_network_address.dart';
import '../pixiv_client_identity.dart';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;

import 'forwarding_byte_subscription.dart';
import 'image_route_discovery.dart';
import 'image_route_scores.dart';
import 'network_fast_route_store.dart';
import 'proven_origins.dart';
import 'secure_resolver.dart';
import 'network_contracts.dart';
import 'network_route_memory.dart';
import 'route_memory.dart';
import 'rhttp_client_factory.dart';
import '../rhttp_gate.dart';

part 'network_policy_ladder.dart';
part 'network_policy_idle_guard.dart';

/// Builds the transport client for one route.
///
/// [purpose] is part of the signature because the time budget depends on it:
/// image and download exits stream an unbounded body and must not carry a
/// total request timeout, while API/OAuth exits must (see
/// [RhttpClientFactory.timeoutsFor]).
typedef NetworkClientFactory =
    http.Client Function(
      NetworkRoute route,
      String canonicalHost,
      PixivDestinationPurpose purpose,
    );

/// One shared policy owner for all native Pixiv HTTP exits. It owns the
/// revision, resolver, pooled route clients, per-host route memory and
/// diagnostics.
class NetworkAccessPolicy {
  NetworkAccessPolicy({
    PixivDestinationRegistry? registry,
    SecureResolver? resolver,
    NetworkDiagnostics? diagnostics,
    NetworkMode mode = NetworkMode.automatic,
    NetworkRevision revision = const NetworkRevision(0),
    NetworkClientFactory? clientFactory,
    this.fastRouteStore,
    this.routeKindStore,
    this.imageRouteScoreStore,
    this.echFrontHost = 'cloudflare-ech.com',
    this.bootstrapNoSniEnabled = false,
    this.localNetworkBlockedHosts = const {},
    @visibleForTesting Duration? imageHeadersTimeout,
    @visibleForTesting Duration? imageIdleTimeout,
    @visibleForTesting Duration imageHeadersStall = ImageStall.headers,
    @visibleForTesting Duration imageBodyStall = ImageStall.body,
    List<String> dohEndpoints = const [
      // Cloudflare DoH over its well-known anycast IPs (proven bootstrap:
      // `1dot1dot1dot1.cloudflare-dns.com` + static IP map).
      // Anycast serves these endpoints on any Cloudflare IP, so no system
      // DNS round trip and no resolver recursion is needed before the first
      // query; the endpoint certificate still carries the real hostname so
      // hostname verification is unchanged.
      //
      // Order = preference. Mainland users see polluted answers from
      // mainland DoH (AliDNSPod also poison *.pixiv.net), so those are NOT
      // defaults — they remain available via the setting override.
      'https://1dot1dot1dot1.cloudflare-dns.com/dns-query',
      'https://dns.google/dns-query',
    ],
    Map<String, List<InternetAddress>>? dohHostOverrides,
    List<String> echDoHEndpoints = const [
      // Query the ECH config through Alibaba DNS
      // (`lookup_alidns_https_ech`): reachable inside the wall, and
      // `cloudflare-ech.com` HTTPS RR answers are not poisoned there (only
      // *.pixiv.net A records are). Cloudflare anycast stays as fallback.
      'https://dns.alidns.com/dns-query',
      'https://1dot1dot1dot1.cloudflare-dns.com/dns-query',
    ],
    this.clock = DateTime.now,
  }) : registry = registry ?? PixivDestinationRegistry(),
       _resolver =
           resolver ??
           (dohEndpoints.isEmpty
               ? const SystemSecureResolver()
               : DohResolver(
                   endpointUrls: dohEndpoints,
                   blockedHosts: localNetworkBlockedHosts,
                   hostOverrides: dohHostOverrides ?? _defaultDohHostOverrides,
                   echEndpointUrls: echDoHEndpoints,
                 )),
       diagnostics = diagnostics ?? NetworkDiagnostics(),
       _mode = mode,
       _revision = revision,
       _imageScores = ImageRouteScores(clock: clock),
       _imageHeadersTimeout =
           imageHeadersTimeout ?? _StreamIdleGuardClient.defaultHeadersTimeout,
       _imageIdleTimeout =
           imageIdleTimeout ?? _StreamIdleGuardClient.defaultIdleTimeout,
       _imageHeadersStall = imageHeadersStall,
       _imageBodyStall = imageBodyStall,
       _clientFactory = clientFactory ?? RhttpClientFactory.create {
    unawaited(_seedImageRouteScores());
  }

  /// ECH front host used to fetch the ECH config (Cloudflare serves the
  /// ECH config for pixiv domains via this host; configurable in settings).
  final String echFrontHost;

  /// Whether pixiv's origin addresses are a route candidate of its image
  /// hosts (as a `bootstrapNoSni` route). Production enables it together
  /// with [fastRouteStore]; tests and standalone callers opt in, so their
  /// image requests never reach the built-in addresses.
  final bool bootstrapNoSniEnabled;

  /// User-configured hosts on the local network the app may not reach
  /// (see `LocalNetworkBlockedHosts`): requests to them fail at once with
  /// [LocalNetworkBlocked] instead of hanging until the connect times out.
  final Set<String> localNetworkBlockedHosts;

  /// The origin address each pixiv image host last loaded from, where its
  /// origin candidate starts; an origin success teaches it.
  final FastRouteMemory? fastRouteStore;

  /// Persists the winning route *kind* per network identity so the next
  /// cold start on the same network seeds the group preference instead of
  /// paying the discovery walk again.
  final RouteKindMemory? routeKindStore;

  /// What pixiv's image route candidates scored per network identity: it
  /// seeds each new board and is told every sample.
  final ImageRouteScoreMemory? imageRouteScoreStore;

  /// Cloudflare DoH endpoints' anycast IPs (the
  /// DNS names themselves are only used for SNI/Host — the TCP peer is
  /// always one of these). `InternetAddress` has no const constructor, so
  /// the map is built lazily.
  static Map<String, List<InternetAddress>> get _defaultDohHostOverrides => {
    '1dot1dot1dot1.cloudflare-dns.com': [
      InternetAddress('104.16.248.249'),
      InternetAddress('104.16.249.249'),
    ],
    'cloudflare-dns.com': [
      InternetAddress('104.16.248.249'),
      InternetAddress('104.16.249.249'),
    ],
    'dns.google': [InternetAddress('8.8.8.8'), InternetAddress('8.8.4.4')],
    'dns.alidns.com': [
      InternetAddress('223.5.5.5'),
      InternetAddress('223.6.6.6'),
    ],
  };

  final PixivDestinationRegistry registry;
  final SecureResolver _resolver;
  final NetworkDiagnostics diagnostics;
  final NetworkClientFactory _clientFactory;
  final Map<String, http.Client> _clients = {};

  /// Injectable clock keeps route-memory TTL tests deterministic while the
  /// production default remains wall-clock time.
  final DateTime Function() clock;

  /// Invoked when an image-purpose request to a non-canonical (mirror)
  /// host exhausted every ladder tier — the auto image-source selection
  /// uses it to drop a dead winner and re-race. The original error still
  /// propagates to the request caller.
  void Function(String host)? onImageHostExhausted;

  /// Invoked after [advanceNetworkRevision] — the image worker isolate
  /// follows the main isolate's network identity through it.
  void Function(NetworkRevision revision)? onRevisionAdvanced;

  /// The strict-tier resolver (DoH by default, system when DoH is off).
  /// Exposed for the probe page; production requests use [runLadder].
  SecureResolver get resolver => _resolver;

  /// Per-host route memory: a host that reached a success through a
  /// compatibility tier is remembered so subsequent requests skip the cold
  /// route discovery path. Bounded, TTL'd, and cleared with the same events
  /// that close route pools (mode/revision changes).
  final Map<String, HostRouteMemory> _routeMemory = {};

  /// How pixiv's image route candidates have been loading on the current
  /// network; they keep no other memory. A new network starts a new board.
  ImageRouteScores _imageScores;

  /// The current network's extra Cloudflare fronts and colo labels.
  ImageRouteDiscovery _discovery = ImageRouteDiscovery.initial;

  /// The image route candidates the last selection had.
  Set<String> _imageCandidateKeys = const {};

  /// Each pixiv image host's origin addresses and the one in use.
  final Map<String, OriginBook> _originBooks = {};

  /// Each pixiv image host's failing origin addresses on this network; it
  /// outlasts a book an origin refresh replaces.
  final Map<String, OriginHealth> _originHealth = {};

  /// The origin addresses DNS named and an image proved; read from
  /// [fastRouteStore] when the first book is made.
  List<InternetAddress>? _provenOrigins;

  /// A successful strict route is also remembered for its destination group.
  /// The value changes candidate order only; target addresses remain per-host.
  final Map<_RouteGroup, RouteGroupMemory> _groupMemory = {};
  static const int _maxRouteMemoryEntries = 32;

  NetworkMode _mode;
  NetworkRevision _revision;
  bool _reboundFromInitial = false;
  final Duration _imageHeadersTimeout;
  final Duration _imageIdleTimeout;
  final Duration _imageHeadersStall;
  final Duration _imageBodyStall;
  bool _disposed = false;
  Future<void>? _warmupFuture;

  NetworkMode get mode => _mode;
  NetworkRevision get revision => _revision;

  /// Loads the persisted origin addresses and eagerly creates their pooled
  /// clients. This work is intentionally asynchronous so the first screen
  /// is not held up by preference I/O.
  Future<void> warmUp() {
    if (_disposed) return Future<void>.value();
    return _warmupFuture ??= _warmUp();
  }

  Future<void> _warmUp() async {
    // The warm-up pre-builds native clients; it must wait for rhttp just
    // like business requests do.
    final rhttpReady = RhttpGate.ready;
    if (rhttpReady != null) await rhttpReady;
    unawaited(_seedPersistedGroupKinds());
    if (!bootstrapNoSniEnabled ||
        fastRouteStore == null ||
        _mode == NetworkMode.directOnly) {
      return;
    }
    // The origin candidate serves pixiv's image hosts only.
    for (final host in PixivClientIdentity.downloadHosts) {
      final route = await _originRoute(host);
      if (_disposed) return;
      clientFor(PixivDestinationPurpose.image, route, host);
    }
  }

  /// Whether [host] is currently remembered as non-direct (strict tier).
  /// Exposed for tests; production callers go through [runLadder].
  @visibleForTesting
  bool hasStrictRouteMemory(String host, {DateTime? now}) =>
      (_routeMemory[host]?.isUsable(
            now ?? clock(),
            _revision.networkIdentity,
          ) ??
          false) &&
      _routeMemory[host]!.kind != NetworkRouteKind.direct;

  /// The remembered route kind for [host], or null when absent/stale.
  @visibleForTesting
  NetworkRouteKind? rememberedRouteKind(String host, {DateTime? now}) {
    final memory = _routeMemory[host];
    if (memory == null ||
        !memory.isUsable(now ?? clock(), _revision.networkIdentity)) {
      return null;
    }
    return memory.kind;
  }

  /// Currently-usable remembered route kinds per host — the network
  /// settings page renders this as the effective-route display.
  Map<String, NetworkRouteKind> effectiveRouteSnapshot({DateTime? now}) {
    final at = now ?? clock();
    final snapshot = <String, NetworkRouteKind>{};
    for (final entry in _routeMemory.entries) {
      if (entry.value.isUsable(at, _revision.networkIdentity)) {
        snapshot[entry.key] = entry.value.kind;
      }
    }
    return snapshot;
  }

  /// What the current network taught about each of pixiv's image route
  /// candidates it has now; those no longer candidates are left out once
  /// a request has listed the candidates.
  Map<String, ImageRouteScore> currentImageRouteScores() => {
    for (final MapEntry(:key, :value) in _imageScores.snapshot().entries)
      if (_imageCandidateKeys.isEmpty || _imageCandidateKeys.contains(key))
        key: value,
  };

  /// The pixiv image route candidates the current network has samples
  /// of, cheapest first, for the network settings page. The Cloudflare
  /// fronts are numbered in the order of their addresses and carry the
  /// colo they land in, once known.
  List<ImageRouteStanding> imageRouteStandings() {
    final scores = {
      for (final MapEntry(:key, :value) in currentImageRouteScores().entries)
        if (value.weight > 0) key: value,
    };
    final fronts = scores.keys.where((key) => key != _originCandidate).toList()
      ..sort();
    return [
      for (final MapEntry(key: candidate, value: score) in scores.entries)
        ImageRouteStanding(
          cloudflare: candidate == _originCandidate
              ? null
              : fronts.indexOf(candidate) + 1,
          colo: candidate.startsWith('ech:')
              ? _discovery.colos[candidate.substring(4)]?.colo
              : null,
          cost: score.cost,
          failureShare: score.failureShare,
          inUse: candidate == _imageScores.chosen,
        ),
    ]..sort((a, b) => a.cost.compareTo(b.cost));
  }

  /// The current network's extra Cloudflare fronts and colo labels.
  ImageRouteDiscovery get imageRouteDiscovery => _discovery;

  /// What the last origin refresh came to, here or in the image worker.
  Future<ProvenOrigins?> provenOrigins() async =>
      await fastRouteStore?.provenOrigins();

  /// An origin refresh, here or in the image worker, came to [origins]:
  /// the origin books start again with them (an address skipped stays
  /// skipped), and the store keeps them.
  void rememberProvenOrigins(ProvenOrigins origins) {
    if (_disposed) return;
    _provenOrigins = origins.addresses;
    _originBooks.clear();
    fastRouteStore?.proveOrigins(origins);
  }

  /// Front discovery on [networkIdentity], here or in the image worker,
  /// came to [discovery]: the policy uses it while that network is
  /// current, the store keeps it.
  void updateImageRouteDiscovery(
    String networkIdentity,
    ImageRouteDiscovery discovery,
  ) {
    if (!_disposed && networkIdentity == _revision.networkIdentity) {
      _discovery = discovery;
    }
    imageRouteScoreStore?.discovered(networkIdentity, discovery);
  }

  @visibleForTesting
  NetworkRouteKind? rememberedGroupRouteKind(
    PixivDestinationPurpose purpose,
    String host, {
    DateTime? now,
  }) {
    final group = _routeGroupFor(purpose, host);
    final memory = _groupMemory[group];
    if (memory == null) return null;
    if (!memory.isUsable(now ?? clock(), _revision.networkIdentity)) {
      _groupMemory.remove(group);
      return null;
    }
    return memory.kind;
  }

  /// Returns one pooled client for a route. The purpose and canonical host
  /// are explicit arguments so call sites cannot accidentally construct an
  /// unscoped client; the native pool is keyed by route + host + purpose
  /// because rhttp's DNS override is per-host and its time budget is
  /// per-purpose.
  bool _revisionMatches(NetworkRevision rev) =>
      rev.value == _revision.value &&
      (rev.networkIdentity == _revision.networkIdentity ||
          (_reboundFromInitial &&
              rev.value == 0 &&
              rev.networkIdentity == 'initial'));

  http.Client clientFor(
    PixivDestinationPurpose purpose,
    NetworkRoute route,
    String canonicalHost,
  ) {
    _checkUsable();
    if (!_revisionMatches(route.revision)) {
      throw StateError('network route revision is stale');
    }
    final normalized =
        route.revision.networkIdentity == _revision.networkIdentity
        ? route
        : NetworkRoute.remembered(
            _revision,
            route.kind,
            route.address,
            dnsSource: route.dnsSource,
            ttl: route.ttl,
            echConfig: route.echConfig,
          );
    final key = '${normalized.key}|$canonicalHost|${purpose.name}';
    final existing = _clients.remove(key);
    if (existing != null) return _clients[key] = existing;
    final created = purpose == PixivDestinationPurpose.image
        ? _StreamIdleGuardClient(
            _clientFactory(normalized, canonicalHost, purpose),
            headersTimeout: _imageHeadersTimeout,
            idleTimeout: _imageIdleTimeout,
            headersStall: _imageHeadersStall,
            bodyStall: _imageBodyStall,
            observer:
                _routeGroupFor(purpose, canonicalHost) == _RouteGroup.image
                ? _CandidateObserver(this, canonicalHost, normalized)
                : null,
          )
        : _clientFactory(normalized, canonicalHost, purpose);
    _clients[key] = created;
    while (_clients.length > 32) {
      _clients.remove(_clients.keys.first)?.close();
    }
    return created;
  }

  Future<ResolvedHost> resolve(
    PixivDestination destination, {
    NetworkCancelSignal? cancelSignal,
  }) async {
    _checkUsable();
    if (_mode == NetworkMode.directOnly) {
      throw const NetworkFailureException(NetworkFailureKind.connect);
    }
    final resolved = await _resolver.resolve(
      destination.canonicalHost,
      revision: _revision,
      cancelSignal: cancelSignal,
    );
    if (!_revisionMatches(resolved.revision) ||
        resolved.host != destination.canonicalHost) {
      throw const SecureResolutionException('stale or mismatched DNS result');
    }
    final safeAddresses = resolved.addresses
        .where(isPublicNetworkAddress)
        .toList(growable: false);
    if (safeAddresses.isEmpty) {
      throw const SecureResolutionException('no public DNS address');
    }
    return ResolvedHost(
      host: resolved.host,
      addresses: safeAddresses,
      dnsSource: resolved.dnsSource,
      revision: resolved.revision,
      ttl: resolved.ttl,
    );
  }

  /// Records a failure; kept as a method so the ladder and diagnostics stay
  /// in one place (route memory and client pools are owned here).
  void policyRecord(
    PixivDestination destination,
    NetworkRoute route,
    Object error,
    Duration latency,
  ) {
    recordFailure(
      host: destination.canonicalHost,
      purpose: destination.purpose,
      route: route,
      error: error,
      latency: latency,
    );
  }

  void recordFailure({
    required String host,
    required PixivDestinationPurpose purpose,
    required NetworkRoute route,
    required Object error,
    required Duration latency,
    String capability = 'baseline',
  }) {
    final failure = TransportFailureClassifier.classify(error);
    diagnostics.record(
      NetworkDiagnosticEvent(
        host: host,
        purpose: purpose,
        route: route.kind,
        ipFamily: route.ipFamily,
        dnsSource: route.dnsSource,
        failure: failure.kind,
        latency: latency,
        revision: route.revision,
        capability: capability,
      ),
    );
  }

  /// [route]'s candidate while its network is current: what a closed
  /// network's transfers show is not this network's.
  String? _currentCandidate(NetworkRoute route) {
    if (_disposed || !_revisionMatches(route.revision)) {
      return null;
    }
    return _imageCandidateKey(route.kind, route.address);
  }

  void _recordImageSample(
    NetworkRoute route,
    ImageRouteSample Function(String candidate, DateTime at) sample,
  ) {
    final candidate = _currentCandidate(route);
    if (candidate != null) {
      recordImageRouteSample(
        route.revision.networkIdentity,
        sample(candidate, clock()),
      );
    }
  }

  /// [sample] was taken on [networkIdentity], here or in the image worker:
  /// the board learns it while that network is current, the store always.
  void recordImageRouteSample(String networkIdentity, ImageRouteSample sample) {
    if (!_disposed && networkIdentity == _revision.networkIdentity) {
      _imageScores.record(sample);
    }
    imageRouteScoreStore?.record(networkIdentity, sample);
  }

  /// [candidate] answered a `Range` request on [networkIdentity], here or
  /// in the image worker; see [recordImageRouteSample].
  void noteImageRouteRanges(
    String networkIdentity,
    String candidate, {
    required bool served,
  }) {
    if (!_disposed && networkIdentity == _revision.networkIdentity) {
      _imageScores.noteRanges(candidate, served: served);
    }
    imageRouteScoreStore?.noteRanges(
      networkIdentity,
      candidate,
      served: served,
    );
  }

  /// Seeds the current board with what its network taught before. Each
  /// board is seeded once, when it starts; samples it takes meanwhile add
  /// up with the seed.
  Future<void> _seedImageRouteScores() async {
    final store = imageRouteScoreStore;
    if (store == null) return;
    final board = _imageScores;
    final identity = _revision.networkIdentity;
    final scores = await store.scoresFor(identity);
    if (!_disposed && identical(board, _imageScores)) board.seed(scores);
    final discovery = await store.discoveryFor(identity);
    // Discovery that ran meanwhile is newer than the store's.
    if (!_disposed &&
        identical(board, _imageScores) &&
        identical(_discovery, ImageRouteDiscovery.initial)) {
      _discovery = discovery ?? ImageRouteDiscovery.initial;
    }
  }

  /// A failure before the body, a stall in it or a server error: the
  /// candidate pays for it, and an origin address gives way to the next.
  void _imageRouteFailed(String host, NetworkRoute route) {
    _recordImageSample(
      route,
      (candidate, at) => ImageRouteSample.failure(candidate, at: at),
    );
    final address = route.address;
    if (route.kind == NetworkRouteKind.bootstrapNoSni && address != null) {
      _originHealth
          .putIfAbsent(host, OriginHealth.new)
          .failed(address.address, clock());
      _originBooks[host]?.movedOff(address);
    }
  }

  /// A whole response body loaded (a range's counts: the address served
  /// that request): an origin address is healthy again.
  void _imageRouteLoaded(String host, NetworkRoute route) {
    final address = route.address;
    if (route.kind == NetworkRouteKind.bootstrapNoSni && address != null) {
      _originHealth[host]?.served(address.address);
    }
  }

  /// Changes mode and invalidates all route pools and route memory. This is
  /// deliberately synchronous because `http.Client.close` is synchronous; no
  /// caller can issue another request through the old pool after this method
  /// returns.
  void setMode(NetworkMode mode) {
    if (_mode == mode) return;
    _mode = mode;
    _forgetRoutes();
  }

  EchConfigResult? cachedEchConfig() => switch (_resolver) {
    final DohResolver doh => doh.cachedEchConfig(echFrontHost, _revision),
    _ => null,
  };

  void seedEchConfig(String frontHost, EchConfigResult result) {
    if (_resolver case final DohResolver doh) {
      doh.seedEchConfig(frontHost, _revision, result);
    }
  }

  /// Re-keys the cold-start `0/initial` revision in place when the first real
  /// online network identity arrives, preserving warm pools and DNS/ECH state.
  /// Falls back to [advanceNetworkRevision] when already bound or offline.
  NetworkRevision bindInitialNetworkIdentity(String identity) {
    final canRebind =
        _revision.value == 0 &&
        _revision.networkIdentity == 'initial' &&
        identity != 'initial' &&
        identity != 'none';
    if (!canRebind) {
      return advanceNetworkRevision(networkIdentity: identity);
    }
    _reboundFromInitial = true;
    _revision = NetworkRevision(0, networkIdentity: identity);
    _rekeyInitialState(identity);
    unawaited(_seedImageRouteScores());
    unawaited(_seedPersistedGroupKinds());
    onRevisionAdvanced?.call(_revision);
    return _revision;
  }

  NetworkRevision advanceNetworkRevision({String? networkIdentity}) {
    final identity = networkIdentity ?? _revision.networkIdentity;
    _reboundFromInitial = false;
    final newNetwork = identity != _revision.networkIdentity;
    if (newNetwork) {
      _imageScores = ImageRouteScores(clock: clock);
      _discovery = ImageRouteDiscovery.initial;
    }
    _revision = NetworkRevision(_revision.value + 1, networkIdentity: identity);
    if (newNetwork) unawaited(_seedImageRouteScores());
    _forgetRoutes();
    unawaited(_seedPersistedGroupKinds());
    onRevisionAdvanced?.call(_revision);
    return _revision;
  }

  void _rekeyInitialState(String identity) {
    const initialPrefix = '0|initial|';
    final nextPrefix = '0|$identity|';
    final entries = _clients.entries.toList(growable: false);
    _clients.clear();
    for (final MapEntry(:key, :value) in entries) {
      final reboundKey = key.startsWith(initialPrefix)
          ? '$nextPrefix${key.substring(initialPrefix.length)}'
          : key;
      _clients[reboundKey] = value;
      if (value is _StreamIdleGuardClient) value.rebindRevision(_revision);
    }
    _routeMemory.updateAll(
      (_, m) => m.networkIdentity == 'initial' ? m.withIdentity(identity) : m,
    );
    _groupMemory.updateAll(
      (_, m) => m.networkIdentity == 'initial' ? m.withIdentity(identity) : m,
    );
    if (_resolver case final DohResolver doh) {
      doh.rebindInitialIdentity(identity);
    }
  }

  /// Seeds group route-kind preferences persisted for the current network
  /// identity. Groups that already learned a preference this session keep
  /// it — a live success is fresher than any persisted hint.
  Future<void> _seedPersistedGroupKinds() async {
    final store = routeKindStore;
    if (store == null || _disposed) return;
    final kinds = await store.kindsFor(_revision.networkIdentity);
    if (kinds == null || _disposed) return;
    final now = clock();
    for (final entry in kinds.entries) {
      final group = _RouteGroup.values
          .where((g) => g.name == entry.key)
          .firstOrNull;
      if (group == null || _groupMemory.containsKey(group)) continue;
      final kind = NetworkRouteKind.values
          .where((k) => k.name == entry.value)
          .firstOrNull;
      // Older versions persisted pixiv image preferences; their scores
      // replace them.
      if (kind == null || !_isGroupPreference(group, kind)) continue;
      _groupMemory[group] = RouteGroupMemory(
        kind: kind,
        ttl: _kRouteMemoryTtl,
        createdAt: now,
        networkIdentity: _revision.networkIdentity,
      );
    }
  }

  void _trimRouteMemory() {
    if (_routeMemory.length <= _maxRouteMemoryEntries) return;
    final oldest = _routeMemory.entries.toList()
      ..sort((a, b) => a.value.createdAt.compareTo(b.value.createdAt));
    for (final entry in oldest.take(
      _routeMemory.length - _maxRouteMemoryEntries,
    )) {
      _routeMemory.remove(entry.key);
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _forgetRoutes();
    await _resolver.dispose();
  }

  /// Closes the route pools and drops what won on the current network.
  /// Image route scores are the network's own and go only with it.
  void _forgetRoutes() {
    _closeClients();
    _routeMemory.clear();
    _groupMemory.clear();
    _originBooks.clear();
    _originHealth.clear();
  }

  void _closeClients() {
    final clients = _clients.values.toList(growable: false);
    _clients.clear();
    for (final client in clients) {
      client.close();
    }
  }

  void _checkUsable() {
    if (_disposed) throw StateError('network policy is disposed');
  }
}

class _CandidateObserver {
  _CandidateObserver(this._policy, this._host, this._route);

  final NetworkAccessPolicy _policy;
  final String _host;
  NetworkRoute _route;

  void rebindRevision(NetworkRevision revision) {
    _route = NetworkRoute.remembered(
      revision,
      _route.kind,
      _route.address,
      dnsSource: _route.dnsSource,
      ttl: _route.ttl,
      echConfig: _route.echConfig,
    );
  }

  void loaded({
    required Duration headers,
    required Duration total,
    required int bytes,
  }) {
    _policy._recordImageSample(
      _route,
      (candidate, at) => ImageRouteSample.load(
        candidate,
        headers: headers,
        total: total,
        bytes: bytes,
        at: at,
      ),
    );
    _policy._imageRouteLoaded(_host, _route);
  }

  void failed() => _policy._imageRouteFailed(_host, _route);

  /// Given up while healthy: no sample, but an exploration is over.
  void abandoned() {
    final candidate = _policy._currentCandidate(_route);
    if (candidate != null) _policy._imageScores.release(candidate);
  }

  void answeredRange({required bool served}) {
    final candidate = _policy._currentCandidate(_route);
    if (candidate != null) {
      _policy.noteImageRouteRanges(
        _route.revision.networkIdentity,
        candidate,
        served: served,
      );
    }
  }
}

/// The candidate a pixiv image route is: [_originCandidate], or
/// `ech:<front>`.
String? _imageCandidateKey(NetworkRouteKind kind, InternetAddress? address) =>
    switch (kind) {
      NetworkRouteKind.bootstrapNoSni => _originCandidate,
      NetworkRouteKind.ech when address != null => echCandidate(address),
      _ => null,
    };

const _originCandidate = 'origin';

enum _RouteGroup { cloudflare, image, imageMirror }

/// Groups only ever share route-*kind* preferences, never addresses.
/// Third-party image mirrors form their own group: a `noSni`/`ech`
/// preference learned on pximg must not leak onto a mirror (its default
/// vhost may not carry the mirror name, and certificate mismatches are
/// terminal on strict tiers). Mirror preferences still propagate between
/// mirrors — a wrong guess costs one failed handshake, then the ladder
/// falls through (see `_retryEligible`'s empty-SNI exception).
_RouteGroup _routeGroupFor(PixivDestinationPurpose purpose, String host) =>
    switch (purpose) {
      PixivDestinationPurpose.image =>
        PixivClientIdentity.downloadHosts.contains(host)
            ? _RouteGroup.image
            : _RouteGroup.imageMirror,
      PixivDestinationPurpose.appApi ||
      PixivDestinationPurpose.oauth ||
      PixivDestinationPurpose.accountsWeb ||
      PixivDestinationPurpose.pixivWeb => _RouteGroup.cloudflare,
    };

const _kRouteMemoryTtl = Duration(minutes: 10);
