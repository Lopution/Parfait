import 'package:flutter/widgets.dart';

import 'icons/app_icons.dart';
import 'pixiv_image.dart';
import 'ui/theme/parfait_theme_data.dart';
import 'ui/tokens/parfait_spacing.dart';
import 'widgets/pixiv_image_surface.dart' show buildSolidPlaceholder;

/// Shared profile avatar: soft neutral placeholder, explicit crossfade on load,
/// and an optional ring so avatars stay readable over artwork backgrounds
/// (`0` `material_ui`).
class PersonAvatar extends StatelessWidget {
  const PersonAvatar({
    super.key,
    required this.imageUrl,
    this.radius = 26,
    this.ring = false,
  });

  final String? imageUrl;
  final double radius;
  final bool ring;

  Widget neutral(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    return buildSolidPlaceholder(
      colors.surfaces.inset,
      icon: (
        icon: AppIcons.user,
        size: radius,
        color: colors.textSecondary.withValues(alpha: 0.55),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    return Container(
      width: radius * 2,
      height: radius * 2,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: colors.surfaces.pageGallery,
      ),
      padding: ring
          ? const EdgeInsets.all(ParfaitSpacing.xxs)
          : EdgeInsets.zero,
      child: ClipOval(
        child: imageUrl == null
            ? neutral(context)
            : SizedBox(
                width: radius * 2,
                height: radius * 2,
                child: PixivImage.avatar(
                  imageUrl!,
                  size: radius * 2,
                  placeholderIcon: (
                    icon: AppIcons.user,
                    size: radius,
                    color: colors.textSecondary.withValues(alpha: 0.55),
                  ),
                ),
              ),
      ),
    );
  }
}
