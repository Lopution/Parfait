import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../motion/motion_tokens.dart';
import '../theme/func_semantic_tokens.dart';
import 'fit_label.dart';
import 'func_bottom_nav_surface.dart';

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

    if (rowLabelWidth == null) {
      final activeIcon = widget.selectedIcon;
      final resolvedIcon = widget.selected && activeIcon != null
          ? activeIcon
          : widget.icon;
      return SizedBox.expand(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(resolvedIcon, size: widget.iconSize, color: idleIcon),
              const SizedBox(height: FuncSpacing.xs / 2),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: widget.labelInset),
                child: FitLabel(
                  widget.label,
                  fit: widget.labelFit,
                  style: idleLabel,
                ),
              ),
            ],
          ),
        ),
      );
    }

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
          decoration: navLensDecoration(context, opacity: t),
          child: rowChild,
        );
      },
    );

    return InkWell(
      onTap: widget.onTap,
      customBorder: const StadiumBorder(),
      child: content,
    );
  }
}
