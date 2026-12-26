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
    this.root,
    this.rootToHost,
    this.ancestors,
    this.group,
  ) : hazed = false;

  GlassCaptureEntry.hazeOf(GlassCaptureEntry owner)
    : pane = owner.pane,
      style = owner.style,
      toHost = owner.toHost,
      root = owner.root,
      rootToHost = owner.rootToHost,
      ancestors = owner.ancestors,
      group = owner.group,
      hazed = true;

  final LiquidGlassLayer pane;
  final LiquidGlassStyle style;
  final Matrix4 toHost;

  /// Enclosing host or nearest offscreen ancestor layer.
  final ContainerLayer root;
  final Matrix4 rootToHost;
  final Set<ContainerLayer> ancestors;
  final Object? group;
  final bool hazed;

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
}

/// Local transform a [ContainerLayer] applies to its direct children.
Matrix4? glassLayerGeometry(ContainerLayer layer) {
  Matrix4 applied(Layer child) {
    final matrix = Matrix4.identity();
    layer.applyTransform(child, matrix);
    return matrix;
  }

  return switch (layer) {
    TransformLayer(:final transform?, :final offset) =>
      offset == Offset.zero
          ? transform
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

/// Replays everything under [entry.root] strictly prior to [entry.pane] onto
/// [canvas] (or records its dirty key into [drawn]), folding uniform
/// [LiquidGlassVeilLayer] scrims into the returned veil color.
class LiquidGlassReplay {
  LiquidGlassReplay(this.canvas, this.drawn, this.entry)
    : _toHost = [entry.rootToHost];

  final Canvas? canvas;
  final List<Object?>? drawn;
  final GlassCaptureEntry entry;
  final List<Matrix4> _toHost;

  final _entered = <(ContainerLayer, Matrix4?, bool)>[];
  final _saves = <int>[];

  Color? _veil;

  Color run() {
    _walk(entry.root, root: true);
    return _veil ?? _transparent;
  }

  bool _walk(ContainerLayer layer, {required bool root}) {
    if (!root && !entry.ancestors.contains(layer) && !_mayShow(layer)) {
      return false;
    }
    final geometry = glassLayerGeometry(layer);
    final outer = _toHost.last;
    _toHost.add(geometry == null ? outer : (outer.clone()..multiply(geometry)));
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
    _toHost.removeLast();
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
      MatrixUtils.transformRect(_toHost.last, bounds).overlaps(entry.slot);

  bool _liesEvenly(LiquidGlassVeilLayer veil) {
    final toHost = _toHost.last;
    final m = toHost.storage;
    if (m[1] != 0 ||
        m[4] != 0 ||
        m[3] != 0 ||
        m[7] != 0 ||
        !glassRectEncloses(
          MatrixUtils.transformRect(toHost, veil.rect),
          entry.slot,
        )) {
      return false;
    }
    for (final (index, (layer, _, root)) in _entered.indexed) {
      final clip = layer.describeClipBounds();
      if (!root && _effectOf(layer) != null ||
          clip != null &&
              !glassRectEncloses(
                MatrixUtils.transformRect(_toHost[index + 1], clip),
                entry.slot,
              )) {
        return false;
      }
    }
    return true;
  }

  void _draw(ui.Picture picture) {
    if (_veil case final veil?) {
      canvas?.drawPaint(Paint()..color = veil);
      drawn?.add(veil);
      _veil = null;
    }
    while (_saves.length < _entered.length) {
      _saves.add(_apply(_entered[_saves.length]));
    }
    if (canvas case final c?) {
      final shift = _wholeTexelShift();
      c
        ..save()
        ..translate(shift.dx, shift.dy)
        ..drawPicture(picture)
        ..restore();
    }
    drawn?.add(picture);
  }

  Offset _wholeTexelShift() {
    final m = _toHost.last.storage;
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
    final c = canvas;
    var saves = 0;
    if (geometry != null) {
      c
        ?..save()
        ..transform(geometry.storage);
      drawn?.addAll(geometry.storage);
      saves++;
    }
    final effect = root ? null : _effectOf(layer);
    if (effect case (final paint, final key)?) {
      c?.saveLayer(null, paint);
      drawn
        ?..add(layer.runtimeType)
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
    final c = canvas;
    final Object clip;
    switch (layer) {
      case ClipRectLayer(:final clipRect?, :final clipBehavior)
          when clipBehavior != Clip.none:
        c
          ?..save()
          ..clipRect(clipRect, doAntiAlias: clipBehavior != Clip.hardEdge);
        clip = clipRect;
      case ClipRSuperellipseLayer(
            :final clipRSuperellipse?,
            :final clipBehavior,
          )
          when clipBehavior != Clip.none:
        c
          ?..save()
          ..clipRSuperellipse(
            clipRSuperellipse,
            doAntiAlias: clipBehavior != Clip.hardEdge,
          );
        clip = clipRSuperellipse;
      case ClipPathLayer(:final clipPath?, :final clipBehavior)
          when clipBehavior != Clip.none:
        c
          ?..save()
          ..clipPath(clipPath, doAntiAlias: clipBehavior != Clip.hardEdge);
        clip = clipPath;
      default:
        final bounds = layer.describeClipBounds();
        if (bounds == null) {
          return false;
        }
        c
          ?..save()
          ..clipRect(bounds);
        clip = bounds;
    }
    drawn?.add(clip);
    return true;
  }

  void _leave() {
    final (layer, _, root) = _entered.removeLast();
    if (_saves.length <= _entered.length) {
      return;
    }
    final c = canvas;
    final saves = _saves.removeLast();
    if (layer case ShaderMaskLayer(
      :final shader?,
      :final maskRect?,
      :final blendMode?,
    ) when !root) {
      c
        ?..translate(maskRect.left, maskRect.top)
        ..drawRect(
          Offset.zero & maskRect.size,
          Paint()
            ..shader = shader
            ..blendMode = blendMode,
        );
      drawn
        ?..add(maskRect)
        ..add(blendMode);
    }
    if (c != null) {
      for (var index = 0; index < saves; index++) {
        c.restore();
      }
    }
    drawn?.add(saves);
  }
}
