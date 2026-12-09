import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/compat/network_providers.dart';
import '../network/http_client_providers.dart';
import 'ugoira_export.dart';
import 'ugoira_limits.dart';
import 'ugoira_repository.dart';

/// Optional encoder factory override for deterministic tests; production uses
/// [ImagePackageUgoiraGifEncoder].
final ugoiraGifEncoderFactoryProvider =
    Provider<UgoiraGifEncoder Function(UgoiraLimits limits)?>((_) => null);

final ugoiraRepositoryProvider = Provider<UgoiraRepository>((ref) {
  return UgoiraRepository(
    client: ref.watch(pixivHttpClientProvider),
    transport: ref.watch(pixivMediaTransportProvider),
  );
});
