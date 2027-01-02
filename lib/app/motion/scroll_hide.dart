import 'package:flutter/rendering.dart'
    show
        BoxHitTestResult,
        PipelineOwner,
        RenderProxyBox,
        ScrollDirection,
        TransformLayer;
import 'package:flutter/widgets.dart';

import '../../core/platform/app_root_pipeline_owner.dart';
import 'motion_tokens.dart';

/// Moves chrome that gets out of the way while reading — the shell's bottom
/// bar, the detail page's action bar — with the vertical scroll of one
/// page, as Material 3's `exitAlways` bars do: the chrome slides as far as
/// the page scrolls, out going down and back going up, and once the scroll
/// rests, chrome left part way settles at an end.
///
/// Only the user's own scrolling counts: a drag and the fling it releases
/// into, a wheel. Programmatic scrolls (scroll-to-top, restoring a
/// position) leave the chrome alone. Only depth-0 vertical updates count,
/// so a nested horizontal strip or a carousel never moves the chrome
/// either, and overscroll (a bounce) is not reading direction.
class ScrollHideTracker {
  bool _userScroll = false;
  bool _dragged = false;
  double _lastDelta = 0;
  BuildContext? _lastScrollable;

  /// Clears gesture tracking state (e.g. across app lifecycle pauses) so the
  /// next user scroll starts clean.
  void reset() {
    _userScroll = false;
    _dragged = false;
    _lastDelta = 0;
    _lastScrollable = null;
  }

  /// Slides [visibility] (1 shown, 0 hidden), which moves the chrome
  /// [travel] logical pixels end to end, by [notification]'s scroll.
  /// Returns where the chrome should settle once the user's scroll rests:
  /// true hidden, false shown; null otherwise.
  bool? update(
    ScrollNotification notification,
    AnimationController visibility, {
    required double travel,
  }) {
    if (notification.depth != 0) return null;
    final metrics = notification.metrics;
    if (metrics.axis != Axis.vertical || !metrics.hasContentDimensions) {
      return null;
    }
    // Synthetic zero-delta announcements (e.g. announceTabScroll after a tab
    // switch or background controller attach) carry an outer Builder context
    // rather than the Scrollable's: ignore them before touching _lastScrollable
    // so they cannot clear _userScroll mid-drag.
    if (notification is ScrollUpdateNotification &&
        (notification.scrollDelta == null || notification.scrollDelta == 0) &&
        notification.dragDetails == null) {
      return null;
    }
    if (!identical(notification.context, _lastScrollable)) {
      _lastScrollable = notification.context;
      _userScroll = false;
    }
    switch (notification) {
      // The position reports a user direction from a drag's first move,
      // or a wheel tick, until it comes to rest — through the fling a
      // drag releases into. animateTo and jumpTo leave it idle.
      case UserScrollNotification(:final direction):
        final scrolling = direction != ScrollDirection.idle;
        final wasScrolling = _userScroll;
        _userScroll = scrolling;
        if (scrolling) {
          if (!wasScrolling) {
            _dragged = false;
            _lastDelta = 0;
          }
          if (visibility.value < 1.0) {
            final range = metrics.maxScrollExtent - metrics.minScrollExtent;
            final atTop = metrics.pixels <= metrics.minScrollExtent + 0.5;
            // Reveal immediately if the list cannot scroll at all, or when
            // pulling downward (scrolling up) at the top edge or inside a
            // list shorter than one bar travel where dragging end-to-end
            // could otherwise fail to clear the settle threshold.
            if (range <= 0 ||
                (direction == ScrollDirection.forward &&
                    (atTop || (travel > 0 && range < travel)))) {
              return false;
            }
          }
          return null;
        }
        if (!wasScrolling) return null;
        return _settle(visibility, metrics);
      case OverscrollNotification(:final overscroll, :final dragDetails)
          when dragDetails != null &&
              overscroll < 0 &&
              metrics.pixels <= metrics.minScrollExtent + 0.5 &&
              visibility.value < 1.0:
        _userScroll = true;
        _dragged = true;
        // Pulling down while already at the top edge reveals hidden chrome
        // under clamping scroll physics.
        return false;
      case ScrollUpdateNotification(:final scrollDelta?, :final dragDetails)
          when (_userScroll || dragDetails != null) && travel > 0:
        if (dragDetails != null) {
          _userScroll = true;
          _dragged = true;
        }
        // Bouncing / non-clamping physics (mobile FuncScrollPhysics and
        // EasyRefresh) move pixels negative instead of dispatching
        // OverscrollNotification. Pulling down at or past the top edge
        // reveals hidden chrome before clamping discards the overscroll.
        if (dragDetails != null &&
            scrollDelta < 0 &&
            metrics.pixels <= metrics.minScrollExtent + 0.5 &&
            visibility.value < 1.0) {
          _lastDelta = scrollDelta;
          return false;
        }
        final delta =
            _inRange(metrics, metrics.pixels) -
            _inRange(metrics, metrics.pixels - scrollDelta);
        if (delta == 0) return null;
        _lastDelta = delta;
        final shown = (visibility.value - delta / travel).clamp(0.0, 1.0);
        if (shown != visibility.value) visibility.value = shown;
        return null;
      case ScrollEndNotification() when _userScroll:
        _userScroll = false;
        return _settle(visibility, metrics);
      default:
        return null;
    }
  }

  /// [pixels] within [metrics]' extent: the part of a scroll past an edge
  /// does not move the chrome.
  static double _inRange(ScrollMetrics metrics, double pixels) =>
      pixels.clamp(metrics.minScrollExtent, metrics.maxScrollExtent);

  /// The end chrome settles at when the user's scroll rests: the nearer
  /// one after a drag (always shown if an upward scroll reached the top),
  /// the way it went after wheel ticks, each of which rests at once. None
  /// if it is already settled at an end, or if something else has sent it on
  /// its way since.
  bool? _settle(Animation<double> visibility, ScrollMetrics metrics) {
    if (visibility.isAnimating) return null;
    if (_lastDelta == 0) {
      if (visibility.value > 0.0 && visibility.value < 1.0) {
        return visibility.value < 0.5;
      }
      return null;
    }
    if (_lastDelta < 0 && metrics.pixels <= metrics.minScrollExtent + 0.5) {
      return false;
    }
    return _dragged ? visibility.value < 0.5 : _lastDelta > 0;
  }
}

/// Dispatches a synthetic [UserScrollNotification] for discrete mouse-wheel
/// scrolling driven through `jumpTo` / `animateTo` (`SmoothWheelScroll`),
/// which otherwise leaves `ScrollPosition.userScrollDirection` idle and never
/// wakes [ScrollHideTracker].
void dispatchWheelUserScroll(
  ScrollPosition position,
  ScrollDirection direction,
) {
  final context = position.context.notificationContext;
  if (context == null || !context.mounted) return;
  UserScrollNotification(
    metrics: position.copyWith(),
    context: context,
    direction: direction,
  ).dispatch(context);
}

/// Settles chrome driven by [visibility] (1 shown, 0 hidden) at the end
/// [hidden] names, on [MotionTokens.chromeCurve], over its share of
/// [visibility]'s duration from where it is; at once under reduced
/// motion. A call that matches where it is or is already heading does
/// nothing.
void slideChrome(
  BuildContext context,
  AnimationController visibility, {
  required bool hidden,
}) {
  final target = hidden ? 0.0 : 1.0;
  if (visibility.isAnimating
      ? visibility.status.isForwardOrCompleted != hidden
      : visibility.value == target) {
    return;
  }
  final tickers = TickerMode.getValuesNotifier(context);
  if (!MotionTokens.enabled(context) || !tickers.value.enabled) {
    visibility.value = target;
    return;
  }
  final release = AppRootPipelineOwner.holdSemantics();
  void onTickerMode() {
    if (tickers.value.enabled) return;
    tickers.removeListener(onTickerMode);
    release();
    if (visibility.isAnimating &&
        visibility.status.isForwardOrCompleted == !hidden) {
      visibility.value = target;
    }
  }

  tickers.addListener(onTickerMode);
  final ticker = hidden
      ? visibility.animateBack(target, curve: MotionTokens.chromeCurve)
      : visibility.animateTo(target, curve: MotionTokens.chromeCurve);
  ticker.whenCompleteOrCancel(() {
    tickers.removeListener(onTickerMode);
    release();
  });
}

/// Chrome at the screen bottom that [ScrollHideTracker] and [slideChrome]
/// move: it slides cleanly offscreen with zero `OpacityLayer` (`saveLayer`),
/// and hides completely (skipping paint, shadow, hit-testing, semantics, and
/// `BackdropFilter`) once `visibility == 0`.
class ScrollHiddenChrome extends StatefulWidget {
  const ScrollHiddenChrome({
    super.key,
    required this.visibility,
    required this.child,
  });

  /// 1 shown, 0 hidden. The chrome moves linearly with it, so it follows
  /// a scroll pixel for pixel; [slideChrome] puts the curve on the value.
  final Animation<double> visibility;
  final Widget child;

  @override
  State<ScrollHiddenChrome> createState() => _ScrollHiddenChromeState();
}

class _ScrollHiddenChromeState extends State<ScrollHiddenChrome> {
  late bool _visible = widget.visibility.value > 0.001;

  @override
  void initState() {
    super.initState();
    widget.visibility.addListener(_sync);
  }

  @override
  void didUpdateWidget(ScrollHiddenChrome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.visibility, widget.visibility)) {
      oldWidget.visibility.removeListener(_sync);
      widget.visibility.addListener(_sync);
      _visible = widget.visibility.value > 0.001;
    }
  }

  void _sync() {
    final next = widget.visibility.value > 0.001;
    if (next != _visible && mounted) setState(() => _visible = next);
  }

  @override
  void dispose() {
    widget.visibility.removeListener(_sync);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _PixelSnappedSlideY(
    visibility: widget.visibility,
    dpr: MediaQuery.devicePixelRatioOf(context),
    child: Visibility(
      visible: _visible,
      maintainState: true,
      maintainAnimation: true,
      maintainSize: true,
      child: widget.child,
    ),
  );
}

class _PixelSnappedSlideY extends SingleChildRenderObjectWidget {
  const _PixelSnappedSlideY({
    required this.visibility,
    required this.dpr,
    required super.child,
  });

  final Animation<double> visibility;
  final double dpr;

  @override
  _RenderPixelSnappedSlideY createRenderObject(BuildContext context) =>
      _RenderPixelSnappedSlideY(visibility: visibility, dpr: dpr);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPixelSnappedSlideY renderObject,
  ) {
    renderObject
      ..visibility = visibility
      ..dpr = dpr;
  }
}

class _RenderPixelSnappedSlideY extends RenderProxyBox {
  _RenderPixelSnappedSlideY({required this._visibility, required this._dpr});

  void _onVisibilityChanged() {
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  Animation<double> _visibility;
  set visibility(Animation<double> value) {
    if (identical(value, _visibility)) return;
    if (attached) _visibility.removeListener(_onVisibilityChanged);
    _visibility = value;
    if (attached) _visibility.addListener(_onVisibilityChanged);
    _onVisibilityChanged();
  }

  double _dpr;
  set dpr(double value) {
    if (value == _dpr) return;
    _dpr = value;
    _onVisibilityChanged();
  }

  double get _offsetY {
    final frac = 1.0 - _visibility.value;
    if (frac == 0.0 || size.height <= 0 || _dpr <= 0 || !_dpr.isFinite) {
      return 0.0;
    }
    return (frac * size.height * _dpr).floorToDouble() / _dpr;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _visibility.addListener(_onVisibilityChanged);
  }

  @override
  void detach() {
    _visibility.removeListener(_onVisibilityChanged);
    super.detach();
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintOffset(
        offset: Offset(0, _offsetY),
        position: position,
        hitTest: (result, transformed) =>
            super.hitTest(result, position: transformed),
      );

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) {
    final dy = _offsetY;
    if (dy != 0.0) transform.multiply(Matrix4.translationValues(0, dy, 0));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) return;
    final dy = _offsetY;
    if (dy == 0.0) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    layer = context.pushTransform(
      needsCompositing,
      offset,
      Matrix4.translationValues(0, dy, 0),
      super.paint,
      oldLayer: layer is TransformLayer ? layer as TransformLayer? : null,
    );
  }
}
