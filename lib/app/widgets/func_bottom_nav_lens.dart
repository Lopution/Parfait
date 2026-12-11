import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Paints a single row of bottom-bar destinations in two optical passes while
/// the user actively scrubs the sliding lens across tabs:
/// - **Outside [lensRect]**: the neutral resting icons/labels at `1.0x`.
/// - **Inside [lensRect]**: the exact region covered by the sliding stadium
///   pill, tinted live in [activeColor] (`BlendMode.srcIn`) at `1.0x`.
///
/// Keeping both passes at `1.0x` avoids continuous fractional CJK glyph scaling
/// that would otherwise thrash Impeller's glyph atlas every frame.
class DockLensComposite extends SingleChildRenderObjectWidget {
  const DockLensComposite({
    super.key,
    required this.showLens,
    required this.lensRect,
    required this.activeColor,
    required super.child,
  });

  final bool showLens;
  final Rect lensRect;
  final Color activeColor;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderDockLensComposite(showLens, lensRect, activeColor);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderDockLensComposite).update(
        showLens,
        lensRect,
        activeColor,
      );
}

class _RenderDockLensComposite extends RenderProxyBox {
  _RenderDockLensComposite(this._showLens, this._lensRect, this._activeColor);

  final _outsideClip = LayerHandle<ClipPathLayer>();
  final _insideClip = LayerHandle<ClipRRectLayer>();
  final _tint = LayerHandle<ColorFilterLayer>();

  Size? _cachedSize;
  Rect? _cachedLens, _cachedOuterBounds;
  RRect? _cachedLensRRect;
  Path? _cachedOutsidePath;
  bool _showLens;
  Rect _lensRect;
  Color _activeColor;

  void update(bool showLens, Rect lensRect, Color activeColor) {
    final compositingChanged = showLens != _showLens;
    if (!compositingChanged &&
        lensRect == _lensRect &&
        activeColor == _activeColor) {
      return;
    }
    _showLens = showLens;
    _lensRect = lensRect;
    _activeColor = activeColor;
    if (compositingChanged) markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _showLens;

  void _clearLayers() {
    _outsideClip.layer = null;
    _insideClip.layer = null;
    _tint.layer = null;
  }

  @override
  void dispose() {
    _clearLayers();
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final lens = _lensRect;
    if (!_showLens || size.isEmpty || lens.width <= 0 || lens.height <= 0) {
      _clearLayers();
      super.paint(context, offset);
      return;
    }
    if (_cachedSize != size || _cachedLens != lens) {
      _cachedSize = size;
      _cachedLens = lens;
      final lensRRect = RRect.fromRectXY(
        lens,
        lens.height / 2,
        lens.height / 2,
      );
      final outer = Rect.fromLTWH(
        -size.width,
        -size.height,
        size.width * 3,
        size.height * 3,
      );
      _cachedLensRRect = lensRRect;
      _cachedOuterBounds = outer;
      _cachedOutsidePath = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(outer)
        ..addRRect(lensRRect);
    }
    _outsideClip.layer = context.pushClipPath(
      true,
      offset,
      _cachedOuterBounds!,
      _cachedOutsidePath!,
      super.paint,
      oldLayer: _outsideClip.layer,
    );
    final filter = ColorFilter.mode(_activeColor, BlendMode.srcIn);
    _insideClip.layer = context.pushClipRRect(
      true,
      offset,
      lens,
      _cachedLensRRect!,
      (ctx, off) => _tint.layer = ctx.pushColorFilter(
        Offset.zero,
        filter,
        (ctx2, _) => super.paint(ctx2, off),
        oldLayer: _tint.layer,
      ),
      oldLayer: _insideClip.layer,
    );
  }
}
