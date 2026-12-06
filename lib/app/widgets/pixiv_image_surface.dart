import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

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

class _PixivImageSurfaceState extends State<PixivImageSurface> {
  late final DisposableBuildContext<State<PixivImageSurface>>
  _scrollAwareContext = DisposableBuildContext<State<PixivImageSurface>>(this);
  ImageStream? _imageStream;
  ImageStreamListener? _listener;
  ImageInfo? _imageInfo;
  Object? _error;
  bool _currentResolved = false;
  bool _showFadeOut = false;
  bool _inResolve = false;

  ImageStreamListener _getListener() => _listener ??= ImageStreamListener(
    _handleImageFrame,
    onError: _handleImageError,
    reportErrors: false,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_imageStream == null) {
      _resolveImage();
    }
  }

  @override
  void didUpdateWidget(PixivImageSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.fadeOutDuration == Duration.zero && _showFadeOut) {
      _showFadeOut = false;
    }
    if (widget.image != oldWidget.image) {
      _resolveImage();
    }
  }

  @override
  void reassemble() {
    _resolveImage();
    super.reassemble();
  }

  @override
  void dispose() {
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
    final listener = _listener;
    if (listener != null) {
      _imageStream?.removeListener(listener);
    }
    _imageStream = null;
  }

  void _handleImageFrame(ImageInfo imageInfo, bool synchronousCall) {
    final firstForCurrent = !_currentResolved;
    final hadPriorFrame = _imageInfo != null;
    final oldInfo = _imageInfo;
    _imageInfo = imageInfo;
    oldInfo?.dispose();
    _currentResolved = true;
    _error = null;
    if (firstForCurrent) {
      widget.onFirstFrame?.call();
      widget.onLoadSettled?.call();
      if (!synchronousCall &&
          !hadPriorFrame &&
          widget.fadeOutDuration > Duration.zero) {
        _showFadeOut = true;
      }
    }
    if (!_inResolve && mounted) {
      setState(() {});
    }
  }

  void _handleImageError(Object exception, StackTrace? stackTrace) {
    _imageInfo?.dispose();
    _imageInfo = null;
    _currentResolved = false;
    _showFadeOut = false;
    _error = exception;
    widget.onLoadSettled?.call();
    if (!_inResolve && mounted) {
      setState(() {});
    }
  }

  void _onFadeComplete() {
    if (mounted && _showFadeOut) {
      setState(() => _showFadeOut = false);
    }
  }

  Widget _wrapSize(Widget child) {
    if (widget.fillBoundedWidth) return _FillBoundedWidth(child: child);
    return child;
  }

  @override
  Widget build(BuildContext context) {
    if (_error case final error?) {
      Widget failed = widget.errorBuilder(context, error);
      if (widget.width != null || widget.height != null) {
        failed = SizedBox(
          width: widget.width,
          height: widget.height,
          child: failed,
        );
      }
      return _wrapSize(failed);
    }

    final info = _imageInfo;
    if (info == null) {
      Widget placeholder =
          widget.customPlaceholderBuilder?.call(context) ??
          ColoredBox(color: widget.placeholderColor);
      if (widget.width != null || widget.height != null) {
        placeholder = SizedBox(
          width: widget.width,
          height: widget.height,
          child: placeholder,
        );
      }
      return _wrapSize(placeholder);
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

    if (_showFadeOut && widget.fadeOutDuration > Duration.zero) {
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
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration)
      ..addStatusListener(_onStatus);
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
    if (status == AnimationStatus.completed) {
      widget.onComplete();
    }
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
    if (customBuilder == null) {
      final baseColor = widget.placeholderColor;
      return AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final opacity = (1.0 - widget.curve.transform(_controller.value))
              .clamp(0.0, 1.0);
          return ColoredBox(
            color: baseColor.withValues(alpha: baseColor.a * opacity),
          );
        },
      );
    }
    return FadeTransition(
      opacity: _controller.drive(
        Tween<double>(
          begin: 1.0,
          end: 0.0,
        ).chain(CurveTween(curve: widget.curve)),
      ),
      child: customBuilder(context),
    );
  }
}
