import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/navigation/home_destination.dart';
import '../../core/navigation/route_observer.dart';
import '../../l10n/context.dart';
import '../motion/hero_transition.dart' show LiftableBar;
import '../motion/motion_tokens.dart';
import '../motion/scroll_hide.dart';
import '../icons/app_icons.dart';
import '../layout/app_breakpoints.dart';
import '../navigation/frozen_while_hidden.dart';
import '../navigation/home_shell_metrics.dart';
import '../theme/func_semantic_tokens.dart';
import '../theme/func_tokens.dart';
import 'fit_label.dart';
import 'prompt_anchor.dart';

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

/// Primary bottom navigation for narrow layouts, after Shaft's
/// `BottomNavigationView`: a 56dp row on the page background, casting a
/// shadow up over the content under it, every destination an icon over
/// its label, the selected one tinted in the theme's selected colour. No
/// indicator shape. From [AppBreakpoints.medium] wide (a turned phone) each
/// destination puts its icon beside its label and the group sits in the
/// middle, as Compose's `ShortNavigationBar` does in a medium window.
class FuncBottomNav extends StatelessWidget {
  const FuncBottomNav({
    super.key,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
  });

  final List<FuncBottomNavDestination> destinations;

  /// Null while the page on screen belongs to a destination off the bar.
  final int? selectedIndex;
  final ValueChanged<int> onSelected;

  static const double _height = 56;

  /// Rendered height the bar occupies at rest: a fixed row plus the bottom
  /// safe-area inset.
  static double restingExtent(double bottomSafeInset) =>
      _height + bottomSafeInset;

  /// Room for a label inside its destination.
  static double _labelSlot(double itemWidth) =>
      math.max(0.0, itemWidth - 2 * _labelInset);

  static const double _labelInset = 6.0;

  /// A side-by-side destination's padding either side of its icon and
  /// label, and the gap between the two.
  static const double _rowInset = 16.0;
  static const double _rowGap = 8.0;
  static const double _iconSize = 22.0;

  /// Room for a side-by-side label: its share of the bar less the icon,
  /// the gap and the padding, so the centred group never outgrows the bar.
  static double _rowLabelSlot(double itemWidth) =>
      math.max(0.0, itemWidth - _iconSize - _rowGap - 2 * _rowInset);

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final navTheme = NavigationBarTheme.of(context);
    final tokens = FuncSemanticTokens.of(context);
    return LiftableBar(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: navTheme.backgroundColor ?? colors.surface,
          border: Border(top: BorderSide(color: tokens.neutralHairline)),
          boxShadow: tokens.barShadow,
        ),
        child: Material(
          color: FuncTokens.transparent,
          child: SafeArea(
            top: false,
            child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.3,
              child: SizedBox(
                height: _height,
                child: Semantics(
                  role: ui.SemanticsRole.tabBar,
                  explicitChildNodes: true,
                  container: true,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final ambient = DefaultTextStyle.of(context).style;
                      final measureStyle = ambient.merge(
                        navTheme.labelTextStyle?.resolve(const {
                          WidgetState.selected,
                        }),
                      );
                      final itemWidth =
                          constraints.maxWidth / destinations.length;
                      LabelFit fitIn(double slotWidth) => LabelFit.group(
                        labels: [for (final d in destinations) d.label],
                        style: LabelFit.paintedStyle(context, measureStyle),
                        textScaler: MediaQuery.textScalerOf(context),
                        textDirection: Directionality.of(context),
                        slotWidth: slotWidth,
                        locale: Localizations.maybeLocaleOf(context),
                      );
                      var sideBySide =
                          constraints.maxWidth >= AppBreakpoints.medium;
                      var labelSlot = _rowLabelSlot(itemWidth);
                      var fit = fitIn(labelSlot);
                      if (!sideBySide || fit.truncates) {
                        sideBySide = false;
                        labelSlot = _labelSlot(itemWidth);
                        fit = fitIn(labelSlot);
                      }
                      Widget item(int i) => MergeSemantics(
                        child: Semantics(
                          role: ui.SemanticsRole.tab,
                          selected: i == selectedIndex,
                          child: _FuncBottomNavItem(
                            destination: destinations[i],
                            index: i,
                            count: destinations.length,
                            selected: i == selectedIndex,
                            ambientStyle: ambient,
                            labelFit: fit,
                            rowLabelWidth: sideBySide ? labelSlot : null,
                            onTap: () => onSelected(i),
                          ),
                        ),
                      );
                      if (sideBySide) {
                        return Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            for (var i = 0; i < destinations.length; i++)
                              item(i),
                          ],
                        );
                      }
                      return Row(
                        children: [
                          for (var i = 0; i < destinations.length; i++)
                            Expanded(child: item(i)),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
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

/// Destination overlay mirroring `_TabsPrimaryDefaultsM3`: pressed always
/// resolves primary 10%; hover/focus split on selected like the TabBar's
/// tabs. Shared by every item's ink response.
Color? _resolveDestinationOverlay(ColorScheme colors, Set<WidgetState> states) {
  if (states.contains(WidgetState.selected)) {
    if (states.contains(WidgetState.pressed)) {
      return colors.primary.withValues(alpha: 0.1);
    }
    if (states.contains(WidgetState.hovered)) {
      return colors.primary.withValues(alpha: 0.08);
    }
    if (states.contains(WidgetState.focused)) {
      return colors.primary.withValues(alpha: 0.1);
    }
    return null;
  }
  if (states.contains(WidgetState.pressed)) {
    return colors.primary.withValues(alpha: 0.1);
  }
  if (states.contains(WidgetState.hovered)) {
    return colors.onSurface.withValues(alpha: 0.08);
  }
  if (states.contains(WidgetState.focused)) {
    return colors.onSurface.withValues(alpha: 0.1);
  }
  return null;
}

/// One destination cell: an icon over its label, vertically centred in the
/// row. The whole cell takes the tap; the ripple is a circle around the
/// icon, as on Shaft's `BottomNavigationView`. Side by side
/// ([rowLabelWidth] set) the icon sits beside the label, the cell is as
/// wide as both and the ripple is a pill over it. Selecting tints the icon
/// and label from `onSurfaceVariant` to the theme's selected colour and the
/// label to its selected weight, on the [MotionSpring.effectsFast] spring.
class _FuncBottomNavItem extends StatefulWidget {
  const _FuncBottomNavItem({
    required this.destination,
    required this.index,
    required this.count,
    required this.selected,
    required this.ambientStyle,
    required this.labelFit,
    required this.onTap,
    this.rowLabelWidth,
  });

  final FuncBottomNavDestination destination;
  final int index;
  final int count;
  final bool selected;

  /// The ambient default text style; the theme's resolved label style is
  /// merged over it so the label keeps the inherited font family.
  final TextStyle ambientStyle;
  final LabelFit labelFit;
  final VoidCallback onTap;

  /// The widest a side-by-side label may be; null for icon over label.
  final double? rowLabelWidth;

  @override
  State<_FuncBottomNavItem> createState() => _FuncBottomNavItemState();
}

class _FuncBottomNavItemState extends State<_FuncBottomNavItem>
    with SingleTickerProviderStateMixin {
  static const _selectedStates = <WidgetState>{WidgetState.selected};
  static const _idleStates = <WidgetState>{};

  late final AnimationController _selection = AnimationController(
    vsync: this,
    value: widget.selected ? 1 : 0,
  );
  Curve _curve = Curves.linear;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final (duration, curve) = MotionTokens.springCurve(
      context,
      MotionSpring.effectsFast,
    );
    _selection.duration = duration;
    _curve = curve;
  }

  @override
  void didUpdateWidget(covariant _FuncBottomNavItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected == oldWidget.selected) return;
    if (MotionTokens.enabled(context)) {
      if (widget.selected) {
        _selection.forward();
      } else {
        _selection.reverse();
      }
    } else {
      _selection.value = widget.selected ? 1 : 0;
    }
  }

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final navTheme = NavigationBarTheme.of(context);
    final idleIcon = navTheme.iconTheme?.resolve(_idleStates)?.color;
    final selectedIcon = navTheme.iconTheme?.resolve(_selectedStates)?.color;
    final idleLabel = widget.ambientStyle.merge(
      navTheme.labelTextStyle?.resolve(_idleStates),
    );
    final selectedLabel = widget.ambientStyle.merge(
      navTheme.labelTextStyle?.resolve(_selectedStates),
    );
    final rowLabelWidth = widget.rowLabelWidth;
    final overlay = WidgetStateProperty.resolveWith(
      (inkStates) => _resolveDestinationOverlay(colors, {
        if (widget.selected) WidgetState.selected,
        ...inkStates,
      }),
    );
    final content = AnimatedBuilder(
      animation: _selection,
      builder: (context, _) {
        final t = _curve.transform(_selection.value);
        final activeIcon = widget.destination.selectedIcon;
        final resolvedIcon = t >= 0.5 && activeIcon != null
            ? activeIcon
            : widget.destination.icon;
        final icon = Icon(
          resolvedIcon,
          size: FuncBottomNav._iconSize,
          color: Color.lerp(idleIcon, selectedIcon, t),
        );
        final label = FitLabel(
          widget.destination.label,
          fit: widget.labelFit,
          style: TextStyle.lerp(idleLabel, selectedLabel, t)!,
        );
        if (rowLabelWidth != null) {
          return Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: FuncBottomNav._rowInset,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                icon,
                const SizedBox(width: FuncBottomNav._rowGap),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: rowLabelWidth),
                  child: label,
                ),
              ],
            ),
          );
        }
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            icon,
            const SizedBox(height: FuncSpacing.xxs),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: FuncBottomNav._labelInset,
              ),
              child: label,
            ),
          ],
        );
      },
    );
    return Semantics(
      button: true,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (rowLabelWidth != null)
            SizedBox(
              height: FuncBottomNav._height,
              child: InkWell(
                customBorder: const StadiumBorder(),
                overlayColor: overlay,
                onTap: widget.onTap,
                child: Center(child: content),
              ),
            )
          else
            InkResponse(
              radius: FuncBottomNav._height / 2,
              overlayColor: overlay,
              onTap: widget.onTap,
              child: SizedBox.expand(child: content),
            ),
          // A label-only overlay so the merged node reads "推荐，标签 1/5"
          // like a real NavigationBar destination.
          Semantics(
            label: MaterialLocalizations.of(
              context,
            ).tabLabel(tabIndex: widget.index + 1, tabCount: widget.count),
          ),
        ],
      ),
    );
  }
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
  });

  /// The destinations on the bar, in the user's order.
  final List<HomeDestination> destinations;

  /// Current branch index.
  final int currentBranch;

  /// Slot-tap callback with the slot's branch index — the owning
  /// [HomeBranchStack] decides between a same-branch root reset and a
  /// branch switch.
  final ValueChanged<int> onSelected;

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
    _restingExtent = FuncBottomNav.restingExtent(
      MediaQuery.paddingOf(context).bottom,
    );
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
  bool _covered = false;
  bool _syncScheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final observer = RouteObserverScope.maybeOf(context);
    final route = ModalRoute.of(context);
    if (identical(observer, _observer) && identical(route, _route)) return;
    _unsubscribe();
    _observer = observer;
    _route = route;
    if (observer != null && route != null) {
      observer.subscribe(this, route);
    }
    _cover = route?.secondaryAnimation?..addStatusListener(_onCoverStatus);
  }

  void _unsubscribe() {
    if (_observer != null && _route != null) _observer!.unsubscribe(this);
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

  /// A transition over the root starts, settles, or finishes revealing it.
  void _onCoverStatus(AnimationStatus status) => _scheduleSync();

  /// Navigator._updatePages notifies while the tree builds — and replays
  /// synthetic push observations with no real stack change behind them.
  /// Neither the provider nor this state may change mid-build, so those
  /// wait for the frame's end and read the settled stack then.
  void _scheduleSync() {
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase != SchedulerPhase.persistentCallbacks) {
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
    try {
      ref
          .read(branchStackCoveredProvider.notifier)
          .setCovered(this, widget.branchIndex, covered);
    } on Object {
      // The provider container can already be gone (test teardown).
    }
  }

  @override
  void dispose() {
    _setCovered(false);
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
              onNotification: chrome.onBranchRootScroll,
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
                    child: FuncBottomNav(
                      destinations: homeDestinations(context, destinations),
                      selectedIndex: homeBarIndexOf(
                        destinations,
                        widget.branchIndex,
                      ),
                      onSelected: _ignoreSelection,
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
