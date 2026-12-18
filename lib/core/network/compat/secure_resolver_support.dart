import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:parfait_native/parfait_native.dart' as native;

import '../local_network_address.dart';
import 'network_contracts.dart';

Future<T> raceResolverCancellation<T>(
  Future<T> operation,
  NetworkCancelSignal? cancelSignal,
) {
  if (cancelSignal == null) return operation;
  return Future.any<T>([
    operation,
    cancelSignal.whenCancel.then<T>(
      (_) => throw const NetworkFailureException(NetworkFailureKind.cancelled),
    ),
  ]);
}

void validateDnsName(String host) {
  if (host.isEmpty ||
      host.endsWith('.') ||
      host != host.toLowerCase() ||
      host.codeUnits.any((value) => value > 0x7f) ||
      InternetAddress.tryParse(host) != null) {
    throw const SecureResolutionException('unsafe DNS name');
  }
}

bool isPublicNetworkAddress(InternetAddress address) =>
    native.netIsPublicNetworkIp(rawBytes: address.rawAddress);

({native.NativeCancelToken token, void Function() release}) bindNativeCancel(
  NetworkCancelSignal? cancelSignal,
) => native.ParfaitPolicyHttp.bindCancel(
  isCancelled: cancelSignal?.isCancelled ?? false,
  whenCancel: cancelSignal?.whenCancel,
);

DnsSource dnsSourceFromDto(native.PolicyDnsSourceDto dto) =>
    DnsSource.values.byName(dto.name);

native.PolicyDestinationPurposeDto purposeToDto(PixivDestinationPurpose v) =>
    switch (v) {
      PixivDestinationPurpose.appApi =>
        native.PolicyDestinationPurposeDto.appApi,
      PixivDestinationPurpose.oauth => native.PolicyDestinationPurposeDto.oAuth,
      PixivDestinationPurpose.accountsWeb =>
        native.PolicyDestinationPurposeDto.accountsWeb,
      PixivDestinationPurpose.pixivWeb =>
        native.PolicyDestinationPurposeDto.pixivWeb,
      PixivDestinationPurpose.image => native.PolicyDestinationPurposeDto.image,
    };

NetworkFailureKind failureKindFromDto(native.PolicyFailureKindDto dto) =>
    NetworkFailureKind.values.byName(dto.name);

Map<String, Object?> routeToJson(NetworkRoute route) => {
  'kind': route.kind.name,
  'revisionValue': route.revision.value,
  'networkIdentity': route.revision.networkIdentity,
  'address': route.address?.address,
  'dnsSource': route.dnsSource.name,
  'ttlMs': route.ttl?.inMilliseconds,
  'echConfig': route.echConfig,
};

NetworkRoute routeFromJson(Map<String, Object?> raw) => NetworkRoute.remembered(
  NetworkRevision(
    (raw['revisionValue']! as num).toInt(),
    networkIdentity: raw['networkIdentity']! as String,
  ),
  NetworkRouteKind.values.byName(raw['kind']! as String),
  raw['address'] is String
      ? InternetAddress.tryParse(raw['address']! as String)
      : null,
  dnsSource: DnsSource.values.byName(raw['dnsSource']! as String),
  ttl: raw['ttlMs'] is num
      ? Duration(milliseconds: (raw['ttlMs']! as num).toInt())
      : null,
  echConfig: (raw['echConfig'] as List?)?.cast<int>(),
);

Object mapPolicyFfiError(
  native.PolicyFfiError error, {
  PixivDestinationPurpose purpose = PixivDestinationPurpose.appApi,
}) => switch (error.kind) {
  native.PolicyErrorKindDto.disposed ||
  native.PolicyErrorKindDto.staleRevision => StateError(error.message),
  native.PolicyErrorKindDto.destinationNotAllowed => PixivDestinationException(
    purpose,
  ),
  native.PolicyErrorKindDto.localNetworkBlocked => LocalNetworkBlocked(
    error.host ?? '',
  ),
  native.PolicyErrorKindDto.noOtherImageRoute => const NoOtherImageRoute(),
  native.PolicyErrorKindDto.noImageFront => const NoImageFront(),
  native.PolicyErrorKindDto.redirect => NetworkRedirectException(
    error.statusCode ?? 302,
  ),
  native.PolicyErrorKindDto.invalidRoute => ArgumentError(error.message),
  native.PolicyErrorKindDto.continuedFetchMismatch => ContinuedFetchMismatch(
    error.message,
  ),
  native.PolicyErrorKindDto.cancelled => const NetworkFailureException(
    NetworkFailureKind.cancelled,
  ),
  native.PolicyErrorKindDto.timeout => TimeoutException(error.message),
  native.PolicyErrorKindDto.invalidName ||
  native.PolicyErrorKindDto.invalidEndpoint ||
  native.PolicyErrorKindDto.resolution => SecureResolutionException(
    error.message,
  ),
  native.PolicyErrorKindDto.transport => NetworkFailureException(
    failureKindFromDto(
      error.failureKind ?? native.PolicyFailureKindDto.unknown,
    ),
  ),
};

final class NativeNetworkDiagnostics extends NetworkDiagnostics {
  NativeNetworkDiagnostics(this._policy);
  final native.NativeNetworkPolicy _policy;

  /// Reads diagnostic events encoded by `diagnostic_to_json` in
  /// `rust/crates/parfait-ffi/src/api/policy.rs`.
  ///
  /// Payload contract per entry:
  /// `{host: String, purpose: String, route: String, ipFamily: String,`
  /// `dnsSource: String, failure: String, latencyMs: num, revisionValue: num,`
  /// `networkIdentity: String, capability: String}`.
  /// Malformed entries are skipped instead of throwing out of diagnostics UI.
  @override
  List<NetworkDiagnosticEvent> get events {
    final decoded = native.ParfaitPolicyHttp.control(
      _policy,
      'diagnostics_events',
    );
    if (decoded is! List) return const [];
    final parsed = <NetworkDiagnosticEvent>[];
    for (final item in decoded) {
      if (item is! Map) continue;
      final event = _tryParseDiagnosticEvent(item);
      if (event != null) parsed.add(event);
    }
    return List.unmodifiable(parsed);
  }

  static NetworkDiagnosticEvent? _tryParseDiagnosticEvent(
    Map<Object?, Object?> e,
  ) {
    final host = e['host'];
    final purpose = e['purpose'];
    final route = e['route'];
    final ipFamily = e['ipFamily'];
    final dnsSource = e['dnsSource'];
    final failure = e['failure'];
    final latencyMs = e['latencyMs'];
    final revisionValue = e['revisionValue'];
    final networkIdentity = e['networkIdentity'];
    final capability = e['capability'];
    if (host is! String ||
        purpose is! String ||
        route is! String ||
        ipFamily is! String ||
        dnsSource is! String ||
        failure is! String ||
        latencyMs is! num ||
        revisionValue is! num ||
        networkIdentity is! String ||
        capability is! String) {
      return null;
    }
    try {
      return NetworkDiagnosticEvent(
        host: host,
        purpose: PixivDestinationPurpose.values.byName(purpose),
        route: NetworkRouteKind.values.byName(route),
        ipFamily: NetworkIpFamily.values.byName(ipFamily),
        dnsSource: DnsSource.values.byName(dnsSource),
        failure: NetworkFailureKind.values.byName(failure),
        latency: Duration(milliseconds: latencyMs.toInt()),
        revision: NetworkRevision(
          revisionValue.toInt(),
          networkIdentity: networkIdentity,
        ),
        capability: capability,
      );
    } on ArgumentError {
      return null;
    }
  }

  @override
  void clear() =>
      native.ParfaitPolicyHttp.control(_policy, 'diagnostics_clear');
}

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

/// Sends [request] through a dev/test transport override while honoring
/// [cancelSignal] (forwarding `abortTrigger`, racing cancellation, and draining
/// late responses so sockets never leak).
Future<http.StreamedResponse> sendViaOverrideWithCancel(
  Future<http.StreamedResponse> Function(http.BaseRequest) send,
  http.BaseRequest request,
  NetworkCancelSignal? cancelSignal,
) {
  if (cancelSignal == null) return send(request);
  final effective = switch (request) {
    http.Request() when request is! http.Abortable =>
      http.AbortableRequest(
          request.method,
          request.url,
          abortTrigger: cancelSignal.whenCancel,
        )
        ..headers.addAll(request.headers)
        ..followRedirects = request.followRedirects
        ..maxRedirects = request.maxRedirects
        ..persistentConnection = request.persistentConnection
        ..bodyBytes = request.bodyBytes,
    _ => request,
  };
  final completer = Completer<http.StreamedResponse>();
  void completeCancelled() {
    if (!completer.isCompleted) {
      completer.completeError(
        const NetworkFailureException(NetworkFailureKind.cancelled),
      );
    }
  }

  unawaited(
    cancelSignal.whenCancel.then<void>(
      (_) => completeCancelled(),
      onError: (_, _) => completeCancelled(),
    ),
  );
  unawaited(
    send(effective).then<void>(
      (response) {
        if (!completer.isCompleted) {
          completer.complete(response);
        } else {
          unawaited(response.stream.drain<void>().catchError((Object _) {}));
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
    ),
  );
  return completer.future;
}

/// Wraps [source] so mid-stream cancellation via [cancelSignal] cancels the
/// upstream subscription and reports a cancelled [NetworkFailureException].
http.ByteStream cancellableByteStream(
  http.ByteStream source,
  NetworkCancelSignal cancelSignal,
) {
  if (cancelSignal.isCancelled) {
    unawaited(source.drain<void>().catchError((Object _) {}));
    return http.ByteStream(
      Stream<List<int>>.error(
        const NetworkFailureException(NetworkFailureKind.cancelled),
      ),
    );
  }
  late final StreamController<List<int>> controller;
  controller = StreamController<List<int>>(
    onListen: () {
      if (cancelSignal.isCancelled) {
        unawaited(source.drain<void>().catchError((Object _) {}));
        controller.addError(
          const NetworkFailureException(NetworkFailureKind.cancelled),
        );
        unawaited(controller.close());
        return;
      }
      var finished = false;
      final sub = source.listen(
        controller.add,
        onError: (Object error, StackTrace stackTrace) {
          if (finished) return;
          finished = true;
          controller.addError(
            cancelSignal.isCancelled
                ? const NetworkFailureException(NetworkFailureKind.cancelled)
                : error,
            stackTrace,
          );
          unawaited(controller.close());
        },
        onDone: () {
          if (finished) return;
          finished = true;
          unawaited(controller.close());
        },
      );
      controller
        ..onPause = sub.pause
        ..onResume = sub.resume
        ..onCancel = () {
          finished = true;
          return sub.cancel();
        };
      unawaited(
        cancelSignal.whenCancel.then<void>(
          (_) {
            if (finished) return;
            finished = true;
            unawaited(sub.cancel());
            if (!controller.isClosed) {
              controller.addError(
                const NetworkFailureException(NetworkFailureKind.cancelled),
              );
              unawaited(controller.close());
            }
          },
          onError: (_, _) {
            if (finished) return;
            finished = true;
            unawaited(sub.cancel());
            if (!controller.isClosed) {
              controller.addError(
                const NetworkFailureException(NetworkFailureKind.cancelled),
              );
              unawaited(controller.close());
            }
          },
        ),
      );
    },
  );
  return http.ByteStream(controller.stream);
}

/// Adapts an override [http.StreamedResponse] into a
/// [native.PolicyContinuedFetchResponse] for dev loopback / test harnesses.
native.PolicyContinuedFetchResponse wrapOverrideContinuedResponse(
  http.StreamedResponse response, {
  required Uri finalUrl,
  required int resumeOffset,
}) {
  final total =
      response.statusCode == 206 &&
          resumeOffset > 0 &&
          response.contentLength != null
      ? resumeOffset + response.contentLength!
      : response.contentLength;
  return native.PolicyContinuedFetchResponse(
    statusCode: response.statusCode,
    headers: response.headers,
    contentLength: total,
    resumed: resumeOffset > 0 && response.statusCode == 206,
    finalUrl: finalUrl,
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
