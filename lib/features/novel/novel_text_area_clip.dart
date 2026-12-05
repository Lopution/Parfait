import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart'
    show ClipRectLayer, LayerHandle, PipelineOwner, RenderProxyBox;
import 'package:flutter/widgets.dart';

import '../../app/theme/func_semantic_tokens.dart';

/// Paints [child] only between the page's top and bottom safe margins, fading
/// lines smoothly across [fadeHeight] once scrolling begins so glyphs never
/// slice into raw half-lines or spill under the status bar and progress hint.
///
/// Uses solid-background edge gradient overlays instead of a full-screen
/// `ShaderMaskLayer` (`saveLayer`) and skips repaints mid-document once both
/// edge fades reach steady state. Touches still land anywhere, so a drag can
/// start in a margin.
class NovelTextAreaClip extends SingleChildRenderObjectWidget {
  const NovelTextAreaClip({
    super.key,
    required this.bottomInset,
    required this.fadeColor,
    required super.child,
    this.cleanBottom,
    this.controller,
  });

  static const double topSafe = FuncSpacing.xs;
  static const double fadeHeight = FuncSpacing.lg;

  final double bottomInset;
  final Color fadeColor;
  final double? cleanBottom;
  final ScrollController? controller;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderNovelTextAreaClip(
        bottomInset: bottomInset,
        fadeColor: fadeColor,
        cleanBottom: cleanBottom,
        controller: controller,
      );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderNovelTextAreaClip)
      ..bottomInset = bottomInset
      ..fadeColor = fadeColor
      ..cleanBottom = cleanBottom
      ..controller = controller;
  }
}

class _RenderNovelTextAreaClip extends RenderProxyBox {
  _RenderNovelTextAreaClip({
    required double bottomInset,
    required Color fadeColor,
    required double? cleanBottom,
    required ScrollController? controller,
  }) : _bottomInset = bottomInset,
       _fadeColor = fadeColor,
       _cleanBottom = cleanBottom,
       _controller = controller;

  double _bottomInset;
  set bottomInset(double value) {
    if (value == _bottomInset) return;
    _bottomInset = value;
    markNeedsPaint();
  }

  Color _fadeColor;
  set fadeColor(Color value) {
    if (value == _fadeColor) return;
    _fadeColor = value;
    markNeedsPaint();
  }

  double? _cleanBottom;
  set cleanBottom(double? value) {
    if (value == _cleanBottom) return;
    _cleanBottom = value;
    markNeedsPaint();
  }

  ScrollController? _controller;
  set controller(ScrollController? value) {
    if (identical(value, _controller)) return;
    if (attached) _controller?.removeListener(_onScroll);
    _controller = value;
    if (attached) _controller?.addListener(_onScroll);
    markNeedsPaint();
  }

  final _clip = LayerHandle<ClipRectLayer>();
  final _fadePaint = Paint();
  (double, double, bool)? _lastScrollState;

  (double, double, bool) _currentScrollState() {
    var pixels = 0.0;
    var extentAfter = double.infinity;
    final pos = _controller != null && _controller!.hasClients
        ? _controller!.position
        : null;
    if (pos != null) {
      if (pos.hasPixels) pixels = math.max(0.0, pos.pixels);
      if (pos.hasContentDimensions) {
        extentAfter = math.max(0.0, pos.extentAfter);
      }
    }
    const fade = NovelTextAreaClip.fadeHeight;
    return (
      (pixels / fade).clamp(0.0, 1.0),
      extentAfter.isFinite ? (extentAfter / fade).clamp(0.0, 1.0) : 1.0,
      pixels > 0,
    );
  }

  void _onScroll() {
    final next = _currentScrollState();
    if (next == _lastScrollState) return;
    _lastScrollState = next;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _controller?.addListener(_onScroll);
  }

  @override
  void detach() {
    _controller?.removeListener(_onScroll);
    super.detach();
  }

  void _paintFade(Canvas canvas, Rect rect, Color start, Color end) {
    _fadePaint.shader = ui.Gradient.linear(rect.topLeft, rect.bottomLeft, [
      start,
      end,
    ]);
    canvas.drawRect(rect, _fadePaint);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null || size.isEmpty) {
      _clip.layer = null;
      return;
    }
    final (scrollIn, scrollRemain, scrolled) = _lastScrollState =
        _currentScrollState();
    final topEdge = (scrolled ? NovelTextAreaClip.topSafe : 0.0).clamp(
      0.0,
      size.height,
    );
    final maxBottom = (size.height - _bottomInset).clamp(topEdge, size.height);
    final cleanBottom = _cleanBottom?.clamp(topEdge, maxBottom) ?? maxBottom;
    final bottomEdge = ui.lerpDouble(cleanBottom, maxBottom, scrollIn)!;
    final visibleHeight = bottomEdge - topEdge;
    if (visibleHeight <= 0) {
      _clip.layer = null;
      return;
    }
    final maxFade = visibleHeight / 2;
    final topFade = (NovelTextAreaClip.fadeHeight * scrollIn).clamp(
      0.0,
      maxFade,
    );
    final bottomFade = (NovelTextAreaClip.fadeHeight * scrollIn * scrollRemain)
        .clamp(0.0, maxFade);
    final clipRect = Rect.fromLTRB(0, topEdge, size.width, bottomEdge);
    final clear = _fadeColor.withValues(alpha: 0.0);
    _clip.layer = context.pushClipRect(needsCompositing, offset, clipRect, (
      ctx,
      inner,
    ) {
      ctx.paintChild(child, inner);
      if (topFade > 0.5) {
        _paintFade(
          ctx.canvas,
          Rect.fromLTWH(inner.dx, inner.dy + topEdge, size.width, topFade),
          _fadeColor,
          clear,
        );
      }
      if (bottomFade > 0.5) {
        _paintFade(
          ctx.canvas,
          Rect.fromLTWH(
            inner.dx,
            inner.dy + bottomEdge - bottomFade,
            size.width,
            bottomFade,
          ),
          clear,
          _fadeColor,
        );
      }
    }, oldLayer: _clip.layer);
  }

  @override
  void dispose() {
    _clip.layer = null;
    super.dispose();
  }
}
