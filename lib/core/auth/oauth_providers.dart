import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/compat/network_contracts.dart';
import '../network/compat/network_providers.dart';
import '../settings/settings_controller.dart';
import 'oauth_service.dart';

final oauthServiceProvider = Provider<OAuthService>((ref) {
  final service = OAuthService(
    client: ref
        .watch(pixivNetworkFactoryProvider)
        .client(PixivDestinationPurpose.oauth),
    languageTag: ref.read(settingsProvider).value?.languageTag ?? 'zh-CN',
  );
  ref.listen(
    settingsProvider.select((async) => async.value?.languageTag ?? 'zh-CN'),
    (_, next) => service.setLanguageTag(next),
  );
  ref.onDispose(service.dispose);
  return service;
});
