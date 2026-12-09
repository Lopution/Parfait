import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/navigation/routes.dart';
import 'package:parfait/app/pixiv_image.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/feed/illust_pager_source.dart';
import 'package:parfait/app/widgets/skeleton/func_skeleton.dart';
import 'package:parfait/core/auth/account.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/auth/oauth_providers.dart';
import 'package:parfait/core/auth/credential.dart';
import 'package:parfait/core/auth/oauth_service.dart';
import 'package:parfait/core/bookmark/bookmark_models.dart';
import 'package:parfait/core/history/history_database.dart';
import 'package:parfait/core/history/history_repository.dart';
import 'package:parfait/core/illust/ranking_repository.dart';
import 'package:parfait/core/illust/recommended_repository.dart';
import 'package:parfait/core/network/http_client_providers.dart';
import 'package:parfait/core/network/pixiv_http_client.dart';
import 'package:parfait/core/novel/reader_settings.dart';
import 'package:parfait/core/search/search_models.dart';
import 'package:parfait/features/history/history_page.dart';
import 'package:parfait/features/home/recommended/recommended_home_page.dart';
import 'package:parfait/features/illust/detail/illust_detail_page.dart';
import 'package:parfait/features/illust/detail/illust_detail_pager_page.dart';
import 'package:parfait/features/illust/viewer/image_viewer_page.dart';
import 'package:parfait/features/profile/bookmark_tag_feed_page.dart';
import 'package:parfait/features/ranking/ranking_page.dart';
import 'package:parfait/features/search/search_page.dart';
import 'package:parfait/features/settings/settings_page.dart';
import 'package:parfait/l10n/app_localizations.dart';
import 'package:parfait/l10n/app_localizations_delegates.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'helpers/api_responses.dart';
import 'helpers/fake_account.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/pixiv_router.dart';
import 'helpers/search_world.dart';

http.Response _emptyFeed() => jsonResponse(pageJson('illusts', const []));

Widget _routerApp(
  GoRouter router, {
  Future<http.Response> Function(http.Request)? httpHandler,
  http.Client? transport,
  HistoryRepository? history,
}) => ProviderScope(
  overrides: [
    if (history != null) historyRepositoryProvider.overrideWithValue(history),
    ...accountProviderOverrides(
      credentialStore: FakeCredentialStore(
        values: const {
          'account': Credential(
            accessToken: 'access-token',
            refreshToken: 'refresh-token',
          ),
        },
      ),
    ),
    oauthServiceProvider.overrideWithValue(
      OAuthService(client: MockClient((_) async => http.Response('{}', 400))),
    ),
    if (httpHandler != null ? MockClient(httpHandler) : transport
        case final client?)
      pixivHttpClientProvider.overrideWith(
        (ref) => PixivHttpClient(
          client: client,
          authSession: AccountStoreAuthSession(
            accountStore: ref.read(accountStoreProvider.notifier),
            credentialStore: ref.read(credentialStoreProvider),
            oauthService: ref.read(oauthServiceProvider),
          ),
        ),
      ),
  ],
  child: MaterialApp.router(
    restorationScopeId: 'parfait',
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('zh', 'CN'),
    routerConfig: router,
  ),
);

Future<GoRouter> _pumpRestorable(
  WidgetTester tester,
  String location, {
  Future<http.Response> Function(http.Request)? httpHandler,
  http.Client? transport,
  HistoryRepository? history,
  Duration? wait = const Duration(milliseconds: 100),
  bool settle = false,
}) async {
  final router = pixivRouter(location);
  await tester.pumpWidget(
    _routerApp(
      router,
      httpHandler: httpHandler,
      transport: transport,
      history: history,
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    if (wait != null) await tester.pump(wait);
  }
  return router;
}

void _zeroVisibilityInterval() {
  VisibilityDetectorController.instance.updateInterval = Duration.zero;
  addTearDown(
    () => VisibilityDetectorController.instance.updateInterval = const Duration(
      milliseconds: 500,
    ),
  );
}

void main() {
  setUp(
    () => seedAccounts(const [
      Account(id: 'account', userId: 1, name: 'tester'),
    ], currentId: 'account'),
  );

  testWidgets('restores the active search branch and its nested route', (
    tester,
  ) async {
    final router = await _pumpRestorable(
      tester,
      '/search/input?q=cat&type=illust',
      transport: PixivApi({...shellRoutes, ...SearchApi().routes}).client,
      wait: const Duration(milliseconds: 300),
    );

    expect(router.state.uri.path, '/search/input');
    expect(router.state.uri.queryParameters, {'q': 'cat', 'type': 'illust'});
    expect(find.byType(SearchInputPage), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'cat',
    );

    await tester.tap(find.text('小说'));
    await tester.pumpAndSettle();

    expect(router.state.uri.queryParameters, {'q': 'cat', 'type': 'novel'});
    expect(
      tester.widget<SearchInputPage>(find.byType(SearchInputPage)).initialType,
      SearchResultType.novel,
    );

    await tester.restartAndRestore();
    await tester.pump();

    expect(router.state.uri.path, '/search/input');
    expect(router.state.uri.queryParameters, {'q': 'cat', 'type': 'novel'});
    expect(find.byType(SearchInputPage), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'cat',
    );
  });

  testWidgets('replaces and restores the selected ranking mode', (
    tester,
  ) async {
    final router = await _pumpRestorable(
      tester,
      '/ranking?mode=week&date=2025-10-01',
      httpHandler: (_) async => _emptyFeed(),
    );

    RankingPage page() => tester.widget(find.byType(RankingPage));
    expect(page().initialMode, RankingMode.week);

    await tester.ensureVisible(find.byType(ParfaitTab).at(9));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ParfaitTab).at(9));
    await tester.pumpAndSettle();

    expect(router.state.uri.path, '/ranking');
    expect(router.state.uri.queryParameters['mode'], 'weekR18');
    expect(router.state.uri.queryParameters['date'], '2025-10-01');
    expect(page().initialMode, RankingMode.weekR18);
    expect(page().date, DateTime(2025, 10, 1));

    await tester.restartAndRestore();
    await tester.pump();

    expect(router.state.uri.path, '/ranking');
    expect(router.state.uri.queryParameters['mode'], 'weekR18');
    expect(router.state.uri.queryParameters['date'], '2025-10-01');
    expect(page().initialMode, RankingMode.weekR18);
    expect(page().date, DateTime(2025, 10, 1));
  });

  testWidgets('replaces and restores the recommended content type', (
    tester,
  ) async {
    final router = await _pumpRestorable(
      tester,
      '/recommended?type=manga',
      httpHandler: (_) async => _emptyFeed(),
    );
    RecommendedHomePage page() =>
        tester.widget(find.byType(RecommendedHomePage));
    expect(page().initialType, RecommendedContentType.manga);

    await tester.tap(find.text('插画'));
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/recommended');
    expect(router.state.uri.queryParameters['type'], 'illust');
    expect(page().initialType, RecommendedContentType.illust);

    await tester.restartAndRestore();
    await tester.pump();

    expect(router.state.uri.path, '/recommended');
    expect(router.state.uri.queryParameters['type'], 'illust');
    expect(page().initialType, RecommendedContentType.illust);
  });

  testWidgets('restores the bookmark tag feed tag and restrict', (
    tester,
  ) async {
    final router = await _pumpRestorable(
      tester,
      '/recommended/bookmarks/tag?tag=cat&restrict=private',
      httpHandler: (_) async => _emptyFeed(),
    );
    BookmarkTagFeedPage page() =>
        tester.widget(find.byType(BookmarkTagFeedPage));
    expect(page().tag, 'cat');
    expect(page().restrict, BookmarkRestrict.private);
    expect(router.state.uri.queryParameters['tag'], 'cat');
    expect(router.state.uri.queryParameters['restrict'], 'private');

    await tester.pumpAndSettle();
    await tester.restartAndRestore();
    await tester.pumpAndSettle();

    expect(page().tag, 'cat');
    expect(page().restrict, BookmarkRestrict.private);
  });

  testWidgets('restores a representative feed offset', (tester) async {
    final search = SearchApi(trendingTagCount: 30);
    await _pumpRestorable(
      tester,
      '/search',
      transport: PixivApi({...shellRoutes, ...search.routes}).client,
      settle: true,
    );

    ScrollPosition home() => tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byKey(const PageStorageKey('search-home-illust')),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    home().jumpTo(260);
    await tester.pump();
    expect(home().pixels, 260);

    search
      ..trendingGate = Completer()
      ..trendingRequests.clear();
    await tester.restartAndRestore();
    await tester.pump(const Duration(seconds: 1));
    final restored = home();
    expect(search.trendingRequests, contains('illust'));
    expect(find.byType(FuncSkeleton), findsOneWidget);
    expect(restored.pixels, 260);

    final size = tester.view.physicalSize;
    tester.view.physicalSize = Size(size.width, size.height * 2);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pump(const Duration(seconds: 1));
    expect(restored.pixels, 260);
    tester.view.resetPhysicalSize();

    search.trendingGate!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(FuncSkeleton), findsNothing);
    expect(restored.pixels, 260);
  });

  testWidgets('viewer page replacement survives route restoration', (
    tester,
  ) async {
    final router = await _pumpRestorable(
      tester,
      '/recommended',
      wait: null,
      httpHandler: (request) async => request.url.path == '/v1/illust/detail'
          ? jsonResponse({
              'illust': illustJson(42, pageCount: 2, withMetaPages: true),
            })
          : _emptyFeed(),
    );
    unawaited(
      router.push(
        '/recommended/illust/42/viewer/0?quality=original',
        extra: ImageViewerRouteExtra(
          urls: const [
            'https://i.pximg.net/42/p0/original.jpg',
            'https://i.pximg.net/42/p1/original.jpg',
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ImageViewerPage), findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);

    await tester.fling(find.byType(PageView), const Offset(-300, 0), 1000);
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/recommended/illust/42/viewer/1');
    expect(find.text('2 / 2'), findsOneWidget);

    await tester.restartAndRestore();
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/recommended/illust/42/viewer/1');
    expect(find.text('2 / 2'), findsOneWidget);
  });

  testWidgets(
    'a novel image shows and opens its work page; a lost one says so',
    (tester) async {
      await SharedPreferencesAsync().setString(
        'parfait.novel.reader_settings.v1',
        jsonEncode(
          const NovelReaderSettings(pageTurn: NovelPageTurn.pages).toJson(),
        ),
      );
      _zeroVisibilityInterval();
      final historyDatabase = HistoryDatabase();
      final history = HistoryRepository(database: historyDatabase);
      final router = await _pumpRestorable(
        tester,
        '/recommended/novel/7',
        history: history,
        settle: true,
        httpHandler: (request) async => switch (request.url.path) {
          '/v2/novel/detail' => jsonResponse({'novel': novelJson(7)}),
          '/webview/v2/novel' => http.Response.bytes(
            utf8.encode(_illustratedNovelHtml),
            200,
            headers: {'content-type': 'text/html'},
          ),
          '/v1/illust/detail'
              when request.url.queryParameters['illust_id'] == '42' =>
            jsonResponse({
              'illust': illustJson(42, pageCount: 2, withMetaPages: true),
            }),
          '/v1/illust/detail' => http.Response('{}', 404),
          _ => _emptyFeed(),
        },
      );

      Future<void> tap(double x) async {
        await tester.tapAt(Offset(x, 300));
        await tester.pumpAndSettle();
      }

      Future<void> tapImageOnNextPage() async {
        await tap(790);
        await tap(400);
      }

      await tap(790);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is PixivImage &&
              widget.url == 'https://i.pximg.net/42/p1/l.jpg',
        ),
        findsOneWidget,
      );
      await tap(400);
      expect(router.state.uri.path, '/recommended/illust/42/viewer/1');
      expect(find.text('2 / 2'), findsOneWidget);

      router.pop();
      await tester.pumpAndSettle();
      await tapImageOnNextPage();
      expect(router.state.uri.path, '/recommended/novel/7/image/5');
      expect(
        tester.widget<ImageViewerPage>(find.byType(ImageViewerPage)).urls,
        ['https://i.pximg.net/u5-original.png'],
      );

      router.pop();
      await tester.pumpAndSettle();
      for (var page = 3; page <= 4; page++) {
        await tapImageOnNextPage();
        expect(find.text('插图已删除或不可见'), findsOneWidget);
        expect(router.state.uri.path, '/recommended/novel/7');
        await tap(400);
      }
      await tester.pumpWidget(const SizedBox());
      history.dispose();
      await historyDatabase.close();
    },
  );

  testWidgets('a viewer whose work failed to load offers a retry', (
    tester,
  ) async {
    var detailStatus = 503;
    await _pumpRestorable(
      tester,
      '/recommended/illust/42/viewer/1?quality=original',
      settle: true,
      httpHandler: (request) async {
        if (request.url.path != '/v1/illust/detail') return _emptyFeed();
        if (detailStatus != 200) {
          return http.Response('<html>busy</html>', detailStatus);
        }
        return jsonResponse({
          'illust': illustJson(42, pageCount: 2, withMetaPages: true),
        });
      },
    );

    Finder inViewer(Finder finder) =>
        find.descendant(of: find.byType(ImageViewerPage), matching: finder);
    expect(inViewer(find.text('作品加载失败')), findsOneWidget);
    expect(inViewer(find.byType(ParfaitBackButton)), findsOneWidget);

    detailStatus = 200;
    await tester.tap(inViewer(find.text('重试')));
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
  });

  testWidgets('a restored pager opens the work it settled on', (tester) async {
    _zeroVisibilityInterval();
    final historyDatabase = HistoryDatabase();
    final history = HistoryRepository(database: historyDatabase);
    final router = await _pumpRestorable(
      tester,
      '/recommended',
      history: history,
      wait: null,
      httpHandler: (request) async => request.url.path == '/v1/illust/detail'
          ? jsonResponse({
              'illust': illustJson(
                int.parse(request.url.queryParameters['illust_id']!),
              ),
            })
          : _emptyFeed(),
    );
    final source = IllustPagerSource()..update(const [42, 43]);
    unawaited(
      router.push(
        '/recommended/illust/42',
        extra: IllustRouteExtra(pagerSource: source),
      ),
    );
    await tester.pumpAndSettle();
    final pager = find
        .descendant(
          of: find.byType(IllustDetailPagerPage),
          matching: find.byType(PageView),
        )
        .first;

    await tester.flingFrom(
      tester.getTopLeft(pager) + const Offset(195, 200),
      const Offset(-260, 0),
      900,
    );
    await tester.pumpAndSettle();
    await tester.pump(IllustDetailPagerPage.activeDwell);
    expect(tester.widget<PageView>(pager).controller!.page, 1);

    await tester.restartAndRestore();
    await tester.pumpAndSettle();

    expect(router.state.uri.path, '/recommended/illust/42');
    expect(find.byType(IllustDetailPagerPage), findsNothing);
    expect(
      tester.widget<IllustDetailPage>(find.byType(IllustDetailPage)).illustId,
      43,
    );

    await tester.pumpWidget(const SizedBox());
    history.dispose();
    await historyDatabase.close();
  });

  for (final (path, type) in [
    ('/settings/history', HistoryPage),
    ('/settings/motion', MotionSettingsPage),
  ]) {
    testWidgets('restores $path on the settings stack', (tester) async {
      final router = await _pumpRestorable(
        tester,
        path,
        wait: const Duration(milliseconds: 300),
      );
      expect(router.state.uri.path, path);
      expect(find.byType(type), findsOneWidget);

      await tester.restartAndRestore();
      await tester.pump();
      expect(router.state.uri.path, path);
      expect(find.byType(type), findsOneWidget);
    });
  }
}

const _illustratedNovelHtml = '''
<script>
Object.defineProperty(window, 'pixiv', {value: {
  "novel": {
    "id": "7",
    "text": "[pixivimage:42-2]\\n[uploadedimage:5]\\n[pixivimage:43]\\n[uploadedimage:6]",
    "images": {"5": {"urls": {
      "1200x1200": "https://i.pximg.net/u5.png",
      "original": "https://i.pximg.net/u5-original.png"
    }}},
    "illusts": {
      "42-2": {"illust": {"images": {"medium": "https://i.pximg.net/42-2.jpg"}}}
    }
  }
}, configurable: true, writable: true});
</script>
''';
