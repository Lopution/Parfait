import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../auth/account.dart';
import '../auth/account_store.dart';
import '../auth/credential_store.dart';
import '../auth/oauth_providers.dart';
import '../auth/oauth_service.dart';
import '../auth/token_refresh_gate.dart';
import '../settings/settings_controller.dart';
import 'api_error.dart';
import 'compat/network_contracts.dart';
import 'compat/network_providers.dart';
import 'data_worker.dart';
import 'pixiv_http_client.dart';

/// Production [PixivAuthSession] bridging [PixivHttpClient] to
/// [AccountStore], [CredentialStore], and [OAuthService].
class AccountStoreAuthSession implements PixivAuthSession {
  const AccountStoreAuthSession({
    required AccountStore accountStore,
    required CredentialStore credentialStore,
    required OAuthService oauthService,
  }) : _accountStore = accountStore,
       _credentialStore = credentialStore,
       _oauthService = oauthService;

  final AccountStore _accountStore;
  final CredentialStore _credentialStore;
  final OAuthService _oauthService;

  @override
  Future<String?> usableCurrentAccountId() async =>
      (await _accountStore.resolveState()).usableCurrent?.id;

  @override
  Future<String?> readAccessToken(String accountId) async =>
      (await _credentialStore.read(accountId))?.accessToken;

  @override
  Future<RefreshOutcome> refreshAccount(String accountId) async {
    try {
      final account = await _signedIn(accountId);
      if (account == null) {
        return const RefreshFailed('account removed or signed out');
      }
      final credential = await _credentialStore.read(accountId);
      if (credential == null) {
        return const RefreshFailed('no stored credential');
      }
      final result = await _oauthService.refreshSession(
        credential.refreshToken,
      );
      final saved = await _accountStore.saveRefreshed(
        account.copyWith(
          name: result.profile.name,
          mailAddress: result.profile.mailAddress,
          profileImageUrl: result.profile.profileImageUrl,
          isPremium: result.profile.isPremium,
        ),
        result.credential,
      );
      if (!saved) return const RefreshFailed('account removed during refresh');
      return Refreshed(result.credential.accessToken);
    } on OAuthException catch (error) {
      if (error.rejectsCredential) return RefreshFailed(error);
      // The attempt failed, not the credential: fail this request and keep
      // the account signed in so the next request refreshes again.
      throw _refreshAttemptError(error);
    }
  }

  @override
  Future<void> markReauthRequired(String accountId) =>
      _accountStore.markReauthRequired(accountId);

  Future<Account?> _signedIn(String accountId) async {
    for (final account in (await _accountStore.resolveState()).accounts) {
      if (account.id == accountId) {
        return account.authState == AccountAuthState.reauthRequired
            ? null
            : account;
      }
    }
    return null;
  }

  static ApiError _refreshAttemptError(OAuthException error) =>
      switch (error.statusCode) {
        429 => const ApiRateLimited(null),
        final int code => ApiHttpError(code, error.message),
        null => ApiNetworkError(error.cause ?? error),
      };
}

final pixivHttpClientProvider = Provider<PixivHttpClient>((ref) {
  // C10: the Pixiv API follows the UI language in place so live language
  // changes preserve TokenRefreshGate and 429 cooldowns.
  final client = PixivHttpClient(
    client: ref
        .watch(pixivNetworkFactoryProvider)
        .client(PixivDestinationPurpose.appApi),
    authSession: AccountStoreAuthSession(
      accountStore: ref.watch(accountStoreProvider.notifier),
      credentialStore: ref.watch(credentialStoreProvider),
      oauthService: ref.watch(oauthServiceProvider),
    ),
    languageTag: ref.read(settingsProvider).value?.languageTag ?? 'zh-CN',
    dataWorker: ref.watch(dataWorkerProvider),
  );
  ref.listen(
    settingsProvider.select((async) => async.value?.languageTag ?? 'zh-CN'),
    (_, next) => client.setLanguageTag(next),
  );
  final unregister = ref
      .read(accountLifecycleRegistryProvider)
      .register(
        onAccountRemoved: [(id) async => client.clearRateLimitCooldown(id)],
      );
  ref.onDispose(() {
    unregister();
    client.dispose();
  });
  return client;
});

/// One shared client for third-party HTTP traffic: comment translation,
/// SauceNAO reverse-image search and update APK downloads.
///
/// A single instance keeps connection pools warm and gives tests exactly one
/// override point. Production code never constructs an `http.Client()`
/// inline (C5e); the provider owns the lifecycle.
final thirdPartyHttpClientProvider = Provider<http.Client>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return client;
});

/// dart:io client for resolver/probe-grade traffic (update manifest fetch,
/// DoH lookups and layered connectivity probes).
///
/// `dart:io` is required where `connectionFactory` steering matters; plain
/// third-party calls must use [thirdPartyHttpClientProvider] instead.
final resolverHttpClientProvider = Provider<HttpClient>((ref) {
  final client = HttpClient();
  ref.onDispose(client.close);
  return client;
});
