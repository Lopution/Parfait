import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parfait/core/network/pixiv_http_client.dart';
import 'package:parfait/core/reverse_image/image_input.dart';
import 'package:parfait/core/reverse_image/reverse_image_provider.dart';
import 'package:parfait/core/reverse_image/sauce_nao_provider.dart';
import 'helpers/image_headers.dart';
import 'helpers/waits.dart';

typedef _Code = ReverseImageProviderFailureCode;

void main() {
  late OwnedReverseImageInput input;

  setUp(() async {
    final dir = testTempDir('sauce-nao-');
    final file = File('${dir.path}/image.png')
      ..writeAsBytesSync(pngHeader(64, 64));
    input = await OwnedReverseImageInput.open(
      path: file.path,
      source: ReverseImageInputSource.picker,
      mimeType: 'image/png',
      delete: (_) async {},
    );
    addTearDown(input.dispose);
  });

  Future<ReverseImageSearchOutcome> answer(
    http.Response response, {
    CancelToken? cancelToken,
  }) => SauceNaoWebViewProvider(
    client: MockClient((_) async => response),
  ).search(input, cancelToken: cancelToken);

  test(
    'posts a multipart file and returns a service-rendered html result',
    () async {
      http.Request? captured;
      final provider = SauceNaoWebViewProvider(
        client: MockClient((request) async {
          captured = request;
          return http.Response(
            '<html><body>results</body></html>',
            200,
            headers: const {'content-type': 'text/html; charset=utf-8'},
          );
        }),
      );

      final outcome = await provider.search(input);

      expect(captured!.method, 'POST');
      expect(captured!.url.toString(), SauceNaoWebViewProvider.defaultEndpoint);
      expect(
        captured!.headers['content-type'],
        contains('multipart/form-data'),
      );
      final body = String.fromCharCodes(captured!.bodyBytes);
      expect(body, contains('dart-http-boundary'));
      expect(body, contains('name="file"'));
      expect(outcome, isA<ReverseImageSearchWebView>());
      final webView = outcome as ReverseImageSearchWebView;
      expect(webView.html, contains('results'));
      expect(webView.resultUrl, isNull);
    },
  );

  test('follows a redirect location into a controlled webview', () async {
    final outcome = await answer(
      http.Response(
        '',
        302,
        headers: const {'location': 'https://saucenao.com/results?db=999&x=1'},
      ),
    );
    expect(outcome, isA<ReverseImageSearchWebView>());
    final webView = outcome as ReverseImageSearchWebView;
    expect(
      webView.resultUrl.toString(),
      'https://saucenao.com/results?db=999&x=1',
    );
    expect(webView.html, isNull);
  });

  // Answers the user sees as a failure, never as a result page.
  for (final (name, response, code) in [
    (
      'an unsafe redirect target',
      http.Response(
        '',
        302,
        headers: const {'location': 'http://saucenao.com/x'},
      ),
      _Code.malformedResponse,
    ),
    (
      'a non-HTML success body',
      http.Response(
        '{"error":"captcha"}',
        200,
        headers: const {'content-type': 'application/json'},
      ),
      _Code.malformedResponse,
    ),
    (
      'a 200 captcha page',
      _html('<html><body>captcha: verify you are human</body></html>'),
      _Code.challenge,
    ),
    (
      'a Cloudflare interstitial',
      _html(
        '<!DOCTYPE html><html><head>'
        '<title>Just a moment...</title></head><body>'
        '<script src="/cdn-cgi/challenge-platform/h/b/orchestrate/chl_page/v1">'
        '</script></body></html>',
      ),
      _Code.challenge,
    ),
    (
      'an Attention Required Cloudflare page',
      _html(
        '<!DOCTYPE html><html><head>'
        '<title>Attention Required! | Cloudflare</title></head><body>'
        '<form class="cf-turnstile"></form>'
        '<script src="https://challenges.cloudflare.com/turnstile/v0/api.js">'
        '</script></body></html>',
      ),
      _Code.challenge,
    ),
    ('a 403 response', http.Response('forbidden', 403), _Code.challenge),
  ]) {
    test('$name fails as ${code.name}', () async {
      expect(
        await answer(response),
        isA<ReverseImageSearchFailure>().having((f) => f.code, 'code', code),
      );
    });
  }

  // Limits are retryable, with the wait the service names when it names one.
  for (final (name, response, code, retryAfter) in [
    (
      'a 429 with retry-after',
      http.Response('{}', 429, headers: const {'retry-after': '27'}),
      _Code.rateLimited,
      const Duration(seconds: 27),
    ),
    (
      'a rendered daily limit page',
      _html(
        '<html><body>Daily Search Limit Exceeded. Your IP has exceeded the '
        "unregistered user's daily limit of 150 searches.</body></html>",
      ),
      _Code.dailyLimit,
      null,
    ),
    (
      'a Search Rate Too High page',
      _html(
        '<html><body>Search Rate Too High. Please wait a moment before '
        'trying again.</body></html>',
      ),
      _Code.rateLimited,
      const Duration(seconds: 30),
    ),
  ]) {
    test('$name is a retryable ${code.name}', () async {
      final failure = await answer(response) as ReverseImageSearchFailure;
      expect(failure.code, code);
      expect(failure.retryable, isTrue);
      expect(failure.retryAfter, retryAfter);
    });
  }

  test('a real anonymous result page (with the Cloudflare analytics beacon) '
      'is a webview result, not a challenge', () async {
    final fixture = File(
      'test/fixtures/saucenao/anonymous_result_page.html',
    ).readAsBytesSync();
    final outcome = await answer(
      http.Response.bytes(
        fixture,
        200,
        headers: const {'content-type': 'text/html; charset=UTF-8'},
      ),
    );
    expect(outcome, isA<ReverseImageSearchWebView>());
    final html = (outcome as ReverseImageSearchWebView).html!;
    expect(html, contains('resulttable'));
    expect(html.toLowerCase(), contains('cloudflareinsights'));
  });

  test('decodes UTF-8 result HTML without corrupting non-ASCII text', () async {
    final outcome = await answer(_html('<html><body>结果：你好</body></html>'));
    expect(outcome, isA<ReverseImageSearchWebView>());
    expect((outcome as ReverseImageSearchWebView).html, contains('结果：你好'));
  });

  test('a no-match HTML page is an explicit empty success', () async {
    final outcome = await answer(_html('<html><body>没有匹配结果</body></html>'));
    expect(outcome, isA<ReverseImageSearchSuccess>());
  });

  test('provider belongs to interactiveWebView and is enabled', () {
    final provider = SauceNaoWebViewProvider(
      client: MockClient((_) async => http.Response('', 503)),
    );
    expect(
      provider.capability.kind,
      ReverseImageProviderKind.interactiveWebView,
    );
    expect(provider.capability.enabled, isTrue);
  });

  test('a cancelled search reports cancellation', () async {
    final outcome = await answer(
      _html('<html>late</html>'),
      cancelToken: CancelToken()..cancel(),
    );
    expect(outcome, isA<ReverseImageSearchFailure>());
    expect((outcome as ReverseImageSearchFailure).code, _Code.cancelled);
  });
}

http.Response _html(String body) => http.Response.bytes(
  utf8.encode(body),
  200,
  headers: const {'content-type': 'text/html'},
);
