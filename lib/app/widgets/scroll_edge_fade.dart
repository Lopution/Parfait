import 'package:flutter/widgets.dart';

import '../ui/chrome/parfait_fade_scrim.dart';
import '../ui/tokens/parfait_spacing.dart';

/// Zero-`saveLayer` directional edge fade for horizontal or vertical scrollables
/// (`0` `ShaderMask`, `0` `material_ui`).
///
/// Tracks the enclosed scrollable's `extentBefore` / `extentAfter` and paints
/// `IgnorePointer` surface-color gradient scrims only at overflowing edges.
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

  static const _defaultFadeExtent = ParfaitSpacing.xxxl;

  @override
  State<ScrollEdgeFade> createState() => ScrollEdgeFadeState();
}

const _edgeSlop = 0.5;

class ScrollEdgeFadeState extends State<ScrollEdgeFade> {
  late bool _before;
  late bool _after;
  var _verticalReversed = false;
  var _probeScheduled = false;

  /// Whether the leading / trailing edge, in reading order, is faded.
  @visibleForTesting
  (bool, bool) get fades => (_before, _after);

  @override
  void initState() {
    super.initState();
    _before = widget.initialBefore;
    _after = widget.initialAfter;
    _scheduleScrollProbe();
  }

  @override
  void didUpdateWidget(ScrollEdgeFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.axis != widget.axis) {
      _before = widget.initialBefore;
      _after = widget.initialAfter;
      _verticalReversed = false;
    }
    _scheduleScrollProbe();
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
    if (_before != widget.initialBefore ||
        _after != widget.initialAfter ||
        _verticalReversed) {
      setState(() {
        _before = widget.initialBefore;
        _after = widget.initialAfter;
        _verticalReversed = false;
      });
    }
  }

  bool _onMetrics(ScrollMetrics metrics, int depth) {
    if (depth != 0 || metrics.axis != widget.axis) return false;
    _updateFromMetrics(metrics);
    return false;
  }

  void _updateFromMetrics(ScrollMetrics metrics) {
    final before = metrics.extentBefore > _edgeSlop;
    final after = metrics.extentAfter > _edgeSlop;
    final verticalReversed =
        widget.axis == Axis.vertical &&
        metrics.axisDirection == AxisDirection.up;
    if (before != _before ||
        after != _after ||
        verticalReversed != _verticalReversed) {
      setState(() {
        _before = before;
        _after = after;
        _verticalReversed = verticalReversed;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final horizontal = widget.axis == Axis.horizontal;
    final (startFade, endFade) = horizontal
        ? (_before, _after)
        : (_verticalReversed ? (_after, _before) : (_before, _after));
    final fadeExtent = widget.fadeExtent ?? ScrollEdgeFade._defaultFadeExtent;
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) =>
          _onMetrics(notification.metrics, notification.depth),
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (notification) =>
            _onMetrics(notification.metrics, notification.depth),
        child: ParfaitEdgeFadeOverlay(
          axis: widget.axis,
          fadeStart: startFade,
          fadeEnd: endFade,
          fadeExtent: fadeExtent,
          color: widget.fadeColor,
          child: widget.child,
        ),
      ),
    );
  }
}
