import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:parfait_native/parfait_native.dart' as native;

import '../../log.dart';
import '../local_network_address.dart';
import '../pixiv_client_identity.dart';
import '../rhttp_gate.dart';
import 'forwarding_byte_subscription.dart';
import 'image_route_discovery.dart';
import 'image_route_scores.dart';
import 'network_contracts.dart';
import 'proven_origins.dart';
import 'rhttp_client_factory.dart';
import 'route_memory.dart';
import 'secure_resolver.dart';
import 'secure_resolver_support.dart';

part 'network_policy_ladder.dart';
part 'network_policy_idle_guard.dart';

typedef NetworkClientFactory =
    http.Client Function(
      NetworkRoute route,
      String canonicalHost,
      PixivDestinationPurpose purpose,
    );

/// Shared policy owner for all native Pixiv HTTP exits, backed by Rust
/// `parfait-net::policy` ([native.NativeNetworkPolicy]).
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
      'https://1dot1dot1dot1.cloudflare-dns.com/dns-query',
      'https://dns.google/dns-query',
    ],
    Map<String, List<InternetAddress>>? dohHostOverrides,
    List<String> echDoHEndpoints = const [
      'https://dns.alidns.com/dns-query',
      'https://1dot1dot1dot1.cloudflare-dns.com/dns-query',
    ],
    this.clock = DateTime.now,
  }) : registry = registry ?? PixivDestinationRegistry(),
       _customSeams =
           resolver != null ||
           clientFactory != null ||
           !identical(clock, DateTime.now),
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
       _customDiagnostics = diagnostics,
       _mode = mode,
       _revision = revision,
       _imageHeadersTimeout =
           imageHeadersTimeout ?? _StreamIdleGuardClient.defaultHeadersTimeout,
       _imageIdleTimeout =
           imageIdleTimeout ?? _StreamIdleGuardClient.defaultIdleTimeout,
       _imageHeadersStall = imageHeadersStall,
       _imageBodyStall = imageBodyStall,
       _clientFactory = clientFactory ?? RhttpClientFactory.create {
    final config = native.PolicyConfigDto(
      extraImageHosts: this.registry.extraImageHosts.toList(growable: false),
      mode: modeToDto(mode),
      revision: revisionToDto(revision),
      echFrontHost: echFrontHost,
      bootstrapNoSniEnabled: bootstrapNoSniEnabled,
      localNetworkBlockedHosts: localNetworkBlockedHosts.toList(
        growable: false,
      ),
      maxDiagnosticEvents: diagnostics?.maxEvents ?? 64,
      imageHeadersTimeoutMs: _imageHeadersTimeout.inMilliseconds,
      imageIdleTimeoutMs: _imageIdleTimeout.inMilliseconds,
      imageHeadersStallMs: _imageHeadersStall.inMilliseconds,
      imageBodyStallMs: _imageBodyStall.inMilliseconds,
    );
    final dohHandle = _resolver is DohResolver ? _resolver.nativeHandle : null;
    _native = dohHandle != null
        ? native.policyNewWithDoh(config: config, dohResolver: dohHandle)
        : native.policyNewWithSystem(config: config);
    this.diagnostics = diagnostics ?? _NativeNetworkDiagnostics(_native);
    unawaited(_seedImageRouteScores());
  }

  final String echFrontHost;
  final bool bootstrapNoSniEnabled;
  final Set<String> localNetworkBlockedHosts;
  final FastRouteMemory? fastRouteStore;
  final RouteKindMemory? routeKindStore;
  final ImageRouteScoreMemory? imageRouteScoreStore;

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
  final bool _customSeams;
  final SecureResolver _resolver;
  final NetworkDiagnostics? _customDiagnostics;
  late final NetworkDiagnostics diagnostics;
  final NetworkClientFactory _clientFactory;
  late final native.NativeNetworkPolicy _native;
  final Map<String, http.Client> _clients = {};
  final DateTime Function() clock;

  void Function(String host)? onImageHostExhausted;
  void Function(NetworkRevision revision)? onRevisionAdvanced;

  SecureResolver get resolver => _resolver;
  bool get usesNativeTransport =>
      !_customSeams && native.ParfaitTransport.isLiveEnabled;

  ImageRouteDiscovery _discovery = ImageRouteDiscovery.initial;
  int _boardGeneration = 0;
  Future<void>? _provenOriginsLoad;
  final Set<String> _seededFastRouteHosts = {};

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

  int _ms([DateTime? at]) => (at ?? clock()).millisecondsSinceEpoch;

  Future<void> warmUp() =>
      _disposed ? Future<void>.value() : (_warmupFuture ??= _warmUp());

  Future<void> _warmUp() async {
    final rhttpReady = RhttpGate.ready;
    if (rhttpReady != null) await rhttpReady;
    unawaited(_seedPersistedGroupKinds());
    if (!bootstrapNoSniEnabled ||
        fastRouteStore == null ||
        _mode == NetworkMode.directOnly) {
      return;
    }
    for (final host in PixivClientIdentity.downloadHosts) {
      final route = await _originRoute(host);
      if (_disposed) return;
      if (!usesNativeTransport) {
        clientFor(PixivDestinationPurpose.image, route, host);
      }
    }
  }

  @visibleForTesting
  bool hasStrictRouteMemory(String host, {DateTime? now}) => native
      .policyHasStrictMemory(policy: _native, host: host, nowMs: _ms(now));

  @visibleForTesting
  NetworkRouteKind? rememberedRouteKind(String host, {DateTime? now}) {
    final dto = native.policyRememberedRouteKind(
      policy: _native,
      host: host,
      nowMs: _ms(now),
    );
    return dto == null ? null : routeKindFromDto(dto);
  }

  Map<String, NetworkRouteKind> effectiveRouteSnapshot({DateTime? now}) => {
    for (final e in native.policyEffectiveRouteSnapshot(
      policy: _native,
      nowMs: _ms(now),
    ))
      e.host: routeKindFromDto(e.kind),
  };

  Map<String, ImageRouteScore> currentImageRouteScores() => {
    for (final e in native.policyImageScoresSnapshot(
      policy: _native,
      nowMs: _ms(),
    ))
      e.candidate: ImageRouteScore(
        cost: e.cost,
        weight: e.weight,
        failureShare: e.failureShare,
        at: DateTime.fromMillisecondsSinceEpoch(e.atMs),
        servesRanges: e.servesRanges,
      ),
  };

  List<ImageRouteStanding> imageRouteStandings() => [
    for (final s in native.policyImageRouteStandings(
      policy: _native,
      nowMs: _ms(),
    ))
      ImageRouteStanding(
        cloudflare: s.cloudflare,
        colo: s.colo,
        cost: s.cost,
        failureShare: s.failureShare,
        inUse: s.inUse,
      ),
  ];

  ImageRouteDiscovery get imageRouteDiscovery => _discovery;

  Future<ProvenOrigins?> provenOrigins() async =>
      await fastRouteStore?.provenOrigins();

  void rememberProvenOrigins(ProvenOrigins origins) {
    if (_disposed) return;
    _provenOriginsLoad = Future<void>.value();
    native.policyRememberProvenOrigins(
      policy: _native,
      addresses: [for (final a in origins.addresses) a.address],
    );
    fastRouteStore?.proveOrigins(origins);
  }

  void updateImageRouteDiscovery(
    String networkIdentity,
    ImageRouteDiscovery discovery,
  ) {
    if (!_disposed && networkIdentity == _revision.networkIdentity) {
      _discovery = discovery;
    }
    _syncDiscoveryToNative(networkIdentity, discovery);
    imageRouteScoreStore?.discovered(networkIdentity, discovery);
  }

  void _syncDiscoveryToNative(
    String networkIdentity,
    ImageRouteDiscovery discovery,
  ) {
    native.policyUpdateDiscovery(
      policy: _native,
      networkIdentity: networkIdentity,
      fronts: [for (final f in discovery.fronts) f.address.address],
      colos: [
        for (final e in discovery.colos.entries)
          native.PolicyFrontColoDto(address: e.key, colo: e.value.colo),
      ],
    );
  }

  @visibleForTesting
  NetworkRouteKind? rememberedGroupRouteKind(
    PixivDestinationPurpose purpose,
    String host, {
    DateTime? now,
  }) {
    final dto = native.policyRememberedGroupKind(
      policy: _native,
      purpose: purposeToDto(purpose),
      host: host,
      nowMs: _ms(now),
    );
    return dto == null ? null : routeKindFromDto(dto);
  }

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
    final inner = _clientFactory(normalized, canonicalHost, purpose);
    final created = purpose == PixivDestinationPurpose.image
        ? _StreamIdleGuardClient(
            inner,
            headersTimeout: _imageHeadersTimeout,
            idleTimeout: _imageIdleTimeout,
            headersStall: _imageHeadersStall,
            bodyStall: _imageBodyStall,
            observer:
                native.policyIsPixivImage(
                  purpose: purposeToDto(purpose),
                  host: canonicalHost,
                )
                ? _CandidateObserver(this, canonicalHost, normalized)
                : null,
          )
        : inner;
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
    final safe = resolved.addresses
        .where(isPublicNetworkAddress)
        .toList(growable: false);
    if (safe.isEmpty) {
      throw const SecureResolutionException('no public DNS address');
    }
    return ResolvedHost(
      host: resolved.host,
      addresses: safe,
      dnsSource: resolved.dnsSource,
      revision: resolved.revision,
      ttl: resolved.ttl,
    );
  }

  void policyRecord(
    PixivDestination destination,
    NetworkRoute route,
    Object error,
    Duration latency,
  ) => recordFailure(
    host: destination.canonicalHost,
    purpose: destination.purpose,
    route: route,
    error: error,
    latency: latency,
  );

  void recordFailure({
    required String host,
    required PixivDestinationPurpose purpose,
    required NetworkRoute route,
    required Object error,
    required Duration latency,
    String capability = 'baseline',
  }) {
    final failure = TransportFailureClassifier.classify(error);
    native.policyDiagnosticsRecord(
      policy: _native,
      host: host,
      purpose: purposeToDto(purpose),
      route: routeToDto(route),
      failure: failureKindToDto(failure.kind),
      latencyMs: latency.inMilliseconds,
      capability: capability,
    );
    _customDiagnostics?.record(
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

  String? _currentCandidate(NetworkRoute route) =>
      _disposed || !_revisionMatches(route.revision)
      ? null
      : _imageCandidateKey(route.kind, route.address);

  void _recordImageSample(
    NetworkRoute route,
    ImageRouteSample Function(String candidate, DateTime at) sample,
  ) {
    if (_currentCandidate(route) case final candidate?) {
      recordImageRouteSample(
        route.revision.networkIdentity,
        sample(candidate, clock()),
      );
    }
  }

  void recordImageRouteSample(String networkIdentity, ImageRouteSample sample) {
    native.policyImageScoresRecord(
      policy: _native,
      networkIdentity: networkIdentity,
      sample: native.ImageRouteSampleDto(
        candidate: sample.candidate,
        cost: sample.cost,
        failed: sample.failed,
        atMs: sample.at.millisecondsSinceEpoch,
      ),
      nowMs: _ms(),
    );
    _drainSideEffects();
  }

  void noteImageRouteRanges(
    String networkIdentity,
    String candidate, {
    required bool served,
  }) {
    native.policyImageScoresNoteRanges(
      policy: _native,
      networkIdentity: networkIdentity,
      candidate: candidate,
      served: served,
    );
    _drainSideEffects();
  }

  Future<void> _seedImageRouteScores() async {
    final store = imageRouteScoreStore;
    if (store == null) return;
    final gen = _boardGeneration;
    final identity = _revision.networkIdentity;
    final scores = await store.scoresFor(identity);
    if (!_disposed && gen == _boardGeneration && scores.isNotEmpty) {
      native.policyImageScoresSeed(
        policy: _native,
        scores: [
          for (final MapEntry(key: c, value: s) in scores.entries)
            native.ImageRouteScoreEntryDto(
              candidate: c,
              cost: s.cost,
              weight: s.weight,
              failureShare: s.failureShare,
              atMs: s.at.millisecondsSinceEpoch,
              servesRanges: s.servesRanges,
            ),
        ],
        nowMs: _ms(),
      );
    }
    final discovery = await store.discoveryFor(identity);
    if (!_disposed &&
        gen == _boardGeneration &&
        identical(_discovery, ImageRouteDiscovery.initial)) {
      _discovery = discovery ?? ImageRouteDiscovery.initial;
      _syncDiscoveryToNative(identity, _discovery);
    }
  }

  void _imageRouteFailed(String host, NetworkRoute route) {
    native.policyImageRouteFailed(
      policy: _native,
      host: host,
      route: routeToDto(route),
      nowMs: _ms(),
    );
    _drainSideEffects();
  }

  void _imageRouteLoaded(String host, NetworkRoute route) =>
      native.policyImageRouteLoaded(
        policy: _native,
        host: host,
        route: routeToDto(route),
      );

  void setMode(NetworkMode mode) {
    if (_mode == mode) return;
    _mode = mode;
    native.policySetMode(policy: _native, mode: modeToDto(mode));
    _closeClients();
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

  NetworkRevision bindInitialNetworkIdentity(String identity) {
    final prevIdentity = _revision.networkIdentity;
    final res = native.policyBindInitialIdentity(
      policy: _native,
      identity: identity,
    );
    return _applyRevisionTransition(
      revisionFromDto(res.revision),
      prevIdentity: prevIdentity,
      inPlace: res.didRebindInPlace,
    );
  }

  NetworkRevision advanceNetworkRevision({String? networkIdentity}) {
    final prevIdentity = _revision.networkIdentity;
    final dto = native.policyAdvanceRevision(
      policy: _native,
      networkIdentity: networkIdentity,
    );
    return _applyRevisionTransition(
      revisionFromDto(dto),
      prevIdentity: prevIdentity,
      inPlace: false,
    );
  }

  NetworkRevision _applyRevisionTransition(
    NetworkRevision next, {
    required String prevIdentity,
    required bool inPlace,
  }) {
    _revision = next;
    _reboundFromInitial = inPlace;
    if (inPlace) {
      _rekeyInitialDartState(next.networkIdentity);
      unawaited(_seedImageRouteScores());
    } else {
      if (next.networkIdentity != prevIdentity) {
        _boardGeneration++;
        _discovery = ImageRouteDiscovery.initial;
        unawaited(_seedImageRouteScores());
      }
      _closeClients();
    }
    unawaited(_seedPersistedGroupKinds());
    onRevisionAdvanced?.call(_revision);
    return _revision;
  }

  void _rekeyInitialDartState(String identity) {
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
    if (_resolver case final DohResolver doh when doh.nativeHandle == null) {
      doh.rebindInitialIdentity(identity);
    }
  }

  Future<void> _seedPersistedGroupKinds() async {
    final store = routeKindStore;
    if (store == null || _disposed) return;
    final kinds = await store.kindsFor(_revision.networkIdentity);
    if (kinds == null || _disposed) return;
    native.policySeedGroupKinds(
      policy: _native,
      kinds: [
        for (final e in kinds.entries)
          native.PolicyGroupKindEntryDto(group: e.key, kind: e.value),
      ],
      nowMs: _ms(),
    );
  }

  void _drainSideEffects() =>
      _flushSideEffects(native.policyDrainSideEffects(policy: _native));

  void _flushSideEffects(List<native.PolicySideEffectDto> effects) {
    for (final e in effects) {
      switch (e.kind) {
        case native.PolicySideEffectKindDto.learnedFastRoute:
          final host = e.host;
          final ip = e.address == null
              ? null
              : InternetAddress.tryParse(e.address!);
          if (host != null && ip != null && fastRouteStore != null) {
            unawaited(
              fastRouteStore!
                  .remember(host, ip)
                  .catchError(
                    (Object err) => log('fast route for $host: $err'),
                  ),
            );
          }
        case native.PolicySideEffectKindDto.learnedGroupKind:
          if (e.networkIdentity != null &&
              e.group != null &&
              e.routeKind != null) {
            unawaited(
              routeKindStore?.remember(
                e.networkIdentity!,
                e.group!,
                e.routeKind!,
              ),
            );
          }
        case native.PolicySideEffectKindDto.imageSample:
          if (e.networkIdentity != null && e.sample != null) {
            final s = e.sample!;
            imageRouteScoreStore?.record(
              e.networkIdentity!,
              ImageRouteSample(
                s.candidate,
                s.cost,
                failed: s.failed,
                at: DateTime.fromMillisecondsSinceEpoch(s.atMs),
              ),
            );
          }
        case native.PolicySideEffectKindDto.imageRangeNote:
          if (e.networkIdentity != null &&
              e.candidate != null &&
              e.served != null) {
            imageRouteScoreStore?.noteRanges(
              e.networkIdentity!,
              e.candidate!,
              served: e.served!,
            );
          }
        case native.PolicySideEffectKindDto.imageHostExhausted:
          if (e.host != null) onImageHostExhausted?.call(e.host!);
      }
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _closeClients();
    native.policyDispose(policy: _native);
    await _resolver.dispose();
  }

  void _closeClients() {
    for (final client in _clients.values.toList(growable: false)) {
      client.close();
    }
    _clients.clear();
  }

  void _checkUsable() {
    if (_disposed) throw StateError('network policy is disposed');
  }
}

class _NativeNetworkDiagnostics extends NetworkDiagnostics {
  _NativeNetworkDiagnostics(this._policy);
  final native.NativeNetworkPolicy _policy;

  @override
  List<NetworkDiagnosticEvent> get events => List.unmodifiable([
    for (final e in native.policyDiagnosticsEvents(policy: _policy))
      NetworkDiagnosticEvent(
        host: e.host,
        purpose: purposeFromDto(e.purpose),
        route: routeKindFromDto(e.route),
        ipFamily: ipFamilyFromDto(e.ipFamily),
        dnsSource: dnsSourceFromDto(e.dnsSource),
        failure: failureKindFromDto(e.failure),
        latency: Duration(milliseconds: e.latencyMs),
        revision: revisionFromDto(e.revision),
        capability: e.capability,
      ),
  ]);

  @override
  void clear() => native.policyDiagnosticsClear(policy: _policy);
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

  void abandoned() {
    if (_policy._currentCandidate(_route) case final c?) {
      native.policyImageScoresRelease(policy: _policy._native, candidate: c);
    }
  }

  void answeredRange({required bool served}) {
    if (_policy._currentCandidate(_route) case final c?) {
      _policy.noteImageRouteRanges(
        _route.revision.networkIdentity,
        c,
        served: served,
      );
    }
  }
}

String? _imageCandidateKey(NetworkRouteKind kind, InternetAddress? address) =>
    native.policyImageCandidateKey(
      kind: routeKindToDto(kind),
      address: address?.address,
    );
