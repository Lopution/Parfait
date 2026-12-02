import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/settings/settings_enums.dart';
import '../haptics/app_haptics.dart';
import '../motion/motion_tokens.dart';
import '../theme/func_semantic_tokens.dart';
import 'fit_label.dart';
import 'liquid_glass_surface.dart';

/// Shared surface for [FuncBottomNav] across Android and iOS: renders either a
/// floating stadium glass island (`floating: true`) or a full-width docked bar
/// flush with the bottom edge (`floating: false`), following [LiquidGlassScope].
///
/// Wrapped in a [RepaintBoundary] so scrolling content behind the bar composites
/// cleanly without re-recording the dock's shadow and foreground display list.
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
    return RepaintBoundary(
      child: LiquidGlassSurface(
        borderRadius: floating ? FuncShape.pill : BorderRadius.zero,
        elevated: floating,
        child: child,
      ),
    );
  }
}

/// FlClash-aligned neutral platter / lifted crystal-glass lens decoration:
///
/// * **At rest (`lift == 0`)**: a seamless, borderless soft neutral platter
///   (never a pink blob, never a heavy stroked pill) matching FlClash's calm
///   recessed selection well.
/// * **While lifted / scrubbing (`lift > 0`)**: clears into a brighter crystal
///   lens with a crisp directional specular edge and soft floating shadow.
ShapeDecoration _navLensDecoration(BuildContext context, {double lift = 0}) {
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  final dark = theme.brightness == Brightness.dark;
  final glassActive =
      MotionTokens.enabled(context) &&
      LiquidGlassScope.modeOf(context) != LiquidGlassMode.none;
  final t = lift.clamp(0.0, 1.0);

  if (!glassActive) {
    final base = dark
        ? colors.surfaceContainerHighest
        : colors.surfaceContainerHigh;
    final fill = t > 0
        ? Color.alphaBlend(colors.onSurface.withValues(alpha: 0.06 * t), base)
        : base;
    return ShapeDecoration(color: fill, shape: const StadiumBorder());
  }

  // At rest: borderless soft neutral platter (dark white@0.11 / light black@0.075).
  // Lifted: luminous crystal lens with crisp specular rim + whisper shadow.
  final restingFill = dark
      ? const Color.from(alpha: 0.11, red: 1, green: 1, blue: 1)
      : const Color.from(alpha: 0.075, red: 0, green: 0, blue: 0);
  final liftedFill = dark
      ? const Color.from(alpha: 0.19, red: 1, green: 1, blue: 1)
      : const Color.from(alpha: 0.52, red: 1, green: 1, blue: 1);
  final fill = Color.lerp(restingFill, liftedFill, t)!;

  final side = t > 0.01
      ? BorderSide(
          color: dark
              ? Color.from(alpha: 0.28 * t, red: 1, green: 1, blue: 1)
              : Color.from(alpha: 0.80 * t, red: 1, green: 1, blue: 1),
          width: 0.9,
        )
      : BorderSide.none;

  final shadows = t > 0.01
      ? [
          BoxShadow(
            color: colors.shadow.withValues(alpha: (dark ? 0.26 : 0.08) * t),
            blurRadius: 8 * t,
            offset: Offset(0, 2 * t),
          ),
        ]
      : null;

  return ShapeDecoration(
    color: fill,
    shape: StadiumBorder(side: side),
    shadows: shadows,
  );
}

Color? _resolveDestinationOverlay(ColorScheme colors, Set<WidgetState> states) {
  if (states.contains(WidgetState.selected)) {
    if (states.contains(WidgetState.pressed)) {
      return colors.primary.withValues(alpha: 0.08);
    }
    if (states.contains(WidgetState.hovered)) {
      return colors.primary.withValues(alpha: 0.06);
    }
    if (states.contains(WidgetState.focused)) {
      return colors.primary.withValues(alpha: 0.08);
    }
    return null;
  }
  if (states.contains(WidgetState.pressed)) {
    return colors.onSurface.withValues(alpha: 0.08);
  }
  if (states.contains(WidgetState.hovered)) {
    return colors.onSurface.withValues(alpha: 0.06);
  }
  if (states.contains(WidgetState.focused)) {
    return colors.onSurface.withValues(alpha: 0.08);
  }
  return null;
}

/// Smooth asymptotic rubber-band edge resistance (never hard-clips on overdrag).
double _asymptoticRubberBand(double overshoot, double limit) {
  if (overshoot == 0 || limit <= 0) return 0;
  final pull = 1 - 1 / (overshoot.abs() * 0.55 / limit + 1);
  return limit * pull * overshoot.sign;
}

/// Full-width equal-slot navigation track with a single continuous neutral
/// sliding pill lens (`ValueKey('nav-sliding-lens')`).
///
/// Taps glide the lens on [MotionSpring.spatialFast] (haptically silent,
/// `FB-10`). Dragging horizontally across the dock lifts the matte platter into
/// a crystal lens with velocity-responsive stretch, smooth rubber-band edge
/// damping, and [AppHaptics.tick] only when crossing into a new slot.
class FuncBottomNavTrack extends StatefulWidget {
  const FuncBottomNavTrack({
    super.key,
    required this.count,
    required this.selectedIndex,
    required this.onSelected,
    required this.itemBuilder,
  });

  final int count;
  final int? selectedIndex;
  final ValueChanged<int> onSelected;
  final Widget Function(int index, bool highlighted) itemBuilder;

  @override
  State<FuncBottomNavTrack> createState() => _FuncBottomNavTrackState();
}

class _FuncBottomNavTrackState extends State<FuncBottomNavTrack>
    with TickerProviderStateMixin {
  static const double _rubberLimit = 0.24;

  late final AnimationController _lens = AnimationController.unbounded(
    vsync: this,
    value: (widget.selectedIndex ?? 0).toDouble(),
  );
  late final AnimationController _lift = AnimationController(
    vsync: this,
    value: 0,
  );

  bool _dragging = false;
  int? _scrubTarget;
  double _trackWidth = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _lift.duration = MotionTokens.resolve(context, MotionTokens.stateFade);
  }

  @override
  void didUpdateWidget(covariant FuncBottomNavTrack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_dragging) return;
    final next = widget.selectedIndex;
    if (next == null) return;
    final clampedTarget = next.clamp(0, math.max(0, widget.count - 1));
    final prev = oldWidget.selectedIndex;
    if (prev == next && oldWidget.count == widget.count) return;
    _animateLensTo(clampedTarget.toDouble(), jump: prev == null);
  }

  @override
  void dispose() {
    _lens.dispose();
    _lift.dispose();
    super.dispose();
  }

  void _animateLensTo(double target, {bool jump = false}) {
    final spring = MotionTokens.spring(context, MotionSpring.spatialFast);
    if (jump || spring == null) {
      _lens.stop();
      _lens.value = target;
      return;
    }
    unawaited(
      _lens.animateWith(
        SpringSimulation(
          spring,
          _lens.value,
          target,
          _lens.velocity,
          snapToEnd: true,
        ),
      ),
    );
  }

  void _setLifted(bool lifted) {
    if (!MotionTokens.enabled(context)) {
      _lift.value = lifted ? 1 : 0;
      return;
    }
    if (lifted) {
      unawaited(_lift.forward());
    } else {
      unawaited(_lift.reverse());
    }
  }

  double _slotPositionForDx(double dx, TextDirection direction) {
    if (_trackWidth <= 0 || widget.count <= 0) return 0;
    final slotWidth = _trackWidth / widget.count;
    final logicalDx = direction == TextDirection.rtl ? _trackWidth - dx : dx;
    return (logicalDx / slotWidth) - 0.5;
  }

  double _rubberBand(double slot) {
    final maxSlot = math.max(0, widget.count - 1).toDouble();
    if (slot < 0) return _asymptoticRubberBand(slot, _rubberLimit);
    if (slot > maxSlot) {
      return maxSlot + _asymptoticRubberBand(slot - maxSlot, _rubberLimit);
    }
    return slot;
  }

  void _handleDragStart(DragStartDetails details) {
    if (widget.count <= 1 || _trackWidth <= 0) return;
    final raw = _slotPositionForDx(
      details.localPosition.dx,
      Directionality.of(context),
    );
    final nearest = raw.round().clamp(0, widget.count - 1);
    _lens.stop();
    _lens.value = _rubberBand(raw);
    _dragging = true;
    _scrubTarget = nearest;
    _setLifted(true);
    setState(() {});
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    if (!_dragging || widget.count <= 1 || _trackWidth <= 0) return;
    final raw = _slotPositionForDx(
      details.localPosition.dx,
      Directionality.of(context),
    );
    _lens.value = _rubberBand(raw);
    final nearest = raw.round().clamp(0, widget.count - 1);
    if (nearest != _scrubTarget) {
      _scrubTarget = nearest;
      AppHaptics.tick();
      setState(() {});
    }
  }

  void _finishDrag({required bool commit}) {
    if (!_dragging) return;
    final target = commit
        ? (_scrubTarget ?? widget.selectedIndex)
        : widget.selectedIndex;
    _dragging = false;
    _scrubTarget = null;
    _setLifted(false);
    setState(() {});
    if (target != null) {
      _animateLensTo(target.toDouble());
      if (commit && target != widget.selectedIndex) {
        widget.onSelected(target);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeIndex = _dragging ? _scrubTarget : widget.selectedIndex;
    final showLens = activeIndex != null && widget.count > 0;
    final direction = Directionality.of(context);
    return Padding(
      padding: const EdgeInsets.all(FuncSpacing.xs),
      child: LayoutBuilder(
        builder: (context, constraints) {
          _trackWidth = constraints.maxWidth;
          final slotWidth = widget.count > 0
              ? constraints.maxWidth / widget.count
              : 0.0;
          return GestureDetector(
            behavior: HitTestBehavior.translucent,
            excludeFromSemantics: true,
            onHorizontalDragStart: _handleDragStart,
            onHorizontalDragUpdate: _handleDragUpdate,
            onHorizontalDragEnd: (_) => _finishDrag(commit: true),
            onHorizontalDragCancel: () => _finishDrag(commit: false),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                if (showLens)
                  AnimatedBuilder(
                    animation: Listenable.merge([_lens, _lift]),
                    builder: (context, _) {
                      final maxSlot = math.max(0, widget.count - 1).toDouble();
                      final clamped = _lens.value.clamp(
                        -_rubberLimit,
                        maxSlot + _rubberLimit,
                      );
                      final left = direction == TextDirection.rtl
                          ? (widget.count - 1 - clamped) * slotWidth
                          : clamped * slotWidth;
                      final lift = Curves.easeOutCubic.transform(_lift.value);
                      // Subtle velocity-coupled jelly stretch during spring flight.
                      final speed = _lens.velocity.abs();
                      final stretch = (speed * 0.008).clamp(0.0, 0.06);
                      final scaleX = 1.0 + 0.055 * lift + stretch;
                      final scaleY = 1.0 + 0.055 * lift - stretch * 0.45;
                      return Positioned(
                        left: left,
                        top: 0,
                        bottom: 0,
                        width: slotWidth,
                        child: ExcludeSemantics(
                          child: IgnorePointer(
                            child: Transform.scale(
                              scaleX: scaleX,
                              scaleY: scaleY,
                              child: DecoratedBox(
                                key: const ValueKey('nav-sliding-lens'),
                                decoration: _navLensDecoration(
                                  context,
                                  lift: lift,
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                Row(
                  children: [
                    for (var i = 0; i < widget.count; i++)
                      Expanded(child: widget.itemBuilder(i, i == activeIndex)),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// One destination cell inside [FuncBottomNav]: crisp filled/outlined icon and
/// label tinted in `colorScheme.primary` when active, resting over either the
/// shared sliding lens (narrow) or a standalone neutral pill (medium landscape).
class FuncBottomNavItem extends StatefulWidget {
  const FuncBottomNavItem({
    super.key,
    required this.icon,
    this.selectedIcon,
    required this.label,
    required this.index,
    required this.count,
    required this.selected,
    required this.ambientStyle,
    required this.labelFit,
    required this.barHeight,
    required this.iconSize,
    required this.labelInset,
    required this.rowInset,
    required this.rowGap,
    required this.onTap,
    this.rowLabelWidth,
  });

  final IconData icon;
  final IconData? selectedIcon;
  final String label;
  final int index;
  final int count;
  final bool selected;
  final TextStyle ambientStyle;
  final LabelFit labelFit;
  final double barHeight;
  final double iconSize;
  final double labelInset;
  final double rowInset;
  final double rowGap;
  final VoidCallback onTap;
  final double? rowLabelWidth;

  @override
  State<FuncBottomNavItem> createState() => _FuncBottomNavItemState();
}

class _FuncBottomNavItemState extends State<FuncBottomNavItem>
    with SingleTickerProviderStateMixin {
  static const _selectedStates = <WidgetState>{WidgetState.selected};
  static const _idleStates = <WidgetState>{};

  late final AnimationController _selection = AnimationController(
    vsync: this,
    value: widget.selected ? 1 : 0,
  );
  Curve _curve = Curves.linear;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final (duration, curve) = MotionTokens.springCurve(
      context,
      MotionSpring.effectsFast,
    );
    _selection.duration = duration;
    _curve = curve;
  }

  @override
  void didUpdateWidget(covariant FuncBottomNavItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected == oldWidget.selected) return;
    if (MotionTokens.enabled(context)) {
      if (widget.selected) {
        unawaited(_selection.forward());
      } else {
        unawaited(_selection.reverse());
      }
    } else {
      _selection.value = widget.selected ? 1 : 0;
    }
  }

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final navTheme = NavigationBarTheme.of(context);
    final idleIcon = navTheme.iconTheme?.resolve(_idleStates)?.color;
    final selectedIcon = navTheme.iconTheme?.resolve(_selectedStates)?.color;
    final idleLabel = widget.ambientStyle.merge(
      navTheme.labelTextStyle?.resolve(_idleStates),
    );
    final selectedLabel = widget.ambientStyle.merge(
      navTheme.labelTextStyle?.resolve(_selectedStates),
    );
    final rowLabelWidth = widget.rowLabelWidth;
    final overlay = WidgetStateProperty.resolveWith(
      (inkStates) => _resolveDestinationOverlay(colors, {
        if (widget.selected) WidgetState.selected,
        ...inkStates,
      }),
    );

    final content = AnimatedBuilder(
      animation: _selection,
      builder: (context, _) {
        final t = _curve.transform(_selection.value);
        final activeIcon = widget.selectedIcon;
        final resolvedIcon = t >= 0.5 && activeIcon != null
            ? activeIcon
            : widget.icon;
        final icon = Icon(
          resolvedIcon,
          size: widget.iconSize,
          color: Color.lerp(idleIcon, selectedIcon, t),
        );
        final label = FitLabel(
          widget.label,
          fit: widget.labelFit,
          style: TextStyle.lerp(idleLabel, selectedLabel, t)!,
        );
        if (rowLabelWidth != null) {
          final rowChild = Padding(
            padding: EdgeInsets.symmetric(
              horizontal: widget.rowInset,
              vertical: FuncSpacing.sm,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                icon,
                SizedBox(width: widget.rowGap),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: rowLabelWidth),
                  child: label,
                ),
              ],
            ),
          );
          if (t <= 0.01) return rowChild;
          return DecoratedBox(
            key: widget.selected ? const ValueKey('nav-sliding-lens') : null,
            decoration: _navLensDecoration(context),
            child: rowChild,
          );
        }
        return SizedBox.expand(
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                icon,
                const SizedBox(height: FuncSpacing.xs / 2),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: widget.labelInset),
                  child: label,
                ),
              ],
            ),
          ),
        );
      },
    );

    return InkWell(
      onTap: widget.onTap,
      customBorder: const StadiumBorder(),
      overlayColor: overlay,
      child: content,
    );
  }
}
