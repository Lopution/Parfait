import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../theme/parfait_theme_data.dart';
import 'liquid_glass_pane.dart';

export 'liquid_glass_pane.dart'
    show
        LiquidGlassPaneLayer,
        LiquidGlassProgram,
        LiquidGlassSurfaceGroup,
        LiquidGlassSurfaceGroupLayer;

/// Shared host capturing downscaled local backdrop textures for descendant
/// [LiquidGlassPaneLayer]s without creating any engine `BackdropFilterLayer`.
///
/// Keeps a stable [BackdropGroup] wrapper so ambient host detection in
/// `ParfaitScaffold` and existing key-stability invariants remain intact at
/// zero GPU cost.
class LiquidGlassHost extends StatefulWidget {
  const LiquidGlassHost({
    super.key,
    this.backdropBaseColor,
    required this.child,
  });

  /// Opaque base color painted underneath replayed child layers during local
  /// backdrop capture (for scaffolds whose page fill sits above the host).
  final Color? backdropBaseColor;
  final Widget child;

  @override
  State<LiquidGlassHost> createState() => _LiquidGlassHostState();
}

class _LiquidGlassHostState extends State<LiquidGlassHost> {
  final _backdropKey = BackdropKey();

  @override
  Widget build(BuildContext context) {
    final baseColor =
        widget.backdropBaseColor ??
        ParfaitTheme.maybeOf(context)?.colors.surfaces.pageGallery ??
        const Color(0xFFFFFFFF);
    return BackdropGroup(
      backdropKey: _backdropKey,
      child: _LiquidGlassHostBox(
        backdropBaseColor: baseColor,
        child: widget.child,
      ),
    );
  }
}

class _LiquidGlassHostBox extends SingleChildRenderObjectWidget {
  const _LiquidGlassHostBox({
    required this.backdropBaseColor,
    required super.child,
  });

  final Color backdropBaseColor;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLiquidGlassHost(backdropBaseColor);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderLiquidGlassHost renderObject,
  ) {
    renderObject.backdropBaseColor = backdropBaseColor;
  }
}

class _RenderLiquidGlassHost extends RenderProxyBox {
  _RenderLiquidGlassHost(this._backdropBaseColor);

  Color _backdropBaseColor;
  set backdropBaseColor(Color value) {
    if (_backdropBaseColor == value) return;
    _backdropBaseColor = value;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) {
      layer = null;
      return;
    }
    assert(needsCompositing);
    final hostLayer = layer is _LiquidGlassHostLayer
        ? layer! as _LiquidGlassHostLayer
        : _LiquidGlassHostLayer();
    hostLayer.backdropBaseColor = _backdropBaseColor;
    layer = hostLayer;
    context.pushLayer(hostLayer, super.paint, offset);
  }
}

typedef _DiscoveredPane = ({
  LiquidGlassPaneLayer pane,
  Layer stopLayer,
  Matrix4 paneToHost,
});

typedef _PaneCapture = ({
  int captureId,
  int fingerprint,
  int outW,
  int outH,
  ui.Image image,
});

class _LiquidGlassHostLayer extends ContainerLayer {
  static const double _baseScale = 0.50;
  static const int _maxCapturePixels = 256 * 256;
  static const int _maxCaptureDim = 512;

  Color _backdropBaseColor = const Color(0xFFFFFFFF);
  set backdropBaseColor(Color value) {
    if (_backdropBaseColor == value) return;
    _backdropBaseColor = value;
    markNeedsAddToScene();
  }

  final Map<LiquidGlassPaneLayer, _PaneCapture> _captures =
      <LiquidGlassPaneLayer, _PaneCapture>{};
  int _captureSeq = 0;

  ui.Picture? _baseFillPicture;
  Color? _baseFillColor;
  ui.ImageFilter? _cachedBlurFilter;
  double _cachedBlurSigma = -1;

  ui.Picture _ensureBaseFillPicture(Color color) {
    if (_baseFillPicture != null && _baseFillColor == color) {
      return _baseFillPicture!;
    }
    _baseFillPicture?.dispose();
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(color, BlendMode.src);
    _baseFillPicture = recorder.endRecording();
    _baseFillColor = color;
    return _baseFillPicture!;
  }

  ui.ImageFilter _ensureBlurFilter(double sigma) {
    final quantized = (sigma * 4.0).round() / 4.0;
    if (_cachedBlurFilter != null && _cachedBlurSigma == quantized) {
      return _cachedBlurFilter!;
    }
    _cachedBlurSigma = quantized;
    _cachedBlurFilter = ui.ImageFilter.blur(
      sigmaX: quantized,
      sigmaY: quantized,
      tileMode: ui.TileMode.clamp,
    );
    return _cachedBlurFilter!;
  }

  @override
  void addToScene(ui.SceneBuilder builder) {
    final panes = <_DiscoveredPane>[];
    _discoverPanes(this, 0.0, 0.0, null, null, panes);

    if (panes.isEmpty) {
      _clearAllCaptures();
      addChildrenToScene(builder);
      return;
    }

    final livePanes = <LiquidGlassPaneLayer>{};
    for (final entry in panes) {
      livePanes.add(entry.pane);
      _updatePaneCapture(entry);
    }

    if (_captures.length > livePanes.length) {
      final stale = <LiquidGlassPaneLayer>[
        for (final key in _captures.keys)
          if (!livePanes.contains(key)) key,
      ];
      for (final key in stale) {
        _captures.remove(key)?.image.dispose();
      }
    }

    addChildrenToScene(builder);
  }

  void _discoverPanes(
    ContainerLayer container,
    double tx,
    double ty,
    Matrix4? matrix,
    LiquidGlassSurfaceGroupLayer? enclosingGroup,
    List<_DiscoveredPane> out,
  ) {
    for (
      var child = container.firstChild;
      child != null;
      child = child.nextSibling
    ) {
      if (child is _LiquidGlassHostLayer) continue;

      if (child is LiquidGlassPaneLayer) {
        out.add((
          pane: child,
          stopLayer: enclosingGroup ?? child,
          paneToHost: matrix != null
              ? matrix.clone()
              : Matrix4.translationValues(tx, ty, 0.0),
        ));
        // Glass panes are leaf chrome; do not recurse inside them.
        continue;
      }

      if (child is! ContainerLayer) continue;
      if (child is OpacityLayer && (child.alpha ?? 255) == 0) continue;

      final nextGroup = child is LiquidGlassSurfaceGroupLayer
          ? child
          : enclosingGroup;
      if (matrix == null) {
        final offset = _pureTranslationOffset(child);
        if (offset != null) {
          _discoverPanes(
            child,
            tx + offset.dx,
            ty + offset.dy,
            null,
            nextGroup,
            out,
          );
          continue;
        }
      }
      final childTransform = _layerLocalTransform(child);
      if (childTransform == null) {
        _discoverPanes(child, tx, ty, matrix, nextGroup, out);
      } else {
        final base = matrix != null
            ? matrix.clone()
            : Matrix4.translationValues(tx, ty, 0.0);
        base.multiply(childTransform);
        _discoverPanes(child, 0.0, 0.0, base, nextGroup, out);
      }
    }
  }

  void _updatePaneCapture(_DiscoveredPane discovered) {
    final pane = discovered.pane;
    if (pane.size.isEmpty) {
      pane.clearBackdrop();
      return;
    }

    final localRect = pane.offset & pane.size;
    final hostRect = MatrixUtils.transformRect(
      discovered.paneToHost,
      localRect,
    );
    if (!hostRect.isFinite || hostRect.isEmpty) {
      pane.clearBackdrop();
      return;
    }

    final margin = pane.blurSigma * 1.5 + pane.refractionDepth + 2.0;
    final captureRect = hostRect.inflate(margin);
    var scale = _baseScale;
    final projectedPixels =
        captureRect.width * scale * captureRect.height * scale;
    if (projectedPixels > _maxCapturePixels) {
      scale = math
          .sqrt(
            _maxCapturePixels /
                math.max(1.0, captureRect.width * captureRect.height),
          )
          .clamp(0.125, _baseScale);
    }

    final outW = (captureRect.width * scale).ceil().clamp(1, _maxCaptureDim);
    final outH = (captureRect.height * scale).ceil().clamp(1, _maxCaptureDim);
    final actualW = outW / scale;
    final actualH = outH / scale;

    final p0 = MatrixUtils.transformPoint(discovered.paneToHost, pane.offset);
    final pX =
        MatrixUtils.transformPoint(
          discovered.paneToHost,
          pane.offset + const Offset(1, 0),
        ) -
        p0;
    final pY =
        MatrixUtils.transformPoint(
          discovered.paneToHost,
          pane.offset + const Offset(0, 1),
        ) -
        p0;
    final uvOffset = Offset(
      (p0.dx - captureRect.left) / actualW,
      (p0.dy - captureRect.top) / actualH,
    );
    final uvScale = Offset(pX.dx / actualW, pY.dy / actualH);

    var fp = _mixHash(
      _backdropBaseColor.toARGB32(),
      (captureRect.left * 4).round(),
    );
    fp = _mixHash(fp, (captureRect.top * 4).round());
    fp = _mixHash(fp, outW);
    fp = _mixHash(fp, outH);
    fp = _mixHash(fp, (pane.blurSigma * 4).round());

    final hasher = _FingerprintState(fp);
    _walkBackdrop(
      this,
      discovered.stopLayer,
      captureRect,
      0.0,
      0.0,
      null,
      state: hasher,
    );

    final cached = _captures[pane];
    if (cached != null &&
        cached.fingerprint == hasher.hash &&
        cached.outW == outW &&
        cached.outH == outH) {
      pane.updateBackdrop(
        captureId: cached.captureId,
        image: cached.image,
        uvOffset: uvOffset,
        uvScale: uvScale,
      );
      return;
    }

    final captureBuilder = ui.SceneBuilder();
    captureBuilder.pushClipRect(
      Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble()),
      clipBehavior: Clip.hardEdge,
    );
    final scaledSigma = pane.blurSigma * scale;
    final hasBlur = scaledSigma > 0.1;
    if (hasBlur) {
      captureBuilder.pushImageFilter(_ensureBlurFilter(scaledSigma));
    }
    captureBuilder.addPicture(
      Offset.zero,
      _ensureBaseFillPicture(_backdropBaseColor),
    );
    final captureMatrix = Matrix4.diagonal3Values(scale, scale, 1.0)
      ..translateByDouble(-captureRect.left, -captureRect.top, 0.0, 1.0);
    captureBuilder.pushTransform(captureMatrix.storage);

    _walkBackdrop(
      this,
      discovered.stopLayer,
      captureRect,
      0.0,
      0.0,
      null,
      builder: captureBuilder,
    );

    captureBuilder.pop(); // captureMatrix
    if (hasBlur) captureBuilder.pop();
    captureBuilder.pop(); // clipRect

    final scene = captureBuilder.build();
    final ui.Image capturedImage;
    try {
      capturedImage = scene.toImageSync(outW, outH);
    } finally {
      scene.dispose();
    }

    cached?.image.dispose();
    final nextId = ++_captureSeq;
    _captures[pane] = (
      captureId: nextId,
      fingerprint: hasher.hash,
      outW: outW,
      outH: outH,
      image: capturedImage,
    );
    pane.updateBackdrop(
      captureId: nextId,
      image: capturedImage,
      uvOffset: uvOffset,
      uvScale: uvScale,
    );
  }

  static bool _rectOverlaps(
    Rect rect,
    double tx,
    double ty,
    Matrix4? matrix,
    Rect target,
  ) {
    if (matrix == null) {
      return rect.left + tx < target.right &&
          rect.right + tx > target.left &&
          rect.top + ty < target.bottom &&
          rect.bottom + ty > target.top;
    }
    return MatrixUtils.transformRect(matrix, rect).overlaps(target);
  }

  static Offset? _pureTranslationOffset(ContainerLayer layer) {
    if (layer is TransformLayer || layer is FollowerLayer) return null;
    if (layer is OffsetLayer) return layer.offset;
    if (layer is LeaderLayer) return layer.offset;
    return Offset.zero;
  }

  /// Traverses layers strictly before [stopLayer] whose bounds intersect
  /// [captureRect]. Either mixes content hashes into [state] or replays them
  /// directly onto [builder] without calling `Layer.addToScene` (preserving
  /// retained `_engineLayer` state). Returns `true` once [stopLayer] is hit.
  bool _walkBackdrop(
    ContainerLayer container,
    Layer stopLayer,
    Rect captureRect,
    double tx,
    double ty,
    Matrix4? matrix, {
    _FingerprintState? state,
    ui.SceneBuilder? builder,
  }) {
    for (
      var child = container.firstChild;
      child != null;
      child = child.nextSibling
    ) {
      if (identical(child, stopLayer)) return true;
      if (child is LiquidGlassPaneLayer) continue;

      if (child is PictureLayer) {
        final picture = child.picture;
        if (picture == null) continue;
        final bounds = child.canvasBounds;
        if (bounds.isFinite &&
            !bounds.isEmpty &&
            !_rectOverlaps(bounds, tx, ty, matrix, captureRect)) {
          continue;
        }
        if (state != null) state.mix(identityHashCode(picture));
        if (builder != null) {
          builder.addPicture(
            Offset.zero,
            picture,
            isComplexHint: child.isComplexHint,
            willChangeHint: child.willChangeHint,
          );
        }
        continue;
      }

      if (child is TextureLayer) {
        if (!_rectOverlaps(child.rect, tx, ty, matrix, captureRect)) continue;
        if (state != null) {
          state.mix(child.textureId);
          state.mix(child.rect.hashCode);
        }
        if (builder != null) {
          builder.addTexture(
            child.textureId,
            offset: child.rect.topLeft,
            width: child.rect.width,
            height: child.rect.height,
            freeze: child.freeze,
            filterQuality: child.filterQuality,
          );
        }
        continue;
      }

      if (child is! ContainerLayer) continue;
      if (child is OpacityLayer && (child.alpha ?? 255) == 0) continue;
      if (child is FollowerLayer &&
          child.link.leader == null &&
          !(child.showWhenUnlinked ?? true)) {
        continue;
      }

      final clipBounds = _describeClipBounds(child);
      if (clipBounds != null &&
          (clipBounds.isEmpty ||
              !_rectOverlaps(clipBounds, tx, ty, matrix, captureRect))) {
        if (_containsLayer(child, stopLayer)) return true;
        continue;
      }

      if (state != null) _mixLayerState(child, state);
      final pushed = builder != null && _pushReplayLayer(child, builder);
      final bool stopped;
      if (matrix == null) {
        final offset = _pureTranslationOffset(child);
        if (offset != null) {
          stopped = _walkBackdrop(
            child,
            stopLayer,
            captureRect,
            tx + offset.dx,
            ty + offset.dy,
            null,
            state: state,
            builder: builder,
          );
        } else {
          final localTransform = _layerLocalTransform(child);
          final nextMatrix = localTransform == null
              ? null
              : (Matrix4.translationValues(tx, ty, 0.0)
                  ..multiply(localTransform));
          stopped = _walkBackdrop(
            child,
            stopLayer,
            captureRect,
            nextMatrix == null ? tx : 0.0,
            nextMatrix == null ? ty : 0.0,
            nextMatrix,
            state: state,
            builder: builder,
          );
        }
      } else {
        final localTransform = _layerLocalTransform(child);
        final nextMatrix = localTransform == null
            ? matrix
            : (matrix.clone()..multiply(localTransform));
        stopped = _walkBackdrop(
          child,
          stopLayer,
          captureRect,
          0.0,
          0.0,
          nextMatrix,
          state: state,
          builder: builder,
        );
      }
      if (pushed) builder.pop();
      if (stopped) return true;
    }
    return false;
  }

  static bool _pushReplayLayer(ContainerLayer layer, ui.SceneBuilder builder) {
    switch (layer) {
      case TransformLayer():
        final m = _layerLocalTransform(layer);
        if (m == null) return false;
        builder.pushTransform(m.storage);
        return true;
      case OpacityLayer(:final alpha, :final offset):
        if ((alpha ?? 255) < 255) {
          builder.pushOpacity(alpha!, offset: offset);
          return true;
        }
        if (offset != Offset.zero) {
          builder.pushOffset(offset.dx, offset.dy);
          return true;
        }
        return false;
      case ImageFilterLayer(:final imageFilter?, :final offset):
        builder.pushImageFilter(imageFilter, offset: offset);
        return true;
      case OffsetLayer(:final offset) when offset != Offset.zero:
        builder.pushOffset(offset.dx, offset.dy);
        return true;
      case ClipRectLayer(:final clipRect?, :final clipBehavior):
        builder.pushClipRect(clipRect, clipBehavior: clipBehavior);
        return true;
      case ClipRRectLayer(:final clipRRect?, :final clipBehavior):
        builder.pushClipRRect(clipRRect, clipBehavior: clipBehavior);
        return true;
      case ClipRSuperellipseLayer(
        :final clipRSuperellipse?,
        :final clipBehavior,
      ):
        builder.pushClipRSuperellipse(
          clipRSuperellipse,
          clipBehavior: clipBehavior,
        );
        return true;
      case ClipPathLayer(:final clipPath?, :final clipBehavior):
        builder.pushClipPath(clipPath, clipBehavior: clipBehavior);
        return true;
      case ColorFilterLayer(:final colorFilter?):
        builder.pushColorFilter(colorFilter);
        return true;
      case ShaderMaskLayer(:final shader?, :final maskRect?, :final blendMode?):
        builder.pushShaderMask(shader, maskRect, blendMode);
        return true;
      case LeaderLayer(:final offset) when offset != Offset.zero:
        builder.pushOffset(offset.dx, offset.dy);
        return true;
      case FollowerLayer():
        final m = _layerLocalTransform(layer);
        if (m == null) return false;
        builder.pushTransform(m.storage);
        return true;
      default:
        return false;
    }
  }

  static Matrix4? _layerLocalTransform(ContainerLayer layer) => switch (layer) {
    TransformLayer(:final transform?, :final offset) =>
      offset == Offset.zero
          ? transform
          : (Matrix4.translationValues(offset.dx, offset.dy, 0.0)
              ..multiply(transform)),
    OffsetLayer(:final offset) when offset != Offset.zero =>
      Matrix4.translationValues(offset.dx, offset.dy, 0.0),
    LeaderLayer(:final offset) when offset != Offset.zero =>
      Matrix4.translationValues(offset.dx, offset.dy, 0.0),
    FollowerLayer() =>
      layer.getLastTransform() ??
          ((layer.unlinkedOffset ?? Offset.zero) == Offset.zero
              ? null
              : Matrix4.translationValues(
                  layer.unlinkedOffset!.dx,
                  layer.unlinkedOffset!.dy,
                  0.0,
                )),
    _ => null,
  };

  static Rect? _describeClipBounds(ContainerLayer layer) => switch (layer) {
    ClipRectLayer(:final clipRect) => clipRect,
    ClipRRectLayer(:final clipRRect) => clipRRect?.outerRect,
    ClipRSuperellipseLayer(:final clipRSuperellipse) =>
      clipRSuperellipse?.outerRect,
    ClipPathLayer(:final clipPath) => clipPath?.getBounds(),
    _ => null,
  };

  static bool _containsLayer(ContainerLayer root, Layer target) {
    for (
      var child = root.firstChild;
      child != null;
      child = child.nextSibling
    ) {
      if (identical(child, target)) return true;
      if (child is ContainerLayer && _containsLayer(child, target)) return true;
    }
    return false;
  }

  static void _mixLayerState(ContainerLayer layer, _FingerprintState state) {
    switch (layer) {
      case TransformLayer(:final offset, :final transform):
        state
          ..mix((offset.dx * 8).round())
          ..mix((offset.dy * 8).round());
        final s = transform?.storage;
        if (s != null) {
          state
            ..mix((s[0] * 1024).round())
            ..mix((s[1] * 1024).round())
            ..mix((s[4] * 1024).round())
            ..mix((s[5] * 1024).round())
            ..mix((s[12] * 8).round())
            ..mix((s[13] * 8).round());
        }
      case OpacityLayer(:final alpha, :final offset):
        state
          ..mix(alpha ?? 255)
          ..mix((offset.dx * 8).round())
          ..mix((offset.dy * 8).round());
      case ImageFilterLayer(:final imageFilter, :final offset):
        state
          ..mix(imageFilter.hashCode)
          ..mix((offset.dx * 8).round())
          ..mix((offset.dy * 8).round());
      case OffsetLayer(:final offset):
        state
          ..mix((offset.dx * 8).round())
          ..mix((offset.dy * 8).round());
      case ClipRectLayer(:final clipRect):
        state.mix(clipRect.hashCode);
      case ClipRRectLayer(:final clipRRect):
        state.mix(clipRRect.hashCode);
      case ClipRSuperellipseLayer(:final clipRSuperellipse):
        state.mix(clipRSuperellipse.hashCode);
      case ColorFilterLayer(:final colorFilter):
        state.mix(colorFilter.hashCode);
      default:
        break;
    }
  }

  static int _mixHash(int hash, int value) =>
      ((hash ^ value) * 0x01000193) & 0x7FFFFFFF;

  void _clearAllCaptures() {
    if (_captures.isEmpty) return;
    for (final capture in _captures.values) {
      capture.image.dispose();
    }
    _captures.clear();
  }

  @override
  void dispose() {
    _clearAllCaptures();
    _baseFillPicture?.dispose();
    _baseFillPicture = null;
    _baseFillColor = null;
    _cachedBlurFilter = null;
    super.dispose();
  }
}

final class _FingerprintState {
  _FingerprintState(this.hash);
  int hash;

  void mix(int value) {
    hash = ((hash ^ value) * 0x01000193) & 0x7FFFFFFF;
  }
}
