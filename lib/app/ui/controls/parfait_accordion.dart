import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../icons/ui_icons.dart';
import '../../motion/motion_tokens.dart';
import '../primitives/parfait_divider.dart';
import '../primitives/parfait_tappable.dart';
import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';

/// Single collapsible item rendered inside a [ParfaitAccordion].
class ParfaitAccordionItem {
  const ParfaitAccordionItem({
    required this.title,
    required this.child,
    this.initiallyExpanded = false,
  });

  final Widget title;
  final Widget child;
  final bool initiallyExpanded;
}

/// Native Parfait spring-animated collapsible disclosure list.
class ParfaitAccordion extends StatelessWidget {
  const ParfaitAccordion({
    super.key,
    required this.items,
    this.titleStyle,
    this.iconColor,
    this.dividerColor,
    this.hoverColor,
    this.highlightColor,
    this.focusRingColor,
  });

  final List<ParfaitAccordionItem> items;
  final TextStyle? titleStyle;
  final Color? iconColor;
  final Color? dividerColor;
  final Color? hoverColor;
  final Color? highlightColor;
  final Color? focusRingColor;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final resolvedTitleStyle =
        titleStyle ??
        theme.typography.titleSmall.copyWith(color: colors.textPrimary);
    final resolvedIconColor = iconColor ?? colors.textSecondary;
    final resolvedDividerColor = dividerColor ?? colors.divider;
    final resolvedHoverColor = hoverColor ?? colors.hoverOverlay;
    final resolvedHighlightColor = highlightColor ?? colors.pressOverlay;
    final resolvedFocusRingColor = focusRingColor ?? colors.focusRing;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) ParfaitDivider(color: resolvedDividerColor),
          _ParfaitAccordionRow(
            item: items[i],
            titleStyle: resolvedTitleStyle,
            iconColor: resolvedIconColor,
            hoverColor: resolvedHoverColor,
            highlightColor: resolvedHighlightColor,
            focusRingColor: resolvedFocusRingColor,
          ),
        ],
      ],
    );
  }
}

class _ParfaitAccordionRow extends StatefulWidget {
  const _ParfaitAccordionRow({
    required this.item,
    required this.titleStyle,
    required this.iconColor,
    this.hoverColor,
    this.highlightColor,
    this.focusRingColor,
  });

  final ParfaitAccordionItem item;
  final TextStyle titleStyle;
  final Color iconColor;
  final Color? hoverColor;
  final Color? highlightColor;
  final Color? focusRingColor;

  @override
  State<_ParfaitAccordionRow> createState() => _ParfaitAccordionRowState();
}

class _ParfaitAccordionRowState extends State<_ParfaitAccordionRow> {
  late bool _expanded = widget.item.initiallyExpanded;

  @override
  void didUpdateWidget(covariant _ParfaitAccordionRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.initiallyExpanded != widget.item.initiallyExpanded) {
      _expanded = widget.item.initiallyExpanded;
    }
  }

  void _toggle() => setState(() => _expanded = !_expanded);

  @override
  Widget build(BuildContext context) {
    final (duration, curve) = MotionTokens.springCurve(
      context,
      MotionSpring.spatialFast,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ParfaitTappable(
          onTap: _toggle,
          expanded: _expanded,
          borderRadius: ParfaitShape.control,
          hoverColor: widget.hoverColor,
          highlightColor: widget.highlightColor,
          focusRingColor: widget.focusRingColor,
          minSize: const Size(0, ParfaitSpacing.touchMin),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: ParfaitSpacing.xs,
              vertical: ParfaitSpacing.md,
            ),
            child: Row(
              children: [
                Expanded(
                  child: DefaultTextStyle.merge(
                    style: widget.titleStyle,
                    child: widget.item.title,
                  ),
                ),
                const SizedBox(width: ParfaitSpacing.sm),
                TweenAnimationBuilder<double>(
                  tween: Tween<double>(end: _expanded ? math.pi : 0),
                  duration: duration,
                  curve: curve,
                  builder: (context, angle, child) =>
                      Transform.rotate(angle: angle, child: child),
                  child: Icon(
                    UiIcons.expandMore,
                    size: 18,
                    color: widget.iconColor,
                  ),
                ),
              ],
            ),
          ),
        ),
        ClipRect(
          child: AnimatedSize(
            duration: duration,
            curve: curve,
            alignment: Alignment.topCenter,
            child: _expanded
                ? Padding(
                    padding: const EdgeInsets.only(
                      left: ParfaitSpacing.xs,
                      right: ParfaitSpacing.xs,
                      bottom: ParfaitSpacing.md,
                    ),
                    child: widget.item.child,
                  )
                : const SizedBox(width: double.infinity, height: 0),
          ),
        ),
      ],
    );
  }
}
