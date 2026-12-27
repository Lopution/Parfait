import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';

import '../../../core/platform/app_root_pipeline_owner.dart';
import 'liquid_glass_layers.dart';
import 'liquid_glass_style.dart';

const double _overflow = 64;
const int _contrastMotionStride = 6;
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

final class _TranslateOp extends GlassReplayOp {
  const _TranslateOp(this.offset);
  final Offset offset;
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
      case _TranslateOp(:final offset):
        canvas
          ..save()
          ..translate(offset.dx, offset.dy);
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

/// Reusable scratch `Matrix4` stack for zero-allocation DFS layer traversals.
class GlassMatrixPool {
  final _matrices = <Matrix4>[];
  final _follower = Matrix4.identity();

  /// Returns the scratch [Matrix4] at [slot], growing only on new peak depth.
  Matrix4 at(int slot) {
    while (_matrices.length <= slot) {
      _matrices.add(Matrix4.identity());
    }
    return _matrices[slot];
  }

  /// Composes [layer]'s local transform onto [parent], writing into `at(slot)`
  /// only when [layer] applies a non-identity transform; otherwise returns
  /// [parent] directly with zero copy.
  Matrix4 compose(ContainerLayer layer, Matrix4 parent, int slot) {
    switch (layer) {
      case TransformLayer(:final transform?, :final offset):
        final hasOffset = offset != Offset.zero;
        final hasTransform = !transform.isIdentity();
        if (!hasOffset && !hasTransform) return parent;
        final dst = at(slot)..setFrom(parent);
        if (hasOffset) _translateInPlace(dst, offset.dx, offset.dy);
        if (hasTransform) dst.multiply(transform);
        return dst;
      case OffsetLayer(:final offset) || LeaderLayer(:final offset):
        if (offset == Offset.zero) return parent;
        final dst = at(slot)..setFrom(parent);
        _translateInPlace(dst, offset.dx, offset.dy);
        return dst;
      case FollowerLayer(:final firstChild?):
        _follower.setIdentity();
        layer.applyTransform(firstChild, _follower);
        if (_follower.isIdentity()) return parent;
        return at(slot)
          ..setFrom(parent)
          ..multiply(_follower);
      default:
        return parent;
    }
  }

  /// Writes [layer]'s follower transform into [_follower] and returns a copied
  /// storage snapshot when non-identity, or null when identity.
  Float64List? snapshotFollower(FollowerLayer layer, Layer firstChild) {
    _follower.setIdentity();
    layer.applyTransform(firstChild, _follower);
    return _follower.isIdentity()
        ? null
        : Float64List.fromList(_follower.storage);
  }

  static void _translateInPlace(Matrix4 m, double dx, double dy) {
    final s = m.storage;
    s[12] += s[0] * dx + s[4] * dy;
    s[13] += s[1] * dx + s[5] * dy;
    s[14] += s[2] * dx + s[6] * dy;
    s[15] += s[3] * dx + s[7] * dy;
  }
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

/// Walks everything under `entry.root` strictly prior to `entry.pane` once,
/// recording its dirty key into `drawn` and its paint ops into `ops`, while
/// folding uniform [LiquidGlassVeilLayer] scrims into the returned veil color.
///
/// Designed to be reused across panes and frames with zero per-layer `Matrix4`
/// allocations and zero retained strong refs after [run] returns.
class LiquidGlassReplay {
  final _pool = GlassMatrixPool();
  final _identity = Matrix4.identity();
  final _toSpace = <Matrix4>[];
  final _entered = <(ContainerLayer, bool)>[];
  final _saves = <int>[];

  // Populated on entry to [run] and cleared in its `finally` block; non-null
  // for the synchronous duration of [_walk].
  List<Object?>? _drawn;
  List<GlassReplayOp>? _ops;
  GlassCaptureEntry? _entry;
  Color? _veil;

  Color run(
    List<Object?> drawn,
    List<GlassReplayOp> ops,
    GlassCaptureEntry entry,
  ) {
    _drawn = drawn;
    _ops = ops;
    _entry = entry;
    _veil = null;
    _toSpace
      ..clear()
      ..add(entry.usesLocalRoot ? _identity : entry.rootToHost);
    _entered.clear();
    _saves.clear();
    try {
      _walk(entry.root, root: true);
      return _veil ?? _transparent;
    } finally {
      _drawn = null;
      _ops = null;
      _entry = null;
      _toSpace.clear();
      _entered.clear();
      _saves.clear();
      _veil = null;
    }
  }

  bool _walk(ContainerLayer layer, {required bool root}) {
    final entry = _entry!;
    if (!root && !_mayShow(layer) && !entry.hasAncestor(layer)) {
      return false;
    }
    final outer = _toSpace.last;
    final depth = _toSpace.length - 1;
    _toSpace.add(
      root && entry.usesLocalRoot ? outer : _pool.compose(layer, outer, depth),
    );
    _entered.add((layer, root));
    var reached = false;
    for (Layer? child = layer.firstChild; child != null && !reached;) {
      switch (child) {
        case _ when identical(child, entry.pane):
          reached = true;
        case final LiquidGlassLayer pane
            when pane.capturedPass == LiquidGlassLayer.activeHostPass:
          if (pane.capturedPicture case final picture? when _shows(pane.rect)) {
            _draw(picture, key: pane.backdropKey);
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
      MatrixUtils.transformRect(_toSpace.last, bounds).overlaps(_entry!.slot);

  bool _liesEvenly(LiquidGlassVeilLayer veil) {
    final slot = _entry!.slot;
    final toSpace = _toSpace.last;
    final m = toSpace.storage;
    if (m[1] != 0 ||
        m[4] != 0 ||
        m[3] != 0 ||
        m[7] != 0 ||
        !glassRectEncloses(
          MatrixUtils.transformRect(toSpace, veil.rect),
          slot,
        )) {
      return false;
    }
    for (var index = 0; index < _entered.length; index++) {
      final (layer, root) = _entered[index];
      final clip = layer.describeClipBounds();
      if (!root && _effectOf(layer) != null ||
          clip != null &&
              !glassRectEncloses(
                MatrixUtils.transformRect(_toSpace[index + 1], clip),
                slot,
              )) {
        return false;
      }
    }
    return true;
  }

  void _draw(ui.Picture picture, {Object? key}) {
    final drawn = _drawn!;
    final ops = _ops!;
    if (_veil case final veil?) {
      ops.add(_VeilOp(veil));
      drawn.add(veil);
      _veil = null;
    }
    while (_saves.length < _entered.length) {
      _saves.add(_apply(_entered[_saves.length]));
    }
    ops.add(_PictureOp(picture, _wholeTexelShift()));
    drawn.add(key ?? picture);
  }

  Offset _wholeTexelShift() {
    final m = _toSpace.last.storage;
    if (m[1] != 0 || m[4] != 0 || m[3] != 0 || m[7] != 0) {
      return Offset.zero;
    }
    final scale = _entry!.texelsPerDp;
    double by(double translation, double stretch) {
      final texels = translation * scale;
      return stretch == 0
          ? 0
          : (texels.roundToDouble() - texels) / (scale * stretch);
    }

    return Offset(by(m[12], m[0]), by(m[13], m[5]));
  }

  int _apply((ContainerLayer, bool) entered) {
    final drawn = _drawn!;
    final ops = _ops!;
    final (layer, root) = entered;
    var saves = 0;
    if (!(root && _entry!.usesLocalRoot)) {
      switch (layer) {
        case TransformLayer(:final transform?, :final offset):
          if (offset != Offset.zero) {
            ops.add(_TranslateOp(offset));
            drawn.add(offset);
            saves++;
          }
          if (!transform.isIdentity()) {
            final storage = transform.storage;
            ops.add(_TransformOp(storage));
            drawn.addAll(storage);
            saves++;
          }
        case OffsetLayer(:final offset) || LeaderLayer(:final offset):
          if (offset != Offset.zero) {
            ops.add(_TranslateOp(offset));
            drawn.add(offset);
            saves++;
          }
        case FollowerLayer(:final firstChild?):
          if (_pool.snapshotFollower(layer, firstChild) case final storage?) {
            ops.add(_TransformOp(storage));
            drawn.addAll(storage);
            saves++;
          }
        default:
      }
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
    final ops = _ops!;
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
    _drawn!.add(clip);
    return true;
  }

  void _leave() {
    final (layer, root) = _entered.removeLast();
    if (_saves.length <= _entered.length) {
      return;
    }
    final drawn = _drawn!;
    final ops = _ops!;
    final saves = _saves.removeLast();
    if (layer
        case ShaderMaskLayer(
          :final shader?,
          :final maskRect?,
          :final blendMode?,
        )
        when !root) {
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

/// Computes `uSample`/`uClamp` coordinates for [slot] inside its atlas.
GlassSample glassSamplingOf(GlassCaptureEntry slot) {
  final pane = slot.pane;
  final storage = slot.captureTransform.storage;
  final place = slot.place;
  final scale = slot.texelsPerDp;
  final texelsPerPaneX = storage[0] * scale;
  final texelsPerPaneY = storage[5] * scale;
  final originX =
      place.left +
      (storage[0] * pane.rect.left + storage[12] - slot.slot.left) * scale;
  final originY =
      place.top +
      (storage[5] * pane.rect.top + storage[13] - slot.slot.top) * scale;
  return (
    origin: Offset(-originX / texelsPerPaneX, -originY / texelsPerPaneY),
    step: Offset(1 / texelsPerPaneX, 1 / texelsPerPaneY),
    centers: place.deflate(0.5),
  );
}

/// Computes full shader uniform mapping (`uSample`..`uVeil`) for [entry].
GlassMapping glassMappingOf(
  GlassCaptureEntry entry, {
  required double dpPerPixel,
  Color veil = _transparent,
}) {
  final haze = entry.haze;
  return (
    sample: glassSamplingOf(entry),
    dpPerPixel: dpPerPixel,
    heldFrost: entry.heldFrost,
    haze: haze == null
        ? null
        : (sample: glassSamplingOf(haze), share: entry.style.haze),
    veil: veil,
  );
}

typedef _ContrastCache = ({
  ui.Image image,
  List<Object?> key,
  List<Object?> lastKey,
  List<LiquidGlassLayer> panes,
  int skipped,
  bool deferred,
});

/// Bakes 1px `uContrast` strips per capture level with motion-aware throttling
/// and automatic exact re-bake once [AppRootPipelineOwner.isMotionActive] ends.
class GlassContrastBaker {
  GlassContrastBaker(this._onSettledRecomposite);

  final VoidCallback _onSettledRecomposite;
  final _contrasts = <_ContrastCache?>[];
  final _targets = <GlassCaptureEntry>[];
  ui.FragmentProgram? _program;
  ui.FragmentShader? _shader;
  bool _listeningMotion = false;

  bool get hasRetained =>
      _contrasts.isNotEmpty || _shader != null || _listeningMotion;

  void _disposeShader() {
    _shader?.dispose();
    _shader = null;
    _program = null;
  }

  void _disarmMotionSettle() {
    if (!_listeningMotion) return;
    _listeningMotion = false;
    AppRootPipelineOwner.removeMotionListener(_onMotionChanged);
  }

  void _onMotionChanged() {
    if (AppRootPipelineOwner.isMotionActive) return;
    _disarmMotionSettle();
    if (_contrasts.any((c) => c != null && c.deferred)) {
      _onSettledRecomposite();
    }
  }

  ui.Image? bake(
    int level,
    int atlasId,
    ui.Image atlas,
    List<GlassCaptureEntry> members,
  ) {
    while (_contrasts.length <= level) {
      _contrasts.add(null);
    }
    _targets.clear();
    for (final entry in members) {
      if (entry.pane.program != null &&
          ui.ImageFilter.isShaderFilterSupported &&
          entry.style.contrast != 0) {
        _targets.add(entry);
      }
    }
    final existing = _contrasts[level];
    if (_targets.isEmpty) {
      existing?.image.dispose();
      _contrasts[level] = null;
      return null;
    }
    final key = <Object?>[atlasId];
    for (final entry in _targets) {
      final haze = entry.haze;
      key
        ..add(entry.pane.rect.size)
        ..add(entry.style.blur)
        ..add(haze == null ? null : (glassSamplingOf(haze), entry.style.haze))
        ..add(glassSamplingOf(entry));
    }
    if (existing != null && listEquals(existing.key, key)) {
      if (existing.deferred) {
        _contrasts[level] = (
          image: existing.image,
          key: existing.key,
          lastKey: existing.key,
          panes: existing.panes,
          skipped: 0,
          deferred: false,
        );
      }
      _targets.clear();
      return existing.image;
    }
    if (existing != null &&
        AppRootPipelineOwner.isMotionActive &&
        existing.image.width == _targets.length &&
        _sameTargetPanes(existing.panes, _targets)) {
      final changed = !listEquals(key, existing.lastKey);
      final nextSkipped = changed ? existing.skipped + 1 : existing.skipped;
      if (nextSkipped < _contrastMotionStride) {
        if (changed || !existing.deferred) {
          _contrasts[level] = (
            image: existing.image,
            key: existing.key,
            lastKey: key,
            panes: existing.panes,
            skipped: nextSkipped,
            deferred: true,
          );
        }
        _targets.clear();
        return existing.image;
      }
    }
    assert(() {
      LiquidGlassDebug.contrastBakes++;
      return true;
    }());
    final program = _targets.first.pane.program!;
    if (!identical(_program, program)) {
      _shader?.dispose();
      _program = program;
      _shader = program.fragmentShader();
    }
    final shader = _shader!;
    shader
      ..setImageSampler(0, atlas, filterQuality: FilterQuality.low)
      ..setImageSampler(1, atlas, filterQuality: FilterQuality.none);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    for (var index = 0; index < _targets.length; index++) {
      final entry = _targets[index];
      // Negative width activates the shader's 5-point contrast average pass.
      writeGlassUniformsToShape(
        shader,
        atlas,
        Offset.zero,
        glassMappingOf(entry, dpPerPixel: 1),
        Size(-entry.pane.rect.width, entry.pane.rect.height),
        entry.style,
      );
      canvas.drawRect(
        Rect.fromLTWH(index.toDouble(), 0, 1, 1),
        Paint()
          ..shader = shader
          ..blendMode = BlendMode.src,
      );
    }
    final picture = recorder.endRecording();
    final image = picture.toImageSync(_targets.length, 1);
    picture.dispose();
    existing?.image.dispose();
    _contrasts[level] = (
      image: image,
      key: key,
      lastKey: key,
      panes: [for (final entry in _targets) entry.pane],
      skipped: 0,
      deferred: false,
    );
    _targets.clear();
    return image;
  }

  void finishPass({required int levels, required bool anyContrast}) {
    while (_contrasts.length > levels) {
      _contrasts.removeLast()?.image.dispose();
    }
    if (!anyContrast) {
      _disposeShader();
    }
    if (_contrasts.any((c) => c != null && c.deferred)) {
      if (!_listeningMotion) {
        _listeningMotion = true;
        AppRootPipelineOwner.addMotionListener(_onMotionChanged);
      }
    } else {
      _disarmMotionSettle();
    }
  }

  void dispose() {
    for (final contrast in _contrasts) {
      contrast?.image.dispose();
    }
    _contrasts.clear();
    _targets.clear();
    _disposeShader();
    _disarmMotionSettle();
  }

  static bool _sameTargetPanes(
    List<LiquidGlassLayer> cached,
    List<GlassCaptureEntry> targets,
  ) {
    if (cached.length != targets.length) return false;
    for (var i = 0; i < cached.length; i++) {
      if (!identical(cached[i], targets[i].pane)) return false;
    }
    return true;
  }
}

/// Cadence threshold (`13ms` -> ~60Hz on 120Hz displays, 45Hz on 90Hz,
/// unchanged 60Hz on 60Hz) for reusing frosted (`blurSigma > 0`) backdrop
/// atlases during active motion.
const int _frostedMotionIntervalUs = 13000;

/// Per-member geometry & veil snapshot used to validate frosted atlas reuse.
typedef GlassFrostedSlot = ({
  LiquidGlassLayer pane,
  bool hazed,
  Rect place,
  Rect slot,
  double blurSigma,
  ContainerLayer root,
  Matrix4 rootToHost,
  Color veil,
});

/// Captures per-member frosted geometry for [members], or returns `null` if any
/// member is unblurred (`blurSigma <= 0`) so crisp lenses never skip frames.
List<GlassFrostedSlot>? snapshotGlassFrostedLayout(
  List<GlassCaptureEntry> members,
) {
  for (final e in members) {
    if (e.blurSigma <= 0) return null;
  }
  return [
    for (final e in members)
      (
        pane: e.pane,
        hazed: e.hazed,
        place: e.place,
        slot: e.slot,
        blurSigma: e.blurSigma,
        root: e.root,
        rootToHost: e.rootToHost,
        veil: e.veil,
      ),
  ];
}

/// Returns whether a cached frosted atlas captured at [capturedAt] can be
/// reused for [members] at frame timestamp [now] during active motion.
bool canReuseGlassFrosted(
  List<GlassFrostedSlot>? layout,
  Duration capturedAt,
  List<GlassCaptureEntry> members,
  Duration now,
) {
  if (layout == null || layout.length != members.length) return false;
  final elapsedUs = (now - capturedAt).inMicroseconds;
  if (elapsedUs < 0 || elapsedUs >= _frostedMotionIntervalUs) return false;
  for (var i = 0; i < members.length; i++) {
    final e = members[i];
    final c = layout[i];
    if (!identical(e.pane, c.pane) ||
        e.hazed != c.hazed ||
        e.place != c.place ||
        e.slot != c.slot ||
        e.blurSigma != c.blurSigma ||
        !identical(e.root, c.root) ||
        (!e.usesLocalRoot &&
            !identical(e.rootToHost, c.rootToHost) &&
            e.rootToHost != c.rootToHost)) {
      return false;
    }
  }
  return true;
}
