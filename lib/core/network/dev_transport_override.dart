import 'dart:async';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:parfait_native/parfait_native.dart' as native;

import 'compat/network_contracts.dart';
import 'compat/network_policy.dart';
import 'compat/rhttp_client_factory.dart';
import 'native_runtime_gate.dart';

/// Active data source for the dev client (`Live` real Pixiv vs `Loopback`
/// local gateway). Production always keeps [DevDataSourceMode.live] with no
/// loopback origin.
enum DevDataSourceMode { live, loopback }

@immutable
class DevTransportConfig {
  const DevTransportConfig({
    this.mode = DevDataSourceMode.live,
    this.loopbackOrigin,
  });

  static const production = DevTransportConfig();

  final DevDataSourceMode mode;
  final Uri? loopbackOrigin;

  String? get activeLoopbackOriginString =>
      mode == DevDataSourceMode.loopback ? loopbackOrigin?.toString() : null;

  Uri? get activeLoopbackOrigin =>
      mode == DevDataSourceMode.loopback ? loopbackOrigin : null;

  @override
  bool operator ==(Object other) =>
      other is DevTransportConfig &&
      other.mode == mode &&
      other.loopbackOrigin == loopbackOrigin;

  @override
  int get hashCode => Object.hash(mode, loopbackOrigin);
}

class DevTransportNotifier extends Notifier<DevTransportConfig> {
  DevTransportNotifier([this._initial = DevTransportConfig.production]);

  final DevTransportConfig _initial;

  @override
  DevTransportConfig build() => _initial;

  void setConfig(DevTransportConfig next) {
    if (state == next) return;
    state = next;
  }

  void setMode(DevDataSourceMode mode, {Uri? loopbackOrigin}) {
    setConfig(
      DevTransportConfig(
        mode: mode,
        loopbackOrigin: loopbackOrigin ?? state.loopbackOrigin,
      ),
    );
  }
}

final devTransportProvider =
    NotifierProvider<DevTransportNotifier, DevTransportConfig>(
      DevTransportNotifier.new,
    );

typedef LoopbackInnerClientFactory =
    http.Client Function(PixivDestinationPurpose purpose, String canonicalHost);

/// [PolicyTransportOverride] forwarding canonical Pixiv HTTPS requests over
/// plain HTTP to the local dev loopback gateway [origin], preserving canonical
/// URLs and cache keys above [NetworkAccessPolicy].
class LoopbackPolicyTransport implements PolicyTransportOverride {
  LoopbackPolicyTransport(
    this.origin, {
    @visibleForTesting LoopbackInnerClientFactory? innerClientFactory,
  }) : _innerClientFactory = innerClientFactory;

  final Uri origin;
  final LoopbackInnerClientFactory? _innerClientFactory;
  http.Client? _bufferedClient;
  http.Client? _streamingClient;

  http.Client _clientFor(PixivDestination destination) {
    final isStreaming = destination.purpose == PixivDestinationPurpose.image;
    final existing = isStreaming ? _streamingClient : _bufferedClient;
    if (existing != null) return existing;
    final created = _createInnerClient(destination);
    if (isStreaming) {
      _streamingClient = created;
    } else {
      _bufferedClient = created;
    }
    return created;
  }

  http.Client _createInnerClient(PixivDestination destination) {
    final factory = _innerClientFactory;
    if (factory != null) {
      return factory(destination.purpose, destination.canonicalHost);
    }
    if (NativeRuntimeGate.ready != null &&
        native.ParfaitTransport.isLiveEnabled) {
      return native.ParfaitHttpClient.createSync(
        config: native.TransportClientConfig(
          httpVersion: RhttpClientFactory.httpVersionFor(destination.purpose),
          timeouts: RhttpClientFactory.timeoutsFor(
            NetworkRoute.direct(const NetworkRevision(0)),
            destinationHost: destination.canonicalHost,
            purpose: destination.purpose,
          ),
        ),
        buffered: destination.purpose != PixivDestinationPurpose.image,
      );
    }
    return IOClient(HttpClient()..idleTimeout = const Duration(seconds: 15));
  }

  Uri _rewriteUri(String canonicalHost, Uri raw) {
    final normalizedRaw = raw.path.startsWith('/') ? raw.path : '/${raw.path}';
    return Uri(
      scheme: origin.scheme,
      userInfo: origin.userInfo,
      host: origin.host,
      port: origin.hasPort ? origin.port : null,
      path: _joinBasePath(
        origin.path,
        '/__pixiv__/$canonicalHost$normalizedRaw',
      ),
      query: raw.hasQuery ? raw.query : null,
    );
  }

  static String _joinBasePath(String basePath, String rawPath) {
    final trimmedBase = basePath.endsWith('/')
        ? basePath.substring(0, basePath.length - 1)
        : basePath;
    final normalizedRaw = rawPath.startsWith('/') ? rawPath : '/$rawPath';
    return '$trimmedBase$normalizedRaw';
  }

  @override
  Future<http.StreamedResponse> send(
    PixivDestination destination,
    http.BaseRequest request,
  ) {
    final rewrittenUrl = _rewriteUri(destination.canonicalHost, request.url);
    final outbound = _cloneRequest(request, rewrittenUrl);
    outbound.headers['x-parfait-target-host'] = destination.canonicalHost;
    outbound.headers['x-parfait-purpose'] = destination.purpose.name;
    outbound.followRedirects = false;
    outbound.maxRedirects = request.maxRedirects;
    outbound.persistentConnection = request.persistentConnection;
    return _clientFor(destination).send(outbound);
  }

  static http.BaseRequest _cloneRequest(http.BaseRequest request, Uri target) {
    final abortTrigger = switch (request) {
      http.Abortable(:final abortTrigger) => abortTrigger,
      _ => null,
    };
    if (request is http.Request) {
      return http.AbortableRequest(
          request.method,
          target,
          abortTrigger: abortTrigger,
        )
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes;
    }
    if (request is http.MultipartRequest) {
      return http.MultipartRequest(request.method, target)
        ..headers.addAll(request.headers)
        ..fields.addAll(request.fields)
        ..files.addAll(request.files);
    }
    final cloned = http.AbortableStreamedRequest(
      request.method,
      target,
      abortTrigger: abortTrigger,
    )..headers.addAll(request.headers);
    if (request.contentLength != null) {
      cloned.contentLength = request.contentLength;
    }
    unawaited(() async {
      try {
        await for (final chunk in request.finalize()) {
          cloned.sink.add(chunk);
        }
      } on Object catch (error, stackTrace) {
        cloned.sink.addError(error, stackTrace);
      } finally {
        try {
          await cloned.sink.close();
        } on Object {
          // Sink may already be closed when the request was aborted.
        }
      }
    }());
    return cloned;
  }

  @override
  void close() {
    _bufferedClient?.close();
    _streamingClient?.close();
    _bufferedClient = null;
    _streamingClient = null;
  }
}
