import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/compat/network_contracts.dart';
import '../network/compat/network_providers.dart';
import 'oauth_service.dart';

final oauthServiceProvider = Provider<OAuthService>(
  (ref) => OAuthService(
    client: ref
        .watch(pixivNetworkFactoryProvider)
        .client(PixivDestinationPurpose.oauth),
  ),
);
