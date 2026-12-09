@Tags(['socket'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:parfait_native/parfait_native.dart';

void main() {
  late HttpServer server;
  late Uri baseUri;
  Completer<void>? streamGate;

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUri = Uri.parse('http://127.0.0.1:${server.port}');
    server.listen((request) async {
      switch (request.uri.path) {
        case '/gzip':
          final payload = gzip.encode(utf8.encode('{"ok":true,"mode":"gzip"}'));
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.set(HttpHeaders.contentTypeHeader, 'application/json')
            ..headers.set(HttpHeaders.contentEncodingHeader, 'gzip')
            ..headers.set(HttpHeaders.contentLengthHeader, payload.length)
            ..headers.set(
              'x-saw-ae',
              request.headers.value(HttpHeaders.acceptEncodingHeader) ?? '',
            )
            ..add(payload);
          await request.response.close();
        case '/redirect':
          request.response
            ..statusCode = HttpStatus.found
            ..headers.set(HttpHeaders.locationHeader, '/gzip');
          await request.response.close();
        case '/echo':
          final body = await request.fold<List<int>>(
            <int>[],
            (acc, chunk) => acc..addAll(chunk),
          );
          request.response
            ..statusCode = HttpStatus.created
            ..add(body);
          await request.response.close();
        case '/stream':
          request.response
            ..statusCode = HttpStatus.ok
            ..bufferOutput = false;
          request.response.add(utf8.encode('part-1:'));
          await request.response.flush();
          await streamGate?.future;
          request.response.add(utf8.encode('part-2'));
          await request.response.close();
        default:
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
      }
    });
  });

  tearDownAll(() => server.close(force: true));

  test(
    'buffered ParfaitHttpClient handles gzip, POST echo, and 302 no-redirect over FFI',
    () async {
      final client = ParfaitHttpClient.createSync(
        config: const TransportClientConfig(
          httpVersion: TransportHttpVersion.http1Only,
          timeouts: TransportTimeoutConfig(
            connectTimeout: Duration(seconds: 3),
            timeout: Duration(seconds: 5),
          ),
        ),
        buffered: true,
      );
      addTearDown(client.close);

      final gz = await client.get(baseUri.resolve('/gzip'));
      expect(gz.statusCode, 200);
      expect(gz.headers['x-saw-ae'], contains('gzip'));
      expect(gz.headers.containsKey('content-encoding'), isFalse);
      expect(gz.body, '{"ok":true,"mode":"gzip"}');

      final echoed = await client.post(
        baseUri.resolve('/echo'),
        body: 'hello-parfait-net',
      );
      expect(echoed.statusCode, 201);
      expect(echoed.body, 'hello-parfait-net');

      final redir = await client.get(baseUri.resolve('/redirect'));
      expect(redir.statusCode, 302);
      expect(redir.headers['location'], '/gzip');
    },
  );

  test(
    'streaming ParfaitHttpClient delivers chunks and cancels cleanly mid-stream',
    () async {
      final client = ParfaitHttpClient.createSync(
        config: const TransportClientConfig(
          httpVersion: TransportHttpVersion.http1Only,
        ),
      );
      addTearDown(client.close);

      streamGate = Completer<void>();
      final streamed = await client.send(
        http.Request('GET', baseUri.resolve('/stream')),
      );
      expect(streamed.statusCode, 200);
      final chunks = <String>[];
      final done = Completer<void>();
      final sub = streamed.stream.listen((bytes) {
        chunks.add(utf8.decode(bytes));
        if (chunks.length == 1) streamGate!.complete();
      }, onDone: done.complete);
      await done.future;
      await sub.cancel();
      expect(chunks.join(), 'part-1:part-2');

      // Mid-stream abort must complete promptly without leaking errors (NET-18).
      streamGate = Completer<void>();
      final abort = Completer<void>();
      final abortedResp = await client.send(
        http.AbortableRequest(
          'GET',
          baseUri.resolve('/stream'),
          abortTrigger: abort.future,
        ),
      );
      final firstChunk = Completer<void>();
      final sawError = Completer<Object>();
      final abortSub = abortedResp.stream.listen(
        (_) {
          if (!firstChunk.isCompleted) firstChunk.complete();
        },
        onError: (Object error) {
          if (!sawError.isCompleted) sawError.complete(error);
        },
      );
      await firstChunk.future;
      abort.complete();
      expect(
        await sawError.future.timeout(const Duration(seconds: 3)),
        isA<TransportWrappedRequestAbortedException>(),
      );
      await abortSub.cancel();
      streamGate!.complete();
    },
  );
}
