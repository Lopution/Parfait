import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../../core/entity/illust_entity.dart';
import '../../../core/settings/app_settings.dart';
import '../../image_tier_cache.dart';
import '../../ui/tokens/parfait_spacing.dart';

/// How a feed card shows a work taller than [kFeedCardMaxHeightRatio].
enum IllustCardCrop {
  /// The whole work at its own ratio.
  none,

  /// The top of the `large` thumbnail in a 1:2 box. Still the same image
  /// as the detail page, so the card keeps its Hero.
  top,

  /// pixiv's own square thumbnail in a 1:1 box: the work's top square
  /// ([isTopSquareThumbnail]), the picture the detail page starts with, so
  /// the card keeps its Hero.
  topSquare,

  /// The author's chosen square thumbnail (`custom-thumb`) in a 1:1 box. A
  /// different image from the detail page: no Hero.
  square,
}

/// What one feed card paints: box ratio (height / width), image URL and
/// tier, and how the image takes part in the detail Hero.
typedef IllustCardPreview = ({
  double heightRatio,
  String url,

  /// Null for a square thumbnail: a square crop is not a resize tier.
  IllustImageTier? tier,
  IllustCardCrop crop,
});

/// The tallest card box, as a multiple of the card width.
const kFeedCardMaxHeightRatio = 2.0;

/// A tall work keeps a cropped `large` card only while that thumbnail is at
/// least this share of the card's physical width; below it the upscale
/// shows as blur and the card switches to the square thumbnail.
const kFeedTallCropMinSourceShare = 0.8;

/// Side of pixiv's resized square thumbnail (`c/540x540_70`).
const kSquarePreviewSide = 540;

/// pixiv fits `large` thumbnails into 600×1200; a work taller than 1:2 is
/// bound by the height.
const _kLargeMaxHeight = 1200;

/// The single card layout rule, shared by the card and the feed prefetch
/// so both fetch the same URL at the same decode width.
IllustCardPreview illustCardPreview(
  IllustEntity entity, {
  required PreviewQuality quality,
  required int cardPhysicalWidth,
}) {
  final known = entity.width > 0 && entity.height > 0;
  final ratio = known ? entity.height / entity.width : 1.0;
  if (ratio <= kFeedCardMaxHeightRatio) {
    return (
      heightRatio: ratio,
      url: entity.previewUrl(quality),
      tier: quality.tier,
      crop: IllustCardCrop.none,
    );
  }
  final largeWidth = math.min(entity.width, _kLargeMaxHeight / ratio);
  if (largeWidth >= kFeedTallCropMinSourceShare * cardPhysicalWidth) {
    return (
      heightRatio: kFeedCardMaxHeightRatio,
      url: entity.imageUrls.large,
      tier: IllustImageTier.large,
      crop: IllustCardCrop.top,
    );
  }
  final square = _squarePreview(
    entity.imageUrls.squareMedium,
    cardPhysicalWidth,
  );
  return (
    heightRatio: 1.0,
    url: square.url,
    tier: null,
    crop: square.isTopSquare ? IllustCardCrop.topSquare : IllustCardCrop.square,
  );
}

({String url, bool isTopSquare}) _squarePreview(
  String squareMedium,
  int cardPhysicalWidth,
) {
  final uri = Uri.tryParse(squareMedium);
  final path = uri == null ? null : _pixivSquarePath(uri);
  if (path == null) return (url: squareMedium, isTopSquare: false);
  return (
    url: uri!
        .replace(
          pathSegments: cardPhysicalWidth <= kSquarePreviewSide
              ? ['c', '${kSquarePreviewSide}x${kSquarePreviewSide}_70', ...path]
              : path,
        )
        .toString(),
    isTopSquare: true,
  );
}

/// The square thumbnail sized for the card. `square_medium` is
/// `c/360x360_70/img-master/…_square1200.jpg`: a card up to
/// [kSquarePreviewSide] physical pixels takes the 540 resize, a wider one
/// the unresized `img-master/…_square1200.jpg`. Only the path changes, so
/// the mirror rewrite (host only) still applies. Any other shape, an
/// author's `custom-thumb` among them, stays `square_medium`.
String squarePreviewUrl(String squareMedium, int cardPhysicalWidth) =>
    _squarePreview(squareMedium, cardPhysicalWidth).url;

/// Whether [url] is pixiv's own square thumbnail of a work at any size
/// (`[c/<size>/]img-master/…_square1200.<ext>`). For a work taller than
/// it is wide that is the full-width square at its top: so it was in every
/// work checked against the files, ratios 2.7 to 29. An author's chosen
/// thumbnail (`custom-thumb/…_custom1200`) is a square from anywhere.
bool isTopSquareThumbnail(String url) {
  final uri = Uri.tryParse(url);
  return uri != null && _pixivSquarePath(uri) != null;
}

/// The unresized path of pixiv's own square thumbnail at [uri]; null for
/// any other image.
List<String>? _pixivSquarePath(Uri uri) {
  var path = uri.pathSegments;
  if (path.length > 2 && path[0] == 'c') path = path.sublist(2);
  final ownSquare =
      path.length > 1 &&
      path.first == 'img-master' &&
      path.last.contains('_square1200.');
  return ownSquare ? path : null;
}

/// Whether a ranked [IllustCard] stacks its rank label above the title/author
/// lines at [width] and [textScale]. Shared between `IllustCard` and
/// [IllustCardExtentMetrics.extentFor] so pre-computed masonry extents match
/// rendered heights pixel-for-pixel.
bool illustCardRankStacks(int rank, double width, double textScale) =>
    width < (rank <= 3 ? 164 + 44 * textScale : 140 + 28 * textScale);

/// Pre-measured single-line text metrics shared across one masonry grid so
/// `SliverMasonryGrid.mainAxisExtentBuilder` resolves each bare `IllustCard`'s
/// exact height in O(1) arithmetic without building offscreen widgets.
@immutable
class IllustCardExtentMetrics {
  const IllustCardExtentMetrics({
    required this.titleHeight,
    required this.authorHeight,
    required this.rankHeight,
    required this.rankPodiumHeight,
    required this.textScale,
  });

  factory IllustCardExtentMetrics.measure(
    BuildContext context, {
    required TextStyle titleStyle,
    required TextStyle authorStyle,
    required TextStyle rankStyle,
    required TextStyle rankPodiumStyle,
    bool includeRank = false,
  }) {
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final heightBehavior = DefaultTextHeightBehavior.maybeOf(context);
    final defaultStyle = DefaultTextStyle.of(context).style;
    final locales = <Locale?>{
      Localizations.maybeLocaleOf(context),
      const Locale('zh', 'CN'),
      const Locale('ja'),
      const Locale('en'),
    };

    double lineHeight(TextStyle style) {
      final resolved = defaultStyle.merge(style);
      final strut = StrutStyle.fromTextStyle(resolved, forceStrutHeight: true);
      var maxH =
          (textScaler.scale(resolved.fontSize ?? 14.0) *
                  (resolved.height ?? 1.0))
              .ceilToDouble();
      for (final locale in locales) {
        final painter = TextPainter(
          text: TextSpan(text: 'A', style: resolved),
          maxLines: 1,
          textDirection: textDirection,
          textScaler: textScaler,
          textHeightBehavior: heightBehavior,
          locale: locale,
          strutStyle: strut,
        )..layout();
        if (painter.height > maxH) maxH = painter.height;
        painter.dispose();
      }
      return maxH;
    }

    return IllustCardExtentMetrics(
      titleHeight: lineHeight(titleStyle),
      authorHeight: lineHeight(authorStyle),
      rankHeight: includeRank ? lineHeight(rankStyle) : 0.0,
      rankPodiumHeight: includeRank ? lineHeight(rankPodiumStyle) : 0.0,
      textScale: textScaler.scale(1),
    );
  }

  final double titleHeight;
  final double authorHeight;
  final double rankHeight;
  final double rankPodiumHeight;
  final double textScale;

  /// Exact rendered height of a bare `IllustCard` (no `meta`, no height
  /// override) at [width] and [decodeWidth].
  double extentFor(
    IllustEntity entity, {
    required double width,
    required int decodeWidth,
    required PreviewQuality quality,
    int? rank,
  }) {
    final preview = illustCardPreview(
      entity,
      quality: quality,
      cardPhysicalWidth: decodeWidth,
    );
    final linesHeight = titleHeight + authorHeight;
    final double footerHeight;
    if (rank == null) {
      footerHeight = math.max(ParfaitSpacing.touchMin, linesHeight);
    } else {
      final labelHeight = rank <= 3 ? rankPodiumHeight : rankHeight;
      footerHeight = illustCardRankStacks(rank, width, textScale)
          ? math.max(ParfaitSpacing.touchMin, labelHeight) + linesHeight
          : math.max(
              ParfaitSpacing.touchMin,
              math.max(labelHeight, linesHeight),
            );
    }
    return width * preview.heightRatio + ParfaitSpacing.xs + footerHeight;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is IllustCardExtentMetrics &&
          titleHeight == other.titleHeight &&
          authorHeight == other.authorHeight &&
          rankHeight == other.rankHeight &&
          rankPodiumHeight == other.rankPodiumHeight &&
          textScale == other.textScale;

  @override
  int get hashCode => Object.hash(
    titleHeight,
    authorHeight,
    rankHeight,
    rankPodiumHeight,
    textScale,
  );
}
