import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

import '../haptics/app_haptics.dart';
import 'motion_tokens.dart';

/// A vertical pull-to-dismiss surface used by full-screen artwork surfaces.
/// The child keeps its own horizontal and zoom gestures; this wrapper tracks
/// a downward drag (or both vertical directions when [allowUpward] is true)
/// while [enabled] is true.
class DragToDismiss extends StatefulWidget {
  const DragToDismiss({
    super.key,
    required this.child,
    required this.onDismissed,
    this.enabled = true,
    this.allowUpward = false,
    this.allowPointer,
    this.canStartDismiss,
    this.resetVelocityOnStart = false,
    this.dismissDistance,
    this.dismissVelocity,
    this.backdropBuilder,
    this.onProgressChanged,
  });

  final Widget child;
  final VoidCallback onDismissed;
  final bool enabled;

  /// Allows dragging either up or down to dismiss. When false, dragging upward
  /// meets 0.2x resistance and cannot dismiss.
  final bool allowUpward;

  /// Whether a pointer that just went down may start a dismiss drag. A
  /// control that owns every direction of its drag (a slider) rejects its
  /// pointers here, so a thumb drifting vertically keeps driving it.
  final bool Function(PointerDownEvent event)? allowPointer;

  /// Optional direction-aware gate checked once vertical movement crosses
  /// touch slop. Returning false rejects this recognizer so a nested
  /// scrollable or zoomed [InteractiveViewer] keeps the drag.
  final bool Function(double dy)? canStartDismiss;

  /// Clears release fling velocity for short handoff drags (e.g. zoomed edge
  /// handoff) so residual pan speed never triggers an accidental dismiss.
  final bool resetVelocityOnStart;

  /// Distance in logical pixels required to arm/dismiss. Defaults to 160 for
  /// downward-only drags and 18% of the viewport height when [allowUpward] is
  /// true.
  final double? dismissDistance;

  /// Velocity in pixels/second along the drag direction required to dismiss.
  /// Defaults to 1000 for downward-only drags and 1200 when [allowUpward] is
  /// true.
  final double? dismissVelocity;

  /// Wraps the transformed image stage with decoupled backdrop and HUD layers
  /// that read dismiss progress without scaling or translating alongside it.
  final Widget Function(BuildContext context, double progress, Widget content)?
  backdropBuilder;

  /// Called outside `build` whenever normalized dismiss progress `[0, 1]`
  /// changes.
  final ValueChanged<double>? onProgressChanged;

  @override
  State<DragToDismiss> createState() => _DragToDismissState();
}

class _DragToDismissState extends State<DragToDismiss>
    with SingleTickerProviderStateMixin {
  static const double _defaultDismissDistance = 160;
  static const double _dismissHeightFraction = 0.18;
  static const double _defaultDownwardVelocity = 1000;
  static const double _defaultBidirectionalVelocity = 1200;
  static const double _thresholdHysteresis = 0.82;
  static const double _oppositeDirectionDamping = 0.2;
  static const int _handoffVelocityMinSamples = 3;

  /// The surface's vertical offset in pixels: the finger sets it during a
  /// drag, a spring carries it home after a cancelled one. Unbounded so the
  /// spring may pass zero.
  late final AnimationController _offset = AnimationController.unbounded(
    vsync: this,
  )..addListener(_notifyProgress);
  final Set<int> _activePointers = <int>{};
  bool _dismissing = false;
  bool _dragging = false;
  bool _multiTouchCancelled = false;
  bool _thresholdArmed = false;
  int _updateSamples = 0;
  double _lastReportedProgress = 0;
  double _currentThreshold = _defaultDismissDistance;

  @override
  void dispose() {
    _offset
      ..removeListener(_notifyProgress)
      ..dispose();
    super.dispose();
  }

  double _dismissThreshold(BuildContext context) {
    final explicit = widget.dismissDistance;
    if (explicit != null) return explicit;
    if (widget.allowUpward) {
      final height = MediaQuery.maybeSizeOf(context)?.height ?? 0;
      if (height > 0) return height * _dismissHeightFraction;
    }
    return _defaultDismissDistance;
  }

  double get _dismissVelocity =>
      widget.dismissVelocity ??
      (widget.allowUpward
          ? _defaultBidirectionalVelocity
          : _defaultDownwardVelocity);

  double _visibleOffsetFor(double raw) =>
      (!widget.allowUpward && !_dragging) ? math.max(0.0, raw) : raw;

  void _notifyProgress() {
    final callback = widget.onProgressChanged;
    if (callback == null) return;
    final threshold = math.max(1.0, _currentThreshold);
    final progress = (_visibleOffsetFor(_offset.value).abs() / threshold)
        .clamp(0.0, 1.0)
        .toDouble();
    if (progress == _lastReportedProgress) return;
    _lastReportedProgress = progress;
    callback(progress);
  }

  void _handlePointerDown(PointerDownEvent event) {
    _activePointers.add(event.pointer);
    if (_activePointers.length >= 2) {
      _multiTouchCancelled = true;
      if (_dragging || _offset.value != 0) {
        _dragging = false;
        _thresholdArmed = false;
        _updateSamples = 0;
        _settleReturn(0);
      }
    }
  }

  void _handlePointerUpOrCancel(PointerEvent event) {
    _activePointers.remove(event.pointer);
    if (_activePointers.isEmpty) _multiTouchCancelled = false;
  }

  bool _isMultiTouch() => _activePointers.length >= 2;

  void _onVerticalDragStart(DragStartDetails _) {
    if (_multiTouchCancelled) return;
    // Catch the surface mid-return where it is.
    _offset.stop();
    _dragging = true;
    _updateSamples = 0;
    _currentThreshold = _dismissThreshold(context);
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (_multiTouchCancelled || !_dragging) return;
    _updateSamples++;
    final delta = details.delta.dy;
    final current = _offset.value;
    final proposed = current + delta;
    if (widget.allowUpward) {
      _offset.value = proposed;
    } else if (delta < 0 && proposed < 0) {
      _offset.value = current >= 0
          ? proposed * _oppositeDirectionDamping
          : current + delta * _oppositeDirectionDamping;
    } else {
      _offset.value = proposed;
    }
    // Crossing the distance threshold is felt both ways with hysteresis:
    // releasing past it dismisses, pulling back under 82% disarms.
    final absOffset = _offset.value.abs();
    final threshold = _dismissThreshold(context);
    _currentThreshold = threshold;
    if (!_thresholdArmed && absOffset >= threshold) {
      _thresholdArmed = true;
      AppHaptics.thresholdOn();
    } else if (_thresholdArmed &&
        absOffset < threshold * _thresholdHysteresis) {
      _thresholdArmed = false;
      AppHaptics.thresholdOff();
    }
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    if (_multiTouchCancelled || !_dragging) return;
    _dragging = false;
    final offset = _offset.value;
    final rawVelocity = details.velocity.pixelsPerSecond.dy;
    final velocity =
        widget.resetVelocityOnStart &&
            _updateSamples < _handoffVelocityMinSamples
        ? 0.0
        : rawVelocity;
    final threshold = _dismissThreshold(context);
    _currentThreshold = threshold;
    final velocityThreshold = _dismissVelocity;
    final shouldDismiss = widget.allowUpward
        ? offset.abs() >= threshold ||
              (velocity.abs() >= velocityThreshold &&
                  (offset == 0 || velocity.sign == offset.sign))
        : offset >= threshold || velocity >= velocityThreshold;
    _thresholdArmed = false;
    _updateSamples = 0;
    if (shouldDismiss) {
      _dismissing = true;
      widget.onDismissed();
      return;
    }
    _settleReturn(velocity);
  }

  void _onVerticalDragCancel() {
    _dragging = false;
    _thresholdArmed = false;
    _updateSamples = 0;
    _settleReturn(0);
  }

  /// Carries the surface home on the [MotionSpring.spatialFast] spring,
  /// starting at the finger's release [velocity] (pixels per second): a
  /// slow release eases back, an opposing flick snaps back. Reduced motion
  /// lands at rest at once.
  void _settleReturn(double velocity) {
    final spring = MotionTokens.spring(context, MotionSpring.spatialFast);
    if (spring == null) {
      _offset.value = 0;
      return;
    }
    _offset.animateWith(
      SpringSimulation(spring, _offset.value, 0, velocity, snapToEnd: true),
    );
  }

  @override
  Widget build(BuildContext context) {
    final motionEnabled = MotionTokens.enabled(context);
    final dismissDistance = math.max(1.0, _dismissThreshold(context));
    _currentThreshold = dismissDistance;
    final backdropBuilder = widget.backdropBuilder;
    final surface = AnimatedBuilder(
      animation: _offset,
      // The return spring only changes the transform/opacity. Keep the detail
      // surface in its own raster layer and hoisted child so drag/return ticks
      // neither rebuild nor repaint the underlying page subtree.
      child: RepaintBoundary(child: widget.child),
      builder: (context, child) {
        final offset = _visibleOffsetFor(_offset.value);
        final progress = (offset.abs() / dismissDistance)
            .clamp(0.0, 1.0)
            .toDouble();
        final transformed = Transform.translate(
          offset: motionEnabled ? Offset(0, offset) : Offset.zero,
          child: Transform.scale(
            scale: motionEnabled ? 1 - progress * 0.15 : 1.0,
            child: backdropBuilder != null
                ? child
                : Opacity(
                    opacity: 1 - progress * 0.35,
                    alwaysIncludeSemantics: true,
                    child: child,
                  ),
          ),
        );
        return backdropBuilder?.call(context, progress, transformed) ??
            transformed;
      },
    );

    final active = widget.enabled && !_dismissing;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _handlePointerDown,
      onPointerUp: _handlePointerUpOrCancel,
      onPointerCancel: _handlePointerUpOrCancel,
      child: RawGestureDetector(
        behavior: HitTestBehavior.translucent,
        gestures: {
          if (active)
            _DismissDragRecognizer:
                GestureRecognizerFactoryWithHandlers<_DismissDragRecognizer>(
                  () => _DismissDragRecognizer(debugOwner: this),
                  (recognizer) => recognizer
                    // The device slop, as the pager it competes with uses.
                    ..gestureSettings = MediaQuery.maybeGestureSettingsOf(
                      context,
                    )
                    ..allowPointer = widget.allowPointer
                    ..canStartDismiss = widget.canStartDismiss
                    ..isMultiTouch = _isMultiTouch
                    ..onStart = _onVerticalDragStart
                    ..onUpdate = _onVerticalDragUpdate
                    ..onEnd = _onVerticalDragEnd
                    ..onCancel = _onVerticalDragCancel,
                ),
        },
        child: Stack(fit: StackFit.passthrough, children: [surface]),
      ),
    );
  }
}

class _DismissDragRecognizer extends VerticalDragGestureRecognizer {
  _DismissDragRecognizer({super.debugOwner});

  bool Function(PointerDownEvent event)? allowPointer;
  bool Function(double dy)? canStartDismiss;
  bool Function()? isMultiTouch;
  final Map<int, Offset> _downPositions = <int, Offset>{};
  int? _acceptedPointer;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      event.kind != PointerDeviceKind.mouse &&
      !(isMultiTouch?.call() ?? false) &&
      (event is! PointerDownEvent || (allowPointer?.call(event) ?? true)) &&
      super.isPointerAllowed(event);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _downPositions[event.pointer] = event.position;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (isMultiTouch?.call() ?? false) {
      _downPositions.remove(event.pointer);
      resolvePointer(event.pointer, GestureDisposition.rejected);
      return;
    }
    if (event is PointerMoveEvent && _acceptedPointer != event.pointer) {
      final down = _downPositions[event.pointer];
      final check = canStartDismiss;
      if (down != null && check != null) {
        final delta = event.position - down;
        final slop = gestureSettings?.touchSlop ?? kTouchSlop;
        if (delta.dy.abs() >= slop && delta.dy.abs() > delta.dx.abs()) {
          if (!check(delta.dy)) {
            _downPositions.remove(event.pointer);
            resolvePointer(event.pointer, GestureDisposition.rejected);
            return;
          }
          _acceptedPointer = event.pointer;
        }
      }
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      _downPositions.remove(event.pointer);
      if (_acceptedPointer == event.pointer) _acceptedPointer = null;
    }
    super.handleEvent(event);
  }

  @override
  void rejectGesture(int pointer) {
    _downPositions.remove(pointer);
    if (_acceptedPointer == pointer) _acceptedPointer = null;
    super.rejectGesture(pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _downPositions.clear();
    _acceptedPointer = null;
    super.didStopTrackingLastPointer(pointer);
  }
}
