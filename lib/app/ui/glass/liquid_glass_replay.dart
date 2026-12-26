import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

import 'liquid_glass_layers.dart';
import 'liquid_glass_style.dart';

const double _overflow = 64;
const _transparent = Color(0x00000000);

/// Returns true when [outer] completely contains [inner].
bool glassRectEncloses(Rect outer, Rect inner) =>
    outer.left <= inner.left &&
    outer.top <= inner.top &&
    outer.right >= inner.right &&
    outer.bottom >= inner.bottom;

/// Per-pane capture record shared between `LiquidGlassHostLayer` and
/// [LiquidGlassReplay].
class GlassCaptureEntry {
  GlassCaptureEntry(
    this.pane,
    this.style,
    this.toHost,
    this.toRoot,
    this.host,
    this.root,
    this.rootToHost,
    this.group,
  ) : hazed = false;

  GlassCaptureEntry.hazeOf(GlassCaptureEntry owner)
    : pane = owner.pane,
      style = owner.style,
      toHost = owner.toHost,
      toRoot = owner.toRoot,
      host = owner.host,
      root = owner.root,
      rootToHost = owner.rootToHost,
      group = owner.group,
      _ancestors = owner._ancestors,
      hazed = true;

  final LiquidGlassLayer pane;
  final LiquidGlassStyle style;
  final Matrix4 toHost;
  final Matrix4 toRoot;
  final ContainerLayer host;

  /// Enclosing host, local capture boundary, or nearest offscreen layer.
  final ContainerLayer root;
  final Matrix4 rootToHost;
  final Object? group;
  final bool hazed;

  Set<ContainerLayer>? _ancestors;

  bool get usesLocalRoot => root is LiquidGlassBoundaryLayer;

  /// Transform from pane-local coordinates into the capture space (`toRoot`
  /// inside a [LiquidGlassBoundaryLayer], `toHost` otherwise).
  Matrix4 get captureTransform => usesLocalRoot ? toRoot : toHost;

  bool hasAncestor(ContainerLayer layer) {
    final cached = _ancestors;
    if (cached != null) return cached.contains(layer);
    final set = <ContainerLayer>{};
    for (Layer? p = pane.parent; p != null; p = p.parent) {
      if (p is ContainerLayer) set.add(p);
      if (identical(p, host)) break;
    }
    _ancestors = set;
    return set.contains(layer);
  }

  late final Rect device = MatrixUtils.transformRect(toHost, pane.rect);

  Rect reach = Rect.zero;
  Rect slot = Rect.zero;
  double texelsPerDp = 1;
  double heldFrost = 0;
  double blurSigma = 0;
  Size texels = Size.zero;
  Rect place = Rect.zero;
  int level = 0;
  ui.Image? atlas;
  GlassCaptureEntry? haze;
  Color veil = _transparent;
  List<GlassReplayOp>? replayOps;
}

/// Recorded canvas operation captured during pass 1 of [LiquidGlassReplay] so
/// cache misses paint directly without re-walking the layer tree.
sealed class GlassReplayOp {
  const GlassReplayOp();
}

final class _VeilOp extends GlassReplayOp {
  const _VeilOp(this.color);
  final Color color;
}

final class _TransformOp extends GlassReplayOp {
  const _TransformOp(this.storage);
  final Float64List storage;
}

final class _SaveLayerOp extends GlassReplayOp {
  const _SaveLayerOp(this.paint);
  final Paint paint;
}

final class _ClipRectOp extends GlassReplayOp {
  const _ClipRectOp(this.rect, this.antiAlias);
  final Rect rect;
  final bool antiAlias;
}

final class _ClipRSuperellipseOp extends GlassReplayOp {
  const _ClipRSuperellipseOp(this.shape, this.antiAlias);
  final RSuperellipse shape;
  final bool antiAlias;
}

final class _ClipPathOp extends GlassReplayOp {
  const _ClipPathOp(this.path, this.antiAlias);
  final Path path;
  final bool antiAlias;
}

final class _PictureOp extends GlassReplayOp {
  const _PictureOp(this.picture, this.shift);
  final ui.Picture picture;
  final Offset shift;
}

final class _ShaderMaskOp extends GlassReplayOp {
  const _ShaderMaskOp(this.shader, this.rect, this.blendMode);
  final Shader shader;
  final Rect rect;
  final BlendMode blendMode;
}

final class _RestoreOp extends GlassReplayOp {
  const _RestoreOp(this.count);
  final int count;
}

/// Executes recorded [ops] from pass 1 of [LiquidGlassReplay] onto [canvas].
void replayGlassOps(Canvas canvas, List<GlassReplayOp> ops) {
  for (final op in ops) {
    switch (op) {
      case _VeilOp(:final color):
        canvas.drawPaint(Paint()..color = color);
      case _TransformOp(:final storage):
        canvas
          ..save()
          ..transform(storage);
      case _SaveLayerOp(:final paint):
        canvas.saveLayer(null, paint);
      case _ClipRectOp(:final rect, :final antiAlias):
        canvas
          ..save()
          ..clipRect(rect, doAntiAlias: antiAlias);
      case _ClipRSuperellipseOp(:final shape, :final antiAlias):
        canvas
          ..save()
          ..clipRSuperellipse(shape, doAntiAlias: antiAlias);
      case _ClipPathOp(:final path, :final antiAlias):
        canvas
          ..save()
          ..clipPath(path, doAntiAlias: antiAlias);
      case _PictureOp(:final picture, :final shift):
        if (shift == Offset.zero) {
          canvas.drawPicture(picture);
        } else {
          canvas
            ..save()
            ..translate(shift.dx, shift.dy)
            ..drawPicture(picture)
            ..restore();
        }
      case _ShaderMaskOp(:final shader, :final rect, :final blendMode):
        canvas
          ..translate(rect.left, rect.top)
          ..drawRect(
            Offset.zero & rect.size,
            Paint()
              ..shader = shader
              ..blendMode = blendMode,
          );
      case _RestoreOp(:final count):
        for (var i = 0; i < count; i++) {
          canvas.restore();
        }
    }
  }
}

/// Local transform a [ContainerLayer] applies to its direct children.
Matrix4? glassLayerGeometry(ContainerLayer layer) {
  Matrix4? applied(Layer child) {
    final matrix = Matrix4.identity();
    layer.applyTransform(child, matrix);
    return matrix.isIdentity() ? null : matrix;
  }

  return switch (layer) {
    TransformLayer(:final transform?, :final offset) =>
      offset == Offset.zero
          ? (transform.isIdentity() ? null : transform)
          : (Matrix4.translationValues(offset.dx, offset.dy, 0)
              ..multiply(transform)),
    OffsetLayer(:final offset) || LeaderLayer(:final offset) =>
      offset == Offset.zero
          ? null
          : Matrix4.translationValues(offset.dx, offset.dy, 0),
    FollowerLayer(:final firstChild?) => applied(firstChild),
    _ => null,
  };
}

/// Composes [layer]'s local geometry onto [toHost].
Matrix4 glassTransformWithin(ContainerLayer layer, Matrix4 toHost) {
  final geometry = glassLayerGeometry(layer);
  return geometry == null ? toHost : (toHost.clone()..multiply(geometry));
}

/// Whether [layer] allocates an offscreen buffer that isolates backdrop reads.
///
/// [LiquidGlassFadeLayer] returns `false` so fading glass subtrees continue
/// reading live backdrop layers behind the fade.
bool glassDrawsOffscreen(Layer layer) {
  return switch (layer) {
    LiquidGlassFadeLayer() => false,
    ClipRectLayer(:final clipBehavior) ||
    ClipRRectLayer(:final clipBehavior) ||
    ClipRSuperellipseLayer(:final clipBehavior) ||
    ClipPathLayer(
      :final clipBehavior,
    ) => clipBehavior == Clip.antiAliasWithSaveLayer,
    OpacityLayer(:final alpha) => alpha != null && alpha < 255,
    ColorFilterLayer() ||
    ImageFilterLayer() ||
    ShaderMaskLayer() ||
    BackdropFilterLayer() => true,
    _ => false,
  };
}

/// Walks everything under [entry.root] strictly prior to [entry.pane] once,
/// recording its dirty key into [drawn] and its paint ops into [ops], while
/// folding uniform [LiquidGlassVeilLayer] scrims into the returned veil color.
class LiquidGlassReplay {
  LiquidGlassReplay(this.drawn, this.ops, this.entry)
    : _toSpace = [entry.usesLocalRoot ? Matrix4.identity() : entry.rootToHost];

  final List<Object?> drawn;
  final List<GlassReplayOp> ops;
  final GlassCaptureEntry entry;
  final List<Matrix4> _toSpace;

  final _entered = <(ContainerLayer, Matrix4?, bool)>[];
  final _saves = <int>[];

  Color? _veil;

  Color run() {
    _walk(entry.root, root: true);
    return _veil ?? _transparent;
  }

  bool _walk(ContainerLayer layer, {required bool root}) {
    if (!root && !_mayShow(layer) && !entry.hasAncestor(layer)) {
      return false;
    }
    final geometry = root && entry.usesLocalRoot
        ? null
        : glassLayerGeometry(layer);
    final outer = _toSpace.last;
    _toSpace.add(
      geometry == null ? outer : (outer.clone()..multiply(geometry)),
    );
    _entered.add((layer, geometry, root));
    var reached = false;
    for (Layer? child = layer.firstChild; child != null && !reached;) {
      switch (child) {
        case _ when identical(child, entry.pane):
          reached = true;
        case final LiquidGlassLayer pane
            when pane.capturedPass == LiquidGlassLayer.activeHostPass:
          if (pane.capturedPicture case final picture? when _shows(pane.rect)) {
            _draw(picture);
          }
        case final PictureLayer recorded:
          if (recorded.picture case final picture?
              when _shows(recorded.canvasBounds.inflate(_overflow))) {
            _draw(picture);
          }
        case final LiquidGlassVeilLayer veil when _liesEvenly(veil):
          final under = _veil;
          _veil = under == null
              ? veil.color
              : Color.alphaBlend(veil.color, under);
        case final ContainerLayer container:
          reached = _walk(container, root: false);
      }
      child = child.nextSibling;
    }
    _leave();
    _toSpace.removeLast();
    return reached;
  }

  bool _mayShow(ContainerLayer layer) {
    if (layer is OpacityLayer && layer.alpha == 0) {
      return false;
    }
    final clip = layer.describeClipBounds();
    return clip == null || _shows(clip);
  }

  bool _shows(Rect bounds) =>
      MatrixUtils.transformRect(_toSpace.last, bounds).overlaps(entry.slot);

  bool _liesEvenly(LiquidGlassVeilLayer veil) {
    final toSpace = _toSpace.last;
    final m = toSpace.storage;
    if (m[1] != 0 ||
        m[4] != 0 ||
        m[3] != 0 ||
        m[7] != 0 ||
        !glassRectEncloses(
          MatrixUtils.transformRect(toSpace, veil.rect),
          entry.slot,
        )) {
      return false;
    }
    for (final (index, (layer, _, root)) in _entered.indexed) {
      final clip = layer.describeClipBounds();
      if (!root && _effectOf(layer) != null ||
          clip != null &&
              !glassRectEncloses(
                MatrixUtils.transformRect(_toSpace[index + 1], clip),
                entry.slot,
              )) {
        return false;
      }
    }
    return true;
  }

  void _draw(ui.Picture picture) {
    if (_veil case final veil?) {
      ops.add(_VeilOp(veil));
      drawn.add(veil);
      _veil = null;
    }
    while (_saves.length < _entered.length) {
      _saves.add(_apply(_entered[_saves.length]));
    }
    ops.add(_PictureOp(picture, _wholeTexelShift()));
    drawn.add(picture);
  }

  Offset _wholeTexelShift() {
    final m = _toSpace.last.storage;
    if (m[1] != 0 || m[4] != 0 || m[3] != 0 || m[7] != 0) {
      return Offset.zero;
    }
    final scale = entry.texelsPerDp;
    double by(double translation, double stretch) {
      final texels = translation * scale;
      return stretch == 0
          ? 0
          : (texels.roundToDouble() - texels) / (scale * stretch);
    }

    return Offset(by(m[12], m[0]), by(m[13], m[5]));
  }

  int _apply((ContainerLayer, Matrix4?, bool) entered) {
    final (layer, geometry, root) = entered;
    var saves = 0;
    if (geometry != null) {
      ops.add(_TransformOp(geometry.storage));
      drawn.addAll(geometry.storage);
      saves++;
    }
    final effect = root ? null : _effectOf(layer);
    if (effect case (final paint, final key)?) {
      ops.add(_SaveLayerOp(paint));
      drawn
        ..add(layer.runtimeType)
        ..add(key);
      saves++;
    }
    if (_clip(layer)) {
      saves++;
    }
    return saves;
  }

  static (Paint, Object?)? _effectOf(ContainerLayer layer) => switch (layer) {
    OpacityLayer(:final alpha?) when alpha < 255 => (
      Paint()..color = Color.fromARGB(alpha, 0, 0, 0),
      alpha,
    ),
    ColorFilterLayer(:final colorFilter?) => (
      Paint()..colorFilter = colorFilter,
      colorFilter,
    ),
    ImageFilterLayer(:final imageFilter?) => (
      Paint()..imageFilter = imageFilter,
      imageFilter,
    ),
    ShaderMaskLayer(:final shader) => (Paint(), shader),
    _ => null,
  };

  bool _clip(ContainerLayer layer) {
    final Object clip;
    switch (layer) {
      case ClipRectLayer(:final clipRect?, :final clipBehavior)
          when clipBehavior != Clip.none:
        ops.add(_ClipRectOp(clipRect, clipBehavior != Clip.hardEdge));
        clip = clipRect;
      case ClipRSuperellipseLayer(
            :final clipRSuperellipse?,
            :final clipBehavior,
          )
          when clipBehavior != Clip.none:
        ops.add(
          _ClipRSuperellipseOp(
            clipRSuperellipse,
            clipBehavior != Clip.hardEdge,
          ),
        );
        clip = clipRSuperellipse;
      case ClipPathLayer(:final clipPath?, :final clipBehavior)
          when clipBehavior != Clip.none:
        ops.add(_ClipPathOp(clipPath, clipBehavior != Clip.hardEdge));
        clip = clipPath;
      default:
        final bounds = layer.describeClipBounds();
        if (bounds == null) {
          return false;
        }
        ops.add(_ClipRectOp(bounds, true));
        clip = bounds;
    }
    drawn.add(clip);
    return true;
  }

  void _leave() {
    final (layer, _, root) = _entered.removeLast();
    if (_saves.length <= _entered.length) {
      return;
    }
    final saves = _saves.removeLast();
    if (layer case ShaderMaskLayer(
      :final shader?,
      :final maskRect?,
      :final blendMode?,
    ) when !root) {
      ops.add(_ShaderMaskOp(shader, maskRect, blendMode));
      drawn
        ..add(maskRect)
        ..add(blendMode);
    }
    if (saves > 0) {
      ops.add(_RestoreOp(saves));
    }
    drawn.add(saves);
  }
}
