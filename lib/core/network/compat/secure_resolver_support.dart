import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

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

native.NetworkRevisionDto revisionToDto(NetworkRevision rev) =>
    native.NetworkRevisionDto(
      value: rev.value,
      networkIdentity: rev.networkIdentity,
    );

NetworkRevision revisionFromDto(native.NetworkRevisionDto dto) =>
    NetworkRevision(dto.value, networkIdentity: dto.networkIdentity);

native.PolicyDnsSourceDto dnsSourceToDto(DnsSource v) =>
    native.PolicyDnsSourceDto.values[v.index];

DnsSource dnsSourceFromDto(native.PolicyDnsSourceDto v) =>
    DnsSource.values[v.index];

native.PolicyNetworkModeDto modeToDto(NetworkMode v) =>
    native.PolicyNetworkModeDto.values[v.index];

native.PolicyDestinationPurposeDto purposeToDto(PixivDestinationPurpose v) =>
    native.PolicyDestinationPurposeDto.values[v.index];

PixivDestinationPurpose purposeFromDto(native.PolicyDestinationPurposeDto v) =>
    PixivDestinationPurpose.values[v.index];

native.PolicyRouteKindDto routeKindToDto(NetworkRouteKind v) =>
    native.PolicyRouteKindDto.values[v.index];

NetworkRouteKind routeKindFromDto(native.PolicyRouteKindDto v) =>
    NetworkRouteKind.values[v.index];

native.PolicyFailureKindDto failureKindToDto(NetworkFailureKind v) =>
    native.PolicyFailureKindDto.values[v.index];

NetworkFailureKind failureKindFromDto(native.PolicyFailureKindDto v) =>
    NetworkFailureKind.values[v.index];

NetworkIpFamily ipFamilyFromDto(native.PolicyIpFamilyDto v) =>
    NetworkIpFamily.values[v.index];

native.NetworkRouteDto routeToDto(NetworkRoute route) => native.NetworkRouteDto(
  kind: routeKindToDto(route.kind),
  revision: revisionToDto(route.revision),
  address: route.address?.address,
  dnsSource: dnsSourceToDto(route.dnsSource),
  ttlMs: route.ttl?.inMilliseconds,
  echConfig: route.echConfig == null
      ? null
      : Uint8List.fromList(route.echConfig!),
);

NetworkRoute routeFromDto(native.NetworkRouteDto dto) =>
    NetworkRoute.remembered(
      revisionFromDto(dto.revision),
      routeKindFromDto(dto.kind),
      dto.address == null ? null : InternetAddress.tryParse(dto.address!),
      dnsSource: dnsSourceFromDto(dto.dnsSource),
      ttl: dto.ttlMs == null ? null : Duration(milliseconds: dto.ttlMs!),
      echConfig: dto.echConfig,
    );

Object mapPolicyFfiError(
  native.PolicyFfiError error, {
  PixivDestinationPurpose purpose = PixivDestinationPurpose.appApi,
}) => switch (error.kind) {
  native.PolicyErrorKindDto.disposed ||
  native.PolicyErrorKindDto.staleRevision ||
  native.PolicyErrorKindDto.mismatch => StateError(error.message),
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
