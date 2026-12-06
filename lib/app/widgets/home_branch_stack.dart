import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/debug/frame_probe.dart';
import '../../core/platform/app_root_pipeline_owner.dart';
import '../../core/log.dart';
import '../../core/navigation/home_destination.dart';
import '../../core/settings/app_settings.dart';
import '../../core/settings/appearance_providers.dart';
import '../../core/settings/settings_controller.dart';
import '../ui/glass/liquid_glass_surface.dart';
import '../layout/app_breakpoints.dart';
import '../layout/form_factor.dart';
import '../motion/motion_tokens.dart';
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
      (context
                  .getElementForInheritedWidgetOfExactType<_HomeBranchScope>()
                  ?.widget
              as _HomeBranchScope?)
          ?.channel;

  @override
  ConsumerState<HomeBranchStack> createState() => _HomeBranchStackState();
}

class _HomeBranchStackState extends ConsumerState<HomeBranchStack>
    with
        TickerProviderStateMixin,
        WidgetsBindingObserver,
        StillWork,
        SwipePaging {
  late final AnimationController _switch = AnimationController(
    vsync: this,
    value: 1,
  );
  late final AnimationController _navVisibility;
  final SnapshotController _switchSnapshot = SnapshotController();
  final SnapshotController _idleSnapshot = SnapshotController();
  int _switchGeneration = 0;
  final ReTapChannel _reTap = ReTapChannel();
  final ValueNotifier<double> _navBarVisibleExtent = ValueNotifier(0);
  final ValueNotifier<double> _railExtent = ValueNotifier(0);
  final HomeShellModalScrim _modalScrim = HomeShellModalScrim();
  late final AnimationController _railOpen = AnimationController(vsync: this);
  double _railOpenTarget = 0;
  bool _railOpenInitialized = false;
  int _current = 0;
  int? _outgoing;
  final _mounted = <int>{};
  List<int> _barBranches = const [];
  final _scrollHide = ScrollHideTracker();
  double _bottomBarExtent = 0;
  final _swipe = ValueNotifier<double?>(null);
  int? _swipeLo, _swipeHi;
  bool _rail = false;
  bool _touchExploration = false;
  GoRouter? _watchedRouter;
  DesktopRailSection _lastRailSection = DesktopRailSection.none;
  int? _returnBranch;
  bool _branch4LeftOnDedicatedSection = false;
  bool _routerRebuildPending = false;
  late final ProviderContainer _container;

  @override
  void initState() {
    super.initState();
    _current = widget.shell.currentIndex;
    _modalScrim.setActiveBranch(_current);
    _mounted.add(_current);
    scheduleStillWork();
    _navVisibility = AnimationController(vsync: this, value: 1);
    _container = ProviderScope.containerOf(context, listen: false);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden) _rememberDestination();
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.resumed) {
      _scrollHide.reset();
      if (_swipe.value != null || _swipeLo != null || _swipeHi != null) {
        setState(_dropSwipe);
      }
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
          .setLastHomeDestination(name)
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

  DesktopRailSection _computeRailSection(GoRouter? router) {
    if (router == null) return DesktopRailSection.none;
    final meBranch = HomeDestination.me.branchIndex;
    if (_current != meBranch ||
        meBranch >= widget.shell.route.branches.length) {
      return DesktopRailSection.none;
    }
    return desktopRailSectionOfBranch(
      router,
      widget.shell.route.branches[meBranch].navigatorKey,
    );
  }

  void _onRouterChanged() {
    if (!mounted) return;
    final router = _watchedRouter;
    final nextSection = _computeRailSection(router);
    final prevSection = _lastRailSection;
    final meBranch = HomeDestination.me.branchIndex;
    final meTopPath =
        router != null && meBranch < widget.shell.route.branches.length
        ? branchTopUri(
            router,
            widget.shell.route.branches[meBranch].navigatorKey,
          )?.path
        : null;
    if (prevSection != DesktopRailSection.none &&
        nextSection == DesktopRailSection.none &&
        _returnBranch != null &&
        _current == meBranch &&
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
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      if (_routerRebuildPending) return;
      _routerRebuildPending = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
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
    final rail = FormFactor.of(
      context,
    ).hasRail(MediaQuery.sizeOf(context).width);
    _switch.duration = _switchDuration(context, rail: rail);
    _navVisibility.duration = MotionTokens.resolve(
      context,
      MotionTokens.chrome,
    );
    _touchExploration = MediaQuery.accessibleNavigationOf(context);
    // Touch exploration started while the bar was scrolled away: bring it
    // back, a TalkBack user cannot find a bar that is off screen.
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
    final meBranch = HomeDestination.me.branchIndex;
    if (_current == meBranch &&
        previous != meBranch &&
        DesktopCommandBarScope.isActiveOf(context) &&
        _computeRailSection(_watchedRouter) != DesktopRailSection.none) {
      _returnBranch ??= previous;
      _branch4LeftOnDedicatedSection = true;
    } else if (_current != meBranch) {
      _returnBranch = null;
    }
    final generation = ++_switchGeneration;
    final rail = FormFactor.of(
      context,
    ).hasRail(MediaQuery.sizeOf(context).width);
    final duration = _switchDuration(context, rail: rail);
    if (duration == Duration.zero) {
      _outgoing = null;
      _switchSnapshot.allowSnapshotting = false;
      _switch.value = 1;
      return;
    }
    FrameProbe.instance
      ..enter('branch switch')
      ..mark('branch switch $_outgoing→$index');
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
        FrameProbe.instance.exit('branch switch');
        if (!mounted || generation != _switchGeneration) return;
        _switchSnapshot.allowSnapshotting = false;
        setState(() => _outgoing = null);
      });
  }

  @override
  void dispose() {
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
    final meBranch = HomeDestination.me.branchIndex;
    if (index == meBranch &&
        DesktopCommandBarScope.isActiveOf(context) &&
        (_branch4LeftOnDedicatedSection ||
            (shell.currentIndex == meBranch &&
                _lastRailSection != DesktopRailSection.none))) {
      _branch4LeftOnDedicatedSection = false;
      GoRouter.of(context).go('/settings');
      return;
    }
    if (index != shell.currentIndex) {
      shell.goBranch(index);
      return;
    }
    shell.goBranch(index);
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

  void _dropSwipe() {
    stopPaging();
    _swipe.value = null;
    _swipeLo = _swipeHi = null;
  }

  @override
  int get pageCount => _barBranches.length;

  @override
  double get pagePosition => _swipe.value ?? _barPlace.toDouble();

  @override
  void showPagePosition(double position) {
    _swipe.value = position;
    if (_barBranches.isEmpty) return;
    final last = _barBranches.length - 1;
    final lo = _barBranches[position.floor().clamp(0, last)];
    final hi = _barBranches[position.ceil().clamp(0, last)];
    if (lo == _swipeLo && hi == _swipeHi) return;
    setState(() {
      _swipeLo = lo;
      _swipeHi = hi;
      _mounted
        ..add(lo)
        ..add(hi);
    });
  }

  @override
  void landOnPage(int page) {
    final target = _barBranches[page];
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
      if (_swipe.value != null || _swipeLo != null || _swipeHi != null) {
        setState(_dropSwipe);
      }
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

  void _revealBottomBar() {
    if (!mounted) return;
    slideChrome(context, _navVisibility, hidden: false);
  }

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

  /// Branch slide offset for switch animation (horizontal bar or vertical rail).
  Animation<Offset> _slideOf(
    int i, {
    required bool rail,
    required List<HomeDestination> order,
    required TabTransitionStyle transition,
  }) {
    final outgoing = _outgoing;
    if (transition != TabTransitionStyle.slide ||
        outgoing == null ||
        (i != _current && i != outgoing)) {
      return _still;
    }
    int position(int branch) => order.indexOf(HomeDestination.ofBranch(branch));
    var sign = position(_current) > position(outgoing) ? 1.0 : -1.0;
    if (!rail && Directionality.of(context) == TextDirection.rtl) {
      sign = -sign;
    }
    final away = rail ? Offset(0, 0.03 * sign) : Offset(sign, 0);
    final tween = i == _current
        ? Tween<Offset>(begin: away, end: Offset.zero)
        : Tween<Offset>(begin: Offset.zero, end: -away);
    return _switch.drive(
      tween.chain(CurveTween(curve: MotionTokens.branchSwitchCurve)),
    );
  }

  Animation<double> _fadeOf(
    int i, {
    required bool rail,
    required TabTransitionStyle transition,
  }) {
    final outgoing = _outgoing;
    final useFade = rail || transition == TabTransitionStyle.fade;
    if (!useFade || outgoing == null || (i != _current && i != outgoing)) {
      return kAlwaysCompleteAnimation;
    }
    final tween = i == _current
        ? Tween<double>(begin: 0, end: 1)
        : Tween<double>(begin: 1, end: 0);
    return _switch.drive(
      tween.chain(CurveTween(curve: MotionTokens.branchSwitchCurve)),
    );
  }

  void _openDesktopRailSection(
    BuildContext context, {
    required DesktopRailSection target,
    required String location,
  }) {
    final router = GoRouter.of(context);
    final meBranch = HomeDestination.me.branchIndex;
    final currentUri = meBranch < widget.shell.route.branches.length
        ? branchTopUri(
            router,
            widget.shell.route.branches[meBranch].navigatorKey,
          )
        : null;
    if (_current == meBranch &&
        desktopRailSectionForUri(currentUri) == target &&
        currentUri?.toString() == location) {
      return;
    }
    if (_current != meBranch) {
      _returnBranch = _current;
    }
    _branch4LeftOnDedicatedSection = true;
    router.go(location);
  }

  Widget _buildRail(
    BuildContext context,
    List<HomeDestination> shown, {
    required FormFactor form,
    required bool expanded,
    required bool canToggle,
    required bool desktopOwned,
    required DesktopRailSection railSection,
  }) {
    final themeMode = ref.watch(appThemeModeProvider);
    final nextThemeCode = switch (themeMode) {
      AppThemeMode.light => AppSettings.darkTheme,
      AppThemeMode.dark => AppSettings.systemTheme,
      AppThemeMode.system => AppSettings.lightTheme,
    };
    return ShellRail(
      destinations: homeDestinations(context, shown),
      selectedIndex: homeBarIndexOf(shown, _current),
      onSelected: (index) => _select(shown[index].branchIndex),
      form: form,
      expanded: expanded,
      canToggle: canToggle,
      onToggle: () => unawaited(
        persistSettings(
          context,
          () => ref.read(settingsProvider.notifier).setRailExpanded(!expanded),
        ),
      ),
      onBookmarks: desktopOwned
          ? () => _openDesktopRailSection(
              context,
              target: DesktopRailSection.bookmarks,
              location: '/settings/me?tab=bookmarks',
            )
          : () => unawaited(openMe(context, tab: MeTab.bookmarks)),
      onDownloads: desktopOwned
          ? () => _openDesktopRailSection(
              context,
              target: DesktopRailSection.downloads,
              location: '/settings/downloads',
            )
          : () => unawaited(openDownloadTasks(context)),
      themeMode: themeMode,
      bookmarksSelected:
          desktopOwned && railSection == DesktopRailSection.bookmarks,
      downloadsSelected:
          desktopOwned && railSection == DesktopRailSection.downloads,
      settingsSelected:
          desktopOwned && railSection == DesktopRailSection.settings,
      onToggleTheme: desktopOwned
          ? () => unawaited(
              persistSettings(
                context,
                () => ref
                    .read(settingsProvider.notifier)
                    .selectTheme(nextThemeCode),
              ),
            )
          : null,
      onSettings: desktopOwned
          ? () => _openDesktopRailSection(
              context,
              target: DesktopRailSection.settings,
              location: '/settings/all',
            )
          : null,
    );
  }

  Widget _buildBranch(
    int i, {
    required bool rail,
    required List<HomeDestination> order,
    required TabTransitionStyle transition,
  }) {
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
              opacity: _fadeOf(i, rail: rail, transition: transition),
              child: IgnorePointer(
                ignoring: i != _current,
                child: ExcludeFocus(
                  excluding: i != _current,
                  child: ExcludeSemantics(
                    excluding: i != _current,
                    child: SlideTransition(
                      position: _slideOf(
                        i,
                        rail: rail,
                        order: order,
                        transition: transition,
                      ),
                      child: LiquidGlassSuppressionScope(
                        suppressed: i == _outgoing,
                        child: SnapshotWidget(
                          mode: SnapshotMode.permissive,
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
    final size = MediaQuery.sizeOf(context);
    final width = size.width;
    final height = size.height;
    final form = FormFactor.of(context);
    final wasRail = _rail;
    final rail = _rail = form.hasRail(width);
    if (wasRail && !rail && _navVisibility.value < 1.0) {
      // Returning from rail layout mounts FuncShellBottomNav fresh: never
      // start it hidden from an earlier narrow session.
      _navVisibility.value = 1.0;
    }
    final desktopOwned = DesktopCommandBarScope.isActiveOf(context);
    // An immersive page (the novel reader) takes the rail's room too.
    final railShown = rail && !ref.watch(shellRailHiddenProvider);
    final canToggle = form.canToggleRail(width, height: height);
    final railChoice = ref.watch(railExpandedProvider);
    final railSection = _lastRailSection = _computeRailSection(_watchedRouter);
    // Keep wide tablet `Me` and `Settings` locked visually to the compact
    // `74dp` rail (without mutating persisted `railExpandedProvider`) so the
    // 280dp workspace index rail has room. PC keeps the expanded rail (`NAV-20`).
    final collapseForWorkspace =
        form != FormFactor.pc &&
        (_current == HomeDestination.me.branchIndex ||
            railSection == DesktopRailSection.settings) &&
        width >= AppBreakpoints.expanded;
    final expanded = collapseForWorkspace
        ? false
        : form.railExpanded(width, height: height, choice: railChoice);
    // The rail opens and closes by width, not in one frame (MOTION-14):
    // the row it takes from the branches and the panel it reveals move
    // together. The first layout starts at its end value, and an
    // immersive page still takes the room at once.
    final railTarget = expanded ? 1.0 : 0.0;
    final railDuration = MotionTokens.resolve(context, MotionTokens.chrome);
    if (!_railOpenInitialized) {
      _railOpen.value = railTarget;
      _railOpenTarget = railTarget;
      _railOpenInitialized = true;
    } else if (_railOpenTarget != railTarget ||
        (railDuration == Duration.zero && _railOpen.value != railTarget)) {
      _railOpenTarget = railTarget;
      if (railDuration == Duration.zero) {
        // Reduced motion turned on mid-slide lands the rail at once.
        _railOpen.value = railTarget;
      } else {
        FrameProbe.instance
          ..enter('rail switch')
          ..mark('rail switch ${expanded ? 'open' : 'close'}');
        final slide = _railOpen.animateTo(
          railTarget,
          duration: railDuration,
          curve: MotionTokens.chromeCurve,
        );
        slide.whenCompleteOrCancel(
          () => FrameProbe.instance.exit('rail switch'),
        );
        unawaited(slide);
      }
    }
    final bottomBarExtent = _bottomBarExtent = rail
        ? 0.0
        : FuncBottomNav.restingExtentOf(context);
    final tabTransition = ref.watch(tabTransitionStyleProvider);
    final Widget rawBranches = Stack(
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
                  _buildBranch(
                    i,
                    rail: rail,
                    order: order,
                    transition: tabTransition,
                  ),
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
      ],
    );
    // Always mount LiquidGlassHost so glass toggles never remount branches.
    final branches = LiquidGlassHost(child: rawBranches);
    final strip = NotificationListener<ScrollNotification>(
      onNotification: trackStillScroll,
      child: branches,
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
            // The rail lies over the branches' edge so its shadow falls on
            // them; the branches keep their place in the tree whether the rail
            // shows or not (NAV-21).
            child: rail
                ? Stack(
                    fit: StackFit.expand,
                    children: [
                      Padding(
                        padding: EdgeInsetsDirectional.only(start: railWidth),
                        child: strip,
                      ),
                      if (railShown)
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
                              form: form,
                              expanded: expanded,
                              canToggle: canToggle,
                              desktopOwned: desktopOwned,
                              railSection: railSection,
                            ),
                          ),
                        ),
                      if (railShown)
                        HomeRailModalScrim(
                          scrim: _modalScrim,
                          railWidth: railWidth,
                        ),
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
