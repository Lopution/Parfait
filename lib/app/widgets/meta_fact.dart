import 'package:flutter/widgets.dart';

import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_spacing.dart';
import '../ui/tokens/parfait_typography.dart';

/// One fact of a work's metadata line (views, length, date, …): a small
/// glyph in the text's colour, then the text, in [MetaFact.style].
class MetaFact extends StatelessWidget {
  const MetaFact({
    super.key,
    required this.icon,
    required this.text,
    required this.style,
  });

  final IconData icon;
  final String text;
  final TextStyle style;

  /// Sized to the metadata text rather than the 24dp default.
  static const glyph = 14.0;

  /// The metadata text: small, in the secondary colour, with tabular
  /// figures so counts keep their width.
  static TextStyle styleOf(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    return theme.typography.bodySmall
        .copyWith(color: theme.colors.textSecondary)
        .tabular;
  }

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: glyph, color: style.color),
      const SizedBox(width: ParfaitSpacing.xs),
      // A long fact (a tools list, a series title) wraps inside itself.
      Flexible(child: Text(text, style: style)),
    ],
  );
}
