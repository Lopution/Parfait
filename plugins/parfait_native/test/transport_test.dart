import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:parfait_native/parfait_native.dart';
import 'package:parfait_native/src/rust/api/transport.dart';

final class _FakeTransportClient implements ParfaitTransportClient {
  _FakeTransportClient({this.bytesHandler, this.streamHandler});

  final Future<TransportResponse> Function(
    String method,
    String url,
    Map<String, String> headers,
    Uint8List? body,
    TransportCancelToken? cancelToken,
  )?
  bytesHandler;
  final Future<TransportStreamResponse> Function(
    String method,
    String url,
    Map<String, String> headers,
    Uint8List? body,
    TransportCancelToken? cancelToken,
  )?
  streamHandler;

  bool disposed = false;
  bool cancelledRunning = false;

  @override
  bool get isDisposed => disposed;

  @override
  Future<TransportResponse> requestBytes({
    required String method,
    required String url,
    Map<String, String> headers = const {},
    Uint8List? body,
    TransportCancelToken? cancelToken,
  }) => bytesHandler!(method, url, headers, body, cancelToken);

  @override
  Future<TransportStreamResponse> requestStream({
    required String method,
    required String url,
    Map<String, String> headers = const {},
    Uint8List? body,
    TransportCancelToken? cancelToken,
  }) => streamHandler!(method, url, headers, body, cancelToken);

  @override
  void dispose({bool cancelRunningRequests = true}) {
    disposed = true;
    cancelledRunning = cancelRunningRequests;
  }
}

void main() {
  group('TransportClientConfig', () {
    test('enforces verification, no-redirects, and ECH/timeout validation', () {
      const base = TransportClientConfig();
      expect(base.verifyCertificates, isTrue);
      expect(base.followRedirects, isFalse);

      final dto = TransportClientConfig(
        httpVersion: TransportHttpVersion.http1Only,
        tlsMode: TransportTlsMode.noSni,
        dnsOverrides: const {
          'i.pximg.net': ['210.140.139.129'],
        },
        timeouts: const TransportTimeoutConfig(
          connectTimeout: Duration(seconds: 4),
        ),
      ).toDto();
      expect(dto.httpVersion, TransportHttpVersionDto.http1Only);
      expect(dto.tlsMode, TransportTlsModeDto.noSni);
      expect(dto.echConfigList, isNull);
      expect(dto.dnsOverrides.single.host, 'i.pximg.net');
      expect(dto.connectTimeoutMs, 4000);
      expect(dto.timeoutMs, isNull);

      expect(
        () => const TransportClientConfig(
          tlsMode: TransportTlsMode.ech,
        ).toDto(),
        throwsArgumentError,
      );
      expect(
        () => const TransportClientConfig(
          timeouts: TransportTimeoutConfig(
            connectTimeout: Duration(milliseconds: -1),
          ),
        ).toDto(),
        throwsArgumentError,
      );
    });
  });

  group('ParfaitHttpClient', () {
    test(
      'buffered mode folds duplicate headers and computes contentLength',
      () async {
        final client = ParfaitHttpClient.of(
          _FakeTransportClient(
            bytesHandler: (method, url, headers, body, _) async {
              expect(method, 'POST');
              expect(url, 'https://app-api.pixiv.net/v1/test');
              expect(headers['x-test'], '1');
              expect(body, Uint8List.fromList([1, 2, 3]));
              return TransportResponse(
                statusCode: 200,
                headers: const [
                  ('Content-Type', 'application/json'),
                  ('Set-Cookie', 'a=1'),
                  ('Set-Cookie', 'b=2'),
                ],
                body: Uint8List.fromList('{"ok":true}'.codeUnits),
              );
            },
          ),
          buffered: true,
        );

        final resp = await client.post(
          Uri.parse('https://app-api.pixiv.net/v1/test'),
          headers: const {'x-test': '1'},
          body: const [1, 2, 3],
        );
        expect(resp.statusCode, 200);
        expect(resp.body, '{"ok":true}');
        expect(resp.contentLength, 11);
        expect(resp.headers['set-cookie'], 'a=1, b=2');
        client.close();
      },
    );

    test(
      'wraps structured TransportException and maps cancel to RequestAbortedException',
      () async {
        final abort = Completer<void>();
        TransportCancelToken? observed;
        final client = ParfaitHttpClient.of(
          _FakeTransportClient(
            bytesHandler: (_, _, _, _, token) async {
              observed = token;
              throw const TransportInvalidCertificateException('bad cert');
            },
          ),
          buffered: true,
        );

        await expectLater(
          client.send(
            http.AbortableRequest(
              'GET',
              Uri.parse('https://app-api.pixiv.net/v1/x'),
              abortTrigger: abort.future,
            ),
          ),
          throwsA(
            isA<TransportWrappedClientException>().having(
              (e) => e.transportException,
              'transportException',
              isA<TransportInvalidCertificateException>(),
            ),
          ),
        );
        expect(observed, isNotNull);

        final cancelClient = ParfaitHttpClient.of(
          _FakeTransportClient(
            streamHandler: (_, _, _, _, _) async => TransportStreamResponse(
              statusCode: 200,
              headers: const [],
              body: Stream<Uint8List>.error(const TransportCancelException()),
            ),
          ),
        );
        final streamed = await cancelClient.send(
          http.Request('GET', Uri.parse('https://i.pximg.net/a.jpg')),
        );
        await expectLater(
          streamed.stream.drain<void>(),
          throwsA(isA<TransportWrappedRequestAbortedException>()),
        );
      },
    );
  });

  test('transportExceptionFromKind maps every DTO kind cleanly', () {
    expect(
      transportExceptionFromKind(TransportErrorKindDto.invalidCertificate, 'm'),
      isA<TransportInvalidCertificateException>(),
    );
    expect(
      transportExceptionFromKind(TransportErrorKindDto.timeout, 'm'),
      isA<TransportTimeoutException>(),
    );
    expect(
      transportExceptionFromKind(TransportErrorKindDto.cancel, 'm'),
      isA<TransportCancelException>(),
    );
    expect(
      transportExceptionFromKind(TransportErrorKindDto.connection, 'm'),
      isA<TransportConnectionException>(),
    );
    expect(
      transportExceptionFromKind(TransportErrorKindDto.protocol, 'm'),
      isA<TransportProtocolException>(),
    );
    expect(
      transportExceptionFromKind(TransportErrorKindDto.clientDisposed, 'm'),
      isA<TransportClientDisposedException>(),
    );
    expect(
      transportExceptionFromKind(TransportErrorKindDto.other, 'm'),
      isA<TransportUnknownException>(),
    );
  });

  test('ParfaitPixivBridge.decodePairs and ParfaitPolicyHttp.foldHeaders', () {
    expect(
      ParfaitPixivBridge.decodePairs([
        ['X-Client-Time', '2026-01-01T00:00:00+00:00'],
        ['X-Client-Hash', 'deadbeef'],
        ['ignored'],
      ]),
      {
        'X-Client-Time': '2026-01-01T00:00:00+00:00',
        'X-Client-Hash': 'deadbeef',
      },
    );
    expect(
      ParfaitPolicyHttp.foldHeaders(const [
        TransportHeaderDto(name: 'Set-Cookie', value: 'a=1'),
        TransportHeaderDto(name: 'set-cookie', value: 'b=2'),
        TransportHeaderDto(name: 'Retry-After', value: '7'),
      ]),
      {'set-cookie': 'a=1, b=2', 'retry-after': '7'},
    );
  });
}
