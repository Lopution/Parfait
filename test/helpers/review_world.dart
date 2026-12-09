import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:parfait/core/auth/account.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/auth/oauth_providers.dart';
import 'package:parfait/core/auth/credential.dart';
import 'package:parfait/core/auth/oauth_service.dart';
import 'package:parfait/core/download/download_manager.dart';
import 'package:parfait/core/download/download_providers.dart';
import 'package:parfait/core/download/download_sink.dart';
import 'package:parfait/core/history/history_models.dart';
import 'package:parfait/core/history/history_repository.dart';
import 'package:parfait/core/illust/illust_detail_controller.dart';
import 'package:parfait/core/image/image_worker_providers.dart';
import 'package:parfait/core/localnovel/local_novel_database.dart';
import 'package:parfait/core/localnovel/local_novel_repository.dart';
import 'package:parfait/core/network/data_worker.dart';
import 'package:parfait/core/network/http_client_providers.dart';
import 'package:parfait/core/network/pixiv_http_client.dart';
import 'package:parfait/core/paging/feed_snapshot_store.dart';
import 'package:parfait/core/platform/accessibility.dart';
import 'package:parfait/core/platform/platform_caps.dart';
import 'package:parfait/core/translation/translation_service.dart';
import 'package:parfait/core/watchlater/watch_later_database.dart';
import 'package:parfait/core/watchlater/watch_later_repository.dart';
import 'package:parfait/core/watchlater/watch_later_store.dart';

import 'api_responses.dart' show appApiTakes;
import 'connectivity_channels.dart';
import 'download_world.dart';
import 'fake_account.dart';
import 'history_world.dart';
import 'illust_fixtures.dart';
import 'image_network.dart';
import 'memory_feed_snapshot_store.dart';
import 'review_device.dart';
import 'review_fixtures.dart';
import 'series_world.dart';
import 'settings_world.dart';
import 'test_preferences.dart';

Uint8List? _cachedPixivisionArticle;
Uint8List _pixivisionArticleBytes() => _cachedPixivisionArticle ??= File(
  'test/fixtures/pixivision/article_10943.html',
).readAsBytesSync();

/// One API response for a path the E2E/smoke world serves.
typedef ReviewResponder = FutureOr<http.Response> Function(Uri url);

/// Builds a 200 JSON response.
ReviewResponder reviewJson(Object? body) =>
    (_) async => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );

/// Never answers — the loading state.
ReviewResponder reviewLoading() =>
    (_) => Completer<http.Response>().future;

/// An empty page of [key] (`illusts`, `novels`, `user_previews`, ...).
ReviewResponder reviewEmpty(String key) =>
    reviewJson({key: const <Object?>[], 'next_url': null});

/// All remote and local providers for real-shell E2E and route-smoke tests.
class ReviewWorld {
  ReviewWorld._(this.container, this.responders);

  final ProviderContainer container;
  final Map<String, ReviewResponder> responders;

  static Future<ReviewWorld> open([
    ReviewSetup setup = const ReviewSetup(),
  ]) async {
    installPreferencesForTest(memoryPreferences());
    PackageInfo.setMockInitialValues(
      appName: 'Parfait',
      packageName: 'io.github.lopution.parfait',
      version: '0.1.0',
      buildNumber: '1',
      buildSignature: '',
    );
    final responders = _defaultResponders()..addAll(setup.api);
    answerConnectivityChannels();

    final transport = FakeTransport();
    for (var i = 0; i < 8; i++) {
      transport.responses.add(
        ScriptedResponse(
          contentLength: 3,
          chunks: [
            [1, 2, 3],
          ],
        ),
      );
    }
    final manager = DownloadManager(
      transport: transport,
      sinkFactory: MemorySinkFactory(),
    );
    for (var i = 0; i < setup.downloadSingles; i++) {
      manager.submit(downloadRequest(100 + i, title: 'download $i'));
    }
    for (var g = 0; g < setup.downloadGroups; g++) {
      manager.submitGroup([
        for (var i = 0; i < 3; i++) downloadRequest(200 + 10 * g + i),
      ]);
    }

    Directory? tmp;
    Directory ensureTmp() => tmp ??= (() {
      final dir = Directory.systemTemp.createTempSync('e2e-stores-');
      addTearDown(() => dir.delete(recursive: true));
      return dir;
    })();

    final watchDb = WatchLaterDatabase();
    final novelDb = LocalNovelDatabase();
    await (watchDb.database, novelDb.database).wait;
    addTearDown(() => (watchDb.close(), novelDb.close()).wait);
    final watchRepo = WatchLaterRepository(database: watchDb);
    for (var i = 0; i < setup.watchlater; i++) {
      await watchRepo.add('100', parseIllust(reviewIllustJson(4000 + i)));
    }
    final novelRepo = LocalNovelRepository(database: novelDb);
    for (var i = 0; i < setup.localNovels; i++) {
      await novelRepo.importBytes(
        fileName: 'local novel $i.txt',
        bytes: utf8.encode('local novel $i ' * 200),
        targetDir: ensureTmp(),
      );
    }

    final credentials = FakeCredentialStore();
    final signedInAccounts = [
      if (setup.signedIn) const Account(id: '100', userId: 100, name: 'tester'),
    ];
    for (final account in signedInAccounts) {
      credentials.seed(
        account.id,
        const Credential(accessToken: 'access-1', refreshToken: 'refresh-1'),
      );
    }
    await seedAccounts(
      signedInAccounts,
      currentId: signedInAccounts.firstOrNull?.id,
    );
    final pixivisionArticle = _pixivisionArticleBytes();
    final clientRef = <PixivHttpClient?>[null];
    final historyRepo = await openHistoryRepository(setup.history);

    final container = ProviderContainer(
      overrides: [
        ...accountProviderOverrides(credentialStore: credentials),
        oauthServiceProvider.overrideWithValue(
          OAuthService(
            client: MockClient(
              (_) async => throw StateError('no token refresh in E2E world'),
            ),
          ),
        ),
        pixivHttpClientProvider.overrideWith((ref) {
          final client = clientRef[0];
          if (client == null) throw StateError('E2E client not wired yet');
          return client;
        }),
        thirdPartyHttpClientProvider.overrideWithValue(
          MockClient(
            (request) async => _reviewImagePath.hasMatch(request.url.path)
                ? http.Response.bytes(onePixelPng, 200)
                : http.Response.bytes(
                    pixivisionArticle,
                    200,
                    headers: {'content-type': 'text/html; charset=utf-8'},
                  ),
          ),
        ),
        illustDetailWebClientProvider.overrideWithValue(
          MockClient((_) async => http.Response('unavailable', 403)),
        ),
        feedSnapshotStoreProvider.overrideWithValue(MemoryFeedSnapshotStore()),
        dataWorkerProvider.overrideWithValue(const InlineDataWorker()),
        historyRepositoryProvider.overrideWithValue(historyRepo),
        watchLaterRepositoryProvider.overrideWithValue(watchRepo),
        localNovelRepositoryProvider.overrideWithValue(novelRepo),
        downloadManagerProvider.overrideWithValue(manager),
        platformCapsProvider.overrideWith(
          (ref) =>
              setup.platformCaps ??
              PlatformCaps.debugSystemOverride ??
              reviewDevice.platformCaps,
        ),
        translationCredentialStoreProvider.overrideWithValue(
          FakeTranslationStore(),
        ),
        appAccessibilityProvider.overrideWithValue(
          const _ReviewAccessibility(),
        ),
        imageWorkerProvider.overrideWithValue(
          inProcessImageWorker(
            () => MockClient(
              (_) async => http.Response.bytes(
                onePixelPng,
                200,
                headers: const {'content-type': 'image/png', 'etag': '"stub"'},
              ),
            ),
          ),
        ),
        ...setup.overrides,
      ],
    );
    final wrongMethods = <String>[];
    addTearDown(
      () => expect(wrongMethods, isEmpty, reason: 'methods the API refuses'),
    );
    clientRef[0] = PixivHttpClient(
      client: MockClient((request) async {
        final path = request.url.path;
        if (!appApiTakes(request.method, path)) {
          wrongMethods.add('${request.method} $path');
          return http.Response('the App API takes no ${request.method}', 405);
        }
        final responder = responders[path];
        if (responder != null) return responder(request.url);
        return http.Response('E2E world has no $path', 404);
      }),
      authSession: AccountStoreAuthSession(
        accountStore: container.read(accountStoreProvider.notifier),
        credentialStore: credentials,
        oauthService: container.read(oauthServiceProvider),
      ),
    );
    await container.read(accountStoreProvider.future);
    addTearDown(container.dispose);
    return ReviewWorld._(container, responders);
  }
}

class ReviewSetup {
  const ReviewSetup({
    this.api = const {},
    this.history = const [],
    this.watchlater = 0,
    this.localNovels = 0,
    this.downloadGroups = 0,
    this.downloadSingles = 0,
    this.signedIn = true,
    this.platformCaps,
    this.overrides = const [],
  });

  final Map<String, ReviewResponder> api;
  final List<HistoryRecord> history;
  final int watchlater;
  final int localNovels;
  final int downloadGroups;
  final int downloadSingles;
  final bool signedIn;
  final PlatformCaps? platformCaps;
  final List<Override> overrides;
}

class _ReviewAccessibility implements AppAccessibility {
  const _ReviewAccessibility();

  @override
  Future<bool> isTouchExplorationEnabled() async => false;

  @override
  Stream<bool> touchExplorationChanges() => Stream.value(false);

  @override
  Future<int> recommendedTimeoutMillis(int baseMs, int contentFlags) async =>
      baseMs;
}

final _reviewImagePath = RegExp(r'\.(jpe?g|png|gif|webp)$');

Map<String, ReviewResponder> _defaultResponders() {
  Map<String, dynamic> work(int id, {String caption = ''}) => reviewIllustJson(
    id,
    bookmarked: (id - 1000) % 12 == 1,
    pageCount: id.isEven ? 3 : 1,
    caption: caption,
  );
  List<Map<String, dynamic>> illusts(int first, int count) => [
    for (var i = 0; i < count; i++) work(first + i),
  ];
  List<Map<String, dynamic>> novels(int first, int count) => [
    for (var i = 0; i < count; i++) reviewNovelJson(first + i),
  ];
  List<Map<String, dynamic>> users(int first, int count) => [
    for (var i = 0; i < count; i++) reviewUserPreviewJson(first + i),
  ];
  final illustFeed = {'illusts': illusts(1000, 12), 'next_url': null};
  final novelFeed = {'novels': novels(2000, 10), 'next_url': null};
  final userFeed = {'user_previews': users(3000, 6), 'next_url': null};
  final bookmarkDetail = reviewJson({
    'bookmark_detail': {
      'is_bookmarked': true,
      'tags': <Object?>[],
      'restrict': 'public',
    },
  });
  final ok = reviewJson(const {});
  final comments = reviewJson({
    'total_comments': 4,
    'comments': [for (var i = 1; i <= 4; i++) reviewCommentJson(i, 1)],
    'next_url': null,
  });
  final replies = reviewJson({
    'comments': [for (var i = 10; i <= 12; i++) reviewCommentJson(i, 1)],
    'next_url': null,
  });
  final popularTags = reviewJson({
    'trend_tags': [for (var i = 0; i < 6; i++) reviewTrendTagJson(i)],
  });
  final trendTags = reviewJson({
    'trend_tags': [for (var i = 0; i < 10; i++) reviewTrendTagJson(i)],
  });

  return {
    '/v1/illust/recommended': (url) {
      final offset = int.parse(url.queryParameters['offset'] ?? '0');
      return reviewJson({
        'illusts': illusts(1000 + offset, 12),
        'next_url': offset < 24
            ? 'https://app-api.pixiv.net/v1/illust/recommended'
                  '?content_type=illust&filter=for_ios&offset=${offset + 12}'
            : null,
      })(url);
    },
    '/v1/illust/ranking': reviewJson(illustFeed),
    '/v1/illust/new': reviewJson(illustFeed),
    '/v2/illust/follow': reviewJson(illustFeed),
    '/v2/illust/mypixiv': reviewJson(illustFeed),
    '/v1/novel/recommended': reviewJson(novelFeed),
    '/v1/novel/ranking': reviewJson(novelFeed),
    '/v1/novel/new': reviewJson(novelFeed),
    '/v1/novel/follow': reviewJson(novelFeed),
    '/v1/novel/mypixiv': reviewJson(novelFeed),
    '/v1/illust/detail': (url) async => reviewJson({
      'illust': work(
        int.parse(url.queryParameters['illust_id'] ?? '1000'),
        caption: [
          '作品说明文字，第一段较长，用来展示简介在收起状态下的截断效果，'
              '以及展开以后完整显示的样子。',
          '第二段：创作花絮与使用说明。',
          '第三段：<a href="https://www.pixiv.net/users/99">作者主页</a>',
          '第四段：感谢观看。',
          '第五段：欢迎收藏。',
        ].join('<br />'),
      ),
    })(url),
    '/v2/illust/related': reviewJson(illustFeed),
    '/v3/illust/comments': comments,
    '/v3/novel/comments': comments,
    '/v2/illust/comment/replies': replies,
    '/v2/novel/comment/replies': replies,
    '/v1/search/illust': reviewJson(illustFeed),
    '/v1/search/novel': reviewJson(novelFeed),
    '/v1/search/user': reviewJson(userFeed),
    '/v1/search/popular-preview/illust': popularTags,
    '/v1/search/popular-preview/novel': popularTags,
    '/v1/trending-tags/illust': trendTags,
    '/v1/trending-tags/novel': trendTags,
    '/v2/search/autocomplete': reviewJson({
      'tags': <Map<String, dynamic>>[
        {'name': 'girl', 'translated_name': '女の子'},
        {'name': 'cat'},
      ],
    }),
    '/v1/user/detail': (url) async => reviewJson(
      reviewUserDetailJson(int.parse(url.queryParameters['user_id'] ?? '99')),
    )(url),
    '/v1/user/illusts': reviewJson(illustFeed),
    '/v1/user/novels': reviewJson(novelFeed),
    '/v1/user/bookmarks/illust': reviewJson(illustFeed),
    '/v1/user/bookmarks/novel': reviewJson(novelFeed),
    '/v2/novel/markers': reviewJson({
      'marked_novels': [
        for (var i = 0; i < 6; i++)
          {
            'novel': reviewNovelJson(2000 + i),
            'novel_marker': {'page': i + 1},
          },
      ],
      'next_url': null,
    }),
    '/v1/user/mypixiv': reviewJson(illustFeed),
    '/v1/user/following': reviewJson(userFeed),
    '/v1/user/follower': reviewJson(userFeed),
    '/v1/user/recommended': reviewJson(userFeed),
    '/v1/user/follow/detail': reviewJson({
      'follow_detail': {'restrict': 'public'},
    }),
    '/v1/user/illust-series': reviewJson({
      'illust_series_details': [
        seriesDetailJson(500),
        seriesDetailJson(501, workCount: 3, title: 'another'),
      ],
      'next_url': null,
    }),
    '/v1/user/bookmark-tags/illust': reviewJson({
      'bookmark_tags': [
        reviewBookmarkTagJson('风景'),
        reviewBookmarkTagJson('猫'),
      ],
    }),
    '/v1/user/bookmark-tags/novel': reviewJson({
      'bookmark_tags': [reviewBookmarkTagJson('长篇')],
    }),
    '/v1/mypixiv/all': reviewJson(userFeed),
    '/v1/illust/series': (url) async => reviewJson({
      'illust_series_detail': seriesDetailJson(
        int.parse(url.queryParameters['illust_series_id'] ?? '500'),
      ),
      'illust_series_first_illust': reviewIllustJson(600),
      'illust_series_latest_illust': reviewIllustJson(611),
      'illusts': illusts(600, 12),
      'next_url': null,
    })(url),
    '/v1/illust-series/illust': reviewJson(const {
      'illust_series_detail': null,
      'illust_series_context': null,
    }),
    '/v2/novel/detail': (url) async => reviewJson(
      reviewNovelDetailJson(
        int.parse(url.queryParameters['novel_id'] ?? '2000'),
      ),
    )(url),
    '/webview/v2/novel': (url) async => http.Response.bytes(
      utf8.encode(
        reviewNovelWebviewHtml(int.parse(url.queryParameters['id'] ?? '2000')),
      ),
      200,
      headers: {'content-type': 'text/html; charset=utf-8'},
    ),
    '/v2/novel/series': reviewJson({
      'novel_series_detail': {
        'id': 77,
        'title': 'series 77',
        'caption': [
          for (var i = 1; i <= 6; i++) 'series caption line $i',
        ].join('\n'),
        'is_original': true,
        'is_concluded': false,
        'content_count': 12,
        'total_character_count': 48000,
        'user': reviewUserJson(99),
        'display_text': 'display text',
        'novel_ai_type': 0,
        'watchlist_added': false,
        'created_at': '2026-01-01T00:00:00+00:00',
        'updated_at': '2026-09-01T00:00:00+00:00',
      },
      'novel_series_first_novel': reviewNovelJson(2000),
      'novel_series_latest_novel': reviewNovelJson(2011),
      'novels': [
        for (final (i, novel) in novels(2000, 12).indexed)
          i == 2
              ? {
                  'id': novel['id'],
                  'title': novel['title'],
                  'visible': false,
                  'content_order': '${i + 1}',
                }
              : {...novel, 'content_order': '${i + 1}'},
      ],
      'next_url': null,
    }),
    '/v1/spotlight/articles': reviewJson({
      'spotlight_articles': [
        for (var i = 101; i <= 104; i++)
          {
            'id': i,
            'title': 'spotlight $i',
            'pure_title': 'pure $i',
            'thumbnail': 'https://i.pximg.net/spotlight/$i.jpg',
            'article_url': 'https://www.pixivision.net/a/$i',
            'publish_date': '2026-09-0${i - 100}',
            'category': 'illust',
            'subcategory_label': 'label $i',
          },
      ],
      'next_url': null,
    }),
    '/v1/mute/list': reviewJson({
      'muted_tags': [
        {
          'tag': {'name': 'muted-tag', 'translated_name': null},
          'is_premium_slot': false,
        },
      ],
      'muted_users': <Map<String, dynamic>>[],
      'mute_limit_count': 1,
    }),
    '/v2/illust/bookmark/add': ok,
    '/v1/illust/bookmark/delete': ok,
    '/v2/illust/bookmark/detail': bookmarkDetail,
    '/v2/novel/bookmark/add': ok,
    '/v1/novel/bookmark/delete': ok,
    '/v1/novel/marker/add': ok,
    '/v1/novel/marker/delete': ok,
    '/v2/novel/bookmark/detail': bookmarkDetail,
    '/v1/user/follow/add': ok,
    '/v1/user/follow/delete': ok,
    '/v1/user/profile/edit': ok,
    '/v1/illust/comment/add': reviewJson({'comment': reviewCommentJson(99, 1)}),
    '/v1/illust/comment/delete': ok,
    '/v1/novel/comment/add': reviewJson({'comment': reviewCommentJson(99, 1)}),
    '/v1/novel/comment/delete': ok,
    '/v1/user/ai-show-settings': reviewJson({'show_ai': true}),
    '/v1/user/ai-show-settings/edit': reviewJson({'show_ai': true}),
    '/v1/user/restricted-mode-settings': reviewJson({
      'is_restricted_mode_enabled': false,
    }),
    '/v1/ugoira/metadata': reviewJson({
      'ugoira_metadata': {
        'frames': [
          {'file': '0.jpg', 'delay': 100},
        ],
        'zip_urls': {'medium': 'https://i.pximg.net/ugoira.zip'},
      },
    }),
    '/v1/watchlist/manga': reviewJson({
      'series': [for (var i = 1; i <= 3; i++) reviewWatchlistJson(i)],
      'next_url': null,
    }),
    '/v1/watchlist/novel': reviewJson({
      'series': [for (var i = 10; i <= 12; i++) reviewWatchlistJson(i)],
      'next_url': null,
    }),
    '/v2/user/browsing-history/illust/add': ok,
    '/v1/illust/prime': ok,
  };
}
