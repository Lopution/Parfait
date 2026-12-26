import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/navigation/home_destination.dart';
import '../../core/navigation/route_observer.dart';
import '../../l10n/context.dart';
import '../motion/hero_transition.dart' show LiftableBar;
import '../motion/scroll_hide.dart';
import '../icons/app_icons.dart';
import '../layout/app_breakpoints.dart';
import '../navigation/frozen_while_hidden.dart';
import '../navigation/home_shell_metrics.dart';
import '../ui/glass/liquid_glass_surface.dart'
    show ElasticPress, LiquidGlassSuppressionScope;
import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_elevation.dart';
import '../ui/tokens/parfait_shape.dart';
import '../ui/tokens/parfait_spacing.dart';
import 'fit_label.dart';
import 'func_bottom_nav_surface.dart';
import 'prompt_anchor.dart';

/// Ambient scope carrying the user's mobile bottom-bar floating preference
/// (`true` = floating capsule island, `false` = full-width docked bar).
class BottomBarStyleScope extends InheritedWidget {
  const BottomBarStyleScope({
    super.key,
    required this.floatingBottomBar,
    required super.child,
  });

  final bool floatingBottomBar;

  static bool floatingOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<BottomBarStyleScope>()
          ?.floatingBottomBar ??
      true;

  @override
  bool updateShouldNotify(BottomBarStyleScope oldWidget) =>
      floatingBottomBar != oldWidget.floatingBottomBar;
}

IconData homeDestinationIcon(HomeDestination destination) =>
    switch (destination) {
      HomeDestination.recommended => AppIcons.home,
      HomeDestination.ranking => AppIcons.ranking,
      HomeDestination.newWorks => AppIcons.newWorks,
      HomeDestination.search => AppIcons.search,
      HomeDestination.me => AppIcons.user,
    };

IconData homeDestinationSelectedIcon(HomeDestination destination) =>
    switch (destination) {
      HomeDestination.recommended => AppIcons.homeFilled,
      HomeDestination.ranking => AppIcons.rankingFilled,
      HomeDestination.newWorks => AppIcons.newWorksFilled,
      HomeDestination.search => AppIcons.searchFilled,
      HomeDestination.me => AppIcons.userFilled,
    };

String homeDestinationLabel(
  BuildContext context,
  HomeDestination destination,
) => switch (destination) {
  HomeDestination.recommended => context.l10n.homeRecommended,
  HomeDestination.ranking => context.l10n.homeRanking,
  HomeDestination.newWorks => context.l10n.newTitle,
  HomeDestination.search => context.l10n.searchTitle,
  HomeDestination.me => context.l10n.homeMe,
};

/// The bar entries of [destinations], in their order; shared by the
/// bottom bar and the wide-layout navigation rail.
List<FuncBottomNavDestination> homeDestinations(
  BuildContext context,
  List<HomeDestination> destinations,
) => [
  for (final destination in destinations)
    FuncBottomNavDestination(
      icon: homeDestinationIcon(destination),
      selectedIcon: homeDestinationSelectedIcon(destination),
      label: homeDestinationLabel(context, destination),
    ),
];

/// Where branch [branch] sits on a bar showing [destinations]; null when
/// the user hid it, and nothing is selected.
int? homeBarIndexOf(List<HomeDestination> destinations, int branch) {
  final index = destinations.indexOf(HomeDestination.ofBranch(branch));
  return index < 0 ? null : index;
}

/// Primary bottom navigation for narrow and medium layouts. Renders either a
/// floating stadium capsule or a full-width docked bar; from
/// [AppBreakpoints.medium] wide, icons sit beside labels in a centered row.
class FuncBottomNav extends StatelessWidget {
  const FuncBottomNav({
    super.key,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
    this.onLensScrub,
    this.onLensScrubEnd,
    this.inert = false,
  }) : _bareCapsule = false,
       _forceSideBySide = null,
       _presetLabelFit = null,
       _presetRowLabelSlot = null;

  const FuncBottomNav._liftedCapsule({
    required this.destinations,
    required this.selectedIndex,
    required bool sideBySide,
    required LabelFit labelFit,
    required double? rowLabelSlot,
  }) : onSelected = _ignoreSelection,
       onLensScrub = null,
       onLensScrubEnd = null,
       inert = true,
       _bareCapsule = true,
       _forceSideBySide = sideBySide,
       _presetLabelFit = labelFit,
       _presetRowLabelSlot = rowLabelSlot;

  final List<FuncBottomNavDestination> destinations;

  /// Null while the page on screen belongs to a destination off the bar.
  final int? selectedIndex;
  final ValueChanged<int> onSelected;
  final ValueChanged<double?>? onLensScrub;
  final bool Function(int? targetIndex)? onLensScrubEnd;

  /// True for the static visual copy painted on a covered branch root during a
  /// push or inside a live Hero lift: skips interactive spring tickers,
  /// pointer listeners, and lens layers.
  final bool inert;
  final bool _bareCapsule;
  final bool? _forceSideBySide;
  final LabelFit? _presetLabelFit;
  final double? _presetRowLabelSlot;

  static const double _height = 62;
  static const double _floatBottomMargin = ParfaitSpacing.sm;

  /// Rendered height the bottom bar occupies at rest: bar height plus the
  /// bottom floating margin (when floating) and bottom safe-area inset.
  static double restingExtent(double bottomSafeInset, {bool floating = true}) =>
      _height + (floating ? _floatBottomMargin : 0) + bottomSafeInset;

  /// Convenience helper resolving both bottom safe-area inset and the ambient
  /// [BottomBarStyleScope.floatingOf] preference.
  static double restingExtentOf(BuildContext context) => restingExtent(
    MediaQuery.paddingOf(context).bottom,
    floating: BottomBarStyleScope.floatingOf(context),
  );

  static double _labelSlot(double itemWidth) =>
      math.max(0.0, itemWidth - 2 * FuncBottomNavItem.labelInset);

  static double _rowLabelSlot(double itemWidth) => math.max(
    0.0,
    itemWidth -
        FuncBottomNavItem.iconSize -
        FuncBottomNavItem.rowGap -
        2 * FuncBottomNavItem.rowInset,
  );

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final navLabelStyle = theme.typography.labelSmall.copyWith(
      fontWeight: FontWeight.w600,
    );
    final floating = BottomBarStyleScope.floatingOf(context);
    final floatingShadows = theme.isDark
        ? ParfaitElevation.floatingDark
        : ParfaitElevation.floatingLight;
    final layout = LayoutBuilder(
      builder: (context, constraints) {
        final ambient = DefaultTextStyle.of(context).style;
        final measureStyle = ambient.merge(navLabelStyle);
        final innerWidth = math.max(
          0.0,
          constraints.maxWidth - 2 * ParfaitSpacing.xs,
        );
        final itemWidth = innerWidth / destinations.length;
        LabelFit fitIn(double slotWidth) => LabelFit.group(
          labels: [for (final d in destinations) d.label],
          style: LabelFit.paintedStyle(context, measureStyle),
          textScaler: MediaQuery.textScalerOf(context),
          textDirection: Directionality.of(context),
          slotWidth: slotWidth,
          locale: Localizations.maybeLocaleOf(context),
        );
        var sideBySide =
            _forceSideBySide ?? constraints.maxWidth >= AppBreakpoints.medium;
        late double labelSlot;
        late LabelFit fit;
        if (_presetLabelFit case final preset?) {
          fit = preset;
          labelSlot = _presetRowLabelSlot ?? _labelSlot(itemWidth);
        } else if (sideBySide) {
          labelSlot = _rowLabelSlot(itemWidth);
          fit = fitIn(labelSlot);
          if (fit.truncates) {
            sideBySide = false;
            labelSlot = _labelSlot(itemWidth);
            fit = fitIn(labelSlot);
          }
        } else {
          labelSlot = _labelSlot(itemWidth);
          fit = fitIn(labelSlot);
        }
        Widget buildLiftedFloatingCopy(BuildContext _) => IgnorePointer(
          child: ExcludeSemantics(
            child: BottomBarStyleScope(
              floatingBottomBar: true,
              child: FuncBottomNav._liftedCapsule(
                destinations: destinations,
                selectedIndex: selectedIndex,
                sideBySide: sideBySide,
                labelFit: fit,
                rowLabelSlot: sideBySide ? labelSlot : null,
              ),
            ),
          ),
        );
        Widget item(
          int i, {
          required bool highlighted,
          VoidCallback? onSemanticTap,
        }) {
          final navItem = FuncBottomNavItem(
            icon: destinations[i].icon,
            selectedIcon: destinations[i].selectedIcon,
            label: destinations[i].label,
            selected: highlighted,
            ambientStyle: ambient,
            labelFit: fit,
            rowLabelWidth: sideBySide ? labelSlot : null,
            onTap: () => onSelected(i),
          );
          if (inert) return navItem;
          return MergeSemantics(
            child: Semantics(
              role: ui.SemanticsRole.tab,
              selected: i == selectedIndex,
              onTap: onSemanticTap,
              child: navItem,
            ),
          );
        }

        if (sideBySide) {
          final track = SizedBox(
            height: _height,
            child: Padding(
              padding: const EdgeInsets.all(ParfaitSpacing.xs),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < destinations.length; i++)
                    item(i, highlighted: i == selectedIndex),
                ],
              ),
            ),
          );
          if (!floating) {
            return FuncBottomNavSurface(
              floating: false,
              child: SafeArea(top: false, child: Center(child: track)),
            );
          }
          final pill = FuncBottomNavSurface(floating: true, child: track);
          if (_bareCapsule) {
            return pill;
          }
          return Center(
            child: LiftableBar(
              floating: true,
              floatingBorderRadius: ParfaitShape.pill,
              floatingShadows: floatingShadows,
              floatingBuilder: buildLiftedFloatingCopy,
              child: inert
                  ? pill
                  : ElasticPress(pullPastEdges: true, child: pill),
            ),
          );
        }
        final Widget dock = inert
            ? FuncBottomNavInert(
                floating: floating,
                height: _height,
                count: destinations.length,
                selectedIndex: selectedIndex,
                itemBuilder: item,
              )
            : FuncBottomNavDock(
                floating: floating,
                height: _height,
                count: destinations.length,
                contentKey: Object.hashAll([
                  for (final d in destinations)
                    (d.label, d.icon, d.selectedIcon),
                ]),
                selectedIndex: selectedIndex,
                onSelected: onSelected,
                onLensScrub: onLensScrub,
                onLensScrubEnd: onLensScrubEnd,
                itemBuilder: (i, highlighted, onSemanticTap) => item(
                  i,
                  highlighted: highlighted,
                  onSemanticTap: onSemanticTap,
                ),
              );
        if (_bareCapsule) {
          return dock;
        }
        return floating
            ? LiftableBar(
                floating: true,
                floatingBorderRadius: ParfaitShape.pill,
                floatingShadows: floatingShadows,
                floatingBuilder: buildLiftedFloatingCopy,
                child: dock,
              )
            : dock;
      },
    );
    final body = MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: inert
          ? ExcludeSemantics(child: layout)
          : Semantics(
              role: ui.SemanticsRole.tabBar,
              explicitChildNodes: true,
              container: true,
              child: layout,
            ),
    );
    if (_bareCapsule) {
      return body;
    }
    if (floating) {
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            ParfaitSpacing.lg,
            0,
            ParfaitSpacing.lg,
            _floatBottomMargin,
          ),
          child: body,
        ),
      );
    }
    return LiftableBar(child: body);
  }
}

class FuncBottomNavDestination {
  const FuncBottomNavDestination({
    required this.icon,
    this.selectedIcon,
    required this.label,
  });

  final IconData icon;
  final IconData? selectedIcon;
  final String label;
}

/// The single bottom bar at the home-shell layer: a **sibling** of the
/// branch stack, floating over the pages instead of riding inside one, so
/// it stays put while the branches slide past under it.
///
/// While the current branch's root is covered (reported by
/// [BranchRootScaffold] into [branchStackCoveredProvider]) it steps aside
/// and the root page draws the same bar underneath the covering routes —
/// pages pushed inside the branch cover the bar the way a new screen
/// would.
///
/// It is also the shell's [PromptAnchor]: prompts rest above the height it
/// covers right now, so they ride along as it slides.
class FuncShellBottomNav extends ConsumerStatefulWidget {
  const FuncShellBottomNav({
    super.key,
    required this.destinations,
    required this.currentBranch,
    required this.onSelected,
    required this.scrollVisibility,
    required this.visibleExtent,
    this.onLensScrub,
    this.onLensScrubEnd,
  });

  /// The destinations on the bar, in the user's order.
  final List<HomeDestination> destinations;

  /// Current branch index.
  final int currentBranch;

  /// Slot-tap callback with the slot's branch index — the owning
  /// [HomeBranchStack] decides between a same-branch root reset and a
  /// branch switch.
  final ValueChanged<int> onSelected;

  /// Fractional slot-scrub callback forwarded from [FuncBottomNavDock] so
  /// [HomeBranchStack] can track dock-lens drags in real time.
  final ValueChanged<double?>? onLensScrub;
  final bool Function(int? targetIndex)? onLensScrubEnd;

  /// 1 = fully shown, 0 = slid entirely below the screen edge. Owned by
  /// [HomeBranchStack], which drives it from the current branch root's
  /// scrolling — the bar floats over the pages, so sliding never reflows
  /// the page underneath.
  final AnimationController scrollVisibility;

  /// Sink for the bar's live covered height at the screen bottom — the
  /// Hero landing clip reads it through
  /// [HomeShellChrome.bottomBarVisibleExtent], and it is the bar's prompt
  /// anchor extent.
  final ValueNotifier<double> visibleExtent;

  @override
  ConsumerState<FuncShellBottomNav> createState() => _FuncShellBottomNavState();
}

class _FuncShellBottomNavState extends ConsumerState<FuncShellBottomNav> {
  double _restingExtent = 0;
  Widget? _bar;

  @override
  void initState() {
    super.initState();
    widget.scrollVisibility.addListener(_publishVisibleExtent);
  }

  /// What is still on screen of the bar as it slides.
  void _publishVisibleExtent() {
    widget.visibleExtent.value = _restingExtent * widget.scrollVisibility.value;
  }

  @override
  void didUpdateWidget(covariant FuncShellBottomNav oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.scrollVisibility, widget.scrollVisibility)) {
      oldWidget.scrollVisibility.removeListener(_publishVisibleExtent);
      widget.scrollVisibility.addListener(_publishVisibleExtent);
    }
    if (oldWidget.currentBranch != widget.currentBranch) {
      // A hidden bar must return on a branch switch.
      slideChrome(context, widget.scrollVisibility, hidden: false);
    }
  }

  @override
  void dispose() {
    widget.scrollVisibility.removeListener(_publishVisibleExtent);
    // A rail switch (or shell teardown) unmounts the bar — report zero so
    // the hero clip never reads a stale extent.
    widget.visibleExtent.value = 0;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Watch only the slice this bar cares about: is *my* branch covered.
    final covered = ref.watch(
      branchStackCoveredProvider.select(
        (set) => set.contains(widget.currentBranch),
      ),
    );
    _restingExtent = FuncBottomNav.restingExtentOf(context);
    // Written during build: safe only because consumers read `.value` per
    // frame or only relayout on it (see HomeShellChrome.bottomBarVisibleExtent
    // and PromptAnchors).
    _publishVisibleExtent();
    // Covered, the bar keeps the widget it last showed: the shell rebuilds
    // it on every system bar and keyboard change, unseen.
    if (!covered || _bar == null) {
      _bar = ScrollHiddenChrome(
        visibility: widget.scrollVisibility,
        child: FuncBottomNav(
          destinations: homeDestinations(context, widget.destinations),
          selectedIndex: homeBarIndexOf(
            widget.destinations,
            widget.currentBranch,
          ),
          onSelected: (index) =>
              widget.onSelected(widget.destinations[index].branchIndex),
          onLensScrub: widget.onLensScrub,
          onLensScrubEnd: widget.onLensScrubEnd,
        ),
      );
    }
    // Covered, the root page's copy of the bar anchors prompts: it sinks
    // with the root as pages cover it.
    return PromptAnchor(
      extent: covered ? _noExtent : widget.visibleExtent,
      child: Offstage(
        offstage: covered,
        child: FrozenWhileHidden.when(hidden: covered, child: _bar!),
      ),
    );
  }
}

const _noExtent = AlwaysStoppedAnimation<double>(0);

/// Trailing spacer for branch-root scrollables. The navigation bar floats
/// over the body ([Scaffold.extendBody]), so lists pad their tail by the
/// shell's computed bar extent, available from the first frame. Reports
/// zero on rail layouts, where no bar exists.
class FuncNavBarSpacer extends StatelessWidget {
  const FuncNavBarSpacer({super.key});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: HomeShellChrome.maybeOf(context)?.bottomBarExtent ?? 0,
    );
  }
}

/// Marks a context as living on a branch-root page — i.e. underneath the
/// floating shell bottom bar; branch roots read it to handle a re-tap of
/// their own destination. Routes pushed over the branch root are siblings
/// of [BranchRootScaffold], not descendants, so they do not see it.
class BranchRootScope extends InheritedWidget {
  const BranchRootScope({
    super.key,
    required this.branchIndex,
    required super.child,
  });

  final int branchIndex;

  static BranchRootScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BranchRootScope>();

  /// Non-subscribing check for event handlers and listeners outside `build`.
  static bool isBranchRoot(BuildContext context) =>
      context.getInheritedWidgetOfExactType<BranchRootScope>() != null;

  @override
  bool updateShouldNotify(BranchRootScope oldWidget) =>
      branchIndex != oldWidget.branchIndex;
}

/// Shell for a branch-root page. It hands the user's scrolling of the page
/// to the shell bar ([HomeShellChrome.onBranchRootScroll]) and reports
/// whether the root route is covered into [branchStackCoveredProvider].
///
/// Covered — a route sits on the root inside the branch Navigator, or a
/// page transition over it has not settled — the shell bar steps aside and
/// this scaffold draws an inert copy of it at the same place, so the
/// routes above cover the bar like any other part of the page and it
/// leaves and returns with the page. The swap happens while the two copies
/// overlap exactly: as a push starts and once a pop has fully revealed the
/// root.
class BranchRootScaffold extends ConsumerStatefulWidget {
  const BranchRootScaffold({
    super.key,
    required this.branchIndex,
    required this.child,
  });

  final int branchIndex;
  final Widget child;

  @override
  ConsumerState<BranchRootScaffold> createState() => _BranchRootScaffoldState();
}

class _BranchRootScaffoldState extends ConsumerState<BranchRootScaffold>
    with RouteAware {
  RouteObserver<ModalRoute<dynamic>>? _observer;
  ModalRoute<dynamic>? _route;
  Animation<double>? _cover;

  /// Popped routes still animating out over the root: a popup does not
  /// drive [_cover], and the root is current again from the pop's start.
  /// Tracked by route so entries whose controller never reaches `dismissed`
  /// (removed or disposed mid-exit) are pruned cleanly instead of locking
  /// [_covered] true forever.
  final _leaving = <TransitionRoute<dynamic>, Animation<double>>{};
  late final BranchStackCoveredNotifier _coveredNotifier;
  bool _covered = false;
  bool _syncScheduled = false;

  @override
  void initState() {
    super.initState();
    _coveredNotifier = ref.read(branchStackCoveredProvider.notifier);
  }

  @override
  void didUpdateWidget(covariant BranchRootScaffold oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branchIndex != widget.branchIndex) {
      _scheduleSync(defer: true);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final observer = RouteObserverScope.maybeOf(context);
    final route = ModalRoute.of(context);
    if (identical(observer, _observer) && identical(route, _route)) {
      // ModalRoute.of subscribes to _ModalScopeStatus (isCurrent / canPop):
      // re-sync on route status updates even when route identity is unchanged
      // (e.g. a branch PopupRoute removed via GoRouter.go / removeRoute).
      _scheduleSync(defer: true);
      return;
    }
    _unsubscribe();
    _observer = observer;
    _route = route;
    if (observer != null && route != null) {
      observer.subscribe(this, route);
    }
    if (observer is ExitAwareRouteObserver) {
      observer.addStackListener(_onStackChanged);
    }
    _cover = route?.secondaryAnimation?..addStatusListener(_onCoverStatus);
    _scheduleSync(defer: true);
  }

  void _unsubscribe() {
    final observer = _observer;
    if (observer != null && _route != null) observer.unsubscribe(this);
    if (observer is ExitAwareRouteObserver) {
      observer.removeStackListener(_onStackChanged);
    }
    _cover?.removeStatusListener(_onCoverStatus);
    for (final leaving in _leaving.values) {
      leaving.removeStatusListener(_onLeavingStatus);
    }
    _leaving.clear();
  }

  void _pruneLeaving() {
    _leaving.removeWhere((route, animation) {
      final gone =
          animation.isDismissed ||
          (!route.isActive && route.overlayEntries.isEmpty);
      if (!gone) return false;
      animation.removeStatusListener(_onLeavingStatus);
      return true;
    });
  }

  /// Fires once on subscribe. A branch stack built in one go — a deep-link
  /// cold start, state restoration — already has routes above the root
  /// then, and no didPushNext ever follows.
  @override
  void didPush() => _scheduleSync();

  /// RouteObserver notifies at push and pop start.
  @override
  void didPushNext() {
    _pruneLeaving();
    _scheduleSync();
  }

  @override
  void didPopNext() {
    _pruneLeaving();
    final observer = _observer;
    final popping = observer is ExitAwareRouteObserver
        ? observer.popping
        : null;
    if (popping is TransitionRoute) {
      final leaving = popping.animation;
      if (leaving != null &&
          !leaving.isDismissed &&
          !_leaving.containsKey(popping)) {
        _leaving[popping] = leaving;
        leaving.addStatusListener(_onLeavingStatus);
      }
    }
    _scheduleSync();
  }

  void _onLeavingStatus(AnimationStatus status) {
    _pruneLeaving();
    _scheduleSync();
  }

  void _onStackChanged() {
    _pruneLeaving();
    _scheduleSync();
  }

  /// A transition over the root starts, settles, or finishes revealing it.
  void _onCoverStatus(AnimationStatus status) => _scheduleSync();

  /// Navigator._updatePages notifies while the tree builds — and replays
  /// synthetic push observations with no real stack change behind them.
  /// Neither the provider nor this state may change mid-build, so those
  /// wait for the frame's end and read the settled stack then.
  void _scheduleSync({bool defer = false}) {
    final scheduler = SchedulerBinding.instance;
    if (!defer &&
        scheduler.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      _sync();
      return;
    }
    if (_syncScheduled) return;
    _syncScheduled = true;
    scheduler.addPostFrameCallback((_) {
      _syncScheduled = false;
      _sync();
    });
  }

  void _sync() {
    if (!mounted) return;
    _pruneLeaving();
    final route = _route;
    final covered =
        route != null &&
        (!route.isCurrent ||
            !(route.secondaryAnimation?.isDismissed ?? true) ||
            _leaving.isNotEmpty);
    _setCovered(covered);
    if (covered != _covered) setState(() => _covered = covered);
  }

  void _setCovered(bool covered) {
    _coveredNotifier.setCovered(this, widget.branchIndex, covered);
  }

  @override
  void dispose() {
    // Riverpod's `ref` is already disposed when State.dispose() runs and
    // providers cannot mutate during tree finalization; release via the cached
    // notifier after the frame (matching ShellRailHiddenNotifier).
    final notifier = _coveredNotifier;
    final branchIndex = widget.branchIndex;
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase == SchedulerPhase.idle) {
      notifier.setCovered(this, branchIndex, false);
    } else {
      scheduler.addPostFrameCallback(
        (_) => notifier.setCovered(this, branchIndex, false),
      );
      if (scheduler.schedulerPhase != SchedulerPhase.persistentCallbacks) {
        scheduler.ensureVisualUpdate();
      }
    }
    _unsubscribe();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chrome = HomeShellChrome.maybeOf(context);
    final page = BranchRootScope(
      branchIndex: widget.branchIndex,
      child: chrome == null
          ? widget.child
          : NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                if (chrome.isBranchActive?.call(widget.branchIndex) == false ||
                    _route?.isCurrent == false) {
                  return false;
                }
                return chrome.onBranchRootScroll(notification);
              },
              child: widget.child,
            ),
    );
    final bar = chrome == null || chrome.bottomBarExtent == 0 ? null : chrome;
    final destinations = bar != null && _covered
        ? ref.watch(homeArrangementProvider).shown
        : null;
    // The Stack stays whether or not the copy shows, so the page below is
    // never remounted.
    return Stack(
      fit: StackFit.passthrough,
      children: [
        page,
        if (bar != null && destinations != null)
          Align(
            alignment: Alignment.bottomCenter,
            child: PromptAnchor(
              extent: bar.bottomBarVisibleExtent,
              child: IgnorePointer(
                child: ExcludeSemantics(
                  child: ScrollHiddenChrome(
                    visibility: bar.bottomBarVisibility,
                    child: LiquidGlassSuppressionScope(
                      suppressed: true,
                      child: FuncBottomNav(
                        destinations: homeDestinations(context, destinations),
                        selectedIndex: homeBarIndexOf(
                          destinations,
                          widget.branchIndex,
                        ),
                        onSelected: _ignoreSelection,
                        inert: true,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

void _ignoreSelection(int _) {}
