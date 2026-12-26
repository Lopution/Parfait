import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../../core/platform/app_root_pipeline_owner.dart';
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

  final _atlases = <_Atlas>[];
  late final _contrast = GlassContrastBaker(_requestRecomposite);
  int _captureSeq = 0;
  bool _listeningMotion = false;

  var _panes = <LiquidGlassLayer>{};
  var _nextPanes = <LiquidGlassLayer>{};

  final _identity = Matrix4.identity();
  final _gatherPool = GlassMatrixPool();
  final _replay = LiquidGlassReplay();
  final _found = <GlassCaptureEntry>[];
  final _placed = <GlassCaptureEntry>[];
  final _members = <GlassCaptureEntry>[];
  final _snapshotMembers = <GlassCaptureEntry>[];
  final _classes = <Object, List<GlassCaptureEntry>>{};
  final _classListPool = <List<GlassCaptureEntry>>[];
  final _bandRects = <Rect>[];
  final _bands = <_Band>[];
  final _bandEntries = <List<GlassCaptureEntry>>[];
  final _drawnPool = <List<Object?>>[];
  final _opsPool = <List<GlassReplayOp>>[];

  void _requestRecomposite() {
    markNeedsAddToScene();
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  void _disarmMotionSettle() {
    if (!_listeningMotion) return;
    _listeningMotion = false;
    AppRootPipelineOwner.removeMotionListener(_onMotionChanged);
  }

  void _onMotionChanged() {
    if (AppRootPipelineOwner.isMotionActive) return;
    _disarmMotionSettle();
    if (_atlases.any((a) => a.deferred)) {
      _requestRecomposite();
    }
  }

  void _clearCaptures() {
    for (final pane in _panes) {
      pane.dropCaptured();
    }
    _panes.clear();
    _nextPanes.clear();
    for (final atlas in _atlases) {
      atlas.image.dispose();
    }
    _atlases.clear();
    _classListPool.clear();
    _drawnPool.clear();
    _opsPool.clear();
    _disarmMotionSettle();
    _contrast.dispose();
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
    _clearCaptures();
    super.dispose();
  }

  void _capture() {
    final pass = ++LiquidGlassLayer.activeHostPass;
    // When attached and no glass pane exists anywhere in the layer tree, skip
    // walking the layer tree and release any stale atlases/pictures in O(1).
    if (attached && LiquidGlassLayer.attachedCount == 0) {
      if (_panes.isNotEmpty || _atlases.isNotEmpty || _contrast.hasRetained) {
        _clearCaptures();
      }
      assert(() {
        LiquidGlassDebug.captures++;
        LiquidGlassDebug.lastCapture = (
          snapshots: 0,
          keptBands: 0,
          panes: const [],
        );
        return true;
      }());
      return;
    }
    _found.clear();
    _placed.clear();
    try {
      _gather(this, _identity, this, _identity, _identity, _found, 0);
      _nextPanes.clear();
      for (final entry in _found) {
        _nextPanes.add(entry.pane);
      }
      for (final pane in _panes) {
        if (!_nextPanes.contains(pane)) {
          pane.dropCaptured();
        }
      }
      final prevPanes = _panes;
      _panes = _nextPanes;
      _nextPanes = prevPanes..clear();

      for (final entry in _found) {
        if (_place(entry)) {
          _placed.add(entry);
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
      for (var index = 0; index < _placed.length; index++) {
        final entry = _placed[index];
        final group = entry.group;
        for (var beforeIndex = 0; beforeIndex < index; beforeIndex++) {
          final before = _placed[beforeIndex];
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
        _members.clear();
        _snapshotMembers.clear();
        for (final entry in _placed) {
          if (entry.level == level) {
            _members.add(entry);
            _snapshotMembers.add(entry);
            if (entry.haze case final haze?) {
              _snapshotMembers.add(haze);
            }
          }
        }
        final (:id, :atlas, :taken, :kept) = _snapshot(level, _snapshotMembers);
        if (taken) {
          snapshots++;
          keptBands += kept;
        }
        final contrastImage = _contrast.bake(level, id, atlas, _members);
        if (contrastImage != null) {
          anyContrast = true;
        }
        var contrastIndex = 0;
        for (final entry in _members) {
          entry.atlas = atlas;
          Offset? contrastUv;
          if (contrastImage != null &&
              entry.pane.program != null &&
              ui.ImageFilter.isShaderFilterSupported &&
              entry.style.contrast != 0) {
            contrastUv = Offset(
              (contrastIndex + 0.5) / contrastImage.width,
              0.5,
            );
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
      if (_atlases.any((a) => a.deferred)) {
        if (!_listeningMotion) {
          _listeningMotion = true;
          AppRootPipelineOwner.addMotionListener(_onMotionChanged);
        }
      } else {
        _disarmMotionSettle();
      }
      _contrast.finishPass(levels: levels, anyContrast: anyContrast);
      assert(() {
        LiquidGlassDebug.captures++;
        LiquidGlassDebug.lastCapture = (
          snapshots: snapshots,
          keptBands: keptBands,
          panes: [
            for (final entry in _placed)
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
    } finally {
      _found.clear();
      _placed.clear();
      _members.clear();
      _snapshotMembers.clear();
    }
  }

  void _gather(
    ContainerLayer layer,
    Matrix4 toHost,
    ContainerLayer root,
    Matrix4 rootToHost,
    Matrix4 toRoot,
    List<GlassCaptureEntry> found,
    int depth,
  ) {
    final inLocalRoot = root is LiquidGlassBoundaryLayer;
    final hostSlot = depth * 2;
    final rootSlot = hostSlot + 1;
    for (Layer? child = layer.firstChild; child != null;) {
      switch (child) {
        case final LiquidGlassLayer pane:
          final style = pane.style.toStandard();
          final storage = (inLocalRoot ? toRoot : toHost).storage;
          final stretch = math.max(storage[0].abs(), storage[5].abs());
          final entryToHost = identical(toHost, _identity)
              ? _identity
              : toHost.clone();
          final entryToRoot = identical(toRoot, toHost)
              ? entryToHost
              : identical(toRoot, _identity)
              ? _identity
              : toRoot.clone();
          final entryRootToHost = identical(rootToHost, _identity)
              ? _identity
              : identical(rootToHost, toHost)
              ? entryToHost
              : rootToHost.clone();
          found.add(
            GlassCaptureEntry(
              pane,
              pane.steadyFrost && stretch > 0
                  ? style.copyWith(
                      blur: style.blur / stretch,
                      hazeBlur: style.hazeBlur / stretch,
                    )
                  : style,
              entryToHost,
              entryToRoot,
              this,
              root,
              entryRootToHost,
              pane.group,
            ),
          );
        case final LiquidGlassBoundaryLayer boundary:
          final nextToHost = _gatherPool.compose(boundary, toHost, hostSlot);
          _gather(
            boundary,
            nextToHost,
            boundary,
            nextToHost,
            _identity,
            found,
            depth + 1,
          );
        case final ContainerLayer container:
          final nextToHost = _gatherPool.compose(container, toHost, hostSlot);
          final offscreen = glassDrawsOffscreen(container);
          _gather(
            container,
            nextToHost,
            offscreen ? container : root,
            offscreen ? toHost : rootToHost,
            offscreen
                ? nextToHost
                : inLocalRoot
                ? _gatherPool.compose(container, toRoot, rootSlot)
                : nextToHost,
            found,
            depth + 1,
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
    var classCount = 0;
    var bandIndex = 0;
    var opsCount = 0;
    try {
      for (final entry in members) {
        final key = entry.blurSigma == 0 ? entry : entry.blurSigma;
        var list = _classes[key];
        if (list == null) {
          if (classCount == _classListPool.length) {
            _classListPool.add(<GlassCaptureEntry>[]);
          }
          list = _classListPool[classCount++];
          _classes[key] = list;
        }
        list.add(entry);
      }
      double step(double extent) => (extent / _atlasStep).ceil() * _atlasStep;
      var top = 0.0;
      var atlasWidth = 0.0;
      for (final entries in _classes.values) {
        var bottom = 0.0;
        var width = 0.0;
        for (final entry in entries) {
          entry.place = Offset(0, top + bottom) & entry.texels;
          bottom += entry.texels.height;
          width = math.max(width, entry.texels.width);
        }
        final rect = Rect.fromLTWH(0, top, step(width), step(bottom));
        _bandRects.add(rect);
        atlasWidth = math.max(atlasWidth, rect.width);
        top = rect.bottom;
      }
      final size = Size(atlasWidth, top);
      final previous = level < _atlases.length ? _atlases[level] : null;
      final now = SchedulerBinding.instance.currentSystemFrameTimeStamp;
      // On >60Hz displays, pace heavily frosted (blurSigma > 0) levels to ~60Hz
      // during active motion while keeping unblurred lenses at full refresh and
      // scheduling an exact recapture as soon as motion settles.
      if (previous != null &&
          AppRootPipelineOwner.isMotionActive &&
          previous.image.width == size.width &&
          previous.image.height == size.height &&
          previous.baseColor == backdropBaseColor &&
          canReuseGlassFrosted(
            previous.frostedLayout,
            previous.capturedAt,
            members,
            now,
          )) {
        final layout = previous.frostedLayout!;
        for (var i = 0; i < members.length; i++) {
          members[i].veil = layout[i].veil;
        }
        previous.deferred = true;
        return (id: previous.id, atlas: previous.image, taken: false, kept: 0);
      }
      var rectIndex = 0;
      for (final entries in _classes.values) {
        final rect = _bandRects[rectIndex++];
        final sigma = entries.first.blurSigma;
        if (bandIndex == _drawnPool.length) {
          _drawnPool.add(<Object?>[]);
        }
        final drawn = _drawnPool[bandIndex++]
          ..add(sigma)
          ..add(rect.size);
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
          if (opsCount == _opsPool.length) {
            _opsPool.add(<GlassReplayOp>[]);
          }
          final ops = _opsPool[opsCount++];
          entry
            ..veil = _replay.run(drawn, ops, entry)
            ..replayOps = ops;
        }
        _bands.add((rect: rect, sigma: sigma, drawn: drawn));
        _bandEntries.add(entries);
      }
      final last = previous?.bands ?? const <_Band>[];
      if (previous != null &&
          previous.image.width == size.width &&
          previous.image.height == size.height &&
          _bandsMatch(_bands, last)) {
        previous
          ..baseColor = backdropBaseColor
          ..capturedAt = now
          ..frostedLayout = snapshotGlassFrostedLayout(members)
          ..deferred = false;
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
      for (var index = 0; index < _bands.length; index++) {
        final band = _bands[index];
        final old = carry ? _findMatchingBand(last, band.drawn) : null;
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
          final entries = _bandEntries[index];
          final sigma = band.sigma;
          if (sigma == 0 && entries.length == 1) {
            _paintBandEntry(canvas, entries.first, entries.first.place);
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
            for (final entry in entries) {
              _paintBandEntry(
                bandCanvas,
                entry,
                entry.place.shift(-band.rect.topLeft),
              );
            }
            final picture = bandRecorder.endRecording();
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
      }
      final picture = recorder.endRecording();
      final image = picture.toImageSync(
        size.width.toInt(),
        size.height.toInt(),
      );
      picture.dispose();
      final savedBands = [
        for (final band in _bands)
          (
            rect: band.rect,
            sigma: band.sigma,
            drawn: List<Object?>.of(band.drawn),
          ),
      ];
      final nextId = ++_captureSeq;
      final nextAtlas = _Atlas(
        id: nextId,
        image: image,
        bands: savedBands,
        baseColor: backdropBaseColor,
        frostedLayout: snapshotGlassFrostedLayout(members),
        capturedAt: now,
      );
      if (previous == null) {
        _atlases.add(nextAtlas);
      } else {
        previous.image.dispose();
        _atlases[level] = nextAtlas;
      }
      return (id: nextId, atlas: image, taken: true, kept: kept);
    } finally {
      for (final entry in members) {
        entry.replayOps = null;
      }
      for (var i = 0; i < opsCount; i++) {
        _opsPool[i].clear();
      }
      for (var i = 0; i < bandIndex; i++) {
        _drawnPool[i].clear();
      }
      for (var i = 0; i < classCount; i++) {
        _classListPool[i].clear();
      }
      _classes.clear();
      _bandRects.clear();
      _bands.clear();
      _bandEntries.clear();
    }
  }

  void _paintBandEntry(Canvas canvas, GlassCaptureEntry entry, Rect place) {
    canvas
      ..save()
      ..clipRect(place);
    if (backdropBaseColor case final baseFill?
        when identical(entry.root, this) || entry.usesLocalRoot) {
      canvas.drawRect(place, Paint()..color = baseFill);
    }
    canvas
      ..translate(place.left, place.top)
      ..scale(entry.texelsPerDp)
      ..translate(-entry.slot.left, -entry.slot.top);
    if (!entry.usesLocalRoot && !entry.rootToHost.isIdentity()) {
      canvas.transform(entry.rootToHost.storage);
    }
    replayGlassOps(canvas, entry.replayOps!);
    canvas.restore();
  }

  static bool _bandsMatch(List<_Band> bands, List<_Band> last) {
    if (last.length != bands.length) return false;
    for (var i = 0; i < bands.length; i++) {
      if (bands[i].rect != last[i].rect ||
          !listEquals(bands[i].drawn, last[i].drawn)) {
        return false;
      }
    }
    return true;
  }

  static _Band? _findMatchingBand(List<_Band> last, List<Object?> drawn) {
    for (var i = 0; i < last.length; i++) {
      if (listEquals(last[i].drawn, drawn)) return last[i];
    }
    return null;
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
      glassMappingOf(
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
}

typedef _Band = ({Rect rect, double sigma, List<Object?> drawn});

final class _Atlas {
  _Atlas({
    required this.id,
    required this.image,
    required this.bands,
    required this.baseColor,
    required this.frostedLayout,
    required this.capturedAt,
  });

  final int id;
  final ui.Image image;
  final List<_Band> bands;
  Color? baseColor;
  List<GlassFrostedSlot>? frostedLayout;
  Duration capturedAt;
  bool deferred = false;
}
