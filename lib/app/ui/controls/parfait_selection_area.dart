import 'package:flutter/rendering.dart' show SelectedContent;
import 'package:material_ui/material_ui.dart';

import '../overlays/parfait_context_menu_bar.dart';
import 'parfait_text_field.dart';

/// Terminal Level-2 selection host (#4 of the 5 allowed `material_ui` files).
///
/// Wraps [SelectionArea] with Parfait's pure-widget [ParfaitContextMenuBar],
/// preserving standard & Android `ProcessText` action labels without Material
/// toolbar chrome.
class ParfaitSelectionArea extends StatelessWidget {
  const ParfaitSelectionArea({
    super.key,
    this.focusNode,
    this.selectionControls,
    this.onSelectionChanged,
    required this.child,
  });

  final FocusNode? focusNode;
  final TextSelectionControls? selectionControls;
  final ValueChanged<SelectedContent?>? onSelectionChanged;
  final Widget child;

  static Widget _buildContextMenu(
    BuildContext context,
    SelectableRegionState selectableRegionState,
  ) {
    final anchors = selectableRegionState.contextMenuAnchors;
    return ParfaitContextMenuBar(
      primaryAnchor: anchors.primaryAnchor,
      secondaryAnchor: anchors.secondaryAnchor,
      actions: resolveParfaitContextMenuActions(
        context,
        selectableRegionState.contextMenuButtonItems,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SelectionArea(
      focusNode: focusNode,
      selectionControls: selectionControls,
      onSelectionChanged: onSelectionChanged,
      contextMenuBuilder: _buildContextMenu,
      child: child,
    );
  }
}

/// Drop-in non-Material replacement for `SelectableText` backed by
/// [ParfaitSelectionArea] + [Text].
class ParfaitSelectableText extends StatelessWidget {
  const ParfaitSelectableText(
    this.data, {
    super.key,
    this.style,
    this.textAlign,
    this.maxLines,
    this.semanticsLabel,
  }) : textSpan = null;

  const ParfaitSelectableText.rich(
    TextSpan this.textSpan, {
    super.key,
    this.style,
    this.textAlign,
    this.maxLines,
    this.semanticsLabel,
  }) : data = null;

  final String? data;
  final TextSpan? textSpan;
  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final child = textSpan != null
        ? Text.rich(
            textSpan!,
            style: style,
            textAlign: textAlign,
            maxLines: maxLines,
            semanticsLabel: semanticsLabel,
          )
        : Text(
            data ?? '',
            style: style,
            textAlign: textAlign,
            maxLines: maxLines,
            semanticsLabel: semanticsLabel,
          );
    return ParfaitSelectionArea(child: child);
  }
}
