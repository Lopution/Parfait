import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../core/platform/app_root_pipeline_owner.dart';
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
    _waitingMotionForRelease = on;
    on
        ? AppRootPipelineOwner.addMotionListener(_onMotionSettledForRelease)
        : AppRootPipelineOwner.removeMotionListener(_onMotionSettledForRelease);
  }

  void _onMotionSettledForRelease() {
    if (AppRootPipelineOwner.isMotionActive) return;
    _setMotionReleaseWatch(false);
    if (mounted && !tickersEnabled) _releaseOffscreenNow();
  }

  void _releaseOffscreenNow() {
    _stopListeningToStream();
    if (_imageInfo == null) return;
    setState(() {
      _imageInfo!.dispose();
      _imageInfo = null;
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
        if ((wasReleased || _imageInfo != null) && mounted) setState(() {});
      }
      return;
    }
    if (_imageInfo == null && _imageStream == null) return;
    // Wait past active transitions (and frame-1 CappedSnapshotWidget capture)
    // so outgoing branches never rebuild mid-slide before unpinning VRAM.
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
    if (!widget.gaplessPlayback) {
      _imageInfo?.dispose();
      _imageInfo = null;
    }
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
    _imageInfo?.dispose();
    _imageInfo = null;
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
      if (!widget.gaplessPlayback) {
        _imageInfo?.dispose();
        _imageInfo = null;
      }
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
    _imageInfo?.dispose();
    _imageInfo = null;
    _currentResolved = _showFadeOut = false;
    _error = exception;
    widget.onLoadSettled?.call();
    if (!_inResolve && mounted) setState(() {});
  }

  void _onFadeComplete() {
    if (mounted && _showFadeOut) setState(() => _showFadeOut = false);
  }

  Widget _wrapSize(Widget child) =>
      widget.fillBoundedWidth ? _FillBoundedWidth(child: child) : child;

  Widget _wrapBox(Widget child) => _wrapSize(
    widget.width != null || widget.height != null
        ? SizedBox(width: widget.width, height: widget.height, child: child)
        : child,
  );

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
    if (widget.sizeToImage) {
      image = AspectFitBox(child: image);
    }

    if (_showFadeOut &&
        widget.fadeOutDuration > Duration.zero &&
        _hasVisiblePlaceholder) {
      image = Stack(
        fit: StackFit.passthrough,
        children: [
          image,
          Positioned.fill(
            child: _PlaceholderFadeOut(
              duration: widget.fadeOutDuration,
              curve: widget.fadeOutCurve,
              placeholderColor: widget.placeholderColor,
              customPlaceholderBuilder: widget.customPlaceholderBuilder,
              onComplete: _onFadeComplete,
            ),
          ),
        ],
      );
    }
    return _wrapSize(image);
  }
}

/// Tightens width constraints when the parent supplies a bounded maxWidth,
/// matching `Image(width: constraints.maxWidth)` without a per-frame
/// [LayoutBuilder] rebuild during Hero flights or window resizes.
class _FillBoundedWidth extends SingleChildRenderObjectWidget {
  const _FillBoundedWidth({required super.child});

  @override
  _RenderFillBoundedWidth createRenderObject(BuildContext context) =>
      _RenderFillBoundedWidth();
}

class _RenderFillBoundedWidth extends RenderProxyBox {
  BoxConstraints _effective(BoxConstraints constraints) =>
      constraints.hasBoundedWidth
      ? constraints.tighten(width: constraints.maxWidth)
      : constraints;

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      child?.getDryLayout(_effective(constraints)) ?? constraints.smallest;

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(_effective(constraints), parentUsesSize: true);
    size = child.size;
  }
}

/// Transient cold-load placeholder dissolve: allocated only when an image
/// finishes decoding asynchronously and unmounted on completion.
class _PlaceholderFadeOut extends StatefulWidget {
  const _PlaceholderFadeOut({
    required this.duration,
    required this.curve,
    required this.placeholderColor,
    required this.customPlaceholderBuilder,
    required this.onComplete,
  });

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
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
  )..addStatusListener(_onStatus);

  @override
  void initState() {
    super.initState();
    unawaited(_controller.forward());
  }

  @override
  void didUpdateWidget(_PlaceholderFadeOut oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.duration != oldWidget.duration) {
      _controller.duration = widget.duration;
    }
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) widget.onComplete();
  }

  @override
  void dispose() {
    _controller
      ..removeStatusListener(_onStatus)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final customBuilder = widget.customPlaceholderBuilder;
    if (customBuilder != null) {
      return FadeTransition(
        opacity: _controller.drive(
          Tween(begin: 1.0, end: 0.0).chain(CurveTween(curve: widget.curve)),
        ),
        child: customBuilder(context),
      );
    }
    final baseColor = widget.placeholderColor;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) => ColoredBox(
        color: baseColor.withValues(
          alpha:
              baseColor.a *
              (1.0 - widget.curve.transform(_controller.value)).clamp(0.0, 1.0),
        ),
      ),
    );
  }
}
