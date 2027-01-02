import 'package:flutter/widgets.dart';

import '../../l10n/context.dart';
import '../icons/ui_icons.dart';
import '../ui/controls/parfait_button.dart';
import '../ui/theme/parfait_theme_data.dart';
import 'app_top_bar.dart';

/// The top bar of a list in selection mode: close on the leading edge,
/// the selection count as the title, batch actions at the end.
AppTopBar selectionAppBar(
  BuildContext context, {
  required int count,
  required VoidCallback onClose,
  required List<Widget> actions,
  double? contentWidth,
}) {
  final colors = ParfaitTheme.colorsOf(context);
  return AppTopBar(
    backgroundColor: colors.accentSoft,
    foregroundColor: colors.accentText,
    leading: ParfaitButton.iconCircle(
      tooltip: context.l10n.cancel,
      icon: UiIcons.close,
      foregroundColor: colors.accentText,
      onPressed: onClose,
    ),
    title: Text(
      '$count',
      style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
      semanticsLabel: context.l10n.selectedCount(count),
    ),
    actions: actions,
    contentWidth: contentWidth,
  );
}
