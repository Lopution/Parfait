import 'package:flutter/widgets.dart';

import '../../core/platform/app_root_pipeline_owner.dart';
import '../motion/motion_tokens.dart' show TickerModeWatch;
import '../motion/page_transitions.dart' show snapFractionalAxis;
import '../motion/still_work.dart';
import '../motion/swipe_paging.dart';
import '../navigation/frozen_while_hidden.dart';
import '../navigation/home_shell_metrics.dart';
import '../ui/chrome/parfait_tab_bar.dart';
import 'func_bottom_nav.dart' show BranchRootScope;
import 'home_branch_stack.dart'
    show HomeBranchStack, ReTapChannel, reTapScrollToTop;

/// Sideways drag for a page's own tabs ([SwipePaging]). At the first or
/// last tab a swipe outwards goes to the enclosing [SwipePagerScope] (the
/// home branches) when it has a page that way, and otherwise pulls the
/// body on a rubber band.
///
/// [prepareTab] builds the tab at an index and says whether it had to: the
/// tabs next to the one on screen are built ahead of a swipe, one at a time
/// on a still screen ([StillWork]), next before previous, as ViewPager
/// keeps its neighbours. A swipe that starts before then builds only the
/// tab in the swipe direction on the first position delta rather than slide
/// in an empty tab.
class TabSwipeSwitcher extends StatefulWidget {
  const TabSwipeSwitcher({
    super.key,
    required this.tabController,
    this.prepareTab,
    required this.child,
  });

  final ParfaitTabController tabController;
  final bool Function(int index)? prepareTab;
  final Widget child;

  @override
  State<TabSwipeSwitcher> createState() => _TabSwipeSwitcherState();
}

class _TabSwipeSwitcherState extends State<TabSwipeSwitcher>
    with
        SingleTickerProviderStateMixin,
        StillWork,
        SwipePaging,
        TickerModeWatch {
  final _overscroll = ValueNotifier<double>(0);
  VoidCallback? _tabHold;
  int _lastTabIndex = 0;

  ParfaitTabController get _tc => widget.tabController;

  void _holdTab(bool on) {
    if (on && tickersEnabled) {
      _tabHold ??= AppRootPipelineOwner.holdSemantics();
      return;
    }
    _tabHold?.call();
    _tabHold = null;
  }

  @override
  void didChangeTickerMode(bool enabled) {
    _holdTab(enabled && _tc.indexIsChanging);
  }

  @override
  void initState() {
    super.initState();
    _lastTabIndex = _tc.index;
    _tc.addListener(_onTabChanged);
    scheduleStillWork();
  }

  @override
  void didUpdateWidget(TabSwipeSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.tabController == oldWidget.tabController) return;
    oldWidget.tabController.removeListener(_onTabChanged);
    _holdTab(false);
    _lastTabIndex = _tc.index;
    _tc.addListener(_onTabChanged);
    stopPaging();
    _overscroll.value = 0;
    scheduleStillWork();
  }

  @override
  void dispose() {
    _tc.removeListener(_onTabChanged);
    _holdTab(false);
    _overscroll.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    _holdTab(_tc.indexIsChanging);
    final index = _tc.index;
    if (index != _lastTabIndex) {
      _lastTabIndex = index;
      if (BranchRootScope.isBranchRoot(context) &&
          TickerMode.getValuesNotifier(context).value.enabled) {
        HomeShellChrome.revealBottomBarOf(context);
      }
    }
    if (!_tc.indexIsChanging) scheduleStillWork();
  }

  @override
  bool get stillWorkWaitsForImages => widget.prepareTab != null;

  @override
  bool runStillWork() {
    final prepare = widget.prepareTab;
    if (prepare == null) return false;
    final index = _tc.index;
    for (final i in [index + 1, index - 1]) {
      if (i >= 0 && i < _tc.length && prepare(i)) return true;
    }
    return false;
  }

  @override
  int get pageCount => _tc.length;

  @override
  double get pagePosition =>
      (_tc.animation?.value ?? _tc.index.toDouble()) + _overscroll.value;

  // A tap on the tab bar mid-settle animates the controller itself.
  @override
  void showPagePosition(double position) {
    if (_tc.indexIsChanging) return;
    final inRange = position.clamp(0.0, _tc.length - 1.0);
    if (!pageSettling && inRange != _tc.index) {
      final target = inRange > _tc.index ? inRange.ceil() : inRange.floor();
      widget.prepareTab?.call(target);
    }
    _overscroll.value = position - inRange;
    // As TabBarView: only a drag a whole tab away moves the index early.
    if ((inRange - _tc.index).abs() > 1) _tc.index = inRange.round();
    _tc.offset = (inRange - _tc.index).clamp(-1.0, 1.0);
  }

  @override
  void landOnPage(int page) {
    _overscroll.value = 0;
    if (_tc.indexIsChanging) return;
    _tc.index = page;
    _tc.offset = 0;
  }

  @override
  void pageDragStart(DragStartDetails details) {
    super.pageDragStart(details);
    if (_tc.indexIsChanging) {
      _tc.index = _tc.animation!.value.round().clamp(0, _tc.length - 1);
    }
  }

  /// At rest on its first or last tab, a swipe outwards goes to the
  /// enclosing pager when that has a page there.
  bool _yieldsTo(double dx) {
    final forward =
        (dx < 0) == (Directionality.of(context) == TextDirection.ltr);
    final edge = forward ? _tc.length - 1.0 : 0.0;
    if (pageSettling || (pagePosition - edge).abs() > 1e-3) return false;
    return SwipePagerScope.maybeOf(context)?.canPage(forward) ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final ltr = Directionality.of(context) == TextDirection.ltr;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return swipeGestures(
      yieldsTo: _yieldsTo,
      child: NotificationListener<ScrollNotification>(
        onNotification: trackStillScroll,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final widthPx = constraints.maxWidth * dpr;
            return ValueListenableBuilder<double>(
              valueListenable: _overscroll,
              builder: (context, overscroll, child) => FractionalTranslation(
                translation: Offset(
                  snapFractionalAxis(ltr ? -overscroll : overscroll, widthPx),
                  0,
                ),
                child: child,
              ),
              child: widget.child,
            );
          },
        ),
      ),
    );
  }
}

/// Tab bodies arranged side by side and driven by the tab controller's live
/// animation. Each visited body stays mounted, preserving its scroll state;
/// a keyed body keeps it when the tabs are reordered.
class TabSlideStack extends StatefulWidget {
  const TabSlideStack({
    super.key,
    required this.controller,
    required this.children,
  });

  final ParfaitTabController controller;
  final List<Widget> children;

  @override
  State<TabSlideStack> createState() => _TabSlideStackState();
}

class _TabSlideStackState extends State<TabSlideStack> {
  final _active = <ValueNotifier<bool>>[];

  Animation<double>? get _animation => widget.controller.animation;

  @override
  void initState() {
    super.initState();
    _ensureSlots();
    _animation?.addListener(_syncActive);
    _syncActive();
  }

  @override
  void didUpdateWidget(TabSlideStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller.animation, _animation)) {
      oldWidget.controller.animation?.removeListener(_syncActive);
      _animation?.addListener(_syncActive);
    }
    _ensureSlots();
    _syncActive();
  }

  @override
  void dispose() {
    _animation?.removeListener(_syncActive);
    for (final n in _active) {
      n.dispose();
    }
    super.dispose();
  }

  void _ensureSlots() {
    while (_active.length < widget.children.length) {
      _active.add(ValueNotifier<bool>(false));
    }
    while (_active.length > widget.children.length) {
      _active.removeLast().dispose();
    }
  }

  (bool active, double dx) _slotGeometry(int i) {
    final c = widget.controller;
    final pos = _animation?.value ?? c.index.toDouble();
    final from = c.previousIndex, to = c.index;
    final hopping = c.indexIsChanging && (to - from).abs() > 1;
    if (!hopping) return ((i - pos).abs() < 1.0, i - pos);
    final t = ((pos - from) / (to - from)).clamp(0.0, 1.0);
    final dir = to > from ? 1.0 : -1.0;
    return (
      i == from || i == to,
      i == from
          ? -dir * t
          : i == to
          ? dir * (1.0 - t)
          : 0.0,
    );
  }

  void _syncActive() {
    for (var i = 0; i < widget.children.length; i++) {
      _active[i].value = _slotGeometry(i).$1;
    }
  }

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final widthPx = constraints.maxWidth * dpr;
        return Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.hardEdge,
          children: [
            for (var i = 0; i < widget.children.length; i++)
              ValueListenableBuilder<bool>(
                key: switch (widget.children[i].key) {
                  final key? => ValueKey(key),
                  null => null,
                },
                valueListenable: _active[i],
                child: RepaintBoundary(child: widget.children[i]),
                builder: (_, isActive, inner) => Offstage(
                  offstage: !isActive,
                  child: TickerMode(
                    enabled: isActive,
                    child: FrozenWhileHidden.when(
                      hidden: !isActive,
                      child: SlideTransition(
                        position: isActive
                            ? _TabSlideOffset(
                                _animation ?? kAlwaysDismissedAnimation,
                                () => rtl
                                    ? -_slotGeometry(i).$2
                                    : _slotGeometry(i).$2,
                                widthPx,
                              )
                            : const AlwaysStoppedAnimation(Offset.zero),
                        child: inner!,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _TabSlideOffset extends Animation<Offset>
    with AnimationWithParentMixin<double> {
  _TabSlideOffset(this.parent, this._readDx, this._widthPx);
  @override
  final Animation<double> parent;
  final double Function() _readDx;
  final double _widthPx;
  @override
  Offset get value => Offset(snapFractionalAxis(_readDx(), _widthPx), 0);
}

/// Re-reports [controller]'s list position after a tab switch, so the app
/// bar's scrolled-under state follows the tab on screen instead of the
/// last list that scrolled. [context] must sit inside the Scaffold's
/// notification scope but outside the feed lists: dispatching from there
/// reaches the ScrollNotificationObserver without passing the feeds' own
/// NotificationListeners — a synthetic zero-delta update must not trip
/// load-more or pull-to-refresh handlers. Runs after the frame: a tab
/// built by the switch has no position until then. A list that has not
/// been laid out yet (its route still covered) has nothing to report.
void announceTabScroll(BuildContext context, ScrollController controller) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!context.mounted ||
        !controller.hasClients ||
        !controller.position.hasContentDimensions) {
      return;
    }
    ScrollUpdateNotification(
      metrics: controller.position,
      context: context,
      scrollDelta: 0,
    ).dispatch(context);
  });
}

/// Binds [controller] to the route's [PrimaryScrollController] for explicit
/// lookups such as iOS status-bar tap-to-top (`Scaffold.handleStatusBarTap`)
/// while disabling automatic inheritance so sibling or nested scrollables
/// never collide on the same controller.
Widget bindPrimaryScroll({
  required ScrollController? controller,
  required Widget child,
}) {
  if (controller == null) return child;
  return PrimaryScrollController(
    controller: controller,
    automaticallyInheritForPlatforms: const {},
    child: child,
  );
}

/// Shared tab controller, per-tab [ScrollController] lifecycle, lazy tab
/// mounting, optional body-widget cache, `announceTabScroll` wiring, same-tab
/// re-tap scroll-to-top, and optional [HomeBranchStack.reTapOf] branch re-tap
/// handling.
mixin ManagedTabsMixin<W extends StatefulWidget, K>
    on State<W>, TickerProvider {
  late final ParfaitTabController tabController;
  final Map<K, ScrollController> _scrollControllers = {};
  final Set<K> _loadedTabs = {};
  final Map<K, Widget> _cachedTabBodies = {};
  late K _activeTab;
  ReTapChannel? _reTapChannel;
  BuildContext? _notificationContext;

  List<K> get tabKeys;
  K get initialTabKey => tabKeys.first;
  bool get listenBranchReTap => false;

  K get activeTabKey => _activeTab;

  /// Override to react to user-initiated tab changes (e.g. route echo).
  void onTabSelected(K key) {}

  @override
  void initState() {
    super.initState();
    final keys = tabKeys;
    final initial = initialTabKey;
    final index = keys.indexOf(initial);
    _activeTab = index >= 0 ? keys[index] : keys.first;
    _loadedTabs.add(_activeTab);
    tabController = ParfaitTabController(
      length: keys.length,
      vsync: this,
      initialIndex: index >= 0 ? index : 0,
    )..addListener(_onManagedTabChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!listenBranchReTap) return;
    final channel = HomeBranchStack.reTapOf(context);
    if (identical(channel, _reTapChannel)) return;
    _reTapChannel?.removeListener(_onManagedBranchReTap);
    _reTapChannel = channel;
    _reTapChannel?.addListener(_onManagedBranchReTap);
  }

  @override
  void dispose() {
    _reTapChannel?.removeListener(_onManagedBranchReTap);
    tabController
      ..removeListener(_onManagedTabChanged)
      ..dispose();
    for (final controller in _scrollControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  /// Syncs the tab strip to an externally changed [key] without triggering
  /// [onTabSelected].
  void syncExternalTab(K key) {
    final index = tabKeys.indexOf(key);
    if (index < 0 || key == _activeTab) return;
    _activeTab = key;
    _loadedTabs.add(key);
    if (index != tabController.index) tabController.index = index;
    final ctx = _notificationContext;
    if (ctx != null) announceTabScroll(ctx, scrollControllerFor(key));
  }

  ScrollController scrollControllerFor(K key) => _scrollControllers.putIfAbsent(
    key,
    () => ScrollController(
      onAttach: (_) {
        final ctx = _notificationContext;
        if (ctx != null && key == _activeTab) {
          announceTabScroll(ctx, _scrollControllers[key]!);
        }
      },
    ),
  );

  bool prepareManagedTab(int index) {
    final key = tabKeys[index];
    if (_loadedTabs.contains(key)) return false;
    setState(() => _loadedTabs.add(key));
    return true;
  }

  void handleTabBarTap(int index) {
    if (!tabController.indexIsChanging) {
      reTapScrollToTop(context, scrollControllerFor(tabKeys[index]));
    }
  }

  void _onManagedTabChanged() {
    final key = tabKeys[tabController.index];
    if (key == _activeTab) return;
    setState(() {
      _activeTab = key;
      _loadedTabs.add(key);
    });
    final ctx = _notificationContext;
    if (ctx != null) announceTabScroll(ctx, scrollControllerFor(key));
    onTabSelected(key);
  }

  void _onManagedBranchReTap() {
    if (_reTapChannel?.branch !=
        BranchRootScope.maybeOf(context)?.branchIndex) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      reTapScrollToTop(context, scrollControllerFor(_activeTab));
    });
  }

  /// Captures a [BuildContext] inside the scaffold's notification scope for
  /// [announceTabScroll].
  Widget wrapTabNotificationScope(WidgetBuilder builder) => Builder(
    builder: (context) {
      _notificationContext = context;
      return builder(context);
    },
  );

  /// Builds the standard [TabSwipeSwitcher] + [TabSlideStack] with lazy tab
  /// mounting and optional widget-instance caching.
  Widget buildManagedTabSwipeBody({
    required Widget Function(K key, ScrollController scrollController)
    bodyBuilder,
    bool cacheBodies = true,
  }) => wrapTabNotificationScope(
    (_) => TabSwipeSwitcher(
      tabController: tabController,
      prepareTab: prepareManagedTab,
      child: TabSlideStack(
        controller: tabController,
        children: [
          for (final key in tabKeys)
            if (_loadedTabs.contains(key))
              cacheBodies
                  ? _cachedTabBodies.putIfAbsent(
                      key,
                      () => bodyBuilder(key, scrollControllerFor(key)),
                    )
                  : bodyBuilder(key, scrollControllerFor(key))
            else
              const SizedBox.shrink(),
        ],
      ),
    ),
  );
}
