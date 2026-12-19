import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../core/settings/theme_appearance_settings.dart';
import '../haptics/app_haptics.dart';
import '../motion/motion_tokens.dart';
import '../ui/glass/liquid_glass_surface.dart';
import '../ui/theme/glass_scope.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_elevation.dart';
import '../ui/tokens/parfait_shape.dart';
import '../ui/tokens/parfait_spacing.dart';
import 'func_bottom_nav_item.dart' show DockDirectTintScope;
import 'func_bottom_nav_lens.dart';

export 'func_bottom_nav_item.dart';

/// Persistent-ticker spring driver: retargeting on every 60–120Hz pointer
/// event re-anchors the simulation without restarting the ticker (avoiding
/// `AnimationController.animateWith`'s `t = 0` freeze during continuous drags)
/// while computing frame-rate-independent analytical acceleration.
class _SpringDriver extends ChangeNotifier {
  _SpringDriver(TickerProvider vsync, this._value) : _target = _value {
    _ticker = vsync.createTicker(_onTick);
  }

  static const _rest = 1e-3;
  late final Ticker _ticker;
  double _value;
  double _target;
  SpringSimulation? _simulation;
  SpringDescription? _spring;
  double _nowSec = 0;
  double _startSec = 0;

  double get value => _value;
  double get target => _simulation == null ? _value : _target;
  double get velocity => _simulation?.dx(_nowSec - _startSec) ?? 0;

  double get acceleration {
    final s = _spring;
    if (_simulation == null || s == null) return 0;
    return (s.stiffness * (_target - _value) - s.damping * velocity) / s.mass;
  }

  void jumpTo(double next) {
    _simulation = null;
    _spring = null;
    _ticker.stop();
    _value = next;
    _target = next;
    notifyListeners();
  }

  void springTo(double next, SpringDescription? spring) {
    if (spring == null) {
      jumpTo(next);
      return;
    }
    final v = velocity;
    _simulation = SpringSimulation(
      spring,
      _value,
      next,
      v,
      tolerance: Tolerance(
        distance: _rest,
        velocity: _rest * math.sqrt(spring.stiffness / spring.mass),
      ),
    );
    _spring = spring;
    _target = next;
    if (_ticker.isActive) {
      _startSec = _nowSec;
      return;
    }
    _nowSec = _startSec = 0;
    _ticker.start();
  }

  void _onTick(Duration elapsed) {
    _nowSec = elapsed.inMicroseconds / Duration.microsecondsPerSecond;
    final sim = _simulation;
    if (sim == null) {
      _ticker.stop();
      return;
    }
    final dt = _nowSec - _startSec;
    if (sim.isDone(dt)) {
      _value = _target;
      _simulation = null;
      _spring = null;
      _ticker.stop();
    } else {
      _value = sim.x(dt);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }
}

/// Smooth asymptotic rubber-band curve (never hard-clips on overdrag).
double _asymptoticRubberBand(double overshoot, double limit) {
  if (overshoot == 0 || limit <= 0) return 0;
  final pull = 1 - 1 / (overshoot.abs() * 0.55 / limit + 1);
  return limit * pull * overshoot.sign;
}

double _saturate(double value) => 1 - 2 / (math.exp(2 * value) + 1);

/// Neutral elevated surface for [FuncBottomNav] across Android and iOS:
/// renders either a floating stadium capsule (`floating: true`, routed through
/// [LiquidGlassSurface] so `GlassMaterialMode.none` stays opaque with zero
/// `BackdropFilter` overhead and `standard`/`ultra` render continuous frosted
/// glass) or a full-width opaque docked bar (`floating: false`).
class FuncBottomNavSurface extends StatelessWidget {
  const FuncBottomNavSurface({
    super.key,
    required this.floating,
    required this.child,
  });

  final bool floating;
  final Widget child;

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

    return RepaintBoundary(
      child: LiquidGlassSurface(
        borderRadius: ParfaitShape.pill,
        opaqueColor: fill,
        shadows: dark
            ? ParfaitElevation.floatingDark
            : ParfaitElevation.floatingLight,
        child: child,
      ),
    );
  }
}

/// Neutral full-cell sliding pill platter / lifted lens decoration.
/// Never uses a pink accent fill.
ShapeDecoration navLensDecoration(
  BuildContext context, {
  double lift = 0,
  double opacity = 1,
}) {
  final dark = ParfaitTheme.of(context).isDark;
  final isGlass = GlassScope.of(context) != GlassMaterialMode.none;
  final t = lift.clamp(0.0, 1.0);
  final alpha = opacity.clamp(0.0, 1.0);
  Color scaleAlpha(Color c) =>
      alpha >= 1 ? c : c.withValues(alpha: c.a * alpha);

  Color lerpPremul(Color a, Color b) {
    final outA = ui.lerpDouble(a.a, b.a, t)!;
    if (outA <= 0) return const Color(0x00000000);
    return scaleAlpha(
      Color.from(
        alpha: outA,
        red: ui.lerpDouble(a.r * a.a, b.r * b.a, t)! / outA,
        green: ui.lerpDouble(a.g * a.a, b.g * b.a, t)! / outA,
        blue: ui.lerpDouble(a.b * a.a, b.b * b.a, t)! / outA,
      ),
    );
  }

  final resting = dark
      ? (isGlass ? const Color(0x22FFFFFF) : const Color(0x1AFFFFFF))
      : (isGlass ? const Color(0x14000000) : const Color(0x12000000));
  final liftedTop = dark ? const Color(0x3DFFFFFF) : const Color(0xCCFFFFFF);
  final liftedBottom = dark ? const Color(0x1FFFFFFF) : const Color(0x88FFFFFF);
  final top = lerpPremul(resting, liftedTop);
  final bottom = lerpPremul(resting, liftedBottom);
  final useGradient = t > 0.01;

  final restingRim = dark ? const Color(0x1EFFFFFF) : const Color(0x12000000);
  final liftedRim = dark ? const Color(0x42FFFFFF) : const Color(0x22000000);
  final side = alpha > 0.01
      ? BorderSide(
          color: lerpPremul(restingRim, liftedRim),
          width: ui.lerpDouble(0.75, 0.9, t)!,
        )
      : BorderSide.none;

  final shadows = t > 0.01 && alpha > 0.01
      ? [
          BoxShadow(
            color: const Color(
              0xFF000000,
            ).withValues(alpha: (dark ? 0.32 : 0.12) * t * alpha),
            blurRadius: 12 * t,
            offset: Offset(0, 3 * t),
          ),
        ]
      : null;

  return ShapeDecoration(
    color: useGradient ? null : top,
    gradient: useGradient
        ? LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [top, bottom],
          )
        : null,
    shape: StadiumBorder(side: side),
    shadows: shadows,
  );
}

/// Full-width elastic navigation dock track featuring coupled spring touch
/// physics (pure 2D spring transforms; optional GPU glass via `LiquidGlassSurface`):
///
/// * **Instant pointer-down response** via raw [Listener] (no 18dp drag-slop
///   delay): pressing immediately lifts & expands the active lens, slides it
///   under the touched tab, and lights a subtle radial touch wash beneath the
///   finger (kept at strict 1.0x text scale to avoid Impeller CJK glyph atlas
///   thrashing).
/// * **Coupled spring dragging**: dragging smoothly follows the finger on
///   [MotionSpring.spatialFast] with velocity-and-braking-driven jelly
///   deformation ([MotionSpring.dockJelly]), whole-dock horizontal edge
///   overdrag translation, 1.0x optical tinting under the lens, 100ms fling
///   projection on release, and [AppHaptics.tick] only on discrete slot
///   crossings (`FB-10`).
class FuncBottomNavDock extends StatefulWidget {
  const FuncBottomNavDock({
    super.key,
    required this.floating,
    required this.height,
    required this.count,
    required this.selectedIndex,
    required this.onSelected,
    required this.itemBuilder,
    this.onLensScrub,
    this.onLensScrubEnd,
  });

  final bool floating;
  final double height;
  final int count;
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
  static const double _overdragSlots = 0.32;
  static const double _pullLimitShare = 7 / 32;
  static const double _lensLiftScale = 0.11;
  static const double _jellySpeed = 3.2;
  static const double _jellyStretch = 0.16;
  static const double _jellyBrake = 26.0;
  static const double _jellySquash = 0.12;
  static const double _liftSnapThreshold = 0.92;
  static const double _liftReleaseGap = 0.06;
  static const double _dragStartSlop = 4.0;
  static const double _verticalCancelSlop = 12.0;
  static const double _flingLeadSeconds = 0.10;

  late final _SpringDriver _lens = _SpringDriver(
    this,
    (widget.selectedIndex ?? 0).toDouble(),
  );
  late final _SpringDriver _lift = _SpringDriver(this, 0);
  late final _SpringDriver _stretch = _SpringDriver(this, 0);
  late final _SpringDriver _jelly = _SpringDriver(this, 0);
  late final _SpringDriver _glow = _SpringDriver(this, 0);
  final ValueNotifier<Offset> _glowCenter = ValueNotifier<Offset>(Offset.zero);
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
  double _pressX = 0;
  double _pressY = 0;
  bool _dragging = false;
  bool _dropping = false;
  double _dockWidth = 0;
  VelocityTracker? _velocityTracker;

  int get _lastIndex => math.max(0, widget.count - 1);

  void _syncActiveSlot() {
    final next = _pointer != null ? _pressedIndex : widget.selectedIndex;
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
    _syncActiveSlot();
    final next = widget.selectedIndex;
    if (next == null) return;
    final target = next.clamp(0, _lastIndex).toDouble();
    final prev = oldWidget.selectedIndex;
    if (prev == next && oldWidget.count == widget.count) return;
    if (prev == null) {
      _lens.jumpTo(target);
    } else {
      _lens.springTo(
        target,
        MotionTokens.spring(context, MotionSpring.expressiveSpatialFast),
      );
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
    for (final c in <ChangeNotifier>[
      _stretch,
      _jelly,
      _glow,
      _glowCenter,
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
        _jellyStretch * _saturate(v.abs() / _jellySpeed) -
        _jellySquash * _saturate(braking / _jellyBrake);
    if ((next == 0 && _jelly.target != 0) ||
        (next - _jelly.target).abs() > 0.004) {
      _jelly.springTo(
        next,
        MotionTokens.spring(context, MotionSpring.dockJelly),
      );
    }
  }

  void _maybeDropLift() {
    if (!_dropping || _pointer != null) return;
    if (_lift.value < _liftSnapThreshold && MotionTokens.enabled(context)) {
      return;
    }
    if ((_lens.target - _lens.value).abs() > _liftReleaseGap) return;
    _dropping = false;
    _lift.springTo(
      0,
      MotionTokens.spring(context, MotionSpring.spatialDefault),
    );
  }

  double _slotPositionForDx(double dx, TextDirection direction) {
    final trackWidth = math.max(1.0, _dockWidth - 2 * ParfaitSpacing.xs);
    final slotWidth = trackWidth / math.max(1, widget.count);
    final rawDx = direction == TextDirection.rtl ? _dockWidth - dx : dx;
    final localDx = rawDx - ParfaitSpacing.xs;
    final raw = (localDx / slotWidth) - 0.5;
    if (raw < 0) return _asymptoticRubberBand(raw, _overdragSlots);
    if (raw > _lastIndex) {
      return _lastIndex +
          _asymptoticRubberBand(raw - _lastIndex, _overdragSlots);
    }
    return raw;
  }

  int _indexAt(double position) => position.round().clamp(0, _lastIndex);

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
    _glowCenter.value = event.localPosition;

    final pos = _slotPositionForDx(
      event.localPosition.dx,
      Directionality.of(context),
    );
    final index = _indexAt(pos);
    _pressedIndex = index;
    _syncActiveSlot();

    final travelSpring = MotionTokens.spring(
      context,
      MotionSpring.expressiveSpatialFast,
    );
    final liftSpring = MotionTokens.spring(
      context,
      MotionSpring.spatialDefault,
    );
    _lift.springTo(1, liftSpring);
    _glow.springTo(1, MotionTokens.spring(context, MotionSpring.effectsFast));
    _lens.springTo(index.toDouble(), travelSpring);
    _touchSignal.value++;
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (event.pointer != _pointer || widget.count <= 1) return;
    _velocityTracker?.addPosition(event.timeStamp, event.localPosition);
    _glowCenter.value = event.localPosition;
    if (!_dragging) {
      final dx = event.localPosition.dx - _pressX;
      final dy = event.localPosition.dy - _pressY;
      if (dy.abs() > _verticalCancelSlop && dy.abs() > dx.abs() * 1.5) {
        _finishPointer(commit: false);
        return;
      }
      if (dx.abs() < _dragStartSlop) return;
      _dragging = true;
    }

    final direction = Directionality.of(context);
    final pos = _slotPositionForDx(event.localPosition.dx, direction);
    _lens.springTo(pos, MotionTokens.spring(context, MotionSpring.spatialFast));
    widget.onLensScrub?.call(pos.clamp(0.0, _lastIndex.toDouble()));

    if (widget.floating && _dockWidth > 0) {
      final overshoot =
          event.localPosition.dx -
          event.localPosition.dx.clamp(0.0, _dockWidth);
      final pullLimit = widget.height * _pullLimitShare;
      _stretch.springTo(
        _asymptoticRubberBand(overshoot, pullLimit),
        MotionTokens.spring(context, MotionSpring.spatialFast),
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
      final trackWidth = math.max(1.0, _dockWidth - 2 * ParfaitSpacing.xs);
      final slotWidth = trackWidth / widget.count;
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
    _dragging = false;
    _dropping = true;
    _syncActiveSlot();

    final pressSpring = MotionTokens.spring(context, MotionSpring.dockPress);
    final travelSpring = MotionTokens.spring(
      context,
      MotionSpring.expressiveSpatialFast,
    );
    _stretch.springTo(0, pressSpring);
    _glow.springTo(
      0,
      MotionTokens.spring(context, MotionSpring.spatialDefault),
    );
    _lens.springTo(finalIndex.toDouble(), travelSpring);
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
                // Finger-origin soft radial touch light wash, clipped to the pill.
                Positioned.fill(
                  child: ExcludeSemantics(
                    child: IgnorePointer(
                      child: ClipRSuperellipse(
                        borderRadius: widget.floating
                            ? ParfaitShape.pill
                            : BorderRadius.zero,
                        child: AnimatedBuilder(
                          animation: _glowMotion,
                          builder: (context, _) {
                            final g = _glow.value.clamp(0.0, 1.0);
                            if (g <= 0.005) return const SizedBox.shrink();
                            return CustomPaint(
                              painter: _TouchGlowPainter(
                                center: _glowCenter.value,
                                strength: g,
                                dark: dark,
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(ParfaitSpacing.xs),
                  child: AnimatedBuilder(
                    animation: _lensMotion,
                    builder: (context, itemsChild) {
                      final showLens =
                          _activeSlot.value != null && widget.count > 0;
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
                      final scaleX = 1.0 + _lensLiftScale * lift + jelly;
                      final scaleY = 1.0 + _lensLiftScale * lift - jelly * 0.65;
                      final lensRect = Rect.fromCenter(
                        center: Offset(
                          baseLeft + slotWidth / 2,
                          trackHeight / 2,
                        ),
                        width: slotWidth * scaleX,
                        height: trackHeight * scaleY,
                      );
                      final activeColor = theme.colors.accentText;
                      // When the lens is settled on the active tab, paint the
                      // active tab's tint directly and disable DockLensComposite
                      // so normal home scrolling pays 0 ClipPath/ColorFilter
                      // compositor layers instead of 4. Because DockLensComposite
                      // paints at strict 1.0x scale (zero glyph-atlas churn),
                      // enabling it whenever the lens is in motion preserves
                      // smooth optical tinting during press, tap, drag & rebound.
                      final lensSettled =
                          showLens &&
                          _pointer == null &&
                          lift <= 0.001 &&
                          jelly.abs() <= 0.001 &&
                          widget.selectedIndex != null &&
                          (lensPos - widget.selectedIndex!).abs() <= 0.001;
                      final useLensComposite = showLens && !lensSettled;

                      return Stack(
                        clipBehavior: Clip.none,
                        children: [
                          if (showLens)
                            Positioned.fromRect(
                              rect: lensRect,
                              child: ExcludeSemantics(
                                child: IgnorePointer(
                                  child: DecoratedBox(
                                    key: const ValueKey('nav-sliding-lens'),
                                    decoration: navLensDecoration(
                                      context,
                                      lift: lift,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          DockLensComposite(
                            showLens: useLensComposite,
                            lensRect: lensRect,
                            activeColor: activeColor,
                            child: DockDirectTintScope(
                              directTint: !useLensComposite,
                              child: itemsChild!,
                            ),
                          ),
                        ],
                      );
                    },
                    child: ValueListenableBuilder<int?>(
                      valueListenable: _activeSlot,
                      builder: (context, activeSlot, _) => Row(
                        children: [
                          for (var i = 0; i < widget.count; i++)
                            Expanded(
                              child: widget.itemBuilder(
                                i,
                                i == activeSlot,
                                () => widget.onSelected(i),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );

        final surface = FuncBottomNavSurface(
          floating: widget.floating,
          child: widget.floating ? track : SafeArea(top: false, child: track),
        );

        if (!widget.floating) return surface;

        return AnimatedBuilder(
          animation: _stretch,
          builder: (context, child) {
            final pullDx = _stretch.value;
            final resting = pullDx.abs() < 0.05;
            // Pure horizontal translation on edge overdrag — never apply
            // continuous fractional scaling over the text-bearing dock, which
            // busts Impeller's CJK glyph atlas on every press/release frame.
            final matrix = resting
                ? Matrix4.identity()
                : (Matrix4.identity()..setTranslationRaw(pullDx, 0, 0));
            // Keep Transform permanently mounted so pressing/releasing never
            // unmounts and recreates FuncBottomNavSurface / LiquidGlassSurface.
            return Transform(
              alignment: Alignment.center,
              transform: matrix,
              child: child,
            );
          },
          child: surface,
        );
      },
    );

    return dockCore;
  }
}

class _TouchGlowPainter extends CustomPainter {
  const _TouchGlowPainter({
    required this.center,
    required this.strength,
    required this.dark,
  });

  final Offset center;
  final double strength;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = math.max(size.height * 1.15, 64.0);
    final peakAlpha = (dark ? 0.15 : 0.10) * strength;
    final paint = Paint()
      ..shader = ui.Gradient.radial(center, radius, [
        dark
            ? Color.from(alpha: peakAlpha, red: 1, green: 1, blue: 1)
            : Color.from(alpha: peakAlpha, red: 0, green: 0, blue: 0),
        const Color(0x00000000),
      ]);
    canvas.drawRect(Offset.zero & size, paint);
  }

  @override
  bool shouldRepaint(covariant _TouchGlowPainter oldDelegate) =>
      oldDelegate.center != center ||
      oldDelegate.strength != strength ||
      oldDelegate.dark != dark;
}
