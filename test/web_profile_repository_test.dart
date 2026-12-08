import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parfait/core/network/api_error.dart';
import 'package:parfait/core/network/pixiv_http_client.dart';
import 'package:parfait/core/profile/profile_edit_models.dart';
import 'package:parfait/core/profile/profile_edit_repository.dart';
import 'package:parfait/core/profile/web_profile_repository.dart';
import 'package:parfait/core/profile/web_profile_session.dart';
import 'package:parfait/core/user/user_entity.dart';

import 'helpers/api_responses.dart';
import 'helpers/fake_account.dart';
import 'helpers/platform_channels.dart';
import 'helpers/profile_world.dart';
import 'helpers/waits.dart';

const _sessionCookie = 'PHPSESSID=1_0123456789abcdef0123456789abcdef';

/// Renames account a's user 1 to NewName.
ProfileSubmitRequest _renameRequest() => ProfileSubmitRequest(
  patch: ProfilePatch(
    accountId: 'a',
    userId: 1,
    textFields: {ProfileField.displayName: 'NewName'},
    images: const {},
  ),
);

(http.Client, List<http.Request>) _scriptedWeb(List<String> bodies) {
  final queue = List.of(bodies);
  final requests = <http.Request>[];
  final client = MockClient((request) async {
    if (queue.isEmpty) throw StateError('unexpected web request');
    requests.add(request);
    return http.Response.bytes(
      utf8.encode(queue.removeAt(0)),
      200,
      headers: const {'content-type': 'application/json'},
    );
  });
  return (client, requests);
}

Future<PixivWebProfileEditRepository> _webRepo({
  String? cookie = _sessionCookie,
  http.Client? httpClient,
  UserApi? users,
}) async => PixivWebProfileEditRepository(
  userRepository: await userRepositoryOver((users ?? UserApi()).routes),
  session: FakeWebProfileSession(cookie),
  httpClient: httpClient,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a session counts only when one signed-in PHPSESSID names the user', () {
    const cases = <String?, int?>{
      null: null,
      '': null,
      'device_token=abc': null,
      'PHPSESSID=': null,
      'PHPSESSID=0123456789abcdef0123456789abcdef': null,
      'PHPSESSID=123_': null,
      'PHPSESSID=0_abc': null,
      'PHPSESSID=99999999999999999999_abc': null,
      'otherPHPSESSID=123_abc': null,
      'PHPSESSID=123_abc; device_token=xyz': 123,
      'phpsessid=123_abc': 123,
      'PHPSESSID=123_abc; PHPSESSID=123_abc': 123,
      'PHPSESSID=0123abcd; PHPSESSID=123_abc': null,
      'PHPSESSID=123_old; PHPSESSID=456_new': null,
    };
    cases.forEach((cookie, userId) {
      expect(webSessionUserId(cookie), userId, reason: cookie);
    });
  });

  test(
    "another account's web session sends the editor to the App API",
    () async {
      // The WebView jar is shared: after signing in as user 2 on the web,
      // editing user 1 must not reach user 2's profile.
      var cookie = 'PHPSESSID=2_abc';
      mockMethodChannel(
        const MethodChannel('parfait/webprofile'),
        (_) async => cookie,
      );
      final container = await signedInApiContainer(
        PixivApi(UserApi().routes).client,
      );
      final repository = container.read(profileEditRepositoryProvider);
      Future<ProfileEditChannel> channel() async =>
          (await repository.loadCapabilities(
            accountId: 'a',
            userId: 1,
          )).channel;

      expect(await channel(), ProfileEditChannel.appApi);
      cookie = 'PHPSESSID=1_abc';
      expect(await channel(), ProfileEditChannel.web);
    },
  );

  group('PixivWebProfileEditRepository capabilities', () {
    test('no session -> unavailable with in-app session guidance', () async {
      final repo = await _webRepo(cookie: null);
      final capabilities = await repo.loadCapabilities(
        accountId: 'a',
        userId: 1,
      );
      expect(capabilities.channel, ProfileEditChannel.unavailable);
      expect(capabilities.editableFields, isEmpty);
      expect(capabilities.reason, isNull);
    });

    test('with a session -> web channel with the five fields', () async {
      final repo = await _webRepo();
      final capabilities = await repo.loadCapabilities(
        accountId: 'a',
        userId: 1,
      );
      expect(capabilities.channel, ProfileEditChannel.web);
      for (final field in const [
        ProfileField.displayName,
        ProfileField.comment,
        ProfileField.webpage,
        ProfileField.avatar,
        ProfileField.background,
      ]) {
        expect(capabilities.supports(field), isTrue, reason: field.name);
      }
    });
  });

  group('submit without a session for the user', () {
    for (final cookie in [null, 'PHPSESSID=2_abc']) {
      test('$cookie fails as unavailable before any request', () async {
        final (client, requests) = _scriptedWeb(const []);
        final repo = await _webRepo(cookie: cookie, httpClient: client);
        final outcome = await repo.submit(_renameRequest());
        expect(outcome, isA<ProfileEditSubmitFailure>());
        final failure = outcome as ProfileEditSubmitFailure;
        expect(failure.code, ProfileEditFailureCode.unavailable);
        expect(failure.retryable, isTrue);
        expect(requests, isEmpty);
      });
    }
  });

  group('current Pixiv web profile protocol', () {
    test('round-trips the profile and posts multipart update', () async {
      const cookie = 'PHPSESSID=1_0123456789abcdef; device_token=xyz';
      final (client, requests) = _scriptedWeb(const [
        '<script>window.__NEXT_DATA__={'
            '"serverSerializedPreloadedState":'
            '"{\\"api\\":{\\"token\\":\\"csrf-42\\"}}"}'
            '</script>',
        '{"error":false,"body":{'
            '"name":"OldName","comment":"Old comment",'
            '"webpage":"https://old.example",'
            '"gender":"","birthYear":"",'
            '"externalServiceList":[]}}',
        '{"error":false,"body":{}}',
      ]);
      final repository = await _webRepo(cookie: cookie, httpClient: client);
      await repository.loadDraft(accountId: 'a', userId: 1);

      final outcome = await repository.submit(
        ProfileSubmitRequest(
          patch: ProfilePatch(
            accountId: 'a',
            userId: 1,
            textFields: {
              ProfileField.displayName: 'NewName',
              ProfileField.comment: 'New comment',
            },
            images: const {},
          ),
        ),
      );

      expect(outcome, isA<ProfileEditConfirmed>());
      expect(requests, hasLength(3));
      expect(
        requests[0].url.toString(),
        PixivWebProfileEditRepository.settingsUrl,
      );
      expect(requests[1].url.path, '/ajax/my_profile');
      expect(requests[1].url.queryParameters['lang'], 'zh');
      expect(requests[1].headers['x-csrf-token'], 'csrf-42');
      expect(requests[2].url.path, '/ajax/my_profile/update');
      expect(requests[2].method, 'POST');
      expect(requests[2].headers['cookie'], cookie);
      expect(requests[2].headers['x-csrf-token'], 'csrf-42');
      expect(
        requests[2].headers['content-type'],
        startsWith('multipart/form-data; boundary='),
      );
      final body = utf8.decode(requests[2].bodyBytes);
      expect(body, isNot(contains('name="tt"')));
      expect(body, isNot(contains('nickname')));
      for (final part in const [
        'name="profile"',
        '"name":"NewName"',
        '"comment":"New comment"',
        '"gender":""',
      ]) {
        expect(body, contains(part));
      }
    });

    test(
      'uploads selected images and clears matching JSON image URLs',
      () async {
        final directory = testTempDir('pixiv-profile-image-test-');
        final avatarFile = File('${directory.path}/avatar.png')
          ..writeAsBytesSync(const [0x41, 0x42, 0x43]);
        final coverFile = File('${directory.path}/cover.jpg')
          ..writeAsBytesSync(const [0x44, 0x45, 0x46]);

        final (client, requests) = _scriptedWeb(const [
          '<meta name="csrf-token" content="csrf-images">',
          '{"error":false,"body":{'
              '"name":"OldName","profileImage":"old-avatar",'
              '"coverImage":"old-cover","comment":""}}',
          '{"error":false,"body":null}',
        ]);
        final repository = await _webRepo(httpClient: client);

        final outcome = await repository.submit(
          ProfileSubmitRequest(
            patch: ProfilePatch(
              accountId: 'a',
              userId: 1,
              textFields: const {},
              images: {
                ProfileField.avatar: ProfileImageSelection(
                  path: avatarFile.path,
                  mimeType: 'image/png',
                  sizeBytes: 3,
                  width: 1,
                  height: 1,
                ),
                ProfileField.background: ProfileImageSelection(
                  path: coverFile.path,
                  mimeType: 'image/jpeg',
                  sizeBytes: 3,
                  width: 1,
                  height: 1,
                ),
              },
            ),
          ),
        );

        expect(outcome, isA<ProfileEditConfirmed>());
        final body = utf8.decode(requests[2].bodyBytes);
        for (final part in const [
          'name="profile_image"',
          'name="cover_image"',
          'filename="profile_profile_image.png"',
          'filename="profile_cover_image.jpg"',
          '"profileImage":null',
          '"coverImage":null',
          'ABC',
          'DEF',
        ]) {
          expect(body, contains(part));
        }
      },
    );

    test(
      'does not report success when update envelope contains an error',
      () async {
        final (client, _) = _scriptedWeb(const [
          '<meta name="csrf-token" content="csrf-42">',
          '{"error":false,"body":{"name":"OldName"}}',
          '{"error":true,"message":"invalid profile"}',
        ]);
        final outcome = await (await _webRepo(
          httpClient: client,
        )).submit(_renameRequest());

        expect(outcome, isA<ProfileEditSubmitFailure>());
        expect(
          (outcome as ProfileEditSubmitFailure).message,
          contains('invalid profile'),
        );
      },
    );

    test(
      'keeps the local draft when App API refresh fails after save',
      () async {
        final (client, _) = _scriptedWeb(const [
          '<meta name="csrf-token" content="csrf-42">',
          '{"error":false,"body":{"name":"OldName","comment":""}}',
          '{"error":false,"body":{}}',
        ]);
        final users = UserApi(
          detail: const UserEntity(
            id: 1,
            name: 'OldName',
            account: 'test',
            comment: 'kept bio',
            webpage: 'https://old.example',
          ),
        );
        final repository = await _webRepo(httpClient: client, users: users);
        await repository.loadDraft(accountId: 'a', userId: 1);
        users.detailFailure = failing(503);

        final outcome = await repository.submit(_renameRequest());

        expect(outcome, isA<ProfileEditConfirmed>());
        final confirmed = outcome as ProfileEditConfirmed;
        expect(confirmed.user.name, 'NewName');
        expect(confirmed.user.comment, 'kept bio');
        expect(confirmed.user.webpage, 'https://old.example');
        expect(users.requests, ['detail:1', 'detail:1']);
      },
    );
  });

  group('cancellation', () {
    test('a pre-cancelled token or a request abort is rethrown as '
        'ApiCancelled', () async {
      final (idleClient, _) = _scriptedWeb(const []);
      final abortClient = MockClient(
        (request) => throw http.RequestAbortedException(request.url),
      );
      for (final (token, client) in [
        (CancelToken()..cancel(), idleClient),
        (null, abortClient),
      ]) {
        final repository = await _webRepo(httpClient: client);
        await expectLater(
          repository.submit(_renameRequest(), cancelToken: token),
          throwsA(isA<ApiCancelled>()),
        );
      }
    });
  });

  group('web settings page parsing', () {
    test('csrf token from meta tag', () {
      expect(
        extractWebCsrfToken(
          '<html><head><meta name="csrf-token" content="T0KEN123"></head></html>',
        ),
        'T0KEN123',
      );
    });

    test('csrf token from hidden input', () {
      expect(
        extractWebCsrfToken(
          '<form><input type="hidden" name="ct" value="CSRF-42"></form>',
        ),
        'CSRF-42',
      );
    });

    test('csrf token from escaped serialized SPA state', () {
      expect(
        extractWebCsrfToken(
          '"serverSerializedPreloadedState":'
          '"{\\"api\\":{\\"token\\":\\"SPA-TOKEN\\"}}"',
        ),
        'SPA-TOKEN',
      );
    });

    test('current values from inputs and textarea', () {
      final values = extractWebCurrentValues(
        '<input name="nickname" value="OldName">'
        '<textarea name="comment">Hello &amp; bye</textarea>',
      );
      expect(values['nickname'], 'OldName');
      expect(values['comment'], 'Hello & bye');
    });

    test('malformed html does not throw', () {
      expect(extractWebCsrfToken('<html no form'), isNull);
      expect(extractWebCurrentValues('<html no form'), isEmpty);
    });
  });
}
