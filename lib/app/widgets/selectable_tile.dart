import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../l10n/context.dart';
import '../icons/ui_icons.dart';
import '../motion/state_icon_switcher.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_elevation.dart';
import '../ui/tokens/parfait_shape.dart';
import '../ui/tokens/parfait_spacing.dart';
import 'display_actions.dart';
import 'feed/feed_selection.dart';

/// A grid tile that becomes a selection unit in a list's management mode
/// (history, watch later). While [managing], the whole tile toggles on tap,
/// long press, or keyboard activation (`Enter` / `Space`), and the child's
/// own gestures, focus, and semantic actions are blocked — no nested actions
/// inside a selectable item; a selected tile wears a crisp corner checkmark
/// badge without obscuring artwork with heavy borders or tint washes.
class SelectableTile extends StatefulWidget {
  const SelectableTile({
    super.key,
    required this.managing,
    required this.selected,
    required this.onToggle,
    required this.child,
    this.onLongPress,
  });

  final bool managing;
  final bool selected;
  final VoidCallback onToggle;
  final VoidCallback? onLongPress;
  final Widget child;

  @override
  State<SelectableTile> createState() => _SelectableTileState();
}

class _SelectableTileState extends State<SelectableTile> {
  var _focused = false;

  @override
  void didUpdateWidget(SelectableTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.managing && _focused) _focused = false;
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final managing = widget.managing;
    final selected = widget.selected;
    return Semantics(
      selected: managing ? selected : null,
      child: FocusableActionDetector(
        enabled: managing,
        onShowFocusHighlight: (show) {
          if (_focused != show) setState(() => _focused = show);
        },
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onToggle();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: managing ? widget.onToggle : null,
          onLongPress: managing ? widget.onToggle : widget.onLongPress,
          onSecondaryTapUp: managing
              ? (details) => widget.onToggle()
              : widget.onLongPress == null
              ? null
              : (details) => unawaited(
                  showDisplayActions(
                    context,
                    position: details.globalPosition,
                    kind: details.kind,
                    onLongPress: widget.onLongPress!,
                    actions: [
                      DisplayAction(
                        icon: UiIcons.checklist,
                        label: context.l10n.manage,
                        onSelected: widget.onLongPress!,
                      ),
                    ],
                  ),
                ),
          child: Stack(
            children: [
              FeedSelectionCornerScope(
                occupied: managing,
                child: ExcludeFocus(
                  excluding: managing,
                  child: AbsorbPointer(
                    absorbing: managing,
                    child: widget.child,
                  ),
                ),
              ),
              if (managing && _focused)
                Positioned.fill(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        shape: ParfaitShape.superellipse(
                          ParfaitShape.card,
                          side: BorderSide(color: colors.focusRing, width: 2),
                        ),
                      ),
                    ),
                  ),
                ),
              if (managing)
                PositionedDirectional(
                  top: ParfaitSpacing.xs + ParfaitSpacing.xxs,
                  start: ParfaitSpacing.xs + ParfaitSpacing.xxs,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: selected
                            ? colors.accentFill
                            : colors.surfaces.floating.withValues(alpha: 0.90),
                        border: selected
                            ? null
                            : Border.all(color: colors.specularBorder),
                        boxShadow: theme.isDark
                            ? ParfaitElevation.floatingDark
                            : ParfaitElevation.groupLight,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(ParfaitSpacing.xxs),
                        child: StateIconSwitcher(
                          value: selected,
                          child: Icon(
                            selected
                                ? UiIcons.checkCircle
                                : UiIcons.circleUnchecked,
                            size: 20,
                            color: selected
                                ? colors.onAccent
                                : colors.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
