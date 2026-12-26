import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'liquid_glass_geometry.dart';
import 'liquid_glass_style.dart';

const _transparent = Color(0x00000000);
const _black = Color(0xFF000000);
const _white = Color(0xFFFFFFFF);

/// Backward-compatible alias for `liftable_chrome.dart` and existing tests.
typedef LiquidGlassPaneLayer = LiquidGlassLayer;

/// Snapshot diagnostics captured by [LiquidGlassHostLayer] in debug builds.
typedef LiquidGlassCapture = ({
  int snapshots,
  int keptBands,
  List<
    ({
      Rect pane,
      Rect slot,
      Rect place,
      double scale,
      int level,
      ui.Image atlas,
    })
  >
  panes,
});

/// Debug counters and switches inspected by glass engine tests.
abstract final class LiquidGlassDebug {
  static LiquidGlassCapture? lastCapture;
  static int captures = 0;

  /// Active panes currently holding a captured picture/shader.
  static int heldCaptures = 0;
  static int atlasRecorders = 0;
  static int lookRecomputes = 0;
  static int mappingExpansions = 0;
  static int contrastBakes = 0;
  static bool? carryBandsOverride;
  static bool? skipRimOverride;

  static void reset() {
    lastCapture = null;
    captures = 0;
    heldCaptures = 0;
    atlasRecorders = 0;
    lookRecomputes = 0;
    mappingExpansions = 0;
    contrastBakes = 0;
    carryBandsOverride = null;
    skipRimOverride = null;
  }
}

/// Singleton lazy loader for `shaders/liquid_glass.frag`.
///
/// Compiles on first glass pane demand (zero cold-start pipeline stall).
abstract final class LiquidGlassProgram {
  static const String assetPath = 'shaders/liquid_glass.frag';

  static ui.FragmentProgram? _program;
  static Future<void>? _loading;
  static var _failed = false;
  static final Set<VoidCallback> _waiting = <VoidCallback>{};

  static ui.FragmentProgram? get current => _program;

  /// Lazily requests the shader program when Impeller shader filters are active.
  static ui.FragmentProgram? request(VoidCallback onLoaded) {
    if (_program != null ||
        _failed ||
        !ui.ImageFilter.isShaderFilterSupported) {
      return _program;
    }
    _waiting.add(onLoaded);
    _loading ??= _load(reportError: true);
    return null;
  }

  static void forget(VoidCallback onLoaded) => _waiting.remove(onLoaded);

  /// Explicitly loads the shader asset (used by tests verifying shader loading).
  static Future<void> warmUp() {
    if (_program != null) return Future<void>.value();
    _failed = false;
    return _loading ??= _load(reportError: false);
  }

  static Future<void> _load({required bool reportError}) async {
    try {
      final program = await ui.FragmentProgram.fromAsset(assetPath);
      _program = program;
      _loading = null;
      final waiting = _waiting.toList();
      _waiting.clear();
      for (final cb in waiting) {
        cb();
      }
    } on Object catch (error, stack) {
      _loading = null;
      if (reportError) {
        _failed = true;
        _waiting.clear();
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stack,
            library: 'liquid glass',
          ),
        );
      }
    }
  }
}

/// Atlas slot coordinates (`uSample` and `uClamp`) for one pane read.
typedef GlassSample = ({Offset origin, Offset step, Rect centers});

const GlassSample _noSample = (
  origin: Offset.zero,
  step: Offset(1, 1),
  centers: Rect.zero,
);

/// Full capture mapping (`uSample` through `uVeil` in `liquid_glass.frag`).
typedef GlassMapping = ({
  GlassSample sample,
  double dpPerPixel,
  double heldFrost,
  ({GlassSample sample, double share})? haze,
  Color veil,
});

/// Cached pixel-snapped slot placement retained across `hold` frames.
typedef GlassPlacement = ({
  Rect slot,
  Size texels,
  double texelsPerDp,
  double heldFrost,
  double blurSigma,
});

/// Writes shader uniforms `uSize` through `uShape` (33 floats) directly to
/// [shader] and returns the next float slot index (`33`).
int writeGlassUniformsToShape(
  ui.FragmentShader shader,
  ui.Image atlas,
  Offset frame,
  GlassMapping mapping,
  Size pane,
  LiquidGlassStyle style,
) {
  assert(() {
    LiquidGlassDebug.mappingExpansions++;
    return true;
  }());
  var i = 0;
  void writeSample(GlassSample sample) {
    shader
      ..setFloat(i++, sample.origin.dx)
      ..setFloat(i++, sample.origin.dy)
      ..setFloat(i++, sample.step.dx)
      ..setFloat(i++, sample.step.dy)
      ..setFloat(i++, sample.centers.left)
      ..setFloat(i++, sample.centers.top)
      ..setFloat(i++, sample.centers.right)
      ..setFloat(i++, sample.centers.bottom);
  }

  final (:sample, :dpPerPixel, :heldFrost, :haze, :veil) = mapping;
  shader
    ..setFloat(i++, atlas.width.toDouble())
    ..setFloat(i++, atlas.height.toDouble())
    ..setFloat(i++, frame.dx)
    ..setFloat(i++, frame.dy)
    ..setFloat(i++, 1)
    ..setFloat(i++, 1);
  writeSample(sample);
  shader
    ..setFloat(i++, dpPerPixel)
    ..setFloat(i++, heldFrost);
  writeSample(haze?.sample ?? _noSample);
  shader
    ..setFloat(i++, haze?.share ?? 0)
    ..setFloat(i++, veil.r)
    ..setFloat(i++, veil.g)
    ..setFloat(i++, veil.b)
    ..setFloat(i++, veil.a)
    ..setFloat(i++, pane.width)
    ..setFloat(i++, pane.height)
    ..setFloat(i++, style.bevel)
    ..setFloat(i++, style.blur);
  return i;
}

const int _kLookGlowCenterX = 62;
const int _kLookGlowCenterY = 63;
const int _kLookGlowStrength = 64;
const int _kLookGlowReach = 66;
const int _kLookGlowWash = 67;

/// Leaf compositing layer drawing one glass pane from its host-published atlas.
///
/// Emits zero `BackdropFilterLayer` nodes; disposes its picture and fragment
/// shader whenever hidden, detached, or left outside the host's reach.
class LiquidGlassLayer extends Layer {
  /// Monotonic capture pass counter advanced by `LiquidGlassHostLayer`.
  static int activeHostPass = 0;

  static int _attachedCount = 0;

  /// Number of [LiquidGlassLayer] instances currently attached to a layer tree.
  static int get attachedCount => _attachedCount;

  static int _skipped = 0;

  /// Runs [capture] with glass panes omitted from scene building (for offscreen
  /// snapshots where panes would lack a backdrop).
  static T withoutPanes<T>(T Function() capture) {
    _skipped++;
    try {
      return capture();
    } finally {
      _skipped--;
    }
  }

  ui.FragmentProgram? program;
  Rect rect = Rect.zero;
  PlacedGlassShape shape = PlacedGlassCorners(
    Rect.zero,
    BorderRadius.zero,
    null,
  );
  LiquidGlassStyle style = const LiquidGlassStyle(tint: _transparent);
  LiquidGlassGlow glow = LiquidGlassGlow.none;
  Rect? hold;
  double? holdFrost;
  bool steadyFrost = false;
  Object? group;
  double fade = 1;

  /// Retained slot placements owned by the enclosing `LiquidGlassHostLayer`.
  GlassPlacement? heldPlacement;
  GlassPlacement? heldHazePlacement;

  ui.Picture? _frost;
  (Rect, PlacedGlassShape, LiquidGlassStyle, double)? _frostKey;

  int _capturedPass = -1;
  ui.Picture? _captured;
  ui.FragmentShader? _captureShader;
  _LookInput? _lookKey;
  List<double>? _lookCache;
  Object? _baseCaptureKey;
  LiquidGlassGlow? _captureGlow;
  int _backdropVersion = 0;
  int? _debugCaptureId;
  Size? _debugSlotTexels;

  int get capturedPass => _capturedPass;
  ui.Picture? get capturedPicture => _captured;

  /// Equality key for higher-level glass panes sampling behind this layer:
  /// advances on backdrop, geometry, style, contrast, or fade changes while
  /// ignoring glow-only uniform ticks so Level 1 lenses reuse their atlas.
  Object get backdropKey => (this, _backdropVersion);

  @visibleForTesting
  Size? get debugCaptureSize => _debugSlotTexels;

  @visibleForTesting
  int? get debugCaptureId => _debugCaptureId;

  @override
  bool get alwaysNeedsAddToScene => true;

  @override
  void attach(Object owner) {
    super.attach(owner);
    _attachedCount++;
  }

  @override
  void detach() {
    _attachedCount--;
    super.detach();
  }

  @override
  void dispose() {
    _frost?.dispose();
    _frost = null;
    dropCaptured();
    super.dispose();
  }

  @override
  void addToScene(ui.SceneBuilder builder) {
    if (_skipped > 0) {
      return;
    }
    if (_capturedPass == activeHostPass) {
      if (_captured case final picture?) {
        builder.addPicture(Offset.zero, picture);
      }
      return;
    }
    dropCaptured();
    _addFrost(builder);
  }

  void _addFrost(ui.SceneBuilder builder) {
    final key = (rect, shape, style, fade);
    if (_frost == null || key != _frostKey) {
      _frost?.dispose();
      _frost = _paintFrost();
      _frostKey = key;
    }
    shape.pushClip(builder);
    builder.addPicture(Offset.zero, _frost!);
    builder.pop();
  }

  _LookInput _lookInput(LiquidGlassStyle resolvedStyle) => (
    size: rect.size,
    geometry: shape.geometry,
    style: resolvedStyle,
    skipsRim: !kDebugMode || LiquidGlassDebug.skipRimOverride != false,
  );

  List<double> _cachedLook(_LookInput input) {
    if (_lookCache != null && _lookKey == input) {
      return _lookCache!;
    }
    assert(() {
      LiquidGlassDebug.lookRecomputes++;
      return true;
    }());
    _lookKey = input;
    return _lookCache = _look(input);
  }

  /// Publishes [atlas] and [mapping] into this pane for [pass].
  void captureFrom(
    int pass,
    ui.Image atlas,
    GlassMapping mapping,
    BlendMode blendMode,
    LiquidGlassStyle resolvedStyle, {
    ui.Image? contrastImage,
    Offset? contrastUv,
    int? captureId,
    Size? slotTexels,
  }) {
    _capturedPass = pass;
    _debugCaptureId = captureId;
    _debugSlotTexels = slotTexels;
    final useShader = program != null && ui.ImageFilter.isShaderFilterSupported;
    final activeProgram = useShader ? program : null;
    final look = _lookInput(resolvedStyle);
    final baseKey = (
      captureId ?? atlas,
      rect.topLeft,
      shape,
      blendMode,
      activeProgram,
      look,
      contrastImage,
      contrastUv,
      mapping,
      fade,
    );
    if (_captured != null &&
        _baseCaptureKey == baseKey &&
        _captureGlow == glow) {
      return;
    }
    final blend = fade < 1 ? BlendMode.srcOver : blendMode;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    if (activeProgram == null) {
      _frostFrom(canvas, atlas, mapping, blend, resolvedStyle);
    } else {
      final shader = _captureShader ??= activeProgram.fragmentShader();
      shader
        ..setImageSampler(0, atlas, filterQuality: FilterQuality.low)
        ..setImageSampler(
          1,
          contrastImage ?? atlas,
          filterQuality: FilterQuality.none,
        );
      final lookOffset = writeGlassUniformsToShape(
        shader,
        atlas,
        -rect.topLeft,
        mapping,
        rect.size,
        resolvedStyle,
      );
      final lookUniforms = _cachedLook(look);
      for (var i = 0; i < lookUniforms.length; i++) {
        shader.setFloat(lookOffset + i, lookUniforms[i]);
      }
      shader
        ..setFloat(lookOffset + _kLookGlowCenterX, glow.center.dx)
        ..setFloat(lookOffset + _kLookGlowCenterY, glow.center.dy)
        ..setFloat(lookOffset + _kLookGlowStrength, glow.strength)
        ..setFloat(lookOffset + _kLookGlowReach, glow.reach)
        ..setFloat(lookOffset + _kLookGlowWash, glow.wash);
      final tailOffset = lookOffset + lookUniforms.length;
      shader
        ..setFloat(tailOffset, contrastUv?.dx ?? 0)
        ..setFloat(tailOffset + 1, contrastUv?.dy ?? 0)
        ..setFloat(tailOffset + 2, fade);
      final paint = Paint()
        ..shader = shader
        ..blendMode = blend;
      shape.draw(canvas, paint);
    }
    _hold(recorder.endRecording());
    if (_baseCaptureKey != baseKey) {
      _baseCaptureKey = baseKey;
      _backdropVersion++;
    }
    _captureGlow = glow;
  }

  /// Skia / non-shader fallback frosting from the pre-blurred [atlas] slot.
  void _frostFrom(
    Canvas canvas,
    ui.Image atlas,
    GlassMapping mapping,
    BlendMode blendMode,
    LiquidGlassStyle resolvedStyle,
  ) {
    canvas.save();
    shape.clip(canvas);
    final saturate = ColorFilter.matrix(
      glassOpticsMatrix(resolvedStyle.saturation, resolvedStyle.brightness),
    );
    void drawSlot(GlassSample sample, Paint paint) => canvas.drawImageRect(
      atlas,
      Rect.fromLTWH(
        -sample.origin.dx / sample.step.dx,
        -sample.origin.dy / sample.step.dy,
        rect.width / sample.step.dx,
        rect.height / sample.step.dy,
      ),
      rect,
      paint
        ..filterQuality = FilterQuality.low
        ..colorFilter = saturate,
    );
    drawSlot(
      mapping.sample,
      Paint()
        ..color = Color.fromRGBO(0, 0, 0, fade)
        ..blendMode = blendMode,
    );
    if (mapping.haze case (:final sample, :final share) when share > 0) {
      drawSlot(sample, Paint()..color = Color.fromRGBO(0, 0, 0, share * fade));
    }
    final veil = mapping.veil;
    if (veil.a > 0) {
      canvas.drawPaint(Paint()..color = veil.withValues(alpha: veil.a * fade));
    }
    _drawFrost(canvas, overCapture: true, activeStyle: resolvedStyle);
    canvas.restore();
  }

  /// Marks this pane invisible for [pass] and releases retained GPU resources.
  void captureNothing(int pass) {
    _capturedPass = pass;
    dropCaptured();
  }

  /// Releases captured picture and fragment shader so hidden panes never pin
  /// old atlases in GPU memory.
  void dropCaptured() {
    _hold(null);
    _baseCaptureKey = null;
    _captureGlow = null;
    _backdropVersion++;
    _debugCaptureId = null;
    _debugSlotTexels = null;
    _captureShader?.dispose();
    _captureShader = null;
  }

  void _hold(ui.Picture? captured) {
    assert(() {
      if ((captured == null) != (_captured == null)) {
        LiquidGlassDebug.heldCaptures += captured == null ? -1 : 1;
      }
      return true;
    }());
    _captured?.dispose();
    _captured = captured;
  }

  ui.Picture _paintFrost() {
    final recorder = ui.PictureRecorder();
    _drawFrost(Canvas(recorder), activeStyle: style);
    return recorder.endRecording();
  }

  void _drawFrost(
    Canvas canvas, {
    bool overCapture = false,
    required LiquidGlassStyle activeStyle,
  }) {
    final tint = activeStyle.tint;
    final fill = Paint()
      ..color = tint.withValues(
        alpha: (overCapture ? tint.a : math.min(1.0, tint.a + 0.2)) * fade,
      );
    final rim = activeStyle.rim * fade;
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          _white.withValues(alpha: rim),
          _white.withValues(alpha: rim * 0.15),
          _white.withValues(alpha: rim * 0.5),
        ],
      ).createShader(rect);
    final hairline = Paint()
      ..style = PaintingStyle.stroke
      ..color = _black.withValues(
        alpha:
            (activeStyle.hairline + activeStyle.effectiveHairlineSide) *
            0.5 *
            0.3 *
            fade,
      );
    shape
      ..draw(canvas, fill)
      ..stroke(canvas, stroke, activeStyle.rimWidth)
      ..stroke(canvas, hairline, kGlassHairlineWidth);
    final geometry = shape.geometry;
    geometry.rim
        ?.scale(fade)
        .paintShine(canvas, rect, geometry.corners.topLeft.x);
  }
}

typedef _LookInput = ({
  Size size,
  GlassGeometry geometry,
  LiquidGlassStyle style,
  bool skipsRim,
});

List<double> _look(_LookInput input) {
  final (:size, :geometry, :style, :skipsRim) = input;
  final (:corners, :rim, :inscribed) = geometry;
  final inner = !skipsRim || inscribed == null
      ? Rect.zero
      : liquidGlassInner(
          inscribed.$1,
          inscribed.$2,
          size,
          style,
          shine: rim != null,
        );
  final values = <double>[
    corners.topLeft.x,
    corners.topRight.x,
    corners.bottomRight.x,
    corners.bottomLeft.x,
    ...liquidGlassCornerCurves(size, corners),
    style.refraction,
    style.saturation,
    style.brightness,
    style.tint.r,
    style.tint.g,
    style.tint.b,
    style.tint.a,
    style.rim,
    style.rimWidth,
    style.endShade,
    0.0, // _kLookGlowCenterX
    0.0, // _kLookGlowCenterY
    0.0, // _kLookGlowStrength
    style.contrast,
    0.0, // _kLookGlowReach
    0.0, // _kLookGlowWash
    style.hairline,
    style.dispersion,
    style.rimBlur,
    style.ground.r,
    style.ground.g,
    style.ground.b,
    style.rimTail,
    style.rimFocus,
    style.rimAdded,
    style.effectiveHairlineSide,
    0.0,
    ...rim?.uniforms(size, corners.topLeft.x) ?? kGlassNoShine,
    ...kGlassNoGoo,
    inner.left,
    inner.top,
    inner.right,
    inner.bottom,
  ];
  assert(values[_kLookGlowStrength + 1] == style.contrast);
  return values;
}

/// Keeps descendant panes on one capture level (iOS `GlassEffectContainer`),
/// preventing neighboring controls in the same group from sampling each other.
/// Groups passing the same [shared] token merge across separate subtrees.
class LiquidGlassGroup extends InheritedWidget {
  const LiquidGlassGroup({super.key, this.shared, required super.child});

  final Object? shared;

  static Object? of(BuildContext context) {
    final element = context
        .getElementForInheritedWidgetOfExactType<LiquidGlassGroup>();
    return (element?.widget as LiquidGlassGroup?)?.shared ?? element;
  }

  @override
  bool updateShouldNotify(LiquidGlassGroup oldWidget) =>
      !identical(shared, oldWidget.shared);
}

/// Transparent-root fade for glass subtrees with zero resting `OpacityLayer`:
/// - At `alpha == 0`: skips painting and releases layer.
/// - At `alpha == 255`: paints child directly with zero `OpacityLayer`.
/// - At `0 < alpha < 255`: pushes [LiquidGlassFadeLayer], which
///   `LiquidGlassHostLayer` treats as transparent rather than an offscreen root,
///   so descendant glass keeps live backdrop refraction while fading.
class LiquidGlassFade extends SingleChildRenderObjectWidget {
  const LiquidGlassFade({
    super.key,
    required this.opacity,
    this.alwaysIncludeSemantics = false,
    super.child,
  });

  final Animation<double> opacity;
  final bool alwaysIncludeSemantics;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLiquidGlassFade(
        opacity,
        alwaysIncludeSemantics: alwaysIncludeSemantics,
      );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderLiquidGlassFade)
      ..opacity = opacity
      ..alwaysIncludeSemantics = alwaysIncludeSemantics;
  }
}

class _RenderLiquidGlassFade extends RenderProxyBox {
  _RenderLiquidGlassFade(this._opacity, {required bool alwaysIncludeSemantics})
    : _alwaysIncludeSemantics = alwaysIncludeSemantics;

  final _layer = LayerHandle<LiquidGlassFadeLayer>();

  Animation<double> _opacity;
  set opacity(Animation<double> value) {
    if (value == _opacity) {
      return;
    }
    if (attached) {
      _opacity.removeListener(_handleOpacity);
      value.addListener(_handleOpacity);
    }
    _opacity = value;
    _handleOpacity();
  }

  bool _alwaysIncludeSemantics;
  set alwaysIncludeSemantics(bool value) {
    if (value == _alwaysIncludeSemantics) {
      return;
    }
    _alwaysIncludeSemantics = value;
    markNeedsSemanticsUpdate();
  }

  int get _alpha =>
      ui.Color.getAlphaFromOpacity(_opacity.value.clamp(0.0, 1.0));

  late bool _visible = _alpha != 0;
  late bool _compositing = _alpha > 0 && _alpha < 255;

  void _handleOpacity() {
    final alpha = _alpha;
    final nextCompositing = alpha > 0 && alpha < 255;
    if (nextCompositing != _compositing) {
      _compositing = nextCompositing;
      markNeedsCompositingBitsUpdate();
    }
    markNeedsPaint();
    final visible = alpha != 0;
    if (visible != _visible) {
      _visible = visible;
      markNeedsSemanticsUpdate();
    }
  }

  @override
  bool get alwaysNeedsCompositing => child != null && _compositing;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _opacity.addListener(_handleOpacity);
    _handleOpacity();
  }

  @override
  void detach() {
    _opacity.removeListener(_handleOpacity);
    super.detach();
  }

  @override
  void dispose() {
    _layer.layer = null;
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final alpha = _alpha;
    if (child == null || alpha == 0) {
      _layer.layer = null;
      return;
    }
    if (alpha >= 255) {
      _layer.layer = null;
      super.paint(context, offset);
      return;
    }
    final layer = _layer.layer ??= LiquidGlassFadeLayer();
    layer
      ..alpha = alpha
      ..offset = offset;
    context.pushLayer(layer, super.paint, Offset.zero);
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_visible || _alwaysIncludeSemantics) {
      super.visitChildrenForSemantics(visitor);
    }
  }
}

/// Marker [OpacityLayer] pushed only at intermediate opacity (`0 < alpha < 255`)
/// so [LiquidGlassHostLayer] lets descendant glass sample behind the fade.
class LiquidGlassFadeLayer extends OpacityLayer {}

/// Modal barrier scrim whose uniform color is forwarded to shader `uVeil`
/// rather than forcing per-frame glass recaptures while the scrim fades.
class LiquidGlassVeil extends SingleChildRenderObjectWidget {
  const LiquidGlassVeil({super.key, required this.color, super.child});

  final Animation<Color?> color;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLiquidGlassVeil(color);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderLiquidGlassVeil).color = color;
  }
}

class _RenderLiquidGlassVeil extends RenderProxyBox {
  _RenderLiquidGlassVeil(this._color);

  final _layer = LayerHandle<LiquidGlassVeilLayer>();

  Animation<Color?> _color;
  set color(Animation<Color?> value) {
    if (value == _color) {
      return;
    }
    if (attached) {
      _color.removeListener(markNeedsPaint);
      value.addListener(markNeedsPaint);
    }
    _color = value;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _color.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _color.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void dispose() {
    _layer.layer = null;
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final color = _color.value;
    if (color == null || color.a == 0) {
      _layer.layer = null;
    } else {
      final layer = _layer.layer ??= LiquidGlassVeilLayer();
      layer
        ..color = color
        ..rect = offset & size;
      context.pushLayer(
        layer,
        (context, _) =>
            context.canvas.drawRect(layer.rect, Paint()..color = color),
        Offset.zero,
      );
    }
    super.paint(context, offset);
  }
}

/// Uniform veil layer recognized by `LiquidGlassHostLayer` for `uVeil`.
class LiquidGlassVeilLayer extends ContainerLayer {
  Color color = _transparent;
  Rect rect = Rect.zero;
}

/// Scopes descendant glass capture to an opaque route's local coordinate space
/// so translating the route during slide transitions reuses cached atlases and
/// contrast bakes while overlays above continue sampling across the boundary.
class LiquidGlassCaptureBoundary extends SingleChildRenderObjectWidget {
  const LiquidGlassCaptureBoundary({
    super.key,
    this.enabled = true,
    super.child,
  });

  final bool enabled;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLiquidGlassCaptureBoundary(enabled: enabled);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderLiquidGlassCaptureBoundary).enabled = enabled;
  }
}

class _RenderLiquidGlassCaptureBoundary extends RenderProxyBox {
  _RenderLiquidGlassCaptureBoundary({required bool enabled})
    : _enabled = enabled;

  final _layer = LayerHandle<LiquidGlassBoundaryLayer>();

  bool _enabled;
  set enabled(bool value) {
    if (value == _enabled) return;
    _enabled = value;
    if (!value) _layer.layer = null;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _enabled;

  @override
  void dispose() {
    _layer.layer = null;
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_enabled) {
      _layer.layer = null;
      super.paint(context, offset);
      return;
    }
    final layer = _layer.layer ??= LiquidGlassBoundaryLayer();
    layer
      ..offset = offset
      ..bounds = Offset.zero & size;
    context.pushLayer(layer, super.paint, Offset.zero);
  }
}

/// Local glass capture root pushed by [LiquidGlassCaptureBoundary].
class LiquidGlassBoundaryLayer extends OffsetLayer {
  Rect bounds = Rect.zero;
}

/// Suppresses GPU translucency in a subtree (outgoing branch transitions or
/// inert covered bars).
class LiquidGlassSuppressionScope extends InheritedWidget {
  const LiquidGlassSuppressionScope({
    super.key,
    required this.suppressed,
    required super.child,
  });

  final bool suppressed;

  static bool isSuppressedOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<LiquidGlassSuppressionScope>()
          ?.suppressed ??
      false;

  @override
  bool updateShouldNotify(LiquidGlassSuppressionScope oldWidget) =>
      oldWidget.suppressed != suppressed;
}
