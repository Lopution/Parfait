import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/widgets.dart';

import '../layout/input_modality.dart';
import '../motion/app_overlays.dart';
import '../ui/overlays/parfait_menu.dart';
import 'app_menu_button.dart' show kAppMenuMaxWidth;

/// One action a long press and a pointer's secondary click offer (R11):
/// the same icon, label and result in the bottom panel and in the menu.
@immutable
class DisplayAction {
  const DisplayAction({
    required this.icon,
    required this.label,
    required this.onSelected,
    this.enabled = true,
  });

  final IconData icon;
  final String label;
  final VoidCallback onSelected;
  final bool enabled;
}

/// Presents [actions] beside the pointer when triggered by a pointer device
/// (mouse or trackpad, including on tablets); on touch or stylus forms the
/// secondary click does what the long press does ([onLongPress]).
///
/// Backed by [showAppContextMenu] ([ParfaitMenu]): items announce as buttons
/// with their labels, arrow keys move between them, Esc closes the menu, and
/// selecting an item runs [DisplayAction.onSelected] after retract settles.
Future<void> showDisplayActions(
  BuildContext context, {
  required Offset position,
  required List<DisplayAction> actions,
  required VoidCallback onLongPress,
  PointerDeviceKind? kind,
}) async {
  final modality =
      (kind != null ? inputModalityForPointerKind(kind) : null) ??
      InputModalityScope.maybeOf(context) ??
      defaultInputModalityFor(defaultTargetPlatform);
  // Touch and stylus interactions (and pointers with nothing to offer) keep
  // the long press: the bottom panel, or the gesture's own direct action.
  if (modality != InputModality.pointer || actions.isEmpty) {
    onLongPress();
    return;
  }
  final overlay =
      Navigator.of(
            context,
            rootNavigator: true,
          ).overlay!.context.findRenderObject()!
          as RenderBox;
  final local = overlay.globalToLocal(position);
  final selectedIndex = await showAppContextMenu<int>(
    context: context,
    anchorRect: local & Size.zero,
    minWidth: 200,
    maxWidth: kAppMenuMaxWidth,
    items: [
      for (var i = 0; i < actions.length; i++)
        ParfaitMenuItem<int>(
          value: i,
          label: actions[i].label,
          icon: actions[i].icon,
          enabled: actions[i].enabled,
        ),
    ],
  );
  if (selectedIndex != null &&
      selectedIndex >= 0 &&
      selectedIndex < actions.length) {
    actions[selectedIndex].onSelected();
  }
}
