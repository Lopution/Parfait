import 'dart:async';
import 'dart:ui' show SemanticsUpdate;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../debug/frame_probe.dart';

/// Shortest gap between two semantics pushes to the platform. Android
/// throttles a native view's content-change and scroll accessibility events
/// to the same interval
/// (`ViewConfiguration.getSendRecurringAccessibilityEventsInterval()`).
const kSemanticsPushInterval = Duration(milliseconds: 100);

/// Longest semantics stay held, counted from the first hold to the push:
/// past it they flow again, so a transition that never ends or an
/// animation that never stops cannot leave the platform behind.
const kSemanticsHoldLimit = Duration(seconds: 2);

/// The app's root pipeline owner: pushes semantics at most once per
/// [kSemanticsPushInterval] and times its flushes for [FrameProbe].
///
/// Flutter pushes every changed semantics node to Android in each frame it
/// draws, and the embedding answers each push with a subtree
/// content-changed and a scroll event. With an accessibility service on (the
/// user runs one permanently) a scrolling feed spent about 2 ms of every
/// frame there. Native views are read on demand and their events are
/// throttled, so this owner keeps the platform at most one interval behind:
/// a frame within the interval of the last push skips the flush, which
/// keeps every dirty node for the next one, and a timer asks for a frame
/// when the interval ends so the last change always arrives.
///
/// Route transitions, branch switches and scrolls hold pushes back
/// ([holdSemantics]): a page entering or returning re-sent its whole tree
/// mid-animation, up to 11.6 ms in one frame, and a fling pushed about
/// every 108 ms, 7.5–11 ms each. The tree goes out at least one interval
/// after the last hold ends, in the first frame after which no animation is
/// ticking: an image or content fade still running would miss a frame to
/// the push.
final class AppRootPipelineOwner extends PipelineOwner {
  AppRootPipelineOwner() : super(onSemanticsUpdate: _noRootSemantics);

  // The root owner has no root node, so it never produces semantics.
  static void _noRootSemantics(SemanticsUpdate _) {}

  /// Holds semantics pushes until the returned release runs; releasing
  /// twice is harmless. Without this owner (tests) or with semantics off
  /// nothing is held, and the release asks for no frame.
  static VoidCallback holdSemantics() {
    final owner = RendererBinding.instance.rootPipelineOwner;
    return owner is AppRootPipelineOwner && owner.semanticsOwner != null
        ? owner._hold()
        : _noRelease;
  }

  static void _noRelease() {}

  Duration? _lastPush;
  Timer? _pendingPush;

  int _holds = 0;

  /// The hold limit ran out: pushes flow while holds remain.
  bool _holdExpired = false;
  Timer? _holdLimit;

  /// After the last hold: waiting an interval, then for a still frame.
  bool _settling = false;
  Timer? _settleTimer;

  /// Tells a settle's pending checks apart from a later settle's.
  int _settleRun = 0;

  bool get _held => !_holdExpired && (_holds > 0 || _settling);

  VoidCallback _hold() {
    // A hold arriving while the last one settles continues its episode,
    // and so its limit.
    if (_holds++ == 0 && !_settling) _beginEpisode();
    var released = false;
    return () {
      if (released) return;
      released = true;
      if (--_holds == 0) _settle();
    };
  }

  void _beginEpisode() {
    _holdExpired = false;
    _holdLimit?.cancel();
    _holdLimit = Timer(kSemanticsHoldLimit, _expire);
  }

  void _expire() {
    _holdLimit = null;
    if (_holds == 0) {
      _endEpisode();
    } else {
      _holdExpired = true;
    }
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  void _settle() {
    if (_holdExpired) {
      _endEpisode();
      SchedulerBinding.instance.ensureVisualUpdate();
      return;
    }
    _settling = true;
    final run = ++_settleRun;
    _settleTimer?.cancel();
    _settleTimer = Timer(kSemanticsPushInterval, () {
      _settleTimer = null;
      _pushWhenStill(run);
    });
  }

  /// Ends the settle once no animation has a frame callback queued; until
  /// then checks again after every frame. Tickers under a disabled
  /// [TickerMode] (covered routes, hidden branches) queue none.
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
    _holdLimit = null;
    _holdExpired = false;
    _settling = false;
    _settleRun++;
    _settleTimer?.cancel();
    _settleTimer = null;
  }

  @override
  void flushLayout() {
    final probe = FrameProbe.instance;
    if (!probe.recording) {
      super.flushLayout();
      return;
    }
    probe.timePhase(UiPhase.layout, () => super.flushLayout());
  }

  @override
  void flushCompositingBits() {
    final probe = FrameProbe.instance;
    if (!probe.recording) {
      super.flushCompositingBits();
      return;
    }
    probe.timePhase(UiPhase.paint, () => super.flushCompositingBits());
  }

  @override
  void flushPaint() {
    final probe = FrameProbe.instance;
    if (!probe.recording) {
      super.flushPaint();
      return;
    }
    probe.timePhase(UiPhase.paint, () => super.flushPaint());
  }

  @override
  void flushSemantics() {
    final probe = FrameProbe.instance;
    if (!probe.recording) {
      _flushThrottled();
      return;
    }
    probe.timePhase(UiPhase.semantics, _flushThrottled);
  }

  void _flushThrottled() {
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
