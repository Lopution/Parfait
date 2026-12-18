import 'package:flutter/services.dart'
    show KeyDownEvent, KeyRepeatEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import '../../haptics/app_haptics.dart';
import '../../motion/motion_tokens.dart';
import '../primitives/parfait_surface.dart';
import '../primitives/parfait_tappable.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';

/// Single option inside [ParfaitSegmented].
class ParfaitSegmentOption<T> {
  const ParfaitSegmentOption({
    required this.value,
    required this.label,
    this.icon,
  });

  final T value;
  final String label;
  final IconData? icon;
}

/// Borderless solid-pill single-choice segmented selector (`NAV-17` scoped).
///
/// Reserved strictly for compact 2–4 option mode, filter, or Theme Studio
/// toggles; peer page-level navigation stays on `ParfaitTabBar`.
class ParfaitSegmented<T> extends StatefulWidget {
  const ParfaitSegmented({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.expand = true,
  }) : assert(options.length >= 2 && options.length <= 4);

  final List<ParfaitSegmentOption<T>> options;
  final T selected;
  final ValueChanged<T>? onSelected;
  final bool expand;

  @override
  State<ParfaitSegmented<T>> createState() => _ParfaitSegmentedState<T>();
}

class _ParfaitSegmentedState<T> extends State<ParfaitSegmented<T>> {
  late final List<FocusNode> _focusNodes = List.generate(
    widget.options.length,
    (_) => FocusNode(),
  );

  @override
  void didUpdateWidget(ParfaitSegmented<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    while (_focusNodes.length < widget.options.length) {
      _focusNodes.add(FocusNode());
    }
    while (_focusNodes.length > widget.options.length) {
      _focusNodes.removeLast().dispose();
    }
  }

  @override
  void dispose() {
    for (final node in _focusNodes) {
      node.dispose();
    }
    super.dispose();
  }

  KeyEventResult _handleKey(KeyEvent event, int resolvedIndex, bool rtl) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final delta = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowRight => rtl ? -1 : 1,
      LogicalKeyboardKey.arrowLeft => rtl ? 1 : -1,
      _ => 0,
    };
    if (delta == 0) return KeyEventResult.ignored;
    final options = widget.options;
    final next = (resolvedIndex + delta + options.length) % options.length;
    if (next != resolvedIndex) {
      AppHaptics.select();
      _focusNodes[next].requestFocus();
      widget.onSelected!(options[next].value);
    }
    return KeyEventResult.handled;
  }

  Widget _buildOption(ParfaitThemeData theme, int index, {Color? thumbColor}) {
    final option = widget.options[index];
    final isSelected = option.value == widget.selected;
    final onSelected = widget.onSelected;
    final colors = theme.colors;
    final fg = isSelected ? colors.textPrimary : colors.textSecondary;
    final padH = widget.options.length >= 4
        ? ParfaitSpacing.sm
        : ParfaitSpacing.md;
    Widget visual = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: padH,
        vertical: ParfaitSpacing.sm,
      ),
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (option.icon != null) ...[
              Icon(option.icon, size: 15, color: fg),
              const SizedBox(width: ParfaitSpacing.xs),
            ],
            Flexible(
              child: Text(
                option.label,
                textAlign: TextAlign.center,
                style: theme.typography.labelMedium.copyWith(
                  color: fg,
                  fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (thumbColor != null) {
      visual = ParfaitSurface(
        color: isSelected ? thumbColor : const Color(0x00000000),
        borderRadius: ParfaitShape.chip,
        borderSide: isSelected && theme.isDark
            ? BorderSide(color: colors.specularBorder)
            : BorderSide.none,
        shadows: isSelected && !theme.isDark
            ? ParfaitElevation.groupLight
            : ParfaitElevation.none,
        child: visual,
      );
    }
    return ParfaitTappable(
      focusNode: _focusNodes[index],
      selected: isSelected,
      enabled: onSelected != null,
      borderRadius: ParfaitShape.chip,
      hoverColor: isSelected ? const Color(0x00000000) : null,
      highlightColor: isSelected ? const Color(0x00000000) : null,
      minSize: const Size(0, 40),
      minHitSize: const Size(0, ParfaitSpacing.touchMin),
      onTap: onSelected == null
          ? null
          : () {
              if (isSelected) return;
              AppHaptics.select();
              onSelected(option.value);
            },
      child: visual,
    );
  }

  @override
  Widget build(BuildContext context) {
    final options = widget.options;
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final surfaces = SurfaceScope.isElevatedOf(context)
        ? colors.elevatedSurfaces
        : colors.surfaces;
    final (duration, curve) = MotionTokens.springCurve(
      context,
      MotionSpring.spatialFast,
    );
    final selectedIndex = options.indexWhere((o) => o.value == widget.selected);
    final resolvedIndex = selectedIndex < 0 ? 0 : selectedIndex;
    final rtl = Directionality.of(context) == TextDirection.rtl;

    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: widget.onSelected == null
          ? null
          : (_, event) => _handleKey(event, resolvedIndex, rtl),
      child: ParfaitSurface(
        color: surfaces.inset,
        borderRadius: ParfaitShape.control,
        padding: const EdgeInsets.symmetric(horizontal: ParfaitSpacing.xs),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final useFullWidth = widget.expand && constraints.hasBoundedWidth;
            if (!useFullWidth) {
              return Wrap(
                spacing: ParfaitSpacing.xs,
                runSpacing: ParfaitSpacing.xs,
                children: [
                  for (var i = 0; i < options.length; i++)
                    _buildOption(theme, i, thumbColor: surfaces.floating),
                ],
              );
            }
            final slotWidth = constraints.maxWidth / options.length;
            final visualIndex = rtl
                ? options.length - 1 - resolvedIndex
                : resolvedIndex;
            final alignX = -1.0 + (2.0 * visualIndex / (options.length - 1));
            return Stack(
              alignment: Alignment.center,
              children: [
                Positioned.fill(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: ParfaitSpacing.xs,
                    ),
                    child: AnimatedAlign(
                      alignment: Alignment(alignX, 0),
                      duration: duration,
                      curve: curve,
                      child: SizedBox(
                        width: slotWidth,
                        height: double.infinity,
                        child: ParfaitSurface(
                          color: surfaces.floating,
                          borderRadius: ParfaitShape.chip,
                          borderSide: theme.isDark
                              ? BorderSide(color: colors.specularBorder)
                              : BorderSide.none,
                          shadows: theme.isDark
                              ? ParfaitElevation.none
                              : ParfaitElevation.groupLight,
                        ),
                      ),
                    ),
                  ),
                ),
                Row(
                  children: [
                    for (var i = 0; i < options.length; i++)
                      Expanded(child: _buildOption(theme, i)),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
