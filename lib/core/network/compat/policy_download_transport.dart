import '../../download/download_transport.dart';
import '../../download/pixiv_download_transport.dart';
import '../../settings/image_mirror.dart';
import '../pixiv_client_identity.dart';
import 'network_contracts.dart';
import 'network_policy.dart';

/// Streaming Pixiv media transport backed by the same network policy as API,
/// OAuth and image-cache requests. Redirects remain manual and are validated
/// by [HttpDownloadTransport] at every hop. The underlying client is the
/// policy-owned rhttp client for each route and canonical host, so the
/// download exit shares the exact same decision and pool identity as the
/// API/image exits.
class PolicyDownloadTransport
    implements
        DownloadTransport,
        RoutedDownloadTransport,
        DisposableDownloadTransport {
  PolicyDownloadTransport({
    required this.policy,
    this.imageMirror = ImageMirror.direct,
    ImageMirror Function()? readImageMirror,
  }) : _readImageMirror = readImageMirror;

  static const _maxCachedTransports = 32;

  final NetworkAccessPolicy policy;

  /// Downloads follow the same image-source mirror as on-screen loading.
  final ImageMirror imageMirror;
  final ImageMirror Function()? _readImageMirror;
  final Map<String, HttpDownloadTransport> _transports = {};

  ImageMirror get _activeMirror => _readImageMirror?.call() ?? imageMirror;

  @override
  Future<DownloadResponse> open(
    Uri url, {
    required Map<String, String> headers,
    required DownloadCancelToken cancelToken,
  }) => _open(url, headers, cancelToken, null);

  @override
  Future<DownloadResponse> openOn(
    Uri url, {
    required Map<String, String> headers,
    required DownloadCancelToken cancelToken,
    required ImageRoutePin pin,
  }) => _open(url, headers, cancelToken, pin);

  Future<DownloadResponse> _open(
    Uri url,
    Map<String, String> headers,
    DownloadCancelToken cancelToken,
    ImageRoutePin? pin,
  ) async {
    final mirror = _activeMirror;
    final destination = policy.registry.require(
      mirror.rewrite(url),
      PixivDestinationPurpose.image,
    );
    return policy.runLadder<DownloadResponse>(
      destination: destination,
      cancelSignal: cancelToken,
      // A download is a streamed GET with no body; a repeat is safe. The
      // ladder itself enforces eligibility (transport failures only).
      canReplay: true,
      pin: pin,
      attempt: (route, routeUrl) async {
        try {
          return await _transportFor(
            route,
            destination.canonicalHost,
            mirror,
          ).open(routeUrl, headers: headers, cancelToken: cancelToken);
        } on DownloadTransportException catch (error, stackTrace) {
          // The ladder classifies what attempt throws; the transitive
          // cause carries the real transport error (e.g. SocketException).
          // When it is fallback-eligible, drive the ladder with the cause
          // (same observable network class downstream); otherwise keep the
          // original wrapper so cancellation/HTTP semantics stay intact.
          final cause = error.cause;
          if (cause != null &&
              TransportFailureClassifier.isFallbackEligible(cause)) {
            Error.throwWithStackTrace(cause, stackTrace);
          }
          rethrow;
        }
      },
    );
  }

  HttpDownloadTransport _transportFor(
    NetworkRoute route,
    String canonicalHost,
    ImageMirror mirror,
  ) {
    // Reuse the policy-owned rhttp client.  Its identity includes the
    // canonical host, route and purpose, so DNS overrides/ECH settings can
    // never leak between i.pximg.net and s.pximg.net.
    final client = policy.clientFor(
      PixivDestinationPurpose.image,
      route,
      canonicalHost,
    );
    final mirrorKey = mirror.extraHosts.isEmpty
        ? '-'
        : mirror.extraHosts.join(',');
    final key =
        '$canonicalHost|${route.key}|${PixivDestinationPurpose.image.name}|$mirrorKey';
    final existing = _transports.remove(key);
    if (existing != null && identical(existing.httpClient, client)) {
      return _transports[key] = existing;
    }
    final created = HttpDownloadTransport(
      httpClient: client,
      // The active mirror's hosts are legal redirect/download targets
      // alongside the canonical pximg pair.
      allowedHosts: {
        ...PixivClientIdentity.downloadHosts,
        ...mirror.extraHosts,
      },
      requireHttps: true,
    );
    _transports[key] = created;
    while (_transports.length > _maxCachedTransports) {
      _transports.remove(_transports.keys.first);
    }
    return created;
  }

  @override
  Future<void> dispose() async {
    final transports = _transports.values.toList(growable: false);
    _transports.clear();
    for (final transport in transports) {
      await transport.dispose();
    }
  }
}
