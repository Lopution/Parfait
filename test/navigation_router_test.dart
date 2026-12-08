import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/icons/app_icons.dart';
import 'package:parfait/app/navigation/routes.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/func_bottom_nav.dart';
import 'package:parfait/core/bookmark/bookmark_models.dart';
import 'package:parfait/core/navigation/home_destination.dart';
import 'package:parfait/core/platform/platform_caps.dart';
import 'package:parfait/core/search/search_models.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/core/settings/arrangement.dart';
import 'package:parfait/core/user/user_repository.dart';
import 'package:parfait/features/bookmark/bookmark_tags_page.dart';
import 'package:parfait/features/home/home_page.dart';
import 'package:parfait/features/home/recommended/recommended_home_page.dart';
import 'package:parfait/features/novel/novel_page.dart';
import 'package:parfait/features/ranking/ranking_page.dart';
import 'package:parfait/features/search/search_page.dart';
import 'package:parfait/features/search/search_result_page.dart';
import 'package:parfait/features/search/tag_search_page.dart';
import 'package:parfait/features/settings/me_dashboard_page.dart';
import 'package:parfait/features/settings/settings_catalog.dart';
import 'package:parfait/features/settings/settings_page.dart';

import 'helpers/localized_app.dart';
import 'helpers/pixiv_router.dart';
import 'helpers/platform_channels.dart';
import 'helpers/prompt_host.dart';
import 'helpers/settings_world.dart';
import 'helpers/view_size.dart';

final _shellBar = find.descendant(
  of: find.byType(FuncShellBottomNav),
  matching: find.byType(FuncBottomNav),
);

final _rootCopy = find.descendant(
  of: find.byType(BranchRootScaffold),
  matching: find.byType(FuncBottomNav),
);

Future<void> _pumpMs(WidgetTester tester, int ms, {int times = 1}) async {
  await tester.pump();
  for (var i = 0; i < times; i++) {
    await tester.pump(Duration(milliseconds: ms));
  }
}

Future<GoRouter> _pumpRouter(
  WidgetTester tester,
  String location, {
  List<Override> overrides = const [],
  TransitionBuilder? builder,
  Size? viewSize,
  int waitMs = 100,
}) async {
  if (viewSize != null) setViewSize(tester, viewSize);
  final router = pixivRouter(location);
  await tester.pumpWidget(
    localizedRouterApp(router, overrides: overrides, builder: builder),
  );
  await _pumpMs(tester, waitMs);
  return router;
}

void main() {
  final exitInterruptions =
      <String, Future<void> Function(WidgetTester, GoRouter)>{
        'the window closes': (tester, router) async {
          await tester.pump(homeExitWindow);
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.text('再按一次退出'), findsNothing, reason: 'hint goes too');
        },
        'a page opens': (tester, router) async {
          unawaited(router.push('/recommended/history'));
          await tester.pump(const Duration(milliseconds: 600));
          await tester.binding.handlePopRoute();
          await tester.pump(const Duration(milliseconds: 600));
        },
        'an overlay opens': (tester, router) async {
          unawaited(router.push('/reverse-image'));
          await tester.pump(const Duration(milliseconds: 600));
          await tester.binding.handlePopRoute();
          await tester.pump(const Duration(milliseconds: 600));
        },
        'the app leaves the foreground': (tester, router) async {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.hidden,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.text('再按一次退出'), findsNothing, reason: 'not left up');
        },
        'the branch changes': (tester, router) async {
          router.go('/ranking');
          await tester.pump(const Duration(milliseconds: 600));
          await tester.binding.handlePopRoute();
          await tester.pump(const Duration(milliseconds: 600));
          expect(router.state.uri.path, '/recommended');
        },
      };

  testWidgets(
    'a second back at the start exits; interruptions reset the hint',
    (tester) async {
      final exits = <MethodCall>[];
      mockMethodChannel(SystemChannels.platform, (call) async {
        if (call.method == 'SystemNavigator.pop') exits.add(call);
        return null;
      });
      final router = await _pumpRouter(
        tester,
        '/recommended',
        overrides: [
          platformCapsProvider.overrideWithValue(
            const PlatformCaps(isAndroid: true),
          ),
        ],
        builder: promptHostBuilder,
      );
      Future<void> back() async {
        await tester.binding.handlePopRoute();
        await tester.pump();
      }

      await back();
      expect(find.text('再按一次退出'), findsOneWidget);
      expect(exits, isEmpty);
      await back();
      expect(exits, hasLength(1));

      for (final MapEntry(key: name, value: interrupt)
          in exitInterruptions.entries) {
        await back();
        await interrupt(tester, router);
        await back();
        expect(find.text('再按一次退出'), findsOneWidget, reason: 'after $name');
        expect(exits, hasLength(1), reason: 'after $name a back starts over');
        await tester.pump(homeExitWindow);
        await tester.pump(const Duration(milliseconds: 400));
      }
    },
  );

  testWidgets('a novel opened at a page carries it in memory, not the '
      'location', (tester) async {
    final router = await _pumpRouter(tester, '/ranking');
    unawaited(
      openNovel(tester.element(find.byType(RankingPage)), 5, atPixivPage: 3),
    );
    await _pumpMs(tester, 400);
    expect(router.state.uri.toString(), '/ranking/novel/5');
    NovelPage page() => tester.widget(find.byType(NovelPage));
    expect(page().atPixivPage, 3);

    router.go('/ranking/novel/6');
    await _pumpMs(tester, 400, times: 2);
    expect(page().atPixivPage, isNull);

    router.go('/ranking');
    await _pumpMs(tester, 500, times: 2);
    unawaited(openNovel(tester.element(find.byType(RankingPage)), 5));
    await _pumpMs(tester, 500, times: 2);
    for (final nextId in const [6, 7]) {
      unawaited(
        openNovel(
          tester.element(find.byType(NovelPage)),
          nextId,
          replaceCurrent: true,
        ),
      );
      await _pumpMs(tester, 500, times: 2);
    }
    expect(router.state.uri.toString(), '/ranking/novel/7');
    router.pop();
    await _pumpMs(tester, 500, times: 2);
    expect(router.state.uri.toString(), '/ranking');
  });

  testWidgets('tag search stays on the stack it was opened from', (
    tester,
  ) async {
    final router = await _pumpRouter(tester, '/ranking');
    expect(find.byType(RankingPage), findsOneWidget);

    unawaited(openTagSearch(tester.element(find.byType(RankingPage)), '猫'));
    await _pumpMs(tester, 400);

    expect(router.state.uri.path, '/ranking/tag/%E7%8C%AB');
    expect(find.byType(TagSearchPage), findsOneWidget);
    expect(find.byType(RankingPage, skipOffstage: false), findsOneWidget);
    expect(find.byType(SearchHomePage), findsNothing);

    await tester.binding.handlePopRoute();
    await _pumpMs(tester, 400);
    expect(router.state.uri.path, '/ranking');
    expect(find.byType(RankingPage), findsOneWidget);
  });

  testWidgets('search input and results stay on the requesting stack', (
    tester,
  ) async {
    final router = await _pumpRouter(tester, '/ranking');
    final ranking = find.byType(RankingPage);

    unawaited(openSearchInput(tester.element(ranking), initialKeyword: '猫'));
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/ranking/search/input');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/ranking');

    unawaited(
      openSearchResults(
        tester.element(ranking),
        const IllustSearchQuery(keyword: '猫'),
      ),
    );
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/ranking/search/results');
    expect(find.byType(SearchResultPage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(router.state.uri.path, '/ranking');
  });

  testWidgets('branch pushes are rejected outside the visible branch', (
    tester,
  ) async {
    final router = await _pumpRouter(tester, '/recommended');
    expect(pushStaysInStack(router, '/recommended/illust/1'), isTrue);
    expect(pushStaysInStack(router, '/ranking/illust/1'), isFalse);
    expect(pushStaysInStack(router, '/downloads'), isTrue);

    router.go('/recommended/illust/1/viewer/0');
    await tester.pumpAndSettle();
    expect(pushStaysInStack(router, '/recommended/illust/2'), isFalse);
  });

  testWidgets('a pushed branch route covers the bar and hands it back', (
    tester,
  ) async {
    final router = await _pumpRouter(
      tester,
      '/recommended',
      viewSize: const Size(390, 844),
      waitMs: 400,
    );

    expect(_shellBar, findsOneWidget);
    expect(_rootCopy, findsNothing);
    final resting = tester.getRect(_shellBar);
    expect(resting.bottom, 844);

    unawaited(router.push('/recommended/history'));
    await _pumpMs(tester, 16);
    expect(_shellBar, findsNothing);
    expect(tester.getRect(_rootCopy).top, resting.top);
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await _pumpMs(tester, 100);
    expect(_shellBar, findsNothing);
    expect(tester.getRect(_rootCopy).top, resting.top);
    await tester.pumpAndSettle();

    expect(router.state.uri.path, '/recommended');
    expect(_rootCopy, findsNothing);
    expect(tester.getRect(_shellBar), resting);
  });

  testWidgets('removing a branch popup without pop hands the bottom bar back', (
    tester,
  ) async {
    await _pumpRouter(
      tester,
      '/recommended',
      viewSize: const Size(390, 844),
      waitMs: 400,
    );
    expect(_shellBar, findsOneWidget);
    expect(_rootCopy, findsNothing);

    final branchContext = tester.element(find.byType(RecommendedHomePage));
    final navigator = Navigator.of(branchContext);
    final popup = DialogRoute<void>(
      context: branchContext,
      builder: (_) => const SizedBox.square(dimension: 80),
    );
    unawaited(navigator.push<void>(popup));
    await tester.pumpAndSettle();
    expect(_shellBar, findsNothing);
    expect(_rootCopy, findsOneWidget);

    navigator.removeRoute(popup);
    await tester.pumpAndSettle();
    expect(_rootCopy, findsNothing);
    expect(_shellBar, findsOneWidget);
  });

  testWidgets(
    'downloads return to branch, overlay, and self origins with one home shell',
    (tester) async {
      setViewSize(tester, const Size(390, 844));
      setDisplaySize(tester, const Size(390, 844));
      for (final origin in const ['/recommended', '/me', '/downloads']) {
        final overlay = origin != '/recommended';
        final router = await _pumpRouter(
          tester,
          overlay ? '/recommended' : origin,
        );
        if (overlay) {
          unawaited(router.push<void>(origin));
          await tester.pumpAndSettle();
        }
        unawaited(
          openDownloadTasks(tester.element(find.byType(ParfaitScaffold).last)),
        );
        await tester.pumpAndSettle();
        expect(router.state.uri.path, '/downloads', reason: origin);
        expect(find.byType(DownloadTasksPage), findsOneWidget, reason: origin);
        expect(
          find.byType(StatefulNavigationShell, skipOffstage: false),
          findsOneWidget,
          reason: origin,
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(router.state.uri.path, origin, reason: origin);
        expect(tester.takeException(), isNull, reason: origin);
      }
    },
  );

  testWidgets('bookmark tag route restores and writes its kind and restrict '
      'query', (tester) async {
    final router = await _pumpRouter(
      tester,
      '/recommended/bookmarks/tags?restrict=private',
    );
    expect(router.state.uri.queryParameters['restrict'], 'private');
    expect(find.byType(BookmarkTagsPage), findsOneWidget);
    BookmarkTagsPage page() => tester.widget(find.byType(BookmarkTagsPage));
    expect(page().kind, BookmarkEntityType.illust);
    int selectedTab() => tester
        .widget<ParfaitTabBar>(
          find.descendant(
            of: find.byType(BookmarkTagsPage),
            matching: find.byType(ParfaitTabBar),
          ),
        )
        .controller!
        .index;
    expect(selectedTab(), 1);

    unawaited(
      openBookmarkTags(
        tester.element(find.byType(BookmarkTagsPage)),
        kind: BookmarkEntityType.novel,
        restrict: UserRestrict.public,
      ),
    );
    await tester.pumpAndSettle();
    expect(router.state.uri.queryParameters['restrict'], 'public');
    expect(router.state.uri.queryParameters['kind'], 'novel');
    expect(selectedTab(), 0);
    expect(page().kind, BookmarkEntityType.novel);
  });

  group('bottom bar arrangement', () {
    const shown = [
      HomeDestination.ranking,
      HomeDestination.newWorks,
      HomeDestination.me,
    ];
    Future<AppSettings> stored() => storedSettings().load();
    Finder onBar(IconData icon) =>
        find.descendant(of: _shellBar, matching: find.byIcon(icon));

    testWidgets('a rearranged bar starts, goes back and reaches hidden pages', (
      tester,
    ) async {
      await seedSettings(
        baseTestSettings().copyWith(
          homeArrangement: const Arrangement(
            shown: shown,
            hidden: [HomeDestination.recommended, HomeDestination.search],
          ).toEntries((d) => d.name),
          homeStartPage: homeStartLastUsed,
          lastHomeDestination: HomeDestination.newWorks.name,
        ),
      );
      final router = await _pumpRouter(
        tester,
        '/settings',
        viewSize: const Size(390, 844),
        builder: promptHostBuilder,
      );
      router.go('/');
      await _pumpMs(tester, 400);
      expect(router.state.uri.path, '/new');
      expect(onBar(AppIcons.home), findsNothing);
      expect(onBar(AppIcons.search), findsNothing);
      final xs = [
        for (final d in shown)
          tester
              .getCenter(
                onBar(
                  d == HomeDestination.newWorks
                      ? homeDestinationSelectedIcon(d)
                      : homeDestinationIcon(d),
                ),
              )
              .dx,
      ];
      expect(xs, orderedEquals([...xs]..sort()));

      await tester.tap(onBar(AppIcons.user));
      await _pumpMs(tester, 400);
      final recommended = find.descendant(
        of: find.byType(MeDashboardPage),
        matching: find.byIcon(AppIcons.home),
      );
      await tester.ensureVisible(recommended);
      await tester.tap(recommended);
      await _pumpMs(tester, 400);
      expect(router.state.uri.path, '/recommended');
      expect(tester.widget<FuncBottomNav>(_shellBar).selectedIndex, isNull);

      await tester.tap(
        find.descendant(
          of: find.byType(RecommendedHomePage),
          matching: find.byIcon(AppIcons.search),
        ),
      );
      await _pumpMs(tester, 400);
      expect(router.state.uri.path, '/search');

      await tester.binding.handlePopRoute();
      await _pumpMs(tester, 400);
      expect(router.state.uri.path, '/new', reason: 'back to the start page');

      router.go('/ranking');
      await _pumpMs(tester, 400);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect((await stored()).lastHomeDestination, 'ranking');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.binding.handlePopRoute();
      await _pumpMs(tester, 400);
      expect(router.state.uri.path, '/new', reason: 'where this run opened');
    });
  });

  testWidgets(
    'every SettingsPageRef path resolves in GoRouter, including novel destination',
    (tester) async {
      final router = await _pumpRouter(
        tester,
        '/settings/download',
        viewSize: const Size(390, 844),
      );
      for (final page in SettingsPageRef.values) {
        final match = router.configuration.findMatch(Uri.parse(page.path));
        expect(match.isNotEmpty, isTrue, reason: '${page.name}: ${page.path}');
      }
      unawaited(router.push('/settings/download/novel-destination'));
      await tester.pumpAndSettle();
      expect(find.byType(NovelDestinationPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
