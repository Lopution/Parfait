import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:parfait/core/network/compat/network_contracts.dart';
import 'package:parfait/core/network/compat/secure_resolver.dart';

// Shared by the network & image-source compatibility tests.
class FakeClient extends http.BaseClient {
  FakeClient({this.failure, this.statusCode = 200, this.body = '{}'});

  final Object? failure;

  /// The status of every answer from here on.
  int statusCode;
  final String body;
  final requests = <http.BaseRequest>[];
  var closed = false;

  @override
  void close() {
    closed = true;
    super.close();
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final failure = this.failure;
    if (failure != null) throw failure;
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(body)),
      statusCode,
      request: request,
    );
  }
}

/// Answers every lookup with [addresses] from [source]; no addresses is a
/// failed lookup.
class FakeResolver implements SecureResolver {
  FakeResolver(this.addresses, {this.answered, this.source = DnsSource.system});

  final List<InternetAddress> addresses;
  final DnsSource source;
  var calls = 0;

  /// Each lookup answers once this completes; a DoH endpoint that cannot
  /// connect never does.
  final Future<void>? answered;

  @override
  Future<ResolvedHost> resolve(
    String host, {
    required NetworkRevision revision,
    NetworkCancelSignal? cancelSignal,
  }) async {
    calls++;
    await answered;
    if (addresses.isEmpty) {
      throw const SecureResolutionException('fake lookup failed');
    }
    return ResolvedHost(
      host: host,
      addresses: addresses,
      dnsSource: source,
      revision: revision,
      ttl: const Duration(seconds: 30),
    );
  }

  @override
  Future<void> dispose() async {}
}

/// Emits [bytes] of body then stalls forever — a mid-body connection stall.
class StallClient extends http.BaseClient {
  StallClient([this.bytes = 1, this.error]);

  final int bytes;

  /// Sent after the bytes, without ending the body.
  final Object? error;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return http.StreamedResponse(
      Stream<List<int>>.multi((controller) {
        controller.add(List.filled(bytes, 1));
        if (error case final error?) controller.addError(error);
      }),
      200,
      request: request,
    );
  }
}

/// Delays the inner send so race tests can pick the winner deterministically.
class DelayedClient extends http.BaseClient {
  DelayedClient(this.inner, this.delay);

  final http.Client inner;
  final Duration delay;

  final requests = <http.BaseRequest>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    await Future<void>.delayed(delay);
    return inner.send(request);
  }
}

final apiUri = Uri.parse(
  'https://app-api.pixiv.net/v1/illust/recommended?offset=0',
);

FakeClient refusedClient([String message = 'Connection refused']) =>
    FakeClient(failure: SocketException(message));

FakeResolver hostResolver(
  String address, {
  Future<void>? answered,
  DnsSource source = DnsSource.system,
}) => FakeResolver(
  [InternetAddress(address)],
  answered: answered,
  source: source,
);
