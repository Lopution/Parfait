import 'package:flutter/widgets.dart';

import '../../l10n/context.dart';
import '../icons/ui_icons.dart';
import '../ui/controls/parfait_button.dart';
import '../ui/overlays/parfait_menu.dart';
import '../ui/primitives/parfait_tooltip.dart';

/// Upper bound on a menu's width. Long translations truncate inside it
/// instead of widening the menu past the viewport.
const double kAppMenuMaxWidth = kParfaitMenuMaxWidth;

/// Which edge of its anchor a menu lines up with. The menu opens below the
/// anchor either way (or flips above when near the bottom edge).
enum AppMenuEdge {
  /// The menu's start edge under the anchor's start edge: a dropdown
  /// button at the start of a row.
  start,

  /// The menu's end edge under the anchor's end edge: a ⋮ button or
  /// a value at the end of a row or toolbar.
  end,
}

/// One row of an [AppMenuButton].
@immutable
class AppMenuEntry<T> {
  const AppMenuEntry({
    required this.value,
    required this.label,
    this.icon,
    this.enabled = true,
    this.checked,
    this.destructive = false,
  });

  final T value;
  final String label;
  final IconData? icon;
  final bool enabled;

  /// Non-null makes the row a checkable item: a trailing check while true,
  /// and checked/unchecked semantics either way.
  final bool? checked;

  /// Paints the row in the danger color (delete and other irreversible
  /// actions).
  final bool destructive;
}

/// Overflow or choice menu backed by Parfait's droplet [ParfaitMenuAnchor]
/// (`0` `material_ui`, `0` `MenuAnchor`):
///
/// * Spring droplet expansion with elevated superellipse surface.
/// * Touch press-and-slide highlight + haptic tick, firing [onSelected] after
///   retract-to-anchor settles.
/// * Outside pointer-down closes the menu without passing touches or scrolls
///   to the page below; system back / Esc dismisses the menu first.
class AppMenuButton<T> extends StatelessWidget {
  const AppMenuButton({
    super.key,
    required this.entries,
    required this.onSelected,
    this.tooltip,
    this.icon = const Icon(UiIcons.more),
    this.anchorBuilder,
    this.edge = AppMenuEdge.end,
    this.enabled = true,
    this.enableDragOpen = true,
  });

  final List<AppMenuEntry<T>> entries;

  /// Receives the anchor's own context — callers that place a popover next
  /// to the button (share) need its position.
  final void Function(BuildContext anchorContext, T value) onSelected;

  /// Defaults to the localized "show menu" tooltip. Ignored when
  /// [anchorBuilder] supplies its own anchor.
  final String? tooltip;

  final Widget icon;

  /// Replaces the default icon button; call `toggle` to open.
  final Widget Function(BuildContext context, VoidCallback toggle)?
  anchorBuilder;

  /// The anchor edge the menu lines up with; [AppMenuEdge.end] unless the
  /// anchor sits at the start of its row.
  final AppMenuEdge edge;
  final bool enabled;
  final bool enableDragOpen;

  @override
  Widget build(BuildContext context) {
    final menuEdge = switch (edge) {
      AppMenuEdge.start => ParfaitMenuEdge.start,
      AppMenuEdge.end => ParfaitMenuEdge.end,
    };
    return ParfaitMenuAnchor<T>(
      edge: menuEdge,
      minWidth: 152.0,
      maxWidth: kAppMenuMaxWidth,
      enabled: enabled,
      enableDragOpen: enableDragOpen,
      items: [
        for (final entry in entries)
          ParfaitMenuItem<T>(
            value: entry.value,
            label: entry.label,
            icon: entry.icon,
            enabled: entry.enabled,
            checked: entry.checked,
            destructive: entry.destructive,
          ),
      ],
      onSelected: onSelected,
      builder: (anchorContext, open, _) {
        if (anchorBuilder case final custom?) {
          return custom(anchorContext, open);
        }
        final resolvedTooltip =
            tooltip ?? context.maybeL10n?.showMenuTooltip ?? 'Show menu';
        final iconData = icon is Icon ? (icon as Icon).icon : null;
        if (iconData != null) {
          return ParfaitButton.iconCircle(
            tooltip: resolvedTooltip,
            icon: iconData,
            onPressed: enabled ? open : null,
          );
        }
        return ParfaitTooltip(
          message: resolvedTooltip,
          child: ParfaitButton.quiet(
            onPressed: enabled ? open : null,
            child: icon,
          ),
        );
      },
    );
  }
}
