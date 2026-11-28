import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../app/theme/func_semantic_tokens.dart';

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
  static const double _gap = FuncSpacing.md;

  /// Approximate height of an [IllustCard] footer (`4dp` gap + `48dp` bookmark
  /// hit target), used to balance the `#01` hero height against `#02` + `#03`.
  static const double _cardFooterHeight = 52.0;

  final double crossAxisExtent;
  final EdgeInsets padding;
  final Widget Function(int index, double width, {double? heightRatio})
  buildItem;

  @override
  Widget build(BuildContext context) {
    final contentWidth = math.max(0.0, crossAxisExtent - padding.horizontal);
    final wide = contentWidth >= _wideBreakpoint;
    return SliverPadding(
      padding: padding,
      sliver: SliverToBoxAdapter(
        child: KeyedSubtree(
          key: const Key('ranking-editorial-podium'),
          child: wide
              ? _buildWideSpread(contentWidth)
              : _buildCompactSpread(contentWidth),
        ),
      ),
    );
  }

  Widget _buildWideSpread(double contentWidth) {
    final heroWidth = (contentWidth - _gap) * 0.62;
    final sideWidth = math.max(1.0, contentWidth - _gap - heroWidth);
    final heroImageHeight = (heroWidth * 0.72).clamp(260.0, 440.0);
    final heroRatio = heroImageHeight / math.max(1.0, heroWidth);
    final sideImageHeight = math.max(
      110.0,
      (heroImageHeight - _cardFooterHeight - _gap) / 2,
    );
    final sideRatio = sideImageHeight / sideWidth;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: heroWidth,
          child: buildItem(0, heroWidth, heightRatio: heroRatio),
        ),
        const SizedBox(width: _gap),
        SizedBox(
          width: sideWidth,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              buildItem(1, sideWidth, heightRatio: sideRatio),
              const SizedBox(height: _gap),
              buildItem(2, sideWidth, heightRatio: sideRatio),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildCompactSpread(double contentWidth) {
    final sideWidth = math.max(1.0, (contentWidth - _gap) / 2);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        buildItem(0, contentWidth, heightRatio: 0.68),
        const SizedBox(height: _gap),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: sideWidth,
              child: buildItem(1, sideWidth, heightRatio: 1.05),
            ),
            const SizedBox(width: _gap),
            SizedBox(
              width: sideWidth,
              child: buildItem(2, sideWidth, heightRatio: 1.05),
            ),
          ],
        ),
      ],
    );
  }
}
