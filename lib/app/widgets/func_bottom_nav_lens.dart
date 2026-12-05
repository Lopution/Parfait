import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Paints a single row of bottom-bar destinations in two optical passes:
/// - **Outside [lensRect]**: the neutral resting icons/labels at `1.0x`.
/// - **Inside [lensRect]**: the exact region covered by the sliding stadium
///   pill, tinted live in [activeColor] (`BlendMode.srcIn`) and optically
///   magnified around the lens center as [lift] rises (`1.0x -> 1.16x`).
///
/// Because both passes paint the same child `RenderObject`, the widget tree and
/// semantics tree stay single-copy (zero duplicate text/tab nodes) while every
/// pixel crossing the lens edge changes color and scale in real time.
class DockLensComposite extends SingleChildRenderObjectWidget {
  const DockLensComposite({
    super.key,
    required this.showLens,
    required this.lensRect,
    required this.lift,
    required this.activeColor,
    required super.child,
  });

  final bool showLens;
  final Rect lensRect;
  final double lift;
  final Color activeColor;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderDockLensComposite(
        showLens: showLens,
        lensRect: lensRect,
        lift: lift,
        activeColor: activeColor,
      );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderDockLensComposite)
      ..showLens = showLens
      ..lensRect = lensRect
      ..lift = lift
      ..activeColor = activeColor;
  }
}

class _RenderDockLensComposite extends RenderProxyBox {
  _RenderDockLensComposite({
    required bool showLens,
    required Rect lensRect,
    required double lift,
    required Color activeColor,
  }) : _showLens = showLens,
       _lensRect = lensRect,
       _lift = lift,
       _activeColor = activeColor;

  static const double _maxMagnification = 0.16;

  final _outsideClip = LayerHandle<ClipPathLayer>();
  final _insideClip = LayerHandle<ClipRRectLayer>();
  final _magnify = LayerHandle<TransformLayer>();
  final _tint = LayerHandle<ColorFilterLayer>();

  Size? _cachedSize;
  Rect? _cachedLens;
  Rect? _cachedOuterBounds;
  RRect? _cachedLensRRect;
  Path? _cachedOutsidePath;

  bool _showLens;
  set showLens(bool value) {
    if (value == _showLens) return;
    _showLens = value;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  Rect _lensRect;
  set lensRect(Rect value) {
    if (value == _lensRect) return;
    _lensRect = value;
    markNeedsPaint();
  }

  double _lift;
  set lift(double value) {
    if (value == _lift) return;
    _lift = value;
    markNeedsPaint();
  }

  Color _activeColor;
  set activeColor(Color value) {
    if (value == _activeColor) return;
    _activeColor = value;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _showLens;

  void _clearLayers() {
    _outsideClip.layer = null;
    _insideClip.layer = null;
    _magnify.layer = null;
    _tint.layer = null;
  }

  @override
  void dispose() {
    _clearLayers();
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_showLens ||
        size.isEmpty ||
        _lensRect.width <= 0 ||
        _lensRect.height <= 0) {
      _clearLayers();
      super.paint(context, offset);
      return;
    }

    final lens = _lensRect;
    if (_cachedSize != size || _cachedLens != lens) {
      _cachedSize = size;
      _cachedLens = lens;
      final radius = lens.height / 2;
      final lensRRect = RRect.fromRectXY(lens, radius, radius);
      // Inflated outer bounds keep overdragged or lifted edges unclipped.
      final outerBounds = Rect.fromLTWH(
        -size.width,
        -size.height,
        size.width * 3,
        size.height * 3,
      );
      _cachedLensRRect = lensRRect;
      _cachedOuterBounds = outerBounds;
      _cachedOutsidePath = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(outerBounds)
        ..addRRect(lensRRect);
    }
    final outerBounds = _cachedOuterBounds!;
    final lensRRect = _cachedLensRRect!;
    final outsidePath = _cachedOutsidePath!;

    _outsideClip.layer = context.pushClipPath(
      true,
      offset,
      outerBounds,
      outsidePath,
      (ctx, off) => super.paint(ctx, off),
      oldLayer: _outsideClip.layer,
    );

    final zoom = 1.0 + _maxMagnification * _lift.clamp(0.0, 1.0);
    final filter = ColorFilter.mode(_activeColor, BlendMode.srcIn);

    _insideClip.layer = context.pushClipRRect(true, offset, lens, lensRRect, (
      ctx,
      off,
    ) {
      if (zoom <= 1.0) {
        _magnify.layer = null;
        _tint.layer = ctx.pushColorFilter(
          Offset.zero,
          filter,
          (ctx2, _) => super.paint(ctx2, off),
          oldLayer: _tint.layer,
        );
        return;
      }
      final cx = off.dx + lens.center.dx;
      final cy = off.dy + lens.center.dy;
      final matrix = Matrix4.identity()
        ..translateByDouble(cx, cy, 0, 1)
        ..scaleByDouble(zoom, zoom, 1, 1)
        ..translateByDouble(-cx, -cy, 0, 1);
      _magnify.layer = ctx.pushTransform(true, Offset.zero, matrix, (ctx2, _) {
        _tint.layer = ctx2.pushColorFilter(
          Offset.zero,
          filter,
          (ctx3, _) => super.paint(ctx3, off),
          oldLayer: _tint.layer,
        );
      }, oldLayer: _magnify.layer);
    }, oldLayer: _insideClip.layer);
  }
}
