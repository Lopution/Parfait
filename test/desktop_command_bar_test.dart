import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/app.dart' show AppChrome;
import 'package:parfait/app/icons/app_icons.dart';
import 'package:parfait/app/layout/form_factor.dart';
import 'package:parfait/app/layout/window_layout_spec.dart'
    show WindowEnvironmentOverride;
import 'package:parfait/app/motion/motion_tokens.dart';
import 'package:parfait/app/motion/swipe_paging.dart'
    show SwipePagingRecognizer;
import 'package:parfait/app/pull_to_refresh.dart';
import 'package:parfait/app/widgets/smooth_wheel_scroll.dart';
import 'package:parfait/app/navigation/forward_history.dart';
import 'package:parfait/app/navigation/keyboard_back.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/navigation/route_extras.dart' show IllustRouteExtra;
import 'package:parfait/app/widgets/app_top_bar.dart';
import 'package:parfait/app/widgets/display_actions.dart';
import 'package:parfait/app/widgets/feed/feed_grid.dart' show IllustFeedGrid;
import 'package:parfait/app/widgets/func_bottom_nav.dart'
    show FuncBottomNavDestination;
import 'package:parfait/app/widgets/shell_rail.dart';
import 'package:parfait/app/window/desktop_command_bar.dart'
    show isDesktopPreHomePath;
import 'package:parfait/app/window/desktop_menu_bar.dart';
import 'package:parfait/app/window/desktop_title_bar.dart';
import 'package:parfait/core/entity/illust_store.dart';
import 'package:parfait/core/navigation/home_destination.dart';
import 'package:parfait/core/platform/desktop_window_channel.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/features/home/home_page.dart';
import 'package:parfait/features/home/recommended/recommended_home_page.dart';
import 'package:parfait/features/illust/detail/widgets/page_image.dart'
    show DetailPageImage;
import 'package:parfait/features/illust/viewer/image_viewer_page.dart';
import 'package:parfait/features/settings/settings_page.dart';
import 'package:parfait/l10n/app_localizations.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'helpers/connectivity_channels.dart';
import 'helpers/detail_world.dart';
import 'helpers/fake_account.dart';
import 'helpers/fake_settings.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/localized_app.dart';
import 'helpers/pixiv_router.dart';
import 'helpers/view_size.dart';

void _collectMenuItems(
  List<PlatformMenuItem> items,
  List<PlatformMenuItem> out,
) {
  for (final item in items) {
    out.add(item);
    switch (item) {
      case PlatformMenu(:final menus):
        _collectMenuItems(menus, out);
      case PlatformMenuItemGroup(:final members):
        _collectMenuItems(members, out);
      case _:
        break;
    }
  }
}

Future<Object?> _invokeNavCommand(String method) async {
  const codec = StandardMethodCodec();
  final completer = Completer<ByteData?>();
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        'parfait/navigation_commands',
        codec.encodeMethodCall(MethodCall(method)),
        completer.complete,
      );
  final reply = await completer.future;
  return reply == null ? null : codec.decodeEnvelope(reply);
}

DesktopWindowActions _commandBarActions({VoidCallback? onRestoreEditMenu}) =>
    DesktopWindowActions(
      onMinimize: () {},
      onToggleMaximize: () {},
      onClose: () {},
      onToggleFullScreen: () {},
      onStartDragging: () {},
      onTitleBarDoubleClick: () {},
      onRegionsChanged: (_) {},
      onRestoreEditMenu: onRestoreEditMenu,
    );

GoRouter _testRouter(
  Map<String, Widget Function(BuildContext, GoRouterState)> routes, {
  String initial = '/recommended',
  List<NavigatorObserver> observers = const [],
}) {
  final router = GoRouter(
    initialLocation: initial,
    observers: observers,
    routes: [
      for (final MapEntry(:key, :value) in routes.entries)
        GoRoute(path: key, builder: value),
    ],
  );
  addTearDown(router.dispose);
  return router;
}

GoRouter _simpleRouter(
  Map<String, Widget> pages, {
  String initial = '/recommended',
  List<NavigatorObserver> observers = const [],
}) => _testRouter(
  {for (final MapEntry(:key, :value) in pages.entries) key: (_, _) => value},
  initial: initial,
  observers: observers,
);

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
}

List<PlatformMenuItem> _allDesktopMenus(
  GoRouter router, {
  required AppLocalizations l10n,
  bool isFullScreen = false,
  VoidCallback? onCloseWindow,
  bool includeSystemQuit = false,
  List<HomeDestination> destinations = HomeDestination.values,
}) {
  final out = <PlatformMenuItem>[];
  _collectMenuItems(
    buildDesktopPlatformMenus(
      l10n: l10n,
      router: router,
      isFullScreen: isFullScreen,
      onCloseWindow: onCloseWindow,
      includeSystemQuit: includeSystemQuit,
      destinations: destinations,
    ),
    out,
  );
  return out;
}

Future<void> _pumpDesktopChrome(
  WidgetTester tester,
  GoRouter router, {
  Size size = const Size(1280, 800),
  Size? displaySize,
  TargetPlatform platform = TargetPlatform.windows,
  AppSettings? settings,
  DesktopWindowPlatformMetrics? metrics,
  DesktopWindowActions? actions,
  bool wrapWindowEnv = true,
  bool showSimulatedTrafficLights = false,
  ProviderContainer? container,
}) async {
  final resolved = settings ?? AppSettings.defaults();
  setViewSize(tester, size);
  await tester.pumpWidget(
    localizedRouterApp(
      router,
      container: container,
      overrides: container != null ? null : await signedInAccountOverrides(),
      builder: (_, child) {
        final chrome = AppChrome(
          settings: resolved,
          router: router,
          child: child!,
        );
        if (!wrapWindowEnv) return chrome;
        return WindowEnvironmentOverride(
          displaySize: displaySize,
          targetPlatform: platform,
          desktopMetrics:
              metrics ??
              const DesktopWindowPlatformMetrics(usesSystemTitleBar: false),
          desktopActions: actions ?? DesktopWindowActions.noop,
          showSimulatedTrafficLights: showSimulatedTrafficLights,
          child: chrome,
        );
      },
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'DesktopMenuBar gates PlatformMenuBar to macOS and restores Edit menu',
    (tester) async {
      final router = _simpleRouter(const {'/recommended': SizedBox.shrink()});
      final overrides = await signedInAccountOverrides();

      var restoredEditMenu = 0;
      try {
        for (final (platform, matcher) in const [
          (TargetPlatform.windows, findsNothing),
          (TargetPlatform.linux, findsNothing),
          (TargetPlatform.macOS, findsOneWidget),
        ]) {
          debugDefaultTargetPlatformOverride = platform;
          await tester.pumpWidget(
            localizedRouterApp(
              router,
              overrides: overrides,
              builder: (_, child) => WindowEnvironmentOverride(
                displaySize: const Size(1280, 800),
                targetPlatform: platform,
                desktopActions: _commandBarActions(
                  onRestoreEditMenu: () => restoredEditMenu += 1,
                ),
                child: DesktopWindowFrame(
                  child: DesktopMenuBar(
                    settings: AppSettings.defaults(),
                    router: router,
                    child: child!,
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(
            find.byType(PlatformMenuBar),
            matcher,
            reason: 'PlatformMenuBar gating on $platform',
          );
        }
        expect(restoredEditMenu, greaterThanOrEqualTo(1));
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  test(
    'buildDesktopPlatformMenus wires macOS menus, provided items, and shortcuts',
    () {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final router = _simpleRouter(const {'/recommended': SizedBox.shrink()});
      var closed = 0;
      final l10n = lookupAppLocalizations(zhCN);
      final menus = buildDesktopPlatformMenus(
        l10n: l10n,
        router: router,
        isFullScreen: false,
        onCloseWindow: () => closed += 1,
        includeSystemQuit: true,
      );
      final topLabels = [for (final m in menus.cast<PlatformMenu>()) m.label];
      expect(topLabels, [
        'Parfait',
        l10n.menuFile,
        l10n.menuNavigate,
        l10n.menuView,
        l10n.menuWindow,
        l10n.menuHelp,
      ]);
      expect(topLabels, isNot(contains('Edit')));

      final all = <PlatformMenuItem>[];
      _collectMenuItems(menus, all);
      final providedTypes = {
        for (final item in all.whereType<PlatformProvidedMenuItem>()) item.type,
      };
      expect(
        providedTypes,
        containsAll(const [
          PlatformProvidedMenuItemType.about,
          PlatformProvidedMenuItemType.servicesSubmenu,
          PlatformProvidedMenuItemType.hide,
          PlatformProvidedMenuItemType.hideOtherApplications,
          PlatformProvidedMenuItemType.showAllApplications,
          PlatformProvidedMenuItemType.quit,
          PlatformProvidedMenuItemType.arrangeWindowsInFront,
        ]),
      );
      final labels = {for (final item in all) item.label};
      expect(labels, isNot(contains(l10n.railExpand)));
      expect(labels, isNot(contains(l10n.railCollapse)));
      expect(
        labels,
        containsAll([
          l10n.menuPreferences,
          l10n.menuEnterFullScreen,
          l10n.navBack,
          l10n.navForward,
          l10n.refresh,
          l10n.railBookmarks,
          l10n.railDownloads,
          l10n.searchTitle,
          l10n.windowClose,
        ]),
      );
      PlatformMenuItem itemOf(String label) =>
          all.firstWhere((e) => e.label == label);
      final closeItem = itemOf(l10n.windowClose);
      expect(
        closeItem.shortcut,
        const SingleActivator(LogicalKeyboardKey.keyW, meta: true),
      );
      closeItem.onSelected!();
      expect(closed, 1);
      expect(
        itemOf(l10n.searchTitle).shortcut,
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true),
      );
      expect(
        itemOf(l10n.menuPreferences).shortcut,
        const SingleActivator(LogicalKeyboardKey.comma, meta: true),
      );
      expect(HomeDestination.values, hasLength(5));
    },
  );

  testWidgets(
    'ForwardHistoryStack replays per-branch forward entries and debounces mouse back/forward',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final router = _simpleRouter(const {
          '/recommended': Text('rec'),
          '/recommended/work-1': Text('rec-1'),
          '/recommended/work-2': Text('rec-2'),
          '/ranking': Text('rank'),
          '/ranking/work-9': Text('rank-9'),
        });
        await tester.pumpWidget(
          localizedRouterApp(
            router,
            builder: (_, child) => KeyboardBack(router: router, child: child!),
          ),
        );
        await tester.pumpAndSettle();

        final history = ForwardHistoryStack.ofRouter(router);
        Future<void> push(String path) async {
          unawaited(router.push(path));
          await tester.pumpAndSettle();
        }

        final pointer = TestPointer(7, PointerDeviceKind.mouse);
        Future<void> mouseClick(int buttons) async {
          await tester.sendEventToBinding(
            pointer.down(const Offset(50, 50), buttons: buttons),
          );
          await tester.sendEventToBinding(pointer.up());
        }

        await push('/recommended/work-1');
        expect(find.text('rec-1'), findsOneWidget);
        expect(history.stateListenable.value.canGoBack, isTrue);
        expect(history.stateListenable.value.canGoForward, isFalse);

        // Mouse back pops and records forward entry in recommended bucket.
        await tester.sendEventToBinding(pointer.hover(const Offset(50, 50)));
        await mouseClick(kBackMouseButton);
        await tester.pumpAndSettle();
        expect(find.text('rec'), findsOneWidget);
        expect(history.stateListenable.value.canGoForward, isTrue);

        // Cross-source debounce within 120ms suppresses duplicate nav commands.
        await push('/recommended/work-1');
        await push('/recommended/work-2');
        expect(find.text('rec-2'), findsOneWidget);

        await mouseClick(kBackMouseButton);
        await _invokeNavCommand('back');
        await tester.pumpAndSettle();
        expect(find.text('rec-1'), findsOneWidget);

        await mouseClick(kForwardMouseButton);
        await _invokeNavCommand('forward');
        await tester.pumpAndSettle();
        expect(find.text('rec-2'), findsOneWidget);

        // Per-branch isolation: switching to /ranking keeps forward stack separated.
        await history.goBack();
        await tester.pumpAndSettle();
        expect(history.stateListenable.value.canGoForward, isTrue);

        router.go('/ranking');
        await tester.pumpAndSettle();
        expect(history.stateListenable.value.canGoForward, isFalse);

        await push('/ranking/work-9');
        await history.goBack();
        await tester.pumpAndSettle();
        expect(history.stateListenable.value.canGoForward, isTrue);
        expect(await history.goForward(), isTrue);
        await tester.pumpAndSettle();
        expect(find.text('rank-9'), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'AppChrome isolates Router BlockSemantics so DesktopCommandBar remains reachable in semantics',
    (tester) async {
      final semantics = tester.ensureSemantics();
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await seedSettings(AppSettings.defaults());
        final router = _simpleRouter(const {
          '/recommended': Scaffold(body: Text('home body')),
        });
        await _pumpDesktopChrome(tester, router, wrapWindowEnv: false);

        final refresh = find.byKey(const Key('desktop-command-refresh'));
        expect(refresh, findsOneWidget);
        final node = tester.getSemantics(refresh);
        expect(node.flagsCollection.isButton, isTrue);
        final rootNode = tester
            .binding
            .renderViews
            .first
            .owner!
            .semanticsOwner!
            .rootSemanticsNode!;
        var reachedButtonFromRoot = false;
        var foundRefreshTooltip = false;
        bool visit(SemanticsNode current) {
          if (current.id == node.id) reachedButtonFromRoot = true;
          if (current.tooltip.isNotEmpty) foundRefreshTooltip = true;
          current.visitChildren(visit);
          return true;
        }

        visit(rootNode);
        expect(reachedButtonFromRoot, isTrue);
        expect(foundRefreshTooltip, isTrue);
      } finally {
        debugDefaultTargetPlatformOverride = null;
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'wide AppChrome keeps HomePage element and state mounted across ImageViewerPage push and pop',
    (tester) async {
      answerConnectivityChannels();
      VisibilityDetectorController.instance.updateInterval = Duration.zero;
      try {
        for (final platform in const [
          TargetPlatform.windows,
          TargetPlatform.macOS,
        ]) {
          debugDefaultTargetPlatformOverride = platform;
          await seedSettings(AppSettings.defaults());
          final (container, _, _) = await makeWorld();
          final entity = parseIllust(illustJson(42));
          container.read(illustStoreProvider).mergeAll([entity]);
          final router = pixivRouter('/recommended');
          await _pumpDesktopChrome(
            tester,
            router,
            displaySize: const Size(1280, 800),
            platform: platform,
            container: container,
            showSimulatedTrafficLights: platform == TargetPlatform.macOS,
            metrics: platform == TargetPlatform.macOS
                ? const DesktopWindowPlatformMetrics(
                    usesSystemTitleBar: false,
                    trafficLightWidth: 78,
                    trafficLightHeight: 16,
                  )
                : null,
          );

          final homeElement = tester.element(find.byType(HomePage));
          final homeState = tester.state(find.byType(HomePage));
          expect(find.byKey(const Key('desktop-command-bar')), findsOneWidget);

          unawaited(
            router.push<void>(
              '/recommended/illust/42',
              extra: IllustRouteExtra(entity: entity, heroScope: 'feed'),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byType(DetailPageImage).first);
          await tester.pumpAndSettle();
          expect(find.byType(ImageViewerPage), findsOneWidget);
          expect(find.byKey(const Key('desktop-command-bar')), findsNothing);
          expect(
            tester.element(find.byType(HomePage, skipOffstage: false)),
            same(homeElement),
            reason: '$platform HomePage element identity while viewer open',
          );
          expect(
            tester.state(find.byType(HomePage, skipOffstage: false)),
            same(homeState),
            reason: '$platform HomePage state identity while viewer open',
          );

          await tester.tap(find.byType(ParfaitBackButton).last);
          await tester.pumpAndSettle();
          expect(find.byType(ImageViewerPage), findsNothing);
          expect(find.byKey(const Key('desktop-command-bar')), findsOneWidget);
          expect(
            tester.element(find.byType(HomePage)),
            same(homeElement),
            reason: '$platform HomePage element identity after viewer close',
          );
          expect(
            tester.state(find.byType(HomePage)),
            same(homeState),
            reason: '$platform HomePage state identity after viewer close',
          );
          await _unmount(tester);
        }
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'context menus open on the root navigator and offstage branch modals do not lock active branch forward history',
    (tester) async {
      final router = pixivRouter('/recommended');
      setViewSize(tester, const Size(1280, 800));
      await tester.pumpWidget(
        localizedRouterApp(
          router,
          overrides: [...await signedInAccountOverrides()],
        ),
      );
      await tester.pumpAndSettle();

      final history = ForwardHistoryStack.ofRouter(router);
      final branch0Context = tester.element(find.byType(RecommendedHomePage));

      // Display-action context menu pushes onto root navigator, not branch.
      unawaited(
        showDisplayActions(
          branch0Context,
          position: const Offset(200, 200),
          onLongPress: () {},
          actions: [
            DisplayAction(
              icon: AppIcons.copy,
              label: 'Copy',
              onSelected: () {},
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Copy'), findsOneWidget);
      expect(
        tester.getSize(find.byType(ParfaitMenuRow).first).height,
        greaterThanOrEqualTo(36),
      );
      expect(history.hasOpenModal, isTrue);
      expect(
        Navigator.of(branch0Context, rootNavigator: false).canPop(),
        isFalse,
      );
      expect(
        Navigator.of(branch0Context, rootNavigator: true).canPop(),
        isTrue,
      );
      Navigator.of(branch0Context, rootNavigator: true).pop();
      await tester.pumpAndSettle();
      expect(history.hasOpenModal, isFalse);

      // A local branch modal on /recommended must not lock /ranking.
      unawaited(
        showDialog<void>(
          context: branch0Context,
          useRootNavigator: false,
          builder: (_) => const AlertDialog(content: Text('local-modal')),
        ),
      );
      await tester.pumpAndSettle();
      expect(history.hasOpenModal, isTrue);
      router.go('/ranking');
      await tester.pumpAndSettle();
      expect(history.hasOpenModal, isFalse);
      router.go('/recommended');
      await tester.pumpAndSettle();
      expect(history.hasOpenModal, isTrue);
      Navigator.of(branch0Context, rootNavigator: false).pop();
      await tester.pumpAndSettle();
      expect(history.hasOpenModal, isFalse);
      await _unmount(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'open root modals and text-editing focus suppress macOS menu actions',
    (tester) async {
      setViewSize(tester, const Size(1280, 800));
      final history = ForwardHistoryStack.detached();
      final router = _simpleRouter(
        const {
          '/recommended': Scaffold(
            body: TextField(key: Key('home-text-field')),
          ),
          '/settings/all': Scaffold(body: Text('settings-body')),
        },
        observers: [history.rootObserver],
      );
      history.attachRouter(router);
      await tester.pumpWidget(
        localizedRouterApp(
          router,
          overrides: [...await signedInAccountOverrides()],
        ),
      );
      await tester.pumpAndSettle();

      final l10n = lookupAppLocalizations(zhCN);
      final rootCtx = router.routerDelegate.navigatorKey.currentContext!;
      unawaited(
        showDialog<void>(
          context: rootCtx,
          useRootNavigator: true,
          builder: (_) => const AlertDialog(content: Text('root-modal')),
        ),
      );
      await tester.pumpAndSettle();
      final blockedItems = _allDesktopMenus(router, l10n: l10n);
      for (final label in [
        l10n.menuPreferences,
        l10n.searchTitle,
        l10n.refresh,
      ]) {
        expect(
          blockedItems.firstWhere((e) => e.label == label).onSelected,
          isNull,
          reason: '$label must stay disabled while modal is open',
        );
      }
      Navigator.of(rootCtx, rootNavigator: true).pop();
      await tester.pumpAndSettle();

      // Text-editing focus suppresses macOS menu callbacks.
      await tester.tap(find.byKey(const Key('home-text-field')));
      await tester.pump();
      _allDesktopMenus(
        router,
        l10n: l10n,
      ).firstWhere((e) => e.label == l10n.menuPreferences).onSelected!();
      await tester.pump();
      expect(liveRouterUri(router).path, '/recommended');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'pre-home routes deactivate DesktopCommandBarScope so pushed pages keep BackButton',
    (tester) async {
      final preHomeRouter = _simpleRouter(const {
        '/user-agreement': Scaffold(
          appBar: AppTopBar(title: Text('agreement')),
          body: Text('agreement-body'),
        ),
        '/login': Scaffold(
          appBar: AppTopBar(title: Text('login')),
          body: Text('login-body'),
        ),
      }, initial: '/user-agreement');
      await _pumpDesktopChrome(tester, preHomeRouter, wrapWindowEnv: false);

      unawaited(preHomeRouter.push('/login'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('desktop-command-back')), findsNothing);
      expect(find.byType(ParfaitBackButton), findsOneWidget);
      await tester.tap(find.byType(ParfaitBackButton));
      await tester.pumpAndSettle();
      expect(find.text('agreement-body'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  test(
    'isDesktopPreHomePath classifies pre-home routes and buildDesktopPlatformMenus honors custom destination order',
    () {
      expect(isDesktopPreHomePath('/login'), isTrue);
      expect(isDesktopPreHomePath('/user-agreement'), isTrue);
      expect(isDesktopPreHomePath('/welcome/language'), isTrue);
      expect(isDesktopPreHomePath('/recommended'), isFalse);

      final router = _simpleRouter(const {'/recommended': SizedBox.shrink()});
      final l10n = lookupAppLocalizations(zhCN);
      final customMenus = buildDesktopPlatformMenus(
        l10n: l10n,
        router: router,
        isFullScreen: false,
        destinations: const [HomeDestination.ranking, HomeDestination.me],
      );
      final navMenu = customMenus.cast<PlatformMenu>().firstWhere(
        (m) => m.label == l10n.menuNavigate,
      );
      final navItems = <PlatformMenuItem>[];
      _collectMenuItems(navMenu.menus, navItems);
      SingleActivator shortcut(String label) =>
          navItems.firstWhere((e) => e.label == label).shortcut!
              as SingleActivator;
      expect(
        (shortcut(l10n.homeRanking).trigger, shortcut(l10n.homeRanking).meta),
        (LogicalKeyboardKey.digit1, true),
      );
      expect(
        (shortcut(l10n.homeMe).trigger, shortcut(l10n.homeMe).meta),
        (LogicalKeyboardKey.digit2, true),
      );
      expect(navItems.where((e) => e.label == l10n.homeRecommended), isEmpty);
    },
  );

  testWidgets(
    'Account settings menu entry opens AccountSettingsPage and re-targets wide SettingsPage',
    (tester) async {
      final router = _testRouter({
        '/recommended': (_, _) => const Scaffold(body: SizedBox.expand()),
        '/settings/account': (_, state) => SettingsAdaptiveHost(
          location: state.uri.toString(),
          narrowPage: const AccountSettingsPage(),
        ),
      });
      await _pumpDesktopChrome(tester, router, size: const Size(600, 800));
      Future<void> openAccountSettings() async {
        await tester.tap(find.byKey(const Key('desktop-command-account')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('desktop-command-account-settings')),
        );
        await tester.pumpAndSettle();
      }

      // <1044dp: Account settings opens AccountSettingsPage directly.
      await openAccountSettings();
      expect(liveRouterUri(router).path, '/settings/account');
      expect(find.byType(AccountSettingsPage), findsOneWidget);

      // >=1044dp: switching section then clicking Account settings re-selects Account.
      setViewSize(tester, const Size(1280, 800));
      await tester.pumpAndSettle();
      await tester.tap(find.text('语言').first);
      await tester.pumpAndSettle();
      expect(find.byType(LanguageSettingsPage), findsOneWidget);

      await openAccountSettings();
      expect(find.byType(AccountSettingsPage), findsOneWidget);
      await _unmount(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'DesktopCommandBar scrims and disables controls behind blocking modals while layered Cmd+W pops overlays first',
    (tester) async {
      await seedSettings(AppSettings.defaults());
      final history = ForwardHistoryStack.detached();
      final router = _simpleRouter(
        const {'/recommended': Scaffold(body: Text('home body'))},
        observers: [history.rootObserver],
      );
      history.attachRouter(router);
      await _pumpDesktopChrome(tester, router, wrapWindowEnv: false);

      // Transparent filter popover must not trigger the blocking modal scrim.
      final filter = find.byKey(const Key('desktop-command-filter'));
      await tester.tap(filter, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(history.hasBlockingModal, isFalse);
      expect(
        find.byKey(const Key('desktop-command-bar-modal-scrim')),
        findsNothing,
      );
      await tester.tap(filter, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();

      // Blocking dialog triggers scrim, disables controls, and layered Cmd+W pops it first.
      final navContext = router.routerDelegate.navigatorKey.currentContext!;
      unawaited(
        showDialog<void>(
          context: navContext,
          builder: (_) => const AlertDialog(title: Text('Blocking modal')),
        ),
      );
      await tester.pumpAndSettle();
      expect(history.hasBlockingModal, isTrue);
      expect(
        find.byKey(const Key('desktop-command-bar-modal-scrim')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<ParfaitTappable>(
              find.byKey(const Key('desktop-command-refresh')),
            )
            .onTap,
        isNull,
      );

      var closeCount = 0;
      final l10n = AppLocalizations.of(navContext);
      void invokeClose() => _allDesktopMenus(
        router,
        l10n: l10n,
        onCloseWindow: () => closeCount++,
      ).firstWhere((item) => item.label == l10n.windowClose).onSelected?.call();

      invokeClose();
      await tester.pumpAndSettle();
      expect(closeCount, 0);
      expect(history.hasBlockingModal, isFalse);
      expect(
        find.byKey(const Key('desktop-command-bar-modal-scrim')),
        findsNothing,
      );

      invokeClose();
      expect(closeCount, 1);
      await _unmount(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'desktop ShellRail adapts selection per OS, feed grid keeps top breathing room, and SwipePaging ignores mouse drag',
    (tester) async {
      expect(IllustFeedGrid.defaultPadding.top, ParfaitSpacing.md);

      // Desktop SwipePagingRecognizer rejects mouse drags while keeping touch.
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final recognizer = SwipePagingRecognizer()..onStart = (_) {};
      addTearDown(recognizer.dispose);
      try {
        expect(
          recognizer.isPointerAllowed(
            const PointerDownEvent(kind: PointerDeviceKind.mouse),
          ),
          isFalse,
        );
        expect(
          recognizer.isPointerAllowed(
            const PointerDownEvent(kind: PointerDeviceKind.touch),
          ),
          isTrue,
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }

      for (final platform in const [
        TargetPlatform.windows,
        TargetPlatform.macOS,
        TargetPlatform.linux,
      ]) {
        await tester.pumpWidget(
          localizedApp(
            theme: ThemeData(platform: platform),
            home: Scaffold(
              body: ShellRail(
                destinations: const [
                  FuncBottomNavDestination(icon: AppIcons.home, label: 'Home'),
                  FuncBottomNavDestination(
                    icon: AppIcons.ranking,
                    label: 'Ranking',
                  ),
                ],
                selectedIndex: 0,
                onSelected: (_) {},
                expanded: true,
                onToggle: () {},
                form: FormFactor.pc,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final rail = find.byType(ShellRail);
        final railDecor =
            tester
                    .widget<DecoratedBox>(
                      find
                          .descendant(
                            of: rail,
                            matching: find.byType(DecoratedBox),
                          )
                          .first,
                    )
                    .decoration
                as BoxDecoration;
        expect(
          railDecor.color,
          ParfaitTheme.colorsOf(tester.element(rail)).surfaces.pageGrouped,
        );
        expect(
          find.descendant(
            of: rail,
            matching: find.byWidgetPredicate(
              (w) => w is PositionedDirectional && w.width == 3,
            ),
          ),
          findsOneWidget,
          reason: 'Leading accent bar on $platform',
        );
        expect(
          find.descendant(of: rail, matching: find.byType(Material)),
          findsNothing,
          reason: 'Zero Material widgets inside ShellRail on $platform',
        );
      }
    },
  );

  testWidgets(
    'ShellRail preserves keyboard focus across collapse/expand and uses SmoothWheelScroll',
    (tester) async {
      var expanded = false;
      var reduce = false;
      late StateSetter setHostState;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return MotionScope(
              reduce: reduce,
              child: localizedApp(
                home: Align(
                  alignment: AlignmentDirectional.topStart,
                  child: ShellRail(
                    destinations: const [
                      FuncBottomNavDestination(
                        icon: AppIcons.home,
                        label: 'Home',
                      ),
                      FuncBottomNavDestination(
                        icon: AppIcons.ranking,
                        label: 'Ranking',
                      ),
                    ],
                    selectedIndex: 0,
                    onSelected: (_) {},
                    form: FormFactor.touch,
                    expanded: expanded,
                    canToggle: true,
                    onToggle: () => setState(() => expanded = !expanded),
                  ),
                ),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(ShellRail),
          matching: find.byType(SmoothWheelScroll),
        ),
        findsOneWidget,
      );

      final rankingFocus = Focus.of(tester.element(find.text('Ranking')));
      rankingFocus.requestFocus();
      await tester.pump();
      expect(rankingFocus.hasPrimaryFocus, isTrue);

      setHostState(() => expanded = true);
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byType(ShellRail)).width,
        ShellRail.expandedWidth,
      );
      expect(rankingFocus.hasPrimaryFocus, isTrue);
      expect(
        Focus.of(tester.element(find.text('Ranking'))),
        same(rankingFocus),
      );

      setHostState(() {
        reduce = true;
        expanded = false;
      });
      await tester.pump();
      expect(tester.getSize(find.byType(ShellRail)).width, ShellRail.width);
      expect(rankingFocus.hasPrimaryFocus, isTrue);
    },
  );

  testWidgets(
    'ParfaitScrollbar widens on hover, PullToRefresh unifies desktop scrollbar, and SmoothWheelScroll handles Android mouse wheel',
    (tester) async {
      ScrollbarPainter painterOf() => tester
          .widgetList<CustomPaint>(
            find.descendant(
              of: find.byType(ParfaitScrollbar),
              matching: find.byType(CustomPaint),
            ),
          )
          .map((w) => w.foregroundPainter)
          .whereType<ScrollbarPainter>()
          .single;

      final sbController = ScrollController();
      addTearDown(sbController.dispose);
      Future<void> pumpScrollbar({required bool reduce}) => tester.pumpWidget(
        MotionScope(
          reduce: reduce,
          child: localizedApp(
            theme: ThemeData(platform: TargetPlatform.windows),
            body: SizedBox(
              width: 300,
              height: 300,
              child: ParfaitScrollbar(
                controller: sbController,
                thumbVisibility: true,
                child: ScrollConfiguration(
                  behavior: const ScrollBehavior().copyWith(scrollbars: false),
                  child: ListView.builder(
                    controller: sbController,
                    itemCount: 50,
                    itemBuilder: (_, i) =>
                        SizedBox(height: 40, child: Text('$i')),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await pumpScrollbar(reduce: false);
      await tester.pumpAndSettle();
      final restingAlpha = painterOf().color.a;
      expect(painterOf().thickness, ParfaitScrollbar.restingThickness);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(10, 10));
      await tester.pump();
      await mouse.moveTo(const Offset(295, 40));
      await tester.pumpAndSettle();
      expect(painterOf().thickness, ParfaitScrollbar.hoverThickness);
      expect(painterOf().color.a, greaterThan(restingAlpha));

      await mouse.moveTo(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(painterOf().thickness, ParfaitScrollbar.restingThickness);

      // Reduced motion snaps hover thickness in a single frame.
      await pumpScrollbar(reduce: true);
      await tester.pump();
      await mouse.moveTo(const Offset(295, 40));
      await tester.pump();
      expect(painterOf().thickness, ParfaitScrollbar.hoverThickness);
      await mouse.removePointer();

      // PullToRefresh uses ParfaitScrollbar on desktop.
      final feedController = ScrollController();
      addTearDown(feedController.dispose);
      await tester.pumpWidget(
        localizedApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          body: PullToRefresh(
            scrollController: feedController,
            onRefresh: () async {},
            child: ListView.builder(
              controller: feedController,
              itemCount: 30,
              itemBuilder: (_, i) => SizedBox(height: 40, child: Text('f$i')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ParfaitScrollbar), findsOneWidget);

      // SmoothWheelScroll handles discrete mouse wheels on Android tablets too.
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final wheelController = ScrollController();
      addTearDown(wheelController.dispose);
      try {
        await tester.pumpWidget(
          MotionScope(
            reduce: true,
            child: localizedApp(
              theme: ThemeData(platform: TargetPlatform.android),
              body: SmoothWheelScroll(
                controller: wheelController,
                builder: (_, c, p) => ListView.builder(
                  controller: c,
                  physics: p,
                  itemCount: 100,
                  itemBuilder: (_, i) =>
                      SizedBox(height: 40, child: Text('$i')),
                ),
              ),
            ),
          ),
        );
        final wheel = TestPointer(9, PointerDeviceKind.mouse);
        await tester.sendEventToBinding(wheel.hover(const Offset(200, 200)));
        await tester.pump();
        await tester.sendEventToBinding(wheel.scroll(const Offset(0, 120)));
        await tester.pump();
        expect(wheelController.offset, closeTo(120, 0.5));
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
}
