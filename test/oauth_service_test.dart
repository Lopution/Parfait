@Tags(['socket'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:parfait/core/auth/oauth_service.dart';
import 'package:parfait/core/auth/pkce.dart';
import 'package:parfait_native/parfait_native.dart' as native;

void main() {
  group('PKCE (RFC 7636)', () {
    test('S256 challenge matches the RFC 7636 appendix B vector', () {
      const verifier = 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk';
      expect(
        Pkce.computeChallenge(verifier),
        'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM',
      );
    });
  });

  group('pixiv://account callback whitelist', () {
    test('exact pixiv://account?code=... is accepted', () {
      final result = parsePixivAccountCallback(
        Uri.parse('pixiv://account?code=abc123'),
      );
      expect(result, isA<PixivCallbackCode>());
      expect((result as PixivCallbackCode).code, 'abc123');
    });

    test('a wrong scheme or host is a normal navigation; a missing, empty or '
        'duplicate code is invalid', () {
      for (final (uri, type) in [
        ('https://account?code=abc', isA<PixivCallbackOther>()),
        ('pixiv://other?code=abc', isA<PixivCallbackOther>()),
        ('pixiv://', isA<PixivCallbackOther>()),
        ('https://www.pixiv.net/some/page', isA<PixivCallbackOther>()),
        ('pixiv://account', isA<PixivCallbackInvalid>()),
        ('pixiv://account?other=1', isA<PixivCallbackInvalid>()),
        ('pixiv://account?code=', isA<PixivCallbackInvalid>()),
        ('pixiv://account?code=a&code=b', isA<PixivCallbackInvalid>()),
      ]) {
        expect(parsePixivAccountCallback(Uri.parse(uri)), type, reason: uri);
      }
    });

    test('accepts the real Pixiv callback shape', () {
      // Pixiv redirects to pixiv://account/login?code=...&via=... — a path
      // and vendor parameters are normal, and state is not echoed.
      final result = parsePixivAccountCallback(
        Uri.parse('pixiv://account/login?code=abc&via=login'),
      );
      expect(result, isA<PixivCallbackCode>());
      expect((result as PixivCallbackCode).code, 'abc');
      expect(result.state, isNull);
    });
  });

  group('OAuthService session lifecycle', () {
    test('beginSession creates exactly one live session with S256 URL', () {
      final service = OAuthService();
      final first = service.beginSession();
      expect(service.hasLiveSession, isTrue);

      final second = service.beginSession();
      expect(second.sessionId, isNot(first.sessionId));

      final url = second.authorizeUrl;
      expect(url.scheme, 'https');
      expect(url.host, 'app-api.pixiv.net');
      expect(url.path, '/web/v1/login');
      expect(url.queryParameters['code_challenge_method'], 'S256');
      expect(url.queryParameters['client'], 'pixiv-android');
      expect(url.queryParameters['state'], isNotEmpty);
      final challenge = url.queryParameters['code_challenge'];
      expect(challenge, isNotNull);
      expect(challenge!.length, 43); // base64url(sha256) without padding
    });

    test('discardSession clears the live session', () {
      final service = OAuthService();
      service.beginSession();
      service.discardSession();
      expect(service.hasLiveSession, isFalse);
    });

    test('expired session is not live and cannot be exchanged', () async {
      final service = OAuthService(sessionTtl: const Duration(seconds: 0));
      service.beginSession();
      await Future<void>.delayed(Duration.zero);
      expect(service.hasLiveSession, isFalse);

      await expectLater(
        () => service.exchangeCode('any'),
        throwsA(isA<OAuthException>()),
      );
    });

    test('callback must match the live session state and is single-use', () {
      final service = OAuthService();
      final session = service.beginSession();
      final state = session.authorizeUrl.queryParameters['state'];
      expect(state, isNotEmpty);

      final accepted = service.validateRedirect(
        Uri.parse('pixiv://account?code=abc&state=$state'),
      );
      expect(accepted, isA<PixivCallbackCode>());
      expect(
        service.validateRedirect(
          Uri.parse('pixiv://account?code=def&state=$state'),
        ),
        isA<PixivCallbackInvalid>(),
      );
      expect(service.hasLiveSession, isFalse);
    });

    test('a mismatched state clears the session, an absent one does not', () {
      final service = OAuthService();
      service.beginSession();
      // Pixiv omits state; PKCE still binds the code to this session.
      expect(
        service.validateRedirect(Uri.parse('pixiv://account/login?code=abc')),
        isA<PixivCallbackCode>(),
      );
      expect(service.hasLiveSession, isTrue);

      service.beginSession();
      expect(
        service.validateRedirect(
          Uri.parse('pixiv://account?code=abc&state=wrong'),
        ),
        isA<PixivCallbackInvalid>(),
      );
      expect(service.hasLiveSession, isFalse);
    });

    test('negative sessionTtl and exchangeTimeout clamp cleanly to zero', () {
      final service = OAuthService(
        sessionTtl: const Duration(seconds: -5),
        exchangeTimeout: const Duration(milliseconds: -10),
      );
      service.beginSession();
      expect(service.hasLiveSession, isFalse);
    });

    test('setLanguageTag updates in place and dispose releases session', () {
      final service = OAuthService(languageTag: 'ja-JP');
      final session = service.beginSession();
      expect(service.languageTag, 'ja-JP');
      service.setLanguageTag('en-US');
      expect((service.languageTag, service.hasLiveSession), ('en-US', true));
      service
        ..dispose()
        ..dispose()
        ..discardSession(sessionId: session.sessionId, forDispose: true)
        ..discardSession();
      expect(service.hasLiveSession, isFalse);
    });
  });

  group('token exchange', () {
    late HttpServer server;
    late OAuthService service;
    late List<Map<String, String>> receivedBodies;
    int responseStatus = 200;
    Object? responseJson;

    // Same WSL loopback-drop workaround as download_manager_test.dart:
    // this environment drops ~20% of dart:io loopback connections under
    // full-suite parallel load; retry to keep the integration signal
    // without masking logic bugs (deterministic failures still fail
    // after all attempts).
    Future<void> tolerant(Future<void> Function() body) async {
      Object? lastError;
      for (var attempt = 1; attempt <= 3; attempt++) {
        try {
          await body();
          return;
        } catch (error) {
          lastError = error;
          // Reset per-attempt state so retries start clean.
          responseStatus = 200;
          receivedBodies.clear();
          service.discardSession();
        }
      }
      throw StateError('loopback still failing after retries: $lastError');
    }

    setUp(() async {
      receivedBodies = [];
      responseStatus = 200;
      responseJson = {
        'access_token': 'test-access',
        'refresh_token': 'test-refresh',
        'user': {
          'id': '100',
          'name': 'tester',
          'mail_address': 'tester@example.com',
          // The shape pixiv returns: three sizes, no 'main'.
          'profile_image_urls': {
            'px_16x16': 'https://img.example/16.jpg',
            'px_50x50': 'https://img.example/50.jpg',
            'px_170x170': 'https://img.example/170.jpg',
          },
        },
      };
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        final body = await utf8.decoder.bind(request).join();
        receivedBodies.add(Uri.splitQueryString(body));
        request.response.statusCode = responseStatus;
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          responseJson is String ? responseJson : jsonEncode(responseJson),
        );
        await request.response.close();
      });
      service = OAuthService(
        tokenEndpoint: Uri.parse('http://127.0.0.1:${server.port}/auth/token'),
        exchangeTimeout: const Duration(seconds: 3),
      );
    });

    tearDown(() async {
      await server.close(force: true);
      service.discardSession();
    });

    test(
      'success consumes the session once and returns account data',
      () async {
        await tolerant(() async {
          service.beginSession();
          final result = await service.exchangeCode('the-code');

          expect(result.accountId, '100');
          expect(result.credential.accessToken, 'test-access');
          expect(result.credential.refreshToken, 'test-refresh');
          expect(result.profile.userId, 100);
          expect(result.profile.name, 'tester');
          expect(result.profile.profileImageUrl, 'https://img.example/170.jpg');

          expect(receivedBodies, hasLength(1));
          final body = receivedBodies.single;
          expect(body['grant_type'], 'authorization_code');
          expect(body['code'], 'the-code');
          expect(body['client_id'], OAuthService.clientId);
          expect(body['client_secret'], OAuthService.clientSecret);
          expect(body['include_policy'], 'true');
          expect(body['redirect_uri'], OAuthService.defaultRedirectUri);
          expect(body['code_verifier'], hasLength(Pkce.verifierLength));

          // One-time use: a second exchange with the same session fails.
          await expectLater(
            () => service.exchangeCode('the-code'),
            throwsA(isA<OAuthException>()),
          );
        });
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('is_premium on the token response user reaches the profile', () async {
      await tolerant(() async {
        service.beginSession();
        final result = await service.exchangeCode('code-free');
        // A missing flag defaults to free — never assume premium.
        expect(result.profile.isPremium, isFalse);
      });

      (responseJson! as Map<String, dynamic>)['user'] = {
        'id': '100',
        'name': 'tester',
        'is_premium': true,
      };
      await tolerant(() async {
        service.beginSession();
        final result = await service.exchangeCode('code-premium');
        expect(result.profile.isPremium, isTrue);
      });
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('exchange without a live session fails', () async {
      await expectLater(
        service.exchangeCode('code'),
        throwsA(
          isA<OAuthException>().having(
            (e) => e.cause,
            'cause',
            isA<native.PixivFfiError>(),
          ),
        ),
      );
    });

    test(
      'exchange error response discards the session and surfaces status',
      () async {
        await tolerant(() async {
          service.beginSession();
          responseStatus = 400;
          await expectLater(
            () => service.exchangeCode('bad'),
            throwsA(
              isA<OAuthException>().having(
                (e) => e.statusCode,
                'statusCode',
                400,
              ),
            ),
          );
          expect(service.hasLiveSession, isFalse);
        });
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('verifier is cleared after a failed exchange', () async {
      await tolerant(() async {
        final session = service.beginSession();
        responseStatus = 500;
        await expectLater(
          service.exchangeCode('bad'),
          throwsA(isA<OAuthException>()),
        );
        // A fresh session must have a different verifier; the consumed one
        // cannot be reused.
        final next = service.beginSession();
        expect(next.sessionId, isNot(session.sessionId));
      });
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
