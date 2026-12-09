import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/pixiv_client_identity.dart';
import '../network/http_client_providers.dart';
import '../network/pixiv_http_client.dart';

/// Remote side of the Pixiv browsing-history outbox.
abstract interface class PixivHistoryRemote {
  Future<void> addIllust(int illustId);
}

class _PixivApiHistoryRemote implements PixivHistoryRemote {
  _PixivApiHistoryRemote(this._client);

  final PixivHttpClient _client;

  @override
  Future<void> addIllust(int illustId) async {
    if (illustId <= 0) throw ArgumentError.value(illustId, 'illustId');
    await _client.post(
      PixivClientIdentity.appApiBase.replace(
        path: '/v2/user/browsing-history/illust/add',
      ),
      body: {'illust_ids[]': '$illustId'},
    );
  }
}

final pixivHistoryRemoteProvider = Provider<PixivHistoryRemote>(
  (ref) => _PixivApiHistoryRemote(ref.watch(pixivHttpClientProvider)),
);
