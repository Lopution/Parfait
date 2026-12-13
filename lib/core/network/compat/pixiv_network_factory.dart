import 'dart:async';

import 'package:http/http.dart' as http;

import '../../log.dart';
import 'network_contracts.dart';
import 'network_policy.dart';

/// An image GET that tells the policy how it may be routed; none of it
/// goes on the wire.
class ImageRequest extends http.Request with http.Abortable {
  ImageRequest(
    super.method,
    super.url, {
    this.abortTrigger,
    this.background = false,
    this.pin,
    this.track,
  });

  @override
  final Future<void>? abortTrigger;

  /// A prefetch: on pixiv's image hosts it may try a route candidate no
  /// recent load has tried, which a visible image never does.
  final bool background;

  /// Set for the ranges of one transfer, which stay on one route.
  final ImageRoutePin? pin;

  /// Set for a GET that may be sent once more over another route.
  final ImageRouteTrack? track;
}

/// A policy-aware `package:http` client backed by the single Rust
/// [NetworkAccessPolicy] transport pool (`NET-11`, `NET-12`).
class PixivPolicyHttpClient extends http.BaseClient {
  PixivPolicyHttpClient({
    required this.policy,
    required this.purpose,
    this.urlRewriter,
  });

  final NetworkAccessPolicy policy;
  final PixivDestinationPurpose purpose;

  /// Optional request-URL mapping applied before destination resolution
  /// (image-source mirroring). When it returns the same [Uri] instance the
  /// request is sent as-is; a different URL retargets the request so the
  /// route ladder, client pool and socket all key on the mirror host.
  final Uri Function(Uri url)? urlRewriter;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final targetUrl = urlRewriter?.call(request.url) ?? request.url;
    final destination = policy.registry.require(targetUrl, purpose);
    final retargeted = identical(targetUrl, request.url)
        ? request
        : _cloneWithUrl(request, targetUrl);
    retargeted.followRedirects = false;
    return policy.executeRequest(
      destination: destination,
      request: retargeted,
      cancelSignal: _RequestCancelSignal.from(request),
      background: request is ImageRequest && request.background,
      pin: request is ImageRequest ? request.pin : null,
      track: request is ImageRequest ? request.track : null,
    );
  }

  /// Re-targets [request] to [url]. Only [http.Request] is clonable; any
  /// other request type reaching this path with a *changed* URL is a
  /// wiring error (the image cache only ever sends plain Requests), so it
  /// fails loudly instead of silently fetching the un-mirrored host.
  static http.BaseRequest _cloneWithUrl(http.BaseRequest request, Uri url) {
    if (request is! http.Request) {
      if (request.url == url) return request;
      throw StateError(
        'cannot re-target ${request.runtimeType} to a rewritten URL',
      );
    }
    final headers = Map<String, String>.from(request.headers);
    final body = List<int>.from(request.bodyBytes);
    final abortTrigger = switch (request) {
      http.Abortable(:final abortTrigger) => abortTrigger,
      _ => null,
    };
    return http.AbortableRequest(
        request.method,
        url,
        abortTrigger: abortTrigger,
      )
      ..headers.addAll(headers)
      ..followRedirects = false
      ..maxRedirects = request.maxRedirects
      ..persistentConnection = request.persistentConnection
      ..bodyBytes = body;
  }
}

class _RequestCancelSignal implements NetworkCancelSignal {
  _RequestCancelSignal(Future<void> trigger) {
    unawaited(
      trigger.then<void>(
        (_) {
          _cancelled = true;
          if (!_completer.isCompleted) _completer.complete();
        },
        onError: (Object error, StackTrace stackTrace) {
          _cancelled = true;
          if (!_completer.isCompleted) _completer.complete();
        },
      ),
    );
  }

  final Completer<void> _completer = Completer<void>();
  bool _cancelled = false;

  @override
  bool get isCancelled => _cancelled;

  @override
  Future<void> get whenCancel => _completer.future;

  static _RequestCancelSignal? from(http.BaseRequest request) {
    final trigger = request is http.Abortable ? request.abortTrigger : null;
    return trigger == null ? null : _RequestCancelSignal(trigger);
  }
}

/// Shared app-scoped factory for API, OAuth, image and other strict Pixiv
/// HTTP consumers on the main isolate. The factory is the single place that
/// can create a policy client, making independent direct clients auditable.
class PixivNetworkFactory {
  /// [imageUrlRewriter] mirrors `i./s.pximg.net` URLs onto the selected
  /// image source before destination resolution; null/identity keeps the
  /// stock pximg path.
  PixivNetworkFactory(this.policy, {this.imageUrlRewriter});

  final NetworkAccessPolicy policy;
  final Uri Function(Uri url)? imageUrlRewriter;
  final Map<PixivDestinationPurpose, PixivPolicyHttpClient> _clients = {};
  Future<void>? _warmupFuture;

  PixivPolicyHttpClient client(PixivDestinationPurpose purpose) {
    return _clients.putIfAbsent(
      purpose,
      () => PixivPolicyHttpClient(
        policy: policy,
        purpose: purpose,
        urlRewriter: purpose == PixivDestinationPurpose.image
            ? imageUrlRewriter
            : null,
      ),
    );
  }

  PixivPolicyHttpClient get apiClient => client(PixivDestinationPurpose.appApi);
  PixivPolicyHttpClient get oauthClient =>
      client(PixivDestinationPurpose.oauth);

  /// Eagerly constructs the shared API/OAuth/image clients and seeds persisted
  /// route state. Best effort: a failure is logged and surfaced by callers.
  Future<void> warmUp() {
    return _warmupFuture ??= () async {
      try {
        client(PixivDestinationPurpose.appApi);
        client(PixivDestinationPurpose.oauth);
        client(PixivDestinationPurpose.image);
        await policy.warmUp();
      } on Object catch (error) {
        log('network warm-up failed: $error');
      }
    }();
  }
}
