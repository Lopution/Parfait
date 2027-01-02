import 'package:flutter/widgets.dart';

import '../../../l10n/context.dart';
import '../../haptics/app_haptics.dart';
import '../../icons/ui_icons.dart';
import '../primitives/parfait_surface.dart';
import '../primitives/parfait_tappable.dart';
import '../primitives/parfait_tooltip.dart';
import '../theme/parfait_theme_data.dart';
import '../theme/surface_scope.dart';
import '../tokens/parfait_shape.dart';
import '../tokens/parfait_spacing.dart';
import 'parfait_spinner.dart';

/// Custom non-Material choice/filter/tag pill (`FB-12` single haptic owner).
class ParfaitChip extends StatelessWidget {
  const ParfaitChip({
    super.key,
    required this.label,
    this.selected = false,
    this.onSelected,
    this.onTap,
    this.avatar,
    this.trailing,
    this.showCheckmark = false,
    this.onDeleted,
    this.deleting = false,
    this.deleteTooltip,
    this.tooltip,
    this.emitHaptics = true,
    this.pill = false,
  });

  final Widget label;
  final bool selected;
  final ValueChanged<bool>? onSelected;
  final VoidCallback? onTap;
  final Widget? avatar;
  final Widget? trailing;
  final bool showCheckmark;
  final VoidCallback? onDeleted;
  final bool deleting;
  final String? deleteTooltip;
  final String? tooltip;
  final bool emitHaptics;
  final bool pill;

  static const double _checkmarkSize = 15;

  static Widget _slotVisibility({
    required bool visible,
    required Widget child,
  }) => Visibility(
    visible: visible,
    maintainSize: true,
    maintainAnimation: true,
    maintainState: true,
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final enabled = onSelected != null || onTap != null;
    final hasDeleteSlot = onDeleted != null || deleting;
    final interactive = enabled || hasDeleteSlot;
    final radius = pill ? ParfaitShape.pill : ParfaitShape.chip;
    final bg = selected
        ? colors.accentSoft
        : SurfaceScope.resolveSurface(context, level: SurfaceLevel.inset);
    final fg = !interactive
        ? colors.textTertiary
        : selected
        ? colors.accentText
        : colors.textPrimary;

    final borderSide = selected
        ? BorderSide(color: colors.accentSoftBorder)
        : BorderSide.none;
    final onActivate = !enabled
        ? null
        : () {
            if (emitHaptics) AppHaptics.select();
            if (onSelected != null) {
              onSelected!(!selected);
            } else {
              onTap?.call();
            }
          };
    final iconTheme = IconThemeData(color: fg, size: 16);
    final Widget? leadingSlot;
    if (showCheckmark && avatar == null) {
      leadingSlot = selected
          ? Icon(UiIcons.check, size: _checkmarkSize, color: fg)
          : const SizedBox.square(dimension: _checkmarkSize);
    } else if (showCheckmark && avatar != null) {
      leadingSlot = Stack(
        alignment: Alignment.center,
        children: [
          _slotVisibility(
            visible: !selected,
            child: IconTheme.merge(data: iconTheme, child: avatar!),
          ),
          _slotVisibility(
            visible: selected,
            child: Icon(UiIcons.check, size: 16, color: fg),
          ),
        ],
      );
    } else if (avatar != null) {
      leadingSlot = IconTheme.merge(data: iconTheme, child: avatar!);
    } else {
      leadingSlot = null;
    }
    final bodyPadding = Padding(
      padding: EdgeInsetsDirectional.only(
        start: ParfaitSpacing.md,
        end: hasDeleteSlot ? 0 : ParfaitSpacing.md,
        top: ParfaitSpacing.sm,
        bottom: ParfaitSpacing.sm,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: ParfaitSpacing.xs,
        children: [
          ?leadingSlot,
          Flexible(
            child: DefaultTextStyle.merge(
              style: theme.typography.labelMedium.copyWith(
                color: fg,
                fontWeight: FontWeight.w500,
              ),
              child: label,
            ),
          ),
          if (trailing != null)
            IconTheme.merge(data: iconTheme, child: trailing!),
        ],
      ),
    );

    Widget buildTappable(Widget child, {bool scale = false}) => ParfaitTappable(
      selected: selected,
      enabled: enabled,
      scaleOnPress: scale,
      borderRadius: radius,
      minHitSize: const Size(0, ParfaitSpacing.touchMin),
      onTap: onActivate,
      child: child,
    );
    Widget surface(Widget child) => ParfaitSurface(
      color: bg,
      borderRadius: radius,
      borderSide: borderSide,
      child: child,
    );

    final chip = !hasDeleteSlot
        ? buildTappable(surface(bodyPadding), scale: true)
        : surface(
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: buildTappable(bodyPadding)),
                _buildDeleteButton(context, fg),
              ],
            ),
          );
    return tooltip != null && tooltip!.isNotEmpty
        ? ParfaitTooltip(message: tooltip!, child: chip)
        : chip;
  }

  Widget _buildDeleteButton(BuildContext context, Color fg) {
    final Widget icon = Padding(
      padding: ParfaitSpacing.allSm,
      child: deleting
          ? ParfaitSpinner(
              size: 14,
              strokeWidth: 2,
              color: fg,
              excludeFromSemantics: true,
            )
          : Icon(UiIcons.close, size: 14, color: fg),
    );
    final button = ParfaitTappable(
      onTap: deleting ? null : onDeleted,
      enabled: !deleting,
      borderRadius: ParfaitShape.pill,
      minHitSize: const Size.square(ParfaitSpacing.touchMin),
      child: !deleting && deleteTooltip != null && deleteTooltip!.isNotEmpty
          ? ParfaitTooltip(message: deleteTooltip!, child: icon)
          : icon,
    );
    if (!deleting) return button;
    return MergeSemantics(
      child: Semantics(
        label: deleteTooltip != null && deleteTooltip!.isNotEmpty
            ? deleteTooltip
            : null,
        value: context.maybeL10n?.contentLoading ?? 'Loading',
        liveRegion: true,
        child: button,
      ),
    );
  }
}
