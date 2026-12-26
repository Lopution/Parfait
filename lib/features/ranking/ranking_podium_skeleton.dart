import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../app/layout/form_factor.dart';
import '../../app/ui/controls/parfait_spinner.dart';
import '../../app/ui/theme/parfait_theme_data.dart';
import '../../app/ui/tokens/parfait_shape.dart';
import '../../app/ui/tokens/parfait_spacing.dart';
import '../../app/widgets/feed/feed_grid.dart';
import '../../app/widgets/feed/illust_card.dart';
import '../../app/widgets/skeleton/func_skeleton.dart';
import 'ranking_podium.dart';

/// First-load placeholder for [RankingPage]: mirrors the deterministic
/// `#01–#03` spread from [RankingPodiumSliver] with a calm spinner below
/// instead of fake variable-height masonry cards.
class RankingPodiumSkeleton extends StatelessWidget {
  const RankingPodiumSkeleton({
    super.key,
    required this.label,
    this.padding = IllustFeedGrid.defaultPadding,
  });

  final String label;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final resolvedPadding = padding.resolve(Directionality.of(context));
    final typography = ParfaitTheme.of(context).typography;
    final footerMinHeight = FormFactor.of(context) == FormFactor.pc
        ? 40.0
        : ParfaitSpacing.touchMin;
    return LayoutBuilder(
      builder: (context, constraints) {
        final contentWidth = math.max(
          0.0,
          constraints.maxWidth - resolvedPadding.horizontal,
        );
        final geometry = RankingPodiumSliver.geometryFor(contentWidth);
        Widget card({
          required double width,
          required double imageHeight,
          required double titleFactor,
          required double authorFactor,
        }) => _PodiumCardBone(
          width: width,
          imageHeight: imageHeight,
          titleStyle: typography.labelLarge,
          authorStyle: typography.bodySmall,
          footerMinHeight: footerMinHeight,
          titleFactor: titleFactor,
          authorFactor: authorFactor,
        );

        final spread = geometry.wide
            ? Row(
                key: const Key('ranking-podium-skeleton-wide'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: geometry.heroWidth,
                    child: card(
                      width: geometry.heroWidth,
                      imageHeight: geometry.heroImageHeight,
                      titleFactor: 0.65,
                      authorFactor: 0.35,
                    ),
                  ),
                  const SizedBox(width: RankingPodiumSliver.gap),
                  SizedBox(
                    width: geometry.sideWidth,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        card(
                          width: geometry.sideWidth,
                          imageHeight: geometry.sideImageHeight,
                          titleFactor: 0.72,
                          authorFactor: 0.42,
                        ),
                        const SizedBox(height: RankingPodiumSliver.gap),
                        card(
                          width: geometry.sideWidth,
                          imageHeight: geometry.sideImageHeight,
                          titleFactor: 0.68,
                          authorFactor: 0.38,
                        ),
                      ],
                    ),
                  ),
                ],
              )
            : Column(
                key: const Key('ranking-podium-skeleton-compact'),
                mainAxisSize: MainAxisSize.min,
                children: [
                  card(
                    width: geometry.heroWidth,
                    imageHeight: geometry.heroImageHeight,
                    titleFactor: 0.62,
                    authorFactor: 0.32,
                  ),
                  const SizedBox(height: RankingPodiumSliver.gap),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: card(
                          width: geometry.sideWidth,
                          imageHeight: geometry.sideImageHeight,
                          titleFactor: 0.74,
                          authorFactor: 0.44,
                        ),
                      ),
                      const SizedBox(width: RankingPodiumSliver.gap),
                      Expanded(
                        child: card(
                          width: geometry.sideWidth,
                          imageHeight: geometry.sideImageHeight,
                          titleFactor: 0.68,
                          authorFactor: 0.38,
                        ),
                      ),
                    ],
                  ),
                ],
              );

        return SingleChildScrollView(
          physics: const NeverScrollableScrollPhysics(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FuncSkeleton(
                label: label,
                child: Padding(padding: resolvedPadding, child: spread),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: ParfaitSpacing.xl),
                child: Center(child: ParfaitSpinner(size: 20)),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _PodiumCardBone extends StatelessWidget {
  const _PodiumCardBone({
    required this.width,
    required this.imageHeight,
    required this.titleStyle,
    required this.authorStyle,
    required this.footerMinHeight,
    required this.titleFactor,
    required this.authorFactor,
  });

  final double width;
  final double imageHeight;
  final TextStyle titleStyle;
  final TextStyle authorStyle;
  final double footerMinHeight;
  final double titleFactor;
  final double authorFactor;

  @override
  Widget build(BuildContext context) {
    final textWidth = math.max(0.0, width - IllustCard.textIndent);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SkeletonBone(
          width: width,
          height: imageHeight,
          borderRadius: ParfaitShape.artwork,
        ),
        const SizedBox(height: ParfaitSpacing.xs),
        ConstrainedBox(
          constraints: BoxConstraints(minHeight: footerMinHeight),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(
                start: IllustCard.textIndent,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SkeletonBone.text(
                    width: textWidth * titleFactor,
                    style: titleStyle,
                  ),
                  SkeletonBone.text(
                    width: textWidth * authorFactor,
                    style: authorStyle,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
