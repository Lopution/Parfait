import 'package:flutter/widgets.dart';

import '../theme/func_semantic_tokens.dart';
import '../ui/controls/parfait_button.dart';
import '../ui/tokens/parfait_spacing.dart';

/// Icon buttons at the end of a row, moved toward the end edge so the last
/// glyph, not its 48dp target, lines up with the text above and below
/// (LAYOUT-15). The target then reaches [glyphInset] into the row's end
/// padding. A custom row cannot lend its padding so — a tap outside a
/// parent's bounds is lost — and ends its padding [glyphInset] short of
/// the margin instead.
class EdgeIconButtons extends StatelessWidget {
  const EdgeIconButtons({super.key, required this.children});

  /// How far a 24dp glyph sits inside its 48dp target.
  static const double glyphInset = (ParfaitSpacing.touchMin - 24) / 2;

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final end = Directionality.of(context) == TextDirection.ltr ? 1.0 : -1.0;
    return Transform.translate(
      offset: Offset(end * glyphInset, 0),
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}

/// A quiet button that starts a line under start-aligned content: its label
/// (or icon) sits on the content edge while its touch target reaches inward
/// (LAYOUT-15), as `ExpandableText`'s "Show less" ends one.
Widget startEdgeTextButton({
  Key? key,
  required VoidCallback? onPressed,
  IconData? icon,
  required Widget child,
}) => ParfaitButton.quiet(
  key: key,
  onPressed: onPressed,
  icon: icon,
  padding: const EdgeInsetsDirectional.only(end: FuncSpacing.md),
  minSize: const Size(ParfaitSpacing.touchMin, 40),
  child: child,
);
