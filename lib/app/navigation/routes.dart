import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter/widgets.dart';

import '../layout/form_factor.dart';
import '../../core/auth/oauth_providers.dart';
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
  final appRootRouteObserver = ExitAwareRouteObserver();
  final forwardHistory = ForwardHistoryStack.detached();

  StatefulShellBranch makeBranch(
    String name,
    int branchIndex,
    Widget home, {
    Widget Function(BuildContext, GoRouterState)? homeBuilder,
    bool includeSearch = true,
    List<RouteBase> Function(ExitAwareRouteObserver)? extraRoutes,
  }) {
    final observer = ExitAwareRouteObserver();
    return _branch(
      path: '/$name',
      branchIndex: branchIndex,
      home: home,
      homeBuilder: homeBuilder,
      navigatorKey: GlobalKey<NavigatorState>(debugLabel: name),
      observer: observer,
      forwardObserver: forwardHistory.observerForBranch(name),
      rootNavigatorKey: appRootNavigatorKey,
      rootObserver: appRootRouteObserver,
      restorationScopeId: name,
      includeSearch: includeSearch,
      routes: extraRoutes?.call(observer) ?? const [],
    );
  }

  GoRoute rootOverlay(
    String path,
    Widget Function(BuildContext, GoRouterState) build,
  ) => _overlayRoute(
    path,
    rootNavigatorKey: appRootNavigatorKey,
    rootObserver: appRootRouteObserver,
    pageBuilder: (context, state) =>
        _page(context, state, appRootRouteObserver, build(context, state)),
  );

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
      _constRoute('/splash', appRootRouteObserver, const SplashPage()),
      _constRoute(
        '/welcome',
        appRootRouteObserver,
        const WelcomePage(),
        routes: [
          _constRoute('language', appRootRouteObserver, const LanguagePage()),
        ],
      ),
      _constRoute(
        '/user-agreement',
        appRootRouteObserver,
        const UserAgreementPage(),
      ),
      _route(
        '/login',
        appRootRouteObserver,
        (_, state) => LoginPage(
          isFirst: state.uri.queryParameters['first'] == 'true',
          returnToHomeOnSuccess: state.uri.queryParameters['return'] == 'true',
        ),
        routes: [
          _route(
            'web',
            appRootRouteObserver,
            (context, state) => LoginWebViewPage(
              oauthService: ProviderScope.containerOf(context)
                  .read(oauthServiceProvider),
              create: state.uri.queryParameters['create'] == 'true',
            ),
          ),
        ],
      ),
      // Top-level sibling of /login so pushing or replacing an external OAuth
      // callback never stacks a second parent /login page underneath it.
      _route(
        '/login/callback',
        appRootRouteObserver,
        (_, state) => LoginPage(
          isFirst: state.uri.queryParameters['first'] == 'true',
          returnToHomeOnSuccess: state.uri.queryParameters['return'] == 'true',
          callback: state.extra is AccountCallbackRoute
              ? state.extra! as AccountCallbackRoute
              : null,
        ),
      ),
      rootOverlay(
        '/reverse-image',
        (_, state) => ReverseImageSearchPage(
          initialReference: state.extra is ReverseImageInputReference
              ? state.extra! as ReverseImageInputReference
              : null,
        ),
      ),
      // The personal profile is an app-level page, not a home tab. On a
      // phone /me renders over the home shell; beside a rail it opens in
      // the current branch instead (_appPageLocation). Common routes stay
      // mounted so the shared facade keeps working from inside profile
      // pages.
      rootOverlay('/me', (_, state) => _mePage(state)),
      rootOverlay('/downloads', (_, _) => const DownloadTasksPage()),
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
          releaseChildOnComplete: true,
          child: _scoped(
            appRootRouteObserver,
            HomePage(navigationShell: navigationShell),
          ),
        ),
        branches: [
          makeBranch(
            'recommended',
            0,
            const RecommendedHomePage(),
            homeBuilder: (context, state) => RecommendedHomePage(
              initialType: recommendedTypeFromQuery(
                state.uri.queryParameters['type'],
              ),
              onTypeChanged: (type) => replaceRecommendedType(context, type),
            ),
          ),
          makeBranch(
            'ranking',
            1,
            const RankingPage(),
            homeBuilder: (context, state) => RankingPage(
              initialMode: rankingModeFromQuery(
                state.uri.queryParameters['mode'],
              ),
              date: rankingDateFromState(state),
              onRouteChanged: (mode, date) =>
                  replaceRankingMode(context, mode, date),
            ),
          ),
          makeBranch(
            'new',
            2,
            const NewPage(),
            homeBuilder: (context, state) => NewPage(
              initialScope: newFeedScopeFromQuery(
                state.uri.queryParameters['scope'],
              ),
              onScopeChanged: (scope) => replaceNewFeed(context, scope),
            ),
          ),
          makeBranch(
            'search',
            3,
            const SearchHomePage(),
            includeSearch: false,
            extraRoutes: (obs) => _searchRoutes(obs, prefix: ''),
          ),
          makeBranch(
            'settings',
            4,
            const MeDashboardPage(),
            extraRoutes: _settingsSubRoutes,
          ),
        ],
      ),
    ],
  );
  forwardHistory.attachRouter(router);
  return router;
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
