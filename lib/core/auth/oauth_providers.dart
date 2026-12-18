import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../network/compat/network_contracts.dart';
import '../network/compat/network_providers.dart';
import '../settings/settings_controller.dart';
import 'oauth_service.dart';

/// Delegates each OAuth token request to the current [PixivNetworkFactory]
/// client so a network-policy rebuild mid-login never disposes [OAuthService]
/// or wipes an active PKCE session held by `LoginWebViewPage`.
final class _LiveOAuthHttpClient extends http.BaseClient {
  _LiveOAuthHttpClient(this._readClient);

  final http.Client Function() _readClient;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _readClient().send(request);
}

final oauthServiceProvider = Provider<OAuthService>((ref) {
  final service = OAuthService(
    client: _LiveOAuthHttpClient(
      () => ref
          .read(pixivNetworkFactoryProvider)
          .client(PixivDestinationPurpose.oauth),
    ),
    languageTag: ref.read(settingsProvider).value?.languageTag ?? 'zh-CN',
  );
  ref.listen(
    settingsProvider.select((async) => async.value?.languageTag ?? 'zh-CN'),
    (_, next) => service.setLanguageTag(next),
  );
  ref.onDispose(service.dispose);
  return service;
});
