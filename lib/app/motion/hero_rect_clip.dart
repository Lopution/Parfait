import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';

class HeroRectClip extends SingleChildRenderObjectWidget {
  const HeroRectClip({
    super.key,
    required this.globalRect,
    required super.child,
  });

  final Rect globalRect;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHeroRectClip(globalRect);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) {
    (renderObject as _RenderHeroRectClip).globalRect = globalRect;
  }
}

class _RenderHeroRectClip extends RenderProxyBox {
  _RenderHeroRectClip(this._globalRect);

  Rect _globalRect;
  Rect? _lastPaintClipRect;

  Rect get globalRect => _globalRect;

  /// Actual global clip used by the last paint pass. Tests use this to catch
  /// render-time changes that are invisible if they only inspect the widget's
  /// input rectangle.
  Rect? get debugLastPaintClipRect => _lastPaintClipRect;

  set globalRect(Rect value) {
    if (value == _globalRect) return;
    _globalRect = value;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null || size.isEmpty) {
      layer = null;
      _lastPaintClipRect = Rect.zero;
      return;
    }
    final globalOrigin = localToGlobal(Offset.zero);
    final clipRect = _globalRect;
    // Keep the boundary itself rather than intersecting it with the current
    // shuttle bounds. The latter changes every frame by design; the former
    // is the UI occlusion contract we need to keep stable in both directions.
    // The shuttle cuts its own image to its bounds.
    _lastPaintClipRect = clipRect;
    final localClip = clipRect.shift(-globalOrigin);
    if (localClip.isEmpty) {
      layer = null;
      return;
    }
    layer = context.pushClipRect(
      needsCompositing,
      offset,
      localClip,
      super.paint,
      clipBehavior: Clip.hardEdge,
      oldLayer: layer as ClipRectLayer?,
    );
  }
}

/// Pure-Dart port of Flutter's `MaterialRectCenterArcTween` (`0` `material_ui`):
/// moves [Rect.center] along a circular arc (sweep `<= 90°`) while linearly
/// interpolating width and height.
class ParfaitRectCenterArcTween extends RectTween {
  ParfaitRectCenterArcTween({super.begin, super.end});

  static const double _onAxisDelta = 2.0;

  bool _dirty = true;
  Offset? _arcCenter;
  double? _radius;
  double? _beginAngle;
  double? _endAngle;

  @override
  set begin(Rect? value) {
    if (value != begin) {
      super.begin = value;
      _dirty = true;
    }
  }

  @override
  set end(Rect? value) {
    if (value != end) {
      super.end = value;
      _dirty = true;
    }
  }

  void _initialize() {
    final a = begin!.center;
    final b = end!.center;
    final delta = b - a;
    final deltaX = delta.dx.abs();
    final deltaY = delta.dy.abs();
    final distanceFromAtoB = delta.distance;
    final c = Offset(b.dx, a.dy);

    double sweepAngle(double radius) =>
        2.0 * math.asin((distanceFromAtoB / (2.0 * radius)).clamp(-1.0, 1.0));

    if (deltaX > _onAxisDelta && deltaY > _onAxisDelta) {
      if (deltaX < deltaY) {
        final r = distanceFromAtoB * distanceFromAtoB / (c - a).distance / 2.0;
        _radius = r;
        _arcCenter = Offset(b.dx + r * (a.dx - b.dx).sign, b.dy);
        if (a.dx < b.dx) {
          _beginAngle = sweepAngle(r) * (a.dy - b.dy).sign;
          _endAngle = 0.0;
        } else {
          _beginAngle = math.pi + sweepAngle(r) * (b.dy - a.dy).sign;
          _endAngle = math.pi;
        }
      } else {
        final r = distanceFromAtoB * distanceFromAtoB / (c - b).distance / 2.0;
        _radius = r;
        _arcCenter = Offset(a.dx, a.dy + (b.dy - a.dy).sign * r);
        if (a.dy < b.dy) {
          _beginAngle = -math.pi / 2.0;
          _endAngle = _beginAngle! + sweepAngle(r) * (b.dx - a.dx).sign;
        } else {
          _beginAngle = math.pi / 2.0;
          _endAngle = _beginAngle! + sweepAngle(r) * (a.dx - b.dx).sign;
        }
      }
    } else {
      _arcCenter = null;
      _radius = null;
      _beginAngle = null;
      _endAngle = null;
    }
    _dirty = false;
  }

  @override
  Rect? lerp(double t) {
    final a = begin;
    final b = end;
    if (a == null || b == null) return Rect.lerp(a, b, t);
    if (_dirty) _initialize();
    if (t == 0.0) return a;
    if (t == 1.0) return b;
    final Offset center;
    if (_beginAngle == null || _endAngle == null) {
      center = Offset.lerp(a.center, b.center, t)!;
    } else {
      final angle = _beginAngle! + (_endAngle! - _beginAngle!) * t;
      center =
          _arcCenter! +
          Offset(math.cos(angle) * _radius!, math.sin(angle) * _radius!);
    }
    return Rect.fromCenter(
      center: center,
      width: a.width + (b.width - a.width) * t,
      height: a.height + (b.height - a.height) * t,
    );
  }
}
