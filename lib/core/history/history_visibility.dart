import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../navigation/route_observer.dart';
import 'history_models.dart';
import 'history_repository.dart';
import 'history_tracker.dart';

typedef HistoryErrorCallback = void Function(Object error, StackTrace stack);

/// Wraps content that should count only while its route is visible, the
/// enclosing subtree's [TickerMode] is enabled, the app is foregrounded, and
/// the content is [active].
class HistoryVisibility extends StatefulWidget {
  const HistoryVisibility({
    super.key,
    this.active = true,
    required this.accountId,
    required this.contentType,
    required this.contentId,
    required this.snapshot,
    required this.localHistoryEnabled,
    required this.pixivHistoryEnabled,
    required this.repository,
    this.remote,
    this.isAccountCurrent,
    this.shouldContinueFlush,
    this.clock,
    this.now,
    this.onError,
    required this.child,
  });

  /// False while the content is built but not the one the user is on — a
  /// pager's prebuilt neighbour, a page swiped through.
  final bool active;

  final String accountId;
  final HistoryContentType contentType;
  final int contentId;
  final HistorySnapshot snapshot;
  final bool localHistoryEnabled;
  final bool pixivHistoryEnabled;
  final HistoryRepository repository;
  final PixivHistoryRemote? remote;
  final bool Function()? isAccountCurrent;
  final bool Function()? shouldContinueFlush;
  final HistoryElapsedClock? clock;
  final DateTime Function()? now;
  final HistoryErrorCallback? onError;
  final Widget child;

  @override
  State<HistoryVisibility> createState() => _HistoryVisibilityState();
}

class _HistoryVisibilityState extends State<HistoryVisibility>
    with WidgetsBindingObserver, RouteAware {
  late HistoryTracker _tracker;
  RouteObserver<ModalRoute<dynamic>> _observer = replicaRouteObserver;
  ModalRoute<dynamic>? _route;
  Animation<double>? _routeAnimation;
  ValueListenable<TickerModeData>? _tickerMode;
  bool _routeVisible = false;
  bool _routeSettled = false;
  bool _foreground = true;
  bool _tickerEnabled = true;
  bool _effectiveVisible = false;
  bool _didResolveRoute = false;

  @override
  void initState() {
    super.initState();
    _tracker = _newTracker();
    WidgetsBinding.instance.addObserver(this);
  }

  HistoryTracker _newTracker() {
    return HistoryTracker(
      repository: widget.repository,
      accountId: widget.accountId,
      contentType: widget.contentType,
      contentId: widget.contentId,
      snapshot: widget.snapshot,
      localHistoryEnabled: widget.localHistoryEnabled,
      pixivHistoryEnabled: widget.pixivHistoryEnabled,
      remote: widget.remote,
      isAccountCurrent: widget.isAccountCurrent,
      shouldContinueFlush: widget.shouldContinueFlush,
      clock: widget.clock,
      now: widget.now,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    final observer =
        RouteObserverScope.maybeOf(context) ?? replicaRouteObserver;
    final tickerMode = TickerMode.getValuesNotifier(context);
    if (!identical(tickerMode, _tickerMode)) {
      _tickerMode?.removeListener(_onTickerModeChanged);
      _tickerMode = tickerMode..addListener(_onTickerModeChanged);
    }
    final tickerChanged = _tickerEnabled != tickerMode.value.enabled;
    _tickerEnabled = tickerMode.value.enabled;

    final routeChanged = !identical(route, _route);
    if (routeChanged || !identical(observer, _observer)) {
      if (_route != null) _observer.unsubscribe(this);
      _observer = observer;
      _route = route;
      if (route != null) _observer.subscribe(this, route);
    }
    if (routeChanged || _routeAnimation == null) {
      final animation = route?.animation;
      if (!identical(animation, _routeAnimation)) {
        _routeAnimation?.removeStatusListener(_onRouteAnimationStatus);
        _routeAnimation = animation;
        animation?.addStatusListener(_onRouteAnimationStatus);
      }
      if (routeChanged) {
        _routeSettled = _isRouteSettled(route);
      }
    }
    if (!_didResolveRoute) {
      _didResolveRoute = true;
      _routeVisible = route?.isCurrent ?? true;
      _routeSettled = _isRouteSettled(route);
      _updateVisibility();
    } else if ((!_routeSettled && _isRouteSettled(route)) || tickerChanged) {
      _routeSettled = _isRouteSettled(route);
      _updateVisibility();
    }
  }

  void _onTickerModeChanged() {
    final enabled = _tickerMode?.value.enabled ?? true;
    if (enabled == _tickerEnabled) return;
    _tickerEnabled = enabled;
    _updateVisibility();
  }

  /// True once the enclosing route is onstage and its push transition has
  /// finished (or when no transition exists, such as a root/harness route).
  /// During a Hero push's offstage measurement pass Flutter temporarily sets
  /// `route.animation` to `kAlwaysCompleteAnimation`, so checking `offstage`
  /// avoids treating an interrupted 4-12 frame push as a settled view.
  static bool _isRouteSettled(ModalRoute<dynamic>? route) {
    if (route == null) return true;
    if (route.offstage) return false;
    return route.animation?.isCompleted ?? true;
  }

  void _onRouteAnimationStatus(AnimationStatus _) {
    if (!_routeSettled && _isRouteSettled(_route)) {
      _routeSettled = true;
      _updateVisibility();
    }
  }

  @override
  void didUpdateWidget(covariant HistoryVisibility oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.accountId != widget.accountId ||
        oldWidget.contentType != widget.contentType ||
        oldWidget.contentId != widget.contentId) {
      _run(_tracker.finish());
      _tracker = _newTracker();
      _effectiveVisible = false;
    } else {
      _tracker
        ..updateSnapshot(widget.snapshot)
        ..updateSettings(
          localHistoryEnabled: widget.localHistoryEnabled,
          pixivHistoryEnabled: widget.pixivHistoryEnabled,
          remote: widget.remote,
          isAccountCurrent: widget.isAccountCurrent,
          shouldContinueFlush: widget.shouldContinueFlush,
        );
    }
    _updateVisibility();
  }

  @override
  void didPush() => _setRouteVisible(true);

  @override
  void didPopNext() => _setRouteVisible(true);

  @override
  void didPushNext() => _setRouteVisible(false);

  @override
  void didPop() => _setRouteVisible(false);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _updateVisibility();
  }

  void _setRouteVisible(bool value) {
    _routeVisible = value;
    _updateVisibility();
  }

  void _updateVisibility() {
    final next =
        _routeVisible &&
        _routeSettled &&
        _foreground &&
        _tickerEnabled &&
        widget.active;
    if (next == _effectiveVisible) return;
    _effectiveVisible = next;
    _run(next ? _tracker.start() : _tracker.pauseAndCommit());
  }

  void _run(Future<void> operation) {
    unawaited(() async {
      try {
        await operation;
      } catch (error, stack) {
        final callback = widget.onError;
        if (callback != null) {
          callback(error, stack);
        } else {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: error,
              stack: stack,
              library: 'parfait.history',
              context: ErrorDescription('while persisting browsing history'),
            ),
          );
        }
      }
    }());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tickerMode?.removeListener(_onTickerModeChanged);
    _routeAnimation?.removeStatusListener(_onRouteAnimationStatus);
    if (_route != null) _observer.unsubscribe(this);
    _run(_tracker.finish());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
