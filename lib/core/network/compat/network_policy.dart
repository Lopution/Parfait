import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:parfait_native/parfait_native.dart' as native;

import '../../log.dart';
import '../local_network_address.dart';
import '../native_runtime_gate.dart';
import '../pixiv_client_identity.dart';
import 'image_route_discovery.dart';
import 'image_route_scores.dart';
import 'network_contracts.dart';
import 'proven_origins.dart';
import 'route_memory.dart';
import 'secure_resolver.dart';
import 'secure_resolver_support.dart';

/// Dev-loopback or test-only transport override. Production leaves this unset
/// so all Pixiv HTTP/download/probe traffic shares the single Rust
/// `ParfaitNetworkPolicy` connection pool.
abstract interface class PolicyTransportOverride {
  Future<http.StreamedResponse> send(
    PixivDestination destination,
    http.BaseRequest request,
  );

  void close();

  /// Wraps a plain [http.Client] as a [PolicyTransportOverride] for tests.
  factory PolicyTransportOverride.client(http.Client client) =
      _HttpClientPolicyOverride;

  /// Wraps a dispatch callback as a [PolicyTransportOverride] for tests.
  factory PolicyTransportOverride.delegate(
    Future<http.StreamedResponse> Function(
      PixivDestination destination,
      http.BaseRequest request,
    )
    send, {
    void Function()? close,
  }) = _DelegatePolicyOverride;
}

final class _HttpClientPolicyOverride implements PolicyTransportOverride {
  _HttpClientPolicyOverride(this._client);

  final http.Client _client;

  @override
  Future<http.StreamedResponse> send(
    PixivDestination destination,
    http.BaseRequest request,
  ) => _client.send(request);

  @override
  void close() => _client.close();
}

final class _DelegatePolicyOverride implements PolicyTransportOverride {
  _DelegatePolicyOverride(this._send, {void Function()? close})
    : _close = close;

  final Future<http.StreamedResponse> Function(
    PixivDestination destination,
    http.BaseRequest request,
  )
  _send;
  final void Function()? _close;

  @override
  Future<http.StreamedResponse> send(
    PixivDestination destination,
    http.BaseRequest request,
  ) => _send(destination, request);

  @override
  void close() => _close?.call();
}

/// Shared policy owner for all native Pixiv HTTP exits, backed by Rust
/// `parfait-net::policy` ([native.NativeNetworkPolicy]).
class NetworkAccessPolicy {
  NetworkAccessPolicy({
    PixivDestinationRegistry? registry,
    SecureResolver? resolver,
    NetworkDiagnostics? diagnostics,
    NetworkMode mode = NetworkMode.automatic,
    NetworkRevision revision = const NetworkRevision(0),
    PolicyTransportOverride? transportOverride,
    this.fastRouteStore,
    this.routeKindStore,
    this.imageRouteScoreStore,
    this.echFrontHost = 'cloudflare-ech.com',
    this.bootstrapNoSniEnabled = false,
    this.localNetworkBlockedHosts = const {},
    @visibleForTesting
    Duration imageHeadersTimeout = defaultImageHeadersTimeout,
    @visibleForTesting Duration imageIdleTimeout = defaultImageIdleTimeout,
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
       _transportOverride = transportOverride,
       _customSeams =
           resolver != null ||
           transportOverride != null ||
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
       _revision = revision {
    final configJson = jsonEncode({
      'extraImageHosts': this.registry.extraImageHosts.toList(growable: false),
      'mode': mode.name,
      'revisionValue': revision.value,
      'networkIdentity': revision.networkIdentity,
      'echFrontHost': echFrontHost,
      'bootstrapNoSniEnabled': bootstrapNoSniEnabled,
      'localNetworkBlockedHosts': localNetworkBlockedHosts.toList(
        growable: false,
      ),
      'maxDiagnosticEvents': diagnostics?.maxEvents ?? 64,
      'imageHeadersTimeoutMs': imageHeadersTimeout.inMilliseconds,
      'imageIdleTimeoutMs': imageIdleTimeout.inMilliseconds,
      'imageHeadersStallMs': imageHeadersStall.inMilliseconds,
      'imageBodyStallMs': imageBodyStall.inMilliseconds,
    });
    final dohHandle = _resolver is DohResolver ? _resolver.nativeHandle : null;
    _native = dohHandle != null
        ? native.policyNewWithDoh(
            configJson: configJson,
            dohResolver: dohHandle,
          )
        : native.policyNewWithSystem(configJson: configJson);
    this.diagnostics = diagnostics ?? NativeNetworkDiagnostics(_native);
    unawaited(_seedImageRouteScores());
  }

  static const defaultImageHeadersTimeout = Duration(seconds: 15);
  static const defaultImageIdleTimeout = Duration(seconds: 15);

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
  final PolicyTransportOverride? _transportOverride;
  final bool _customSeams;
  final SecureResolver _resolver;
  final NetworkDiagnostics? _customDiagnostics;
  late final NetworkDiagnostics diagnostics;
  late final native.NativeNetworkPolicy _native;
  final DateTime Function() clock;

  void Function(String host)? onImageHostExhausted;
  void Function(NetworkRevision revision)? onRevisionAdvanced;

  SecureResolver get resolver => _resolver;
  native.NativeNetworkPolicy get nativeHandle => _native;
  bool get usesNativeTransport =>
      !_customSeams && native.ParfaitTransport.isLiveEnabled;

  Future<void> prepareNativeExit() async {
    _checkUsable();
    final ready = NativeRuntimeGate.ready;
    if (ready != null) await ready;
  }

  void drainNativeSideEffects() {
    if (!_disposed) _flushEffectsList(_ctl('drain_side_effects')! as List);
  }

  ImageRouteDiscovery _discovery = ImageRouteDiscovery.initial;
  int _boardGeneration = 0;
  Future<void>? _provenOriginsLoad;
  final Set<String> _seededFastRouteHosts = {};

  NetworkMode _mode;
  NetworkRevision _revision;
  bool _reboundFromInitial = false;
  bool _disposed = false;
  Future<void>? _warmupFuture;

  NetworkMode get mode => _mode;
  NetworkRevision get revision => _revision;

  int _ms([DateTime? at]) => (at ?? clock()).millisecondsSinceEpoch;

  Object? _ctl(String op, [Map<String, Object?>? args]) =>
      native.ParfaitPolicyHttp.control(_native, op, args);

  Future<void> warmUp() =>
      _disposed ? Future<void>.value() : (_warmupFuture ??= _warmUp());

  Future<void> _warmUp() async {
    final ready = NativeRuntimeGate.ready;
    if (ready != null) await ready;
    unawaited(_seedPersistedGroupKinds());
    if (!bootstrapNoSniEnabled ||
        fastRouteStore == null ||
        _mode == NetworkMode.directOnly) {
      return;
    }
    for (final host in PixivClientIdentity.downloadHosts) {
      if (_disposed) return;
      await _ensureNativeOriginsSeeded(host);
    }
  }

  /// Executes an HTTP request end-to-end inside Rust `parfait-net::policy`
  /// (or through [_transportOverride] in dev loopback / test harnesses),
  /// flushing persistence side effects to Dart.
  Future<http.StreamedResponse> executeRequest({
    required PixivDestination destination,
    required http.BaseRequest request,
    NetworkCancelSignal? cancelSignal,
    bool background = false,
    ImageRoutePin? pin,
    ImageRouteTrack? track,
  }) async {
    _checkUsable();
    if (localNetworkBlockedHosts.contains(destination.canonicalHost)) {
      throw LocalNetworkBlocked(destination.canonicalHost);
    }
    if (_transportOverride case final override?) {
      return _executeViaOverride(override, destination, request);
    }
    final isPixivImg = await _prepareNativeExecution(destination);
    final bodyBytes = request is http.Request
        ? request.bodyBytes
        : await request.finalize().toBytes();
    final reqDto = native.PolicyHttpRequestDto(
      purpose: purposeToDto(destination.purpose),
      method: request.method.toUpperCase(),
      url: destination.uri.toString(),
      headers: [
        for (final entry in request.headers.entries)
          native.TransportHeaderDto(name: entry.key, value: entry.value),
      ],
      body: bodyBytes,
      background: background,
      pinResuming: isPixivImg && pin != null ? pin.resuming : null,
      pinAway: isPixivImg ? pin?.away : null,
      pinRoute: isPixivImg ? pin?.route : null,
      avoidCandidates: isPixivImg && track != null
          ? track.avoid.toList(growable: false)
          : const [],
    );
    Object mapError(native.PolicyFfiError err) =>
        mapPolicyFfiError(err, purpose: destination.purpose);
    final isCancelled = cancelSignal?.isCancelled ?? false;
    final whenCancel = cancelSignal?.whenCancel;
    if (destination.purpose != PixivDestinationPurpose.image) {
      return native.ParfaitPolicyHttp.executeBuffered(
        policy: _native,
        request: request,
        requestDto: reqDto,
        isCancelled: isCancelled,
        whenCancel: whenCancel,
        onSideEffectsJson: _flushSideEffectsJson,
        mapError: mapError,
      );
    }
    return native.ParfaitPolicyHttp.executeStream(
      policy: _native,
      request: request,
      requestDto: reqDto,
      isCancelled: isCancelled,
      whenCancel: whenCancel,
      onSideEffectsJson: _flushSideEffectsJson,
      mapError: mapError,
      onPinnedRoute: (route) {
        if (isPixivImg && pin != null && pin.route == null) pin.route = route;
      },
      onSentCandidates: (sent) {
        if (isPixivImg && track != null) track.sent.addAll(sent);
      },
    );
  }

  /// Executes a resumable, range-continued streaming transfer over the shared
  /// Rust `ParfaitNetworkPolicy` pool (`policyExecuteContinuedFetch`).
  Future<native.PolicyContinuedFetchResponse> executeContinuedFetch({
    required PixivDestination destination,
    required Map<String, String> headers,
    int resumeOffset = 0,
    Duration? idleTimeout,
    NetworkCancelSignal? cancelSignal,
  }) async {
    _checkUsable();
    if (localNetworkBlockedHosts.contains(destination.canonicalHost)) {
      throw LocalNetworkBlocked(destination.canonicalHost);
    }
    if (_transportOverride case final override?) {
      final req = http.Request('GET', destination.uri)
        ..followRedirects = false
        ..headers.addAll(headers);
      if (resumeOffset > 0) {
        req.headers.removeWhere((k, _) => k.toLowerCase() == 'range');
        req.headers['Range'] = 'bytes=$resumeOffset-';
      }
      final response = await _executeViaOverride(override, destination, req);
      final overrideTotal =
          response.statusCode == 206 &&
              resumeOffset > 0 &&
              response.contentLength != null
          ? resumeOffset + response.contentLength!
          : response.contentLength;
      return native.PolicyContinuedFetchResponse(
        statusCode: response.statusCode,
        headers: response.headers,
        contentLength: overrideTotal,
        resumed: resumeOffset > 0 && response.statusCode == 206,
        finalUrl: destination.uri,
        pinnedRoute: null,
        stream: response.stream,
        close: () async {
          try {
            await response.stream.listen(null).cancel();
          } on StateError {
            // Already listened to; subscriber owns teardown.
          }
        },
      );
    }
    await _prepareNativeExecution(destination);
    final reqDto = native.PolicyHttpRequestDto(
      purpose: purposeToDto(destination.purpose),
      method: 'GET',
      url: destination.uri.toString(),
      headers: [
        for (final entry in headers.entries)
          native.TransportHeaderDto(name: entry.key, value: entry.value),
      ],
      body: Uint8List(0),
      background: false,
      pinResuming: resumeOffset > 0 ? true : null,
      pinAway: null,
      pinRoute: null,
      avoidCandidates: const [],
    );
    return native.ParfaitPolicyHttp.executeContinuedFetch(
      policy: _native,
      requestDto: reqDto,
      fallbackUrl: destination.uri,
      resumeOffset: resumeOffset,
      idleTimeoutMs: idleTimeout?.inMilliseconds,
      isCancelled: cancelSignal?.isCancelled ?? false,
      whenCancel: cancelSignal?.whenCancel,
      onSideEffectsJson: _flushSideEffectsJson,
      mapError: (err) => mapPolicyFfiError(err, purpose: destination.purpose),
    );
  }

  /// Executes an isolated single-route diagnostic probe (`direct`, `ech`,
  /// `noSni`, or `dohRealSni`) over Rust `policyProbeRoute` with zero ladder
  /// fallback and zero mutation to production `PolicyState`.
  Future<native.PolicyProbeResultDto> probeRoute({
    required PixivDestinationPurpose purpose,
    required NetworkRouteKind routeKind,
    required Uri uri,
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 8),
    InternetAddress? address,
    List<int>? echConfig,
    NetworkCancelSignal? cancelSignal,
  }) async {
    _checkUsable();
    final destination = registry.require(uri, purpose);
    if (localNetworkBlockedHosts.contains(destination.canonicalHost)) {
      throw LocalNetworkBlocked(destination.canonicalHost);
    }
    await prepareNativeExit();
    if (!native.ParfaitTransport.isLiveEnabled) {
      throw StateError('ParfaitTransport.init() has not been called');
    }
    return native.ParfaitPolicyHttp.probeRoute(
      policy: _native,
      purpose: purposeToDto(purpose),
      routeKind: routeKind.name,
      url: destination.uri.toString(),
      headers: [
        for (final entry in headers.entries)
          native.TransportHeaderDto(name: entry.key, value: entry.value),
      ],
      timeoutMs: timeout.inMilliseconds,
      address: address?.address,
      echConfig: echConfig == null ? null : Uint8List.fromList(echConfig),
      isCancelled: cancelSignal?.isCancelled ?? false,
      whenCancel: cancelSignal?.whenCancel,
      mapError: (err) => mapPolicyFfiError(err, purpose: purpose),
    );
  }

  Future<http.StreamedResponse> _executeViaOverride(
    PolicyTransportOverride override,
    PixivDestination destination,
    http.BaseRequest request,
  ) async {
    try {
      final response = await override.send(destination, request);
      if (response.statusCode >= 300 && response.statusCode < 400) {
        await response.stream.drain<void>();
        throw NetworkRedirectException(response.statusCode);
      }
      if (!_disposed) {
        _flushEffectsList(
          _ctl('remember_route', {
                'host': destination.canonicalHost,
                'route': routeToJson(NetworkRoute.direct(_revision)),
                'purpose': destination.purpose.name,
                'nowMs': _ms(),
              })!
              as List,
        );
      }
      return response;
    } on Object {
      if (isImageMirror(destination.purpose, destination.canonicalHost)) {
        onImageHostExhausted?.call(destination.canonicalHost);
      }
      rethrow;
    }
  }

  Future<bool> _prepareNativeExecution(PixivDestination destination) async {
    await prepareNativeExit();
    if (!native.ParfaitTransport.isLiveEnabled) {
      throw StateError('ParfaitTransport.init() has not been called');
    }
    final isPixivImg = _isPixivImageHost(
      destination.purpose,
      destination.canonicalHost,
    );
    if (isPixivImg && bootstrapNoSniEnabled && fastRouteStore != null) {
      await _ensureNativeOriginsSeeded(destination.canonicalHost);
    }
    return isPixivImg;
  }

  Future<void> _ensureNativeOriginsSeeded(String host) async {
    await _ensureProvenOriginsLoaded();
    if (!_seededFastRouteHosts.add(host)) return;
    final saved = await fastRouteStore?.addressFor(host);
    if (!_disposed && saved != null) {
      _ctl('seed_fast_route', {'host': host, 'address': saved.address});
    }
  }

  Future<void> _ensureProvenOriginsLoaded() => _provenOriginsLoad ??= () async {
    final proven = (await fastRouteStore?.provenOrigins())?.addresses;
    if (!_disposed && proven != null && proven.isNotEmpty) {
      _ctl('remember_proven_origins', {
        'addresses': [for (final a in proven) a.address],
      });
    }
  }();

  Map<String, NetworkRouteKind> effectiveRouteSnapshot({DateTime? now}) {
    final raw =
        _ctl('effective_route_snapshot', {'nowMs': _ms(now)})!
            as Map<String, Object?>;
    return {
      for (final e in raw.entries)
        e.key: NetworkRouteKind.values.byName(e.value! as String),
    };
  }

  Map<String, ImageRouteScore> currentImageRouteScores() {
    final raw = (_ctl('image_scores_snapshot', {'nowMs': _ms()})! as List)
        .cast<Map<String, Object?>>();
    return {
      for (final e in raw)
        e['candidate']! as String: ImageRouteScore.fromJson(e)!,
    };
  }

  List<ImageRouteStanding> imageRouteStandings() => [
    for (final s in (_ctl('image_route_standings', {'nowMs': _ms()})! as List))
      ImageRouteStanding.fromJson(s! as Map<String, Object?>),
  ];

  ImageRouteDiscovery get imageRouteDiscovery => _discovery;

  Future<ProvenOrigins?> provenOrigins() async =>
      await fastRouteStore?.provenOrigins();

  void rememberProvenOrigins(ProvenOrigins origins) {
    if (_disposed) return;
    _provenOriginsLoad = Future<void>.value();
    _ctl('remember_proven_origins', {
      'addresses': [for (final a in origins.addresses) a.address],
    });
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
  ) => _ctl('update_discovery', {
    'networkIdentity': networkIdentity,
    'fronts': [for (final f in discovery.fronts) f.address.address],
    'colos': {for (final e in discovery.colos.entries) e.key: e.value.colo},
  });

  @visibleForTesting
  NetworkRouteKind? rememberedGroupRouteKind(
    PixivDestinationPurpose purpose,
    String host, {
    DateTime? now,
  }) {
    final name =
        _ctl('remembered_group_kind', {
              'purpose': purpose.name,
              'host': host,
              'nowMs': _ms(now),
            })
            as String?;
    return name == null ? null : NetworkRouteKind.values.byName(name);
  }

  bool _revisionMatches(NetworkRevision rev) =>
      rev.value == _revision.value &&
      (rev.networkIdentity == _revision.networkIdentity ||
          (_reboundFromInitial &&
              rev.value == 0 &&
              rev.networkIdentity == 'initial'));

  bool _isPixivImageHost(PixivDestinationPurpose purpose, String host) =>
      _ctl('is_pixiv_image', {'purpose': purpose.name, 'host': host})! as bool;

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

  void recordFailure({
    required String host,
    required PixivDestinationPurpose purpose,
    required NetworkRoute route,
    required Object error,
    required Duration latency,
    String capability = 'baseline',
  }) {
    final failure = TransportFailureClassifier.classify(error);
    _ctl('diagnostics_record', {
      'host': host,
      'purpose': purpose.name,
      'route': routeToJson(route),
      'failure': failure.kind.name,
      'latencyMs': latency.inMilliseconds,
      'capability': capability,
    });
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

  void recordImageRouteSample(String networkIdentity, ImageRouteSample sample) {
    _flushEffectsList(
      _ctl('image_scores_record', {
            'networkIdentity': networkIdentity,
            'sample': sample.toJson(),
            'nowMs': _ms(),
          })!
          as List,
    );
  }

  Future<void> _seedImageRouteScores() async {
    final store = imageRouteScoreStore;
    if (store == null) return;
    final gen = _boardGeneration;
    final identity = _revision.networkIdentity;
    final scores = await store.scoresFor(identity);
    if (!_disposed && gen == _boardGeneration && scores.isNotEmpty) {
      _ctl('image_scores_seed', {
        'scores': [
          for (final MapEntry(key: c, value: s) in scores.entries)
            {'candidate': c, ...s.toJson()},
        ],
        'nowMs': _ms(),
      });
    }
    final discovery = await store.discoveryFor(identity);
    if (!_disposed &&
        gen == _boardGeneration &&
        identical(_discovery, ImageRouteDiscovery.initial)) {
      _discovery = discovery ?? ImageRouteDiscovery.initial;
      _syncDiscoveryToNative(identity, _discovery);
    }
  }

  void setMode(NetworkMode mode) {
    if (_mode == mode) return;
    _mode = mode;
    _ctl('set_mode', {'mode': mode.name});
  }

  NetworkRevision bindInitialNetworkIdentity(String identity) =>
      _changeRevision('bind_initial_identity', {
        'identity': identity,
      }, readInPlace: true);

  NetworkRevision advanceNetworkRevision({String? networkIdentity}) =>
      _changeRevision('advance_revision', {
        'networkIdentity': networkIdentity,
      }, readInPlace: false);

  NetworkRevision _changeRevision(
    String op,
    Map<String, Object?> args, {
    required bool readInPlace,
  }) {
    final prevIdentity = _revision.networkIdentity;
    final res = _ctl(op, args)! as Map<String, Object?>;
    final next = NetworkRevision(
      (res['revisionValue']! as num).toInt(),
      networkIdentity: res['networkIdentity']! as String,
    );
    final inPlace = readInPlace && (res['didRebindInPlace']! as bool);
    _revision = next;
    _reboundFromInitial = inPlace;
    if (inPlace) {
      if (_resolver case final DohResolver doh when doh.nativeHandle == null) {
        doh.rebindInitialIdentity(next.networkIdentity);
      }
      unawaited(_seedImageRouteScores());
    } else if (next.networkIdentity != prevIdentity) {
      _boardGeneration++;
      _discovery = ImageRouteDiscovery.initial;
      unawaited(_seedImageRouteScores());
    }
    unawaited(_seedPersistedGroupKinds());
    onRevisionAdvanced?.call(_revision);
    return _revision;
  }

  Future<void> _seedPersistedGroupKinds() async {
    final store = routeKindStore;
    if (store == null || _disposed) return;
    final identity = _revision.networkIdentity;
    final kinds = await store.kindsFor(identity);
    if (kinds == null || _disposed || identity != _revision.networkIdentity) {
      return;
    }
    _ctl('seed_group_kinds', {'kinds': kinds, 'nowMs': _ms()});
  }

  void _flushSideEffectsJson(String raw) {
    if (raw.isEmpty || raw == '[]') return;
    _flushEffectsList(jsonDecode(raw) as List);
  }

  void _flushEffectsList(List<Object?> effects) {
    for (final item in effects) {
      final e = item! as Map<String, Object?>;
      switch (e['kind'] as String?) {
        case 'learnedFastRoute':
          final host = e['host'] as String?;
          final ip = e['address'] is String
              ? InternetAddress.tryParse(e['address']! as String)
              : null;
          if (host != null && ip != null && fastRouteStore != null) {
            unawaited(
              fastRouteStore!
                  .remember(host, ip)
                  .catchError(
                    (Object err) => log('fast route for $host: $err'),
                  ),
            );
          }
        case 'learnedGroupKind':
          unawaited(
            routeKindStore?.remember(
              e['networkIdentity']! as String,
              e['group']! as String,
              e['routeKind']! as String,
            ),
          );
        case 'imageSample':
          imageRouteScoreStore?.record(
            e['networkIdentity']! as String,
            ImageRouteSample.fromJson(e['sample']! as Map<String, Object?>),
          );
        case 'imageRangeNote':
          imageRouteScoreStore?.noteRanges(
            e['networkIdentity']! as String,
            e['candidate']! as String,
            served: e['served']! as bool,
          );
        case 'imageHostExhausted':
          if (e['host'] case final String host) {
            onImageHostExhausted?.call(host);
          }
      }
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _transportOverride?.close();
    native.policyDispose(policy: _native);
    await _resolver.dispose();
  }

  void _checkUsable() {
    if (_disposed) throw StateError('network policy is disposed');
  }
}
