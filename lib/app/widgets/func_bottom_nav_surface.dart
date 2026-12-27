import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show ValueListenable, clampDouble, precisionErrorTolerance;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../core/settings/theme_appearance_settings.dart';
import '../haptics/app_haptics.dart';
import '../motion/motion_tokens.dart';
import '../ui/glass/lens_content.dart' show LensGlass;
import '../ui/glass/liquid_glass_surface.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_elevation.dart';
import '../ui/tokens/parfait_shape.dart';
import '../ui/tokens/parfait_spacing.dart';
import 'func_bottom_nav_lens.dart';

export 'func_bottom_nav_item.dart';
export 'func_bottom_nav_lens.dart'
    show dockLensShadow, dockRestingPlatterColor, navLensDecoration;

const double _dockPullStretch = 0.5;

/// Neutral elevated surface for [FuncBottomNav] across Android and iOS:
/// renders either a floating stadium capsule (`floating: true`, routed through
/// [LiquidGlassSurface] with FlClash `LiquidGlassStyle.pill` and finger-origin
/// shader [LiquidGlassGlow] in `standard` mode, or opaque elevation in `none`)
/// or a full-width opaque docked bar (`floating: false`).
class FuncBottomNavSurface extends StatelessWidget {
  const FuncBottomNavSurface({
    super.key,
    required this.floating,
    required this.child,
    this.swell,
    this.stretch,
    this.glow,
    this.hold,
    this.steadyFrost = false,
  });

  final bool floating;
  final Widget child;
  final ValueListenable<double>? swell;
  final ValueListenable<double>? stretch;
  final ValueListenable<LiquidGlassGlow>? glow;
  final Rect? hold;
  final bool steadyFrost;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final dark = theme.isDark;
    final fill = colors.surfaces.floating;

    if (!floating) {
      return RepaintBoundary(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: fill,
            border: Border(top: BorderSide(color: colors.divider)),
          ),
          child: child,
        ),
      );
    }

    final isGlass =
        LiquidGlassSurface.resolveEffectiveMode(context) !=
        GlassMaterialMode.none;
    final pillStyle = LiquidGlassStyle.pill(colors);
    final resolvedShadows = isGlass
        ? ParfaitElevation.none
        : (dark
              ? ParfaitElevation.floatingDark
              : ParfaitElevation.floatingLight);

    final Widget glassBg = LiquidGlassSurface(
      borderRadius: ParfaitShape.pill,
      style: pillStyle,
      opaqueColor: fill,
      shadows: resolvedShadows,
      glowListenable: glow,
      hold: hold,
      steadyFrost: steadyFrost,
      child: const SizedBox.expand(),
    );

    final content = RepaintBoundary(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: ExcludeSemantics(
              child: IgnorePointer(child: RepaintBoundary(child: glassBg)),
            ),
          ),
          child,
        ],
      ),
    );

    if (swell == null && stretch == null) {
      return content;
    }
    return _DockPressTransform(swell: swell, stretch: stretch, child: content);
  }
}

/// Whole-dock paint-only uniform press & horizontal overdrag `TransformLayer`,
/// matching FlClash `ElasticPress` (`min(0.25, 16 / longestSide)` + `0.5x`
/// horizontal overdrag stretch) with zero widget rebuilds and zero resting layer.
class _DockPressTransform extends SingleChildRenderObjectWidget {
  const _DockPressTransform({this.swell, this.stretch, required super.child});

  final ValueListenable<double>? swell;
  final ValueListenable<double>? stretch;

  @override
  _RenderDockPressTransform createRenderObject(BuildContext context) =>
      _RenderDockPressTransform(swell: swell, stretch: stretch);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderDockPressTransform renderObject,
  ) {
    renderObject
      ..swell = swell
      ..stretch = stretch;
  }
}

class _RenderDockPressTransform extends RenderProxyBox {
  _RenderDockPressTransform({this._swell, this._stretch});

  ValueListenable<double>? _swell;
  set swell(ValueListenable<double>? value) {
    if (identical(value, _swell)) return;
    if (attached) {
      _swell?.removeListener(markNeedsPaint);
      value?.addListener(markNeedsPaint);
    }
    _swell = value;
    markNeedsPaint();
  }

  ValueListenable<double>? _stretch;
  set stretch(ValueListenable<double>? value) {
    if (identical(value, _stretch)) return;
    if (attached) {
      _stretch?.removeListener(markNeedsPaint);
      value?.addListener(markNeedsPaint);
    }
    _stretch = value;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _swell?.addListener(markNeedsPaint);
    _stretch?.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _swell?.removeListener(markNeedsPaint);
    _stretch?.removeListener(markNeedsPaint);
    super.detach();
  }

  double get _lift => _swell?.value ?? 0;
  double get _pullDx => _stretch?.value ?? 0;
  bool get _atRest => _lift.abs() <= 1e-4 && _pullDx.abs() <= 1e-4;

  Matrix4 get _transform {
    final swellScale = 1 + _lift * ElasticPress.growthOf(size.longestSide);
    final width = size.width > 0 ? size.width : 1.0;
    final scaleX = swellScale * (1 + _pullDx.abs() / width * _dockPullStretch);
    final scaleY = swellScale;
    final center = size.center(Offset.zero);
    return Matrix4.diagonal3Values(scaleX, scaleY, 1)..setTranslationRaw(
      center.dx * (1 - scaleX) + _pullDx,
      center.dy * (1 - scaleY),
      0,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null || size.isEmpty || _atRest) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    layer = context.pushTransform(
      needsCompositing,
      offset,
      _transform,
      super.paint,
      oldLayer: layer is TransformLayer ? layer as TransformLayer? : null,
    );
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final bounds = Offset.zero & size;
    if (bounds.contains(position) || _atRest) {
      return super.hitTest(result, position: position);
    }
    if (!MatrixUtils.transformRect(_transform, bounds).contains(position)) {
      return false;
    }
    return super.hitTest(
      result,
      position: Offset(
        clampDouble(position.dx, 0, size.width - precisionErrorTolerance),
        clampDouble(position.dy, 0, size.height - precisionErrorTolerance),
      ),
    );
  }
}

/// Full-width elastic navigation dock track featuring coupled spring touch
/// physics (pure 2D spring transforms; optional GPU glass via `LiquidGlassSurface`):
///
/// * **Instant pointer-down response** via raw [Listener] (no 18dp drag-slop
///   delay): pressing immediately lifts & expands the active lens, slides it
///   under the touched tab, and lights a subtle radial touch wash beneath the
///   finger (magnifying icons/labels up to 1.14x via a cached strip bitmap in
///   [DockLensComposite] to avoid Impeller CJK glyph atlas thrashing).
/// * **Coupled spring dragging**: dragging smoothly follows the finger on
///   [MotionSpring.spatialFast] with velocity-and-braking-driven jelly
///   deformation ([MotionSpring.dockJelly]), whole-dock horizontal edge
///   overdrag translation, cached-strip optical magnification under the lens,
///   100ms fling projection on release, and [AppHaptics.tick] only on discrete
///   slot crossings (`FB-10`).
class FuncBottomNavDock extends StatefulWidget {
  const FuncBottomNavDock({
    super.key,
    required this.floating,
    required this.height,
    required this.count,
    this.contentKey,
    required this.selectedIndex,
    required this.onSelected,
    required this.itemBuilder,
    this.onLensScrub,
    this.onLensScrubEnd,
  });

  final bool floating;
  final double height;
  final int count;
  final Object? contentKey;
  final int? selectedIndex;
  final ValueChanged<int> onSelected;

  /// Streams continuous fractional slot position while horizontally scrubbing
  /// the dock lens (null when scrub ends), letting [HomeBranchStack] drive its
  /// `_swipe` notifier directly without per-frame Riverpod writes.
  final ValueChanged<double?>? onLensScrub;

  /// Invoked when a continuous lens scrub finishes with the target slot index
  /// (or null on cancel). Returns true when the host took over settling and
  /// switching so the dock does not snap back or replay a full branch switch.
  final bool Function(int? targetIndex)? onLensScrubEnd;
  final Widget Function(int index, bool highlighted, VoidCallback onSemanticTap)
  itemBuilder;

  @override
  State<FuncBottomNavDock> createState() => _FuncBottomNavDockState();
}

class _FuncBottomNavDockState extends State<FuncBottomNavDock>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const double _overdragSlots = 0.35;
  static const double _pullLimitShare = 7 / 32;
  static const double _lensGrowth = 8.0;
  static const double _lensMagnify = 0.16;
  static const double _jellySpeed = 3.0;
  static const double _jellyStretch = 0.20;
  static const double _jellyBrake = 25.0;
  static const double _jellySquash = 0.15;
  static const double _jellyAspect = 1.4;
  static const double _jellyRest = 3e-3;
  static const double _liftSnapThreshold = 0.975;
  static const double _liftReleaseGap = 0.04;
  static const double _dragStartSlop = 4.0;
  static const double _flingLeadSeconds = 0.10;
  static const double _glowReach = 28.0;
  static const double _glowGrowth = 3.0;
  static const double _glowPeak = 0.06;
  static const double _glowWash = 0.7;

  late final DockSpringDriver _lens = DockSpringDriver(
    this,
    (widget.selectedIndex ?? 0).toDouble(),
  );
  late final DockSpringDriver _lift = DockSpringDriver(this, 0);
  late final DockSpringDriver _swell = DockSpringDriver(this, 0);
  late final DockSpringDriver _stretch = DockSpringDriver(this, 0);
  late final DockSpringDriver _jelly = DockSpringDriver(
    this,
    0,
    rest: _jellyRest,
  );
  late final DockSpringDriver _glow = DockSpringDriver(this, 0);
  late final DockSpringDriver _glowSpread = DockSpringDriver(this, 0);
  final ValueNotifier<Offset> _glowCenter = ValueNotifier<Offset>(Offset.zero);
  final ValueNotifier<LiquidGlassGlow> _touchGlow =
      ValueNotifier<LiquidGlassGlow>(LiquidGlassGlow.none);
  final ValueNotifier<int> _touchSignal = ValueNotifier<int>(0);
  late final ValueNotifier<int?> _activeSlot = ValueNotifier<int?>(
    widget.selectedIndex,
  );

  late final Listenable _lensMotion = Listenable.merge([
    _lens,
    _lift,
    _jelly,
    _touchSignal,
  ]);
  late final Listenable _glowMotion = Listenable.merge([_glow, _glowCenter]);

  int? _pointer;
  int? _pressedIndex;
  int? _committedIndex;
  double _pressX = 0;
  double _pressY = 0;
  bool _dragging = false;
  bool _dropping = false;
  bool _droppingSwell = false;
  bool _pressScaling = false;
  double _dockWidth = 0;
  VelocityTracker? _velocityTracker;

  int get _lastIndex => math.max(0, widget.count - 1);
  double get _trackWidth => math.max(1.0, _dockWidth - 2 * ParfaitSpacing.xs);

  void _springLens(double target) => _lens.springTo(
    target,
    MotionTokens.spring(context, MotionSpring.dockTravel),
  );

  void _updateTouchGlow() {
    final g = _glow.value.clamp(0.0, 1.0);
    if (g <= 0.001) {
      if (_touchGlow.value != LiquidGlassGlow.none) {
        _touchGlow.value = LiquidGlassGlow.none;
      }
      return;
    }
    _touchGlow.value = LiquidGlassGlow(
      center: _glowCenter.value,
      reach: _glowReach * (1 + _glowGrowth * _glowSpread.value.clamp(0.0, 1.0)),
      strength: _glowPeak * g * g,
      wash: _glowWash,
    );
  }

  void _syncActiveSlot() {
    final next = _pointer != null
        ? _pressedIndex
        : (_committedIndex ?? widget.selectedIndex);
    if (_activeSlot.value != next) _activeSlot.value = next;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lens
      ..addListener(_driveJelly)
      ..addListener(_maybeDropLift);
    _lift.addListener(_maybeDropLift);
    _swell
      ..addListener(_maybeDropSwell)
      ..addListener(_syncPressScaling);
    _stretch.addListener(_syncPressScaling);
    _glow.addListener(_updateTouchGlow);
    _glowSpread.addListener(_updateTouchGlow);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _pointer != null) {
      _finishPointer(commit: false);
    }
  }

  @override
  void didUpdateWidget(covariant FuncBottomNavDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_pointer != null) return;
    if (widget.selectedIndex != oldWidget.selectedIndex ||
        widget.selectedIndex == _committedIndex) {
      _committedIndex = null;
    }
    _syncActiveSlot();
    final next = widget.selectedIndex;
    if (next == null) return;
    final target = next.clamp(0, _lastIndex).toDouble();
    final prev = oldWidget.selectedIndex;
    if (prev == next && oldWidget.count == widget.count) return;
    if (prev == null) {
      _lens.jumpTo(target);
    } else {
      _springLens(target);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _lens
      ..removeListener(_driveJelly)
      ..removeListener(_maybeDropLift)
      ..dispose();
    _lift
      ..removeListener(_maybeDropLift)
      ..dispose();
    _swell
      ..removeListener(_maybeDropSwell)
      ..removeListener(_syncPressScaling)
      ..dispose();
    _stretch.removeListener(_syncPressScaling);
    _glow
      ..removeListener(_updateTouchGlow)
      ..dispose();
    _glowSpread
      ..removeListener(_updateTouchGlow)
      ..dispose();
    for (final c in <ChangeNotifier>[
      _stretch,
      _jelly,
      _glowCenter,
      _touchGlow,
      _touchSignal,
      _activeSlot,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _driveJelly() {
    if (!MotionTokens.enabled(context)) return;
    final v = _lens.velocity;
    final braking = math.max(0.0, -_lens.acceleration * v.sign);
    final next =
        _jellyStretch * dockSaturate(v.abs() / _jellySpeed) -
        _jellySquash * dockSaturate(braking / _jellyBrake);
    if ((next == 0 && _jelly.target != 0) ||
        (next - _jelly.target).abs() > 0.004) {
      _jelly.springTo(
        next,
        MotionTokens.spring(context, MotionSpring.dockJelly),
      );
    }
  }

  bool get _atRest =>
      _pointer == null &&
      !_dropping &&
      _lift.value <= 0.001 &&
      (_lens.target - _lens.value).abs() <= 0.001;

  void _clearStaleCommit() {
    _committedIndex = null;
    _syncActiveSlot();
    final fallback = widget.selectedIndex;
    if (fallback == null) return;
    final target = fallback.clamp(0, _lastIndex).toDouble();
    if ((_lens.target - target).abs() > 0.001) _springLens(target);
  }

  void _maybeDropLift() {
    if (_pointer != null) return;
    if (_dropping) {
      if (_lift.value < _liftSnapThreshold && MotionTokens.enabled(context)) {
        return;
      }
      if ((_lens.target - _lens.value).abs() > _liftReleaseGap) return;
      _dropping = false;
      _lift.springTo(0, MotionTokens.spring(context, MotionSpring.dockLift));
      return;
    }
    if (_committedIndex == null || !_atRest) return;
    if (!MotionTokens.enabled(context)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _committedIndex != null && _atRest) _clearStaleCommit();
      });
      return;
    }
    _clearStaleCommit();
  }

  void _syncPressScaling() {
    final active =
        widget.floating &&
        (_swell.value.abs() > 1e-4 || _stretch.value.abs() > 1e-4);
    if (active == _pressScaling) return;
    _pressScaling = active;
    _touchSignal.value++;
  }

  void _maybeDropSwell() {
    if (_pointer != null || !_droppingSwell) return;
    final spring = MotionTokens.spring(context, MotionSpring.dockPress);
    if (spring == null || !MotionScope.pressFeedbackOf(context)) {
      _droppingSwell = false;
      _swell.jumpTo(0);
      return;
    }
    if (_swell.target > 0 && _swell.value < _liftSnapThreshold) return;
    _droppingSwell = false;
    _swell.springTo(0, spring);
  }

  double _slotPositionForDx(double dx, TextDirection direction) {
    final slotWidth = _trackWidth / math.max(1, widget.count);
    final rawDx = direction == TextDirection.rtl ? _dockWidth - dx : dx;
    final localDx = rawDx - ParfaitSpacing.xs;
    final raw = (localDx / slotWidth) - 0.5;
    if (raw < 0) return dockAsymptoticRubberBand(raw, _overdragSlots);
    if (raw > _lastIndex) {
      return _lastIndex +
          dockAsymptoticRubberBand(raw - _lastIndex, _overdragSlots);
    }
    return raw;
  }

  int _indexAt(double position) => position.round().clamp(0, _lastIndex);

  Offset _clampGlow(Offset pos) => Offset(
    _dockWidth > 0 ? pos.dx.clamp(0.0, _dockWidth) : pos.dx,
    pos.dy.clamp(0.0, widget.height),
  );

  void _handlePointerDown(PointerDownEvent event) {
    if (_pointer != null || widget.count <= 0) return;
    if (event.buttons != 0 && (event.buttons & kPrimaryButton) == 0) return;
    _pointer = event.pointer;
    _velocityTracker = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.localPosition);
    _pressX = event.localPosition.dx;
    _pressY = event.localPosition.dy;
    _dragging = false;
    _dropping = false;
    _droppingSwell = false;
    _glowCenter.value = _clampGlow(event.localPosition);

    final pos = _slotPositionForDx(
      event.localPosition.dx,
      Directionality.of(context),
    );
    final index = _indexAt(pos);
    _committedIndex = null;
    _pressedIndex = index;
    _syncActiveSlot();

    _lift.springTo(1, MotionTokens.spring(context, MotionSpring.dockLift));
    if (MotionTokens.enabled(context) && MotionScope.pressFeedbackOf(context)) {
      _swell.springTo(1, MotionTokens.spring(context, MotionSpring.dockPress));
    }
    _glowSpread.jumpTo(0);
    _glow.springTo(1, MotionTokens.spring(context, MotionSpring.dockGlowIn));
    _updateTouchGlow();
    _springLens(index.toDouble());
    _touchSignal.value++;
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (event.pointer != _pointer || widget.count <= 1) return;
    _velocityTracker?.addPosition(event.timeStamp, event.localPosition);
    _glowCenter.value = _clampGlow(event.localPosition);
    _updateTouchGlow();
    if (!_dragging) {
      final dx = (event.localPosition.dx - _pressX).abs();
      final dy = (event.localPosition.dy - _pressY).abs();
      // Vertical movement off the non-scrolling dock never cancels the pressed
      // tab; only a dominant horizontal drag starts continuous lens scrubbing.
      if (dy > dx) return;
      if (dx < _dragStartSlop) return;
      _dragging = true;
    }

    final direction = Directionality.of(context);
    final pos = _slotPositionForDx(event.localPosition.dx, direction);
    _lens.springTo(pos, MotionTokens.spring(context, MotionSpring.dockFollow));
    widget.onLensScrub?.call(pos.clamp(0.0, _lastIndex.toDouble()));

    if (widget.floating &&
        _dockWidth > 0 &&
        MotionTokens.enabled(context) &&
        MotionScope.pressFeedbackOf(context)) {
      final overshoot =
          event.localPosition.dx -
          event.localPosition.dx.clamp(0.0, _dockWidth);
      final pullLimit = widget.height * _pullLimitShare;
      _stretch.springTo(
        dockAsymptoticRubberBand(overshoot, pullLimit),
        MotionTokens.spring(context, MotionSpring.dockTrack),
      );
    }

    final nextIndex = _indexAt(pos);
    if (nextIndex != _pressedIndex) {
      _pressedIndex = nextIndex;
      _syncActiveSlot();
      AppHaptics.tick();
    }
  }

  void _handlePointerEnd(PointerEvent event) {
    if (event.pointer != _pointer) return;
    _finishPointer(commit: event is PointerUpEvent);
  }

  void _finishPointer({required bool commit}) {
    _pointer = null;
    final tracker = _velocityTracker;
    _velocityTracker = null;
    var targetIndex = _pressedIndex ?? widget.selectedIndex ?? 0;

    if (commit && _dragging && tracker != null && widget.count > 1) {
      final vx = tracker.getVelocity().pixelsPerSecond.dx;
      final slotWidth = _trackWidth / widget.count;
      final dir = Directionality.of(context) == TextDirection.ltr ? 1 : -1;
      final lead = (vx / slotWidth) * dir * _flingLeadSeconds;
      final projected = (_lens.target + lead)
          .round()
          .clamp(targetIndex - 1, targetIndex + 1)
          .clamp(0, _lastIndex);
      if (projected != targetIndex) {
        targetIndex = projected;
        AppHaptics.tick();
      }
    }

    final finalIndex = commit
        ? targetIndex
        : (widget.selectedIndex ?? targetIndex);
    final wasDragging = _dragging;
    _pressedIndex = null;
    _committedIndex = commit ? finalIndex : null;
    _dragging = false;
    _dropping = true;
    _syncActiveSlot();

    _stretch.springTo(0, MotionTokens.spring(context, MotionSpring.dockPress));
    _droppingSwell = _swell.target > 0 || _swell.value > 0;
    _maybeDropSwell();
    final glowOut = MotionTokens.spring(context, MotionSpring.dockGlowOut);
    _glow.springTo(0, glowOut);
    _glowSpread.springTo(1, glowOut);
    _springLens(finalIndex.toDouble());
    _maybeDropLift();
    _touchSignal.value++;
    final scrubHandled =
        wasDragging &&
        (widget.onLensScrubEnd?.call(commit ? finalIndex : null) ?? false);
    if (wasDragging && !scrubHandled) widget.onLensScrub?.call(null);
    if (commit && !scrubHandled) widget.onSelected(finalIndex);
  }

  @override
  Widget build(BuildContext context) {
    final direction = Directionality.of(context);
    final theme = ParfaitTheme.of(context);
    final dark = theme.isDark;

    final dockCore = LayoutBuilder(
      builder: (context, constraints) {
        _dockWidth = constraints.maxWidth;
        final trackWidth = math.max(0.0, _dockWidth - 2 * ParfaitSpacing.xs);
        final slotWidth = widget.count > 0 ? trackWidth / widget.count : 0.0;

        final effectiveGlass = widget.floating
            ? LiquidGlassSurface.resolveEffectiveMode(context)
            : GlassMaterialMode.none;
        final isGlass = effectiveGlass != GlassMaterialMode.none;
        final motionEnabled = MotionTokens.enabled(context);
        final colors = theme.colors;
        final activeColor = colors.accentText;
        final lensBrightness = isGlass
            ? LiquidGlassStyle.lensContent(colors).brightness
            : 1.0;
        final contentVersion = Object.hash(
          dark,
          isGlass,
          activeColor,
          widget.count,
          widget.contentKey,
          direction,
          Localizations.maybeLocaleOf(context),
          MediaQuery.textScalerOf(context),
          MediaQuery.boldTextOf(context),
        );

        Widget buildRow(int? highlightedSlot, {bool allHighlighted = false}) =>
            Row(
              children: [
                for (var i = 0; i < widget.count; i++)
                  Expanded(
                    child: widget.itemBuilder(
                      i,
                      allHighlighted || i == highlightedSlot,
                      () => widget.onSelected(i),
                    ),
                  ),
              ],
            );

        final track = SizedBox(
          height: widget.height,
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _handlePointerDown,
            onPointerMove: _handlePointerMove,
            onPointerUp: _handlePointerEnd,
            onPointerCancel: _handlePointerEnd,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                if (!isGlass)
                  Positioned.fill(
                    child: ExcludeSemantics(
                      child: IgnorePointer(
                        child: AnimatedBuilder(
                          animation: _glowMotion,
                          builder: (context, _) {
                            final g = _glow.value.clamp(0.0, 1.0);
                            if (g <= 0.005) return const SizedBox.shrink();
                            return ClipRSuperellipse(
                              borderRadius: widget.floating
                                  ? ParfaitShape.pill
                                  : BorderRadius.zero,
                              child: CustomPaint(
                                painter: DockTouchGlowPainter(
                                  center: _glowCenter.value,
                                  strength: g,
                                  dark: dark,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.all(ParfaitSpacing.xs),
                  child: ValueListenableBuilder<int?>(
                    valueListenable: _activeSlot,
                    builder: (context, activeSlot, _) {
                      final settledRow = buildRow(activeSlot);
                      Widget? restingUnselectedRow;
                      Widget? activeLensRow;
                      return AnimatedBuilder(
                        animation: _lensMotion,
                        builder: (context, _) {
                          final showLens =
                              activeSlot != null && widget.count > 0;
                          final maxSlot = _lastIndex.toDouble();
                          final lensPos = _lens.value.clamp(
                            -_overdragSlots,
                            maxSlot + _overdragSlots,
                          );
                          final lift = _lift.value.clamp(0.0, 1.0);
                          final jelly = _jelly.value.clamp(-0.22, 0.22);
                          final baseLeft = direction == TextDirection.rtl
                              ? (widget.count - 1 - lensPos) * slotWidth
                              : lensPos * slotWidth;
                          final trackHeight = math.max(
                            1.0,
                            widget.height - 2 * ParfaitSpacing.xs,
                          );
                          final growth = _lensGrowth * 2 * lift;
                          final lensWidth = math.max(
                            1.0,
                            (slotWidth + growth) * (1 + jelly),
                          );
                          final lensHeight = math.max(
                            1.0,
                            (trackHeight + growth) * (1 - jelly * _jellyAspect),
                          );
                          final lensRect = Rect.fromCenter(
                            center: Offset(
                              baseLeft + slotWidth * 0.5,
                              trackHeight * 0.5,
                            ),
                            width: lensWidth,
                            height: lensHeight,
                          );
                          final lensSettled =
                              showLens &&
                              _pointer == null &&
                              !_pressScaling &&
                              lift <= 0.001 &&
                              jelly.abs() <= 0.001 &&
                              widget.selectedIndex != null &&
                              (lensPos - widget.selectedIndex!).abs() <= 0.001;
                          final useLensComposite = showLens && !lensSettled;

                          final lensTrackHold = Rect.fromLTRB(
                            -(slotWidth * 0.5 + _lensGrowth + 16.0),
                            -(_lensGrowth * 2.0 + 16.0),
                            trackWidth + slotWidth * 0.5 + _lensGrowth + 16.0,
                            trackHeight + _lensGrowth * 2.0 + 16.0,
                          );

                          return Stack(
                            clipBehavior: Clip.none,
                            children: [
                              if (showLens)
                                Positioned.fromRect(
                                  rect: lensRect,
                                  child: ExcludeSemantics(
                                    child: IgnorePointer(
                                      child: isGlass
                                          ? LensGlass(
                                              key: const ValueKey(
                                                'nav-sliding-lens',
                                              ),
                                              lift: lift,
                                              fill: dockRestingPlatterColor(
                                                colors,
                                              ),
                                              shadow: dockLensShadow(colors),
                                              hold: lensTrackHold.shift(
                                                -lensRect.topLeft,
                                              ),
                                            )
                                          : DecoratedBox(
                                              key: const ValueKey(
                                                'nav-sliding-lens',
                                              ),
                                              decoration: navLensDecoration(
                                                context,
                                                lift: lift,
                                                glass: false,
                                              ),
                                            ),
                                    ),
                                  ),
                                ),
                              DockLensComposite(
                                showLens: useLensComposite,
                                lensRect: lensRect,
                                magnify: motionEnabled
                                    ? 1.0 + _lensMagnify * lift
                                    : 1.0,
                                contentVersion: contentVersion,
                                activeChild: useLensComposite
                                    ? (activeLensRow ??= DockLensLightScope(
                                        brightness: lensBrightness,
                                        child: buildRow(
                                          null,
                                          allHighlighted: true,
                                        ),
                                      ))
                                    : null,
                                child: useLensComposite
                                    ? (restingUnselectedRow ??= buildRow(null))
                                    : settledRow,
                              ),
                            ],
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );

        final dockHold = widget.floating && isGlass && _dockWidth > 0
            ? Rect.fromLTRB(-24.0, -4.0, _dockWidth + 24.0, widget.height + 4.0)
            : null;
        return FuncBottomNavSurface(
          floating: widget.floating,
          swell: widget.floating ? _swell : null,
          stretch: widget.floating ? _stretch : null,
          glow: widget.floating && isGlass ? _touchGlow : null,
          hold: dockHold,
          steadyFrost: dockHold != null,
          child: widget.floating ? track : SafeArea(top: false, child: track),
        );
      },
    );

    return dockCore;
  }
}
