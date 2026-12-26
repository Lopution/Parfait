import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../../core/settings/theme_appearance_settings.dart';
import '../../motion/motion_tokens.dart';
import '../theme/glass_scope.dart';
import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import 'liquid_glass_geometry.dart';
import 'liquid_glass_layers.dart';
import 'liquid_glass_style.dart';

export 'elastic_press.dart' show ElasticPress, ElasticPressHandle;
export 'liquid_glass_capture.dart' show LiquidGlassHost, LiquidGlassHostLayer;
export 'liquid_glass_geometry.dart'
    show
        LiquidGlassCorners,
        LiquidGlassShape,
        PlacedGlassCorners,
        PlacedGlassShape,
        SuperellipseOctant,
        liquidGlassCornerCurves,
        liquidGlassInner,
        superellipseOctant;
export 'liquid_glass_layers.dart'
    show
        LiquidGlassBoundaryLayer,
        LiquidGlassCapture,
        LiquidGlassCaptureBoundary,
        LiquidGlassDebug,
        LiquidGlassFade,
        LiquidGlassFadeLayer,
        LiquidGlassGroup,
        LiquidGlassLayer,
        LiquidGlassPaneLayer,
        LiquidGlassProgram,
        LiquidGlassSuppressionScope,
        LiquidGlassVeil,
        LiquidGlassVeilLayer;
export 'liquid_glass_style.dart'
    show
        LiquidGlassGlow,
        LiquidGlassRim,
        LiquidGlassStyle,
        darkGlassTint,
        glassMenuShadows;

const double _glowSpread = 3;
const _transparent = Color(0x00000000);

/// Render-object helper painting a [LiquidGlassLayer] and post-pane even-odd
/// cutout shadows so shadows never bleed into captured glass or lenses.
class LiquidGlassPane {
  LiquidGlassPane(this.onReady);

  final VoidCallback onReady;

  final _layer = LayerHandle<LiquidGlassLayer>();
  (Size, BorderRadius, double)? _shadowCutoutKey;
  Path? _shadowCutoutPath;

  void paint(
    PaintingContext context,
    Rect rect, {
    required LiquidGlassShape shape,
    required LiquidGlassStyle style,
    LiquidGlassGlow glow = LiquidGlassGlow.none,
    Rect? hold,
    double? holdFrost,
    bool steadyFrost = false,
    Object? group,
    double fade = 1,
  }) {
    if (fade <= 0) {
      clear();
      return;
    }
    final pane = _layer.layer ??= LiquidGlassLayer();
    final placed = shape.place(rect);
    pane
      ..program = LiquidGlassProgram.request(onReady)
      ..rect = rect
      ..shape = placed
      ..style = style
      ..glow = glow
      ..hold = hold
      ..holdFrost = holdFrost
      ..steadyFrost = steadyFrost
      ..group = group
      ..fade = fade;
    context.addLayer(pane);
    if (shape case LiquidGlassCorners(:final shadows) when shadows.isNotEmpty) {
      _paintShadows(context.canvas, rect, placed.geometry.corners, shadows);
    }
  }

  void clear() {
    _layer.layer = null;
    _shadowCutoutKey = null;
    _shadowCutoutPath = null;
  }

  void dispose() {
    LiquidGlassProgram.forget(onReady);
    clear();
  }

  void _paintShadows(
    Canvas canvas,
    Rect rect,
    BorderRadius corners,
    List<BoxShadow> shadows,
  ) {
    final reach = shadows.fold(
      0.0,
      (reach, shadow) => math.max(
        reach,
        shadow.offset.distance + shadow.spreadRadius + shadow.blurRadius * 2,
      ),
    );
    final localRect = Offset.zero & rect.size;
    final key = (rect.size, corners, reach);
    var cutout = _shadowCutoutPath;
    if (cutout == null || _shadowCutoutKey != key) {
      cutout = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(localRect.inflate(reach))
        ..addPath(
          ParfaitShape.superellipse(corners).getOuterPath(localRect),
          Offset.zero,
        );
      _shadowCutoutKey = key;
      _shadowCutoutPath = cutout;
    }
    canvas.save();
    if (rect.topLeft != Offset.zero) {
      canvas.translate(rect.left, rect.top);
    }
    canvas.clipPath(cutout);
    for (final shadow in shadows) {
      canvas.drawRSuperellipse(
        corners.toRSuperellipse(
          localRect.shift(shadow.offset).inflate(shadow.spreadRadius),
        ),
        shadow.toPaint(),
      );
    }
    canvas.restore();
  }
}

/// High-level liquid glass pane behind [child] (pill unless [borderRadius] is
/// given). Casts [shadows] post-pane outside its clip, tracks finger-origin
/// [pressed] glow unless [glow] overrides it, and optionally draws an outer
/// [rim] hairline + shader shine.
class LiquidGlass extends StatelessWidget {
  const LiquidGlass({
    super.key,
    required this.style,
    this.borderRadius,
    this.shadows = const [],
    this.rim,
    this.pressed = false,
    this.glow,
    this.hold,
    this.steadyFrost = false,
    this.isolateLevel = false,
    this.child,
  });

  final LiquidGlassStyle style;
  final BorderRadius? borderRadius;
  final List<BoxShadow> shadows;
  final LiquidGlassRim? rim;
  final bool pressed;
  final LiquidGlassGlow? glow;
  final Rect? hold;
  final bool steadyFrost;

  /// When true, ignores any enclosing [LiquidGlassGroup] so this pane captures
  /// on its own level above underlying glass (used by raised [LensGlass]).
  final bool isolateLevel;
  final Widget? child;

  /// Builds [capture] with glass panes omitted (for offscreen snapshots).
  static T withoutPanes<T>(T Function() capture) =>
      LiquidGlassLayer.withoutPanes(capture);

  @override
  Widget build(BuildContext context) {
    return _LiquidGlassPaneHost(
      enabled: true,
      group: isolateLevel ? null : LiquidGlassGroup.of(context),
      style: style,
      borderRadius: borderRadius,
      shadows: shadows,
      rim: rim,
      pressed: pressed,
      glow: glow,
      hold: hold,
      steadyFrost: steadyFrost,
      child: child,
    );
  }
}

/// Parfait floating-chrome adapter supporting both opaque (`none`) and
/// FlClash `standard`-tier GPU liquid glass (`standard`) with stable subtree
/// identity across mode and suppression toggles.
///
/// Always stays live across route transitions and Hero flights (zero opaque
/// transition fallback) and casts glass shadows post-pane via an even-odd
/// cutout so shadows never bleed into captured glass.
class LiquidGlassSurface extends StatelessWidget {
  const LiquidGlassSurface({
    super.key,
    required this.borderRadius,
    required this.child,
    this.style,
    this.opaqueColor,
    this.borderSide,
    this.shadows,
    this.rim,
    this.pressed = false,
    this.glow,
    this.hold,
    this.steadyFrost = false,
    this.modeOverride,
    this.clipBehavior = Clip.antiAlias,
  });

  final BorderRadius borderRadius;
  final Widget child;

  /// Explicit FlClash glass optical style; defaults to [LiquidGlassStyle.pill].
  final LiquidGlassStyle? style;
  final Color? opaqueColor;
  final BorderSide? borderSide;
  final List<BoxShadow>? shadows;
  final LiquidGlassRim? rim;
  final bool pressed;
  final LiquidGlassGlow? glow;
  final Rect? hold;
  final bool steadyFrost;
  final GlassMaterialMode? modeOverride;
  final Clip clipBehavior;

  /// Resolves `standard -> none` after suppression checks.
  static GlassMaterialMode resolveEffectiveMode(
    BuildContext context, {
    GlassMaterialMode? modeOverride,
  }) {
    final requested = modeOverride ?? GlassScope.of(context);
    if (requested == GlassMaterialMode.none ||
        LiquidGlassSuppressionScope.isSuppressedOf(context)) {
      return GlassMaterialMode.none;
    }
    return GlassMaterialMode.standard;
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final dark = theme.isDark;
    final opaque = opaqueColor ?? colors.surfaces.floating;
    final resolvedShadows =
        shadows ??
        (dark ? ParfaitElevation.floatingDark : ParfaitElevation.floatingLight);
    final resolvedMode = resolveEffectiveMode(
      context,
      modeOverride: modeOverride,
    );
    final isGlass = resolvedMode != GlassMaterialMode.none;
    final resolvedStyle = style ?? LiquidGlassStyle.pill(colors);
    final side =
        borderSide ?? BorderSide(color: colors.specularBorder, width: 0.75);
    final boxFill = isGlass ? _transparent : opaque;
    final boxSide = isGlass ? BorderSide.none : side;

    final innerContent = DecoratedBox(
      decoration: ShapeDecoration(
        color: boxFill,
        shape: ParfaitShape.superellipse(borderRadius),
      ),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: ParfaitShape.superellipse(borderRadius, side: boxSide),
        ),
        child: child,
      ),
    );

    final clipped = ClipRSuperellipse(
      borderRadius: borderRadius,
      clipBehavior: isGlass && clipBehavior == Clip.none
          ? Clip.antiAlias
          : clipBehavior,
      child: innerContent,
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        // Opaque mode uses analytical RRect shadows; glass mode paints
        // post-pane even-odd cutout shadows so shadows never bleed into glass.
        boxShadow: isGlass || resolvedShadows.isEmpty ? null : resolvedShadows,
      ),
      child: _LiquidGlassPaneHost(
        enabled: isGlass,
        group: LiquidGlassGroup.of(context),
        style: resolvedStyle,
        borderRadius: borderRadius,
        shadows: isGlass ? resolvedShadows : const <BoxShadow>[],
        rim: rim,
        pressed: pressed,
        glow: glow,
        hold: hold,
        steadyFrost: steadyFrost,
        child: clipped,
      ),
    );
  }
}

class _LiquidGlassPaneHost extends StatefulWidget {
  const _LiquidGlassPaneHost({
    required this.enabled,
    required this.group,
    required this.style,
    required this.borderRadius,
    required this.shadows,
    required this.rim,
    required this.pressed,
    required this.glow,
    required this.hold,
    required this.steadyFrost,
    this.child,
  });

  final bool enabled;
  final Object? group;
  final LiquidGlassStyle style;
  final BorderRadius? borderRadius;
  final List<BoxShadow> shadows;
  final LiquidGlassRim? rim;
  final bool pressed;
  final LiquidGlassGlow? glow;
  final Rect? hold;
  final bool steadyFrost;
  final Widget? child;

  @override
  State<_LiquidGlassPaneHost> createState() => _LiquidGlassPaneHostState();
}

class _LiquidGlassPaneHostState extends State<_LiquidGlassPaneHost>
    with SingleTickerProviderStateMixin {
  AnimationController? _pressController;

  @override
  void initState() {
    super.initState();
    if (widget.enabled && widget.glow == null && widget.pressed) {
      _pressController = AnimationController(vsync: this, value: 1);
    }
  }

  @override
  void didUpdateWidget(_LiquidGlassPaneHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled || widget.glow != null) {
      _pressController?.stop();
      if (_pressController case final c? when c.value != 0) {
        c.value = 0;
      }
      return;
    }
    if (widget.pressed != oldWidget.pressed ||
        (widget.enabled && !oldWidget.enabled && widget.pressed)) {
      _drivePress(widget.pressed);
    }
  }

  void _drivePress(bool pressed) {
    final target = pressed ? 1.0 : 0.0;
    final spring = pressed
        ? MotionTokens.spring(context, MotionSpring.dockGlowIn)
        : MotionTokens.spring(context, MotionSpring.dockGlowOut);
    final controller = _pressController ??= AnimationController(
      vsync: this,
      value: pressed ? 0.0 : 1.0,
    );
    if (spring == null) {
      controller.value = target;
      return;
    }
    unawaited(
      controller.animateWith(
        SpringSimulation(
          spring,
          controller.value,
          target,
          controller.velocity,
          snapToEnd: true,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _pressController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final activePress = widget.enabled && widget.glow == null;
    return _LiquidGlassRenderWidget(
      enabled: widget.enabled,
      group: widget.group,
      style: widget.style,
      borderRadius: widget.borderRadius,
      shadows: widget.shadows,
      rim: widget.rim,
      pressListenable: activePress ? _pressController : null,
      fallbackPress: activePress && widget.pressed ? 1.0 : 0.0,
      fading: !widget.pressed,
      glow: widget.glow,
      hold: widget.hold,
      steadyFrost: widget.steadyFrost,
      child: widget.child,
    );
  }
}

class _LiquidGlassRenderWidget extends SingleChildRenderObjectWidget {
  const _LiquidGlassRenderWidget({
    required this.enabled,
    required this.group,
    required this.style,
    required this.borderRadius,
    required this.shadows,
    required this.rim,
    required this.pressListenable,
    required this.fallbackPress,
    required this.fading,
    required this.glow,
    required this.hold,
    required this.steadyFrost,
    super.child,
  });

  final bool enabled;
  final Object? group;
  final LiquidGlassStyle style;
  final BorderRadius? borderRadius;
  final List<BoxShadow> shadows;
  final LiquidGlassRim? rim;
  final Animation<double>? pressListenable;
  final double fallbackPress;
  final bool fading;
  final LiquidGlassGlow? glow;
  final Rect? hold;
  final bool steadyFrost;

  @override
  _RenderLiquidGlass createRenderObject(BuildContext context) =>
      _RenderLiquidGlass(
        enabled: enabled,
        group: group,
        style: style,
        borderRadius: borderRadius,
        shadows: shadows,
        rim: rim,
        pressListenable: pressListenable,
        fallbackPress: fallbackPress,
        fading: fading,
        glow: glow,
        hold: hold,
        steadyFrost: steadyFrost,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderLiquidGlass renderObject,
  ) {
    renderObject
      ..enabled = enabled
      ..group = group
      ..style = style
      ..borderRadius = borderRadius
      ..shadows = shadows
      ..rim = rim
      ..pressListenable = pressListenable
      ..fallbackPress = fallbackPress
      ..fading = fading
      ..glow = glow
      ..hold = hold
      ..steadyFrost = steadyFrost;
  }
}

class _RenderLiquidGlass extends RenderProxyBox {
  _RenderLiquidGlass({
    required bool enabled,
    required Object? group,
    required LiquidGlassStyle style,
    required BorderRadius? borderRadius,
    required List<BoxShadow> shadows,
    required LiquidGlassRim? rim,
    required Animation<double>? pressListenable,
    required double fallbackPress,
    required bool fading,
    required LiquidGlassGlow? glow,
    required Rect? hold,
    required bool steadyFrost,
  }) : _enabled = enabled,
       _group = group,
       _style = style,
       _borderRadius = borderRadius,
       _shadows = shadows,
       _rim = rim,
       _pressListenable = pressListenable,
       _fallbackPress = fallbackPress,
       _fading = fading,
       _glow = glow,
       _hold = hold,
       _steadyFrost = steadyFrost;

  late final _pane = LiquidGlassPane(markNeedsPaint);

  double get _press => _pressListenable?.value ?? _fallbackPress;

  bool _enabled;
  set enabled(bool value) {
    if (value == _enabled) return;
    _enabled = value;
    if (!value) _pane.clear();
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  Rect? _hold;
  set hold(Rect? value) {
    if (value == _hold) return;
    _hold = value;
    markNeedsPaint();
  }

  bool _steadyFrost;
  set steadyFrost(bool value) {
    if (value == _steadyFrost) return;
    _steadyFrost = value;
    markNeedsPaint();
  }

  Object? _group;
  set group(Object? value) {
    if (identical(value, _group)) return;
    _group = value;
    markNeedsPaint();
  }

  LiquidGlassStyle _style;
  set style(LiquidGlassStyle value) {
    if (value == _style) return;
    _style = value;
    markNeedsPaint();
  }

  BorderRadius? _borderRadius;
  set borderRadius(BorderRadius? value) {
    if (value == _borderRadius) return;
    _borderRadius = value;
    markNeedsPaint();
  }

  List<BoxShadow> _shadows;
  set shadows(List<BoxShadow> value) {
    if (listEquals(value, _shadows)) return;
    _shadows = value;
    markNeedsPaint();
  }

  LiquidGlassRim? _rim;
  set rim(LiquidGlassRim? value) {
    if (value == _rim) return;
    _rim = value;
    markNeedsPaint();
  }

  Animation<double>? _pressListenable;
  set pressListenable(Animation<double>? value) {
    if (identical(value, _pressListenable)) return;
    if (attached) {
      _pressListenable?.removeListener(_onPressChanged);
      value?.addListener(_onPressChanged);
    }
    _pressListenable = value;
    _onPressChanged();
  }

  double _fallbackPress;
  set fallbackPress(double value) {
    if (value == _fallbackPress) return;
    _fallbackPress = value;
    if (_pressListenable == null) {
      _onPressChanged();
    }
  }

  bool _fading;
  set fading(bool value) {
    if (value == _fading) return;
    _fading = value;
    markNeedsPaint();
  }

  LiquidGlassGlow? _glow;
  set glow(LiquidGlassGlow? value) {
    if (value == _glow) return;
    _glow = value;
    markNeedsPaint();
  }

  Offset? _touch;

  void _onPressChanged() {
    if (_press == 0) _touch = null;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _pressListenable?.addListener(_onPressChanged);
  }

  @override
  void detach() {
    _pressListenable?.removeListener(_onPressChanged);
    super.detach();
  }

  @override
  void handleEvent(PointerEvent event, BoxHitTestEntry entry) {
    if (event is PointerDownEvent || event is PointerMoveEvent) {
      _touch = event.localPosition;
      if (_press > 0) {
        markNeedsPaint();
      }
    } else if (_press == 0) {
      _touch = null;
    }
  }

  @override
  bool get alwaysNeedsCompositing => _enabled;

  @override
  void dispose() {
    _pressListenable?.removeListener(_onPressChanged);
    _pane.dispose();
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_enabled || size.isEmpty) {
      _pane.clear();
    } else {
      final press = _press;
      final rect = offset & size;
      final half = size.shortestSide * 0.5;
      final radius = _borderRadius ?? BorderRadius.circular(half);
      _pane.paint(
        context,
        rect,
        shape: LiquidGlassCorners(radius, shadows: _shadows, rim: _rim),
        style: _style,
        group: _group,
        hold: _hold?.shift(offset),
        steadyFrost: _steadyFrost,
        glow:
            _glow ??
            LiquidGlassGlow(
              center: _touch ?? size.center(Offset.zero),
              reach:
                  size.height /
                  math.sqrt2 *
                  (1 + (_fading ? _glowSpread * (1 - press) : 0)),
              strength: press * 0.16,
            ),
      );
      if (_rim case final rim?) {
        rim.paintLine(context.canvas, rect, radius.topLeft.x);
      }
    }
    super.paint(context, offset);
  }
}
