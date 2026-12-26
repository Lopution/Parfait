import 'package:flutter/widgets.dart';

import '../../../core/spotlight/spotlight_models.dart';
import '../../format/app_format.dart';
import '../../icons/app_icons.dart';
import '../../navigation/route_facade.dart';
import '../../pixiv_image.dart';
import '../../ui/primitives/parfait_tappable.dart';
import '../../ui/theme/parfait_theme_data.dart';
import '../../ui/tokens/parfait_shape.dart';
import '../../ui/tokens/parfait_spacing.dart';
import 'illust_card.dart';

/// One pixivision article, shaped like a work card: a 16:9 image clipped
/// to the card radius, the title (two lines at most) and the publish date
/// under it on the page. The whole card opens the in-app article page.
class SpotlightArticleCard extends StatelessWidget {
  const SpotlightArticleCard({
    super.key,
    required this.article,
    required this.imageWidth,
  });

  static const double imageAspectRatio = 16 / 9;

  final SpotlightArticle article;

  /// The laid-out image width, so the thumbnail decodes for its slot.
  final double imageWidth;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final thumbnailUrl = article.thumbnailUrl;
    final publishDate = article.publishDate;
    return ParfaitTappable(
      scaleOnPress: true,
      borderRadius: ParfaitShape.artwork,
      hoverColor: colors.hoverOverlay,
      highlightColor: const Color(0x00000000),
      focusRingColor: colors.focusRing,
      onTap: () => openSpotlightArticle(
        context,
        articleId: article.id,
        articleUrl: article.articleUrl,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRSuperellipse(
            borderRadius: ParfaitShape.artwork,
            child: AspectRatio(
              aspectRatio: imageAspectRatio,
              child: thumbnailUrl == null
                  ? ColoredBox(
                      color: colors.surfaces.inset,
                      child: Icon(
                        AppIcons.spotlight,
                        color: colors.textSecondary,
                      ),
                    )
                  : PixivImage.feed(
                      thumbnailUrl,
                      layoutWidth: imageWidth,
                      decodeWidth: PixivImage.feedDecodeWidthOf(
                        context,
                        imageWidth,
                      ),
                      width: imageWidth,
                    ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              IllustCard.textIndent,
              ParfaitSpacing.xs,
              IllustCard.textIndent,
              ParfaitSpacing.sm,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  article.title,
                  style: theme.typography.titleSmall,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (publishDate != null) ...[
                  const SizedBox(height: ParfaitSpacing.xs),
                  Text(
                    AppFormat.date(context, publishDate),
                    style: theme.typography.bodySmall.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
