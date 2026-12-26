import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../app/ui/tokens/parfait_spacing.dart';

/// Adaptive editorial showcase for the top three ranking works (`#01`, `#02`,
/// `#03`), rendered ahead of the masonry feed while sharing the grid's pager,
/// selection, Hero tags, and item cache.
///
/// * Wide (`>= 680dp` content): asymmetric 2-column gallery spread with `#01`
///   hero left (`62%`) and height-matched `#02` + `#03` stacked right (`38%`).
/// * Compact (`< 680dp`): full-width `#01` hero over a 2-column `#02` / `#03`
///   pair.
class RankingPodiumSliver extends StatelessWidget {
  const RankingPodiumSliver({
    super.key,
    required this.crossAxisExtent,
    required this.padding,
    required this.buildItem,
  });

  static const double _wideBreakpoint = 680.0;
  static const double gap = ParfaitSpacing.md;

  /// Approximate height of an [IllustCard] footer (`4dp` gap + `48dp` bookmark
  /// hit target), used to balance the `#01` hero height against `#02` + `#03`.
  static const double _cardFooterHeight = 52.0;

  /// Shared podium slot geometry used by both [RankingPodiumSliver] and
  /// `RankingPodiumSkeleton` so placeholder and real cards match exactly.
  static ({
    bool wide,
    double heroWidth,
    double heroImageHeight,
    double sideWidth,
    double sideImageHeight,
  })
  geometryFor(double contentWidth) {
    final wide = contentWidth >= _wideBreakpoint;
    if (wide) {
      final heroWidth = (contentWidth - gap) * 0.62;
      final sideWidth = math.max(1.0, contentWidth - gap - heroWidth);
      final heroImageHeight = (heroWidth * 0.72).clamp(260.0, 440.0);
      final sideImageHeight = math.max(
        110.0,
        (heroImageHeight - _cardFooterHeight - gap) / 2,
      );
      return (
        wide: true,
        heroWidth: heroWidth,
        heroImageHeight: heroImageHeight,
        sideWidth: sideWidth,
        sideImageHeight: sideImageHeight,
      );
    }
    final sideWidth = math.max(1.0, (contentWidth - gap) / 2);
    return (
      wide: false,
      heroWidth: contentWidth,
      heroImageHeight: contentWidth * 0.68,
      sideWidth: sideWidth,
      sideImageHeight: sideWidth * 1.05,
    );
  }

  final double crossAxisExtent;
  final EdgeInsets padding;
  final Widget Function(int index, double width, {double? heightRatio})
  buildItem;

  @override
  Widget build(BuildContext context) {
    final contentWidth = math.max(0.0, crossAxisExtent - padding.horizontal);
    final geometry = geometryFor(contentWidth);
    return SliverPadding(
      padding: padding,
      sliver: SliverToBoxAdapter(
        child: KeyedSubtree(
          key: const Key('ranking-editorial-podium'),
          child: geometry.wide
              ? _buildWideSpread(geometry)
              : _buildCompactSpread(geometry),
        ),
      ),
    );
  }

  Widget _buildWideSpread(
    ({
      bool wide,
      double heroWidth,
      double heroImageHeight,
      double sideWidth,
      double sideImageHeight,
    })
    geometry,
  ) {
    final heroRatio =
        geometry.heroImageHeight / math.max(1.0, geometry.heroWidth);
    final sideRatio = geometry.sideImageHeight / geometry.sideWidth;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: geometry.heroWidth,
          child: buildItem(0, geometry.heroWidth, heightRatio: heroRatio),
        ),
        const SizedBox(width: gap),
        SizedBox(
          width: geometry.sideWidth,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              buildItem(1, geometry.sideWidth, heightRatio: sideRatio),
              const SizedBox(height: gap),
              buildItem(2, geometry.sideWidth, heightRatio: sideRatio),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildCompactSpread(
    ({
      bool wide,
      double heroWidth,
      double heroImageHeight,
      double sideWidth,
      double sideImageHeight,
    })
    geometry,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        buildItem(0, geometry.heroWidth, heightRatio: 0.68),
        const SizedBox(height: gap),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: geometry.sideWidth,
              child: buildItem(1, geometry.sideWidth, heightRatio: 1.05),
            ),
            const SizedBox(width: gap),
            SizedBox(
              width: geometry.sideWidth,
              child: buildItem(2, geometry.sideWidth, heightRatio: 1.05),
            ),
          ],
        ),
      ],
    );
  }
}
