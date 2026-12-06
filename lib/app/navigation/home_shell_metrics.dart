import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Identifies which shell branch owns a branch subtree so descendant modal
/// overlays can register their rail scrim on that branch alone.
class HomeShellBranchScope extends InheritedWidget {
  const HomeShellBranchScope({
    super.key,
    required this.branchIndex,
    required super.child,
  });

  final int branchIndex;

  static int? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<HomeShellBranchScope>()
      ?.branchIndex;

  @override
  bool updateShouldNotify(HomeShellBranchScope oldWidget) =>
      branchIndex != oldWidget.branchIndex;
}

/// A branch-scoped bounded modal registration driving the shell rail's dimmed
/// scrim.
@immutable
class HomeShellModalScrimEntry {
  const HomeShellModalScrimEntry({
    required this.owner,
    required this.branchIndex,
    required this.animation,
    this.secondaryAnimation,
    required this.onDismiss,
  });

  final Object owner;
  final int? branchIndex;
  final Animation<double> animation;
  final Animation<double>? secondaryAnimation;
  final VoidCallback onDismiss;

  /// Effective scrim progress (`0..1`), fading out if another branch route
  /// covers this modal.
  double get opacity {
    final covered = secondaryAnimation?.value ?? 0.0;
    return (animation.value * (1.0 - covered)).clamp(0.0, 1.0);
  }
}

/// Coordinates the shell rail's modal scrim with the foreground branch's
/// active bounded modal overlay (`DetailOverlayFrame`).
class HomeShellModalScrim extends ChangeNotifier {
  final Map<int?, List<HomeShellModalScrimEntry>> _entriesByBranch = {};
  int? _activeBranch;
  bool _disposed = false;
  bool _notifyScheduled = false;

  int? get activeBranch => _activeBranch;

  /// Registrations currently belonging to [activeBranch], oldest to newest.
  List<HomeShellModalScrimEntry> get activeEntries =>
      List.unmodifiable(_entriesByBranch[_activeBranch] ?? const []);

  void setActiveBranch(int? branchIndex) {
    if (_disposed || _activeBranch == branchIndex) return;
    _activeBranch = branchIndex;
    _scheduleNotify();
  }

  void register({
    required Object owner,
    required int? branchIndex,
    required Animation<double> animation,
    Animation<double>? secondaryAnimation,
    required VoidCallback onDismiss,
  }) {
    if (_disposed) return;
    var changed = false;
    for (final entry in _entriesByBranch.entries.toList()) {
      if (entry.key == branchIndex) continue;
      final before = entry.value.length;
      entry.value.removeWhere((item) => identical(item.owner, owner));
      if (entry.value.length != before) {
        changed = true;
        if (entry.value.isEmpty) _entriesByBranch.remove(entry.key);
      }
    }
    final list = _entriesByBranch.putIfAbsent(branchIndex, () => []);
    final index = list.indexWhere((item) => identical(item.owner, owner));
    final next = HomeShellModalScrimEntry(
      owner: owner,
      branchIndex: branchIndex,
      animation: animation,
      secondaryAnimation: secondaryAnimation,
      onDismiss: onDismiss,
    );
    if (index >= 0) {
      final existing = list[index];
      if (identical(existing.animation, animation) &&
          identical(existing.secondaryAnimation, secondaryAnimation) &&
          existing.onDismiss == onDismiss) {
        if (changed) _scheduleNotify();
        return;
      }
      list[index] = next;
    } else {
      list.add(next);
    }
    _scheduleNotify();
  }

  void unregister(Object owner, {int? branchIndex}) {
    if (_disposed) return;
    var changed = false;
    if (branchIndex != null) {
      final list = _entriesByBranch[branchIndex];
      if (list != null) {
        final before = list.length;
        list.removeWhere((item) => identical(item.owner, owner));
        if (list.length != before) changed = true;
        if (list.isEmpty) _entriesByBranch.remove(branchIndex);
      }
    } else {
      for (final key in _entriesByBranch.keys.toList()) {
        final list = _entriesByBranch[key]!;
        final before = list.length;
        list.removeWhere((item) => identical(item.owner, owner));
        if (list.length != before) changed = true;
        if (list.isEmpty) _entriesByBranch.remove(key);
      }
    }
    if (changed) _scheduleNotify();
  }

  void _scheduleNotify() {
    if (_disposed) return;
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      notifyListeners();
      return;
    }
    if (_notifyScheduled) return;
    _notifyScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _notifyScheduled = false;
      if (_disposed) return;
      notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _notifyScheduled = false;
    _entriesByBranch.clear();
    super.dispose();
  }
}

/// The shell's bottom-bar extent, published as an inherited value by
/// [HomeBranchStack] — the shell computes it synchronously from
/// `FuncBottomNav.restingExtent` and the view padding, so branch pages can
/// reserve the slot on the very first frame instead of waiting for a
/// post-layout measurement.
///
/// Also the channel between the shell bar and the branch roots: a root
/// page reports its user's scrolling through [onBranchRootScroll] and,
/// while a route covers it, draws the bar itself from [bottomBarVisibility]
/// (see `BranchRootScaffold`).
///
/// Zero on rail layouts, where no bottom bar exists.
class HomeShellChrome extends InheritedWidget {
  const HomeShellChrome({
    super.key,
    required this.bottomBarExtent,
    this.railExtent = 0,
    required this.bottomBarVisibleExtent,
    required this.bottomBarVisibility,
    required this.onBranchRootScroll,
    this.isBranchActive,
    this.revealBottomBar,
    this.modalScrim,
    required super.child,
  });

  /// Rendered height the shell's floating bottom bar occupies at rest:
  /// `FuncBottomNav.restingExtent(MediaQuery.paddingOf(context).bottom)`,
  /// or 0 while the shell shows the rail.
  final double bottomBarExtent;

  /// Width the rail takes beside the branches (`ShellRail.width`, or
  /// `ShellRail.expandedWidth` open); 0 on bottom-bar layouts and while an
  /// immersive page hides the rail.
  final double railExtent;

  /// The area a page gets: the window less the rail. A page outside the
  /// shell, pushed over it, gets the whole window.
  static Size contentSizeOf(BuildContext context, {bool listen = true}) {
    final window = listen
        ? MediaQuery.sizeOf(context)
        : (context.getInheritedWidgetOfExactType<MediaQuery>()?.data.size ??
              MediaQuery.sizeOf(context));
    final rail =
        (listen
                ? maybeOf(context)
                : context.getInheritedWidgetOfExactType<HomeShellChrome>())
            ?.railExtent ??
        0;
    return Size(window.width - rail, window.height);
  }

  /// The bar's *currently visible* height at the screen bottom, resolved
  /// from its scroll hide by `FuncShellBottomNav`. The Hero landing clip
  /// reads it per frame so a half-returned bar clips at its real top edge
  /// instead of the resting one; the bar also anchors prompts with it
  /// (`PromptAnchor`).
  ///
  /// The instance is a stable notifier owned by `HomeBranchStack`;
  /// [updateShouldNotify] deliberately ignores it. Stays 0 on rail
  /// layouts, where no bottom bar exists.
  ///
  /// Read `.value` only — never rebuild on it. `FuncShellBottomNav` writes
  /// it from its own `build`, so a listener that rebuilds would mark
  /// widgets dirty mid-build; relayout-only listeners (the prompt layout)
  /// are safe.
  final ValueListenable<double> bottomBarVisibleExtent;

  /// The bar's scroll hide, 1 shown and 0 hidden; the bar slides linearly
  /// with it (see `ScrollHiddenChrome`). Stable, like
  /// [bottomBarVisibleExtent].
  final Animation<double> bottomBarVisibility;

  /// Scroll notifications of the current branch's root page: the user's
  /// scrolling there, and nowhere else, hides and shows the bar.
  final NotificationListenerCallback<ScrollNotification> onBranchRootScroll;

  /// Whether [branchIndex] is currently the shell's foreground branch. Used by
  /// `BranchRootScaffold` to ignore notifications from background branches
  /// mounted lazily via `StillWork`.
  final bool Function(int branchIndex)? isBranchActive;

  /// Slides the shell's hidden bottom bar back onto screen (for in-branch tab
  /// switches, programmatic scroll-to-top, and feed resets).
  final VoidCallback? revealBottomBar;

  /// Coordinates a dimmed scrim over `ShellRail` while a bounded modal
  /// (`DetailOverlayFrame`) is open on the active branch.
  final HomeShellModalScrim? modalScrim;

  /// The same chrome over [child].
  HomeShellChrome over(Widget child) => HomeShellChrome(
    bottomBarExtent: bottomBarExtent,
    railExtent: railExtent,
    bottomBarVisibleExtent: bottomBarVisibleExtent,
    bottomBarVisibility: bottomBarVisibility,
    onBranchRootScroll: onBranchRootScroll,
    isBranchActive: isBranchActive,
    revealBottomBar: revealBottomBar,
    modalScrim: modalScrim,
    child: child,
  );

  /// Reveals the enclosing shell's bottom bar without subscribing [context] to
  /// [HomeShellChrome] rebuilds (safe from listeners and event callbacks).
  static void revealBottomBarOf(BuildContext context) {
    context
        .getInheritedWidgetOfExactType<HomeShellChrome>()
        ?.revealBottomBar
        ?.call();
  }

  static HomeShellChrome? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HomeShellChrome>();

  static HomeShellChrome of(BuildContext context) {
    final chrome = maybeOf(context);
    assert(chrome != null, 'HomeShellChrome.of() called outside the shell');
    return chrome!;
  }

  @override
  bool updateShouldNotify(HomeShellChrome oldWidget) =>
      bottomBarExtent != oldWidget.bottomBarExtent ||
      railExtent != oldWidget.railExtent ||
      bottomBarVisibility != oldWidget.bottomBarVisibility ||
      modalScrim != oldWidget.modalScrim;
}

/// Branches whose root route is covered: a route sits on it inside the
/// branch Navigator, or a page transition over it has not settled. The
/// shell bar steps aside for the current branch while it is, and the root
/// page draws the bar instead, so the pages pushed over it cover it.
///
/// Reported by `BranchRootScaffold` from its route's state.
final branchStackCoveredProvider =
    NotifierProvider<BranchStackCoveredNotifier, Set<int>>(
      BranchStackCoveredNotifier.new,
    );

class BranchStackCoveredNotifier extends Notifier<Set<int>> {
  /// Covered scaffold → its branch. A branch can hold two root scaffolds
  /// for a moment (one leaving as its page is replaced); the branch is
  /// covered while either reports so.
  final _owners = <Object, int>{};

  @override
  Set<int> build() {
    _owners.clear();
    return const {};
  }

  void setCovered(Object owner, int branchIndex, bool covered) {
    // A release deferred past the owner's dispose can outlive the scope.
    if (!ref.mounted) return;
    if (covered) {
      _owners[owner] = branchIndex;
    } else {
      _owners.remove(owner);
    }
    final next = _owners.values.toSet();
    if (setEquals(next, state)) return;
    state = next;
  }
}

/// Whether an immersive page hides the shell's rail. On a phone the pages
/// pushed over a branch root cover the bottom bar; on rail layouts the rail
/// stays beside them, so a page that wants the whole window (the novel
/// reader) asks for it here while its route is the current one.
final shellRailHiddenProvider = NotifierProvider<ShellRailHiddenNotifier, bool>(
  ShellRailHiddenNotifier.new,
);

class ShellRailHiddenNotifier extends Notifier<bool> {
  final _owners = <Object>{};

  @override
  bool build() {
    _owners.clear();
    return false;
  }

  void setHidden(Object owner, bool hidden) {
    // A release deferred past the owner's dispose can outlive the scope.
    if (!ref.mounted) return;
    if (hidden) {
      _owners.add(owner);
    } else {
      _owners.remove(owner);
    }
    if (state != _owners.isNotEmpty) state = _owners.isNotEmpty;
  }
}

/// Dims the shell rail behind an active bounded modal overlay on the foreground
/// branch and dismisses it on tap.
class HomeRailModalScrim extends StatelessWidget {
  const HomeRailModalScrim({
    super.key,
    required this.scrim,
    required this.railWidth,
  });

  final HomeShellModalScrim scrim;
  final double railWidth;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: scrim,
      builder: (context, _) {
        final entries = scrim.activeEntries;
        if (entries.isEmpty) return const SizedBox.shrink();
        final listenable =
            entries.length == 1 && entries.first.secondaryAnimation == null
            ? entries.first.animation
            : Listenable.merge([
                for (final entry in entries) ...[
                  entry.animation,
                  ?entry.secondaryAnimation,
                ],
              ]);
        return AnimatedBuilder(
          animation: listenable,
          builder: (context, _) {
            var opacity = 0.0;
            HomeShellModalScrimEntry? topVisible;
            for (final entry in entries) {
              final entryOpacity = entry.opacity;
              if (entryOpacity > 0) {
                topVisible = entry;
                if (entryOpacity > opacity) opacity = entryOpacity;
              }
            }
            if (opacity <= 0 || topVisible == null) {
              return const SizedBox.shrink();
            }
            final color = Color.lerp(
              const Color(0x000C0B0E),
              const Color(0x990C0B0E),
              opacity,
            )!;
            return PositionedDirectional(
              start: 0,
              top: 0,
              bottom: 0,
              width: railWidth,
              child: GestureDetector(
                key: const ValueKey('home-rail-modal-scrim'),
                behavior: HitTestBehavior.opaque,
                onTap: topVisible.onDismiss,
                child: ColoredBox(color: color),
              ),
            );
          },
        );
      },
    );
  }
}
