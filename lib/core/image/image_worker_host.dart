import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:meta/meta.dart';
import 'package:http/http.dart' as http;
import 'package:parfait_native/parfait_native.dart';
import 'package:parfait_native/rhttp_compat.dart';

import '../network/compat/front_discovery.dart';
import '../network/compat/network_contracts.dart';
import '../network/compat/network_policy.dart';
import '../network/compat/origin_refresh.dart';
import '../network/compat/pixiv_network_factory.dart';
import '../network/compat/secure_resolver.dart';
import '../network/compat/continued_fetch.dart';
import '../network/dev_transport_override.dart';
import '../network/pixiv_headers.dart';
import '../settings/image_mirror.dart';
import 'disk_image_cache.dart';
import 'hedged_image_fetch.dart';
import 'image_fetch_scheduler.dart';
import 'image_worker_protocol.dart';
import 'lane_permit_gate.dart';
import 'worker_route_memory.dart';

/// A non-200 image response. The worker reports the status with its own
/// type and the client maps it onto `FetchFailure.statusCode`.
class ImageHttpStatus implements Exception {
  const ImageHttpStatus(this.statusCode, this.url);

  final int statusCode;
  final String url;

  @override
  String toString() => 'HTTP $statusCode for $url';
}

/// When a watched transfer's progress is worth a message: the first bytes
/// at once, then each further tenth of a known total, at most every
/// [interval]. Without a total only the first report goes out — the ring
/// can show no more than "loading" then. One instance per transfer.
class ImageProgressThrottle {
  ImageProgressThrottle({
    DateTime Function()? clock,
    this.interval = defaultInterval,
  }) : _clock = clock ?? DateTime.now;

  static const defaultInterval = Duration(milliseconds: 100);

  /// Reports per transfer at most: one per tenth (the screen reader reads
  /// the ring in tens).
  static const steps = 10;

  final DateTime Function() _clock;
  final Duration interval;
  DateTime? _lastAt;
  var _lastStep = 0;

  bool shouldReport(int received, int? total) {
    final now = _clock();
    final lastAt = _lastAt;
    final step = total == null || total <= 0 ? 0 : received * steps ~/ total;
    if (lastAt != null &&
        (step <= _lastStep || now.difference(lastAt) < interval)) {
      return false;
    }
    _lastAt = now;
    _lastStep = step;
    return true;
  }
}

/// Isolate entry point. Spawned with a map:
/// `{sendPort, config, cacheDir}`.
@pragma('vm:entry-point')
Future<void> imageWorkerEntry(Map<String, Object?> args) async {
  final sendPort = args['sendPort'] as SendPort;
  try {
    await ParfaitNative.init();
  } on Object catch (error) {
    sendPort.send(encodeWorkerEvent(InitErrorEvent('$error')));
    return;
  }
  final host = ImageWorkerHost(
    mainSendPort: sendPort,
    config: ImageWorkerConfig.fromJson((args['config'] as Map).cast()),
    cacheDir: args['cacheDir'] as String,
  );
  await host.run();
}

/// The orchestrator inside the image-worker isolate.
///
/// Owns, in order: the rhttp transport (initialized *inside* this isolate —
/// FRB runtimes are per-isolate), the [DiskImageCache], a
/// [NetworkAccessPolicy] rebuilt from the [ImageWorkerConfig] snapshot so
/// the ladder/DoH/ECH/mirror behavior matches the main isolate's, the
/// [PixivPolicyHttpClient] for the image purpose, and the
/// [ImageFetchScheduler] that all image traffic passes through.
///
/// The class is isolate-agnostic — it speaks to the main isolate through a
/// raw [SendPort] — so tests drive it directly without `Isolate.spawn`.
/// [transportInit] and [fetchClient] are the test seams at the transport
/// boundary: production defaults to `Rhttp.init` plus the real policy
/// client, and a test supplies a loopback `http.Client` and a no-op init.
class ImageWorkerHost {
  ImageWorkerHost({
    required this.mainSendPort,
    required this.config,
    required this.cacheDir,
    Future<void> Function()? transportInit,
    http.Client Function()? fetchClient,
    @visibleForTesting NetworkClientFactory? clientFactory,
    DateTime Function()? clock,
  }) : _transportInit = transportInit ?? Rhttp.init,
       _fetchClient = fetchClient,
       _clientFactory = clientFactory,
       _clock = clock ?? DateTime.now;

  final SendPort mainSendPort;
  ImageWorkerConfig config;
  final String cacheDir;
  final Future<void> Function() _transportInit;
  final http.Client Function()? _fetchClient;

  /// The policy's transport per route, in place of rhttp.
  final NetworkClientFactory? _clientFactory;
  final DateTime Function() _clock;

  final _inbox = ReceivePort();
  late final WorkerRouteMemoryState _routeMemoryState;
  late final WorkerFastRouteMemory _fastRoutes;
  late final WorkerRouteKindMemory _routeKinds;
  late final WorkerImageRouteScoreMemory _routeScores;
  late final DiskImageCache _cache;
  late final ImageFetchScheduler<(File, int)> _scheduler;

  /// Requests between arrival and their scheduler submit (the disk lookup).
  final _lookingUp = <int>{};

  /// URLs whose download progress the main isolate shows.
  final _watched = <String>{};

  /// Path marker of full-size originals, the only images continued from
  /// their received byte (others are hedged).
  static const _originalPath = '/img-original/';

  /// Stalled visible images sent once more over another route.
  final _hedgeBudget = HedgeBudget(limit: ImageStall.hedges);

  /// Continued transfers still running; [close] ends them.
  final _continuedFetches = <ContinuedFetch>{};

  NetworkAccessPolicy? _policy;

  /// Front discovery on the current policy's networks, and the daily
  /// origin refresh.
  FrontDiscovery? _discovery;
  OriginRefresh? _originRefresh;

  /// The last thumbnail loaded from pixiv's image hosts, and when: front
  /// discovery's probe image while it is likely in Cloudflare's cache.
  (Uri, DateTime)? _lastThumbnail;
  static const _thumbnailFresh = Duration(hours: 1);

  /// Bumped when the policy is rebuilt or moves to a new network identity:
  /// either closes the route pools that requests in flight are using.
  var _network = 0;
  http.Client? _imageClient;
  ImageMirror _mirror = ImageMirror.direct;
  Set<String> _allowlist = const {};
  var _closed = false;

  void _send(WorkerEvent event) => mainSendPort.send(encodeWorkerEvent(event));

  /// Listens for downstream messages, initializes, then announces readiness
  /// (or the init error) on the main port.
  Future<void> run() async {
    _inbox.listen(_handle);
    try {
      await _transportInit();
      _cache = DiskImageCache.openDeferred(Directory(cacheDir), clock: _clock);
      _routeMemoryState = _buildMemory(config);
      _applyConfig(config, initial: true);
      _scheduler = ImageFetchScheduler<(File, int)>(
        execute: _fetch,
        abortable: _isOriginal,
      );
      _send(ReadyEvent(_inbox.sendPort));
      unawaited(_cache.finishScan());
    } on Object catch (error) {
      // Explicit failure: the main isolate must see init fail, not wait
      // for a worker that never answers.
      _send(InitErrorEvent('$error'));
    }
  }

  /// Errors stop here: an uncaught one would kill the isolate and every
  /// image with it. They go upstream to the crash log instead — a config
  /// that failed to apply leaves the previous one in force, loudly.
  void _handle(Object? raw) {
    try {
      switch (decodeWorkerMessage(raw)) {
        case FetchMessage(:final request):
          unawaited(_serve(request));
        case CancelMessage(:final id):
          if (!_lookingUp.remove(id)) _scheduler.cancel(id);
        case PromoteMessage(:final url):
          _scheduler.promoteUrl(url);
        case WatchMessage(:final url, :final watching):
          watching ? _watched.add(url) : _watched.remove(url);
        case ConfigMessage(:final config):
          _applyConfig(config);
        case LookupMessage(:final id, :final url):
          unawaited(_lookup(id, url));
        case DiscardMessage(:final url):
          // The index drops it at once; a fetch after this one misses.
          unawaited(_cache.remove(url));
        case RoutesMessage(:final id):
          final routes = _policy?.effectiveRouteSnapshot() ?? const {};
          _send(
            RoutesEvent(id, {
              for (final MapEntry(:key, :value) in routes.entries)
                key: value.name,
            }, images: _policy?.imageRouteStandings() ?? const []),
          );
        case StatusMessage(:final id):
          unawaited(_sendStatus(id));
      }
    } on Object catch (error, stack) {
      _send(WorkerErrorEvent('$error', '$stack'));
    }
  }

  Future<void> _sendStatus(int id) async {
    await _cache.scanComplete;
    if (_closed) return;
    _send(
      StatusEvent(
        id,
        ImageWorkerStatus(
          inFlight: _scheduler.inFlight,
          queued: _scheduler.queued,
          diskEntries: _cache.entryCount,
          diskBytes: _cache.totalBytes,
          diskMaxBytes: _cache.maxBytes,
        ),
      ),
    );
  }

  /// Answers whether [url] is on disk; never fetches it.
  Future<void> _lookup(int id, String url) async {
    try {
      final entry = await _cache.lookupEntry(url, awaitMtime: false);
      _send(CachedEvent(id, entry?.$1.path));
    } on Object catch (error, stack) {
      // An unreadable cache is a miss to the caller, and a crash-log line.
      _send(CachedEvent(id, null));
      _send(WorkerErrorEvent('lookup $url: $error', '$stack'));
    }
  }

  /// A disk hit answers at once; only a miss queues for a lane permit, so
  /// cached images never wait behind network transfers.
  Future<void> _serve(FetchRequest request) async {
    _lookingUp.add(request.id);
    try {
      final cached = await _cache.lookupEntry(request.url, awaitMtime: false);
      // Cancelled during the lookup: a miss must not queue for nobody.
      if (!_lookingUp.remove(request.id)) return;
      final (file, bytes) =
          cached ??
          await _scheduler.submit(
            request.id,
            request.url,
            priority: request.priority,
          );
      _send(ResultEvent(request.id, file.path, bytes));
    } on Object catch (error) {
      _lookingUp.remove(request.id);
      _reportFailure(request.id, error);
    }
  }

  WorkerRouteMemoryState _buildMemory(ImageWorkerConfig config) {
    final state = WorkerRouteMemoryState(
      learnedFastRoutes: config.learnedFastRoutes,
      routeKinds: config.routeKinds,
      origins: config.provenOrigins,
    );
    _fastRoutes = WorkerFastRouteMemory(
      state,
      onFastRouteLearned: (host, address) =>
          _send(FastRouteLearnedEvent(host, address)),
      onOriginsProven: (origins) => _send(OriginsProvenEvent(origins)),
    );
    _routeKinds = WorkerRouteKindMemory(
      state,
      onRouteKindLearned: (identity, group, kind) =>
          _send(RouteKindLearnedEvent(identity, group, kind)),
    );
    _routeScores = WorkerImageRouteScoreMemory(
      onSample: (identity, sample) {
        _send(ImageRouteSampleEvent(identity, sample));
        _discovery?.noteSample(identity, sample);
        _originRefresh?.noteSample(identity, sample);
      },
      onRanges: (identity, candidate, served) =>
          _send(ImageRouteRangesEvent(identity, candidate, served: served)),
      onDiscovery: (identity, discovery) =>
          _send(RouteDiscoveryEvent(identity, discovery)),
    );
    return state;
  }

  /// Rebuilds whichever layer the changed config fields affect:
  ///
  /// - `networkIdentity` → `advanceNetworkRevision` on the live policy plus
  ///   a route-kind reseed (the new identity may have its own remembered
  ///   kinds); learned fast routes survive — they are bootstrap addresses,
  ///   not per-network. The image route scores of every config are
  ///   current, and seed the board of a new policy or a new network.
  /// - resolver/policy inputs (mode, DoH endpoints, ECH host, allowlist)
  ///   → full policy rebuild, same as a provider rebuild on the main side.
  /// - `imageSource`/`autoWinnerHost` → mirror + client rewrite only; the
  ///   auto allowlist is the constant candidate set, so a winner flip is a
  ///   pure URL-rewrite change.
  void _applyConfig(ImageWorkerConfig next, {bool initial = false}) {
    final previous = config;
    config = next;
    _routeScores.reseed(
      next.networkIdentity,
      next.routeScores,
      next.routeDiscovery,
    );
    _routeMemoryState.reseedOrigins(next.provenOrigins);
    _mirror = next.imageSource == 'auto'
        ? ImageMirror.auto(next.autoWinnerHost)
        : ImageMirror.of(next.imageSource);
    final allowlist = ImageMirror.of(next.imageSource).extraHosts;
    final policyInputsChanged =
        next.mode != previous.mode ||
        next.echFrontHost != previous.echFrontHost ||
        next.bootstrapNoSniEnabled != previous.bootstrapNoSniEnabled ||
        next.devLoopbackOrigin != previous.devLoopbackOrigin ||
        !_listEquals(next.dohEndpoints, previous.dohEndpoints) ||
        !_setEquals(
          next.localNetworkBlockedHosts,
          previous.localNetworkBlockedHosts,
        ) ||
        !_setEquals(allowlist, _allowlist);
    if (initial || policyInputsChanged) {
      unawaited(_policy?.dispose());
      _discovery?.close();
      _originRefresh?.close();
      _allowlist = allowlist;
      final policy = _policy = _buildPolicy(next, allowlist);
      policy.onImageHostExhausted = (host) => _send(RouteExhaustedEvent(host));
      bool idle() => _scheduler.foregroundQueued == 0;
      _discovery = FrontDiscovery(policy, idle: idle, image: _probeImage);
      _originRefresh = OriginRefresh(policy, idle: idle, image: _probeImage);
      _network++;
    } else if (next.networkIdentity != previous.networkIdentity) {
      final prevValue = _policy!.revision.value;
      final nextRev =
          previous.networkIdentity == 'initial' &&
              next.networkIdentity != 'none' &&
              prevValue == 0
          ? _policy!.bindInitialNetworkIdentity(next.networkIdentity)
          : _policy!.advanceNetworkRevision(
              networkIdentity: next.networkIdentity,
            );
      if (nextRev.value != prevValue) _network++;
      _routeMemoryState.reseed(
        learnedFastRoutes: next.learnedFastRoutes,
        routeKinds: next.routeKinds,
      );
    }
    _seedEchFromConfig(_policy!, next);
    _imageClient =
        _fetchClient?.call() ??
        PixivPolicyHttpClient(
          policy: _policy!,
          purpose: PixivDestinationPurpose.image,
          urlRewriter: _mirror.rewrite,
        );
  }

  void _seedEchFromConfig(NetworkAccessPolicy policy, ImageWorkerConfig cfg) {
    final seed = cfg.echSeed;
    if (seed == null) return;
    final bytes = (seed['echConfig'] as List?)?.cast<int>();
    final ttlMs = seed['ttlMs'] as int?;
    final addrs = (seed['frontAddresses'] as List?)?.cast<String>() ?? const [];
    if (bytes == null || bytes.isEmpty || ttlMs == null || ttlMs <= 0) return;
    final parsed = [for (final raw in addrs) ?InternetAddress.tryParse(raw)];
    policy.seedEchConfig(
      cfg.echFrontHost,
      EchConfigResult(
        echConfig: bytes,
        ttl: Duration(milliseconds: ttlMs),
        frontAddresses: parsed,
      ),
    );
  }

  NetworkAccessPolicy _buildPolicy(
    ImageWorkerConfig config,
    Set<String> allowlist,
  ) {
    final loopback = config.devLoopbackOrigin;
    final loopbackUri = loopback == null || loopback.isEmpty
        ? null
        : Uri.tryParse(loopback);
    return NetworkAccessPolicy(
      registry: PixivDestinationRegistry(extraImageHosts: allowlist),
      mode: loopbackUri != null
          ? NetworkMode.directOnly
          : NetworkMode.values.byName(config.mode),
      revision: NetworkRevision(0, networkIdentity: config.networkIdentity),
      echFrontHost: config.echFrontHost,
      bootstrapNoSniEnabled: config.bootstrapNoSniEnabled,
      localNetworkBlockedHosts: loopbackUri != null
          ? const {}
          : config.localNetworkBlockedHosts,
      fastRouteStore: loopbackUri != null ? null : _fastRoutes,
      routeKindStore: loopbackUri != null ? null : _routeKinds,
      imageRouteScoreStore: loopbackUri != null ? null : _routeScores,
      dohEndpoints: loopbackUri != null ? const [] : config.dohEndpoints,
      clientFactory:
          _clientFactory ??
          (loopbackUri == null
              ? null
              : loopbackNetworkClientFactory(loopbackUri)),
    );
  }

  Uri _probeImage() {
    final (url, at) = _lastThumbnail ?? (FrontDiscovery.fallbackImage, null);
    return at != null && _clock().difference(at) < _thumbnailFresh
        ? url
        : FrontDiscovery.fallbackImage;
  }

  /// Originals are the transfers stopped once nobody wants them: several
  /// megabytes each, while a thumbnail is done in a moment and a restart
  /// would cost it a new connection.
  static bool _isOriginal(String url) =>
      Uri.parse(url).path.contains(_originalPath);

  /// The admitted-flight body: [_download], sent once more when the
  /// network changed under it. The change closed the pools it was using,
  /// a failure the visible image should not spend a retry on; whatever
  /// the second attempt meets surfaces. Called by the scheduler only after
  /// the fetch holds its lane permit.
  Future<(File, int)> _fetch(String url, ImageFlight flight) async {
    final network = _network;
    try {
      return await _download(url, flight, background: flight.background);
    } on ImageHttpStatus {
      rethrow;
    } on Object {
      if (flight.isCancelled || network == _network) rethrow;
      return _download(url, flight, background: flight.background);
    }
  }

  /// One policy GET (a stalled one perhaps twice; an original: continued
  /// from its received byte when it stalls), then an atomic commit into the cache. The [flight]'s cancel
  /// ends every request of the transfer, and the partial file is deleted.
  /// A [background] transfer is a prefetch.
  Future<(File, int)> _download(
    String url,
    ImageFlight flight, {
    required bool background,
  }) async {
    // A flight for the URL may have committed between this request's own
    // lookup and its submit; the re-check is a stat, the miss a download.
    final cached = await _cache.lookup(url);
    if (cached != null) {
      return (cached, await cached.length());
    }
    final uri = Uri.parse(url);
    if (!_isOriginal(url)) {
      return HedgedImageFetch<(File, int)>(
        flight: flight,
        budget: _hedgeBudget,
        send: (track, abort, {required hedge}) => _request(
          uri,
          abort: abort,
          background: background && !hedge,
          track: track,
        ),
        statusError: (statusCode) => ImageHttpStatus(statusCode, url),
        store: (body, length) async {
          final file = await _cache.store(url, body, expectedLength: length);
          if (uri.host == FrontDiscovery.imageHost) {
            _lastThumbnail = (uri, _clock());
          }
          return (file, length ?? await file.length());
        },
        progress: _progressOf(url),
      ).run();
    }
    final (body, continued) = await _openContinued(
      uri,
      flight,
      background: background,
    );
    if (continued != null) _continuedFetches.add(continued);
    try {
      final file = await _cache.store(
        url,
        _reportingProgress(url, body.stream, body.length),
        expectedLength: body.length,
      );
      return (file, body.length ?? await file.length());
    } finally {
      _continuedFetches.remove(continued);
    }
  }

  /// An original file, asked from byte 0 as a range: a sized 206 is
  /// continued from its received byte when it stalls, on the route of the
  /// first request unless it moves away ([ContinuedFetch]). A 200 (`Range`
  /// ignored) is the whole file, read as it comes; anything else fails like
  /// any image.
  Future<(_Body, ContinuedFetch?)> _openContinued(
    Uri uri,
    NetworkCancelSignal cancel, {
    required bool background,
  }) async {
    final pin = ImageRoutePin();
    final first = await _request(
      uri,
      from: 0,
      abort: cancel.whenCancel,
      background: background,
      pin: pin,
    );
    final range = parseContentRange(first.headers['content-range']);
    final total = range?.total;
    if (first.statusCode != 206 ||
        range == null ||
        range.start != 0 ||
        total == null) {
      return (await _wholeBody(first, uri), null);
    }
    final continued = ContinuedFetch(
      open: (start, {ifRange, required cancel, required elsewhere}) async =>
          RangeResponse.fromHttp(
            await _request(
              uri,
              from: start,
              ifRange: ifRange,
              abort: cancel.whenCancel,
              background: background,
              pin: elsewhere ? ImageRoutePin.awayFrom(pin) : pin,
            ),
          ),
    );
    final body = continued.continueFrom(
      RangeResponse.fromHttp(first),
      cancel: cancel,
    );
    return ((stream: body, length: total), continued);
  }

  Future<http.StreamedResponse> _request(
    Uri uri, {
    int? from,
    String? ifRange,
    required Future<void> abort,
    required bool background,
    ImageRoutePin? pin,
    ImageRouteTrack? track,
  }) {
    final request = ImageRequest(
      'GET',
      uri,
      abortTrigger: abort,
      background: background,
      pin: pin,
      track: track,
    )..headers.addAll(PixivHeaders.image());
    if (from != null) request.headers['range'] = 'bytes=$from-';
    if (ifRange != null) request.headers['if-range'] = ifRange;
    return _imageClient!.send(request);
  }

  /// [response]'s body when it is the whole file; any other status fails
  /// the fetch with it.
  static Future<_Body> _wholeBody(
    http.StreamedResponse response,
    Uri uri,
  ) async {
    if (response.statusCode != 200) {
      await response.stream.drain<void>();
      throw ImageHttpStatus(response.statusCode, '$uri');
    }
    return (stream: response.stream, length: response.contentLength);
  }

  /// [body] with throttled progress reports while [url] is watched.
  Stream<List<int>> _reportingProgress(
    String url,
    Stream<List<int>> body,
    int? total,
  ) {
    final report = _progressOf(url);
    var received = 0;
    return body.map((chunk) {
      received += chunk.length;
      report(received, total);
      return chunk;
    });
  }

  /// Throttled reports of one transfer of [url] while it is watched. The
  /// watch is read per report, so a ring that appears mid-transfer starts
  /// reporting with the next bytes.
  void Function(int received, int? total) _progressOf(String url) {
    final throttle = ImageProgressThrottle(clock: _clock);
    return (received, total) {
      if (_watched.contains(url) && throttle.shouldReport(received, total)) {
        _send(ProgressEvent(url, received, total));
      }
    };
  }

  void _reportFailure(int id, Object error) {
    if (_closed) return;
    switch (error) {
      case ImageFetchDropped():
        return; // caller left on its own — nothing to report
      case ImageHttpStatus(:final statusCode):
        _send(FailureEvent(id, '$error', statusCode: statusCode));
      default:
        _send(FailureEvent(id, '$error'));
    }
  }

  // Tests drive the host in-process and tear it down through close().
  // ignore: unreachable_from_main
  Future<void> close() async {
    _closed = true;
    _inbox.close();
    _discovery?.close();
    _originRefresh?.close();
    for (final continued in List.of(_continuedFetches)) {
      continued.close();
    }
    await _policy?.dispose();
  }
}

/// A response body and its length, when the server declared one.
typedef _Body = ({Stream<List<int>> stream, int? length});

bool _listEquals<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _setEquals<T>(Set<T> a, Set<T> b) =>
    a.length == b.length && a.containsAll(b);
