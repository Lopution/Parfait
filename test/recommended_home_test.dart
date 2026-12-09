import 'package:parfait/app/ui/ui.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'package:parfait/app/navigation/route_query_codecs.dart';
import 'package:parfait/app/navigation/route_search_facade.dart';
import 'package:parfait/app/widgets/follow_switch_button.dart';
import 'package:parfait/app/widgets/user_preview_row.dart';
import 'package:parfait/core/entity/illust_store.dart';
import 'package:parfait/core/illust/recommended_feed_controller.dart';
import 'package:parfait/core/illust/recommended_repository.dart';
import 'package:parfait/core/mute/mute_models.dart';
import 'package:parfait/core/mute/mute_store.dart';
import 'package:parfait/core/paging/feed_snapshot_store.dart';
import 'package:parfait/core/settings/settings_controller.dart';
import 'package:parfait/core/user/follow_store.dart';
import 'package:parfait/core/user/user_store.dart';
import 'package:parfait/features/home/recommended/recommended_home_page.dart';
import 'package:parfait/features/search/search_result_page.dart';

import 'helpers/fake_account.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/localized_app.dart';
import 'helpers/memory_feed_snapshot_store.dart';
import 'helpers/prompt_host.dart';
import 'helpers/stub_router.dart';
import 'helpers/view_size.dart';

/// Preview works per recommended user: user 1 has four (one R-18), user 2
/// none, user 3 one.
final _userPreviewIllusts = <int, List<Map<String, dynamic>>>{
  1: [
    illustJson(101),
    illustJson(102, xRestrict: 1),
    illustJson(103),
    illustJson(104),
  ],
  3: [illustJson(301)],
};

class _ApiFixture {
  _ApiFixture({this.illustCount = 5});

  final int illustCount;
  bool failRecommended = false;
  final requests = <String>[];

  http.Client build() => MockClient((request) async {
    if (request.url.host != 'app-api.pixiv.net') {
      return http.Response('unknown host', 500);
    }
    final path = request.url.path;
    requests.add('$path?${request.url.query}');
    if (path == '/v1/illust/recommended') {
      if (failRecommended) return http.Response('refresh failed', 500);
      return jsonResponse({
        'illusts': [for (var i = 1; i <= illustCount; i++) illustJson(i)],
        'next_url': null,
      });
    }
    if (path == '/v1/novel/recommended') {
      return jsonResponse({
        'novels': [for (var i = 1; i <= 3; i++) novelJson(i)],
        'next_url': null,
      });
    }
    if (path == '/v1/user/recommended' ||
        path == '/v1/user/following' ||
        path == '/v1/search/user') {
      return jsonResponse({
        'user_previews': [
          for (var i = 1; i <= 3; i++)
            {
              'user': {
                'id': i,
                'name': 'user $i',
                'account': 'user$i',
                'profile_image_urls': {'medium': 'https://i.pximg.net/u$i.png'},
                'is_followed': i == 3,
              },
              'illusts': [...?_userPreviewIllusts[i]],
              'novels': <Object?>[],
            },
        ],
        'next_url': null,
      });
    }
    return http.Response('not found', 404);
  });
}

Future<(ProviderContainer, _ApiFixture)> _makeWorld({
  int illustCount = 5,
}) async {
  final fixture = _ApiFixture(illustCount: illustCount);
  final container = await signedInApiContainer(
    fixture.build(),
    overrides: [
      feedSnapshotStoreProvider.overrideWithValue(MemoryFeedSnapshotStore()),
    ],
  );
  return (container, fixture);
}

Future<void> _pumpHome(WidgetTester tester, ProviderContainer container) async {
  await tester.pumpWidget(
    localizedApp(
      container: container,
      builder: promptHostBuilder,
      home: RecommendedHomePage(),
    ),
  );
  await tester.pump();
  await tester.pump();
  await tester.pumpAndSettle();
}

Future<GoRouter> _pumpRouted(
  WidgetTester tester,
  ProviderContainer container,
  String location, {
  Size? size,
}) async {
  if (size != null) setViewSize(tester, size);
  final router = stubGoRouter(
    location,
    routes: [
      GoRoute(
        path: '/recommended',
        pageBuilder: (context, state) => NoTransitionPage<void>(
          key: state.pageKey,
          child: RecommendedHomePage(
            initialType: recommendedTypeFromQuery(
              state.uri.queryParameters['type'],
            ),
            onTypeChanged: (type) => replaceRecommendedType(context, type),
          ),
        ),
        routes: [stubRoute('user/:userId'), stubRoute('illust/:illustId')],
      ),
      GoRoute(
        path: '/search/results',
        builder: (_, state) =>
            SearchResultPage(query: searchQueryFromState(state)),
      ),
    ],
  );
  await tester.pumpWidget(
    localizedRouterApp(
      router,
      container: container,
      builder: promptHostBuilder,
    ),
  );
  await tester.pump();
  await tester.pump();
  await tester.pumpAndSettle();
  return router;
}

void main() {
  testWidgets('switching to manga requests content_type=manga', (tester) async {
    final (container, fixture) = await _makeWorld();
    await _pumpHome(tester, container);
    await tester.tapAndSettle(find.byType(ParfaitTab).at(1));
    expect(
      fixture.requests,
      contains(
        '/v1/illust/recommended?content_type=manga&include_ranking_illusts=true&filter=for_ios',
      ),
    );
  });

  testWidgets('type is route-driven and a replace keeps the gesture state', (
    tester,
  ) async {
    final (container, fixture) = await _makeWorld();
    final router = await _pumpRouted(
      tester,
      container,
      '/recommended?type=manga',
    );

    // The URL seeds the selected type.
    expect(
      tester
          .widget<RecommendedHomePage>(find.byType(RecommendedHomePage))
          .initialType,
      RecommendedContentType.manga,
    );

    // A tab tap writes back through context.replace — the route rebuild
    // delivers the new initialType while the strip keeps its position.
    await tester.tapAndSettle(
      find.descendant(
        of: find.byType(RecommendedHomePage),
        matching: find.byType(ParfaitTab).at(2),
      ),
    );

    expect(router.state.uri.path, '/recommended');
    expect(router.state.uri.queryParameters['type'], 'novel');
    expect(
      tester
          .widget<RecommendedHomePage>(find.byType(RecommendedHomePage))
          .initialType,
      RecommendedContentType.novel,
    );
    expect(
      tester
          .widget<ParfaitTabBar>(
            find.descendant(
              of: find.byType(RecommendedHomePage),
              matching: find.byType(ParfaitTabBar),
            ),
          )
          .controller!
          .index,
      2,
    );
    expect(
      fixture.requests,
      contains(
        '/v1/novel/recommended?filter=for_android&include_privacy_policy=true&include_ranking_novels=true',
      ),
    );
  });

  group('recommended users', () {
    Finder thumbnail(int id) => find.byWidgetPredicate(
      (widget) =>
          widget is Semantics && widget.properties.label == 'illust $id',
    );

    Future<GoRouter> pumpUsers(
      WidgetTester tester,
      ProviderContainer container, {
      String location = '/recommended?type=user',
    }) => _pumpRouted(tester, container, location, size: const Size(390, 844));

    test('the feed keeps up to three preview works per user', () async {
      final (container, _) = await _makeWorld();

      await container.read(
        recommendedFeedProvider((type: RecommendedContentType.user)).future,
      );

      expect(container.read(userPreviewIdsProvider), {
        1: [101, 102, 103],
        2: <int>[],
        3: [301],
      });
      expect(container.read(illustStoreProvider).get(103)?.title, 'illust 103');
      expect(container.read(illustStoreProvider).get(104), isNull);
    });

    // The recommended users and the artist search results share the row.
    for (final (page, location) in [
      ('recommended', '/recommended?type=user'),
      ('artist search', '/search/results?q=cat&type=user'),
    ]) {
      testWidgets('shows previews, skipping blocked and muted works ($page)', (
        tester,
      ) async {
        final (container, _) = await _makeWorld();
        await container.read(settingsProvider.future);
        await container
            .read(settingsProvider.notifier)
            .patch((s) => s.copyWith(enableLocalBlockR18: true));
        container.read(muteStoreProvider);
        await container
            .read(muteStoreProvider.notifier)
            .muteWork(const MutedWork(illustId: 103));

        await pumpUsers(tester, container, location: location);

        expect(thumbnail(101), findsOneWidget);
        expect(thumbnail(102), findsNothing); // R-18 with the local block on
        expect(thumbnail(103), findsNothing); // muted
        expect(thumbnail(301), findsOneWidget);
        expect(
          tester.getSemantics(thumbnail(101)),
          isSemantics(isButton: true, hasTapAction: true, label: 'illust 101'),
        );
        // A lone preview keeps its third of the row.
        final row = tester.getRect(
          find.ancestor(
            of: find.text('user 3'),
            matching: find.byType(UserPreviewRow),
          ),
        );
        expect(tester.getRect(thumbnail(301)).width, lessThan(row.width / 3));
      });
    }

    testWidgets('follow state comes from the follow store', (tester) async {
      final (container, _) = await _makeWorld();

      await pumpUsers(tester, container);

      Finder followButtonOf(String name) => find.descendant(
        of: find.ancestor(
          of: find.text(name),
          matching: find.byType(UserPreviewRow),
        ),
        matching: find.byType(FollowSwitchButton),
      );
      expect(
        find.descendant(
          of: followButtonOf('user 3'),
          matching: find.text('已关注'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: followButtonOf('user 1'),
          matching: find.text('关注'),
        ),
        findsOneWidget,
      );
      expect(
        container.read(followStoreProvider.notifier).entryOf(3)?.followed,
        isTrue,
      );
    });
  });

  testWidgets('a failed refresh surfaces a snackbar, not only a tail row', (
    tester,
  ) async {
    final (container, fixture) = await _makeWorld();
    await _pumpHome(tester, container);
    expect(shownPrompt, findsNothing);

    fixture.failRecommended = true;
    await container
        .read(
          recommendedFeedProvider((
            type: RecommendedContentType.illust,
          )).notifier,
        )
        .refresh();
    await tester.pump();
    await tester.pump();

    expect(shownPrompt, findsOneWidget);
    expect(find.textContaining('刷新失败'), findsOneWidget);
    expect(
      find.descendant(of: shownPrompt, matching: find.text('重试')),
      findsOneWidget,
    );
  });
}
