import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter/widgets.dart';

import '../layout/form_factor.dart';
import '../../core/auth/account_store.dart';
import '../../core/debug/trace_marks.dart';
import '../../core/entity/comment_entity.dart';
import '../../core/entity/illust_entity.dart';
import '../../core/entity/illust_store.dart';
import '../../core/illust/illust_detail_controller.dart';
import '../../core/navigation/home_destination.dart';
import '../../core/navigation/route_observer.dart';
import '../../core/new/new_feed_models.dart';
import '../../core/novel/novel_entity.dart';
import '../../core/novel/novel_store.dart';
import '../../core/platform/intent_router.dart';
import '../../core/platform/package_info_provider.dart';
import '../../core/reverse_image/image_input.dart';
import '../../core/settings/app_settings.dart';
import '../../core/settings/settings_controller.dart';
import '../../features/bookmark/bookmark_tags_page.dart';
import '../../features/comments/comments_page.dart';
import '../../features/history/history_page.dart';
import '../../features/home/home_page.dart';
import '../../features/home/recommended/recommended_home_page.dart';
import '../../features/illust/detail/illust_detail_page.dart';
import '../../features/illust/detail/illust_detail_pager_page.dart';
import '../../features/illust/detail/widgets/desktop_gallery_inspector.dart';
import '../../features/illust/detail/widgets/detail_overlay_frame.dart';
import '../../features/illust/viewer/image_viewer_page.dart';
import '../../features/localnovel/local_novels_page.dart';
import '../../features/login/login_page.dart';
import '../../features/login/login_webview_page.dart';
import '../../features/new/new_page.dart';
import '../../features/novel/local_novel_reader_page.dart';
import '../../features/novel/novel_markers_page.dart';
import '../../features/novel/novel_page.dart';
import '../../features/novel/novel_series_page.dart';
import '../../features/onboarding/language_page.dart';
import '../../features/onboarding/user_agreement_page.dart';
import '../../features/onboarding/welcome_page.dart';
import '../../features/profile/bookmark_tag_feed_page.dart';
import '../../features/profile/profile_edit_page.dart';
import '../../features/profile/user_page.dart';
import '../../features/ranking/novel_ranking_page.dart';
import '../../features/ranking/ranking_page.dart';
import '../../features/search/docked_search.dart';
import '../../features/search/reverse_image_search_page.dart';
import '../../features/search/search_page.dart';
import '../../features/search/search_result_page.dart';
import '../../features/search/tag_search_page.dart';
import '../../features/series/illust_series_page.dart';
import '../../features/settings/me_dashboard_page.dart';
import '../../features/settings/network_probe_page.dart';
import '../../features/settings/network_settings_page.dart';
import '../../features/settings/pages/frame_probe_page.dart';
import '../../features/settings/pages/translation_credentials_page.dart';
import '../../features/settings/settings_catalog.dart' show focusQuery;
import '../../features/settings/settings_page.dart';
import '../../features/spotlight/spotlight_article_page.dart';
import '../../features/spotlight/spotlight_feed_page.dart';
import '../../features/watchlater/watchlater_page.dart';
import '../../features/watchlist/watchlist_page.dart';
import '../../l10n/context.dart';
import '../image_tier_cache.dart';
import '../window/desktop_workspace_tabs.dart';
import '../motion/hero_transition.dart';
import '../motion/motion_tokens.dart';
import '../startup_gate.dart';
import '../widgets/feed/desktop_inspector_scope.dart';
import '../widgets/feed/feed_states.dart' show FeedError;
import '../widgets/func_bottom_nav.dart';
import '../widgets/home_branch_stack.dart';
import '../widgets/settings/settings_anchor.dart';
import 'docked_search_contract.dart';
import 'forward_history.dart';
import 'func_page.dart';
import 'route_extras.dart';
import 'route_facade.dart';
import 'route_query_codecs.dart';
import 'route_search_facade.dart';

export 'external_intent_routing.dart' show routeExternalIntent;
export 'route_extras.dart';
export 'route_facade.dart';
export 'route_query_codecs.dart';
export 'route_search_facade.dart';

part 'route_branches.dart';

GoRouter createPixivRouter({String initialLocation = '/splash'}) {
  registerDockedSearchPresenter(showDockedSearch);
  registerDesktopGalleryInspector(
    ({
      required target,
      required panelWidth,
      required active,
      required backController,
      required onClose,
      required onOpenStage,
    }) => DesktopGalleryInspector(
      target: target,
      panelWidth: panelWidth,
      active: active,
      backController: backController,
      onClose: onClose,
      onOpenStage: onOpenStage,
    ),
  );
  final appRootNavigatorKey = GlobalKey<NavigatorState>(debugLabel: 'root');
  final recommendedNavigatorKey = GlobalKey<NavigatorState>(
    debugLabel: 'recommended',
  );
  final rankingNavigatorKey = GlobalKey<NavigatorState>(debugLabel: 'ranking');
  final newNavigatorKey = GlobalKey<NavigatorState>(debugLabel: 'new');
  final searchNavigatorKey = GlobalKey<NavigatorState>(debugLabel: 'search');
  final settingsNavigatorKey = GlobalKey<NavigatorState>(
    debugLabel: 'settings',
  );

  final appRootRouteObserver = ExitAwareRouteObserver();
  final recommendedRouteObserver = ExitAwareRouteObserver();
  final rankingRouteObserver = ExitAwareRouteObserver();
  final newRouteObserver = ExitAwareRouteObserver();
  final searchRouteObserver = ExitAwareRouteObserver();
  final settingsRouteObserver = ExitAwareRouteObserver();
  final forwardHistory = ForwardHistoryStack.detached();

  final router = GoRouter(
    navigatorKey: appRootNavigatorKey,
    observers: [appRootRouteObserver, forwardHistory.rootObserver],
    restorationScopeId: 'router',
    initialLocation: initialLocation,
    routes: [
      GoRoute(
        path: '/',
        redirect: (context, _) => homeStartDestination(
          ProviderScope.containerOf(
            context,
            listen: false,
          ).read(settingsProvider).value,
        ).rootPath,
      ),
      GoRoute(
        path: '/splash',
        pageBuilder: (context, state) =>
            _page(context, state, appRootRouteObserver, const SplashPage()),
      ),
      GoRoute(
        path: '/welcome',
        pageBuilder: (context, state) =>
            _page(context, state, appRootRouteObserver, const WelcomePage()),
        routes: [
          GoRoute(
            path: 'language',
            pageBuilder: (context, state) => _page(
              context,
              state,
              appRootRouteObserver,
              const LanguagePage(),
            ),
          ),
        ],
      ),
      GoRoute(
        path: '/user-agreement',
        pageBuilder: (context, state) => _page(
          context,
          state,
          appRootRouteObserver,
          const UserAgreementPage(),
        ),
      ),
      GoRoute(
        path: '/login',
        pageBuilder: (context, state) => _page(
          context,
          state,
          appRootRouteObserver,
          LoginPage(
            isFirst: state.uri.queryParameters['first'] == 'true',
            returnToHomeOnSuccess:
                state.uri.queryParameters['return'] == 'true',
          ),
        ),
        routes: [
          GoRoute(
            path: 'web',
            pageBuilder: (context, state) {
              final container = ProviderScope.containerOf(context);
              final oauth = container.read(oauthServiceProvider);
              final create = state.uri.queryParameters['create'] == 'true';
              return _page(
                context,
                state,
                appRootRouteObserver,
                LoginWebViewPage(oauthService: oauth, create: create),
              );
            },
          ),
        ],
      ),
      // Top-level sibling of /login so pushing or replacing an external OAuth
      // callback never stacks a second parent /login page underneath it.
      GoRoute(
        path: '/login/callback',
        pageBuilder: (context, state) => _page(
          context,
          state,
          appRootRouteObserver,
          LoginPage(
            isFirst: state.uri.queryParameters['first'] == 'true',
            returnToHomeOnSuccess:
                state.uri.queryParameters['return'] == 'true',
            callback: state.extra is AccountCallbackRoute
                ? state.extra! as AccountCallbackRoute
                : null,
          ),
        ),
      ),
      _overlayRoute(
        '/reverse-image',
        rootNavigatorKey: appRootNavigatorKey,
        rootObserver: appRootRouteObserver,
        pageBuilder: (context, state) => _page(
          context,
          state,
          appRootRouteObserver,
          ReverseImageSearchPage(
            initialReference: state.extra is ReverseImageInputReference
                ? state.extra! as ReverseImageInputReference
                : null,
          ),
        ),
      ),
      // The personal profile is an app-level page, not a home tab. On a
      // phone /me renders over the home shell; beside a rail it opens in
      // the current branch instead (_appPageLocation). Common routes stay
      // mounted so the shared facade keeps working from inside profile
      // pages.
      _overlayRoute(
        '/me',
        rootNavigatorKey: appRootNavigatorKey,
        rootObserver: appRootRouteObserver,
        pageBuilder: (context, state) =>
            _page(context, state, appRootRouteObserver, _mePage(state)),
      ),
      _overlayRoute(
        '/downloads',
        rootNavigatorKey: appRootNavigatorKey,
        rootObserver: appRootRouteObserver,
        pageBuilder: (context, state) => _page(
          context,
          state,
          appRootRouteObserver,
          const DownloadTasksPage(),
        ),
      ),
      StatefulShellRoute(
        restorationScopeId: 'home-shell',
        // Branch Navigators stay mounted in place and fade through when the
        // selected home destination changes.
        navigatorContainerBuilder: (context, navigationShell, children) =>
            HomeBranchStack(shell: navigationShell, children: children),
        // The shell appears at once, and moves aside under a page pushed
        // over it like any page under a branch push (TRANS-01).
        pageBuilder: (context, state, navigationShell) => FuncPage<dynamic>(
          key: state.pageKey,
          restorationId: RestorationScope.maybeOf(context) == null
              ? null
              : 'home-shell-page',
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          child: _scoped(
            appRootRouteObserver,
            HomePage(navigationShell: navigationShell),
          ),
        ),
        branches: [
          _branch(
            path: '/recommended',
            branchIndex: 0,
            home: const RecommendedHomePage(),
            homeBuilder: (context, state) => RecommendedHomePage(
              initialType: recommendedTypeFromQuery(
                state.uri.queryParameters['type'],
              ),
              onTypeChanged: (type) => replaceRecommendedType(context, type),
            ),
            navigatorKey: recommendedNavigatorKey,
            observer: recommendedRouteObserver,
            forwardObserver: forwardHistory.observerForBranch('recommended'),
            rootNavigatorKey: appRootNavigatorKey,
            rootObserver: appRootRouteObserver,
            restorationScopeId: 'recommended',
          ),
          _branch(
            path: '/ranking',
            branchIndex: 1,
            home: const RankingPage(),
            homeBuilder: (context, state) => RankingPage(
              initialMode: rankingModeFromQuery(
                state.uri.queryParameters['mode'],
              ),
              date: rankingDateFromState(state),
              onRouteChanged: (mode, date) =>
                  replaceRankingMode(context, mode, date),
            ),
            navigatorKey: rankingNavigatorKey,
            observer: rankingRouteObserver,
            forwardObserver: forwardHistory.observerForBranch('ranking'),
            rootNavigatorKey: appRootNavigatorKey,
            rootObserver: appRootRouteObserver,
            restorationScopeId: 'ranking',
          ),
          _branch(
            path: '/new',
            branchIndex: 2,
            home: const NewPage(),
            homeBuilder: (context, state) => NewPage(
              initialScope: newFeedScopeFromQuery(
                state.uri.queryParameters['scope'],
              ),
              onScopeChanged: (scope) => replaceNewFeed(context, scope),
            ),
            navigatorKey: newNavigatorKey,
            observer: newRouteObserver,
            forwardObserver: forwardHistory.observerForBranch('new'),
            rootNavigatorKey: appRootNavigatorKey,
            rootObserver: appRootRouteObserver,
            restorationScopeId: 'new',
          ),
          _branch(
            path: '/search',
            branchIndex: 3,
            home: const SearchHomePage(),
            navigatorKey: searchNavigatorKey,
            observer: searchRouteObserver,
            forwardObserver: forwardHistory.observerForBranch('search'),
            rootNavigatorKey: appRootNavigatorKey,
            rootObserver: appRootRouteObserver,
            restorationScopeId: 'search',
            includeSearch: false,
            routes: _searchRoutes(searchRouteObserver, prefix: ''),
          ),
          _branch(
            path: '/settings',
            branchIndex: 4,
            home: const MeDashboardPage(),
            navigatorKey: settingsNavigatorKey,
            observer: settingsRouteObserver,
            forwardObserver: forwardHistory.observerForBranch('settings'),
            rootNavigatorKey: appRootNavigatorKey,
            rootObserver: appRootRouteObserver,
            restorationScopeId: 'settings',
            routes: _settingsSubRoutes(settingsRouteObserver),
          ),
        ],
      ),
    ],
  );
  forwardHistory.attachRouter(router);
  if (TraceMarks.enabled) _markPages(router);
  return router;
}

/// Marks each page [router] shows in the system trace.
void _markPages(GoRouter router) {
  final delegate = router.routerDelegate;
  delegate.addListener(() {
    // The top match, not `uri`: a pushed route never shows in `uri`.
    final top = delegate.currentConfiguration.lastOrNull;
    if (top != null) TraceMarks.page(top.matchedLocation);
  });
}

/// Builds the root page of a detached secondary desktop workspace tab.
WidgetBuilder buildDesktopWorkspaceTabPage(DesktopTabTarget target) =>
    switch (target) {
      IllustTabTarget(:final entity) => (_) => IllustDetailPage(
        illustId: entity.id,
        initialEntity: entity,
        heroScope: 'ws-tab-${entity.id}',
      ),
      NovelTabTarget(:final entity) => (_) => NovelPage(novelId: entity.id),
      UserTabTarget(:final userId) => (_) => UserPage(userId: userId),
      SearchTabTarget(:final query) => (_) => SearchResultPage(query: query),
    };
