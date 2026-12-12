import 'package:flutter/widgets.dart';

import '../../l10n/context.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_shape.dart';
import '../ui/tokens/parfait_spacing.dart';

/// "Author" beside a name in a work's comments: the work's creator is
/// talking. Accent-tinted like a tag, so it reads as a marker, not a button.
class AuthorBadge extends StatelessWidget {
  const AuthorBadge({super.key});

  /// Badge geometry rather than page spacing, so it stays off the
  /// [ParfaitSpacing] ladder.
  static const double _inset = 6;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final accent = theme.colors.accentText;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colors.brandTint,
        borderRadius: ParfaitShape.badge,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: _inset,
          vertical: ParfaitSpacing.xxs,
        ),
        child: Text(
          context.l10n.commentAuthorBadge,
          style: theme.typography.labelSmall.copyWith(
            color: accent,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
