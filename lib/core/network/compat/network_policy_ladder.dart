part of 'network_policy.dart';

extension NetworkAccessPolicyLadder on NetworkAccessPolicy {
  /// Executes an HTTP request end-to-end inside Rust `parfait-net::policy`
  /// via [native.ParfaitPolicyHttp], flushing persistence side effects to Dart.
  Future<http.StreamedResponse> executeNativeRequest({
    required PixivDestination destination,
    required http.Request request,
    required NetworkCancelSignal? cancelSignal,
    required bool background,
    required ImageRoutePin? pin,
    required ImageRouteTrack? track,
  }) async {
    _checkUsable();
    if (localNetworkBlockedHosts.contains(destination.canonicalHost)) {
      throw LocalNetworkBlocked(destination.canonicalHost);
    }
    final rhttpReady = RhttpGate.ready;
    if (rhttpReady != null) await rhttpReady;
    if (!native.ParfaitTransport.isLiveEnabled) {
      throw StateError('ParfaitTransport.init() has not been called');
    }
    final isPixivImg = _isPixivImage(destination);
    if (isPixivImg && bootstrapNoSniEnabled && fastRouteStore != null) {
      await _ensureNativeOriginsSeeded(destination.canonicalHost);
    }
    final reqDto = native.PolicyHttpRequestDto(
      purpose: purposeToDto(destination.purpose),
      method: request.method.toUpperCase(),
      url: destination.uri.toString(),
      headers: [
        for (final entry in request.headers.entries)
          native.TransportHeaderDto(name: entry.key, value: entry.value),
      ],
      body: request.bodyBytes,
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

  /// Route ladder seam used when custom Dart resolvers, clients, or direct
  /// [attempt] callbacks are supplied; all state, scoring, origin, retry, and
  /// memory decisions delegate to Rust ([native.NativeNetworkPolicy]).
  Future<T> runLadder<T>({
    required PixivDestination destination,
    required NetworkCancelSignal? cancelSignal,
    required bool canReplay,
    required FutureOr<T> Function(NetworkRoute route, Uri url) attempt,
    bool raceWhenCold = false,
    bool background = false,
    ImageRoutePin? pin,
    ImageRouteTrack? track,
  }) async {
    _checkUsable();
    final host = destination.canonicalHost;
    if (localNetworkBlockedHosts.contains(host)) {
      throw LocalNetworkBlocked(host);
    }
    final rhttpReady = RhttpGate.ready;
    if (rhttpReady != null) await rhttpReady;
    try {
      return await _runAttemptLadder<T>(
        destination: destination,
        cancelSignal: cancelSignal,
        canReplay: canReplay,
        attempt: attempt,
        raceWhenCold: raceWhenCold,
        background: background,
        pin: _isPixivImage(destination) ? pin : null,
        track: _isPixivImage(destination) ? track : null,
      );
    } on Object {
      if (destination.purpose == PixivDestinationPurpose.image &&
          !PixivClientIdentity.downloadHosts.contains(host)) {
        onImageHostExhausted?.call(host);
      }
      rethrow;
    }
  }

  Future<T> _runAttemptLadder<T>({
    required PixivDestination destination,
    required NetworkCancelSignal? cancelSignal,
    required bool canReplay,
    required FutureOr<T> Function(NetworkRoute route, Uri url) attempt,
    required bool raceWhenCold,
    required bool background,
    required ImageRoutePin? pin,
    required ImageRouteTrack? track,
  }) async {
    final host = destination.canonicalHost;
    final pinned = pin?.route != null;
    final attemptedKeys = <String>{};
    final attemptedKinds = <NetworkRouteKind>{};
    Future<ResolvedHost>? pendingResolve;
    int? pendingRevision;
    Future<ResolvedHost> resolveHost() {
      if (pendingRevision != _revision.value) {
        pendingRevision = _revision.value;
        pendingResolve = resolve(destination, cancelSignal: cancelSignal);
      }
      return pendingResolve!;
    }

    var useMemory = true;
    var explore = background;
    if (canReplay && raceWhenCold && !_isPixivImage(destination)) {
      final (raced, value) = await _raceColdTiers<T>(
        destination: destination,
        cancelSignal: cancelSignal,
        attempt: attempt,
        attemptedKeys: attemptedKeys,
        attemptedKinds: attemptedKinds,
        resolveHost: resolveHost,
      );
      if (raced) return value as T;
      useMemory = false;
    }
    while (true) {
      final route = await _selectRoute(
        destination: destination,
        cancelSignal: cancelSignal,
        attemptedKeys: attemptedKeys,
        attemptedKinds: attemptedKinds,
        resolveHost: resolveHost,
        useMemory: useMemory,
        explore: explore,
        pin: pin,
        track: track,
      );
      useMemory = false;
      explore = false;

      final timer = Stopwatch()..start();
      try {
        final result = await _sendOnRoute(
          destination,
          route,
          attempt,
          cancelSignal,
        );
        if (pin != null && !pinned) {
          pin.route =
              _candidateKeyFor(route.kind, route.address) ?? route.kind.name;
        }
        return result;
      } on Object catch (error, stackTrace) {
        policyRecord(destination, route, error, timer.elapsed);
        final eligible = _retryEligible(canReplay, error, route);
        if (eligible) {
          _invalidateRouteMemory(host, route, purpose: destination.purpose);
          if (_isPixivImage(destination)) _imageRouteFailed(host, route);
        }
        if (_mode == NetworkMode.directOnly ||
            (cancelSignal?.isCancelled ?? false) ||
            !eligible ||
            pinned) {
          Error.throwWithStackTrace(error, stackTrace);
        }
      }
    }
  }

  bool _retryEligible(bool canReplay, Object error, NetworkRoute route) =>
      _ctl('is_retry_eligible', {
            'canReplay': canReplay,
            'failure': TransportFailureClassifier.classify(error).kind.name,
            'routeKind': route.kind.name,
          })!
          as bool;

  Future<NetworkRoute> _selectRoute({
    required PixivDestination destination,
    required NetworkCancelSignal? cancelSignal,
    required Set<String> attemptedKeys,
    required Set<NetworkRouteKind> attemptedKinds,
    required Future<ResolvedHost> Function() resolveHost,
    bool useMemory = true,
    bool remember = true,
    bool explore = false,
    ImageRoutePin? pin,
    ImageRouteTrack? track,
  }) async {
    final host = destination.canonicalHost;
    final now = clock();

    if (_mode == NetworkMode.directOnly) {
      if (track != null && track.avoid.isNotEmpty) {
        throw const NoOtherImageRoute();
      }
      final direct = NetworkRoute.direct(_revision);
      attemptedKinds.add(direct.kind);
      attemptedKeys.add(direct.key);
      _rememberRoute(host, direct, purpose: destination.purpose);
      return direct;
    }
    if (_isPixivImage(destination)) {
      return _selectImageRoute(
        destination: destination,
        cancelSignal: cancelSignal,
        attemptedKeys: attemptedKeys,
        attemptedKinds: attemptedKinds,
        resolveHost: resolveHost,
        explore: explore,
        pin: pin,
        track: track,
      );
    }

    if (useMemory) {
      final raw =
          _ctl('remembered_route', {'host': host, 'nowMs': _ms(now)})
              as Map<String, Object?>?;
      if (raw != null) {
        final route = routeFromJson(raw);
        if (!attemptedKinds.contains(route.kind) &&
            attemptedKeys.add(route.key)) {
          attemptedKinds.add(route.kind);
          return route;
        }
      }
    }

    Object? lastError;
    StackTrace? lastStack;

    final preferredKind = rememberedGroupRouteKind(
      destination.purpose,
      host,
      now: now,
    );
    final fallbackTiers = [
      for (final name
          in (_ctl('fallback_tiers', {
                    'purpose': destination.purpose.name,
                    'host': host,
                  })!
                  as List)
              .cast<String>())
        NetworkRouteKind.values.byName(name),
    ];
    final kinds = <NetworkRouteKind>[
      ?preferredKind,
      ...fallbackTiers,
      if (!fallbackTiers.contains(NetworkRouteKind.direct))
        NetworkRouteKind.direct,
    ];
    for (final kind in kinds) {
      if (attemptedKinds.contains(kind)) continue;
      NetworkRoute? route;
      try {
        route = kind == NetworkRouteKind.direct
            ? NetworkRoute.direct(_revision)
            : await _routeForTier(
                kind,
                destination,
                resolveHost: resolveHost,
                cancelSignal: cancelSignal,
              );
      } on Object catch (error, stackTrace) {
        lastError = error;
        lastStack = stackTrace;
        if (_isCancellation(error, cancelSignal)) {
          Error.throwWithStackTrace(error, stackTrace);
        }
        _onTierUnavailable(destination, kind, preferredKind);
        continue;
      }
      if (route == null) {
        _onTierUnavailable(destination, kind, preferredKind);
        continue;
      }
      if (!attemptedKeys.add(route.key)) {
        attemptedKinds.add(kind);
        continue;
      }
      attemptedKinds.add(kind);

      if (cancelSignal?.isCancelled ?? false) {
        throw const NetworkFailureException(NetworkFailureKind.cancelled);
      }
      if (remember) _rememberRoute(host, route, purpose: destination.purpose);
      return route;
    }
    if (lastError != null) {
      Error.throwWithStackTrace(lastError, lastStack ?? StackTrace.current);
    }
    throw const NetworkFailureException(NetworkFailureKind.connect);
  }

  bool _isPixivImage(PixivDestination destination) =>
      _isPixivImageHost(destination.purpose, destination.canonicalHost);

  Future<NetworkRoute> _selectImageRoute({
    required PixivDestination destination,
    required NetworkCancelSignal? cancelSignal,
    required Set<String> attemptedKeys,
    required Set<NetworkRouteKind> attemptedKinds,
    required Future<ResolvedHost> Function() resolveHost,
    required bool explore,
    required ImageRoutePin? pin,
    required ImageRouteTrack? track,
  }) async {
    final pinned = pin?.route;
    final away = pinned == null ? pin?.away : null;
    final avoid = track?.avoid ?? const <String>{};
    final candidates = await _imageCandidates(destination, cancelSignal);
    var order = pinned != null
        ? [if (candidates.containsKey(pinned)) pinned]
        : (_ctl('image_scores_order', {
                    'candidates': candidates.keys.toList(growable: false),
                    'background': explore,
                    'nowMs': _ms(),
                  })!
                  as List)
              .cast<String>();
    bool servesRanges(String c) =>
        _ctl('image_scores_serves_ranges', {'candidate': c})! as bool;
    if (pin != null && pin.resuming && pinned == null) {
      order = [
        ...order.where(servesRanges),
        ...order.where((c) => !servesRanges(c)),
      ];
    }
    if (away != null) {
      order = [
        ...order.where((c) => c != away && servesRanges(c)),
        if (candidates.containsKey(away)) away,
      ];
    }
    for (final candidate in order) {
      if (avoid.contains(candidate)) continue;
      if (attemptedKeys.add('candidate:$candidate')) {
        track?.sent.add(candidate);
        return candidates[candidate]!;
      }
    }
    if (avoid.isNotEmpty) throw const NoOtherImageRoute();
    final only = pinned ?? away;
    Object? lastError;
    StackTrace? lastStack;
    for (final kind in const [
      NetworkRouteKind.dohRealSni,
      NetworkRouteKind.direct,
    ]) {
      if (only != null && only != kind.name) continue;
      if (!attemptedKinds.add(kind)) continue;
      try {
        final route = kind == NetworkRouteKind.direct
            ? NetworkRoute.direct(_revision)
            : await _routeForTier(
                kind,
                destination,
                resolveHost: resolveHost,
                cancelSignal: cancelSignal,
              );
        if (route != null && attemptedKeys.add(route.key)) {
          track?.sent.add(kind.name);
          return route;
        }
      } on Object catch (error, stackTrace) {
        if (_isCancellation(error, cancelSignal)) {
          Error.throwWithStackTrace(error, stackTrace);
        }
        lastError = error;
        lastStack = stackTrace;
      }
    }
    if (lastError != null) {
      Error.throwWithStackTrace(lastError, lastStack ?? StackTrace.current);
    }
    throw const NetworkFailureException(NetworkFailureKind.connect);
  }

  Future<Map<String, NetworkRoute>> _imageCandidates(
    PixivDestination destination,
    NetworkCancelSignal? cancelSignal,
  ) async {
    final candidates = <String, NetworkRoute>{};
    final ech = await _lookupEchConfig(cancelSignal: cancelSignal);
    if (ech != null && ech.echConfig.isNotEmpty) {
      final fronts = _discovery.frontsAfter(
        ech.frontAddresses.where(isPublicNetworkAddress),
      );
      for (final front in fronts) {
        candidates[echCandidate(front)] = NetworkRoute.ech(
          _revision,
          front,
          ech.echConfig,
          dnsSource: DnsSource.doh,
          ttl: ech.ttl,
        );
      }
    }
    if (bootstrapNoSniEnabled) {
      final origin = await _originRoute(destination.canonicalHost);
      candidates[_candidateKeyFor(origin.kind, origin.address)!] = origin;
    }
    _ctl('set_image_candidate_keys', {
      'keys': candidates.keys.toList(growable: false),
    });
    return candidates;
  }

  Future<List<InternetAddress>?> imageFrontsNamed() async {
    _checkUsable();
    if (_mode == NetworkMode.directOnly) return null;
    final ech = await _lookupEchConfig(cancelSignal: null);
    if (ech == null || ech.echConfig.isEmpty) return null;
    return ech.frontAddresses
        .where(isPublicNetworkAddress)
        .take(ImageRouteDiscovery.maxNamedFronts)
        .toList(growable: false);
  }

  Future<List<InternetAddress>?> resolveImageOrigins() async {
    _checkUsable();
    if (_mode == NetworkMode.directOnly) return null;
    final resolved = await resolve(
      registry.require(
        Uri.https('i.pximg.net', '/'),
        PixivDestinationPurpose.image,
      ),
    );
    return resolved.dnsSource == DnsSource.doh ? resolved.addresses : null;
  }

  Future<T> throughImageOrigin<T>(
    InternetAddress address,
    Future<T> Function(http.Client client) use,
  ) async {
    _checkUsable();
    if (!bootstrapNoSniEnabled ||
        _mode == NetworkMode.directOnly ||
        !isPublicNetworkAddress(address)) {
      throw const NoImageFront();
    }
    return _withScopedImageClient(
      NetworkRoute.bootstrapNoSni(_revision, address),
      use,
    );
  }

  Future<T> throughImageFront<T>(
    InternetAddress front,
    Future<T> Function(http.Client client) use,
  ) async {
    _checkUsable();
    if (_mode == NetworkMode.directOnly || !isPublicNetworkAddress(front)) {
      throw const NoImageFront();
    }
    final ech = await _lookupEchConfig(cancelSignal: null);
    if (ech == null || ech.echConfig.isEmpty) throw const NoImageFront();
    return _withScopedImageClient(
      NetworkRoute.ech(
        _revision,
        front,
        ech.echConfig,
        dnsSource: DnsSource.doh,
        ttl: ech.ttl,
      ),
      use,
    );
  }

  Future<T> _withScopedImageClient<T>(
    NetworkRoute route,
    Future<T> Function(http.Client client) use,
  ) async {
    final rhttpReady = RhttpGate.ready;
    if (rhttpReady != null) await rhttpReady;
    final client = _clientFactory(
      route,
      'i.pximg.net',
      PixivDestinationPurpose.image,
    );
    try {
      return await use(client);
    } finally {
      client.close();
    }
  }

  Future<NetworkRoute> _originRoute(String host) async {
    await _ensureProvenOriginsLoaded();
    final first = await fastRouteStore?.addressFor(host);
    return routeFromJson(
      _ctl('origin_route', {
            'host': host,
            'preferredFirst': first?.address,
            'nowMs': _ms(),
          })!
          as Map<String, Object?>,
    );
  }

  Future<(bool, T?)> _raceColdTiers<T>({
    required PixivDestination destination,
    required NetworkCancelSignal? cancelSignal,
    required FutureOr<T> Function(NetworkRoute route, Uri url) attempt,
    required Set<String> attemptedKeys,
    required Set<NetworkRouteKind> attemptedKinds,
    required Future<ResolvedHost> Function() resolveHost,
  }) async {
    final host = destination.canonicalHost;
    final now = clock();
    if (_mode == NetworkMode.directOnly ||
        rememberedRouteKind(host, now: now) != null ||
        rememberedGroupRouteKind(destination.purpose, host, now: now) != null) {
      return (false, null);
    }

    Future<NetworkRoute> selectNext() => _selectRoute(
      destination: destination,
      cancelSignal: cancelSignal,
      attemptedKeys: attemptedKeys,
      attemptedKinds: attemptedKinds,
      resolveHost: resolveHost,
      useMemory: false,
      remember: false,
    );

    final routeA = await selectNext();
    final sendA = _raceSend(destination, routeA, attempt, cancelSignal);
    final selectB = selectNext().then<NetworkRoute?>(
      (route) => route,
      onError: (Object _) => null,
    );
    final early = await Future.any<_RaceOutcome<T>?>([
      sendA,
      selectB.then((_) => null),
    ]);
    _RaceSuccess<T>? winner;
    if (early is _RaceSuccess<T>) {
      winner = early;
    } else {
      final routeB = await selectB;
      if (routeB == null) {
        winner = switch (await sendA) {
          final _RaceSuccess<T> success => success,
          _RaceFailure<T>(:final error, :final stackTrace) =>
            Error.throwWithStackTrace(error, stackTrace),
        };
      } else {
        winner = await _raceAgainst(
          destination,
          [sendA, _raceSend(destination, routeB, attempt, cancelSignal)],
          next: (wanted) => selectNext().then<_RaceOutcome<T>?>(
            (route) => wanted()
                ? _raceSend(destination, route, attempt, cancelSignal)
                : null,
            onError: (Object _) => null,
          ),
        );
      }
    }
    if (winner == null) return (false, null);
    if (cancelSignal?.isCancelled ?? false) {
      _discardRaceOutcome(destination, winner);
      throw const NetworkFailureException(NetworkFailureKind.cancelled);
    }
    _rememberRoute(host, winner.route, purpose: destination.purpose);
    return (true, winner.value);
  }

  Future<_RaceSuccess<T>?> _raceAgainst<T>(
    PixivDestination destination,
    List<Future<_RaceOutcome<T>>> sends, {
    required Future<_RaceOutcome<T>?> Function(bool Function() wanted) next,
  }) async {
    final host = destination.canonicalHost;
    final running = <Future<_RaceOutcome<T>?>>[...sends];
    final replacements = <Future<_RaceOutcome<T>?>>{};
    final failures = <_RaceFailure<T>>[];
    var tiersLeft = true;
    while (running.isNotEmpty) {
      final (send, outcome) = await Future.any([
        for (final send in running) send.then((outcome) => (send, outcome)),
      ]);
      running.remove(send);
      switch (outcome) {
        case null:
          tiersLeft = false;
        case final _RaceSuccess<T> success:
          tiersLeft = false;
          for (final loser in running) {
            unawaited(
              loser.then((late) {
                if (late != null) _discardRaceOutcome(destination, late);
              }),
            );
          }
          return success;
        case final _RaceFailure<T> failure:
          failures.add(failure);
          if (_retryEligible(true, failure.error, failure.route)) {
            if (tiersLeft) {
              final replacement = next(() => tiersLeft);
              replacements.add(replacement);
              running.add(replacement);
            }
          } else {
            tiersLeft = false;
            for (final dropped in [...running.where(replacements.contains)]) {
              running.remove(dropped);
              unawaited(
                dropped.then((late) {
                  if (late != null) _discardRaceOutcome(destination, late);
                }),
              );
            }
          }
      }
    }
    for (final f in failures) {
      _discardRaceOutcome(destination, f);
      _invalidateRouteMemory(host, f.route, purpose: destination.purpose);
    }
    for (final f in failures) {
      if (!_retryEligible(true, f.error, f.route)) {
        Error.throwWithStackTrace(f.error, f.stackTrace);
      }
    }
    return null;
  }

  Future<_RaceOutcome<T>> _raceSend<T>(
    PixivDestination destination,
    NetworkRoute route,
    FutureOr<T> Function(NetworkRoute route, Uri url) attempt,
    NetworkCancelSignal? cancelSignal,
  ) async {
    final timer = Stopwatch()..start();
    try {
      if (cancelSignal?.isCancelled ?? false) {
        throw const NetworkFailureException(NetworkFailureKind.cancelled);
      }
      return _RaceSuccess<T>(
        route,
        await attempt(route, destination.uri),
        timer.elapsed,
      );
    } on Object catch (error, stackTrace) {
      return _RaceFailure<T>(route, error, stackTrace, timer.elapsed);
    }
  }

  void _discardRaceOutcome(
    PixivDestination destination,
    _RaceOutcome<Object?> outcome,
  ) {
    switch (outcome) {
      case _RaceSuccess(value: final http.StreamedResponse value):
        value.stream.listen(null).cancel().ignore();
      case _RaceSuccess():
        break;
      case _RaceFailure(:final route, :final error, :final latency):
        policyRecord(destination, route, error, latency);
        _invalidateRouteMemory(
          destination.canonicalHost,
          route,
          purpose: destination.purpose,
        );
    }
  }

  Future<T> _sendOnRoute<T>(
    PixivDestination destination,
    NetworkRoute route,
    FutureOr<T> Function(NetworkRoute route, Uri url) attempt,
    NetworkCancelSignal? cancelSignal,
  ) async {
    if (cancelSignal?.isCancelled ?? false) {
      throw const NetworkFailureException(NetworkFailureKind.cancelled);
    }
    final result = await attempt(route, destination.uri);
    _rememberRoute(
      destination.canonicalHost,
      route,
      purpose: destination.purpose,
    );
    _learnFastRoute(destination.canonicalHost, route);
    return result;
  }

  void _learnFastRoute(String host, NetworkRoute route) {
    final address = route.address;
    if (address == null ||
        route.kind != NetworkRouteKind.bootstrapNoSni ||
        fastRouteStore == null) {
      return;
    }
    unawaited(
      fastRouteStore!
          .remember(host, address)
          .catchError((Object error) => log('fast route for $host: $error')),
    );
  }

  void _rememberRoute(
    String host,
    NetworkRoute route, {
    required PixivDestinationPurpose purpose,
  }) => _flushEffectsList(
    _ctl('remember_route', {
          'host': host,
          'route': routeToJson(route),
          'purpose': purpose.name,
          'nowMs': _ms(),
        })!
        as List,
  );

  void _invalidateRouteMemory(
    String host,
    NetworkRoute route, {
    required PixivDestinationPurpose purpose,
  }) => _ctl('invalidate_route', {
    'host': host,
    'route': routeToJson(route),
    'purpose': purpose.name,
  });

  void _onTierUnavailable(
    PixivDestination destination,
    NetworkRouteKind kind,
    NetworkRouteKind? preferredKind,
  ) {
    if (preferredKind == kind) {
      _ctl('invalidate_group_preference', {
        'purpose': destination.purpose.name,
        'kind': kind.name,
        'host': destination.canonicalHost,
      });
    }
  }

  bool _isCancellation(Object error, NetworkCancelSignal? signal) =>
      signal?.isCancelled == true ||
      TransportFailureClassifier.classify(error).kind ==
          NetworkFailureKind.cancelled;

  Future<NetworkRoute?> _routeForTier(
    NetworkRouteKind kind,
    PixivDestination destination, {
    required Future<ResolvedHost> Function() resolveHost,
    required NetworkCancelSignal? cancelSignal,
  }) async {
    switch (kind) {
      case NetworkRouteKind.ech:
        final ech = await _lookupEchConfig(cancelSignal: cancelSignal);
        if (ech == null || ech.echConfig.isEmpty) return null;
        final frontAddress =
            ech.frontAddresses.where(isPublicNetworkAddress).firstOrNull ??
            await _resolveFrontHost(cancelSignal: cancelSignal);
        return frontAddress == null
            ? null
            : NetworkRoute.ech(
                _revision,
                frontAddress,
                ech.echConfig,
                dnsSource: DnsSource.doh,
                ttl: ech.ttl,
              );
      case NetworkRouteKind.dohRealSni:
        final resolved = await resolveHost();
        return NetworkRoute.secureDns(
          _revision,
          resolved.addresses.first,
          dnsSource: resolved.dnsSource,
          ttl: resolved.ttl,
        );
      case NetworkRouteKind.noSni:
        final resolved = await resolveHost();
        return NetworkRoute.noSni(
          _revision,
          resolved.addresses.first,
          dnsSource: resolved.dnsSource,
          ttl: resolved.ttl,
        );
      case NetworkRouteKind.bootstrapNoSni || NetworkRouteKind.direct:
        throw StateError('${kind.name} is not a fallback tier');
    }
  }

  Future<EchConfigResult?> _lookupEchConfig({
    required NetworkCancelSignal? cancelSignal,
  }) async {
    if (_resolver is! EchConfigResolver) return null;
    try {
      return await (_resolver as EchConfigResolver).lookupEchConfig(
        echFrontHost,
        revision: _revision,
        cancelSignal: cancelSignal,
      );
    } on Object catch (error, stackTrace) {
      if (_isCancellation(error, cancelSignal)) {
        Error.throwWithStackTrace(error, stackTrace);
      }
      return null;
    }
  }

  Future<InternetAddress?> _resolveFrontHost({
    required NetworkCancelSignal? cancelSignal,
  }) async {
    if (_resolver is! EchConfigResolver) return null;
    try {
      final resolved = await _resolver.resolve(
        echFrontHost,
        revision: _revision,
        cancelSignal: cancelSignal,
      );
      if (resolved.host != echFrontHost ||
          !_revisionMatches(resolved.revision)) {
        return null;
      }
      return resolved.addresses.where(isPublicNetworkAddress).firstOrNull;
    } on Object catch (error, stackTrace) {
      if (_isCancellation(error, cancelSignal)) {
        Error.throwWithStackTrace(error, stackTrace);
      }
      return null;
    }
  }
}

sealed class _RaceOutcome<T> {
  const _RaceOutcome(this.route, this.latency);
  final NetworkRoute route;
  final Duration latency;
}

class _RaceSuccess<T> extends _RaceOutcome<T> {
  const _RaceSuccess(super.route, this.value, super.latency);
  final T value;
}

class _RaceFailure<T> extends _RaceOutcome<T> {
  const _RaceFailure(super.route, this.error, this.stackTrace, super.latency);
  final Object error;
  final StackTrace stackTrace;
}
