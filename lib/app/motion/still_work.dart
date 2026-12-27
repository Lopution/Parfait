import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart';

import '../../core/image/image_worker_providers.dart';

/// Work a screen does ahead of the user, such as building the tab or page
/// next to the one on screen, held back until nothing on the screen moves:
/// building a page costs a frame or two, which a still screen hides and a
/// swipe, a scroll or a transition shows.
///
/// [runStillWork] runs on a frame after which
/// - the screen is visible (its [TickerMode] is on: not a hidden branch,
///   not under another route),
/// - no finger is down: a held or slowly dragging finger keeps no
///   animation running,
/// - no scrollable reported through [trackStillScroll] is scrolling,
/// - the on-screen images have loaded, failed ones included, when
///   [stillWorkWaitsForImages]: they come first on the network, and
/// - no animation runs, waiting at most [maxAnimationFrames] per run of
///   work, since a looping indicator never stops.
///
/// One piece per still frame: after a piece, the gate waits for the frame
/// that builds it and asks again. [runStillWork] picks its piece when it
/// runs, so work the user has moved past is never done. A run starts at
/// [scheduleStillWork]; the pieces that follow wait for animations only
/// within what is left of the run's frames, not each its own: a page
/// built ahead a paragraph at a time behind a spinning indicator came
/// seconds late.
mixin StillWork<T extends StatefulWidget> on State<T> {
  /// Frames a run of work waits for running animations to stop.
  static const maxAnimationFrames = 60;

  static int _holdCount = 0;
  static final _holdListeners = <VoidCallback>{};

  /// Holds deferred [StillWork] back until the returned release callback runs
  /// (for example while an initial-load grace window hides the loader).
  static VoidCallback hold() {
    _holdCount++;
    var released = false;
    return () {
      if (released) return;
      released = true;
      _holdCount--;
      if (_holdCount == 0) {
        for (final listener in List<VoidCallback>.of(_holdListeners)) {
          listener();
        }
      }
    };
  }

  /// Does one piece of the deferred work; returns whether it did any.
  bool runStillWork();

  /// Whether the work also waits for the images on screen.
  bool get stillWorkWaitsForImages => true;

  ValueListenable<TickerModeData>? _visible;
  ValueListenable<int>? _imageLoads;
  late final VoidCallback _wakeCb = _wake;
  final _scrolling = <BuildContext>{};
  var _scheduled = false;
  var _checkQueued = false;
  var _animationFrames = 0;

  @override
  void initState() {
    super.initState();
    _Pointers.instance.addListener(_wakeCb);
    _holdListeners.add(_wakeCb);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.getValuesNotifier(context);
    if (!identical(visible, _visible)) {
      _visible?.removeListener(_wakeCb);
      _visible = visible..addListener(_wakeCb);
    }
    if (stillWorkWaitsForImages && _imageLoads == null) {
      _imageLoads = ProviderScope.containerOf(
        context,
        listen: false,
      ).read(imageWorkerProvider).foregroundLoads..addListener(_wakeCb);
    }
  }

  @override
  void dispose() {
    _Pointers.instance.removeListener(_wakeCb);
    _holdListeners.remove(_wakeCb);
    _visible?.removeListener(_wakeCb);
    _imageLoads?.removeListener(_wakeCb);
    super.dispose();
  }

  /// Starts a run: asks for [runStillWork] on the next still frame, with
  /// the full wait for animations.
  void scheduleStillWork() {
    _animationFrames = 0;
    _arm();
  }

  void _arm() {
    if (_scheduled) return;
    _scheduled = true;
    _wake();
  }

  /// Hand to a [NotificationListener] above the scrollables whose motion
  /// holds the work back.
  bool trackStillScroll(ScrollNotification notification) {
    switch (notification) {
      case ScrollStartNotification(:final context?):
        _scrolling.add(context);
      case ScrollEndNotification(:final context?):
        _scrolling.remove(context);
        _wake();
      default:
    }
    return false;
  }

  void _wake() {
    if (!_scheduled || _checkQueued || !mounted) return;
    _checkQueued = true;
    SchedulerBinding.instance
      ..addPostFrameCallback(_check)
      ..scheduleFrame();
  }

  void _check(Duration _) {
    _checkQueued = false;
    if (!mounted || !_scheduled) return;
    // A scrollable gone mid-scroll never reports its end.
    _scrolling.removeWhere((context) => !context.mounted);
    // Each of these wakes the gate when it clears.
    if (!(_visible?.value.enabled ?? true) ||
        _Pointers.instance.anyDown ||
        _scrolling.isNotEmpty ||
        _holdCount > 0 ||
        (_imageLoads?.value ?? 0) > 0) {
      return;
    }
    final scheduler = SchedulerBinding.instance;
    if (scheduler.transientCallbackCount > 0 &&
        _animationFrames++ < maxAnimationFrames) {
      // A running animation brings the next frame.
      _checkQueued = true;
      scheduler.addPostFrameCallback(_check);
      return;
    }
    _scheduled = false;
    // The run goes on with what is left of its wait.
    if (runStillWork()) _arm();
  }
}

/// Whether a pointer is down anywhere in the app; notifies when the last
/// one lifts.
class _Pointers extends ChangeNotifier {
  _Pointers._() {
    GestureBinding.instance.pointerRouter.addGlobalRoute(_route);
  }

  static final instance = _Pointers._();

  final _down = <int>{};

  bool get anyDown => _down.isNotEmpty;

  void _route(PointerEvent event) {
    switch (event) {
      case PointerDownEvent():
        _down.add(event.pointer);
      case PointerUpEvent() || PointerCancelEvent():
        if (_down.remove(event.pointer) && _down.isEmpty) notifyListeners();
    }
  }
}
