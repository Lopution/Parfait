import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/actionqueue/action_bootstrap.dart';
import '../../core/log.dart';
import '../../core/navigation/home_destination.dart';
import '../../core/network/network_restore_signal.dart';
import '../../core/platform/app_root_pipeline_owner.dart';
import '../../core/settings/app_settings.dart';
import '../../core/settings/appearance_providers.dart';
import '../../core/settings/settings_controller.dart';
import '../../l10n/context.dart';
import '../icons/app_icons.dart';
import '../layout/app_breakpoints.dart';
import '../layout/form_factor.dart';
import '../ui/ui.dart';
import '../motion/motion_tokens.dart';
import '../motion/page_transitions.dart' show CappedSnapshotWidget;
import '../motion/scroll_hide.dart';
import '../motion/still_work.dart';
import '../motion/swipe_paging.dart';
import '../navigation/desktop_rail_route.dart';
import '../navigation/forward_history.dart';
import '../navigation/home_shell_metrics.dart';
import '../navigation/route_facade.dart';
import 'func_bottom_nav.dart';
import 'prompt_anchor.dart';
import 're_tap_scroll.dart';
import 'settings/persist_settings.dart';
import 'shell_rail.dart';
import '../window/desktop_command_bar_scope.dart' show DesktopCommandBarScope;

export 're_tap_scroll.dart' show ReTapChannel, reTapScrollToTop;

/// The home shell container. Branches stay mounted in place so stacks and
/// scroll positions survive switches (`NAV-12`, `NAV-21`), ordered per
/// `homeArrangementProvider` (`NAV-19`). Wide layouts mount [ShellRail]
/// (`NAV-20`); phones allow root-page horizontal branch swipes (`SwipePaging`).
/// Off-screen bar branches mount lazily on still frames (`StillWork`).
class HomeBranchStack extends ConsumerStatefulWidget {
  const HomeBranchStack({
    super.key,
    required this.shell,
    required this.children,
  });

  final StatefulNavigationShell shell;
  final List<Widget> children;

  /// Re-tap events of the enclosing home shell; null outside it.
  static ReTapChannel? reTapOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_HomeBranchScope>()?.channel;

  @override
  ConsumerState<HomeBranchStack> createState() => _HomeBranchStackState();
}

class _HomeBranchStackState extends ConsumerState<HomeBranchStack>
    with
        TickerProviderStateMixin,
        WidgetsBindingObserver,
        StillWork,
        SwipePaging {
  late final _switch = AnimationController(vsync: this, value: 1);
  late final _navVisibility = AnimationController(vsync: this, value: 1);
  late final _railOpen = AnimationController(vsync: this);
  final _switchSnapshot = SnapshotController(),
      _idleSnapshot = SnapshotController();
  final _reTap = ReTapChannel();
  final _navBarVisibleExtent = ValueNotifier(0.0),
      _railExtent = ValueNotifier(0.0);
  final _modalScrim = HomeShellModalScrim();
  final _mounted = <int>{};
  final _scrollHide = ScrollHideTracker();
  final _swipe = ValueNotifier<double?>(null);
  int _switchGeneration = 0, _current = 0;
  int? _outgoing, _swipeLo, _swipeHi, _returnBranch;
  double _railOpenTarget = 0, _bottomBarExtent = 0;
  bool _railOpenInitialized = false,
      _rail = false,
      _touchExploration = false,
      _branch4LeftOnDedicatedSection = false,
      _routerRebuildPending = false;
  List<int> _barBranches = const [];
  VoidCallback? _swipeHold;
  GoRouter? _watchedRouter;
  Object? _switchAnimKey;
  Animation<Offset> _inSlide = _still, _outSlide = _still;
  Animation<double> _inFade = kAlwaysCompleteAnimation,
      _outFade = kAlwaysCompleteAnimation;
  DesktopRailSection _lastRailSection = DesktopRailSection.none;
  late final ProviderContainer _container;

  bool get _hasSwipe =>
      _swipe.value != null || _swipeLo != null || _swipeHi != null;

  @override
  void initState() {
    super.initState();
    _current = widget.shell.currentIndex;
    _modalScrim.setActiveBranch(_current);
    _mounted.add(_current);
    scheduleStillWork();
    _container = ProviderScope.containerOf(context, listen: false);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden) _rememberDestination();
    if (state
        case AppLifecycleState.hidden ||
            AppLifecycleState.paused ||
            AppLifecycleState.resumed) {
      _scrollHide.reset();
      if (_hasSwipe) setState(_dropSwipe);
    }
    if (state == AppLifecycleState.resumed &&
        mounted &&
        !_rail &&
        _navVisibility.value < 1.0) {
      slideChrome(context, _navVisibility, hidden: false);
    }
  }

  /// Saves the destination on screen while `homeStartLastUsed` is active.
  void _rememberDestination() {
    final name = HomeDestination.ofBranch(_current).name;
    final settings = _container.read(settingsProvider).value;
    if (settings == null ||
        settings.homeStartPage != homeStartLastUsed ||
        settings.lastHomeDestination == name) {
      return;
    }
    unawaited(
      _container
          .read(settingsProvider.notifier)
          .patch((s) => s.copyWith(lastHomeDestination: name))
          .catchError((Object error, _) {
            log('home destination not remembered: $error');
          }),
    );
  }

  Duration _switchDuration(BuildContext context, {required bool rail}) {
    if (ref.read(tabTransitionStyleProvider) == TabTransitionStyle.none) {
      return Duration.zero;
    }
    return MotionTokens.resolve(
      context,
      rail ? MotionTokens.desktopPageTransition : MotionTokens.branchSwitch,
    );
  }

  int get _meBranch => HomeDestination.me.branchIndex;

  GlobalKey<NavigatorState>? get _meNavKey =>
      _meBranch < widget.shell.route.branches.length
      ? widget.shell.route.branches[_meBranch].navigatorKey
      : null;

  Uri? _meTopUri(GoRouter? router) => router == null || _meNavKey == null
      ? null
      : branchTopUri(router, _meNavKey!);

  bool _hasRail(BuildContext context) =>
      FormFactor.of(context).hasRail(MediaQuery.sizeOf(context).width);

  DesktopRailSection _computeRailSection(GoRouter? router) {
    final key = _meNavKey;
    return router == null || key == null || _current != _meBranch
        ? DesktopRailSection.none
        : desktopRailSectionOfBranch(router, key);
  }

  void _onRouterChanged() {
    if (!mounted) return;
    final router = _watchedRouter;
    final nextSection = _computeRailSection(router);
    final prevSection = _lastRailSection;
    final meTopPath = _meTopUri(router)?.path;
    if (prevSection != DesktopRailSection.none &&
        nextSection == DesktopRailSection.none &&
        _returnBranch != null &&
        _current == _meBranch &&
        meTopPath == '/settings') {
      final target = _returnBranch!;
      _returnBranch = null;
      _lastRailSection = DesktopRailSection.none;
      if (router != null) {
        ForwardHistoryStack.ofRouter(
          router,
        ).suppressOrDiscardForward('settings', locationPrefix: '/settings/');
      }
      scheduleMicrotask(() => mounted ? widget.shell.goBranch(target) : null);
      return;
    }
    final desktopOwned = DesktopCommandBarScope.isActiveOf(context);
    if (desktopOwned && nextSection != DesktopRailSection.none) {
      _branch4LeftOnDedicatedSection = true;
    } else if (!desktopOwned || meTopPath == '/settings') {
      _branch4LeftOnDedicatedSection = false;
    }
    if (nextSection == prevSection) return;
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase == SchedulerPhase.persistentCallbacks ||
        scheduler.schedulerPhase == SchedulerPhase.midFrameMicrotasks) {
      if (_routerRebuildPending) return;
      _routerRebuildPending = true;
      scheduler.addPostFrameCallback((_) {
        _routerRebuildPending = false;
        if (mounted) setState(() {});
      });
      return;
    }
    setState(() {});
  }

  void _selectHomeDestination(HomeDestination d) {
    if (mounted) _select(d.branchIndex);
  }

  void _attachRouter(GoRouter? next) {
    if (identical(next, _watchedRouter)) return;
    final prev = _watchedRouter;
    if (prev != null) {
      prev.routerDelegate.removeListener(_onRouterChanged);
      ForwardHistoryStack.ofRouter(
        prev,
      ).unregisterHomeDestinationSelector(_selectHomeDestination);
    }
    _watchedRouter = next;
    if (next != null) {
      next.routerDelegate.addListener(_onRouterChanged);
      ForwardHistoryStack.ofRouter(
        next,
      ).registerHomeDestinationSelector(_selectHomeDestination);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _attachRouter(GoRouter.maybeOf(context));
    _switch.duration = _switchDuration(context, rail: _hasRail(context));
    _navVisibility.duration = MotionTokens.resolve(
      context,
      MotionTokens.chrome,
    );
    _touchExploration = MediaQuery.accessibleNavigationOf(context);
    if (_touchExploration) _navVisibility.value = 1;
  }

  @override
  void didUpdateWidget(HomeBranchStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    final index = widget.shell.currentIndex;
    if (index == _current) return;
    final previous = _current;
    _dropSwipe();
    _mounted.add(index);
    _outgoing = previous;
    _current = index;
    _modalScrim.setActiveBranch(_current);
    if (_current == _meBranch &&
        previous != _meBranch &&
        DesktopCommandBarScope.isActiveOf(context) &&
        _computeRailSection(_watchedRouter) != DesktopRailSection.none) {
      _returnBranch ??= previous;
      _branch4LeftOnDedicatedSection = true;
    } else if (_current != _meBranch) {
      _returnBranch = null;
    }
    final generation = ++_switchGeneration;
    final duration = _switchDuration(context, rail: _hasRail(context));
    if (duration == Duration.zero) {
      _outgoing = null;
      _switchSnapshot.allowSnapshotting = false;
      _switch.value = 1;
      return;
    }
    // Reset before deferring so rapid back-to-back switches never inherit a
    // live `allowSnapshotting == true` from an interrupted switch on frame 0.
    _switchSnapshot.allowSnapshotting = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          generation != _switchGeneration ||
          _outgoing == null ||
          !_switch.isAnimating) {
        return;
      }
      _switchSnapshot.allowSnapshotting = true;
    });
    final releaseSemantics = AppRootPipelineOwner.holdSemantics();
    _switch
      ..duration = duration
      ..forward(from: 0).whenCompleteOrCancel(() {
        releaseSemantics();
        if (!mounted || generation != _switchGeneration) return;
        _switchSnapshot.allowSnapshotting = false;
        setState(() => _outgoing = null);
      });
  }

  @override
  void dispose() {
    _releaseSwipeHold();
    _attachRouter(null);
    _rememberDestination();
    WidgetsBinding.instance.removeObserver(this);
    _reTap.dispose();
    _swipe.dispose();
    _switch.dispose();
    _switchSnapshot.dispose();
    _idleSnapshot.dispose();
    _navVisibility.dispose();
    _navBarVisibleExtent.dispose();
    _railOpen.dispose();
    _railExtent.dispose();
    _modalScrim.dispose();
    super.dispose();
  }

  @override
  bool runStillWork() {
    for (final branch in _barBranches) {
      if (_mounted.contains(branch) || branch >= widget.children.length) {
        continue;
      }
      setState(() => _mounted.add(branch));
      return true;
    }
    return false;
  }

  void _select(int index) {
    _returnBranch = null;
    final shell = widget.shell;
    if (index == _meBranch &&
        DesktopCommandBarScope.isActiveOf(context) &&
        (_branch4LeftOnDedicatedSection ||
            (shell.currentIndex == _meBranch &&
                _lastRailSection != DesktopRailSection.none))) {
      _branch4LeftOnDedicatedSection = false;
      GoRouter.of(context).go('/settings');
      return;
    }
    final prevIndex = shell.currentIndex;
    shell.goBranch(index);
    if (index != prevIndex) return;
    shell.route.branches[index].navigatorKey.currentState?.popUntil(
      (route) =>
          route.isFirst ||
          (route is ModalRoute &&
              route.popDisposition == RoutePopDisposition.doNotPop),
    );
    _reTap.emit(index);
  }

  int get _barPlace => _barBranches.indexOf(_current);

  /// A swipe pages the branches on a phone's bar, from a branch at its
  /// root page, outside touch exploration and a bar tap's switch. A page
  /// still leaving no longer counts for `canPop`, but the root stays
  /// covered, its bar copy on it, until the page has gone.
  bool _swipeAllowed() {
    if (_rail ||
        _touchExploration ||
        _outgoing != null ||
        _barPlace < 0 ||
        FormFactor.targetPlatformOf(context) == TargetPlatform.iOS) {
      return false;
    }
    final navigator =
        widget.shell.route.branches[_current].navigatorKey.currentState;
    return navigator != null &&
        !navigator.canPop() &&
        !ref.read(branchStackCoveredProvider).contains(_current);
  }

  /// Whether a page's tabs at their edge hand a swipe to the branches.
  bool _canSwipeTo(bool forward) {
    if (!_swipeAllowed()) return false;
    final place = _barPlace + (forward ? 1 : -1);
    return pageSettling || (place >= 0 && place < _barBranches.length);
  }

  void _releaseSwipeHold() {
    _swipeHold?.call();
    _swipeHold = null;
  }

  void _dropSwipe() {
    stopPaging();
    _releaseSwipeHold();
    _swipe.value = null;
    _swipeLo = _swipeHi = null;
  }

  @override
  int get pageCount => _barBranches.length;

  @override
  double get pagePosition => _swipe.value ?? _barPlace.toDouble();

  @override
  void showPagePosition(double position) {
    _swipeHold ??= AppRootPipelineOwner.holdSemantics();
    _swipe.value = position;
    if (_barBranches.isEmpty) return;
    final last = _barBranches.length - 1;
    final lo = _barBranches[position.floor().clamp(0, last)];
    final hi = _barBranches[position.ceil().clamp(0, last)];
    if (lo == _swipeLo && hi == _swipeHi) return;
    setState(() {
      _swipeLo = lo;
      _swipeHi = hi;
      _mounted.addAll([lo, hi]);
    });
  }

  @override
  void landOnPage(int page) {
    final target = _barBranches[page];
    _releaseSwipeHold();
    _swipe.value = null;
    setState(() {
      _swipeLo = _swipeHi = null;
      _current = target;
      _modalScrim.setActiveBranch(_current);
    });
    if (target == widget.shell.currentIndex) return;
    slideChrome(context, _navVisibility, hidden: false);
    widget.shell.goBranch(target);
  }

  void _onLensScrub(double? position) {
    if (position == null) {
      if (_hasSwipe) setState(_dropSwipe);
      return;
    }
    if (!_swipeAllowed() || _barBranches.length <= 1) return;
    if (pageSettling) stopPaging();
    showPagePosition(position);
  }

  bool _onLensScrubEnd(int? slot) {
    if (_swipe.value == null || _barBranches.isEmpty) return false;
    settlePagesTo((slot ?? _barPlace).clamp(0, _barBranches.length - 1));
    return true;
  }

  Widget _swipeSlide(int i, Widget child) {
    final place = _barBranches.indexOf(i);
    final sign = Directionality.of(context) == TextDirection.rtl ? -1.0 : 1.0;
    return ValueListenableBuilder<double?>(
      valueListenable: _swipe,
      builder: (context, position, child) => FractionalTranslation(
        translation: Offset(
          position == null || place < 0 ? 0 : (place - position) * sign,
          0,
        ),
        child: child,
      ),
      child: child,
    );
  }

  bool _isBranchActive(int branchIndex) => branchIndex == _current;

  void _revealBottomBar() =>
      mounted ? slideChrome(context, _navVisibility, hidden: false) : null;

  bool _onBranchRootScroll(ScrollNotification notification) {
    if (_touchExploration) return false;
    final hide = _scrollHide.update(
      notification,
      _navVisibility,
      travel: _bottomBarExtent,
    );
    if (hide != null) slideChrome(context, _navVisibility, hidden: hide);
    return false;
  }

  void _syncSwitchAnimations(
    bool rail,
    List<HomeDestination> order,
    TabTransitionStyle transition,
  ) {
    final outgoing = _outgoing;
    final rtl = !rail && Directionality.of(context) == TextDirection.rtl;
    final sign = outgoing == null
        ? 0
        : (order.indexOf(HomeDestination.ofBranch(_current)) >
                  order.indexOf(HomeDestination.ofBranch(outgoing))
              ? (rtl ? -1 : 1)
              : (rtl ? 1 : -1));
    final key = (_current, outgoing, rail, transition, sign);
    if (key == _switchAnimKey) return;
    _switchAnimKey = key;
    final curve = CurveTween(curve: MotionTokens.branchSwitchCurve);
    Animation<T> drive<T>(T a, T b) =>
        _switch.drive(Tween<T>(begin: a, end: b).chain(curve));
    final away = rail ? Offset(0, 0.03 * sign) : Offset(sign.toDouble(), 0);
    final slide = transition == TabTransitionStyle.slide && outgoing != null;
    final fade =
        (rail || transition == TabTransitionStyle.fade) && outgoing != null;
    _inSlide = slide ? drive(away, Offset.zero) : _still;
    _outSlide = slide ? drive(Offset.zero, -away) : _still;
    _inFade = fade ? drive(0.0, 1.0) : kAlwaysCompleteAnimation;
    _outFade = fade ? drive(1.0, 0.0) : kAlwaysCompleteAnimation;
  }

  Animation<T> _animOf<T>(
    int i,
    Animation<T> enter,
    Animation<T> exit,
    Animation<T> rest,
  ) => i == _current && _outgoing != null
      ? enter
      : (i == _outgoing ? exit : rest);

  Widget _buildRail(
    BuildContext context,
    List<HomeDestination> shown,
    FormFactor form,
    bool expanded,
    bool canToggle,
    bool desktopOwned,
    DesktopRailSection railSection,
  ) {
    final themeMode = ref.watch(appThemeModeProvider);
    final nextTheme = switch (themeMode) {
      AppThemeMode.light => AppSettings.darkTheme,
      AppThemeMode.dark => AppSettings.systemTheme,
      AppThemeMode.system => AppSettings.lightTheme,
    };
    void save(Future<void> Function(SettingsController) write) => unawaited(
      persistSettings(
        context,
        () => write(ref.read(settingsProvider.notifier)),
      ),
    );
    VoidCallback railRoute(DesktopRailSection target, String loc) => () {
      final router = GoRouter.of(context);
      final currentUri = _meTopUri(router);
      if (_current == _meBranch &&
          desktopRailSectionForUri(currentUri) == target &&
          currentUri?.toString() == loc) {
        return;
      }
      if (_current != _meBranch) _returnBranch = _current;
      _branch4LeftOnDedicatedSection = true;
      router.go(loc);
    };
    bool sel(DesktopRailSection s) => desktopOwned && railSection == s;
    return ShellRail(
      destinations: homeDestinations(context, shown),
      selectedIndex: homeBarIndexOf(shown, _current),
      onSelected: (index) => _select(shown[index].branchIndex),
      form: form,
      expanded: expanded,
      canToggle: canToggle,
      onToggle: () =>
          save((n) => n.patch((s) => s.copyWith(railExpanded: !expanded))),
      onBookmarks: desktopOwned
          ? railRoute(
              DesktopRailSection.bookmarks,
              '/settings/me?tab=bookmarks',
            )
          : () => unawaited(openMe(context, tab: MeTab.bookmarks)),
      onDownloads: desktopOwned
          ? railRoute(DesktopRailSection.downloads, '/settings/downloads')
          : () => unawaited(openDownloadTasks(context)),
      themeMode: themeMode,
      bookmarksSelected: sel(DesktopRailSection.bookmarks),
      downloadsSelected: sel(DesktopRailSection.downloads),
      settingsSelected: sel(DesktopRailSection.settings),
      onToggleTheme: desktopOwned
          ? () => save((n) => n.selectTheme(nextTheme))
          : null,
      onSettings: desktopOwned
          ? railRoute(DesktopRailSection.settings, '/settings/all')
          : null,
    );
  }

  Widget _buildBranch(int i) {
    final swiping = i == _swipeLo || i == _swipeHi;
    return _swipeSlide(
      i,
      Offstage(
        offstage: i != _current && i != _outgoing && !swiping,
        child: TickerMode(
          enabled: i == _current || swiping,
          child: HeroMode(
            enabled: i == _current,
            child: FadeTransition(
              opacity: _animOf(i, _inFade, _outFade, kAlwaysCompleteAnimation),
              child: IgnorePointer(
                ignoring: i != _current,
                child: ExcludeFocus(
                  excluding: i != _current,
                  child: ExcludeSemantics(
                    excluding: i != _current,
                    child: SlideTransition(
                      position: _animOf(i, _inSlide, _outSlide, _still),
                      child: LiquidGlassSuppressionScope(
                        suppressed: i == _outgoing,
                        child: CappedSnapshotWidget(
                          controller: i == _outgoing
                              ? _switchSnapshot
                              : _idleSnapshot,
                          child: _mounted.contains(i)
                              ? HomeShellBranchScope(
                                  branchIndex: i,
                                  child: widget.children[i],
                                )
                              : const SizedBox.shrink(),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final arrangement = ref.watch(homeArrangementProvider);
    final order = [...arrangement.shown, ...arrangement.hidden];
    _barBranches = [for (final d in arrangement.shown) d.branchIndex];
    final Size(:width, :height) = MediaQuery.sizeOf(context);
    final form = FormFactor.of(context);
    final wasRail = _rail;
    final rail = _rail = form.hasRail(width);
    if (wasRail && !rail && _navVisibility.value < 1.0) {
      _navVisibility.value = 1.0;
    } else if (!wasRail && rail && _hasSwipe) {
      _dropSwipe();
    }
    final desktopOwned = DesktopCommandBarScope.isActiveOf(context);
    final railShown = rail && !ref.watch(shellRailHiddenProvider);
    final canToggle = form.canToggleRail(width, height: height);
    final railChoice = ref.watch(railExpandedProvider);
    final railSection = _lastRailSection = _computeRailSection(_watchedRouter);
    // Keep wide tablet Me/Settings on compact 74dp rail (`NAV-20`).
    final collapseForWorkspace =
        form != FormFactor.pc &&
        (_current == HomeDestination.me.branchIndex ||
            railSection == DesktopRailSection.settings) &&
        width >= AppBreakpoints.expanded;
    final expanded =
        !collapseForWorkspace &&
        form.railExpanded(width, height: height, choice: railChoice);
    // Animate rail width smoothly unless first frame or reduced motion (`MOTION-14`).
    final railTarget = expanded ? 1.0 : 0.0;
    final railDuration = MotionTokens.resolve(context, MotionTokens.chrome);
    if (!_railOpenInitialized || railDuration == Duration.zero) {
      _railOpen.value = _railOpenTarget = railTarget;
      _railOpenInitialized = true;
    } else if (_railOpenTarget != railTarget) {
      _railOpenTarget = railTarget;
      unawaited(
        _railOpen.animateTo(
          railTarget,
          duration: railDuration,
          curve: MotionTokens.chromeCurve,
        ),
      );
    }
    final bottomBarExtent = _bottomBarExtent = rail
        ? 0.0
        : FuncBottomNav.restingExtentOf(context);
    final tabTransition = ref.watch(tabTransitionStyleProvider);
    _syncSwitchAnimations(rail, order, tabTransition);
    // Always mount LiquidGlassHost so glass toggles never remount branches.
    final strip = NotificationListener<ScrollNotification>(
      onNotification: trackStillScroll,
      child: LiquidGlassHost(
        child: Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.hardEdge,
          children: [
            SwipePagerScope(
              canPage: _canSwipeTo,
              child: swipeGestures(
                allowsPointer: _swipeAllowed,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    for (var i = 0; i < widget.children.length; i++)
                      _buildBranch(i),
                  ],
                ),
              ),
            ),
            if (!rail)
              Align(
                alignment: Alignment.bottomCenter,
                child: FuncShellBottomNav(
                  destinations: arrangement.shown,
                  currentBranch: _current,
                  onSelected: _select,
                  scrollVisibility: _navVisibility,
                  visibleExtent: _navBarVisibleExtent,
                  onLensScrub: _onLensScrub,
                  onLensScrubEnd: _onLensScrubEnd,
                ),
              ),
            const Align(
              alignment: Alignment.topCenter,
              child: _OfflineStatusPill(),
            ),
          ],
        ),
      ),
    );
    return AnimatedBuilder(
      animation: _railOpen,
      builder: (context, _) {
        final railWidth = railShown
            ? ShellRail.width +
                  (ShellRail.expandedWidth - ShellRail.width) * _railOpen.value
            : 0.0;
        _railExtent.value = railWidth;
        return HomeShellChrome(
          bottomBarExtent: bottomBarExtent,
          railExtent: railWidth,
          bottomBarVisibleExtent: _navBarVisibleExtent,
          bottomBarVisibility: _navVisibility,
          onBranchRootScroll: _onBranchRootScroll,
          isBranchActive: _isBranchActive,
          revealBottomBar: _revealBottomBar,
          modalScrim: _modalScrim,
          child: _HomeBranchScope(
            channel: _reTap,
            // Rail overlays the branch edge so branches keep tree identity (`NAV-21`).
            child: rail
                ? Stack(
                    fit: StackFit.expand,
                    children: [
                      Padding(
                        padding: EdgeInsetsDirectional.only(start: railWidth),
                        child: strip,
                      ),
                      if (railShown) ...[
                        PositionedDirectional(
                          start: 0,
                          top: 0,
                          bottom: 0,
                          width: railWidth,
                          child: PromptAnchor(
                            extent: _railExtent,
                            edge: PromptAnchorEdge.start,
                            child: _buildRail(
                              context,
                              arrangement.shown,
                              form,
                              expanded,
                              canToggle,
                              desktopOwned,
                              railSection,
                            ),
                          ),
                        ),
                        HomeRailModalScrim(
                          scrim: _modalScrim,
                          railWidth: railWidth,
                        ),
                      ],
                    ],
                  )
                : strip,
          ),
        );
      },
    );
  }
}

const _still = AlwaysStoppedAnimation<Offset>(Offset.zero);

class _HomeBranchScope extends InheritedWidget {
  const _HomeBranchScope({required this.channel, required super.child});

  final ReTapChannel channel;

  @override
  bool updateShouldNotify(_HomeBranchScope oldWidget) =>
      channel != oldWidget.channel;
}

class _OfflineStatusPill extends ConsumerWidget {
  const _OfflineStatusPill();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final offline = ref.watch(networkIsOfflineProvider);
    final pending = offline
        ? (ref.watch(actionQueuePendingCountProvider).value ?? 0)
        : 0;
    final l10n = offline ? context.maybeL10n : null;
    final label = l10n == null
        ? null
        : pending > 0
        ? l10n.networkOfflineWithPending(pending)
        : l10n.networkOfflineBanner;
    Widget child = const SizedBox.shrink();
    if (label != null) {
      final theme = ParfaitTheme.of(context);
      final c = theme.colors;
      child = Semantics(
        key: const ValueKey('home-offline-banner'),
        liveRegion: true,
        child: ParfaitTappable(
          semanticLabel: label,
          borderRadius: ParfaitShape.pill,
          minHitSize: const Size(0, ParfaitSpacing.touchMin),
          onTap: () => unawaited(
            GoRouter.maybeOf(context)?.push<void>('/settings/network'),
          ),
          child: ParfaitSurface(
            color: c.surfaces.floating,
            borderRadius: ParfaitShape.pill,
            borderSide: BorderSide(color: c.neutralHairline),
            shadows: theme.isDark
                ? ParfaitElevation.floatingDark
                : ParfaitElevation.floatingLight,
            padding: const EdgeInsets.symmetric(
              horizontal: ParfaitSpacing.md,
              vertical: ParfaitSpacing.xs,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(AppIcons.cloudOff, size: 15, color: c.warning),
                const SizedBox(width: ParfaitSpacing.xs),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.labelMedium.copyWith(
                      color: c.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(
        top: MediaQuery.paddingOf(context).top + ParfaitSpacing.xs,
        left: ParfaitSpacing.lg,
        right: ParfaitSpacing.lg,
      ),
      child: AnimatedSwitcher(
        duration: MotionTokens.resolve(context, MotionTokens.stateFade),
        child: child,
      ),
    );
  }
}
