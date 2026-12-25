import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../core/platform/app_root_pipeline_owner.dart';
import '../motion/hero_chrome.dart' show DirectFadeTransition;
import '../motion/motion_tokens.dart' show TickerModeWatch;
import '../pixiv_image.dart' show AspectFitBox;

/// Lightweight native image surface replacing `OctoImage` inside `PixivImage`.
///
/// Steady-state decoded images render a single [RawImage] with zero permanent
/// tickers, zero `OpacityLayer`s, zero inner `RepaintBoundary`, and zero
/// `LayoutBuilder` rebuilds during Hero flights. During an asynchronous cold
/// load fade-out, a transient placeholder overlay animates and unmounts as soon
/// as the fade completes (using direct color alpha for solid placeholders so no
/// `saveLayer` is allocated).
class PixivImageSurface extends StatefulWidget {
  const PixivImageSurface({
    super.key,
    required this.image,
    required this.placeholderColor,
    required this.errorBuilder,
    this.customPlaceholderBuilder,
    this.width,
    this.height,
    this.fillBoundedWidth = false,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.color,
    this.colorBlendMode,
    this.filterQuality = FilterQuality.low,
    this.gaplessPlayback = true,
    this.sizeToImage = false,
    this.fadeOutDuration = Duration.zero,
    this.fadeOutCurve = Curves.easeOut,
    this.onFirstFrame,
    this.onLoadSettled,
  });

  final ImageProvider image;
  final Color placeholderColor;
  final WidgetBuilder? customPlaceholderBuilder;
  final Widget Function(BuildContext context, Object error) errorBuilder;
  final double? width;
  final double? height;
  final bool fillBoundedWidth;
  final BoxFit fit;
  final Alignment alignment;
  final Color? color;
  final BlendMode? colorBlendMode;
  final FilterQuality filterQuality;
  final bool gaplessPlayback;
  final bool sizeToImage;
  final Duration fadeOutDuration;
  final Curve fadeOutCurve;
  final VoidCallback? onFirstFrame;
  final VoidCallback? onLoadSettled;

  @override
  State<PixivImageSurface> createState() => _PixivImageSurfaceState();
}

class _PixivImageSurfaceState extends State<PixivImageSurface>
    with TickerModeWatch {
  late final DisposableBuildContext<State<PixivImageSurface>>
  _scrollAwareContext = DisposableBuildContext<State<PixivImageSurface>>(this);
  ImageStream? _imageStream;
  ImageStreamListener? _listener;
  ImageInfo? _imageInfo;
  Object? _error;
  bool _currentResolved = false, _everResolved = false, _showFadeOut = false;
  bool _inResolve = false, _releasedOffscreen = false;
  bool _waitingMotionForRelease = false;
  int _releaseToken = 0;

  bool get _hasVisiblePlaceholder =>
      widget.customPlaceholderBuilder != null || widget.placeholderColor.a > 0;

  ImageStreamListener _getListener() => _listener ??= ImageStreamListener(
    _handleImageFrame,
    onError: _handleImageError,
    reportErrors: false,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_imageStream == null && tickersEnabled) _resolveImage();
  }

  void _setMotionReleaseWatch(bool on) {
    if (_waitingMotionForRelease == on) return;
    (_waitingMotionForRelease = on)
        ? AppRootPipelineOwner.addMotionListener(_onMotionSettledForRelease)
        : AppRootPipelineOwner.removeMotionListener(_onMotionSettledForRelease);
  }

  void _onMotionSettledForRelease() {
    if (AppRootPipelineOwner.isMotionActive) return;
    _setMotionReleaseWatch(false);
    if (mounted && !tickersEnabled) _releaseOffscreenNow();
  }

  void _clearImageInfo() {
    _imageInfo?.dispose();
    _imageInfo = null;
  }

  void _releaseOffscreenNow() {
    _stopListeningToStream();
    if (_imageInfo == null) return;
    setState(() {
      _clearImageInfo();
      _currentResolved = _showFadeOut = false;
      _releasedOffscreen = true;
    });
  }

  @override
  void didChangeTickerMode(bool enabled) {
    final token = ++_releaseToken;
    _setMotionReleaseWatch(false);
    if (enabled) {
      if (_imageStream == null && _error == null) {
        final wasReleased = _releasedOffscreen;
        _releasedOffscreen = false;
        _resolveImage();
        if (mounted && (wasReleased || _imageInfo != null || _error != null)) {
          setState(() {});
        }
      }
      return;
    }
    if (_imageInfo == null && _imageStream == null) return;
    // Wait past active transitions so outgoing branches never rebuild
    // mid-slide before unpinning VRAM.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || tickersEnabled || token != _releaseToken) return;
      if (AppRootPipelineOwner.isMotionActive) {
        _setMotionReleaseWatch(true);
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || tickersEnabled || token != _releaseToken) return;
        _releaseOffscreenNow();
      });
    });
  }

  @override
  void didUpdateWidget(PixivImageSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.fadeOutDuration == Duration.zero) _showFadeOut = false;
    if (widget.image == oldWidget.image) return;
    _everResolved = false;
    if (tickersEnabled) {
      _releasedOffscreen = false;
      _resolveImage();
      return;
    }
    _stopListeningToStream();
    _error = null;
    _currentResolved = false;
    if (!widget.gaplessPlayback) _clearImageInfo();
  }

  @override
  void reassemble() {
    _resolveImage();
    super.reassemble();
  }

  @override
  void dispose() {
    _setMotionReleaseWatch(false);
    _stopListeningToStream();
    _clearImageInfo();
    _scrollAwareContext.dispose();
    super.dispose();
  }

  void _resolveImage() {
    final oldStream = _imageStream;
    final provider = ScrollAwareImageProvider<Object>(
      context: _scrollAwareContext,
      imageProvider: widget.image,
    );
    _inResolve = true;
    try {
      final newStream = provider.resolve(ImageConfiguration.empty);
      if (newStream.key == oldStream?.key) {
        if (_imageInfo != null && !_currentResolved) {
          _currentResolved = true;
          widget.onFirstFrame?.call();
          widget.onLoadSettled?.call();
        }
        return;
      }
      _stopListeningToStream();
      _currentResolved = false;
      _error = null;
      _showFadeOut = false;
      if (!widget.gaplessPlayback) _clearImageInfo();
      _imageStream = newStream;
      newStream.addListener(_getListener());
    } finally {
      _inResolve = false;
    }
  }

  void _stopListeningToStream() {
    if (_listener case final listener?) _imageStream?.removeListener(listener);
    _imageStream = null;
  }

  void _handleImageFrame(ImageInfo imageInfo, bool synchronousCall) {
    final firstForCurrent = !_currentResolved;
    final hadPriorFrame = _imageInfo != null;
    final wasEverResolved = _everResolved;
    _imageInfo?.dispose();
    _imageInfo = imageInfo;
    _currentResolved = _everResolved = true;
    _error = null;
    if (firstForCurrent) {
      widget.onFirstFrame?.call();
      widget.onLoadSettled?.call();
      if (!synchronousCall &&
          !hadPriorFrame &&
          !wasEverResolved &&
          _hasVisiblePlaceholder &&
          widget.fadeOutDuration > Duration.zero) {
        _showFadeOut = true;
      }
    }
    if (!_inResolve && mounted) setState(() {});
  }

  void _handleImageError(Object exception, StackTrace? stackTrace) {
    _clearImageInfo();
    _currentResolved = _showFadeOut = false;
    _error = exception;
    widget.onLoadSettled?.call();
    if (!_inResolve && mounted) setState(() {});
  }

  void _onFadeComplete() {
    if (mounted && _showFadeOut) setState(() => _showFadeOut = false);
  }

  Widget _wrapBox(Widget child) {
    final boxed = widget.width != null || widget.height != null
        ? SizedBox(width: widget.width, height: widget.height, child: child)
        : child;
    return widget.fillBoundedWidth
        ? _ImageSurfaceBox(fillBoundedWidth: true, image: boxed)
        : boxed;
  }

  @override
  Widget build(BuildContext context) {
    if (_error case final error?) {
      return _wrapBox(widget.errorBuilder(context, error));
    }

    final info = _imageInfo;
    if (info == null) {
      return _wrapBox(
        widget.customPlaceholderBuilder?.call(context) ??
            ColoredBox(color: widget.placeholderColor),
      );
    }

    Widget image = ExcludeSemantics(
      child: RawImage(
        image: info.image,
        debugImageLabel: info.debugLabel,
        width: widget.width,
        height: widget.height,
        scale: info.scale,
        fit: widget.fit,
        alignment: widget.alignment,
        color: widget.color,
        colorBlendMode: widget.colorBlendMode,
        filterQuality: widget.filterQuality,
      ),
    );
    if (widget.sizeToImage) image = AspectFitBox(child: image);

    // Isolate the transient cold-load fade inside its own RepaintBoundary so
    // 120Hz dissolve frames never repaint the enclosing card's boundary, and
    // keep RawImage permanently in slot `false` so unmount never recreates it.
    final overlay =
        _showFadeOut &&
            widget.fadeOutDuration > Duration.zero &&
            _hasVisiblePlaceholder
        ? RepaintBoundary(
            child: _PlaceholderFadeOut(
              widget.fadeOutDuration,
              widget.fadeOutCurve,
              widget.placeholderColor,
              widget.customPlaceholderBuilder,
              _onFadeComplete,
            ),
          )
        : null;
    return _ImageSurfaceBox(
      fillBoundedWidth: widget.fillBoundedWidth,
      image: image,
      overlay: overlay,
    );
  }
}

/// Two-slot image box (`false` = image, `true` = optional transient fade-out
/// overlay) that tightens bounded widths when [fillBoundedWidth] is set and
/// keeps [image] mounted in place when [overlay] mounts/unmounts.
class _ImageSurfaceBox
    extends SlottedMultiChildRenderObjectWidget<bool, RenderBox> {
  const _ImageSurfaceBox({
    required this.fillBoundedWidth,
    required this.image,
    this.overlay,
  });

  final bool fillBoundedWidth;
  final Widget image;
  final Widget? overlay;

  @override
  Iterable<bool> get slots => const [false, true];
  @override
  Widget? childForSlot(bool slot) => slot ? overlay : image;
  @override
  _RenderImageSurfaceBox createRenderObject(BuildContext context) =>
      _RenderImageSurfaceBox(fillBoundedWidth);
  @override
  void updateRenderObject(
    BuildContext context,
    _RenderImageSurfaceBox renderObject,
  ) => renderObject.fillBoundedWidth = fillBoundedWidth;
}

class _RenderImageSurfaceBox extends RenderBox
    with SlottedContainerRenderObjectMixin<bool, RenderBox> {
  _RenderImageSurfaceBox(this._fillBoundedWidth);
  bool _fillBoundedWidth;
  set fillBoundedWidth(bool value) {
    if (_fillBoundedWidth == value) return;
    _fillBoundedWidth = value;
    markNeedsLayout();
  }

  RenderBox? get _image => childForSlot(false);
  RenderBox? get _overlay => childForSlot(true);

  BoxConstraints _effective(BoxConstraints c) =>
      _fillBoundedWidth && c.hasBoundedWidth ? c.tighten(width: c.maxWidth) : c;

  @override
  double computeMinIntrinsicWidth(double h) =>
      _image?.getMinIntrinsicWidth(h) ?? 0;
  @override
  double computeMaxIntrinsicWidth(double h) =>
      _image?.getMaxIntrinsicWidth(h) ?? 0;
  @override
  double computeMinIntrinsicHeight(double w) =>
      _image?.getMinIntrinsicHeight(w) ?? 0;
  @override
  double computeMaxIntrinsicHeight(double w) =>
      _image?.getMaxIntrinsicHeight(w) ?? 0;
  @override
  Size computeDryLayout(BoxConstraints c) =>
      _image?.getDryLayout(_effective(c)) ?? c.smallest;

  @override
  void performLayout() {
    final img = _image;
    size = img == null
        ? constraints.smallest
        : (img..layout(_effective(constraints), parentUsesSize: true)).size;
    _overlay?.layout(BoxConstraints.tight(size));
  }

  @override
  bool hitTestChildren(BoxHitTestResult r, {required Offset position}) =>
      _image?.hitTest(r, position: position) ?? false;

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_image case final img?) visitor(img);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_image case final img?) context.paintChild(img, offset);
    if (_overlay case final ov?) context.paintChild(ov, offset);
  }
}

/// Transient cold-load placeholder dissolve: allocated only when an image
/// finishes decoding asynchronously and unmounted on completion.
class _PlaceholderFadeOut extends StatefulWidget {
  const _PlaceholderFadeOut(
    this.duration,
    this.curve,
    this.placeholderColor,
    this.customPlaceholderBuilder,
    this.onComplete,
  );

  final Duration duration;
  final Curve curve;
  final Color placeholderColor;
  final WidgetBuilder? customPlaceholderBuilder;
  final VoidCallback onComplete;

  @override
  State<_PlaceholderFadeOut> createState() => _PlaceholderFadeOutState();
}

class _PlaceholderFadeOutState extends State<_PlaceholderFadeOut>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller =
      AnimationController(vsync: this, duration: widget.duration)
        ..addStatusListener((s) {
          if (s == AnimationStatus.completed) widget.onComplete();
        });

  @override
  void initState() {
    super.initState();
    unawaited(_controller.forward());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.customPlaceholderBuilder case final builder?) {
      return DirectFadeTransition(
        opacity: _controller.drive(
          Tween(begin: 1.0, end: 0.0).chain(CurveTween(curve: widget.curve)),
        ),
        child: builder(context),
      );
    }
    return CustomPaint(
      painter: _SolidFadePainter(
        _controller,
        widget.curve,
        widget.placeholderColor,
      ),
    );
  }
}

class _SolidFadePainter extends CustomPainter {
  _SolidFadePainter(this.anim, this.curve, this.color) : super(repaint: anim);
  final Animation<double> anim;
  final Curve curve;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final a = (1.0 - curve.transform(anim.value)).clamp(0.0, 1.0);
    if (a <= 0) return;
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = color.withValues(alpha: color.a * a),
    );
  }

  @override
  bool shouldRepaint(_SolidFadePainter old) =>
      old.anim != anim || old.curve != curve || old.color != color;
}
