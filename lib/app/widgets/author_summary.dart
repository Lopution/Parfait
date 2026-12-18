import 'package:flutter/widgets.dart';

import '../ui/primitives/parfait_tappable.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/tokens/parfait_shape.dart';
import '../ui/tokens/parfait_spacing.dart';

import '../format/content_locale.dart';
import '../person_avatar.dart';
import 'feed/feed_text_warmup.dart';

/// Shared author row: avatar slot + name (+ optional account/handle) wrapped
/// in a single [InkWell]. Pages report the navigation intent through
/// [onTap]; the widget owns the layout so every surface keeps the same
/// avatar spacing, ellipsis behaviour, and ink shape.
///
/// `compact` drops the account line and shrinks the row for inline contexts
/// (novel cards); the standard variant keeps the two-line 48px slot used by
/// detail and user-feed surfaces.
class AuthorSummary extends StatelessWidget {
  const AuthorSummary({
    super.key,
    required this.name,
    required this.imageUrl,
    this.account,
    this.onTap,
    this.avatarRadius = 24,
    this.avatarKey,
    this.avatarRingColor,
    this.padding = EdgeInsets.zero,
    this.compact = false,
  });

  final String name;
  final String? account;
  final String? imageUrl;
  final VoidCallback? onTap;
  final double avatarRadius;
  final Key? avatarKey;
  final Color? avatarRingColor;
  final EdgeInsetsGeometry padding;
  final bool compact;

  /// The lines the standard summary lays out, for a list's `warmTexts`.
  /// Its text inherits `bodyMedium`, the default of the card or other
  /// Material it sits on.
  static List<WarmText> warmTexts(
    BuildContext context, {
    required String name,
    String? account,
  }) {
    final typography = ParfaitTheme.of(context).typography;
    final inherited = typography.bodyMedium;
    return [
      warmLine(context, name, typography.titleMedium, inherited: inherited),
      if (account != null)
        warmLine(context, account, typography.bodySmall, inherited: inherited),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final typography = theme.typography;
    final rawAvatar = SizedBox.square(
      key: avatarKey,
      dimension: avatarRadius * 2,
      child: PersonAvatar(imageUrl: imageUrl, radius: avatarRadius),
    );
    final avatar = avatarRingColor == null
        ? rawAvatar
        : DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: avatarRingColor!, width: 1.5),
            ),
            child: Padding(
              padding: const EdgeInsets.all(ParfaitSpacing.xxs),
              child: rawAvatar,
            ),
          );
    final Widget content;
    if (compact) {
      content = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          avatar,
          const SizedBox(width: ParfaitSpacing.sm),
          Flexible(
            child: Text(
              name,
              locale: contentLocale(context, name),
              style: typography.labelLarge,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      );
    } else {
      content = Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          avatar,
          const SizedBox(width: ParfaitSpacing.lg + ParfaitSpacing.xs),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  locale: contentLocale(context, name),
                  style: typography.titleMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (account != null)
                  Text(
                    account!,
                    style: typography.bodySmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
        ],
      );
    }
    if (onTap == null) {
      return Padding(padding: padding, child: content);
    }
    final colors = theme.colors;
    return ParfaitTappable(
      onTap: onTap,
      borderRadius: ParfaitShape.control,
      hoverColor: colors.hoverOverlay,
      highlightColor: colors.pressOverlay,
      child: Padding(padding: padding, child: content),
    );
  }
}
