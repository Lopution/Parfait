import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../layout/form_factor.dart';
import '../primitives/parfait_surface.dart';
import '../primitives/parfait_tappable.dart';
import '../theme/parfait_theme_data.dart';
import '../tokens/parfait_elevation.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';

/// Pure-widgets action entry displayed inside [ParfaitContextMenuBar].
@immutable
class ParfaitContextMenuAction {
  const ParfaitContextMenuAction({
    required this.label,
    required this.onPressed,
  });

  final String label;
  final VoidCallback? onPressed;
}

/// Pure-widgets text-selection & editable-text context menu bar (`0` `material_ui`).
///
/// Renders a horizontally scrollable pill strip on touch/narrow layouts (safe
/// down to 320dp width with zero overflow) and a compact vertical popup menu on
/// desktop right-click / PC form factor.
class ParfaitContextMenuBar extends StatelessWidget {
  const ParfaitContextMenuBar({
    super.key,
    required this.primaryAnchor,
    this.secondaryAnchor,
    required this.actions,
    this.preferVertical,
  });

  final Offset primaryAnchor;
  final Offset? secondaryAnchor;
  final List<ParfaitContextMenuAction> actions;
  final bool? preferVertical;

  @override
  Widget build(BuildContext context) {
    if (actions.isEmpty) return const SizedBox.shrink();

    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final padding = MediaQuery.paddingOf(context);
    final vertical = preferVertical ?? FormFactor.of(context) == FormFactor.pc;

    final menuBody = vertical
        ? IntrinsicWidth(
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 144, maxWidth: 240),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: ParfaitSpacing.xs,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final action in actions)
                      _ContextMenuButton(action: action, vertical: true),
                  ],
                ),
              ),
            ),
          )
        : SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(
              horizontal: ParfaitSpacing.xs,
              vertical: ParfaitSpacing.xs,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < actions.length; i++) ...[
                  if (i > 0)
                    Container(
                      width: 1,
                      height: 16,
                      margin: const EdgeInsets.symmetric(
                        horizontal: ParfaitSpacing.xxs,
                      ),
                      color: colors.divider,
                    ),
                  _ContextMenuButton(action: actions[i], vertical: false),
                ],
              ],
            ),
          );

    return CustomSingleChildLayout(
      delegate: _ContextMenuPositionDelegate(
        primaryAnchor: primaryAnchor,
        secondaryAnchor: secondaryAnchor,
        safePadding: padding,
        vertical: vertical,
      ),
      child: ParfaitSurface(
        color: colors.surfaces.floating,
        borderRadius: vertical ? ParfaitShape.card : ParfaitShape.pill,
        borderSide: BorderSide(color: colors.specularBorder),
        shadows: theme.isDark
            ? ParfaitElevation.floatingDark
            : ParfaitElevation.groupLight,
        clipContent: true,
        child: menuBody,
      ),
    );
  }
}

class _ContextMenuButton extends StatelessWidget {
  const _ContextMenuButton({required this.action, required this.vertical});

  final ParfaitContextMenuAction action;
  final bool vertical;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final enabled = action.onPressed != null;

    return ParfaitTappable(
      onTap: action.onPressed,
      enabled: enabled,
      borderRadius: vertical ? ParfaitShape.chip : ParfaitShape.pill,
      hoverColor: colors.hoverOverlay,
      highlightColor: colors.pressOverlay,
      focusRingColor: colors.focusRing,
      child: Padding(
        padding: vertical
            ? const EdgeInsets.symmetric(
                horizontal: ParfaitSpacing.md,
                vertical: ParfaitSpacing.sm,
              )
            : const EdgeInsets.symmetric(
                horizontal: ParfaitSpacing.md,
                vertical: ParfaitSpacing.xs + ParfaitSpacing.xxs,
              ),
        child: Text(
          action.label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.typography.labelLarge.copyWith(
            color: enabled ? colors.textPrimary : colors.textTertiary,
          ),
        ),
      ),
    );
  }
}

class _ContextMenuPositionDelegate extends SingleChildLayoutDelegate {
  const _ContextMenuPositionDelegate({
    required this.primaryAnchor,
    required this.secondaryAnchor,
    required this.safePadding,
    required this.vertical,
  });

  final Offset primaryAnchor;
  final Offset? secondaryAnchor;
  final EdgeInsets safePadding;
  final bool vertical;

  static const _edgeMargin = ParfaitSpacing.sm;
  static const _anchorGap = ParfaitSpacing.sm;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final maxW = math.max(
      0.0,
      constraints.maxWidth - safePadding.horizontal - _edgeMargin * 2,
    );
    final maxH = math.max(
      0.0,
      constraints.maxHeight - safePadding.vertical - _edgeMargin * 2,
    );
    return BoxConstraints(maxWidth: maxW, maxHeight: maxH);
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final minX = safePadding.left + _edgeMargin;
    final maxX = math.max(
      minX,
      size.width - safePadding.right - _edgeMargin - childSize.width,
    );
    final minY = safePadding.top + _edgeMargin;
    final maxY = math.max(
      minY,
      size.height - safePadding.bottom - _edgeMargin - childSize.height,
    );

    if (vertical) {
      final dx = primaryAnchor.dx.clamp(minX, maxX);
      final fitsBelow =
          primaryAnchor.dy + _anchorGap + childSize.height <=
          size.height - safePadding.bottom - _edgeMargin;
      final dy = fitsBelow
          ? (primaryAnchor.dy + _anchorGap).clamp(minY, maxY)
          : (primaryAnchor.dy - childSize.height - _anchorGap).clamp(
              minY,
              maxY,
            );
      return Offset(dx, dy);
    }

    final centeredX = primaryAnchor.dx - childSize.width / 2;
    final dx = centeredX.clamp(minX, maxX);
    final aboveY = primaryAnchor.dy - childSize.height - _anchorGap;
    if (aboveY >= minY) {
      return Offset(dx, aboveY.clamp(minY, maxY));
    }
    final belowAnchor = secondaryAnchor ?? primaryAnchor;
    final belowY = belowAnchor.dy + _anchorGap;
    return Offset(dx, belowY.clamp(minY, maxY));
  }

  @override
  bool shouldRelayout(covariant _ContextMenuPositionDelegate oldDelegate) =>
      oldDelegate.primaryAnchor != primaryAnchor ||
      oldDelegate.secondaryAnchor != secondaryAnchor ||
      oldDelegate.safePadding != safePadding ||
      oldDelegate.vertical != vertical;
}
