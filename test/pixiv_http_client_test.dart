import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parfait/core/actionqueue/action_models.dart';
import 'package:parfait/core/auth/account.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/auth/oauth_providers.dart';
import 'package:parfait/core/auth/credential.dart';
import 'package:parfait/core/auth/oauth_service.dart';
import 'package:parfait/core/auth/token_refresh_gate.dart';
import 'package:parfait/core/network/api_error.dart';
import 'package:parfait/core/network/local_network_address.dart';
import 'package:parfait/core/network/pixiv_client_identity.dart';
import 'package:parfait/core/network/data_worker.dart';
import 'package:parfait/core/network/http_client_providers.dart';
import 'package:parfait/core/network/pixiv_http_client.dart';
import 'package:parfait/core/network/compat/network_contracts.dart';
import 'package:parfait/core/network/compat/pixiv_network_factory.dart';
import 'package:parfait/core/network/compat/network_policy.dart';
import 'package:parfait/core/network/compat/network_providers.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/core/settings/settings_controller.dart';
import 'package:parfait_native/parfait_native.dart' as native;

import 'helpers/fake_account.dart';
import 'helpers/fake_settings.dart';

const String _apiHost = 'app-api.pixiv.net';
const String _api = 'https://$_apiHost/v1/illust/recommended?offset=0';
final _apiUri = Uri.parse(_api);
final _bookmarkUri = Uri.parse('https://$_apiHost/v2/illust/bookmark/add');
const _importedCred = Credential(
  accessToken: 'imported-access',
  refreshToken: 'imported-refresh',
);
const _avatar = 'https://i.pximg.net/170.jpg';

/// Mutable fixture shared between the transports and the assertions.
class _Fixture {
  _Fixture({
    this.rejectAll = false,
    this.rejectStaleSeed = false,
    this.refreshStatus = 200,
    this.apiDelay = Duration.zero,
    this.plain400 = false,
  });

  /// When true only the stale seeded token is rejected with 401.
  bool rejectStaleSeed;

  /// When true every request gets a 401 regardless of the token.
  bool rejectAll;

  /// Status code used to reject the stale token (401 or 400).
  int staleRejectionStatus = 401;

  /// When true a non-stale 400 carries an unrelated body (genuine
  /// parameter error) and must never trigger refresh.
  final bool plain400;

  int refreshStatus;
  Duration apiDelay;

  /// Holds the OAuth refresh until completed; [refreshArrived] says it entered.
  Completer<void>? holdRefresh;
  final refreshArrived = Completer<void>();

  /// When true the token endpoint is unreachable (connection-level failure).
  bool refreshUnreachable = false;

  /// The avatar the token response's user carries, in pixiv's shape; null
  /// leaves `profile_image_urls` out.
  String? refreshAvatar = _avatar;

  final List<http.Request> apiRequests = [];
  var refreshCalls = 0;

  /// Holds the first API request until completed; [arrived] says it came.
  Completer<void>? holdFirst;
  final arrived = Completer<void>();

  http.Client buildApiTransport() {
    return MockClient((request) async {
      apiRequests.add(request);
      if (apiRequests.length == 1 && holdFirst != null) {
        arrived.complete();
        await holdFirst!.future;
      }
      if (apiDelay > Duration.zero) {
        await Future<void>.delayed(apiDelay);
      }
      final authorized = request.headers['Authorization'];
      final rejected =
          rejectAll || (rejectStaleSeed && authorized == 'Bearer old-access');
      if (rejected) {
        final body = plain400
            ? '{"error":{"message":"Illust not found"}}'
            : '{"error":"invalid_grant"}';
        return http.Response(body, staleRejectionStatus);
      }
      return http.Response('{"ok":true}', 200);
    });
  }

  http.Client buildOauthTransport() {
    return MockClient((request) async {
      refreshCalls += 1;
      if (holdRefresh != null) {
        if (!refreshArrived.isCompleted) refreshArrived.complete();
        await holdRefresh!.future;
      }
      if (refreshUnreachable) {
        throw http.ClientException('connection reset', request.url);
      }
      if (refreshStatus != 200) {
        return http.Response('{"error":"invalid_grant"}', refreshStatus);
      }
      return http.Response(
        jsonEncode({
          'access_token': 'new-access',
          'refresh_token': 'new-refresh',
          'user': {
            'id': '100',
            'name': 'user100',
            if (refreshAvatar case final avatar?)
              'profile_image_urls': {
                'px_16x16': 'https://i.pximg.net/16.jpg',
                'px_50x50': 'https://i.pximg.net/50.jpg',
                'px_170x170': avatar,
              },
          },
        }),
        200,
      );
    });
  }
}

Future<(ProviderContainer, PixivHttpClient, FakeCredentialStore, _Fixture)>
_makeWorld({
  _Fixture? fixture,
  List<Account> accounts = const [
    Account(id: '100', userId: 100, name: 'user100'),
  ],
  String currentId = '100',
  Map<String, Credential> moreCredentials = const {},
  Duration requestTimeout = PixivHttpClient.defaultRequestTimeout,
  String languageTag = 'zh-CN',
}) async {
  final f = fixture ?? _Fixture();

  final credentials = FakeCredentialStore(
    values: {
      '100': const Credential(
        accessToken: 'old-access',
        refreshToken: 'old-refresh',
      ),
      ...moreCredentials,
    },
  );

  await seedAccounts(accounts, currentId: currentId);
  final container = ProviderContainer.test(
    overrides: [
      credentialStoreProvider.overrideWithValue(credentials),
      oauthServiceProvider.overrideWithValue(
        OAuthService(client: f.buildOauthTransport()),
      ),
    ],
  );
  final store = container.read(accountStoreProvider.notifier);
  await container.read(accountStoreProvider.future);

  final client = PixivHttpClient(
    client: f.buildApiTransport(),
    authSession: AccountStoreAuthSession(
      accountStore: store,
      credentialStore: credentials,
      oauthService: container.read(oauthServiceProvider),
    ),
    languageTag: languageTag,
    requestTimeout: requestTimeout,
  );
  return (container, client, credentials, f);
}

/// A client over [transport] for the world's account, as a test that needs
/// its own transport builds one.
PixivHttpClient _clientOver(
  ProviderContainer container,
  http.Client transport, {
  DataWorker dataWorker = const InlineDataWorker(),
}) => PixivHttpClient(
  client: transport,
  authSession: AccountStoreAuthSession(
    accountStore: container.read(accountStoreProvider.notifier),
    credentialStore: FakeCredentialStore(
      values: const {
        '100': Credential(
          accessToken: 'old-access',
          refreshToken: 'old-refresh',
        ),
      },
    ),
    oauthService: container.read(oauthServiceProvider),
  ),
  dataWorker: dataWorker,
);

/// Cancels [token] as the parse starts: the response is in, the parse is
/// not.
Map<String, dynamic> _asJson(Map<String, dynamic> json) => json;

/// A typed parser refusing a page without works, as related works does.
Object _rejectsWorks(Map<String, dynamic> json) =>
    throw ApiParseError(const FormatException('no works'));

class _CancelOnParse implements DataWorker {
  _CancelOnParse(this.token);

  final CancelToken token;

  @override
  Future<R> run<I, R>(
    R Function(I input) task,
    I input, {
    required String label,
  }) {
    token.cancel();
    return const InlineDataWorker().run(task, input, label: label);
  }

  @override
  Future<void> close() async {}
}

void main() {
  test(
    'requests carry centralized identity headers and bearer token',
    () async {
      final (container, client, _, fixture) = await _makeWorld(
        languageTag: 'ja',
      );

      await client.getJson(_apiUri);

      final request = fixture.apiRequests.single;
      expect(request.headers['Authorization'], 'Bearer old-access');
      expect(request.headers['App-OS'], 'android');
      expect(request.headers['User-Agent'], PixivClientIdentity.userAgent);
      expect(request.headers['Accept-Language'], 'ja');
    },
  );

  test('pixivHttpClientProvider follows settings.languageTag (R6)', () async {
    await seedSettings(
      const AppSettings(
        guideCompleted: true,
        languageTag: 'ja-JP',
        themeCode: AppSettings.systemTheme,
      ),
    );
    final credentials = FakeCredentialStore();
    final container = ProviderContainer.test(
      overrides: [
        credentialStoreProvider.overrideWithValue(credentials),
        // No sockets: the policy hands out a canned transport.
        pixivNetworkFactoryProvider.overrideWithValue(
          PixivNetworkFactory(
            NetworkAccessPolicy(
              transportOverride: PolicyTransportOverride.client(
                MockClient((_) async => http.Response('{}', 200)),
              ),
            ),
          ),
        ),
      ],
    );
    await container.read(settingsProvider.future);

    final client = container.read(pixivHttpClientProvider);
    final oauth = container.read(oauthServiceProvider);
    expect((client.languageTag, oauth.languageTag), ('ja-JP', 'ja-JP'));

    await container
        .read(settingsProvider.notifier)
        .patch((s) => s.copyWith(languageTag: 'en-US'));

    // Providers listen to `settings.languageTag` and update in place.
    expect(identical(container.read(pixivHttpClientProvider), client), isTrue);
    expect(identical(container.read(oauthServiceProvider), oauth), isTrue);
    expect((client.languageTag, oauth.languageTag), ('en-US', 'en-US'));
  });

  test(
    'oauthServiceProvider survives network factory rebuilds with live PKCE session',
    () async {
      await seedSettings(
        const AppSettings(
          guideCompleted: true,
          languageTag: 'ja-JP',
          themeCode: AppSettings.systemTheme,
        ),
      );
      var factoryBuilds = 0;
      var requestsOnLatest = 0;
      final container = ProviderContainer.test(
        overrides: [
          pixivNetworkFactoryProvider.overrideWith((ref) {
            final buildId = ++factoryBuilds;
            final policy = NetworkAccessPolicy(
              transportOverride: PolicyTransportOverride.client(
                MockClient((_) async {
                  if (buildId == 2) requestsOnLatest++;
                  return http.Response(
                    jsonEncode({
                      'access_token': 'acc',
                      'refresh_token': 'ref',
                      'user': {'id': '42', 'name': 'n'},
                    }),
                    200,
                  );
                }),
              ),
            );
            ref.onDispose(() => unawaited(policy.dispose()));
            return PixivNetworkFactory(policy);
          }),
        ],
      );
      await container.read(settingsProvider.future);

      final firstFactory = container.read(pixivNetworkFactoryProvider);
      final oauth = container.read(oauthServiceProvider);
      oauth.beginSession();
      expect(oauth.hasLiveSession, isTrue);

      container.invalidate(pixivNetworkFactoryProvider);
      expect(identical(container.read(oauthServiceProvider), oauth), isTrue);
      expect(
        identical(container.read(pixivNetworkFactoryProvider), firstFactory),
        isFalse,
      );
      expect(oauth.hasLiveSession, isTrue);

      final result = await oauth.exchangeCode('code-123');
      expect(result.accountId, '42');
      expect(requestsOnLatest, 1);
    },
  );

  test('PixivFfiError.certificateMismatch stays terminal (NET-06/07)', () {
    final cert = PixivHttpClient.mapFfiError(
      const native.PixivFfiError(
        kind: native.PixivFfiErrorKindDto.network,
        failureKind: native.PixivNetworkFailureKindDto.certificateMismatch,
        message: 'network error',
      ),
    );
    expect(cert, isA<ApiNetworkError>());
    expect(
      TransportFailureClassifier.classify(cert).kind,
      NetworkFailureKind.certificateMismatch,
    );
    expect(TransportFailureClassifier.isFallbackEligible(cert), isFalse);
    expect(isConnectivityError(cert), isFalse);
    expect(
      PixivHttpClient.mapFfiError(
        const native.PixivFfiError(
          kind: native.PixivFfiErrorKindDto.network,
          failureKind: native.PixivNetworkFailureKindDto.localNetworkBlocked,
          message: 'nas.local',
        ),
      ),
      isA<ApiNetworkError>().having(
        (e) => e.cause,
        'cause',
        isA<LocalNetworkBlocked>(),
      ),
    );
  });

  test(
    'ensurePostSuccess delegates validation to Rust validate_post_response',
    () async {
      final (_, client, _, _) = await _makeWorld();

      // 2xx with empty body, ok object, or non-object JSON succeeds.
      client.ensurePostSuccess(http.Response('', 200));
      client.ensurePostSuccess(http.Response('{"is_success":true}', 200));
      client.ensurePostSuccess(http.Response('[1,2,3]', 201));

      // Non-2xx fails as ApiHttpError with null detail (including invalid UTF-8).
      expect(
        () => client.ensurePostSuccess(http.Response('{"error":"x"}', 500)),
        throwsA(
          isA<ApiHttpError>()
              .having((e) => e.statusCode, 'statusCode', 500)
              .having((e) => e.detail, 'detail', isNull),
        ),
      );
      expect(
        () => client.ensurePostSuccess(http.Response.bytes([0xFF, 0xFE], 502)),
        throwsA(
          isA<ApiHttpError>()
              .having((e) => e.statusCode, 'statusCode', 502)
              .having((e) => e.detail, 'detail', isNull),
        ),
      );
      // 2xx with is_success: false or non-null error fails as ApiHttpError.
      expect(
        () => client.ensurePostSuccess(
          http.Response('{"is_success":false,"message":"denied"}', 200),
        ),
        throwsA(
          isA<ApiHttpError>()
              .having((e) => e.statusCode, 'statusCode', 200)
              .having((e) => e.detail, 'detail', 'denied'),
        ),
      );
      expect(
        () => client.ensurePostSuccess(
          http.Response('{"error":{"user_message":"blocked"}}', 200),
        ),
        throwsA(
          isA<ApiHttpError>()
              .having((e) => e.statusCode, 'statusCode', 200)
              .having((e) => e.detail, 'detail', contains('blocked')),
        ),
      );
      // 2xx with malformed JSON fails as ApiParseError.
      expect(
        () => client.ensurePostSuccess(http.Response('{bad json', 200)),
        throwsA(isA<ApiParseError>()),
      );
    },
  );

  test(
    'live languageTag preserves refresh gate & 429 cooldown; removeAccount clears 429',
    () async {
      final now = DateTime(2026, 10, 8, 12);
      await withClock(Clock(() => now), () async {
        await seedSettings(
          const AppSettings(
            guideCompleted: true,
            languageTag: 'ja-JP',
            themeCode: AppSettings.systemTheme,
          ),
        );
        final fixture = _Fixture(rejectStaleSeed: true)
          ..holdRefresh = Completer<void>();
        var return429 = false;
        final seenLangs = <String?>[];
        final credentials = FakeCredentialStore(
          values: const {
            '100': Credential(
              accessToken: 'old-access',
              refreshToken: 'old-refresh',
            ),
          },
        );
        const acct = Account(id: '100', userId: 100, name: 'u100');
        await seedAccounts([acct], currentId: '100');
        final container = ProviderContainer.test(
          overrides: [
            credentialStoreProvider.overrideWithValue(credentials),
            pixivNetworkFactoryProvider.overrideWithValue(
              PixivNetworkFactory(
                NetworkAccessPolicy(
                  transportOverride: PolicyTransportOverride.delegate(
                    (destination, request) =>
                        (destination.purpose == PixivDestinationPurpose.oauth
                                ? fixture.buildOauthTransport()
                                : MockClient((req) async {
                                    seenLangs.add(
                                      req.headers['Accept-Language'],
                                    );
                                    if (return429) {
                                      return http.Response('limited', 429);
                                    }
                                    if (req.headers['Authorization'] ==
                                        'Bearer old-access') {
                                      return http.Response(
                                        '{"error":"invalid_grant"}',
                                        401,
                                      );
                                    }
                                    return http.Response('{"ok":true}', 200);
                                  }))
                            .send(request),
                  ),
                ),
              ),
            ),
          ],
        );
        await container.read(settingsProvider.future);
        await container.read(accountStoreProvider.future);
        final client = container.read(pixivHttpClientProvider);

        final f1 = client.getJson(Uri.parse('https://$_apiHost/v1/a'));
        final f2 = client.getJson(Uri.parse('https://$_apiHost/v1/b'));
        await fixture.refreshArrived.future;
        await container
            .read(settingsProvider.notifier)
            .patch((s) => s.copyWith(languageTag: 'en-US'));
        fixture.holdRefresh!.complete();
        await Future.wait([f1, f2]);
        expect(fixture.refreshCalls, 1);
        expect(seenLangs.last, 'en-US');

        return429 = true;
        await expectLater(
          client.getJson(_apiUri),
          throwsA(isA<ApiRateLimited>()),
        );
        return429 = false;
        await container
            .read(settingsProvider.notifier)
            .patch((s) => s.copyWith(languageTag: 'zh-CN'));
        await expectLater(
          client.getJson(_apiUri),
          throwsA(isA<ApiRateLimited>()),
        );
        await container
            .read(accountStoreProvider.notifier)
            .removeAccount('100');
        await container
            .read(accountStoreProvider.notifier)
            .upsertAccount(
              acct,
              const Credential(
                accessToken: 'new-access',
                refreshToken: 'new-refresh',
              ),
            );
        expect(await client.getJson(_apiUri), {'ok': true});
        expect(seenLangs.last, 'zh-CN');
        client
          ..dispose()
          ..dispose()
          ..setLanguageTag('ja-JP')
          ..clearRateLimitCooldown('100');
        await expectLater(
          client.getJson(_apiUri),
          throwsA(isA<ApiCancelled>()),
        );
      });
    },
  );

  test(
    'pre-import verification can use a supplied token without switching stores',
    () async {
      final (container, client, credentials, fixture) = await _makeWorld();

      await client.getJsonWithCredential(_apiUri, credential: _importedCred);

      expect(
        fixture.apiRequests.single.headers['Authorization'],
        'Bearer imported-access',
      );
      expect(credentials.values['100']!.accessToken, 'old-access');
      expect(credentials.values['100']!.refreshToken, 'old-refresh');
    },
  );

  test('pre-import verification rejects a non-App-API destination', () async {
    final (container, client, _, fixture) = await _makeWorld();

    await expectLater(
      client.getJsonWithCredential(
        Uri.parse('https://evil.example/v1/user/detail'),
        credential: _importedCred,
      ),
      throwsA(isA<PixivDestinationException>()),
    );
    expect(fixture.apiRequests, isEmpty);
  });

  test(
    'pre-import verification maps 400 invalid_grant without refreshing',
    () async {
      final fixture = _Fixture(rejectStaleSeed: true)
        ..staleRejectionStatus = 400;
      final (container, client, _, fixtureF) = await _makeWorld(
        fixture: fixture,
      );

      await expectLater(
        client.getJsonWithCredential(
          _apiUri,
          credential: const Credential(
            accessToken: 'old-access',
            refreshToken: 'imported-refresh',
          ),
        ),
        throwsA(isA<ApiUnauthorized>()),
      );
      expect(fixtureF.apiRequests, hasLength(1));
      expect(fixtureF.refreshCalls, 0);
    },
  );

  test(
    '20 concurrent requests with a stale token trigger one refresh',
    () async {
      final fixture = _Fixture();
      final (container, client, credentials, _) = await _makeWorld(
        fixture: fixture..rejectStaleSeed = true,
      );

      final results = await Future.wait([
        for (var i = 0; i < 20; i++)
          client.getJson(_apiUri).then((_) => 'ok').onError((_, _) => 'error'),
      ]);

      expect(results, everyElement('ok'));
      expect(fixture.refreshCalls, 1);
      expect(credentials.values['100']!.accessToken, 'new-access');
      expect(credentials.values['100']!.refreshToken, 'new-refresh');
    },
  );

  test('concurrent identical GETs share one transport flight', () async {
    final fixture = _Fixture(apiDelay: const Duration(milliseconds: 20));
    final (container, client, _, fixtureF) = await _makeWorld(fixture: fixture);

    await Future.wait([client.getJson(_apiUri), client.getJson(_apiUri)]);

    expect(fixtureF.apiRequests, hasLength(1));
  });

  test('a single request retries at most once on 401', () async {
    // Everything is rejected, even the refreshed token.
    final fixture = _Fixture(rejectAll: true);
    final (container, client, _, _) = await _makeWorld(fixture: fixture);

    await expectLater(client.getJson(_apiUri), throwsA(isA<ApiUnauthorized>()));

    expect(fixture.apiRequests, hasLength(2));
    expect(fixture.refreshCalls, 1);
    expect(
      fixture.apiRequests.last.headers['Authorization'],
      'Bearer new-access',
    );
  });

  test(
    'a refresh fills in the account avatar, or keeps the stored one',
    () async {
      for (final (sent, stored) in [
        (_avatar, null),
        (null, 'https://i.pximg.net/old.jpg'),
      ]) {
        final fixture = _Fixture(rejectStaleSeed: true)..refreshAvatar = sent;
        final (container, client, _, _) = await _makeWorld(
          fixture: fixture,
          accounts: [
            Account(
              id: '100',
              userId: 100,
              name: 'user100',
              profileImageUrl: stored,
            ),
          ],
        );

        await client.getJson(Uri.parse(_api));

        expect(fixture.refreshCalls, 1);
        expect(
          container
              .read(accountStoreProvider)
              .requireValue
              .current!
              .profileImageUrl,
          sent ?? stored,
          reason: 'sent $sent',
        );
      }
    },
  );

  test(
    'invalid refresh marks the account re-auth and terminates the queue',
    () async {
      final fixture = _Fixture(refreshStatus: 400, rejectStaleSeed: true);
      final (container, client, _, _) = await _makeWorld(fixture: fixture);

      await expectLater(
        client.getJson(Uri.parse(_api)),
        throwsA(isA<ApiUnauthorized>()),
      );

      final state = container.read(accountStoreProvider).requireValue;
      expect(state.current!.authState, AccountAuthState.reauthRequired);

      // The next request fails with the same unified error class: no usable
      // session, no infinite loop, no second refresh attempt.
      await expectLater(
        client.getJson(Uri.parse(_api)),
        throwsA(isA<ApiUnauthorized>()),
      );
      expect(fixture.refreshCalls, 1);
    },
  );

  // Only the token endpoint rejecting the refresh token ends the session. A
  // refresh that could not complete (server error, rate limit, network) is a
  // failed request: the account stays signed in and the next request
  // refreshes again.
  test(
    'a refresh that could not complete keeps the account signed in',
    () async {
      for (final (label, fail, error) in [
        (
          'server error',
          (_Fixture f) => f.refreshStatus = 503,
          isA<ApiHttpError>(),
        ),
        (
          'rate limit',
          (_Fixture f) => f.refreshStatus = 429,
          isA<ApiRateLimited>(),
        ),
        (
          'unreachable',
          (_Fixture f) => f.refreshUnreachable = true,
          isA<ApiNetworkError>(),
        ),
      ]) {
        final fixture = _Fixture(rejectStaleSeed: true);
        fail(fixture);
        final (container, client, _, _) = await _makeWorld(fixture: fixture);

        await expectLater(
          client.getJson(Uri.parse(_api)),
          throwsA(error),
          reason: label,
        );
        expect(
          container.read(accountStoreProvider).requireValue.current!.authState,
          AccountAuthState.authenticated,
          reason: label,
        );

        fixture
          ..refreshStatus = 200
          ..refreshUnreachable = false;
        expect(await client.getJson(Uri.parse(_api)), {
          'ok': true,
        }, reason: label);
        expect(fixture.refreshCalls, 2, reason: label);
      }
    },
  );

  test(
    '400 invalid_grant triggers refresh and retries (live-device shape)',
    () async {
      // The recommended endpoint surfaces an expired token as a 400 with an
      // OAuth invalid_grant body instead of 401.
      final fixture = _Fixture(rejectStaleSeed: true)
        ..staleRejectionStatus = 400;
      final (container, client, _, fixtureF) = await _makeWorld(
        fixture: fixture,
      );

      final body = await client.getJson(Uri.parse(_api));
      expect(body['ok'], isTrue);
      expect(fixtureF.apiRequests, hasLength(2));
      expect(fixtureF.refreshCalls, 1);
      expect(
        fixtureF.apiRequests.last.headers['Authorization'],
        'Bearer new-access',
      );
    },
  );

  test(
    'non-idempotent POST refreshes once but never replays its body',
    () async {
      final fixture = _Fixture(rejectStaleSeed: true);
      final (container, client, _, fixtureF) = await _makeWorld(
        fixture: fixture,
      );

      await expectLater(
        client.post(
          Uri.parse('https://$_apiHost/v1/illust/comment/add'),
          body: {'illust_id': '42', 'comment': 'one-shot'},
          allowAuthReplay: false,
        ),
        throwsA(isA<ApiUnauthorized>()),
      );

      expect(fixtureF.apiRequests, hasLength(1));
      expect(fixtureF.apiRequests.single.method, 'POST');
      expect(fixtureF.refreshCalls, 1);
    },
  );

  test(
    'opt-in POST refreshes once and replays the original body exactly once',
    () async {
      // C2: bookmark/follow/comment repositories pass allowAuthReplay: true.
      // An explicit 401 may refresh and resend the original mutation once.
      final fixture = _Fixture(rejectStaleSeed: true);
      final (container, client, _, fixtureF) = await _makeWorld(
        fixture: fixture,
      );

      final response = await client.post(
        _bookmarkUri,
        body: const {'illust_id': '42', 'restrict': 'public'},
        allowAuthReplay: true,
      );

      expect(response.statusCode, 200);
      expect(fixtureF.refreshCalls, 1);
      expect(fixtureF.apiRequests, hasLength(2));
      expect(fixtureF.apiRequests.map((request) => request.method), [
        'POST',
        'POST',
      ]);
      expect(
        fixtureF.apiRequests.first.headers['Authorization'],
        'Bearer old-access',
      );
      expect(
        fixtureF.apiRequests.last.headers['Authorization'],
        'Bearer new-access',
      );
      expect(fixtureF.apiRequests.last.bodyFields['illust_id'], '42');
      expect(fixtureF.apiRequests.last.bodyFields['restrict'], 'public');
    },
  );

  test(
    'a request keeps its account through a switch, its refresh too',
    () async {
      final fixture = _Fixture(rejectStaleSeed: true)..holdFirst = Completer();
      final (container, client, credentials, _) = await _makeWorld(
        fixture: fixture,
        accounts: const [
          Account(id: '100', userId: 100, name: 'user100'),
          Account(id: '200', userId: 200, name: 'user200'),
        ],
        moreCredentials: const {
          '200': Credential(accessToken: 'b-access', refreshToken: 'b-refresh'),
        },
      );

      final bookmark = client.post(
        _bookmarkUri,
        body: const {'illust_id': '42', 'restrict': 'public'},
        allowAuthReplay: true,
      );
      await fixture.arrived.future;
      await container.read(accountStoreProvider.notifier).switchAccount('200');
      fixture.holdFirst!.complete();

      expect((await bookmark).statusCode, 200);
      // Account 100's bookmark, sent and replayed with 100's tokens only.
      expect(fixture.apiRequests.map((r) => r.headers['Authorization']), [
        'Bearer old-access',
        'Bearer new-access',
      ]);
      expect((await credentials.read('100'))!.accessToken, 'new-access');
      expect((await credentials.read('200'))!.accessToken, 'b-access');
      // The refresh saved 100's tokens without taking the user back to 100.
      expect(
        container.read(accountStoreProvider).requireValue.currentId,
        '200',
      );
    },
  );

  test('opt-in POST surfaces a second 401 without another replay', () async {
    // maxRetries = 1: refresh + one replay, then the second 401 is final.
    final fixture = _Fixture(rejectAll: true);
    final (container, client, _, fixtureF) = await _makeWorld(fixture: fixture);

    await expectLater(
      client.post(
        _bookmarkUri,
        body: const {'illust_id': '42', 'restrict': 'public'},
        allowAuthReplay: true,
      ),
      throwsA(isA<ApiUnauthorized>()),
    );

    expect(PixivHttpClient.maxRetries, 1);
    expect(fixtureF.refreshCalls, 1);
    expect(fixtureF.apiRequests, hasLength(2));
    expect(
      fixtureF.apiRequests.last.headers['Authorization'],
      'Bearer new-access',
    );
  });

  test('plain 400 without invalid_grant never triggers refresh', () async {
    final fixture = _Fixture(rejectStaleSeed: true, plain400: true)
      ..staleRejectionStatus = 400;
    final (container, client, _, fixtureF) = await _makeWorld(fixture: fixture);

    await expectLater(
      client.getJson(Uri.parse(_api)),
      throwsA(isA<ApiHttpError>()),
    );
    expect(fixtureF.apiRequests, hasLength(1));
    expect(fixtureF.refreshCalls, 0);
  });

  test(
    '429, server, parse and transport failures map to errors, no retry',
    () async {
      final (container, _, _, _) = await _makeWorld();
      for (final (name, respond, error) in [
        (
          '429',
          () => http.Response('limited', 429, headers: {'retry-after': '7'}),
          isA<ApiRateLimited>().having(
            (e) => e.retryAfter,
            'retryAfter',
            const Duration(seconds: 7),
          ),
        ),
        (
          '500',
          () => http.Response('boom', 500),
          isA<ApiHttpError>().having((e) => e.statusCode, 'statusCode', 500),
        ),
        (
          'not JSON',
          () => http.Response('not json at all', 200),
          isA<ApiParseError>(),
        ),
        (
          'transport',
          () => throw http.ClientException('certificate verify failed'),
          isA<ApiNetworkError>(),
        ),
      ]) {
        var requests = 0;
        final client = _clientOver(
          container,
          MockClient((request) async {
            requests += 1;
            return respond();
          }),
        );

        await expectLater(
          client.getJson(Uri.parse(_api)),
          throwsA(error),
          reason: name,
        );
        expect(requests, 1, reason: name);
      }
    },
  );

  test('after a 429 reads wait out the cooldown; posts still go', () async {
    var now = DateTime(2026, 10, 8, 12);
    await withClock(Clock(() => now), () async {
      final (container, _, _, _) = await _makeWorld();
      var limited = true;
      final requests = <String>[];
      final client = _clientOver(
        container,
        MockClient((request) async {
          requests.add(request.method);
          return limited
              ? http.Response('limited', 429)
              : http.Response('{}', 200);
        }),
      );

      await expectLater(
        client.getJson(Uri.parse(_api)),
        throwsA(isA<ApiRateLimited>()),
      );
      limited = false;
      now = now.add(const Duration(seconds: 4));
      await expectLater(
        client.getJson(Uri.parse(_api)),
        throwsA(
          isA<ApiRateLimited>().having(
            (e) => e.retryAfter,
            'retryAfter',
            PixivHttpClient.rateLimitCooldown - const Duration(seconds: 4),
          ),
        ),
      );
      await client.post(Uri.parse(_api));
      expect(requests, ['GET', 'POST']);

      now = now.add(PixivHttpClient.rateLimitCooldown);
      await client.getJson(Uri.parse(_api));
      expect(requests, ['GET', 'POST', 'GET']);
    });
  });

  test(
    'a 429 cooldown scopes to the rate-limited account across switches',
    () async {
      var now = DateTime(2026, 10, 8, 12);
      await withClock(Clock(() => now), () async {
        final seenTokens = <String?>[];
        final container = await signedInApiContainer(
          MockClient((request) async {
            final auth = request.headers['Authorization'];
            seenTokens.add(auth);
            return auth == 'Bearer access-1' && seenTokens.length == 1
                ? http.Response('limited', 429)
                : http.Response('{}', 200);
          }),
          account: stubAccountPair[0],
          others: [stubAccountPair[1]],
        );
        final client = container.read(pixivHttpClientProvider);
        final accounts = container.read(accountStoreProvider.notifier);

        await expectLater(
          client.getJson(Uri.parse(_api)),
          throwsA(isA<ApiRateLimited>()),
        );
        await accounts.switchAccount('200');
        await client.getJson(Uri.parse(_api));
        expect(seenTokens, ['Bearer access-1', 'Bearer access-200']);

        await accounts.switchAccount('100');
        await expectLater(
          client.getJson(Uri.parse(_api)),
          throwsA(isA<ApiRateLimited>()),
        );
        expect(seenTokens, hasLength(2));

        now = now.add(PixivHttpClient.rateLimitCooldown);
        await client.getJson(Uri.parse(_api));
        expect(seenTokens, hasLength(3));
      });
    },
  );

  test('bodies decode and map on the data worker unchanged', () async {
    final (container, _, _, _) = await _makeWorld();
    final worker = IsolateDataWorker();
    addTearDown(worker.close);
    PixivHttpClient clientReturning(String body) => _clientOver(
      container,
      MockClient(
        (request) async => http.Response.bytes(utf8.encode(body), 200),
      ),
      dataWorker: worker,
    );
    final illusts = [
      for (var i = 0; i < 1000; i++) {'id': i, 'title': '作品 $i' * 4},
    ];
    final body = jsonEncode({'illusts': illusts, 'next_url': null});
    final json = await clientReturning(body).getJson(Uri.parse(_api));
    expect(json['illusts'], illusts);
    expect(json.containsKey('next_url'), isTrue);

    // A malformed large body keeps the parse-error contract across the
    // isolate boundary.
    await expectLater(
      clientReturning(
        '${body.substring(0, body.length - 1)},',
      ).getJson(Uri.parse(_api)),
      throwsA(isA<ApiParseError>()),
    );
    // So does a well-formed body that is not an object.
    await expectLater(
      clientReturning(jsonEncode(illusts)).getJson(Uri.parse(_api)),
      throwsA(isA<ApiParseError>()),
    );
  });

  test('slow responses time out with ApiTimeout', () async {
    final fixture = _Fixture(apiDelay: const Duration(seconds: 2));
    final (container, client, _, _) = await _makeWorld(
      fixture: fixture,
      requestTimeout: const Duration(milliseconds: 30),
    );

    await expectLater(
      client.getJson(Uri.parse(_api)),
      throwsA(isA<ApiTimeout>()),
    );
  });

  test('cancellation before send throws ApiCancelled', () async {
    final (container, client, _, _) = await _makeWorld();
    final token = CancelToken()..cancel();

    await expectLater(
      client.getJson(Uri.parse(_api), cancelToken: token),
      throwsA(isA<ApiCancelled>()),
    );
  });

  test(
    'cancellation in flight or during the parse surfaces ApiCancelled',
    () async {
      final (container, client, _, _) = await _makeWorld(
        fixture: _Fixture(apiDelay: const Duration(milliseconds: 500)),
      );
      final token = CancelToken();

      final request = client.getJson(Uri.parse(_api), cancelToken: token);
      await Future<void>.delayed(Duration.zero);
      token.cancel();

      await expectLater(request, throwsA(isA<ApiCancelled>()));

      // The response is in and its page closes while the body parses: the
      // request ends cancelled, a malformed body and a rejecting parser too.
      for (final (body, parse) in [
        ('{}', _asJson),
        ('{', _asJson),
        ('{}', _rejectsWorks),
      ]) {
        final parsing = CancelToken();
        final parsed = _clientOver(
          container,
          MockClient((_) async => http.Response(body, 200)),
          dataWorker: _CancelOnParse(parsing),
        ).getParsed(Uri.parse(_api), parse, cancelToken: parsing);
        await expectLater(parsed, throwsA(isA<ApiCancelled>()), reason: body);
      }
    },
  );

  test('error objects never embed tokens or authorization material', () async {
    final fixture = _Fixture(refreshStatus: 400, rejectStaleSeed: true);
    final (container, client, _, _) = await _makeWorld(fixture: fixture);

    Object? caught;
    try {
      await client.getJson(Uri.parse(_api));
    } on ApiError catch (error) {
      caught = error;
    }
    expect(caught, isNotNull);
    final rendered = '$caught';
    for (final secret in const [
      'old-access',
      'new-access',
      'old-refresh',
      'Bearer',
    ]) {
      expect(rendered.contains(secret), isFalse);
    }
  });

  test(
    'runs over a pure-Dart PixivAuthSession without AccountStore or Riverpod',
    () async {
      final session = _ScriptedPixivAuthSession(
        currentId: 'acct-1',
        tokens: {'acct-1': 'stale'},
        nextOutcome: const Refreshed('fresh'),
      );
      final seenAuth = <String?>[];
      final client = PixivHttpClient(
        client: MockClient((request) async {
          final auth = request.headers['Authorization'];
          seenAuth.add(auth);
          return auth == 'Bearer fresh'
              ? http.Response('{"ok":true}', 200)
              : http.Response('{"error":"invalid_grant"}', 401);
        }),
        authSession: session,
      );

      expect(await client.getJson(_apiUri), {'ok': true});
      expect(seenAuth, ['Bearer stale', 'Bearer fresh']);
      expect(session.refreshCalls, 1);

      session
        ..tokens['acct-1'] = 'expired'
        ..nextOutcome = const RefreshFailed('revoked');
      await expectLater(
        client.getJson(_apiUri),
        throwsA(isA<ApiUnauthorized>()),
      );
      expect(session.reauthMarked, ['acct-1']);
    },
  );

  test(
    'negative requestTimeout clamps cleanly when building native client',
    () {
      final session = _ScriptedPixivAuthSession(
        currentId: 'acct-1',
        tokens: {'acct-1': 'tok'},
        nextOutcome: const Refreshed('fresh'),
      );
      final client = PixivHttpClient(
        client: MockClient((_) async => http.Response('{}', 200)),
        authSession: session,
        requestTimeout: const Duration(milliseconds: -1),
      );
      expect(client.requestTimeout, const Duration(milliseconds: -1));
    },
  );
}

class _ScriptedPixivAuthSession implements PixivAuthSession {
  _ScriptedPixivAuthSession({
    required this.currentId,
    required this.tokens,
    required this.nextOutcome,
  });

  final String? currentId;
  final Map<String, String> tokens;
  RefreshOutcome nextOutcome;
  var refreshCalls = 0;
  final List<String> reauthMarked = [];

  @override
  Future<String?> usableCurrentAccountId() async => currentId;

  @override
  Future<String?> readAccessToken(String accountId) async => tokens[accountId];

  @override
  Future<RefreshOutcome> refreshAccount(String accountId) async {
    refreshCalls += 1;
    if (nextOutcome case Refreshed(:final accessToken)) {
      tokens[accountId] = accessToken;
    }
    return nextOutcome;
  }

  @override
  Future<void> markReauthRequired(String accountId) async {
    reauthMarked.add(accountId);
  }
}
