import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Singleton loader for Parfait's local-downsampled optical liquid glass shader.
///
/// Loads `shaders/liquid_glass.frag` once and notifies mounted glass panes so
/// they upgrade from the blurred-image frame-0 fallback to the full optical
/// shader as soon as compilation finishes.
abstract final class LiquidGlassProgram {
  static const String assetPath = 'shaders/liquid_glass.frag';

  static ui.FragmentProgram? _program;
  static Future<void>? _loading;
  static final List<VoidCallback> _listeners = <VoidCallback>[];

  static ui.FragmentProgram? get current => _program;

  static Future<void> warmUp() {
    if (_program != null) return Future<void>.value();
    return _loading ??= _load();
  }

  static Future<void> _load() async {
    try {
      _program = await ui.FragmentProgram.fromAsset(assetPath);
      final snapshot = List<VoidCallback>.of(_listeners);
      for (final cb in snapshot) {
        cb();
      }
    } on Object {
      // Allow retry if an isolated test harness had no shader bundle mounted.
      _loading = null;
    }
  }

  static void addListener(VoidCallback listener) {
    if (!_listeners.contains(listener)) _listeners.add(listener);
  }

  static void removeListener(VoidCallback listener) {
    _listeners.remove(listener);
  }
}

/// Zero-GPU-cost exclusion wrapper around a `LiquidGlassSurface` so local
/// backdrop capture stops strictly before the surface's own drop shadow.
class LiquidGlassSurfaceGroup extends SingleChildRenderObjectWidget {
  const LiquidGlassSurfaceGroup({
    super.key,
    required this.isGlass,
    required super.child,
  });

  final bool isGlass;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLiquidGlassSurfaceGroup(isGlass);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderLiquidGlassSurfaceGroup).isGlass = isGlass;
  }
}

class _RenderLiquidGlassSurfaceGroup extends RenderProxyBox {
  _RenderLiquidGlassSurfaceGroup(this._isGlass);

  bool _isGlass;
  set isGlass(bool value) {
    if (_isGlass == value) return;
    _isGlass = value;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _isGlass && child != null;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_isGlass || child == null) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    assert(needsCompositing);
    final groupLayer = layer is LiquidGlassSurfaceGroupLayer
        ? layer! as LiquidGlassSurfaceGroupLayer
        : LiquidGlassSurfaceGroupLayer();
    layer = groupLayer;
    context.pushLayer(groupLayer, super.paint, offset);
  }
}

/// Marker container layer separating a glass surface's own drop shadow from
/// the backdrop replayed into its local downsampled texture.
class LiquidGlassSurfaceGroupLayer extends ContainerLayer {
  @override
  void addToScene(ui.SceneBuilder builder) {
    addChildrenToScene(builder);
  }
}

/// Optical liquid glass pane layer painted in a single onscreen shader draw
/// over a local downscaled blurred backdrop published by `LiquidGlassHost`.
///
/// Emits zero `BackdropFilterLayer` nodes (avoiding Impeller's full-screen
/// 4x MSAA offscreen readback) while keeping live 120Hz updates across
/// intervening `RepaintBoundary` layers via [alwaysNeedsAddToScene].
class LiquidGlassPaneLayer extends ContainerLayer {
  Offset _offset = Offset.zero;
  Size _size = Size.zero;
  double _cornerRadius = 0;
  Color _tintColor = const Color(0x88FFFFFF);
  Color _rimColor = const Color(0x18000000);
  double _rimWidth = 0.75;
  bool _isDark = false;
  double _blurSigma = 8.5;
  double _refractionDepth = 13.0;
  double _bevelWidth = 13.0;
  ui.FragmentProgram? _shaderProgram;

  // Non-owning transient backdrop handle published by `LiquidGlassHost`.
  int _backdropCaptureId = -1;
  ui.Image? _backdropImage;
  Offset _uvOffset = Offset.zero;
  Offset _uvScale = Offset.zero;

  // Owned GPU resources disposed on replacement and in [dispose].
  ui.FragmentShader? _shader;
  ui.FragmentProgram? _shaderOwnerProgram;
  ui.Picture? _picture;
  int _pictureKey = 0;

  Offset get offset => _offset;
  Size get size => _size;
  double get blurSigma => _blurSigma;
  double get refractionDepth => _refractionDepth;

  @visibleForTesting
  Size? get debugCaptureSize => _backdropImage == null
      ? null
      : Size(
          _backdropImage!.width.toDouble(),
          _backdropImage!.height.toDouble(),
        );

  @visibleForTesting
  int? get debugCaptureId =>
      _backdropCaptureId >= 0 ? _backdropCaptureId : null;

  @override
  bool get alwaysNeedsAddToScene => true;

  void configure({
    required Offset offset,
    required Size size,
    required double cornerRadius,
    required Color tintColor,
    required Color rimColor,
    required double rimWidth,
    required bool isDark,
    required double blurSigma,
    required double refractionDepth,
    required double bevelWidth,
    required ui.FragmentProgram? shaderProgram,
  }) {
    _offset = offset;
    _size = size;
    _cornerRadius = cornerRadius;
    _tintColor = tintColor;
    _rimColor = rimColor;
    _rimWidth = rimWidth;
    _isDark = isDark;
    _blurSigma = blurSigma;
    _refractionDepth = refractionDepth;
    _bevelWidth = bevelWidth;
    _shaderProgram = shaderProgram;
  }

  /// Publishes a host-owned local backdrop image for this frame's `addToScene`.
  /// Must not call `markNeedsAddToScene` (`alwaysNeedsAddToScene` is true).
  void updateBackdrop({
    required int captureId,
    required ui.Image image,
    required Offset uvOffset,
    required Offset uvScale,
  }) {
    _backdropCaptureId = captureId;
    _backdropImage = image;
    _uvOffset = uvOffset;
    _uvScale = uvScale;
  }

  void clearBackdrop() {
    _backdropCaptureId = -1;
    _backdropImage = null;
    _uvOffset = Offset.zero;
    _uvScale = Offset.zero;
  }

  ui.FragmentShader? _ensureShader() {
    final program = _shaderProgram;
    if (program == null) return null;
    if (_shader != null && identical(_shaderOwnerProgram, program)) {
      return _shader;
    }
    _shader?.dispose();
    _shader = program.fragmentShader();
    _shaderOwnerProgram = program;
    return _shader;
  }

  ui.Picture _ensurePicture() {
    final hasBackdrop = _backdropImage != null;
    final key = Object.hash(
      _size,
      _cornerRadius,
      _tintColor,
      _rimColor,
      _rimWidth,
      _isDark,
      _refractionDepth,
      _bevelWidth,
      identityHashCode(_shaderProgram),
      hasBackdrop ? _backdropCaptureId : -1,
      _uvOffset,
      _uvScale,
    );
    if (_picture != null && _pictureKey == key) return _picture!;
    _picture?.dispose();

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Offset.zero & _size);
    final rect = Offset.zero & _size;
    final backdrop = _backdropImage;
    final shader = backdrop != null ? _ensureShader() : null;

    if (backdrop != null && shader != null) {
      shader
        ..setFloat(0, _size.width)
        ..setFloat(1, _size.height)
        ..setFloat(2, _uvOffset.dx)
        ..setFloat(3, _uvOffset.dy)
        ..setFloat(4, _uvScale.dx)
        ..setFloat(5, _uvScale.dy)
        ..setFloat(6, _cornerRadius)
        ..setFloat(7, _refractionDepth)
        ..setFloat(8, _bevelWidth)
        ..setFloat(9, _rimWidth)
        ..setFloat(10, _tintColor.r)
        ..setFloat(11, _tintColor.g)
        ..setFloat(12, _tintColor.b)
        ..setFloat(13, _tintColor.a)
        ..setFloat(14, _rimColor.r)
        ..setFloat(15, _rimColor.g)
        ..setFloat(16, _rimColor.b)
        ..setFloat(17, _rimColor.a)
        ..setFloat(18, _isDark ? 1.0 : 0.0)
        ..setImageSampler(0, backdrop, filterQuality: ui.FilterQuality.low);
      canvas.drawRect(rect, Paint()..shader = shader);
    } else {
      if (backdrop != null) {
        final w = backdrop.width.toDouble();
        final h = backdrop.height.toDouble();
        final src = Rect.fromLTWH(
          (_uvOffset.dx * w).clamp(0.0, w),
          (_uvOffset.dy * h).clamp(0.0, h),
          (_size.width * _uvScale.dx * w).clamp(0.0, w),
          (_size.height * _uvScale.dy * h).clamp(0.0, h),
        );
        if (!src.isEmpty) {
          canvas.drawImageRect(
            backdrop,
            src,
            rect,
            Paint()..filterQuality = ui.FilterQuality.low,
          );
        }
      }
      canvas.drawRect(rect, Paint()..color = _tintColor);
      if (_rimWidth > 0 && _rimColor.a > 0) {
        final r = math.min(
          _cornerRadius,
          math.min(_size.width, _size.height) * 0.5,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            rect.deflate(_rimWidth * 0.5),
            Radius.circular(r),
          ),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = _rimWidth
            ..color = _rimColor,
        );
      }
    }

    _picture = recorder.endRecording();
    _pictureKey = key;
    return _picture!;
  }

  @override
  void addToScene(ui.SceneBuilder builder) {
    if (!_size.isEmpty) {
      builder.addPicture(_offset, _ensurePicture());
    }
    addChildrenToScene(builder);
  }

  @override
  void dispose() {
    _backdropImage = null;
    _backdropCaptureId = -1;
    _picture?.dispose();
    _picture = null;
    _shader?.dispose();
    _shader = null;
    _shaderOwnerProgram = null;
    super.dispose();
  }
}
