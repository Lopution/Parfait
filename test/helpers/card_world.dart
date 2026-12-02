import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parfait/core/mute/mute_models.dart';
import 'package:parfait/core/mute/mute_store.dart';
import 'package:parfait/core/share/share_service.dart';
import 'package:parfait/core/watchlater/watch_later_repository.dart';
import 'package:parfait/core/watchlater/watch_later_store.dart';

import 'fake_account.dart';

/// HTTP transport recording bookmark calls so the card menu's bookmark
/// adapter can be verified against real wire requests.
class CardApiFixture {
  final List<Uri> posts = [];
  final List<Map<String, String>> postBodies = [];

  /// One-time migration payload for `/v1/mute/list`; tests override to seed
  /// server-side muted tags/users (real Pixiv nested schema).
  Map<String, dynamic> muteList = {
    'muted_tags': <dynamic>[],
    'muted_users': <dynamic>[],
    'mute_limit_count': 1,
  };

  http.Client build() {
    return MockClient((request) async {
      // The card watches MuteStore, whose one-time migration reads /v1/mute/list.
      if (request.method == 'GET' &&
          request.url.path.endsWith('/v1/mute/list')) {
        return jsonResponse(muteList);
      }
      posts.add(request.url);
      Map<String, String> fields;
      try {
        fields = (jsonDecode(request.body) as Map).cast<String, String>();
      } on FormatException {
        fields = Uri.splitQueryString(request.body);
      }
      postBodies.add(fields);
      return jsonResponse({'message': '', 'is_success': true});
    });
  }
}

/// The world, its API fixture and the app's watch-later repository (an
/// in-memory database under `flutter test`).
typedef CardWorld = (ProviderContainer, CardApiFixture, WatchLaterRepository);

Future<CardWorld> makeCardWorld({ShareService? shareService}) async {
  final fixture = CardApiFixture();
  final container = await signedInApiContainer(
    fixture.build(),
    overrides: [
      if (shareService != null)
        shareServiceProvider.overrideWithValue(shareService),
    ],
  );
  return (container, fixture, container.read(watchLaterRepositoryProvider));
}

/// Mutes fixed at [seed], with no account, storage or server behind them.
class SeededMuteStore extends MuteStore {
  SeededMuteStore(this.seed);

  final MuteState seed;

  @override
  MuteState build() => seed;
}
