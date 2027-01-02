import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/log.dart';
import '../../core/navigation/home_destination.dart';
import '../../core/platform/app_root_pipeline_owner.dart';
import '../../core/settings/app_settings.dart';
import '../../core/settings/appearance_providers.dart';
import '../../core/settings/settings_controller.dart';
import '../layout/app_breakpoints.dart';
import '../layout/form_factor.dart';
import '../ui/ui.dart';
import '../motion/motion_tokens.dart';
import '../motion/page_transitions.dart'
    show PixelSnappedOffsetAnimation, snapFractionalAxis;
import '../motion/scroll_hide.dart';
import '../motion/still_work.dart';
import '../motion/swipe_paging.dart';
import '../navigation/desktop_rail_route.dart';
import '../navigation/forward_history.dart';
import '../navigation/home_shell_metrics.dart';
import '../navigation/route_animation.dart' show RouteAnimationScope;
import '../navigation/route_facade.dart';
import 'func_bottom_nav.dart';
import 'offline_status_pill.dart';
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
  final _reTap = ReTapChannel(), _scrollHide = ScrollHideTracker();
  final _navBarVisibleExtent = ValueNotifier(0.0),
      _railExtent = ValueNotifier(0.0);
  final _modalScrim = HomeShellModalScrim();
  final _mounted = <int>{};
  final _swipe = ValueNotifier<double?>(null);
  int _switchGeneration = 0, _current = 0;
  int? _outgoing, _swipeLo, _swipeHi, _returnBranch;
  double _railOpenTarget = 0, _bottomBarExtent = 0;
  bool _railOpenInitialized = false,
      _rail = false,
      _touchExploration = false,
      _branch4LeftOnDedicatedSection = false,
      _routerRebuildPending = false,
      _lastOnOverlay = false;
  List<int> _barBranches = const [];
  VoidCallback? _swipeHold, _switchHold;
  GoRouter? _watchedRouter;
  Object? _switchAnimKey;
  Animation<Offset> _inSlide = _still, _outSlide = _still;
  Animation<double> _inFade = kAlwaysCompleteAnimation,
      _outFade = kAlwaysCompleteAnimation;
  DesktopRailSection _lastRailSection = DesktopRailSection.none;
  late final ProviderContainer _container;
  bool _autoHideChrome = true;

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
    _autoHideChrome = ref.read(autoHideFloatingChromeProvider);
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

  GlobalKey<NavigatorState>? _branchNavKey(int i) =>
      i >= 0 && i < widget.shell.route.branches.length
      ? widget.shell.route.branches[i].navigatorKey
      : null;
  Uri? _meTopUri(GoRouter? r) {
    final key = _branchNavKey(_meBranch);
    return r == null || key == null ? null : branchTopUri(r, key);
  }

  bool _isOverlay(GoRouter? r) =>
      r != null && isOverlayPath(rootTopUri(r)?.path);
  bool _hasRail(BuildContext context) =>
      FormFactor.of(context).hasRail(MediaQuery.sizeOf(context).width);
  DesktopRailSection _computeRailSection(GoRouter? router) =>
      resolveDesktopRailSection(
        router,
        currentBranch: _current,
        meBranch: _meBranch,
        branchKey: _branchNavKey(_current),
      );

  void _onRouterChanged() {
    if (!mounted) return;
    final router = _watchedRouter;
    final next = _computeRailSection(router), prev = _lastRailSection;
    final meTop = _meTopUri(router)?.path;
    if (prev != DesktopRailSection.none &&
        next == DesktopRailSection.none &&
        _returnBranch != null &&
        _current == _meBranch &&
        meTop == '/settings') {
      final target = _returnBranch!;
      _returnBranch = null;
      _lastRailSection = DesktopRailSection.none;
      if (router != null) {
        ForwardHistoryStack.ofRouter(router)
            .suppressOrDiscardForward('settings', locationPrefix: '/settings/');
      }
      scheduleMicrotask(() => mounted ? widget.shell.goBranch(target) : null);
      return;
    }
    final owned = DesktopCommandBarScope.isActiveOf(context);
    if (!owned) {
      _branch4LeftOnDedicatedSection = false;
    } else if (_current == _meBranch && next != DesktopRailSection.none) {
      _branch4LeftOnDedicatedSection = true;
    } else if (_current == _meBranch && meTop == '/settings') {
      _branch4LeftOnDedicatedSection = false;
    }
    final onOverlay = _isOverlay(router);
    if (next == prev && onOverlay == _lastOnOverlay) return;
    _lastOnOverlay = onOverlay;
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
    if (_watchedRouter case final prev?) {
      prev.routerDelegate.removeListener(_onRouterChanged);
      ForwardHistoryStack.ofRouter(prev)
          .unregisterHomeDestinationSelector(_selectHomeDestination);
    }
    _watchedRouter = next;
    if (next != null) {
      next.routerDelegate.addListener(_onRouterChanged);
      ForwardHistoryStack.ofRouter(next)
          .registerHomeDestinationSelector(_selectHomeDestination);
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
      _releaseSwitchHold();
      _outgoing = null;
      _switch.value = 1;
      return;
    }
    // Acquire new holds before releasing previous ones so rapid back-to-back
    // switches keep refcounts continuously > 0 (1 -> 2 -> 1).
    final prevHold = _switchHold;
    final releaseSemantics = AppRootPipelineOwner.holdSemantics();
    final releaseBranch = RouteAnimationScope.holdBranchSwitch();
    _switchHold = () {
      releaseSemantics();
      releaseBranch();
    };
    prevHold?.call();
    _switch
      ..duration = duration
      ..forward(from: 0).whenCompleteOrCancel(() {
        if (generation == _switchGeneration) _releaseSwitchHold();
        if (!mounted || generation != _switchGeneration) return;
        setState(() => _outgoing = null);
      });
  }

  void _releaseSwitchHold() {
    _switchHold?.call();
    _switchHold = null;
  }

  @override
  void dispose() {
    _releaseSwitchHold();
    _releaseSwipeHold();
    _attachRouter(null);
    _rememberDestination();
    WidgetsBinding.instance.removeObserver(this);
    _reTap.dispose();
    _swipe.dispose();
    _switch.dispose();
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
    if (_swipeHold == null) {
      final releaseSemantics = AppRootPipelineOwner.holdSemantics();
      final releaseBranch = RouteAnimationScope.holdBranchSwitch();
      _swipeHold = () {
        releaseSemantics();
        releaseBranch();
      };
    }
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

  Widget _swipeSlide(int i, double widthPx, Widget child) {
    final place = _barBranches.indexOf(i);
    final sign = Directionality.of(context) == TextDirection.rtl ? -1.0 : 1.0;
    return ValueListenableBuilder<double?>(
      valueListenable: _swipe,
      builder: (_, position, child) => FractionalTranslation(
        translation: Offset(
          position == null || place < 0
              ? 0.0
              : snapFractionalAxis((place - position) * sign, widthPx),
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
    if (_touchExploration || !_autoHideChrome) return false;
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
    double widthPx,
    double heightPx,
  ) {
    final outgoing = _outgoing;
    final rtl = !rail && Directionality.of(context) == TextDirection.rtl;
    final sign = outgoing == null
        ? 0
        : (order.indexOf(HomeDestination.ofBranch(_current)) >
                  order.indexOf(HomeDestination.ofBranch(outgoing))
              ? (rtl ? -1 : 1)
              : (rtl ? 1 : -1));
    final key = (_current, outgoing, rail, transition, sign, widthPx, heightPx);
    if (key == _switchAnimKey) return;
    _switchAnimKey = key;
    final curve = CurveTween(curve: MotionTokens.branchSwitchCurve);
    Animation<Offset> driveSlide(Offset a, Offset b) =>
        PixelSnappedOffsetAnimation(
          _switch.drive(Tween<Offset>(begin: a, end: b).chain(curve)),
          widthPx: rail ? 0 : widthPx,
          heightPx: rail ? heightPx : 0,
        );
    final away = rail ? Offset(0, 0.03 * sign) : Offset(sign.toDouble(), 0);
    final slide = transition == TabTransitionStyle.slide && outgoing != null;
    final fade =
        (rail || transition == TabTransitionStyle.fade) && outgoing != null;
    _inSlide = slide ? driveSlide(away, Offset.zero) : _still;
    _outSlide = slide ? driveSlide(Offset.zero, -away) : _still;
    // Fade-through opaque surface veil avoids allocating two full-screen 4x
    // MSAA OpacityLayer render targets; step opacity stays strictly 0 or 1.
    _inFade = fade ? _StepOpacity(_switch, true) : kAlwaysCompleteAnimation;
    _outFade = fade ? _StepOpacity(_switch, false) : kAlwaysCompleteAnimation;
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
  ) {
    final themeMode = ref.watch(appThemeModeProvider);
    final nextTheme = switch (themeMode) {
      AppThemeMode.light => AppSettings.darkTheme,
      AppThemeMode.dark => AppSettings.systemTheme,
      AppThemeMode.system => AppSettings.lightTheme,
    };
    void save(Future<void> Function(SettingsController) w) => unawaited(
      persistSettings(context, () => w(ref.read(settingsProvider.notifier))),
    );
    VoidCallback route(DesktopRailSection t, String loc) => () {
      final r = GoRouter.of(context), top = _meTopUri(r);
      if (_current == _meBranch &&
          desktopRailSectionForUri(top) == t &&
          top?.toString() == loc) {
        return;
      }
      if (_current != _meBranch) _returnBranch = _current;
      _branch4LeftOnDedicatedSection = true;
      r.go(loc);
    };
    final sel = desktopOwned ? _lastRailSection : DesktopRailSection.none;
    return ShellRail(
      destinations: homeDestinations(context, shown),
      selectedIndex: _lastOnOverlay ? null : homeBarIndexOf(shown, _current),
      onSelected: (i) => _select(shown[i].branchIndex),
      form: form,
      expanded: expanded,
      canToggle: canToggle,
      onToggle: () =>
          save((n) => n.patch((s) => s.copyWith(railExpanded: !expanded))),
      onBookmarks: desktopOwned
          ? route(DesktopRailSection.bookmarks, '/settings/me?tab=bookmarks')
          : () => unawaited(openMe(context, tab: MeTab.bookmarks)),
      onDownloads: desktopOwned
          ? route(DesktopRailSection.downloads, '/settings/downloads')
          : () => unawaited(openDownloadTasks(context)),
      themeMode: themeMode,
      bookmarksSelected: sel == DesktopRailSection.bookmarks,
      downloadsSelected: sel == DesktopRailSection.downloads,
      settingsSelected: sel == DesktopRailSection.settings,
      onToggleTheme: desktopOwned
          ? () => save((n) => n.selectTheme(nextTheme))
          : null,
      onSettings: desktopOwned
          ? route(DesktopRailSection.settings, '/settings/all')
          : null,
    );
  }

  Widget _buildBranch(int i, double widthPx) {
    final swiping = i == _swipeLo || i == _swipeHi;
    return Offstage(
      offstage: i != _current && i != _outgoing && !swiping,
      child: _swipeSlide(
        i,
        widthPx,
        TickerMode(
          enabled: i == _current || swiping,
          child: HeroMode(
            enabled: i == _current,
            child: DirectFadeTransition(
              opacity: _animOf(i, _inFade, _outFade, kAlwaysCompleteAnimation),
              alwaysIncludeSemantics: i == _current,
              child: IgnorePointer(
                ignoring: i != _current,
                child: ExcludeFocus(
                  excluding: i != _current,
                  child: ExcludeSemantics(
                    excluding: i != _current,
                    child: SlideTransition(
                      position: _animOf(i, _inSlide, _outSlide, _still),
                      child: LiquidGlassSuppressionScope(
                        suppressed: i == _outgoing || swiping,
                        child: RepaintBoundary(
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
    ref.listen<bool>(autoHideFloatingChromeProvider, (_, hide) {
      _autoHideChrome = hide;
      if (!hide) {
        _scrollHide.reset();
        _revealBottomBar();
      }
    });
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
    _lastOnOverlay = _isOverlay(_watchedRouter);
    // Keep wide tablet Me/Settings on compact 74dp rail (`NAV-20`).
    final collapseForWorkspace =
        form != FormFactor.pc &&
        (_current == HomeDestination.me.branchIndex ||
            railSection == DesktopRailSection.settings) &&
        width >= AppBreakpoints.expanded;
    final expanded =
        !collapseForWorkspace &&
        form.railExpanded(width, height: height, choice: railChoice);
    final railChild = railShown
        ? _buildRail(
            context,
            arrangement.shown,
            form,
            expanded,
            canToggle,
            desktopOwned,
          )
        : null;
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
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final railNominal = railShown
        ? (expanded ? ShellRail.expandedWidth : ShellRail.width)
        : 0.0;
    final widthPx = (width - railNominal) * dpr;
    final heightPx = height * dpr;
    _syncSwitchAnimations(rail, order, tabTransition, widthPx, heightPx);
    final useFadeVeil =
        _outgoing != null && (rail || tabTransition == TabTransitionStyle.fade);
    final veilColor = ParfaitTheme.colorsOf(context).surfaces.pageGallery;
    final Widget stackContent = Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.hardEdge,
      children: [
        RepaintBoundary(
          child: SwipePagerScope(
            canPage: _canSwipeTo,
            child: swipeGestures(
              allowsPointer: _swipeAllowed,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  for (var i = 0; i < widget.children.length; i++)
                    _buildBranch(i, widthPx),
                  if (useFadeVeil)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: AnimatedBuilder(
                          animation: _switch,
                          builder: (_, _) =>
                              switch (_veilAlpha(_switch.value)) {
                                <= 0.002 => const SizedBox.shrink(),
                                final a => ColoredBox(
                                  color: veilColor.withValues(alpha: a),
                                ),
                              },
                        ),
                      ),
                    ),
                ],
              ),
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
        Align(
          alignment: Alignment.bottomCenter,
          child: OfflineStatusPill(currentBranch: _current),
        ),
      ],
    );
    // Reuse root AppChrome's LiquidGlassHost when mounted; isolated tests
    // without AppChrome keep a stable fallback host so glass toggles never
    // remount branches.
    final strip = NotificationListener<ScrollNotification>(
      onNotification: trackStillScroll,
      child: LiquidGlassHost.hasAncestor(context)
          ? stackContent
          : LiquidGlassHost(child: stackContent),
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
                            child: railChild!,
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
const _veilSplit = 0.35;

double _veilAlpha(double u) => u <= 0 || u >= 1
    ? 0.0
    : u < _veilSplit
    ? Curves.easeIn.transform(u / _veilSplit)
    : 1.0 - Curves.easeOutCubic.transform((u - _veilSplit) / (1 - _veilSplit));

class _StepOpacity extends Animation<double>
    with AnimationWithParentMixin<double> {
  _StepOpacity(this.parent, this.after);
  @override
  final Animation<double> parent;
  final bool after;
  @override
  double get value => (parent.value >= _veilSplit) == after ? 1.0 : 0.0;
}

class _HomeBranchScope extends InheritedWidget {
  const _HomeBranchScope({required this.channel, required super.child});
  final ReTapChannel channel;
  @override
  bool updateShouldNotify(_HomeBranchScope old) => channel != old.channel;
}
