import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parfait/core/translation/translation_service.dart';
import 'package:parfait/core/translation/translation_credentials.dart';
import 'package:parfait/core/platform/local_network.dart';
import 'package:parfait/core/settings/app_settings.dart';

import 'helpers/fake_account.dart' show jsonResponse;
import 'helpers/settings_world.dart';

final unrestricted = LocalNetworkGate(const UnrestrictedLocalNetwork());
const _baiduCreds = BaiduTranslationCredentials(
  appId: 'app-1',
  secret: 'sec-1',
);
const _llmCreds = LlmTranslationCredentials(
  baseUrl: 'https://llm.example.com/v1',
  apiKey: 'key-secret',
);

Matcher _err(TranslationFailureKind kind) =>
    isA<TranslationError>().having((e) => e.kind, 'kind', kind);

Matcher _unavail(TranslationFailureKind kind) =>
    isA<TranslationUnavailable>().having((e) => e.kind, 'kind', kind);

void main() {
  final fixedNow = DateTime(2026, 9, 3, 12, 0, 0);
  late FakeTranslationStore store;

  setUp(() => store = FakeTranslationStore());

  group('BaiduTranslationTransport', () {
    BaiduTranslationTransport baidu(MockClientHandler handler) =>
        BaiduTranslationTransport(MockClient(handler), () => fixedNow, store);

    test(
      'signs with md5(appid+q+salt+secret) and maps a success response',
      () async {
        store.baidu = _baiduCreds;
        String? seenSign;
        final service = baidu((request) async {
          final body = Uri.splitQueryString(request.body);
          expect(request.url.host, 'fanyi-api.baidu.com');
          expect(
            request.headers['content-type'],
            contains('application/x-www-form-urlencoded'),
          );
          // Verify the documented signature inside the request scope.
          expect(body['sign'], md5Of('app-1${body['q']}${body['salt']}sec-1'));
          expect(body, isNot(contains('secret')));
          seenSign = body['sign'];
          return jsonResponse({
            'from': 'auto',
            'to': body['to'],
            'trans_result': [
              {'src': 'hello', 'dst': '你好'},
              {'src': 'world', 'dst': '世界'},
            ],
          });
        });

        final result = await service.translate(
          'hello\nworld',
          targetLanguage: 'zh',
        );

        expect(result, '你好\n世界');
        expect(seenSign, isNotEmpty);
      },
    );

    test('no credential record or an unsupported language fails without a '
        'request', () async {
      for (final (credentials, language, failure) in [
        (null, 'zh', _unavail(TranslationFailureKind.notConfigured)),
        (_baiduCreds, 'xx', _err(TranslationFailureKind.unsupportedLanguage)),
      ]) {
        store.baidu = credentials;
        var called = false;
        final service = baidu((_) async {
          called = true;
          return http.Response('{}', 200);
        });

        await expectLater(
          service.translate('hello', targetLanguage: language),
          throwsA(failure),
          reason: language,
        );
        expect(called, isFalse, reason: language);
      }
    });

    test('maps business error codes into visible classifications', () async {
      store.baidu = _baiduCreds;
      final cases = {
        '52003': TranslationFailureKind.invalidCredentials,
        '54001': TranslationFailureKind.invalidCredentials,
        '90107': TranslationFailureKind.invalidCredentials,
        '54000': TranslationFailureKind.rateLimited,
        '54003': TranslationFailureKind.rateLimited,
        '54004': TranslationFailureKind.rateLimited,
        '54005': TranslationFailureKind.rateLimited,
        '58002': TranslationFailureKind.other,
      };
      for (final entry in cases.entries) {
        final service = baidu(
          (_) async => jsonResponse({'error_code': entry.key}),
        );
        await expectLater(
          service.translate('hello', targetLanguage: 'zh'),
          throwsA(_err(entry.value)),
          reason: 'error code ${entry.key}',
        );
      }
    });
  });

  group('LlmTranslationTransport', () {
    LlmTranslationTransport llm(MockClientHandler handler) =>
        LlmTranslationTransport(MockClient(handler), store, unrestricted);

    test('posts a fixed prompt and extracts the answer', () async {
      store.llm = const LlmTranslationCredentials(
        baseUrl: 'https://llm.example.com/v1',
        apiKey: 'key-secret',
        model: 'mini-1',
      );
      String? auth;
      String? body;
      final service = llm((request) async {
        auth = request.headers['authorization'];
        body = request.body;
        expect(
          request.url.toString(),
          'https://llm.example.com/v1/chat/completions',
        );
        return jsonResponse({
          'choices': [
            {
              'message': {'content': '你好'},
            },
          ],
        });
      });
      final result = await service.translate('hello', targetLanguage: 'zh');

      expect(result, '你好');
      expect(auth, 'Bearer key-secret');
      final decoded = jsonDecode(body!) as Map<String, dynamic>;
      expect(decoded['model'], 'mini-1');
      expect(decoded['temperature'], 0.2);
      final messages = (decoded['messages'] as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .toList();
      expect(messages.first['role'], 'system');
      expect(messages.last['content'] as String, contains('Translate into zh'));
    });

    test('rejects plain HTTP endpoints as invalid credentials', () async {
      store.llm = const LlmTranslationCredentials(
        baseUrl: 'http://llm.example.com/v1',
        apiKey: 'key-secret',
      );
      var called = false;
      final service = llm((_) async {
        called = true;
        return http.Response('{}', 200);
      });

      await expectLater(
        service.translate('hello', targetLanguage: 'zh'),
        throwsA(_err(TranslationFailureKind.invalidCredentials)),
      );
      expect(called, isFalse);
    });

    test(
      'maps 401 and 429 into invalid credentials and rate limited',
      () async {
        store.llm = _llmCreds;
        final cases = {
          401: TranslationFailureKind.invalidCredentials,
          403: TranslationFailureKind.invalidCredentials,
          429: TranslationFailureKind.rateLimited,
        };
        for (final entry in cases.entries) {
          final service = llm((_) async => http.Response('{}', entry.key));
          await expectLater(
            service.translate('hello', targetLanguage: 'zh'),
            throwsA(_err(entry.value)),
            reason: 'http ${entry.key}',
          );
        }
      },
    );

    test('defaults the model and rejects an oversized response', () async {
      store.llm = _llmCreds;
      var seenModel = '';
      final service = llm((request) async {
        seenModel =
            (jsonDecode(request.body) as Map<String, dynamic>)['model']
                as String;
        return jsonResponse({
          'choices': [
            {
              'message': {'content': 'hi'},
            },
          ],
        });
      });

      final result = await service.translate('hello', targetLanguage: 'zh');

      expect(seenModel, 'gpt-4o-mini');
      expect(result, 'hi');
      // An oversized response must be rejected as malformed.
      final oversized = llm(
        (_) async => http.Response('x' * (256 * 1024 + 1), 200),
      );
      await expectLater(
        oversized.translate('hello', targetLanguage: 'zh'),
        throwsA(_err(TranslationFailureKind.malformed)),
      );
    });
  });

  group('ConfiguredTranslationService dispatch', () {
    ConfiguredTranslationService configured(
      TranslationProvider provider,
      RecordingTranslationEngine other, {
      RecordingTranslationEngine? baidu,
      RecordingTranslationEngine? indexTranslate,
    }) => ConfiguredTranslationService(
      resolveProvider: () => provider,
      google: other,
      baidu: baidu ?? other,
      llm: other,
      indexTranslate: indexTranslate ?? other,
    );

    test('disabled path throws without touching the network', () async {
      final engine = RecordingTranslationEngine();
      final service = configured(TranslationProvider.disabled, engine);

      await expectLater(
        service.translate('hello', targetLanguage: 'zh'),
        throwsA(_unavail(TranslationFailureKind.disabled)),
      );
      expect(engine.sources, isEmpty);
    });

    test('baidu provider is dispatched to the baidu transport', () async {
      final other = RecordingTranslationEngine();
      final baidu = RecordingTranslationEngine((_) => '你好');
      final service = configured(
        TranslationProvider.baidu,
        other,
        baidu: baidu,
      );

      expect(await service.translate('hello', targetLanguage: 'zh'), '你好');
      expect(baidu.sources, ['hello']);
      expect(other.sources, isEmpty);
    });

    test(
      'Index Translate provider is dispatched to the public transport',
      () async {
        final other = RecordingTranslationEngine();
        final index = RecordingTranslationEngine((_) => '你好');
        final service = configured(
          TranslationProvider.indexTranslate,
          other,
          indexTranslate: index,
        );

        expect(await service.translate('hello', targetLanguage: 'zh'), '你好');
        expect(index.sources, ['hello']);
        expect(other.sources, isEmpty);
      },
    );
  });

  group('credentials store', () {
    test(
      'round-trips baidu and llm records and clears them independently',
      () async {
        await store.writeBaidu(
          const BaiduTranslationCredentials(appId: 'a', secret: 's'),
        );
        await store.writeLlm(
          const LlmTranslationCredentials(
            baseUrl: 'https://x.example/v1',
            apiKey: 'k',
            model: 'm',
          ),
        );

        expect((await store.readBaidu())!.secret, 's');
        expect((await store.readLlm())!.apiKey, 'k');
        expect((await store.readLlm())!.model, 'm');

        await store.deleteAll();
        expect(await store.readBaidu(), isNull);
        expect(await store.readLlm(), isNull);
      },
    );

    test('never exposes secrets in toString', () {
      const baidu = BaiduTranslationCredentials(
        appId: 'app-1',
        secret: 'SECRET-VALUE-xyz',
      );
      const llm = LlmTranslationCredentials(
        baseUrl: 'https://x.example/v1',
        apiKey: 'APIKEY-VALUE-xyz',
      );
      expect(baidu.toString(), isNot(contains('SECRET-VALUE-xyz')));
      expect(llm.toString(), isNot(contains('APIKEY-VALUE-xyz')));
    });

    test('default settings resolve to disabled for fresh installs', () {
      expect(
        AppSettings.defaults().translationProvider,
        TranslationProvider.disabled,
      );
    });
  });
}

String md5Of(String value) => md5.convert(utf8.encode(value)).toString();
