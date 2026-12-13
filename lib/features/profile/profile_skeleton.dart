import 'package:flutter/widgets.dart';

import '../../app/layout/app_breakpoints.dart';
import '../../app/layout/content_widths.dart';
import '../../app/navigation/home_shell_metrics.dart';
import '../../app/ui/ui.dart';
import '../../app/widgets/app_top_bar.dart';
import '../../app/widgets/edge_icon_buttons.dart';
import '../../app/widgets/skeleton/func_skeleton.dart';
import '../../app/widgets/skeleton/illust_grid_skeleton.dart';
import '../../app/window/desktop_command_bar_scope.dart';
import '../../l10n/context.dart';
import 'profile_header_delegate.dart';
import 'profile_illust_feed.dart';

/// First-load placeholder for the user page: the header's no-cover layout —
/// banner band, avatar straddling the banner's bottom edge, identity bones,
/// the tab slot, then the works grid — instead of a bare spinner.
///
/// On wide viewports (`>= 840×480` content area) it mirrors `_buildWideProfile`
/// with a full-width panoramic banner header (`164dp`), `88dp` overlapping
/// avatar, two-band identity/stat skeleton (name & right action beside the
/// avatar, single-line stats & bio flush-left under it) above the full-width
/// pinned tab slot and grid skeleton (omitting duplicate desktop back arrows).
/// On narrower windows it follows `_ProfileExpandedIdentity`'s vertical rhythm,
/// or a one-row identity under a toolbar-high banner on short windows.
///
/// The banner is structure, not a bone: it keeps the real header's
/// `surfaceContainerHigh` and sits beneath [FuncSkeleton] so the shimmer
/// never sweeps it. The [BackButton] is real too — loading must never trap
/// the route — so it lives outside the skeleton's excluded semantics.
class ProfileSkeleton extends StatelessWidget {
  const ProfileSkeleton({super.key});

  static const _wideBannerHeight = 164.0;
  static const _wideAvatarDiameter = 88.0;
  static const _toolbarHeight = 56.0;

  Widget _wideStatBones(ParfaitTypography typography) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: ParfaitSpacing.touchMin),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final width in const [56.0, 64.0])
            Padding(
              padding: const EdgeInsetsDirectional.only(end: ParfaitSpacing.md),
              child: SkeletonBone.text(
                width: width,
                style: typography.titleMedium.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _narrowStatBones(ParfaitTypography typography) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final pair in const [(36.0, 48.0), (42.0, 52.0)])
          Padding(
            padding: const EdgeInsetsDirectional.only(end: ParfaitSpacing.lg),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: ParfaitSpacing.touchMin,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: ParfaitSpacing.xxs,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SkeletonBone.text(
                      width: pair.$1,
                      style: typography.titleLarge.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    SkeletonBone.text(
                      width: pair.$2,
                      style: typography.labelMedium,
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildWideSkeleton(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final typography = theme.typography;
    final hairline = colors.neutralHairline;
    final useDesktopChrome = DesktopCommandBarScope.isActiveOf(context);
    final loadingLabel = context.l10n.profileLoading;

    return KeyedSubtree(
      key: const ValueKey('profile-wide-split'),
      child: Column(
        children: [
          if (!useDesktopChrome) const AppTopBar(),
          Expanded(
            child: FuncSkeleton(
              label: loadingLabel,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            height: _wideBannerHeight,
                            child: ColoredBox(color: colors.surfaces.inset),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(
                              bottom: ParfaitSpacing.lg,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    minHeight:
                                        _wideAvatarDiameter / 2 +
                                        ParfaitSpacing.md,
                                  ),
                                  child: Padding(
                                    padding:
                                        const EdgeInsetsDirectional.fromSTEB(
                                          ParfaitSpacing.lg +
                                              _wideAvatarDiameter +
                                              ParfaitSpacing.lg,
                                          ParfaitSpacing.sm,
                                          ParfaitSpacing.lg -
                                              EdgeIconButtons.glyphInset,
                                          0,
                                        ),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              SkeletonBone.text(
                                                key: const ValueKey(
                                                  'profile-skeleton-name',
                                                ),
                                                width: 180,
                                                style: typography.displayLarge
                                                    .copyWith(
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    ),
                                              ),
                                              const SizedBox(
                                                height: ParfaitSpacing.xxs,
                                              ),
                                              SkeletonBone.text(
                                                width: 112,
                                                style: typography.bodyMedium,
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(
                                          width: ParfaitSpacing.lg,
                                        ),
                                        const SkeletonBone(
                                          width: 116,
                                          height: 42,
                                          borderRadius: ParfaitShape.pill,
                                        ),
                                        const SizedBox(
                                          width: ParfaitSpacing.xs,
                                        ),
                                        const SizedBox.square(
                                          dimension: ParfaitSpacing.touchMin,
                                          child: Center(
                                            child: SkeletonBone.circle(
                                              diameter: 24,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: ParfaitSpacing.lg,
                                  ),
                                  child: Align(
                                    alignment: AlignmentDirectional.topStart,
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: ContentWidths.management,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const SizedBox(
                                            height: ParfaitSpacing.xs,
                                          ),
                                          _wideStatBones(typography),
                                          const SizedBox(
                                            height: ParfaitSpacing.xs,
                                          ),
                                          SkeletonBone.text(
                                            width: 340,
                                            style: typography.bodyMedium,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const PositionedDirectional(
                        start: ParfaitSpacing.lg,
                        top: _wideBannerHeight - _wideAvatarDiameter / 2,
                        child: SkeletonBone.circle(
                          key: ValueKey('profile-skeleton-avatar'),
                          diameter: _wideAvatarDiameter,
                        ),
                      ),
                    ],
                  ),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.surfaces.pageGallery,
                      border: Border(bottom: BorderSide(color: hairline)),
                    ),
                    child: SizedBox(
                      key: const ValueKey('profile-skeleton-tabs'),
                      width: double.infinity,
                      height: profileTabBarHeight(
                        context,
                        base: useDesktopChrome
                            ? kDesktopPageHeaderHeight
                            : _toolbarHeight,
                      ),
                    ),
                  ),
                  Expanded(
                    child: IllustGridSkeleton(
                      label: loadingLabel,
                      padding: gridPadding,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final contentSize = HomeShellChrome.contentSizeOf(context);
    final wideSplit =
        contentSize.width >= AppBreakpoints.expanded &&
        contentSize.height >= AppBreakpoints.compactHeight;
    if (wideSplit) {
      return _buildWideSkeleton(context);
    }

    final topInset = MediaQuery.viewPaddingOf(context).top;
    final window = MediaQuery.sizeOf(context);
    final short = ReplicaProfileHeaderGeometry.isShortWindow(window);
    final statsInRow = short && AppBreakpoints.useSideBySideForm(window);
    final avatarRadius = short
        ? ReplicaProfileHeaderGeometry.shortAvatarRadius
        : ReplicaProfileHeaderGeometry.avatarRadius;
    final avatar = SkeletonBone.circle(
      key: const ValueKey('profile-skeleton-avatar'),
      diameter: avatarRadius * 2,
    );
    final bannerHeight =
        topInset +
        _toolbarHeight +
        (short ? 0 : ReplicaProfileHeaderGeometry.bannerBelowToolbar);
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    final typography = theme.typography;
    final hairline = colors.neutralHairline;
    final canPop = Navigator.maybeOf(context)?.canPop() ?? false;
    final suppressDesktopBack =
        DesktopCommandBarScope.isActiveOf(context) &&
        !EmbeddedHeaderScope.isActiveOf(context);
    final statBones = _narrowStatBones(typography);

    return Stack(
      children: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: bannerHeight,
          child: ColoredBox(color: colors.surfaces.inset),
        ),
        Positioned.fill(
          child: FuncSkeleton(
            label: context.l10n.profileLoading,
            // Clipped, not scrolled: a short landscape viewport cuts the
            // bones off instead of overflowing.
            child: SingleChildScrollView(
              physics: const NeverScrollableScrollPhysics(),
              child: Stack(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(height: bannerHeight),
                      // The avatar's lower half; on a short window the row
                      // starts under the banner.
                      SizedBox(
                        height: short
                            ? ParfaitSpacing.sm
                            : ReplicaProfileHeaderGeometry.nameRowBelowBanner,
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: ParfaitSpacing.lg,
                        ),
                        child: Row(
                          children: [
                            if (short) ...[
                              avatar,
                              const SizedBox(width: ParfaitSpacing.md),
                            ],
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  FractionallySizedBox(
                                    key: const ValueKey(
                                      'profile-skeleton-name',
                                    ),
                                    widthFactor: 0.45,
                                    child: SkeletonBone.text(
                                      style: typography.titleLarge.copyWith(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  FractionallySizedBox(
                                    widthFactor: 0.3,
                                    child: SkeletonBone.text(
                                      style: typography.bodyMedium,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (statsInRow) statBones,
                            // The share button's slot sets the row's
                            // minimum height, as in the real header.
                            const SizedBox.square(
                              dimension: ParfaitSpacing.touchMin,
                            ),
                          ],
                        ),
                      ),
                      if (!statsInRow)
                        Padding(
                          padding: const EdgeInsetsDirectional.fromSTEB(
                            ParfaitSpacing.lg,
                            ParfaitSpacing.xs,
                            ParfaitSpacing.lg,
                            0,
                          ),
                          child: statBones,
                        ),
                      const SizedBox(height: ParfaitSpacing.sm),
                      // The tab strip's slot: the band stays empty — fake tab
                      // captions would read as content, not placeholder.
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.surfaces.pageGallery,
                          border: Border(bottom: BorderSide(color: hairline)),
                        ),
                        child: SizedBox(
                          key: const ValueKey('profile-skeleton-tabs'),
                          height: profileTabBarHeight(
                            context,
                            base: _toolbarHeight,
                          ),
                        ),
                      ),
                      // Unbounded here, so the grid paints three cards per
                      // column; the viewport clips whatever does not fit.
                      IllustGridSkeleton(
                        label: context.l10n.profileLoading,
                        padding: gridPadding,
                      ),
                    ],
                  ),
                  // Avatar centred on the banner's bottom edge, as in the
                  // real header.
                  if (!short)
                    PositionedDirectional(
                      start: ParfaitSpacing.lg,
                      top: bannerHeight - avatarRadius,
                      child: avatar,
                    ),
                ],
              ),
            ),
          ),
        ),
        if (canPop && !suppressDesktopBack)
          PositionedDirectional(
            top: topInset + ParfaitSpacing.xs,
            start: ParfaitSpacing.sm,
            child: const ParfaitBackButton(),
          ),
      ],
    );
  }
}
