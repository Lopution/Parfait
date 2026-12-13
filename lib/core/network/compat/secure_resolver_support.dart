import 'dart:async';
import 'dart:io';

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

  @override
  List<NetworkDiagnosticEvent> get events {
    final raw =
        (native.ParfaitPolicyHttp.control(_policy, 'diagnostics_events')!
                as List)
            .cast<Map<String, Object?>>();
    return List.unmodifiable([
      for (final e in raw)
        NetworkDiagnosticEvent(
          host: e['host']! as String,
          purpose: PixivDestinationPurpose.values.byName(
            e['purpose']! as String,
          ),
          route: NetworkRouteKind.values.byName(e['route']! as String),
          ipFamily: NetworkIpFamily.values.byName(e['ipFamily']! as String),
          dnsSource: DnsSource.values.byName(e['dnsSource']! as String),
          failure: NetworkFailureKind.values.byName(e['failure']! as String),
          latency: Duration(milliseconds: (e['latencyMs']! as num).toInt()),
          revision: NetworkRevision(
            (e['revisionValue']! as num).toInt(),
            networkIdentity: e['networkIdentity']! as String,
          ),
          capability: e['capability']! as String,
        ),
    ]);
  }

  @override
  void clear() =>
      native.ParfaitPolicyHttp.control(_policy, 'diagnostics_clear');
}
