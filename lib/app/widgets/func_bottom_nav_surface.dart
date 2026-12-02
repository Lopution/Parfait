import 'dart:ui' as ui show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../motion/motion_tokens.dart';
import '../theme/func_semantic_tokens.dart';
import '../theme/func_tokens.dart';
import 'fit_label.dart';

/// Platform-divergent floating capsule surface for [FuncBottomNav]:
///
/// * **iOS**: Translucent floating glass island (`BackdropFilter` blur when
///   motion is enabled, falling back cleanly to an opaque neutral capsule when
///   reduced motion is active).
/// * **Android / other**: Elevated opaque neutral M3E floating capsule.
class FuncBottomNavSurface extends StatelessWidget {
  const FuncBottomNavSurface({
    super.key,
    required this.isIos,
    required this.child,
  });

  final bool isIos;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final tokens = FuncSemanticTokens.of(context);
    final dark = theme.brightness == Brightness.dark;
    final opaqueBase = dark
        ? colors.surfaceContainerLow
        : colors.surfaceContainerLowest;
    final useGlass = isIos && MotionTokens.enabled(context);
    final fillColor = useGlass
        ? opaqueBase.withValues(alpha: dark ? 0.80 : 0.84)
        : opaqueBase;
    final decoration = ShapeDecoration(
      color: fillColor,
      shape: StadiumBorder(side: BorderSide(color: tokens.neutralHairline)),
    );

    Widget body = DecoratedBox(
      decoration: decoration,
      child: Material(
        color: FuncTokens.transparent,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: child,
      ),
    );
    if (useGlass) {
      body = ClipRRect(
        borderRadius: FuncShape.pill,
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: body,
        ),
      );
    }
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: const StadiumBorder(),
        shadows: tokens.layerLift,
      ),
      child: body,
    );
  }
}

Color? _resolveDestinationOverlay(ColorScheme colors, Set<WidgetState> states) {
  if (states.contains(WidgetState.selected)) {
    if (states.contains(WidgetState.pressed)) {
      return colors.primary.withValues(alpha: 0.1);
    }
    if (states.contains(WidgetState.hovered)) {
      return colors.primary.withValues(alpha: 0.08);
    }
    if (states.contains(WidgetState.focused)) {
      return colors.primary.withValues(alpha: 0.1);
    }
    return null;
  }
  if (states.contains(WidgetState.pressed)) {
    return colors.primary.withValues(alpha: 0.1);
  }
  if (states.contains(WidgetState.hovered)) {
    return colors.onSurface.withValues(alpha: 0.08);
  }
  if (states.contains(WidgetState.focused)) {
    return colors.onSurface.withValues(alpha: 0.1);
  }
  return null;
}

/// One destination cell inside [FuncBottomNav]: iOS keeps clean icon+label
/// tinting while Android animates a bespoke M3E `primaryContainer` pill behind
/// the active icon on [MotionSpring.effectsFast].
class FuncBottomNavItem extends StatefulWidget {
  const FuncBottomNavItem({
    super.key,
    required this.icon,
    this.selectedIcon,
    required this.label,
    required this.index,
    required this.count,
    required this.selected,
    required this.isIos,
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

  static const double _androidIndicatorWidth = 52;
  static const double _androidIndicatorHeight = 28;

  final IconData icon;
  final IconData? selectedIcon;
  final String label;
  final int index;
  final int count;
  final bool selected;
  final bool isIos;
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
        _selection.forward();
      } else {
        _selection.reverse();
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
        final activeIconColor = widget.isIos
            ? selectedIcon
            : colors.onPrimaryContainer;
        final icon = Icon(
          resolvedIcon,
          size: widget.iconSize,
          color: Color.lerp(idleIcon, activeIconColor, t),
        );
        final label = FitLabel(
          widget.label,
          fit: widget.labelFit,
          style: TextStyle.lerp(idleLabel, selectedLabel, t)!,
        );
        if (rowLabelWidth != null) {
          final pill = Padding(
            padding: EdgeInsets.symmetric(
              horizontal: widget.rowInset,
              vertical: FuncSpacing.xs,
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
          if (widget.isIos || t <= 0.01) return pill;
          return DecoratedBox(
            decoration: ShapeDecoration(
              color: colors.primaryContainer.withValues(alpha: t),
              shape: const StadiumBorder(),
            ),
            child: pill,
          );
        }
        final iconSlot = widget.isIos
            ? icon
            : SizedBox(
                width: FuncBottomNavItem._androidIndicatorWidth,
                height: FuncBottomNavItem._androidIndicatorHeight,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (t > 0.01)
                      FractionallySizedBox(
                        widthFactor: (0.45 + 0.55 * t).clamp(0.0, 1.0),
                        child: DecoratedBox(
                          key: ValueKey('m3e-nav-pill-${widget.index}'),
                          decoration: ShapeDecoration(
                            color: colors.primaryContainer.withValues(
                              alpha: t.clamp(0.0, 1.0),
                            ),
                            shape: const StadiumBorder(),
                          ),
                          child: const SizedBox.expand(),
                        ),
                      ),
                    icon,
                  ],
                ),
              );
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            iconSlot,
            const SizedBox(height: FuncSpacing.xxs),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: widget.labelInset),
              child: label,
            ),
          ],
        );
      },
    );
    return Semantics(
      button: true,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (rowLabelWidth != null)
            SizedBox(
              height: widget.barHeight,
              child: InkWell(
                customBorder: const StadiumBorder(),
                overlayColor: overlay,
                onTap: widget.onTap,
                child: Center(child: content),
              ),
            )
          else
            InkResponse(
              radius: widget.barHeight / 2,
              overlayColor: overlay,
              onTap: widget.onTap,
              child: SizedBox.expand(child: content),
            ),
          Semantics(
            label: MaterialLocalizations.of(
              context,
            ).tabLabel(tabIndex: widget.index + 1, tabCount: widget.count),
          ),
        ],
      ),
    );
  }
}
