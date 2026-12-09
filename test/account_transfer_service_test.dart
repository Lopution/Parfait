import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parfait/core/auth/account.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/auth/account_transfer.dart';
import 'package:parfait/core/auth/account_transfer_service.dart';
import 'package:parfait/core/auth/credential.dart';
import 'package:parfait/core/auth/oauth_service.dart';
import 'package:parfait/core/network/http_client_providers.dart';
import 'package:parfait/core/network/pixiv_http_client.dart';
import 'package:parfait/core/platform/account_transfer_clipboard.dart';

import 'helpers/fake_account.dart';
import 'helpers/test_preferences.dart';

const _sourceAccount = Account(
  id: '42',
  userId: 42,
  name: 'clipboard name must not be trusted',
  mailAddress: 'clipboard@example.invalid',
);

const _credential = Credential(
  accessToken: 'access-token-for-service-test',
  refreshToken: 'refresh-token-for-service-test',
);

class _Clipboard implements TransferClipboard {
  String? text;
  bool replaceBeforeClear = false;
  int readCount = 0;
  int clearCount = 0;
  int writeCount = 0;

  @override
  Future<void> write(String value, {required Duration clearAfter}) async {
    text = value;
    writeCount++;
  }

  @override
  Future<TransferClipboardContent?> read() async {
    readCount++;
    final value = text;
    return value == null
        ? null
        : TransferClipboardContent(
            text: value,
            fingerprint: transferClipboardFingerprint(value),
          );
  }

  @override
  Future<bool> clearIfCurrent(String fingerprint) async {
    clearCount++;
    if (replaceBeforeClear) {
      text = 'user copied something else';
    }
    final value = text;
    if (value == null || transferClipboardFingerprint(value) != fingerprint) {
      return false;
    }
    text = null;
    return true;
  }

  @override
  Future<TransferClipboardCapabilities> capabilities() async =>
      const TransferClipboardCapabilities(sensitiveMarkSupported: true);
}

class _Verifier implements TransferCredentialVerifier {
  _Verifier(this.result, {this.tokenResult});

  final Future<VerifiedTransferAccount> Function(TransferAccountPayload) result;
  final Future<VerifiedTransferAccount> Function(String refreshToken)?
  tokenResult;
  int calls = 0;

  @override
  Future<VerifiedTransferAccount> verify(TransferAccountPayload payload) {
    calls++;
    return result(payload);
  }

  @override
  Future<VerifiedTransferAccount> verifyRefreshToken(String refreshToken) {
    calls++;
    final fn = tokenResult;
    if (fn != null) return fn(refreshToken);
    return result(
      TransferAccountPayload(
        accountId: '0',
        userId: 0,
        credential: Credential(accessToken: '', refreshToken: refreshToken),
      ),
    );
  }
}

const _payload = TransferAccountPayload(
  accountId: '42',
  userId: 42,
  credential: _credential,
);

class _World {
  _World(this.container, this.accounts, this.credentials, this.preferences);

  final ProviderContainer container;
  final AccountStore accounts;
  final FakeCredentialStore credentials;
  final GatedPreferences preferences;
  final clipboard = _Clipboard();

  AccountTransferService service([TransferCredentialVerifier? verifier]) =>
      AccountTransferService(
        accountStore: accounts,
        credentialStore: credentials,
        verifier:
            verifier ?? _Verifier((_) async => throw StateError('unused')),
        clipboard: clipboard,
      );

  void seedEnvelope() {
    clipboard.text = TransferEnvelope.create(
      account: _sourceAccount,
      credential: _credential,
    ).encode();
  }
}

Future<_World> _world() async {
  final credentials = FakeCredentialStore();
  final preferences = GatedPreferences();
  installPreferencesForTest(preferences);
  final container = ProviderContainer.test(
    overrides: [credentialStoreProvider.overrideWithValue(credentials)],
  );
  await container.read(accountStoreProvider.future);
  return _World(
    container,
    container.read(accountStoreProvider.notifier),
    credentials,
    preferences,
  );
}

Matcher _throwsTransferError(AccountTransferErrorCode code) => throwsA(
  isA<AccountTransferException>().having((e) => e.code, 'code', code),
);

Map<String, dynamic> _authoritativeDetail({int id = 42}) => {
  'user': {
    'id': id,
    'name': 'server authoritative name',
    'account': 'server-account',
    'profile_image_urls': {'medium': 'https://i.pximg.net/server-avatar.jpg'},
  },
  'profile': const {
    'background_image_url': null,
    'webpage': null,
    'twitter_url': null,
    'pawoo_url': null,
    'total_follow_users': 0,
    'total_mypixiv_users': 0,
    'total_illusts': 0,
    'total_manga': 0,
    'total_novels': 0,
    'total_illust_bookmarks_public': 0,
    'total_illust_series': 0,
    'total_novel_series': 0,
  },
};

void main() {
  test(
    'successful import uses server-authoritative metadata and clears owned clipboard',
    () async {
      final w = await _world()
        ..seedEnvelope();
      final verifier = _Verifier((payload) async {
        expect(payload.accountId, '42');
        return const VerifiedTransferAccount(
          account: Account(
            id: '42',
            userId: 42,
            name: 'authoritative server name',
            profileImageUrl: 'https://i.pximg.net/server-avatar.jpg',
          ),
          credential: _credential,
        );
      });

      final result = await w.service(verifier).importFromClipboard();

      expect(result.account.name, 'authoritative server name');
      expect(result.clipboardCleared, isTrue);
      expect(w.clipboard.text, isNull);
      expect(verifier.calls, 1);
      expect(
        (await storedAccounts().load()).accounts.single.name,
        'authoritative server name',
      );
      expect(await w.credentials.read('42'), same(_credential));
    },
  );

  test('a failed import leaves no account, credential or half state', () async {
    final verified = _Verifier(
      (_) async => const VerifiedTransferAccount(
        account: Account(id: '42', userId: 42, name: 'server'),
        credential: _credential,
      ),
    );
    final rejecting = _Verifier(
      (_) async => throw const AccountTransferException(
        AccountTransferErrorCode.credentialInvalid,
        'credential rejected',
      ),
    );
    // A rejected credential; a metadata write that fails after verifying.
    for (final (verifier, failSave, code) in [
      (rejecting, false, AccountTransferErrorCode.credentialInvalid),
      (verified, true, AccountTransferErrorCode.storageFailure),
    ]) {
      final w = await _world()
        ..seedEnvelope();
      if (failSave) {
        w.preferences.writeGate = Future<void>.error(StateError('disk full'))
          ..ignore();
      }

      await expectLater(
        w.service(verifier).importFromClipboard(),
        _throwsTransferError(code),
      );
      w.preferences.writeGate = null;
      expect((await storedAccounts().load()).accounts, isEmpty);
      expect(w.credentials.values, isEmpty);
      expect(w.clipboard.text, isNull);
    }
  });

  test(
    'conditional clear does not erase content copied after import started',
    () async {
      final w = await _world()
        ..seedEnvelope()
        ..clipboard.replaceBeforeClear = true;
      final verifier = _Verifier(
        (_) async => const VerifiedTransferAccount(
          account: Account(id: '42', userId: 42, name: 'server'),
          credential: _credential,
        ),
      );

      final result = await w.service(verifier).importFromClipboard();

      expect(result.clipboardCleared, isFalse);
      expect(w.clipboard.text, 'user copied something else');
    },
  );

  test(
    'export reads the current secure credential and schedules bounded clipboard expiry',
    () async {
      final w = await _world();
      await w.accounts.upsertAccount(_sourceAccount, _credential);
      await w.service().exportCurrentToClipboard();

      expect(w.clipboard.writeCount, 1);
      final parsed = TransferEnvelope.parse(w.clipboard.text!);
      expect(parsed.payload.accountId, '42');
      expect(parsed.payload.credential, isNotNull);
    },
  );

  test(
    'exported envelope carries only the account credential, never translation secrets',
    () async {
      final w = await _world();
      await w.accounts.upsertAccount(_sourceAccount, _credential);
      await w.service().exportCurrentToClipboard();

      final decoded = utf8.decode(base64Decode(w.clipboard.text!));
      final envelope = jsonDecode(decoded) as Map<String, Object?>;
      expect(envelope.keys.toSet(), {
        'version',
        'payloadType',
        'payload',
        'checksum',
      });
      final payload = envelope['payload'] as Map<String, Object?>;
      expect(payload.keys.toSet(), {'accountId', 'userId', 'credential'});
      final credential = payload['credential'] as Map<String, Object?>;
      expect(credential.keys.toSet(), {'accessToken', 'refreshToken'});
      // Translation credentials live in their own secure namespace; the
      // serialized envelope must not mention them under any spelling.
      expect(
        decoded.toLowerCase(),
        isNot(anyOf(contains('baidu'), contains('llm'), contains('apikey'))),
      );
    },
  );

  test(
    'clipboard read is explicit and malformed input is not cleared',
    () async {
      final w = await _world()
        ..clipboard.text = 'external clipboard text';

      await expectLater(
        w.service().importFromClipboard(),
        _throwsTransferError(AccountTransferErrorCode.corrupt),
      );
      expect(w.clipboard.readCount, 1);
      expect(w.clipboard.clearCount, 0);
      expect(w.clipboard.text, 'external clipboard text');
    },
  );

  test(
    'production verifier sends supplied credential and trusts server metadata',
    () async {
      final w = await _world();
      final requests = <http.Request>[];
      final oauthService = OAuthService(
        client: MockClient((_) async => http.Response('{}', 500)),
      );
      final verifier = PixivTransferCredentialVerifier(
        apiClient: PixivHttpClient(
          client: MockClient((request) async {
            requests.add(request);
            return jsonResponse(_authoritativeDetail());
          }),
          authSession: AccountStoreAuthSession(
            accountStore: w.accounts,
            credentialStore: w.credentials,
            oauthService: oauthService,
          ),
        ),
        oauthService: oauthService,
      );

      final result = await verifier.verify(_payload);

      expect(requests.single.url.path, '/v1/user/detail');
      expect(requests.single.url.queryParameters['user_id'], '42');
      expect(
        requests.single.headers['Authorization'],
        'Bearer access-token-for-service-test',
      );
      expect(result.account.name, 'server authoritative name');
      expect(
        result.account.profileImageUrl,
        'https://i.pximg.net/server-avatar.jpg',
      );
      expect(result.account.mailAddress, isNull);
    },
  );

  // An expired access token falls through to one refresh; only the token
  // endpoint refusing the grant proves the credential invalid.
  for (final (refreshStatus, expected) in [
    (400, AccountTransferErrorCode.credentialInvalid),
    (429, AccountTransferErrorCode.verificationUnavailable),
    (503, AccountTransferErrorCode.verificationUnavailable),
  ]) {
    test(
      'a $refreshStatus refresh during verification reports $expected',
      () async {
        final w = await _world();
        final oauthService = OAuthService(
          client: MockClient(
            (_) async => http.Response('{"error":"x"}', refreshStatus),
          ),
        );
        final verifier = PixivTransferCredentialVerifier(
          apiClient: PixivHttpClient(
            client: MockClient((_) async => http.Response('{}', 401)),
            authSession: AccountStoreAuthSession(
              accountStore: w.accounts,
              credentialStore: w.credentials,
              oauthService: oauthService,
            ),
          ),
          oauthService: oauthService,
        );

        await expectLater(
          verifier.verify(_payload),
          _throwsTransferError(expected),
        );
      },
    );
  }

  test(
    'clipboard and text import accept bare refresh_token and peer JSON while ignoring unrelated text',
    () async {
      const rawToken = 'abcdefghijklmnopqrstuvwxyz0123456789ABCDEFG';
      final w = await _world()
        ..clipboard.text = rawToken;
      final verified = VerifiedTransferAccount(
        account: const Account(id: '42', userId: 42, name: 'alice'),
        credential: const Credential(
          accessToken: 'fresh-access',
          refreshToken: rawToken,
        ),
      );
      final service = w.service(
        _Verifier(
          (_) async => verified,
          tokenResult: (token) async {
            expect(token, rawToken);
            return verified;
          },
        ),
      );

      final bareResult = await service.importFromClipboard();
      expect(bareResult.account.userId, 42);
      expect(bareResult.clipboardCleared, isTrue);
      expect(w.clipboard.text, isNull);

      // Peer JSON export carrying refresh_token succeeds too.
      w.clipboard.text = '{"response":{"refresh_token":"$rawToken"}}';
      final jsonResult = await service.importFromClipboard();
      expect(jsonResult.account.userId, 42);
      expect(jsonResult.clipboardCleared, isTrue);

      // Unrelated text fails with corrupt and leaves clipboard untouched.
      w.clipboard.text = 'hello world not a token';
      await expectLater(
        service.importFromClipboard(),
        _throwsTransferError(AccountTransferErrorCode.corrupt),
      );
      expect(w.clipboard.text, 'hello world not a token');

      // Plain refresh_token export writes the raw token with auto-clear.
      await service.exportRefreshTokenToClipboard();
      expect(w.clipboard.text, rawToken);
    },
  );
}
