import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../motion/motion_tokens.dart';
import '../../ui/theme/parfait_theme_data.dart';
import '../../ui/theme/surface_scope.dart';
import '../../ui/tokens/parfait_color_engine.dart';
import '../../ui/tokens/parfait_shape.dart';

/// First-load placeholder (R3): paints [child]'s bones in the image
/// placeholder colour with one shared shimmer, and exposes a single
/// semantics node labelled [label]. Reduced motion keeps it static.
///
/// Nested inside another FuncSkeleton (a page skeleton embedding
/// `IllustGridSkeleton`) it renders [child] as-is: the outer one already
/// owns the tone, the shimmer and the semantics node, so the tree keeps
/// exactly one controller and one announcement.
class FuncSkeleton extends StatefulWidget {
  const FuncSkeleton({super.key, required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  State<FuncSkeleton> createState() => _FuncSkeletonState();
}

class _FuncSkeletonState extends State<FuncSkeleton>
    with SingleTickerProviderStateMixin {
  /// Created on first use, so a nested skeleton never owns one.
  AnimationController? _controller;

  bool get _nested =>
      context.getInheritedWidgetOfExactType<_SkeletonTone>() != null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_nested) _syncMotion();
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  /// One gate for the whole tree: when motion is off the controller never
  /// repeats and the bones get no sweep — they paint as flat
  /// placeholder colour.
  void _syncMotion() {
    final enabled = MotionTokens.enabled(context);
    final controller = _controller;
    if (enabled) {
      if (controller == null) {
        _controller = AnimationController(
          vsync: this,
          duration: MotionTokens.shimmer,
        )..repeat();
      } else if (!controller.isAnimating) {
        controller.repeat();
      }
    } else if (controller != null && controller.isAnimating) {
      controller.stop();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_nested) return widget.child;
    final palette = _SkeletonTone.resolve(context);
    final controller = _controller;
    return Semantics(
      label: widget.label,
      container: true,
      child: _SkeletonTone(
        color: palette.color,
        highlight: palette.highlight,
        sweep: MotionTokens.enabled(context) ? controller : null,
        // Each bone paints its slice of one tree-wide gradient, so the
        // sweep needs no ShaderMask: that was a full-page offscreen layer
        // on every frame the skeleton was up.
        child: _SkeletonRoot(child: ExcludeSemantics(child: widget.child)),
      ),
    );
  }
}

/// One placeholder shape. The colour comes from [FuncSkeleton], so bones
/// never hard-code a colour.
class SkeletonBone extends StatelessWidget {
  const SkeletonBone({
    super.key,
    this.width,
    this.height,
    this.borderRadius = ParfaitShape.control,
  }) : style = null,
       _circle = false;

  const SkeletonBone.circle({super.key, required double diameter})
    : width = diameter,
      height = diameter,
      borderRadius = null,
      style = null,
      _circle = true;

  /// A text-line bone: [height] follows the style's font size × line
  /// height so the placeholder matches the real text's box.
  const SkeletonBone.text({super.key, this.width, this.style})
    : height = null,
      borderRadius = null,
      _circle = false;

  final double? width;
  final double? height;
  final BorderRadius? borderRadius;
  final TextStyle? style;
  final bool _circle;

  @override
  Widget build(BuildContext context) {
    final effectiveHeight =
        height ??
        _lineHeight(
          style ?? DefaultTextStyle.of(context).style,
          MediaQuery.textScalerOf(context),
          Directionality.of(context),
        );
    final tone = context.dependOnInheritedWidgetOfExactType<_SkeletonTone>();
    final color = tone?.color ?? _SkeletonTone.resolve(context).color;
    return SizedBox(
      width: width,
      height: effectiveHeight,
      child: _BoneShape(
        color: color,
        highlight: tone?.highlight ?? color,
        sweep: tone?.sweep,
        borderRadius: _circle ? null : (borderRadius ?? ParfaitShape.control),
      ),
    );
  }

  /// One line's height in [style]: measured, so the bone keeps the font's
  /// true metrics rather than an assumed 1.2 line height. Skeletons use a
  /// few styles, and a page of bones measured each one again on every
  /// rebuild.
  static double _lineHeight(
    TextStyle style,
    TextScaler scaler,
    TextDirection direction,
  ) {
    final key = (style, scaler, direction);
    if (_lineHeights[key] case final height?) return height;
    _forgetOnFontChange();
    final painter = TextPainter(
      text: TextSpan(text: ' ', style: style),
      textDirection: direction,
      textScaler: scaler,
    )..layout();
    final height = painter.height;
    painter.dispose();
    if (_lineHeights.length >= _maxLineHeights) {
      _lineHeights.remove(_lineHeights.keys.first);
    }
    return _lineHeights[key] = height;
  }

  /// Heights [_lineHeight] measured, oldest first.
  static final _lineHeights =
      <(TextStyle, TextScaler, TextDirection), double>{};
  static const _maxLineHeights = 64;
  static bool _watchingFonts = false;

  /// A font that loads or changes can change every height.
  static void _forgetOnFontChange() {
    if (_watchingFonts) return;
    _watchingFonts = true;
    PaintingBinding.instance.systemFonts.addListener(_lineHeights.clear);
  }
}

/// Publishes the bone colours and the shared sweep to [SkeletonBone]
/// descendants. A bone outside a [FuncSkeleton] falls back to the image
/// placeholder colour and stays static.
class _SkeletonTone extends InheritedWidget {
  const _SkeletonTone({
    required this.color,
    required this.highlight,
    required this.sweep,
    required super.child,
  });

  final Color color;
  final Color highlight;

  /// Shimmer progress, null when motion is off.
  final Animation<double>? sweep;

  /// Calibrates bone base and shimmer crest tones so placeholders stay soft
  /// yet clearly legible on both page canvas (`surface`) and elevated cards
  /// (`surfaceContainer`) in light and dark themes.
  static ({Color color, Color highlight}) resolve(BuildContext context) {
    final ParfaitColorTokens colors = ParfaitTheme.colorsOf(context);
    final inset = SurfaceScope.resolveSurface(
      context,
      level: SurfaceLevel.inset,
    );
    if (colors.brightness == Brightness.dark) {
      return (
        color: Color.alphaBlend(
          colors.textPrimary.withValues(alpha: 0.05),
          inset,
        ),
        highlight: Color.alphaBlend(
          colors.textPrimary.withValues(alpha: 0.13),
          inset,
        ),
      );
    }
    final base = Color.alphaBlend(
      colors.textPrimary.withValues(alpha: 0.06),
      inset,
    );
    return (
      color: base,
      highlight: Color.alphaBlend(
        colors.surfaces.group.withValues(alpha: 0.48),
        base,
      ),
    );
  }

  @override
  bool updateShouldNotify(_SkeletonTone oldWidget) =>
      color != oldWidget.color ||
      highlight != oldWidget.highlight ||
      sweep != oldWidget.sweep;
}

/// The box the sweep gradient spans. A repaint boundary, so the bones'
/// per-frame repaint stops here.
class _SkeletonRoot extends SingleChildRenderObjectWidget {
  const _SkeletonRoot({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSkeletonRoot();
}

class _RenderSkeletonRoot extends RenderProxyBox {
  @override
  bool get isRepaintBoundary => true;
}

class _BoneShape extends LeafRenderObjectWidget {
  const _BoneShape({
    required this.color,
    required this.highlight,
    required this.sweep,
    required this.borderRadius,
  });

  final Color color;
  final Color highlight;
  final Animation<double>? sweep;

  /// Null paints a circle.
  final BorderRadius? borderRadius;

  @override
  _RenderBoneShape createRenderObject(BuildContext context) =>
      _RenderBoneShape(color, highlight, sweep, borderRadius);

  @override
  void updateRenderObject(BuildContext context, _RenderBoneShape renderObject) {
    renderObject
      ..color = color
      ..highlight = highlight
      ..sweep = sweep
      ..borderRadius = borderRadius;
  }
}

/// Fills its box like an empty [Container]: the full extent where the
/// constraints are bounded, zero where they are not.
class _RenderBoneShape extends RenderBox {
  _RenderBoneShape(
    this._color,
    this._highlight,
    this._sweep,
    this._borderRadius,
  );

  Color _color;
  set color(Color value) {
    if (value == _color) return;
    _color = value;
    markNeedsPaint();
  }

  Color _highlight;
  set highlight(Color value) {
    if (value == _highlight) return;
    _highlight = value;
    markNeedsPaint();
  }

  Animation<double>? _sweep;
  set sweep(Animation<double>? value) {
    if (value == _sweep) return;
    if (attached) _sweep?.removeListener(_onSweepTick);
    _sweep = value;
    _lastStep = -1;
    if (attached) _sweep?.addListener(_onSweepTick);
    markNeedsPaint();
  }

  BorderRadius? _borderRadius;
  set borderRadius(BorderRadius? value) {
    if (value == _borderRadius) return;
    _borderRadius = value;
    markNeedsPaint();
  }

  _RenderSkeletonRoot? _cachedRoot;
  int _lastStep = -1;
  Rect? _cachedBounds;
  BorderRadius? _cachedRadius;
  RSuperellipse? _cachedRse;

  void _onSweepTick() {
    final step = ((_sweep?.value ?? 0) * 45).floor();
    if (step == _lastStep) return;
    _lastStep = step;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _cachedRoot = _findRoot();
    _sweep?.addListener(_onSweepTick);
  }

  @override
  void detach() {
    _sweep?.removeListener(_onSweepTick);
    _cachedRoot = null;
    super.detach();
  }

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.constrain(
    Size(
      constraints.hasBoundedWidth ? constraints.maxWidth : 0,
      constraints.hasBoundedHeight ? constraints.maxHeight : 0,
    ),
  );

  @override
  void paint(PaintingContext context, Offset offset) {
    final bounds = offset & size;
    final paint = Paint()..color = _color;
    final sweep = _sweep;
    final root = _cachedRoot;
    if (sweep != null && root != null && root.attached && root.hasSize) {
      // A diagonal highlight band sweeps left→right across the whole
      // skeleton. The gradient's own axis travels with the controller:
      // outside the band the edge colours clamp to the plain bone colour.
      final slide = sweep.value * 3 - 1;
      final rootRect =
          (offset - localToGlobal(Offset.zero, ancestor: root)) & root.size;
      paint.shader = LinearGradient(
        begin: Alignment(slide - 1, -0.3),
        end: Alignment(slide, 0.3),
        colors: [_color, _highlight, _color],
        stops: const [0.0, 0.5, 1.0],
      ).createShader(rootRect);
    }
    final radius = _borderRadius;
    if (radius == null) {
      context.canvas.drawOval(bounds, paint);
    } else {
      final rse =
          _cachedRse != null &&
              _cachedBounds == bounds &&
              _cachedRadius == radius
          ? _cachedRse!
          : (_cachedRse = RSuperellipse.fromRectAndCorners(
              bounds,
              topLeft: radius.topLeft,
              topRight: radius.topRight,
              bottomLeft: radius.bottomLeft,
              bottomRight: radius.bottomRight,
            ));
      _cachedBounds = bounds;
      _cachedRadius = radius;
      context.canvas.drawRSuperellipse(rse, paint);
    }
  }

  _RenderSkeletonRoot? _findRoot() {
    for (RenderObject? node = parent; node != null; node = node.parent) {
      if (node is _RenderSkeletonRoot) return node;
    }
    return null;
  }
}
