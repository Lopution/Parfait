import 'dart:async';

import 'package:flutter/widgets.dart';

import '../motion/motion_tokens.dart';
import '../ui/primitives/parfait_tappable.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_shape.dart';
import '../ui/tokens/parfait_spacing.dart';
import 'fit_label.dart';
import 'func_bottom_nav_surface.dart';

/// Tells [FuncBottomNavItem] in dock mode whether the sliding lens is settled
/// at rest, so the selected item can paint [ParfaitColorTokens.accentGraphic]
/// directly without keeping [DockLensComposite]'s composited layers alive.
class DockDirectTintScope extends InheritedWidget {
  const DockDirectTintScope({
    super.key,
    required this.directTint,
    required super.child,
  });

  final bool directTint;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<DockDirectTintScope>()
          ?.directTint ??
      false;

  @override
  bool updateShouldNotify(DockDirectTintScope oldWidget) =>
      directTint != oldWidget.directTint;
}

/// One destination cell inside `FuncBottomNav`: crisp filled/outlined icon and
/// label tinted in `colorScheme.primary` when active, magnifying subtly when
/// the lifted sliding lens passes directly over it.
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
    this.lensFocus = 0,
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

  /// `0..1` live magnification while the lifted sliding lens passes over this
  /// cell during touch/drag interaction.
  final double lensFocus;
  final double? rowLabelWidth;

  @override
  State<FuncBottomNavItem> createState() => _FuncBottomNavItemState();
}

class _FuncBottomNavItemState extends State<FuncBottomNavItem>
    with SingleTickerProviderStateMixin {
  AnimationController? _selection;
  Curve _curve = Curves.linear;
  Duration _duration = Duration.zero;

  AnimationController _ensureSelection() {
    return _selection ??= AnimationController(
      vsync: this,
      duration: _duration,
      value: widget.selected ? 1 : 0,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final (duration, curve) = MotionTokens.springCurve(
      context,
      MotionSpring.effectsFast,
    );
    _duration = duration;
    _curve = curve;
    _selection?.duration = duration;
  }

  @override
  void didUpdateWidget(covariant FuncBottomNavItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.rowLabelWidth == null) {
      _selection?.stop();
      return;
    }
    if (widget.selected == oldWidget.selected) return;
    final selection = _ensureSelection();
    if (MotionTokens.enabled(context)) {
      if (widget.selected) {
        unawaited(selection.forward());
      } else {
        unawaited(selection.reverse());
      }
    } else {
      selection.value = widget.selected ? 1 : 0;
    }
  }

  @override
  void dispose() {
    _selection?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final idleIcon = colors.textSecondary;
    final selectedIcon = colors.accentGraphic;
    final baseLabel = widget.ambientStyle.merge(theme.typography.labelSmall);
    final idleLabel = baseLabel.copyWith(
      color: colors.textSecondary,
      fontWeight: FontWeight.w500,
    );
    final selectedLabel = baseLabel.copyWith(
      color: colors.accentText,
      fontWeight: FontWeight.w600,
    );
    final rowLabelWidth = widget.rowLabelWidth;

    if (rowLabelWidth == null) {
      final activeIcon = widget.selectedIcon;
      final resolvedIcon = widget.selected && activeIcon != null
          ? activeIcon
          : widget.icon;
      final directActive = widget.selected && DockDirectTintScope.of(context);
      final dockIconColor = directActive ? selectedIcon : idleIcon;
      final dockLabelStyle = directActive
          ? idleLabel.copyWith(color: selectedIcon)
          : idleLabel;
      return SizedBox.expand(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(resolvedIcon, size: widget.iconSize, color: dockIconColor),
              const SizedBox(height: ParfaitSpacing.xs / 2),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: widget.labelInset),
                child: FitLabel(
                  widget.label,
                  fit: widget.labelFit,
                  style: dockLabelStyle,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final selection = _ensureSelection();
    final content = AnimatedBuilder(
      animation: selection,
      builder: (context, _) {
        final t = _curve.transform(selection.value);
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
        final rowChild = Padding(
          padding: EdgeInsets.symmetric(
            horizontal: widget.rowInset,
            vertical: ParfaitSpacing.sm,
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
        return DecoratedBox(
          key: widget.selected && t > 0.01
              ? const ValueKey('nav-sliding-lens')
              : null,
          decoration: t <= 0.01
              ? const BoxDecoration()
              : navLensDecoration(context, opacity: t),
          child: rowChild,
        );
      },
    );

    return ParfaitTappable(
      onTap: widget.onTap,
      borderRadius: ParfaitShape.pill,
      hoverColor: colors.hoverOverlay,
      highlightColor: colors.pressOverlay,
      focusRingColor: colors.focusRing,
      child: content,
    );
  }
}

/// Lightweight zero-ticker static bottom bar painted on a covered branch root
/// during pushes so pushes never cold-mount a second interactive dock.
class FuncBottomNavInert extends StatelessWidget {
  const FuncBottomNavInert({
    super.key,
    required this.floating,
    required this.height,
    required this.count,
    required this.selectedIndex,
    required this.itemBuilder,
  });

  final bool floating;
  final double height;
  final int count;
  final int? selectedIndex;
  final Widget Function(int index, {required bool highlighted}) itemBuilder;

  @override
  Widget build(BuildContext context) {
    final row = SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.all(ParfaitSpacing.xs),
        child: DockDirectTintScope(
          directTint: true,
          child: Row(
            children: [
              for (var i = 0; i < count; i++)
                Expanded(
                  child: DecoratedBox(
                    decoration: i == selectedIndex
                        ? navLensDecoration(context)
                        : const BoxDecoration(),
                    child: itemBuilder(i, highlighted: i == selectedIndex),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    return FuncBottomNavSurface(
      floating: floating,
      child: floating ? row : SafeArea(top: false, child: row),
    );
  }
}
