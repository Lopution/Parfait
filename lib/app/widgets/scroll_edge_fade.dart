import 'package:flutter/widgets.dart';

import '../ui/chrome/parfait_fade_scrim.dart';
import '../ui/tokens/parfait_spacing.dart';

/// Zero-`saveLayer` directional edge fade for horizontal or vertical scrollables
/// (`0` `ShaderMask`, `0` `material_ui`).
///
/// Tracks the enclosed scrollable's `extentBefore` / `extentAfter` continuously
/// across [ParfaitSpacing.xl] (`24dp`) and paints `IgnorePointer`
/// surface-color gradient scrims with proportional alpha.
class ScrollEdgeFade extends StatefulWidget {
  const ScrollEdgeFade({
    super.key,
    required this.child,
    this.axis = Axis.horizontal,
    this.fadeExtent,
    this.initialBefore = false,
    this.initialAfter = false,
    this.fadeColor,
  });

  final Widget child;
  final Axis axis;
  final double? fadeExtent;
  final bool initialBefore;
  final bool initialAfter;
  final Color? fadeColor;

  static const _defaultFadeExtent = ParfaitSpacing.xxl;
  static const _fadeDistance = ParfaitSpacing.xl;
  static const _minDelta = 0.02;

  @override
  State<ScrollEdgeFade> createState() => ScrollEdgeFadeState();
}

typedef _FadeState = ({double before, double after, bool verticalReversed});

class ScrollEdgeFadeState extends State<ScrollEdgeFade> {
  late final ValueNotifier<_FadeState> _fades = ValueNotifier((
    before: widget.initialBefore ? 1.0 : 0.0,
    after: widget.initialAfter ? 1.0 : 0.0,
    verticalReversed: false,
  ));
  var _probeScheduled = false;

  /// Whether the leading / trailing edge, in reading order, is faded.
  @visibleForTesting
  (bool, bool) get fades =>
      (_fades.value.before > 0.0, _fades.value.after > 0.0);

  /// Continuous `[0.0, 1.0]` fade strength of leading / trailing edges.
  @visibleForTesting
  (double, double) get fadeStrengths =>
      (_fades.value.before, _fades.value.after);

  @override
  void initState() {
    super.initState();
    _scheduleScrollProbe();
  }

  @override
  void didUpdateWidget(ScrollEdgeFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.axis != widget.axis) {
      _fades.value = (
        before: widget.initialBefore ? 1.0 : 0.0,
        after: widget.initialAfter ? 1.0 : 0.0,
        verticalReversed: false,
      );
    }
    _scheduleScrollProbe();
  }

  @override
  void dispose() {
    _fades.dispose();
    super.dispose();
  }

  void _scheduleScrollProbe() {
    if (_probeScheduled) return;
    _probeScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _probeScheduled = false;
      if (!mounted) return;
      _probeScrollable();
    });
  }

  void _probeScrollable() {
    ScrollPosition? match;
    void visit(Element element) {
      if (match != null) return;
      if (element is StatefulElement && element.state is ScrollableState) {
        final position = (element.state as ScrollableState).position;
        if (position.axis == widget.axis) {
          match = position;
          return;
        }
      }
      element.visitChildren(visit);
    }

    (context as Element).visitChildren(visit);
    if (match case final position?) {
      if (position.hasContentDimensions && position.hasPixels) {
        _updateFromMetrics(position);
      }
      return;
    }
    final nextBefore = widget.initialBefore ? 1.0 : 0.0;
    final nextAfter = widget.initialAfter ? 1.0 : 0.0;
    final cur = _fades.value;
    if (cur.before != nextBefore ||
        cur.after != nextAfter ||
        cur.verticalReversed) {
      _fades.value = (
        before: nextBefore,
        after: nextAfter,
        verticalReversed: false,
      );
    }
  }

  bool _onMetrics(ScrollMetrics metrics, int depth) {
    if (depth != 0 || metrics.axis != widget.axis) return false;
    _updateFromMetrics(metrics);
    return false;
  }

  static bool _changed(double next, double prev) => next == 0.0 || next == 1.0
      ? next != prev
      : (next - prev).abs() >= ScrollEdgeFade._minDelta;

  void _updateFromMetrics(ScrollMetrics metrics) {
    final before = (metrics.extentBefore / ScrollEdgeFade._fadeDistance).clamp(
      0.0,
      1.0,
    );
    final after = (metrics.extentAfter / ScrollEdgeFade._fadeDistance).clamp(
      0.0,
      1.0,
    );
    final verticalReversed =
        widget.axis == Axis.vertical &&
        metrics.axisDirection == AxisDirection.up;
    final cur = _fades.value;
    if (_changed(before, cur.before) ||
        _changed(after, cur.after) ||
        verticalReversed != cur.verticalReversed) {
      _fades.value = (
        before: before,
        after: after,
        verticalReversed: verticalReversed,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final fadeExtent = widget.fadeExtent ?? ScrollEdgeFade._defaultFadeExtent;
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) =>
          _onMetrics(notification.metrics, notification.depth),
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (notification) =>
            _onMetrics(notification.metrics, notification.depth),
        // ParfaitEdgeFadeOverlay keeps Stack mounted around [child] so
        // edge-fade updates never reparent the scrollable or drop focus.
        child: ValueListenableBuilder<_FadeState>(
          valueListenable: _fades,
          child: widget.child,
          builder: (_, fade, child) {
            final (
              start,
              end,
            ) = widget.axis == Axis.vertical && fade.verticalReversed
                ? (fade.after, fade.before)
                : (fade.before, fade.after);
            return ParfaitEdgeFadeOverlay(
              axis: widget.axis,
              startStrength: start,
              endStrength: end,
              fadeExtent: fadeExtent,
              color: widget.fadeColor,
              child: child!,
            );
          },
        ),
      ),
    );
  }
}
