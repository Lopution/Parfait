import 'dart:async';
import 'dart:ui' show SemanticsUpdate;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

/// Shortest gap between two semantics pushes to the platform.
const kSemanticsPushInterval = Duration(milliseconds: 250);

/// Longest semantics stay held, counted from the first hold to the push:
/// past it they flow again, so a transition that never ends or an
/// animation that never stops cannot leave the platform behind.
const kSemanticsHoldLimit = Duration(seconds: 15);

/// The app's root pipeline owner: pushes semantics at most once per
/// [kSemanticsPushInterval] and publishes [motionActive] while scrolls,
/// swipes, or route transitions hold motion.
final class AppRootPipelineOwner extends PipelineOwner {
  AppRootPipelineOwner() : super(onSemanticsUpdate: _noRootSemantics);

  static void _noRootSemantics(SemanticsUpdate _) {}

  static AppRootPipelineOwner? get _owner {
    final o = RendererBinding.instance.rootPipelineOwner;
    return o is AppRootPipelineOwner ? o : null;
  }

  /// True while any scroll, fling, swipe, tab switch, or route transition
  /// holds motion (and for one [kSemanticsPushInterval] settle window after).
  static bool get isMotionActive => _owner?.motionActive ?? false;

  /// Subscribes [listener] to [isMotionActive] transitions.
  static void addMotionListener(VoidCallback listener) {
    if (_owner case final owner?
        when !owner._motionListeners.contains(listener)) {
      owner._motionListeners.add(listener);
    }
  }

  /// Unsubscribes [listener] from [isMotionActive] transitions.
  static void removeMotionListener(VoidCallback listener) =>
      _owner?._motionListeners.remove(listener);

  /// Holds semantics pushes and marks active motion until the returned
  /// release runs; releasing twice is harmless. Without this owner (tests),
  /// nothing is held and the release asks for no frame.
  static VoidCallback holdSemantics() => _owner?.hold() ?? _noRelease;

  static void _noRelease() {}

  Duration? _lastPush;
  Timer? _pendingPush;

  int _holds = 0;
  bool _disposed = false;
  bool _motionActive = false;
  bool _motionNotifyScheduled = false;
  final List<VoidCallback> _motionListeners = [];

  /// The hold limit ran out: pushes flow while holds remain.
  bool _holdExpired = false;
  Timer? _holdLimit;

  /// After the last hold: waiting an interval, then for a still frame.
  bool _settling = false;
  Timer? _settleTimer;

  /// Tells a settle's pending checks apart from a later settle's.
  int _settleRun = 0;

  bool get motionActive => _motionActive;

  bool get _held => !_holdExpired && (_holds > 0 || _settling);

  VoidCallback hold() {
    if (_disposed) return _noRelease;
    _setMotion(true);
    if (_holds++ == 0 && !_settling) _beginEpisode();
    var released = false;
    return () {
      if (released || _disposed) return;
      released = true;
      if (--_holds == 0) _settle();
    };
  }

  void _notifyMotion() {
    if (_disposed || _motionListeners.isEmpty) return;
    for (final l in _motionListeners.toList(growable: false)) {
      if (_motionListeners.contains(l)) l();
    }
  }

  void _setMotion(bool active) {
    if (_disposed || _motionActive == active) return;
    _motionActive = active;
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      return _notifyMotion();
    }
    if (_motionNotifyScheduled) return;
    _motionNotifyScheduled = true;
    scheduler.addPostFrameCallback((_) {
      _motionNotifyScheduled = false;
      _notifyMotion();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _holds = 0;
    _motionActive = false;
    _pendingPush?.cancel();
    _pendingPush = null;
    _endEpisode();
    _motionListeners.clear();
    super.dispose();
  }

  void _beginEpisode() {
    _holdExpired = false;
    _holdLimit?.cancel();
    _holdLimit = Timer(kSemanticsHoldLimit, _expire);
  }

  void _requestUpdate() {
    if (semanticsOwner != null) SchedulerBinding.instance.ensureVisualUpdate();
  }

  void _expire() {
    _holdLimit = null;
    _setMotion(false);
    if (_holds == 0) {
      _endEpisode();
    } else {
      _holdExpired = true;
    }
    _requestUpdate();
  }

  void _settle() {
    if (_holdExpired) {
      _endEpisode();
      return _requestUpdate();
    }
    _settling = true;
    final run = ++_settleRun;
    _settleTimer?.cancel();
    _settleTimer = Timer(kSemanticsPushInterval, () {
      _settleTimer = null;
      if (_holds == 0) _setMotion(false);
      if (semanticsOwner != null) return _pushWhenStill(run);
      if (run == _settleRun && _holds == 0) _endEpisode();
    });
  }

  void _pushWhenStill(int run) {
    if (run != _settleRun || _holds > 0) return;
    final scheduler = SchedulerBinding.instance;
    if (scheduler.transientCallbackCount > 0) {
      scheduler.addPostFrameCallback((_) => _pushWhenStill(run));
      return;
    }
    _endEpisode();
    scheduler.ensureVisualUpdate();
  }

  void _endEpisode() {
    _holdLimit?.cancel();
    _settleTimer?.cancel();
    _holdLimit = _settleTimer = null;
    _holdExpired = _settling = false;
    _settleRun++;
    if (_holds == 0) _setMotion(false);
  }

  @override
  void flushSemantics() {
    // Semantics off: nothing to push and nothing to schedule.
    if (semanticsOwner == null) return super.flushSemantics();
    // Held: the release asks for the frame that pushes.
    if (_held) return;
    final now = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    final sinceLast = _lastPush == null ? null : now - _lastPush!;
    // A clock that went back (a test binding restarts its fake clock per
    // test) counts as a long gap.
    if (sinceLast != null &&
        !sinceLast.isNegative &&
        sinceLast < kSemanticsPushInterval) {
      _pendingPush ??= Timer(kSemanticsPushInterval - sinceLast, () {
        _pendingPush = null;
        SchedulerBinding.instance.ensureVisualUpdate();
      });
      return;
    }
    _pendingPush?.cancel();
    _pendingPush = null;
    _lastPush = now;
    super.flushSemantics();
  }
}
