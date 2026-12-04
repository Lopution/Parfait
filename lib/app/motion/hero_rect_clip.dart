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
    if (localClip.isEmpty) return;
    context.pushClipRect(
      needsCompositing,
      offset,
      localClip,
      super.paint,
      clipBehavior: Clip.hardEdge,
    );
  }
}

/// Center-arc [RectTween] keeping width and height scaling synchronized while
/// the rect center rides a smooth quadratic arc (`0` `material_ui`).
class ParfaitRectCenterArcTween extends RectTween {
  ParfaitRectCenterArcTween({super.begin, super.end});

  @override
  Rect? lerp(double t) {
    final a = begin;
    final b = end;
    if (a == null || b == null) return Rect.lerp(a, b, t);
    final p0 = a.center;
    final p2 = b.center;
    final delta = p2 - p0;
    final control = delta.dx.abs() > delta.dy.abs()
        ? Offset(p2.dx, p0.dy)
        : Offset(p0.dx, p2.dy);
    final u = 1.0 - t;
    final center = Offset(
      u * u * p0.dx + 2 * u * t * control.dx + t * t * p2.dx,
      u * u * p0.dy + 2 * u * t * control.dy + t * t * p2.dy,
    );
    return Rect.fromCenter(
      center: center,
      width: a.width + (b.width - a.width) * t,
      height: a.height + (b.height - a.height) * t,
    );
  }
}
