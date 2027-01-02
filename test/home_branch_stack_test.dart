import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:parfait/app/icons/app_icons.dart';
import 'package:parfait/app/layout/form_factor.dart';
import 'package:parfait/app/navigation/forward_history.dart';
import 'package:parfait/app/navigation/home_shell_metrics.dart';
import 'package:parfait/app/navigation/keyboard_back.dart';
import 'package:parfait/app/navigation/route_animation.dart';
import 'package:parfait/app/touch_exploration_scope.dart';
import 'package:parfait/app/widgets/app_snack_bar.dart';
import 'package:parfait/app/widgets/app_top_bar.dart';
import 'package:parfait/app/widgets/fit_label.dart';
import 'package:parfait/app/widgets/func_bottom_nav.dart';
import 'package:parfait/app/widgets/func_bottom_nav_surface.dart';
import 'package:parfait/app/widgets/home_branch_stack.dart';
import 'package:parfait/app/widgets/prompt_host.dart';
import 'package:parfait/app/widgets/shell_rail.dart';
import 'package:parfait/app/ui/chrome/parfait_tab_bar.dart';
import 'package:parfait/app/motion/motion_tokens.dart';
import 'package:parfait/app/ui/glass/liquid_glass_surface.dart';
import 'package:parfait/app/ui/theme/glass_scope.dart';
import 'package:parfait/app/widgets/tab_swipe_switcher.dart';
import 'package:parfait/app/window/desktop_command_bar_scope.dart';
import 'package:parfait/core/actionqueue/action_bootstrap.dart';
import 'package:parfait/core/navigation/home_destination.dart';
import 'package:parfait/core/network/network_restore_signal.dart';
import 'package:parfait/core/platform/accessibility.dart';
import 'package:parfait/core/ranking/ranking_catalog.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/core/settings/appearance_providers.dart';
import 'package:parfait/core/settings/settings_controller.dart';
import 'package:parfait/features/history/history_page.dart';
import 'package:parfait/features/home/recommended/recommended_home_page.dart';
import 'package:parfait/features/ranking/ranking_page.dart';
import 'package:parfait/features/search/search_page.dart';
import 'package:parfait/features/settings/settings_page.dart';
import 'package:parfait/features/settings/me_dashboard_page.dart';

import 'helpers/waits.dart';
import 'helpers/fake_account.dart';
import 'helpers/localized_app.dart';
import 'helpers/view_size.dart';
import 'helpers/pixiv_router.dart';
import 'helpers/platform_channels.dart';
import 'helpers/prompt_host.dart';

import 'package:parfait/app/icons/ui_icons.dart';

/// A split-screen phone height: the "me" dashboard at the root of the
/// settings branch fits a full phone screen and only scrolls on a short
/// one.
const _shortHeight = 480.0;

Future<GoRouter> _pumpHome(
  WidgetTester tester, {
  String location = '/recommended',
  double width = 390,
  double height = 844,
  Stream<bool> touchExploration = const Stream.empty(),
  bool firstFrameOnly = false,
  Size? display,
  bool desktopCommandBar = false,
  bool? floatingBottomBar,
  TabTransitionStyle? tabTransition,
}) async {
  setViewSize(tester, Size(width, height));
  if (display != null) setDisplaySize(tester, display);
  final router = pixivRouter(location);
  final app = localizedRouterApp(
    router,
    // The app's chrome: the form factor from the settings, Esc, touch
    // exploration, prompts.
    builder: (context, child) => Consumer(
      builder: (context, ref, _) {
        final settings = ref.watch(settingsProvider).value;
        Widget inner = TouchExplorationScope(
          child: promptHostBuilder(context, child),
        );
        if (desktopCommandBar) {
          inner = DesktopCommandBarScope(active: true, child: inner);
        }
        return BottomBarStyleScope(
          floatingBottomBar:
              floatingBottomBar ?? settings?.floatingBottomBar ?? true,
          child: FormFactorScope(
            choice: settings?.interfaceForm ?? InterfaceForm.auto,
            child: KeyboardBack(router: router, child: inner),
          ),
        );
      },
    ),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...await signedInAccountOverrides(),
        touchExplorationProvider.overrideWith((ref) => touchExploration),
        if (tabTransition != null)
          tabTransitionStyleProvider.overrideWithValue(tabTransition),
      ],
      child: app,
    ),
  );
  if (firstFrameOnly) return router;
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return router;
}

Finder _barIcon(IconData icon) => find.descendant(
  of: find.byType(FuncShellBottomNav),
  matching: find.byIcon(icon),
);

List<int> _recordReTaps(WidgetTester tester, Finder page) {
  final channel = HomeBranchStack.reTapOf(tester.element(page))!;
  final events = <int>[];
  channel.addListener(() => events.add(channel.branch));
  return events;
}

/// Drives the shell's shared tap entry the way FuncShellBottomNav does —
/// needed while a pushed route covers the current branch root and the bar
/// with it.
void _select(WidgetTester tester, int index) => tester
    .widget<FuncShellBottomNav>(find.byType(FuncShellBottomNav))
    .onSelected(index);

Future<void> _selectAndPump(
  WidgetTester tester,
  int index, {
  bool settle = false,
}) async {
  _select(tester, index);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
  if (settle) await tester.pumpAndSettle();
}

void _expectOpaqueSlidingLens({bool checkNoM3e = true}) {
  expect(
    find.descendant(
      of: find.byType(FuncBottomNav),
      matching: find.byType(BackdropFilter),
    ),
    findsNothing,
  );
  expect(find.byKey(const ValueKey('nav-sliding-lens')), findsOneWidget);
  if (checkNoM3e) {
    expect(
      find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('m3e-nav-pill-'),
      ),
      findsNothing,
    );
  }
}

void main() {
  testWidgets('each branch keeps its stack and scroll position', (
    tester,
  ) async {
    final router = await _pumpHome(tester);

    // A route pushed inside the recommended branch survives switches.
    unawaited(router.push<void>('/recommended/history'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(HistoryPage), findsOneWidget);

    await _selectAndPump(tester, 4, settle: true);
    expect(find.byType(MeDashboardPage), findsOneWidget);

    // Open the settings index on this branch, scroll it, then leave.
    unawaited(router.push<void>('/settings/all'));
    await tester.pumpAndSettle();
    final list = find.descendant(
      of: find.byType(SettingsPage),
      matching: find.bySubtype<ListView>(),
    );
    await tester.drag(list, const Offset(0, -120));
    await tester.pumpAndSettle();
    final scrollable = find
        .descendant(
          of: find.byType(SettingsPage),
          matching: find.byType(Scrollable),
        )
        .first;
    final position = tester.state<ScrollableState>(scrollable).position.pixels;
    expect(position, greaterThan(0));

    // Back to recommended: the pushed page is still on top of its stack.
    await _selectAndPump(tester, 0);
    expect(find.byType(HistoryPage), findsOneWidget);

    // And the settings list kept its scroll offset.
    await _selectAndPump(tester, 4);
    expect(tester.state<ScrollableState>(scrollable).position.pixels, position);
  });

  testWidgets('a resize keeps every branch, its stack and its scroll', (
    tester,
  ) async {
    final router = await _pumpHome(tester);
    final recommended = tester.state(find.byType(RecommendedHomePage));
    await _selectAndPump(tester, 4, settle: true);
    unawaited(router.push<void>('/settings/all'));
    await tester.pumpAndSettle();
    final settings = find.byType(SettingsPage);
    await tester.drag(
      find.descendant(of: settings, matching: find.bySubtype<ListView>()),
      const Offset(0, -120),
    );
    await tester.pumpAndSettle();
    double offset() => tester
        .state<ScrollableState>(
          find
              .descendant(of: settings, matching: find.byType(Scrollable))
              .first,
        )
        .position
        .pixels;
    final scrolled = offset();

    // Unfolding: the rail replaces the bottom bar around the same branches.
    setViewSize(tester, const Size(1280, 800));
    await tester.pumpAndSettle();
    expect(find.byType(ShellRail), findsOneWidget);
    expect(offset(), scrolled);
    expect(
      tester.state(find.byType(RecommendedHomePage, skipOffstage: false)),
      same(recommended),
    );
  });

  testWidgets('Esc goes back as the system back does, short of leaving', (
    tester,
  ) async {
    final router = await _pumpHome(tester);
    unawaited(router.push<void>('/recommended/search/input'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    bool editing() =>
        primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>() !=
        null;
    expect(editing(), isTrue);

    // The first Esc only leaves the field; the next one leaves the page.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(editing(), isFalse);
    expect(find.byType(SearchInputPage), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(SearchInputPage), findsNothing);
    expect(find.byType(RecommendedHomePage), findsOneWidget);

    // The first destination's root: nothing to go back to, the app stays.
    final calls = <MethodCall>[];
    mockMethodChannel(SystemChannels.platform, (call) async {
      calls.add(call);
      return null;
    });
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(calls.map((c) => c.method), isNot(contains('SystemNavigator.pop')));
    expect(find.byType(RecommendedHomePage), findsOneWidget);
  });

  testWidgets('a branch built ahead and never shown saves no setting on '
      'leaving', (tester) async {
    await _pumpHome(tester, firstFrameOnly: true);
    final ranking = find.byType(RankingPage, skipOffstage: false);
    await pumpUntil(
      tester,
      () => ranking.evaluate().isNotEmpty,
      step: const Duration(milliseconds: 16),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    final container = ProviderScope.containerOf(tester.element(ranking));
    expect(container.read(illustRankingCatalog.lastViewedProvider), isNull);
  });

  testWidgets('a switch before its turn builds the branch at once', (
    tester,
  ) async {
    await _pumpHome(tester, firstFrameOnly: true);
    await tester.tap(_barIcon(AppIcons.search));
    await tester.pump();
    expect(find.byType(SearchHomePage), findsOneWidget);
  });

  group('re-tap channel', () {
    testWidgets('a same-destination tap emits one event per tap', (
      tester,
    ) async {
      await _pumpHome(tester);
      final events = _recordReTaps(tester, find.byType(RecommendedHomePage));

      await tester.tap(_barIcon(AppIcons.homeFilled));
      await tester.pump();
      expect(events, [0]);

      // A repeat fires again — the event is an edge, not a state.
      await tester.tap(_barIcon(AppIcons.homeFilled));
      await tester.pump();
      expect(events, [0, 0]);
    });

    testWidgets('a re-tap pops the branch stack back to its root', (
      tester,
    ) async {
      final router = await _pumpHome(tester);
      final events = _recordReTaps(tester, find.byType(RecommendedHomePage));

      // Imperative pushes do not update the URL
      // (GoRouter.optionURLReflectsImperativeAPIs stays off), so the
      // pushed route is asserted through the widget tree instead of
      // routeInformationProvider. The history page keeps a spinner alive,
      // so bounded pumps drive the transition — never pumpAndSettle here.
      unawaited(router.push<void>('/recommended/history'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(HistoryPage), findsOneWidget);

      // The pushed route covers the bar, so the tap arrives at the stack
      // the same way FuncShellBottomNav sends it.
      await _selectAndPump(tester, 0);
      expect(find.byType(HistoryPage), findsNothing);
      expect(find.byType(RecommendedHomePage), findsOneWidget);
      expect(events, [0]);
    });
  });

  testWidgets('a turned phone keeps the bottom bar', (tester) async {
    await _pumpHome(
      tester,
      width: 896,
      height: 411,
      display: const Size(411, 896),
    );

    expect(find.byType(ShellRail), findsNothing);
    expect(find.byType(FuncShellBottomNav), findsOneWidget);
    // No rail to subtract: pages lay out for the whole window, so the
    // detail page's two panes stay.
    expect(
      HomeShellChrome.contentSizeOf(
        tester.element(find.byType(RecommendedHomePage)),
      ),
      const Size(896, 411),
    );
  });

  testWidgets('the interface form changes the shell at once and keeps the '
      'open page', (tester) async {
    final router = await _pumpHome(tester, width: 1280, height: 800);
    unawaited(router.push<void>('/recommended/history'));
    await tester.pumpAndSettle();
    final history = tester.state(find.byType(HistoryPage));
    final rail = find.byType(ShellRail);
    expect(tester.getSize(rail).width, ShellRail.expandedWidth);
    expect(find.byTooltip('收起侧栏'), findsNothing);

    await ProviderScope.containerOf(tester.element(rail))
        .read(settingsProvider.notifier)
        .patch((s) => s.copyWith(interfaceForm: InterfaceForm.touch));
    await tester.pumpAndSettle();
    // Wide touch (>= 840x480) keeps the rail collapsed by default while still
    // offering the manual expand toggle (`NAV-20`).
    expect(tester.getSize(rail).width, ShellRail.width);
    expect(find.byTooltip('展开侧栏'), findsOneWidget);
    expect(tester.state(find.byType(HistoryPage)), same(history));

    await tester.tap(find.byTooltip('展开侧栏'));
    await tester.pumpAndSettle();
    expect(tester.getSize(rail).width, ShellRail.expandedWidth);
    expect(find.byTooltip('收起侧栏'), findsOneWidget);

    // Narrower touch (< 840dp) collapses back and hides the toggle button.
    setViewSize(tester, const Size(700, 800));
    await tester.pumpAndSettle();
    expect(find.byTooltip('展开侧栏'), findsNothing);
    expect(
      find.descendant(of: rail, matching: find.byType(Image)),
      findsOneWidget,
    );
    expect(tester.state(find.byType(HistoryPage)), same(history));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  group('touch exploration', () {
    final settingsList = find.descendant(
      of: find.byType(MeDashboardPage),
      matching: find.bySubtype<ListView>(),
    );

    testWidgets('the bottom bar stays on screen while scrolling', (
      tester,
    ) async {
      await _pumpHome(
        tester,
        location: '/settings',
        height: _shortHeight,
        touchExploration: Stream.value(true),
      );
      final nav = find.byType(FuncBottomNav);
      final shownTop = tester.getTopLeft(nav).dy;

      await tester.drag(settingsList, const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(nav).dy, closeTo(shownTop, 0.5));
    });

    testWidgets('starting touch exploration brings a hidden bar back', (
      tester,
    ) async {
      final exploration = StreamController<bool>();
      addTearDown(exploration.close);
      await _pumpHome(
        tester,
        location: '/settings',
        height: _shortHeight,
        touchExploration: exploration.stream,
      );
      final nav = find.byType(FuncBottomNav);
      final shownTop = tester.getTopLeft(nav).dy;

      // Hide with a real scroll first.
      await tester.drag(settingsList, const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(nav).dy, greaterThanOrEqualTo(_shortHeight));

      exploration.add(true);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(nav).dy, closeTo(shownTop, 0.5));
    });

    testWidgets('a polluted engine flag does not pin the bar', (tester) async {
      // GKD reads nodes constantly, which sets the engine's
      // accessibleNavigation bit — but it is not touch exploration, so the
      // bar still hides on scroll.
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(accessibleNavigation: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await _pumpHome(
        tester,
        location: '/settings',
        height: _shortHeight,
        touchExploration: Stream.value(false),
      );
      final nav = find.byType(FuncBottomNav);

      await tester.drag(settingsList, const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(nav).dy, greaterThanOrEqualTo(_shortHeight));
    });
  });

  testWidgets(
    'ShellRail dims behind bounded DetailOverlayFrame and dismisses on tap',
    (tester) async {
      final router = await _pumpHome(tester, width: 1180, height: 820);
      const railScrimKey = ValueKey('home-rail-modal-scrim');
      expect(find.byKey(railScrimKey), findsNothing);

      unawaited(router.push<void>('/recommended/illust/42'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('detail-overlay-scrim')),
        findsOneWidget,
      );
      expect(find.byKey(railScrimKey), findsOneWidget);
      final scrimBox = tester.widget<ColoredBox>(
        find.descendant(
          of: find.byKey(railScrimKey),
          matching: find.byType(ColoredBox),
        ),
      );
      expect(scrimBox.color, const Color(0x990C0B0E));
      expect(find.byIcon(UiIcons.close), findsOneWidget);

      await tester.tap(find.byKey(railScrimKey));
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/recommended');
      expect(find.byKey(railScrimKey), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'desktop rail cycles 3-state theme and keeps Me, Bookmarks, Downloads, and Settings mutually exclusive',
    (tester) async {
      final router = await _pumpHome(
        tester,
        width: 1280,
        height: 800,
        desktopCommandBar: true,
      );
      final rail = find.byType(ShellRail);
      final container = ProviderScope.containerOf(tester.element(rail));
      final themeToggle = find.byKey(const Key('rail-theme-toggle'));
      ShellRail railWidget() => tester.widget<ShellRail>(rail);
      double recScale() => tester
          .widget<FitLabel>(
            find.ancestor(
              of: find.descendant(of: rail, matching: find.text('推荐')),
              matching: find.byType(FitLabel),
            ),
          )
          .fit
          .scale;

      expect(tester.getSize(rail).width, ShellRail.expandedWidth);
      expect(container.read(appThemeModeProvider), AppThemeMode.system);
      expect(
        find.descendant(
          of: themeToggle,
          matching: find.byIcon(UiIcons.devices),
        ),
        findsOneWidget,
      );

      final navLabelScaleBefore = recScale();
      for (final (mode, icon) in const [
        (AppThemeMode.light, AppIcons.sun),
        (AppThemeMode.dark, AppIcons.moon),
        (AppThemeMode.system, UiIcons.devices),
      ]) {
        await tester.tap(themeToggle);
        await tester.pumpAndSettle();
        expect(container.read(appThemeModeProvider), mode);
        if (mode == AppThemeMode.light) {
          expect(recScale(), navLabelScaleBefore);
        }
        expect(
          find.descendant(of: themeToggle, matching: find.byIcon(icon)),
          findsOneWidget,
        );
      }

      final history = ForwardHistoryStack.ofRouter(router);
      expect(history.canGoBack, isFalse);
      history.selectHomeDestination(HomeDestination.ranking);
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/ranking');
      expect(history.canGoBack, isTrue);
      await history.goBack();
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/recommended');
      expect(history.canGoBack, isFalse);

      await tester.tap(find.byKey(const Key('rail-bookmarks')));
      await tester.pumpAndSettle();
      expect(router.state.uri.toString(), '/settings/me?tab=bookmarks');
      expect(
        (
          railWidget().bookmarksSelected,
          railWidget().downloadsSelected,
          railWidget().settingsSelected,
        ),
        (true, false, false),
      );

      await tester.tap(find.byKey(const Key('rail-downloads')));
      await tester.pumpAndSettle();
      expect(router.state.uri.toString(), '/settings/downloads');
      expect(
        (railWidget().bookmarksSelected, railWidget().downloadsSelected),
        (false, true),
      );

      history.selectHomeDestination(HomeDestination.me);
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/settings');

      history.selectHomeDestination(HomeDestination.recommended);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('rail-settings')));
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/settings/all');
      expect(railWidget().settingsSelected, isTrue);
      expect(tester.getSize(rail).width, ShellRail.expandedWidth);

      await router.routerDelegate.popRoute();
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/recommended');
      expect(history.canGoForward, isFalse);

      await tester.tap(find.descendant(of: rail, matching: find.text('我的')));
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/settings');
      expect(history.canGoForward, isFalse);
      expect(tester.getSize(rail).width, ShellRail.expandedWidth);
      expect(
        find.descendant(
          of: find.byType(MeDashboardPage),
          matching: find.text('下载任务'),
        ),
        findsNothing,
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'Android and iOS share opaque elastic sliding-lens dock and support drag scrubbing',
    (tester) async {
      final router = await _pumpHome(tester, location: '/settings');
      _expectOpaqueSlidingLens();
      final navRect = tester.getRect(find.byType(FuncBottomNavDock));
      await tester.dragFrom(
        Offset(navRect.right - 20, navRect.center.dy),
        Offset(-(navRect.width * 0.78), 0),
      );
      await tester.pumpAndSettle();
      expect(router.state.uri.path, isNot('/settings'));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('bottom nav respects docked floatingBottomBar false', (
    tester,
  ) async {
    await _pumpHome(tester, location: '/settings', floatingBottomBar: false);
    _expectOpaqueSlidingLens(checkNoM3e: false);
    expect(
      FuncBottomNav.restingExtent(20, floating: false),
      lessThan(FuncBottomNav.restingExtent(20, floating: true)),
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
    'iOS bottom nav uses opaque sliding lens and blocks root branch swipe',
    (tester) async {
      final router = await _pumpHome(tester, location: '/settings');
      _expectOpaqueSlidingLens();
      await tester.drag(find.byType(MeDashboardPage), const Offset(240, 0));
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/settings');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'hidden bottom bar returns on rail-to-bar resize, in-branch tab switch, and re-tap',
    (tester) async {
      await _pumpHome(tester, location: '/settings', height: _shortHeight);
      final nav = find.byType(FuncBottomNav);
      final shownTop = tester.getTopLeft(nav).dy;
      final settingsList = find.descendant(
        of: find.byType(MeDashboardPage),
        matching: find.bySubtype<ListView>(),
      );

      // Hide bar, unfold to rail, fold back: bar must not remount hidden.
      await tester.drag(settingsList, const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(nav).dy, greaterThanOrEqualTo(_shortHeight));
      setViewSize(tester, const Size(1280, 800));
      await tester.pumpAndSettle();
      expect(find.byType(ShellRail), findsOneWidget);
      setViewSize(tester, const Size(390, _shortHeight));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(nav).dy, closeTo(shownTop, 0.5));

      // Disabling autoHideFloatingChrome reveals a hidden bar immediately and
      // keeps it pinned during subsequent downward drags.
      await tester.drag(settingsList, const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(nav).dy, greaterThanOrEqualTo(_shortHeight));
      final container = ProviderScope.containerOf(
        tester.element(find.byType(HomeBranchStack)),
      );
      await container
          .read(settingsProvider.notifier)
          .patch((s) => s.copyWith(autoHideFloatingChrome: false));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(nav).dy, closeTo(shownTop, 0.5));
      await tester.drag(settingsList, const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(nav).dy, closeTo(shownTop, 0.5));

      // BranchRootScaffold filters inactive branches, and TabSwipeSwitcher /
      // reTapScrollToTop invoke revealBottomBar on the active branch root.
      var revealed = 0;
      var scrollEvents = 0;
      final tabController = ParfaitTabController(
        length: 2,
        vsync: const TestVSync(),
      );
      final listController = ScrollController();
      addTearDown(tabController.dispose);
      addTearDown(listController.dispose);
      final extent = ValueNotifier<double>(0);
      addTearDown(extent.dispose);

      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('branch-reveal-scope'),
          child: MaterialApp(
            home: HomeShellChrome(
              bottomBarExtent: 70,
              bottomBarVisibleExtent: extent,
              bottomBarVisibility: kAlwaysDismissedAnimation,
              onBranchRootScroll: (_) {
                scrollEvents++;
                return false;
              },
              isBranchActive: (b) => b == 0,
              revealBottomBar: () => revealed++,
              child: Stack(
                children: [
                  const BranchRootScaffold(
                    branchIndex: 1,
                    child: SizedBox(key: Key('inactive-root')),
                  ),
                  BranchRootScaffold(
                    branchIndex: 0,
                    child: TabSwipeSwitcher(
                      tabController: tabController,
                      child: ListView(
                        key: const Key('active-list'),
                        controller: listController,
                        children: const [SizedBox(height: 1200)],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      // Inactive branch scroll is dropped before reaching ScrollHideTracker.
      final inactive = tester.element(find.byKey(const Key('inactive-root')));
      ScrollStartNotification(
        metrics: FixedScrollMetrics(
          minScrollExtent: 0,
          maxScrollExtent: 600,
          pixels: 0,
          viewportDimension: 400,
          axisDirection: AxisDirection.down,
          devicePixelRatio: 1,
        ),
        context: inactive,
      ).dispatch(inactive);
      expect(scrollEvents, 0);

      // In-branch tab switch and reTapScrollToTop both reveal the hidden bar.
      tabController.index = 1;
      await tester.pump();
      expect(revealed, 1);
      reTapScrollToTop(
        tester.element(find.byKey(const Key('active-list'))),
        listController,
      );
      expect(revealed, 2);
    },
  );

  testWidgets(
    'covered BranchRootScaffold dispose releases cover; resume reveals hidden bar and clears stuck dock pointer',
    (tester) async {
      // 1. Disposing a covered BranchRootScaffold releases branchStackCoveredProvider.
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final navKey = GlobalKey<NavigatorState>();
      Widget mountCovered(bool show) => UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: show
              ? Navigator(
                  key: navKey,
                  onGenerateRoute: (_) => PageRouteBuilder<void>(
                    pageBuilder: (_, _, _) => const BranchRootScaffold(
                      branchIndex: 0,
                      child: SizedBox.expand(),
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      );
      await tester.pumpWidget(mountCovered(true));
      await tester.pump();
      unawaited(
        navKey.currentState!.push<void>(
          PageRouteBuilder<void>(
            pageBuilder: (_, _, _) => const SizedBox.expand(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(container.read(branchStackCoveredProvider), contains(0));
      await tester.pumpWidget(mountCovered(false));
      await tester.pump();
      expect(container.read(branchStackCoveredProvider), isEmpty);

      // 2. Foreground resume reveals a scroll-hidden bottom bar.
      await _pumpHome(tester, location: '/settings', height: _shortHeight);
      final list = find.descendant(
        of: find.byType(MeDashboardPage),
        matching: find.byType(Scrollable),
      );
      await tester.drag(list.first, const Offset(0, -300));
      await tester.pumpAndSettle();
      final chrome = HomeShellChrome.maybeOf(
        tester.element(find.byType(MeDashboardPage)),
      )!;
      expect(chrome.bottomBarVisibility.value, 0.0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(chrome.bottomBarVisibility.value, 1.0);

      // 3. Backgrounding clears a lingering FuncBottomNavDock pointer &
      // LiquidGlassHost preserves its BackdropKey across parent rebuilds.
      var selected = -1;
      BackdropKey? key1;
      BackdropKey? key2;
      Widget buildDock(void Function(BackdropKey?) capture) => localizedApp(
        home: GlassScope(
          mode: GlassMaterialMode.standard,
          child: LiquidGlassHost(
            child: Builder(
              builder: (c) {
                capture(BackdropGroup.of(c)?.backdropKey);
                return Align(
                  alignment: Alignment.bottomCenter,
                  child: FuncBottomNavDock(
                    floating: true,
                    height: 62,
                    count: 3,
                    selectedIndex: 0,
                    onSelected: (i) => selected = i,
                    itemBuilder: (i, _, _) => Center(child: Text('T$i')),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpWidget(buildDock((k) => key1 = k));
      await tester.pumpWidget(buildDock((k) => key2 = k));
      expect(identical(key1, key2), isTrue);
      final rect = tester.getRect(find.byType(FuncBottomNavDock));
      final stuck = await tester.startGesture(
        Offset(rect.left + 30, rect.center.dy),
      );
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      await tester.tapAt(Offset(rect.right - 30, rect.center.dy));
      await tester.pumpAndSettle();
      await stuck.cancel();
      expect(selected, 2);
    },
  );

  testWidgets(
    'continuous dock scrub across all 5 branches reveals middle pages and settles smoothly',
    (tester) async {
      final router = await _pumpHome(tester, location: '/recommended');
      final navRect = tester.getRect(find.byType(FuncBottomNavDock));
      final slotW = navRect.width / 5;
      final gesture = await tester.startGesture(
        Offset(navRect.left + slotW * 0.5, navRect.center.dy),
      );
      await tester.pump();

      // Scrub past slot 1 into slot 2..3 — previously offstage/blank past ±1!
      await gesture.moveTo(
        Offset(navRect.left + slotW * 2.5, navRect.center.dy),
      );
      await tester.pump();
      final offstagesMid = tester
          .widgetList<Offstage>(
            find.descendant(
              of: find.byType(HomeBranchStack),
              matching: find.byType(Offstage),
            ),
          )
          .where((o) => !o.offstage)
          .length;
      // Starting branch 0 + straddling branches 2 and 3 are onstage mid-scrub.
      expect(offstagesMid, greaterThanOrEqualTo(3));

      // Continue continuously to slot 4 (/settings) and release.
      await gesture.moveTo(
        Offset(navRect.left + slotW * 4.5, navRect.center.dy),
      );
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/settings');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'offline status pill surfaces pending queue count, avoids bar overlap and double-announce, and routes to network settings',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        setViewSize(tester, const Size(390, 844));
        final router = pixivRouter('/recommended');
        final container = ProviderContainer.test(
          overrides: [
            ...await signedInAccountOverrides(),
            actionQueuePendingCountProvider.overrideWith(
              (_) => Stream.value(2),
            ),
          ],
        );
        await tester.pumpWidget(
          localizedRouterApp(
            router,
            container: container,
            builder: (context, child) => promptHostBuilder(context, child),
          ),
        );
        await tester.pump();
        expect(find.byKey(const ValueKey('home-offline-banner')), findsNothing);

        container
            .read(networkRestoreSignalProvider.notifier)
            .observe(offlineNetworkIdentity);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        final banner = find.byKey(const ValueKey('home-offline-banner'));
        expect(banner, findsOneWidget);
        final labelFinder = find.descendant(
          of: banner,
          matching: find.text('当前离线 · 2 项待同步'),
        );
        expect(labelFinder, findsOneWidget);
        final pillText = tester.widget<Text>(labelFinder);
        expect(pillText.maxLines, isNull);
        expect(pillText.overflow, isNull);
        final bannerNode = tester.getSemantics(banner);
        expect(bannerNode.label, '当前离线 · 2 项待同步');
        expect(bannerNode.flagsCollection.isLiveRegion, isTrue);
        expect(find.bySemanticsLabel('当前离线 · 2 项待同步'), findsOneWidget);

        final bannerRect = tester.getRect(banner);
        final topBarRect = tester.getRect(find.byType(AppTopBar));
        final navRect = tester.getRect(find.byType(FuncBottomNav));
        expect(bannerRect.top, greaterThanOrEqualTo(topBarRect.bottom));
        expect(bannerRect.bottom, lessThanOrEqualTo(navRect.top));

        final dismiss = showAppSnackBar(tester.element(banner), 'Undo action');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester.getRect(find.byKey(PromptHost.promptKey)).bottom,
          lessThanOrEqualTo(tester.getRect(banner).top),
        );
        dismiss();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        await tester.tap(banner);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(router.state.uri.path, '/settings/network');
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'FuncBottomNavDock keeps outside icons outlined in dual-layer lens, commits upward drift taps, and scrubs ~20deg drags',
    (tester) async {
      int? selected = 0;
      var calls = 0;
      var scrubbed = false;
      int? pendingTarget;
      StateSetter? setDockState;

      Widget buildDock({
        GlassMaterialMode glassMode = GlassMaterialMode.none,
        bool reduceMotion = false,
      }) => localizedApp(
        home: MotionScope(
          reduce: reduceMotion,
          child: GlassScope(
            mode: glassMode,
            child: LiquidGlassHost(
              child: Scaffold(
                body: StatefulBuilder(
                  builder: (context, setState) {
                    setDockState = setState;
                    return Center(
                      child: SizedBox(
                        width: 350,
                        child: FuncBottomNavDock(
                          floating: true,
                          height: 60,
                          count: 5,
                          selectedIndex: selected,
                          onSelected: (_) => calls++,
                          onLensScrub: (v) {
                            if (v != null) scrubbed = true;
                          },
                          onLensScrubEnd: (target) {
                            pendingTarget = target;
                            return target != null;
                          },
                          itemBuilder: (i, highlighted, _) => FuncBottomNavItem(
                            icon: AppIcons.home,
                            selectedIcon: AppIcons.homeFilled,
                            label: 'T$i',
                            selected: highlighted,
                            ambientStyle: const TextStyle(),
                            labelFit: LabelFit.none,
                            onTap: () {},
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );

      await tester.pumpWidget(buildDock());
      final dockRect = tester.getRect(find.byType(FuncBottomNavDock));
      final lensFinder = find.byKey(const ValueKey('nav-sliding-lens'));

      // (a) Dual-layer DockLensComposite keeps outside icons strictly outlined
      // while the inside lens renders filled active icons; delayed selectedIndex
      // update keeps the lens anchored until settled.
      final scrub = await tester.startGesture(
        Offset(dockRect.left + 35, dockRect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 8));
      for (var i = 0; i < 16; i++) {
        await scrub.moveBy(const Offset(13, 0));
        await tester.pump(const Duration(milliseconds: 8));
      }
      final midIcons = tester
          .widgetList<Icon>(find.byType(Icon))
          .map((i) => i.icon)
          .toList();
      expect(midIcons.take(5), everyElement(AppIcons.home));
      expect(midIcons.skip(5), everyElement(AppIcons.homeFilled));
      await scrub.up();
      await tester.pump(const Duration(milliseconds: 8));
      final target = pendingTarget!;
      expect(target, greaterThanOrEqualTo(3));
      expect(selected, 0);
      expect(lensFinder, findsOneWidget);
      setDockState!(() => selected = target);
      await tester.pumpAndSettle();
      expect(find.byType(Icon), findsNWidgets(5));
      expect(
        tester.widget<Icon>(find.byType(Icon).at(target)).icon,
        AppIcons.homeFilled,
      );
      expect(
        tester.widget<Text>(find.text('T$target')).style?.fontWeight,
        FontWeight.w600,
      );

      // (a2) Standard glass and reduceMotion avoid dock swell jumps (MOTION-02).
      await tester.pumpWidget(
        buildDock(glassMode: GlassMaterialMode.standard, reduceMotion: true),
      );
      final rmPress = await tester.startGesture(
        Offset(dockRect.left + 35, dockRect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 16));
      final surface = tester.widget<FuncBottomNavSurface>(
        find.byType(FuncBottomNavSurface),
      );
      expect(surface.swell?.value, 0.0);
      await rmPress.up();
      await tester.pumpAndSettle();
      await tester.pumpWidget(buildDock());

      // (b) selectedIndex == null press+release keeps lens visible without flashing off.
      setDockState!(() => selected = null);
      await tester.pumpAndSettle();
      expect(lensFinder, findsNothing);
      calls = 0;
      final nullTap = await tester.startGesture(
        Offset(dockRect.left + 105, dockRect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 8));
      expect(lensFinder, findsOneWidget);
      await nullTap.up();
      await tester.pump(const Duration(milliseconds: 8));
      expect(lensFinder, findsOneWidget);
      expect(calls, 1);
      await tester.pumpAndSettle();
      expect(lensFinder, findsNothing);

      // (c) Tapping a different tab and swiping up off the bar still commits
      // that tab on release without engaging horizontal branch scrubbing.
      setDockState!(() => selected = 1);
      await tester.pumpAndSettle();
      calls = 0;
      scrubbed = false;
      final upDrift = await tester.startGesture(
        Offset(dockRect.left + 245, dockRect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 8));
      for (var i = 0; i < 6; i++) {
        await upDrift.moveBy(const Offset(2, -12));
        await tester.pump(const Duration(milliseconds: 8));
      }
      await upDrift.up();
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(scrubbed, isFalse);

      // (d) ~20deg diagonal horizontal drag still engages scrubbing cleanly.
      scrubbed = false;
      final diagScrub = await tester.startGesture(
        Offset(dockRect.left + 35, dockRect.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 8));
      for (var i = 0; i < 6; i++) {
        await diagScrub.moveBy(const Offset(6, -2.2));
        await tester.pump(const Duration(milliseconds: 8));
      }
      expect(scrubbed, isTrue);
      await diagScrub.up();
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'desktop rail highlights downloads and bookmarks across branch and overlay routes',
    (tester) async {
      final router = await _pumpHome(
        tester,
        width: 1280,
        height: 800,
        desktopCommandBar: true,
      );
      ShellRail railWidget() =>
          tester.widget<ShellRail>(find.byType(ShellRail, skipOffstage: false));

      router.go('/recommended/downloads');
      await tester.pumpAndSettle();
      expect(railWidget().downloadsSelected, isTrue);
      expect(railWidget().bookmarksSelected, isFalse);

      router.go('/recommended/me?tab=bookmarks');
      await tester.pumpAndSettle();
      expect(railWidget().bookmarksSelected, isTrue);
      expect(railWidget().downloadsSelected, isFalse);

      router.go('/recommended/reverse-image');
      await tester.pumpAndSettle();
      expect(find.byType(ShellRail), findsOneWidget);
      expect(railWidget().bookmarksSelected, isFalse);
      expect(railWidget().downloadsSelected, isFalse);

      unawaited(router.push<void>('/downloads'));
      await tester.pumpAndSettle();
      expect(railWidget().downloadsSelected, isTrue);
      expect(railWidget().selectedIndex, isNull);
      router.pop();
      await tester.pumpAndSettle();

      unawaited(router.push<void>('/me?tab=following'));
      await tester.pumpAndSettle();
      expect(railWidget().bookmarksSelected, isFalse);
      expect(railWidget().selectedIndex, isNull);
      router.pop();
      await tester.pumpAndSettle();

      router.go('/settings/all');
      await tester.pumpAndSettle();
      expect(railWidget().settingsSelected, isTrue);

      unawaited(router.push<void>('/downloads'));
      await tester.pumpAndSettle();
      expect(railWidget().downloadsSelected, isTrue);
      expect(railWidget().settingsSelected, isFalse);
      expect(railWidget().selectedIndex, isNull);

      unawaited(router.push<void>('/downloads/illust/1'));
      await tester.pumpAndSettle();
      expect(railWidget().downloadsSelected, isTrue);
      expect(railWidget().settingsSelected, isFalse);
      expect(railWidget().selectedIndex, isNull);

      router.pop();
      await tester.pumpAndSettle();
      router.pop();
      await tester.pumpAndSettle();
      expect(railWidget().settingsSelected, isTrue);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'TabTransitionStyle.fade switches via opaque veil with zero OpacityLayer, preserves rapid switch holds, and honors reduced motion',
    (tester) async {
      final router = await _pumpHome(
        tester,
        width: 390,
        height: 844,
        tabTransition: TabTransitionStyle.fade,
      );
      await tester.pumpAndSettle();
      int opacityLayers() {
        var count = 0;
        void visit(Layer l) {
          if (l is OpacityLayer) count++;
          if (l is ContainerLayer) {
            for (var c = l.firstChild; c != null; c = c.nextSibling) {
              visit(c);
            }
          }
        }

        visit(tester.binding.renderViews.first.debugLayer!);
        return count;
      }

      Finder fadeVeilFinder() => find.descendant(
        of: find.byType(HomeBranchStack),
        matching: find.byWidgetPredicate(
          (w) => w is ColoredBox && w.color.a > 0.0 && w.color.a < 1.0,
        ),
      );

      var switchEndedCount = 0;
      void onSwitchEnd() => switchEndedCount++;
      RouteAnimationScope.addBranchSwitchListener(onSwitchEnd);
      addTearDown(
        () => RouteAnimationScope.removeBranchSwitchListener(onSwitchEnd),
      );

      expect(RouteAnimationScope.isBranchSwitching, isFalse);
      router.go('/ranking');
      await tester.pump();
      expect(RouteAnimationScope.isBranchSwitching, isTrue);
      await tester.pump(const Duration(milliseconds: 50));
      expect(fadeVeilFinder(), findsOneWidget);
      expect(opacityLayers(), 0);
      // Rapid second switch mid-veil must not drop hold refcount to 0.
      router.go('/search');
      await tester.pump();
      expect(RouteAnimationScope.isBranchSwitching, isTrue);
      expect(switchEndedCount, 0);
      await tester.pump(const Duration(milliseconds: 100));
      expect(fadeVeilFinder(), findsOneWidget);
      expect(opacityLayers(), 0);
      await tester.pumpAndSettle();
      expect(fadeVeilFinder(), findsNothing);
      expect(RouteAnimationScope.isBranchSwitching, isFalse);
      expect(switchEndedCount, 1);
      expect(find.byType(SearchHomePage), findsOneWidget);

      // Reduced motion jumps straight to destination without holding switch (`MOTION-02`).
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pump();
      router.go('/ranking');
      await tester.pump();
      expect(RouteAnimationScope.isBranchSwitching, isFalse);
      expect(find.byType(RankingPage), findsOneWidget);
    },
  );
}
