import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../../core/settings/theme_appearance_settings.dart';
import '../haptics/app_haptics.dart';
import '../motion/motion_tokens.dart';
import '../ui/glass/liquid_glass_surface.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_elevation.dart';
import '../ui/tokens/parfait_shape.dart';
import '../ui/tokens/parfait_spacing.dart';
import 'func_bottom_nav_item.dart' show DockDirectTintScope;
import 'func_bottom_nav_lens.dart';

export 'func_bottom_nav_item.dart';
export 'func_bottom_nav_lens.dart' show RaisedDockGlassLens, navLensDecoration;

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
    this.glow,
    this.swell,
  });

  final bool floating;
  final Widget child;
  final ValueListenable<LiquidGlassGlow>? glow;
  final ValueListenable<double>? swell;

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

    final glassBg = LiquidGlassSurface(
      borderRadius: ParfaitShape.pill,
      opaqueColor: fill,
      opticalStyle: LiquidGlassOpticalStyle.dock(dark: dark),
      glow: glow,
      shadows: dark
          ? ParfaitElevation.floatingDark
          : ParfaitElevation.floatingLight,
      child: const SizedBox.expand(),
    );
    final swellListenable = swell;
    final Widget animatedBg = swellListenable == null
        ? glassBg
        : ValueListenableBuilder<double>(
            valueListenable: swellListenable,
            child: glassBg,
            builder: (_, s, bg) {
              final t = s.clamp(0.0, 1.0);
              return Transform(
                alignment: Alignment.center,
                transform: t <= 0.001
                    ? Matrix4.identity()
                    : Matrix4.diagonal3Values(
                        1.0 + 0.022 * t,
                        1.0 + 0.050 * t,
                        1.0,
                      ),
                child: bg,
              );
            },
          );

    return RepaintBoundary(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: ExcludeSemantics(child: IgnorePointer(child: animatedBg)),
          ),
          child,
        ],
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

  late final DockSpringDriver _lens = DockSpringDriver(
    this,
    (widget.selectedIndex ?? 0).toDouble(),
  );
  late final DockSpringDriver _lift = DockSpringDriver(this, 0);
  late final DockSpringDriver _swell = DockSpringDriver(this, 0);
  late final DockSpringDriver _stretch = DockSpringDriver(this, 0);
  late final DockSpringDriver _jelly = DockSpringDriver(this, 0);
  late final DockSpringDriver _glow = DockSpringDriver(this, 0);
  final ValueNotifier<Offset> _glowCenter = ValueNotifier<Offset>(Offset.zero);
  final ValueNotifier<LiquidGlassGlow> _shaderGlow =
      ValueNotifier<LiquidGlassGlow>(LiquidGlassGlow.none);
  final ValueNotifier<double> _swellValue = ValueNotifier<double>(0.0);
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
  double _dockWidth = 0;
  VelocityTracker? _velocityTracker;

  int get _lastIndex => math.max(0, widget.count - 1);
  double get _trackWidth => math.max(1.0, _dockWidth - 2 * ParfaitSpacing.xs);

  void _springLens(double target) => _lens.springTo(
    target,
    MotionTokens.spring(context, MotionSpring.expressiveSpatialFast),
  );

  void _syncActiveSlot() {
    final next = _pointer != null
        ? _pressedIndex
        : (_committedIndex ?? widget.selectedIndex);
    if (_activeSlot.value != next) _activeSlot.value = next;
  }

  void _syncShaderGlow() {
    final s = _glow.value.clamp(0.0, 1.0);
    final next = s <= 0.005
        ? LiquidGlassGlow.none
        : LiquidGlassGlow(center: _glowCenter.value, strength: s);
    if (_shaderGlow.value != next) _shaderGlow.value = next;
  }

  void _syncSwell() {
    final next = _swell.value.clamp(0.0, 1.0);
    if (_swellValue.value != next) _swellValue.value = next;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lens
      ..addListener(_driveJelly)
      ..addListener(_maybeDropLift);
    _lift.addListener(_maybeDropLift);
    _swell.addListener(_syncSwell);
    _glow.addListener(_syncShaderGlow);
    _glowCenter.addListener(_syncShaderGlow);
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
      ..removeListener(_syncSwell)
      ..dispose();
    _glow.removeListener(_syncShaderGlow);
    _glowCenter.removeListener(_syncShaderGlow);
    for (final c in <ChangeNotifier>[
      _stretch,
      _jelly,
      _glow,
      _glowCenter,
      _shaderGlow,
      _swellValue,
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
      _lift.springTo(
        0,
        MotionTokens.spring(context, MotionSpring.spatialDefault),
      );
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
    _committedIndex = null;
    _pressedIndex = index;
    _syncActiveSlot();

    _lift.springTo(
      1,
      MotionTokens.spring(context, MotionSpring.spatialDefault),
    );
    _swell.springTo(1, MotionTokens.spring(context, MotionSpring.dockPress));
    _glow.springTo(1, MotionTokens.spring(context, MotionSpring.effectsFast));
    _springLens(index.toDouble());
    _touchSignal.value++;
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (event.pointer != _pointer || widget.count <= 1) return;
    _velocityTracker?.addPosition(event.timeStamp, event.localPosition);
    _glowCenter.value = event.localPosition;
    if (!_dragging) {
      final dx = (event.localPosition.dx - _pressX).abs();
      final dy = (event.localPosition.dy - _pressY).abs();
      if (dy > _verticalCancelSlop && dy > dx * 1.5) {
        _finishPointer(commit: false);
        return;
      }
      if (dy > dx) return;
      if (dx < _dragStartSlop) return;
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
        dockAsymptoticRubberBand(overshoot, pullLimit),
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
    _swell.springTo(0, MotionTokens.spring(context, MotionSpring.dockPress));
    _glow.springTo(
      0,
      MotionTokens.spring(context, MotionSpring.spatialDefault),
    );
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
        final shaderGlowActive =
            effectiveGlass == GlassMaterialMode.ultra &&
            ui.ImageFilter.isShaderFilterSupported;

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
                // Finger-origin radial glow fallback when ultra shader glow is inactive.
                if (!shaderGlowActive)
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
                                painter: DockTouchGlowPainter(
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
                      final lensSettled =
                          showLens &&
                          _pointer == null &&
                          lift <= 0.001 &&
                          jelly.abs() <= 0.001 &&
                          widget.selectedIndex != null &&
                          (lensPos - widget.selectedIndex!).abs() <= 0.001;
                      final useLensComposite = showLens && !lensSettled;
                      final showRaisedGlass =
                          showLens && isGlass && lift > 0.01;
                      final contentVersion = Object.hash(
                        _activeSlot.value,
                        dark,
                        widget.count,
                        MediaQuery.textScalerOf(context),
                      );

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
                                      glass: isGlass,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          DockLensComposite(
                            showLens: useLensComposite,
                            lensRect: lensRect,
                            activeColor: activeColor,
                            magnify: 1.0 + 0.14 * lift,
                            contentVersion: contentVersion,
                            child: DockDirectTintScope(
                              directTint: !useLensComposite,
                              child: itemsChild!,
                            ),
                          ),
                          if (showRaisedGlass)
                            Positioned.fromRect(
                              rect: lensRect,
                              child: ExcludeSemantics(
                                child: IgnorePointer(
                                  child: RaisedDockGlassLens(
                                    dark: dark,
                                    lift: lift,
                                    ultra:
                                        effectiveGlass ==
                                        GlassMaterialMode.ultra,
                                  ),
                                ),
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
          glow: shaderGlowActive ? _shaderGlow : null,
          swell: widget.floating ? _swellValue : null,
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
