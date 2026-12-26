import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../theme/parfait_theme_data.dart';
import 'liquid_glass_layers.dart';
import 'liquid_glass_replay.dart';

const double _captureFrost = 2;
const int _maxDivisor = 8;
const double _maxCaptureSide = 2048;
const double _captureSoftness = 0.5;
const double _atlasStep = 32;
const double _levelReach = 2.5;
const double _heldFrostShare = 0.9;
const _transparent = Color(0x00000000);

/// Shared capture host rendering descendant [LiquidGlassLayer] panes from
/// pixel-snapped, level-ordered backdrop atlases with zero `BackdropFilterLayer`.
///
/// Always keeps a stable [BackdropGroup] and ancestor marker mounted so
/// toggling [enabled] never remounts descendants or invalidates [BackdropKey].
/// When [enabled] is false (`GlassMaterialMode.none`), no host layer is pushed
/// and zero capture work runs.
class LiquidGlassHost extends StatefulWidget {
  const LiquidGlassHost({
    super.key,
    this.enabled = true,
    this.backdropBaseColor,
    required this.child,
  });

  final bool enabled;

  /// Optional opaque base fill painted underneath top-level (`root == host`)
  /// slots when a scaffold's page background sits above this fallback host.
  final Color? backdropBaseColor;
  final Widget child;

  /// Returns true if an enclosing [LiquidGlassHost] is already present above
  /// [context].
  static bool hasAncestor(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_LiquidGlassHostScope>() != null;

  @override
  State<LiquidGlassHost> createState() => _LiquidGlassHostState();
}

class _LiquidGlassHostState extends State<LiquidGlassHost> {
  final _backdropKey = BackdropKey();

  @override
  Widget build(BuildContext context) {
    final baseColor =
        widget.backdropBaseColor ??
        ParfaitTheme.maybeOf(context)?.colors.surfaces.pageGallery;
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    return _LiquidGlassHostScope(
      child: BackdropGroup(
        backdropKey: _backdropKey,
        child: _LiquidGlassHostBox(
          enabled: widget.enabled,
          devicePixelRatio: dpr,
          backdropBaseColor: baseColor,
          child: widget.child,
        ),
      ),
    );
  }
}

class _LiquidGlassHostScope extends InheritedWidget {
  const _LiquidGlassHostScope({required super.child});

  @override
  bool updateShouldNotify(_LiquidGlassHostScope oldWidget) => false;
}

class _LiquidGlassHostBox extends SingleChildRenderObjectWidget {
  const _LiquidGlassHostBox({
    required this.enabled,
    required this.devicePixelRatio,
    required this.backdropBaseColor,
    super.child,
  });

  final bool enabled;
  final double devicePixelRatio;
  final Color? backdropBaseColor;

  @override
  _RenderLiquidGlassHost createRenderObject(BuildContext context) =>
      _RenderLiquidGlassHost(
        enabled: enabled,
        devicePixelRatio: devicePixelRatio,
        backdropBaseColor: backdropBaseColor,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderLiquidGlassHost renderObject,
  ) {
    renderObject
      ..enabled = enabled
      ..devicePixelRatio = devicePixelRatio
      ..backdropBaseColor = backdropBaseColor;
  }
}

class _RenderLiquidGlassHost extends RenderProxyBox {
  _RenderLiquidGlassHost({
    required bool enabled,
    required double devicePixelRatio,
    required Color? backdropBaseColor,
  }) : _enabled = enabled,
       _devicePixelRatio = devicePixelRatio,
       _backdropBaseColor = backdropBaseColor;

  final _layer = LayerHandle<LiquidGlassHostLayer>();

  bool _enabled;
  set enabled(bool value) {
    if (value == _enabled) {
      return;
    }
    _enabled = value;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  double _devicePixelRatio;
  set devicePixelRatio(double value) {
    if (value == _devicePixelRatio) {
      return;
    }
    _devicePixelRatio = value;
    markNeedsPaint();
  }

  Color? _backdropBaseColor;
  set backdropBaseColor(Color? value) {
    if (value == _backdropBaseColor) {
      return;
    }
    _backdropBaseColor = value;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _enabled;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_enabled) {
      _release();
      super.paint(context, offset);
      return;
    }
    final layer = _layer.layer ??= LiquidGlassHostLayer();
    layer
      ..devicePixelRatio = _devicePixelRatio
      ..backdropBaseColor = _backdropBaseColor
      ..bounds = offset & size;
    context.pushLayer(layer, super.paint, offset);
  }

  void _release() {
    if (_layer.layer != null) {
      _layer.layer = null;
      LiquidGlassLayer.activeHostPass++;
    }
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }
}

/// Multi-level `standard`-tier glass capture host layer.
///
/// Captures what lies behind every descendant [LiquidGlassLayer] into pooled
/// blurred band atlases, supports [LiquidGlassGroup] exclusion, transparent
/// [LiquidGlassFadeLayer] passthrough, uniform [LiquidGlassVeilLayer] folding,
/// Impeller per-band dirty carry-over, 1px `uContrast` baking, `hold` +
/// `steadyFrost` retention, and stale pane disposal.
class LiquidGlassHostLayer extends ContainerLayer {
  double devicePixelRatio = 1;
  Color? backdropBaseColor;
  Rect bounds = Rect.zero;

  final _atlases = <({int id, ui.Image image, List<_Band> bands})>[];
  final _contrasts = <({ui.Image image, List<Object?> key})?>[];
  ui.FragmentProgram? _contrastProgram;
  ui.FragmentShader? _contrastShader;
  int _captureSeq = 0;

  var _panes = <LiquidGlassLayer>{};

  void _disposeContrastShader() {
    _contrastShader?.dispose();
    _contrastShader = null;
    _contrastProgram = null;
  }

  @override
  void addToScene(ui.SceneBuilder builder) {
    if (!_hasHostAbove) {
      _capture();
    }
    super.addToScene(builder);
  }

  bool get _hasHostAbove {
    for (Layer? above = parent; above != null; above = above.parent) {
      if (above is LiquidGlassHostLayer) {
        return true;
      }
    }
    return false;
  }

  @override
  void dispose() {
    for (final pane in _panes) {
      pane.dropCaptured();
    }
    _panes = {};
    for (final atlas in _atlases) {
      atlas.image.dispose();
    }
    _atlases.clear();
    for (final contrast in _contrasts) {
      contrast?.image.dispose();
    }
    _contrasts.clear();
    _disposeContrastShader();
    super.dispose();
  }

  void _capture() {
    final pass = ++LiquidGlassLayer.activeHostPass;
    final found = <GlassCaptureEntry>[];
    final identity = Matrix4.identity();
    _gather(this, identity, this, identity, identity, found);
    final panes = {for (final entry in found) entry.pane};
    for (final pane in _panes.difference(panes)) {
      pane.dropCaptured();
    }
    _panes = panes;
    final placed = <GlassCaptureEntry>[];
    for (final entry in found) {
      if (_place(entry)) {
        placed.add(entry);
        // Under Parfait's standard tier, `entry.style` has `haze == 0`.
        if (entry.style.haze > 0) {
          final haze = GlassCaptureEntry.hazeOf(entry);
          if (_place(haze)) {
            entry.haze = haze;
          }
        }
      } else {
        entry.pane.captureNothing(pass);
      }
    }
    var levels = 0;
    for (final (index, entry) in placed.indexed) {
      final group = entry.group;
      for (final before in placed.take(index)) {
        if ((identical(entry.root, this) || before.hasAncestor(entry.root)) &&
            (group == null || !identical(before.group, group)) &&
            before.device.overlaps(entry.reach)) {
          entry.level = math.max(entry.level, before.level + 1);
        }
      }
      levels = math.max(levels, entry.level + 1);
    }
    var snapshots = 0;
    var keptBands = 0;
    var anyContrast = false;
    for (var level = 0; level < levels; level++) {
      final members = [
        for (final entry in placed)
          if (entry.level == level) entry,
      ];
      final (:id, :atlas, :taken, :kept) = _snapshot(level, [
        for (final entry in members) ...[entry, ?entry.haze],
      ]);
      if (taken) {
        snapshots++;
        keptBands += kept;
      }
      final contrastImage = _bakeContrast(level, atlas, members);
      if (contrastImage != null) {
        anyContrast = true;
      }
      var contrastIndex = 0;
      for (final entry in members) {
        entry.atlas = atlas;
        Offset? contrastUv;
        if (contrastImage != null &&
            entry.pane.program != null &&
            ui.ImageFilter.isShaderFilterSupported &&
            entry.style.contrast != 0) {
          contrastUv = Offset((contrastIndex + 0.5) / contrastImage.width, 0.5);
          contrastIndex++;
        }
        _publish(
          pass,
          entry,
          atlas,
          captureId: id,
          contrastImage: contrastUv != null ? contrastImage : null,
          contrastUv: contrastUv,
        );
      }
    }
    while (_atlases.length > levels) {
      _atlases.removeLast().image.dispose();
    }
    while (_contrasts.length > levels) {
      _contrasts.removeLast()?.image.dispose();
    }
    if (!anyContrast) {
      _disposeContrastShader();
    }
    assert(() {
      LiquidGlassDebug.captures++;
      LiquidGlassDebug.lastCapture = (
        snapshots: snapshots,
        keptBands: keptBands,
        panes: [
          for (final entry in placed)
            (
              pane: entry.device,
              slot: entry.slot,
              place: entry.place,
              scale: entry.texelsPerDp,
              level: entry.level,
              atlas: entry.atlas!,
            ),
        ],
      );
      return true;
    }());
  }

  void _gather(
    ContainerLayer layer,
    Matrix4 toHost,
    ContainerLayer root,
    Matrix4 rootToHost,
    Matrix4 toRoot,
    List<GlassCaptureEntry> found,
  ) {
    final inLocalRoot = root is LiquidGlassBoundaryLayer;
    for (Layer? child = layer.firstChild; child != null;) {
      switch (child) {
        case final LiquidGlassLayer pane:
          final style = pane.style.toStandard();
          final storage = (inLocalRoot ? toRoot : toHost).storage;
          final stretch = math.max(storage[0].abs(), storage[5].abs());
          found.add(
            GlassCaptureEntry(
              pane,
              pane.steadyFrost && stretch > 0
                  ? style.copyWith(
                      blur: style.blur / stretch,
                      hazeBlur: style.hazeBlur / stretch,
                    )
                  : style,
              toHost,
              toRoot,
              this,
              root,
              rootToHost,
              pane.group,
            ),
          );
        case final LiquidGlassBoundaryLayer boundary:
          final nextToHost = glassTransformWithin(boundary, toHost);
          _gather(
            boundary,
            nextToHost,
            boundary,
            nextToHost,
            Matrix4.identity(),
            found,
          );
        case final ContainerLayer container:
          final nextToHost = glassTransformWithin(container, toHost);
          final offscreen = glassDrawsOffscreen(container);
          _gather(
            container,
            nextToHost,
            offscreen ? container : root,
            offscreen ? toHost : rootToHost,
            offscreen
                ? nextToHost
                : inLocalRoot
                ? glassTransformWithin(container, toRoot)
                : nextToHost,
            found,
          );
      }
      child = child.nextSibling;
    }
  }

  bool _place(GlassCaptureEntry entry) {
    final pane = entry.pane;
    bool drop() {
      pane
        ..heldPlacement = null
        ..heldHazePlacement = null;
      return false;
    }

    final style = entry.style;
    final hazed = entry.hazed;
    final blur = hazed ? style.hazeBlur : style.blur;
    final hostStorage = entry.toHost.storage;
    final hostStretch = math.max(hostStorage[0].abs(), hostStorage[5].abs());
    final device = entry.device;
    if (hostStorage[0] == 0 ||
        hostStorage[5] == 0 ||
        !hostStretch.isFinite ||
        device.isEmpty ||
        !device.overlaps(bounds)) {
      return drop();
    }
    final hold = pane.hold;
    final hostSweep = hold == null
        ? device
        : device.expandToInclude(MatrixUtils.transformRect(entry.toHost, hold));
    final bend = math.max(0.0, -style.refraction) + style.dispersion;
    entry.reach = hostSweep.inflate(
      (_levelReach * (blur + style.rimBlur) + bend) * hostStretch,
    );
    final boundary = entry.root is LiquidGlassBoundaryLayer
        ? entry.root as LiquidGlassBoundaryLayer
        : null;
    final captureBounds = boundary?.bounds ?? bounds;
    final captureTransform = entry.captureTransform;
    final captureStorage = captureTransform.storage;
    final captureStretch = boundary == null
        ? hostStretch
        : math.max(captureStorage[0].abs(), captureStorage[5].abs());
    if (boundary != null &&
        (captureStorage[0] == 0 ||
            captureStorage[5] == 0 ||
            !captureStretch.isFinite ||
            captureBounds.isEmpty)) {
      return drop();
    }
    final spaceDevice = boundary == null
        ? device
        : MatrixUtils.transformRect(captureTransform, pane.rect);
    final spaceSweep = hold == null
        ? spaceDevice
        : spaceDevice.expandToInclude(
            MatrixUtils.transformRect(captureTransform, hold),
          );
    final reach = (3 * (blur + style.rimBlur) + bend + 2) * captureStretch;
    final needed = spaceDevice.inflate(reach).intersect(captureBounds);
    final covered = spaceSweep.inflate(reach).intersect(captureBounds);
    if (covered.isEmpty) {
      return drop();
    }
    final longest = math.max(covered.width, covered.height) * devicePixelRatio;
    final hasShader =
        pane.program != null && ui.ImageFilter.isShaderFilterSupported;
    final captured = !hazed && hold != null && hasShader
        ? math.min(blur, pane.holdFrost ?? blur)
        : blur;
    final divisor = math.max(
      math.min(
        _maxDivisor,
        math.max(
          1,
          (captured * captureStretch * devicePixelRatio / _captureFrost)
              .floor(),
        ),
      ),
      (longest / _maxCaptureSide).ceil(),
    );
    final scale = devicePixelRatio / divisor;
    final frost = captured * captureStretch * scale;
    final softness = divisor > 1 ? _captureSoftness : 0.0;
    final blurSigma = frost > softness
        ? math.sqrt(frost * frost - softness * softness)
        : 0.0;
    final held = hazed ? pane.heldHazePlacement : pane.heldPlacement;
    final GlassPlacement placement;
    if (hold != null &&
        held != null &&
        held.texelsPerDp == scale &&
        held.blurSigma >= blurSigma &&
        blurSigma >= held.blurSigma * _heldFrostShare &&
        glassRectEncloses(held.slot, needed)) {
      placement = held;
    } else {
      final left = (covered.left * scale).floorToDouble();
      final top = (covered.top * scale).floorToDouble();
      final right = (covered.right * scale).ceilToDouble();
      final bottom = (covered.bottom * scale).ceilToDouble();
      placement = (
        slot: Rect.fromLTRB(
          left / scale,
          top / scale,
          right / scale,
          bottom / scale,
        ),
        texels: Size(right - left, bottom - top),
        texelsPerDp: scale,
        heldFrost: math.max(frost, softness),
        blurSigma: blurSigma,
      );
    }
    if (hazed) {
      pane.heldHazePlacement = hold == null ? null : placement;
    } else {
      pane.heldPlacement = hold == null ? null : placement;
    }
    entry
      ..texelsPerDp = placement.texelsPerDp
      ..heldFrost = placement.heldFrost
      ..blurSigma = placement.blurSigma
      ..slot = placement.slot
      ..texels = placement.texels;
    return true;
  }

  ({int id, ui.Image atlas, bool taken, int kept}) _snapshot(
    int level,
    List<GlassCaptureEntry> members,
  ) {
    final classes = <Object, List<GlassCaptureEntry>>{};
    for (final entry in members) {
      (classes[entry.blurSigma == 0 ? entry : entry.blurSigma] ??= []).add(
        entry,
      );
    }
    double step(double extent) => (extent / _atlasStep).ceil() * _atlasStep;
    final bands = <_Band>[];
    final bandEntries = <List<GlassCaptureEntry>>[];
    var top = 0.0;
    for (final entries in classes.values) {
      var bottom = 0.0;
      var width = 0.0;
      for (final entry in entries) {
        entry.place = Offset(0, top + bottom) & entry.texels;
        bottom += entry.texels.height;
        width = math.max(width, entry.texels.width);
      }
      final rect = Rect.fromLTWH(0, top, step(width), step(bottom));
      final sigma = entries.first.blurSigma;
      final drawn = <Object?>[sigma, rect.size];
      for (final entry in entries) {
        final place = entry.place.shift(-rect.topLeft);
        final baseFill = identical(entry.root, this) || entry.usesLocalRoot
            ? backdropBaseColor
            : null;
        final hasRootTransform =
            !entry.usesLocalRoot && !entry.rootToHost.isIdentity();
        drawn
          ..add(place)
          ..add(entry.slot)
          ..add(baseFill)
          ..add(hasRootTransform);
        if (hasRootTransform) {
          drawn.addAll(entry.rootToHost.storage);
        }
        final ops = <GlassReplayOp>[];
        entry
          ..veil = LiquidGlassReplay(drawn, ops, entry).run()
          ..replayOps = ops;
      }
      bands.add((rect: rect, sigma: sigma, drawn: drawn));
      bandEntries.add(entries);
      top = rect.bottom;
    }
    final size = Size(
      bands.fold(0.0, (width, band) => math.max(width, band.rect.width)),
      top,
    );
    final previous = level < _atlases.length ? _atlases[level] : null;
    final last = previous?.bands ?? const <_Band>[];
    if (previous != null &&
        previous.image.width == size.width &&
        previous.image.height == size.height &&
        last.length == bands.length &&
        bands.indexed.every(
          (band) =>
              band.$2.rect == last[band.$1].rect &&
              listEquals(band.$2.drawn, last[band.$1].drawn),
        )) {
      return (id: previous.id, atlas: previous.image, taken: false, kept: 0);
    }
    // Skia retains draw references inside images; carry bands only on Impeller.
    final carry =
        (kDebugMode ? LiquidGlassDebug.carryBandsOverride : null) ??
        ui.ImageFilter.isShaderFilterSupported;
    final recorder = ui.PictureRecorder();
    assert(() {
      LiquidGlassDebug.atlasRecorders++;
      return true;
    }());
    final canvas = Canvas(recorder);
    var kept = 0;
    for (final (index, band) in bands.indexed) {
      final old = carry
          ? last.where((old) => listEquals(old.drawn, band.drawn)).firstOrNull
          : null;
      if (old != null) {
        canvas.drawImageRect(
          previous!.image,
          old.rect,
          band.rect,
          Paint()
            ..filterQuality = FilterQuality.none
            ..blendMode = BlendMode.src,
        );
        kept++;
      } else {
        final bandRecorder = ui.PictureRecorder();
        assert(() {
          LiquidGlassDebug.atlasRecorders++;
          return true;
        }());
        final bandCanvas = Canvas(bandRecorder)
          ..drawRect(
            Offset.zero & band.rect.size,
            Paint()
              ..color = _transparent
              ..blendMode = BlendMode.src,
          );
        for (final entry in bandEntries[index]) {
          final place = entry.place.shift(-band.rect.topLeft);
          bandCanvas
            ..save()
            ..clipRect(place);
          if (backdropBaseColor case final baseFill?
              when identical(entry.root, this) || entry.usesLocalRoot) {
            bandCanvas.drawRect(place, Paint()..color = baseFill);
          }
          bandCanvas
            ..translate(place.left, place.top)
            ..scale(entry.texelsPerDp)
            ..translate(-entry.slot.left, -entry.slot.top);
          if (!entry.usesLocalRoot && !entry.rootToHost.isIdentity()) {
            bandCanvas.transform(entry.rootToHost.storage);
          }
          replayGlassOps(bandCanvas, entry.replayOps!);
          bandCanvas.restore();
        }
        final picture = bandRecorder.endRecording();
        final sigma = band.sigma;
        canvas
          ..save()
          ..clipRect(band.rect);
        if (sigma > 0) {
          canvas.saveLayer(
            band.rect,
            Paint()
              ..imageFilter = ui.ImageFilter.blur(
                sigmaX: sigma,
                sigmaY: sigma,
                tileMode: TileMode.clamp,
              ),
          );
        }
        // Impeller filters a layer under the transform current at restore.
        canvas
          ..save()
          ..translate(band.rect.left, band.rect.top)
          ..drawPicture(picture)
          ..restore();
        if (sigma > 0) {
          canvas.restore();
        }
        canvas.restore();
        picture.dispose();
      }
    }
    final picture = recorder.endRecording();
    final image = picture.toImageSync(size.width.toInt(), size.height.toInt());
    picture.dispose();
    final nextId = ++_captureSeq;
    if (previous == null) {
      _atlases.add((id: nextId, image: image, bands: bands));
    } else {
      previous.image.dispose();
      _atlases[level] = (id: nextId, image: image, bands: bands);
    }
    return (id: nextId, atlas: image, taken: true, kept: kept);
  }

  ui.Image? _bakeContrast(
    int level,
    ui.Image atlas,
    List<GlassCaptureEntry> members,
  ) {
    while (_contrasts.length <= level) {
      _contrasts.add(null);
    }
    final targets = <GlassCaptureEntry>[
      for (final entry in members)
        if (entry.pane.program != null &&
            ui.ImageFilter.isShaderFilterSupported &&
            entry.style.contrast != 0)
          entry,
    ];
    final existing = _contrasts[level];
    if (targets.isEmpty) {
      existing?.image.dispose();
      _contrasts[level] = null;
      return null;
    }
    final key = <Object?>[atlas];
    for (final entry in targets) {
      final haze = entry.haze;
      key
        ..add(entry.pane.rect.size)
        ..add(entry.style.blur)
        ..add(haze == null ? null : (_sampling(haze), entry.style.haze))
        ..add(_sampling(entry));
    }
    if (existing != null && listEquals(existing.key, key)) {
      return existing.image;
    }
    assert(() {
      LiquidGlassDebug.contrastBakes++;
      return true;
    }());
    final program = targets.first.pane.program!;
    if (!identical(_contrastProgram, program)) {
      _contrastShader?.dispose();
      _contrastProgram = program;
      _contrastShader = program.fragmentShader();
    }
    final shader = _contrastShader!;
    shader
      ..setImageSampler(0, atlas, filterQuality: FilterQuality.low)
      ..setImageSampler(1, atlas, filterQuality: FilterQuality.none);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    for (final (index, entry) in targets.indexed) {
      // Negative width activates the shader's 5-point contrast average pass.
      writeGlassUniformsToShape(
        shader,
        atlas,
        Offset.zero,
        _mappingOf(entry, dpPerPixel: 1),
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
    final image = picture.toImageSync(targets.length, 1);
    picture.dispose();
    existing?.image.dispose();
    _contrasts[level] = (image: image, key: key);
    return image;
  }

  void _publish(
    int pass,
    GlassCaptureEntry entry,
    ui.Image atlas, {
    required int captureId,
    ui.Image? contrastImage,
    Offset? contrastUv,
  }) {
    final storage = entry.toHost.storage;
    entry.pane.captureFrom(
      pass,
      atlas,
      _mappingOf(
        entry,
        dpPerPixel:
            1 /
            (devicePixelRatio * math.max(storage[0].abs(), storage[5].abs())),
        veil: entry.veil,
      ),
      identical(entry.root, this) || entry.usesLocalRoot
          ? BlendMode.srcOver
          : BlendMode.src,
      entry.style,
      contrastImage: contrastImage,
      contrastUv: contrastUv,
      captureId: captureId,
      slotTexels: entry.texels,
    );
  }

  GlassMapping _mappingOf(
    GlassCaptureEntry entry, {
    required double dpPerPixel,
    Color veil = _transparent,
  }) {
    final haze = entry.haze;
    return (
      sample: _sampling(entry),
      dpPerPixel: dpPerPixel,
      heldFrost: entry.heldFrost,
      haze: haze == null
          ? null
          : (sample: _sampling(haze), share: entry.style.haze),
      veil: veil,
    );
  }

  GlassSample _sampling(GlassCaptureEntry slot) {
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
}

typedef _Band = ({Rect rect, double sigma, List<Object?> drawn});
