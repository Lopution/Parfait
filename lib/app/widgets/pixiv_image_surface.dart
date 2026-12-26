import 'dart:async';
import 'dart:collection' show LinkedHashSet;
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../core/platform/app_root_pipeline_owner.dart';
import '../motion/motion_tokens.dart'
    show DirectFadeTransition, TickerModeWatch;
import '../ui/controls/parfait_spinner.dart';
import '../ui/theme/parfait_theme_data.dart';

/// Centered icon glyph painted directly over a solid placeholder with alpha fade.
typedef PlaceholderIconSpec = ({IconData icon, double size, Color color});

double _fadeAlpha(double t, Curve curve) =>
    (1.0 - curve.transform(t)).clamp(0.0, 1.0);

typedef _SolidFade = ({
  Animation<double> anim,
  Color color,
  Curve curve,
  PlaceholderIconSpec? icon,
});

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
    this.placeholderAspectRatio,
    this.placeholderIcon,
    this.showSlowSpinner = false,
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
  final double? placeholderAspectRatio;
  final PlaceholderIconSpec? placeholderIcon;
  final bool showSlowSpinner;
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

/// Coordinates offscreen VRAM release across hidden [PixivImageSurface]
/// instances so returning from a tab switch never triggers a synchronous
/// thundering herd of `setState` + texture teardowns.
abstract final class OffscreenImageReleaseQueue {
  static const int maxPerFrame = 2;
  static const Duration idleCooldown = Duration(seconds: 2);
  static const int _smallImageMaxPixels = 512 * 512;

  static final LinkedHashSet<_PixivImageSurfaceState> _pending =
      LinkedHashSet<_PixivImageSurfaceState>();
  static bool _listeningMotion = false;
  static bool _drainScheduled = false;
  static Timer? _cooldownTimer;

  @visibleForTesting
  static int get debugPendingCount => _pending.length;

  @visibleForTesting
  static bool get debugIsListeningMotion => _listeningMotion;

  @visibleForTesting
  static void debugReset() {
    _pending.clear();
    _drainScheduled = false;
    _cancelCooldown();
    _setMotionListener(false);
  }

  static void _cancelCooldown() {
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
  }

  static void _setMotionListener(bool on) {
    if (_listeningMotion == on) return;
    (_listeningMotion = on)
        ? AppRootPipelineOwner.addMotionListener(_onMotionChanged)
        : AppRootPipelineOwner.removeMotionListener(_onMotionChanged);
  }

  static void _enqueue(_PixivImageSurfaceState state) {
    _pending.add(state);
    _setMotionListener(true);
    if (AppRootPipelineOwner.isMotionActive) {
      _cancelCooldown();
    } else {
      _armCooldown();
    }
  }

  static void _cancel(_PixivImageSurfaceState state) {
    if (!_pending.remove(state)) return;
    if (_pending.isEmpty) {
      _cancelCooldown();
      _setMotionListener(false);
    }
  }

  static void _onMotionChanged() {
    if (_pending.isEmpty) {
      _cancelCooldown();
      _setMotionListener(false);
      return;
    }
    if (AppRootPipelineOwner.isMotionActive) {
      _cancelCooldown();
    } else {
      _armCooldown();
    }
  }

  static void _armCooldown() {
    if (_drainScheduled || _cooldownTimer != null || _pending.isEmpty) return;
    _cooldownTimer = Timer(idleCooldown, () {
      _cooldownTimer = null;
      if (_pending.isEmpty) {
        _setMotionListener(false);
        return;
      }
      if (AppRootPipelineOwner.isMotionActive) return;
      _scheduleDrain();
    });
  }

  static void _scheduleDrain() {
    if (_drainScheduled || _pending.isEmpty) return;
    _drainScheduled = true;
    final scheduler = SchedulerBinding.instance;
    scheduler.addPostFrameCallback(_drain);
    if (scheduler.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      scheduler.ensureVisualUpdate();
    }
  }

  static void _drain(Duration _) {
    _drainScheduled = false;
    if (_pending.isEmpty) {
      _setMotionListener(false);
      return;
    }
    if (AppRootPipelineOwner.isMotionActive) return;
    var drained = 0;
    while (drained < maxPerFrame && _pending.isNotEmpty) {
      if (AppRootPipelineOwner.isMotionActive) return;
      final state = _pending.first;
      _pending.remove(state);
      if (!state.mounted || state.tickersEnabled || state._isSmallImage) {
        continue;
      }
      state._releaseOffscreenNow();
      drained++;
    }
    if (_pending.isEmpty) {
      _setMotionListener(false);
    } else {
      _scheduleDrain();
    }
  }
}

class _PixivImageSurfaceState extends State<PixivImageSurface>
    with TickerModeWatch, TickerProviderStateMixin {
  late final DisposableBuildContext<State<PixivImageSurface>>
  _scrollAwareContext = DisposableBuildContext<State<PixivImageSurface>>(this);
  ImageStream? _imageStream;
  ImageStreamListener? _listener;
  ImageInfo? _imageInfo;
  Object? _error;
  AnimationController? _fadeController;
  bool _currentResolved = false, _everResolved = false, _fadeActive = false;
  bool _inResolve = false;

  bool get _isSmallImage {
    final image = _imageInfo?.image;
    return image != null &&
        image.width * image.height <=
            OffscreenImageReleaseQueue._smallImageMaxPixels;
  }

  bool get _hasVisiblePlaceholder =>
      widget.customPlaceholderBuilder != null ||
      widget.showSlowSpinner ||
      widget.placeholderIcon != null ||
      widget.placeholderColor.a > 0;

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

  void _disposeFade() {
    final c = _fadeController;
    _fadeController = null;
    _fadeActive = false;
    c?.dispose();
  }

  void _startFade() {
    final c = _fadeController ??=
        AnimationController(vsync: this, duration: widget.fadeOutDuration)
          ..addStatusListener((s) {
            if (s == AnimationStatus.completed && _fadeActive) {
              mounted ? setState(_disposeFade) : _disposeFade();
            }
          });
    c.duration = widget.fadeOutDuration;
    _fadeActive = true;
    unawaited(c.forward(from: 0));
  }

  void _clearImageInfo() {
    _imageInfo?.dispose();
    _imageInfo = null;
  }

  void _releaseOffscreenNow() {
    if (_isSmallImage) return;
    _stopListeningToStream();
    if (_imageInfo == null) return;
    setState(() {
      _clearImageInfo();
      _disposeFade();
      _currentResolved = false;
    });
  }

  @override
  void didChangeTickerMode(bool enabled) {
    OffscreenImageReleaseQueue._cancel(this);
    if (enabled) {
      if (_imageStream == null && _error == null) {
        _resolveImage();
        if (mounted && (_imageInfo != null || _error != null)) {
          setState(() {});
        }
      }
      return;
    }
    if (_imageInfo == null && _imageStream == null) return;
    // Keep small covers and avatars (<= 512x512, <= 1 MB RGBA) pinned live
    // across tab switches to avoid eviction/cold-decode storms on return.
    if (_isSmallImage) return;
    // Release large bitmaps in small idle batches after a quiet cooldown.
    OffscreenImageReleaseQueue._enqueue(this);
  }

  @override
  void didUpdateWidget(PixivImageSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.fadeOutDuration == Duration.zero) _disposeFade();
    if (widget.image == oldWidget.image) return;
    _everResolved = false;
    if (tickersEnabled) {
      _resolveImage();
      return;
    }
    _stopListeningToStream();
    _disposeFade();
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
    OffscreenImageReleaseQueue._cancel(this);
    _stopListeningToStream();
    _disposeFade();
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
      _disposeFade();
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
          widget.fadeOutDuration > Duration.zero &&
          !AppRootPipelineOwner.isMotionActive) {
        _startFade();
      }
    }
    if (!_inResolve && mounted) setState(() {});
  }

  void _handleImageError(Object exception, StackTrace? stackTrace) {
    _clearImageInfo();
    _disposeFade();
    _currentResolved = false;
    _error = exception;
    widget.onLoadSettled?.call();
    if (!_inResolve && mounted) setState(() {});
  }

  Widget _wrapBox(Widget child) {
    final boxed = widget.width != null || widget.height != null
        ? SizedBox(width: widget.width, height: widget.height, child: child)
        : child;
    return widget.fillBoundedWidth
        ? _ImageSurfaceBox(fillBoundedWidth: true, image: boxed)
        : boxed;
  }

  Widget _buildSlowSpinner(BuildContext context, double alpha) {
    final colors = ParfaitTheme.colorsOf(context);
    return LayoutBuilder(
      builder: (context, c) => math.min(c.maxWidth, c.maxHeight) < 48.0
          ? const SizedBox.shrink()
          : Center(
              child: ParfaitSpinner(
                size: 16,
                strokeWidth: 2,
                color: colors.textSecondary.withValues(alpha: 0.55 * alpha),
                trackColor: colors.divider.withValues(
                  alpha: colors.divider.a * alpha,
                ),
                excludeFromSemantics: true,
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_error case final error?) {
      return _wrapBox(widget.errorBuilder(context, error));
    }

    final info = _imageInfo;
    if (info == null) {
      final Widget placeholder;
      if (widget.customPlaceholderBuilder case final builder?) {
        placeholder = builder(context);
      } else {
        final icon = widget.placeholderIcon;
        final ratio = widget.placeholderAspectRatio;
        final box = ColoredBox(
          color: widget.placeholderColor,
          child: widget.showSlowSpinner
              ? _buildSlowSpinner(context, 1.0)
              : icon == null
              ? null
              : Center(
                  child: Icon(icon.icon, size: icon.size, color: icon.color),
                ),
        );
        placeholder = ratio != null && ratio > 0
            ? AspectRatio(aspectRatio: ratio, child: box)
            : box;
      }
      return ExcludeSemantics(child: _wrapBox(placeholder));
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

    final fade = _fadeActive && widget.fadeOutDuration > Duration.zero
        ? _fadeController
        : null;
    final customBuilder = widget.customPlaceholderBuilder;
    // Keep image-to-image stand-ins isolated in their own RepaintBoundary;
    // solid placeholders (and avatar icons) paint directly on the surface box
    // without adopting an overlay child or allocating a saveLayer.
    final overlay = fade == null
        ? null
        : customBuilder != null
        ? RepaintBoundary(
            child: DirectFadeTransition(
              opacity: fade.drive(
                Tween(
                  begin: 1.0,
                  end: 0.0,
                ).chain(CurveTween(curve: widget.fadeOutCurve)),
              ),
              child: customBuilder(context),
            ),
          )
        : !widget.showSlowSpinner
        ? null
        : AnimatedBuilder(
            animation: fade,
            builder: (context, _) => _buildSlowSpinner(
              context,
              _fadeAlpha(fade.value, widget.fadeOutCurve),
            ),
          );
    return _ImageSurfaceBox(
      fillBoundedWidth: widget.fillBoundedWidth,
      image: image,
      overlay: overlay,
      solidFade: fade != null && customBuilder == null
          ? (
              anim: fade,
              color: widget.placeholderColor,
              curve: widget.fadeOutCurve,
              icon: widget.placeholderIcon,
            )
          : null,
    );
  }
}

/// Two-slot image box (`false` = image, `true` = optional transient fade-out
/// overlay) that tightens bounded widths when [fillBoundedWidth] is set, keeps
/// [image] mounted in place, and paints solid placeholder fades directly.
class _ImageSurfaceBox
    extends SlottedMultiChildRenderObjectWidget<bool, RenderBox> {
  const _ImageSurfaceBox({
    required this.fillBoundedWidth,
    required this.image,
    this.overlay,
    this.solidFade,
  });

  final bool fillBoundedWidth;
  final Widget image;
  final Widget? overlay;
  final _SolidFade? solidFade;

  @override
  Iterable<bool> get slots => const [false, true];
  @override
  Widget? childForSlot(bool slot) => slot ? overlay : image;
  @override
  _RenderImageSurfaceBox createRenderObject(BuildContext context) =>
      _RenderImageSurfaceBox(fillBoundedWidth, solidFade);
  @override
  void updateRenderObject(
    BuildContext context,
    _RenderImageSurfaceBox renderObject,
  ) => renderObject
    ..fillBoundedWidth = fillBoundedWidth
    ..solidFade = solidFade;
}

class _RenderImageSurfaceBox extends RenderBox
    with SlottedContainerRenderObjectMixin<bool, RenderBox> {
  _RenderImageSurfaceBox(this._fillBoundedWidth, this._solidFade);
  bool _fillBoundedWidth;
  _SolidFade? _solidFade;
  TextPainter? _iconPainter;
  PlaceholderIconSpec? _lastIconSpec;
  double _lastIconAlpha = -1;

  void _disposeIconPainter() {
    _iconPainter?.dispose();
    _iconPainter = null;
    _lastIconSpec = null;
    _lastIconAlpha = -1;
  }

  set fillBoundedWidth(bool value) {
    if (_fillBoundedWidth == value) return;
    _fillBoundedWidth = value;
    markNeedsLayout();
  }

  set solidFade(_SolidFade? value) {
    if (_solidFade == value) return;
    if (attached && _solidFade?.anim != value?.anim) {
      _solidFade?.anim.removeListener(markNeedsPaint);
      value?.anim.addListener(markNeedsPaint);
    }
    if (value?.icon == null) _disposeIconPainter();
    _solidFade = value;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _solidFade?.anim.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _solidFade?.anim.removeListener(markNeedsPaint);
    _disposeIconPainter();
    super.detach();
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
    if (_solidFade case final spec?) {
      final a = _fadeAlpha(spec.anim.value, spec.curve);
      if (a > 0) {
        if (spec.color.a > 0) {
          context.canvas.drawRect(
            offset & size,
            Paint()..color = spec.color.withValues(alpha: spec.color.a * a),
          );
        }
        if (spec.icon case final icon?) {
          _paintIcon(context.canvas, offset, icon, a);
        }
      }
    }
    if (_overlay case final ov?) context.paintChild(ov, offset);
  }

  void _paintIcon(Canvas c, Offset o, PlaceholderIconSpec icon, double a) {
    final tp = _iconPainter ??= TextPainter(textDirection: TextDirection.ltr);
    if (_lastIconSpec != icon || _lastIconAlpha != a) {
      _lastIconSpec = icon;
      _lastIconAlpha = a;
      tp
        ..text = TextSpan(
          text: String.fromCharCode(icon.icon.codePoint),
          style: TextStyle(
            inherit: false,
            color: icon.color.withValues(alpha: icon.color.a * a),
            fontSize: icon.size,
            fontFamily: icon.icon.fontFamily,
            package: icon.icon.fontPackage,
            height: 1.0,
            leadingDistribution: TextLeadingDistribution.even,
          ),
        )
        ..layout();
    }
    tp.paint(
      c,
      o + Offset((size.width - tp.width) / 2, (size.height - tp.height) / 2),
    );
  }
}

/// Sizes its child to the largest box within the constraints that keeps
/// the child's natural aspect ratio, scaling up as well as down: what
/// [BoxFit.contain] does to an image's pixels, done to its layout box. A
/// decoded image alone only ever shrinks to fit, so an image with fewer
/// pixels than the column stayed small, and one pinned to the column width
/// under a height cap left bars beside it.
///
/// The natural size is the child's dry layout under unbounded constraints
/// (an image's pixel size); the child must support dry layout.
class AspectFitBox extends SingleChildRenderObjectWidget {
  const AspectFitBox({super.key, super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderAspectFitBox();
}

class _RenderAspectFitBox extends RenderProxyBox {
  Size _fit(BoxConstraints constraints) {
    final natural = child?.getDryLayout(const BoxConstraints());
    if (natural == null || natural.isEmpty) return constraints.smallest;
    final scale = math.min(
      constraints.maxWidth / natural.width,
      constraints.maxHeight / natural.height,
    );
    return constraints.constrain(scale.isFinite ? natural * scale : natural);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => _fit(constraints);

  @override
  void performLayout() {
    size = _fit(constraints);
    child?.layout(BoxConstraints.tight(size));
  }
}
