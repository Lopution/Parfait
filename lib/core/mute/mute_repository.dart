import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/pixiv_client_identity.dart';
import '../network/http_client_providers.dart';
import '../network/pixiv_http_client.dart';
import 'mute_models.dart';

/// `/v1/mute/list` payload: server-side muted tags and users plus the
/// account's server mute limit. Used solely for one-time migration into
/// local per-account mute storage.
class MuteListResult {
  const MuteListResult({
    required this.tags,
    required this.users,
    required this.limit,
  });

  final Set<String> tags;
  final Map<int, MutedUser> users;
  final int limit;
}

/// Parses Pixiv's `/v1/mute/list` JSON response (`muted_tags[].tag.name` and
/// `muted_users[].user.{id, name, account, profile_image_urls.medium}`).
///
/// Top-level so [PixivHttpClient.getParsed] can run it on the data worker.
/// Structural mismatches throw [FormatException] so callers see
/// [ApiParseError] instead of a silent `TypeError`.
MuteListResult parseMuteListPayload(Map<String, dynamic> data) {
  final rawTags = data['muted_tags'];
  if (rawTags != null && rawTags is! List) {
    throw const FormatException('muted_tags must be a list');
  }
  final tags = <String>{};
  for (final entry in rawTags as List? ?? const []) {
    if (entry is! Map) {
      throw const FormatException('muted_tags entry must be an object');
    }
    final tagObj = entry['tag'];
    if (tagObj is! Map) {
      throw const FormatException('muted_tags[].tag must be an object');
    }
    final name = tagObj['name'];
    if (name is! String) {
      throw const FormatException('muted_tags[].tag.name must be a string');
    }
    final trimmed = name.trim();
    if (trimmed.isNotEmpty) tags.add(trimmed);
  }

  final rawUsers = data['muted_users'];
  if (rawUsers != null && rawUsers is! List) {
    throw const FormatException('muted_users must be a list');
  }
  final users = <int, MutedUser>{};
  for (final entry in rawUsers as List? ?? const []) {
    if (entry is! Map) {
      throw const FormatException('muted_users entry must be an object');
    }
    final userObj = entry['user'];
    if (userObj is! Map) {
      throw const FormatException('muted_users[].user must be an object');
    }
    final user = MutedUser.fromApiJson(userObj.cast<String, dynamic>());
    users[user.userId] = user;
  }

  final limitRaw = data['mute_limit_count'];
  if (limitRaw != null && limitRaw is! num) {
    throw const FormatException('mute_limit_count must be a number');
  }
  return MuteListResult(
    tags: tags,
    users: users,
    limit: (limitRaw as num?)?.toInt() ?? 0,
  );
}

/// Read-only client over Pixiv's `/v1/mute/list` endpoint for one-time
/// migration into local mute storage. Writes never hit `/v1/mute/edit`.
class MuteRepository {
  MuteRepository(this._client);

  final PixivHttpClient _client;

  Future<MuteListResult> fetchList({CancelToken? cancelToken}) =>
      _client.getParsed(
        PixivClientIdentity.appApiBase.replace(path: '/v1/mute/list'),
        parseMuteListPayload,
        cancelToken: cancelToken,
      );
}

final muteRepositoryProvider = Provider<MuteRepository>(
  (ref) => MuteRepository(ref.watch(pixivHttpClientProvider)),
);
