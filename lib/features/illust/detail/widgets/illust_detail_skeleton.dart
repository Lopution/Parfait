import 'package:flutter/widgets.dart';

import '../../../../app/layout/app_breakpoints.dart';
import '../../../../app/layout/content_widths.dart';
import '../../../../app/layout/two_pane.dart';
import '../../../../app/layout/window_layout_spec.dart';
import '../../../../app/navigation/home_shell_metrics.dart';
import '../../../../app/ui/ui.dart';
import '../../../../app/widgets/skeleton/func_skeleton.dart';
import '../../../../l10n/context.dart';
import '../illust_detail_shells.dart' show detailTwoPaneMetrics;
import 'detail_overlay_frame.dart';

/// First-load placeholder for the detail page when the IllustStore holds no
/// snapshot for the work — a cold open paints the layout's bones instead of
/// a bare spinner. When a snapshot exists the page renders it directly (the
/// Hero destination must exist on the first frame), so this widget only ever
/// covers the truly-empty loading branch.
class IllustDetailSkeleton extends StatelessWidget {
  const IllustDetailSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final wide = AppBreakpoints.useTwoPaneDetailOf(
      context,
      HomeShellChrome.contentSizeOf(context),
    );
    final metrics = wide ? detailTwoPaneMetrics(context) : null;
    final colors = ParfaitTheme.colorsOf(context);
    final isModalOverlay = DetailOverlayFrame.isActiveOf(context);
    final safePadding = isModalOverlay
        ? EdgeInsets.zero
        : MediaQuery.paddingOf(context);
    final isTabletop =
        WindowLayoutSpec.postureOf(context) == FoldPosture.tabletop;
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final startSafe = isRtl ? safePadding.right : safePadding.left;
    final endSafe = isRtl ? safePadding.left : safePadding.right;
    return FuncSkeleton(
      label: context.l10n.contentLoading,
      // The artwork's aspect ratio is unknown until the entity arrives —
      // a full-width square is the middle ground, matching how the pager's
      // first frame sizes unknown media.
      child: wide
          ? AdaptiveTwoPane(
              secondaryFraction: metrics!.secondaryFraction,
              secondaryMaxWidth: metrics.secondaryMaxWidth,
              primary: Padding(
                padding: EdgeInsetsDirectional.fromSTEB(
                  ParfaitSpacing.lg + startSafe,
                  ParfaitSpacing.lg + safePadding.top,
                  ParfaitSpacing.lg + (isTabletop ? endSafe : 0),
                  ParfaitSpacing.lg + (isTabletop ? 0 : safePadding.bottom),
                ),
                child: const _ImageBone(borderRadius: ParfaitShape.artwork),
              ),
              secondary: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surfaces.pageGallery,
                  border: isTabletop
                      ? Border(top: BorderSide(color: colors.neutralHairline))
                      : BorderDirectional(
                          start: BorderSide(color: colors.neutralHairline),
                        ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: EdgeInsetsDirectional.fromSTEB(
                        ParfaitSpacing.lg + (isTabletop ? startSafe : 0),
                        (isTabletop ? 0 : safePadding.top) + ParfaitSpacing.md,
                        ParfaitSpacing.lg + endSafe,
                        ParfaitSpacing.sm,
                      ),
                      child: const Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _AuthorCardBone(),
                          SizedBox(height: ParfaitSpacing.sm),
                          SizedBox(
                            height: ParfaitSpacing.touchMin,
                            child: Row(
                              children: [
                                SkeletonBone.circle(diameter: 28),
                                SizedBox(width: ParfaitSpacing.md),
                                SkeletonBone.circle(diameter: 28),
                                SizedBox(width: ParfaitSpacing.md),
                                SkeletonBone.circle(diameter: 28),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    ParfaitDivider(color: colors.neutralHairline),
                    Expanded(
                      child: Padding(
                        padding: EdgeInsetsDirectional.only(
                          start: isTabletop ? startSafe : 0,
                          end: endSafe,
                        ),
                        child: const SingleChildScrollView(
                          physics: NeverScrollableScrollPhysics(),
                          child: _MetaBones(wide: true),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            )
          : SingleChildScrollView(
              physics: const NeverScrollableScrollPhysics(),
              child: Column(
                children: [
                  if (safePadding.top > 0) SizedBox(height: safePadding.top),
                  const AspectRatio(aspectRatio: 1, child: _ImageBone()),
                  Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: ContentWidths.article,
                      ),
                      child: const _MetaBones(wide: false),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

/// The artwork placeholder: full-bleed on narrow screens and framed at
/// [ParfaitShape.artwork] inside the padded two-pane stage.
class _ImageBone extends StatelessWidget {
  const _ImageBone({this.borderRadius = BorderRadius.zero});

  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context) {
    return SkeletonBone(
      width: double.infinity,
      height: double.infinity,
      borderRadius: borderRadius,
    );
  }
}

/// Author panel card bone mirroring `DetailAuthorCard`.
class _AuthorCardBone extends StatelessWidget {
  const _AuthorCardBone();

  @override
  Widget build(BuildContext context) {
    final parfait = ParfaitTheme.of(context);
    final colors = parfait.colors;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: parfait.isDark ? colors.surfaces.inset : colors.surfaces.group,
        shape: RoundedSuperellipseBorder(
          borderRadius: ParfaitShape.card,
          side: BorderSide(color: colors.neutralHairline),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(ParfaitSpacing.md),
        child: Row(
          children: [
            const SkeletonBone.circle(diameter: 40),
            const SizedBox(width: ParfaitSpacing.lg + ParfaitSpacing.xs),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  FractionallySizedBox(
                    widthFactor: 0.6,
                    child: SkeletonBone.text(
                      style: parfait.typography.titleMedium,
                    ),
                  ),
                  FractionallySizedBox(
                    widthFactor: 0.4,
                    child: SkeletonBone.text(
                      style: parfait.typography.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: ParfaitSpacing.sm),
            const SkeletonBone(
              width: 96,
              height: 36,
              borderRadius: ParfaitShape.pill,
            ),
          ],
        ),
      ),
    );
  }
}

/// The info block's bones in [InfoBlock]'s order: title → (narrow author
/// panel) → stats → tags section, inside the same `ParfaitSpacing.lg` padding.
class _MetaBones extends StatelessWidget {
  const _MetaBones({required this.wide});

  final bool wide;

  @override
  Widget build(BuildContext context) {
    final typography = ParfaitTheme.of(context).typography;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        ParfaitSpacing.lg,
        wide ? ParfaitSpacing.md : ParfaitSpacing.sm,
        ParfaitSpacing.lg,
        ParfaitSpacing.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FractionallySizedBox(
            widthFactor: 0.72,
            child: SkeletonBone.text(style: typography.workTitle),
          ),
          if (!wide) ...[
            const SizedBox(height: ParfaitSpacing.sm),
            const _AuthorCardBone(),
          ],
          SizedBox(height: wide ? ParfaitSpacing.sm : ParfaitSpacing.md),
          FractionallySizedBox(
            widthFactor: 0.56,
            child: SkeletonBone.text(style: typography.bodySmall),
          ),
          const SizedBox(height: ParfaitSpacing.lg),
          FractionallySizedBox(
            widthFactor: 0.24,
            child: SkeletonBone.text(style: typography.titleSmall),
          ),
          const SizedBox(height: ParfaitSpacing.sm),
          const Row(
            children: [
              SkeletonBone(
                width: 56,
                height: 32,
                borderRadius: ParfaitShape.pill,
              ),
              SizedBox(width: ParfaitSpacing.sm),
              SkeletonBone(
                width: 72,
                height: 32,
                borderRadius: ParfaitShape.pill,
              ),
              SizedBox(width: ParfaitSpacing.sm),
              SkeletonBone(
                width: 48,
                height: 32,
                borderRadius: ParfaitShape.pill,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
