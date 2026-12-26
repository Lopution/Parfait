import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/entity/illust_entity.dart';
import '../../core/entity/illust_store.dart';
import '../../core/mute/mute_predicate.dart';
import '../../core/mute/mute_store.dart';
import '../../core/settings/local_block_filter.dart';
import '../../core/settings/settings_controller.dart';
import '../../core/user/user_entity.dart';
import '../../core/user/user_repository.dart';
import '../../core/user/user_store.dart';
import '../motion/hero_transition.dart';
import '../motion/motion_tokens.dart';
import '../motion/press_scale.dart';
import '../navigation/route_facade.dart';
import '../pixiv_image.dart';
import '../ui/primitives/parfait_surface.dart';
import '../ui/primitives/parfait_tappable.dart';
import '../ui/theme/parfait_theme_data.dart';
import '../ui/theme/surface_scope.dart';
import '../ui/tokens/parfait_shape.dart';
import '../ui/tokens/parfait_spacing.dart';
import '../window/desktop_workspace_tabs.dart';
import 'author_summary.dart';
import 'feed/illust_card_layout.dart';
import 'follow_switch_button.dart';
import 'middle_click_region.dart';

/// A user and their recent works: who they are, a follow switch, and up to
/// three of their works (recommended users, artist search results). The
/// thumbnails sit outside the user row's ink so every tap lands on exactly
/// one target.
class UserPreviewRow extends ConsumerWidget {
  const UserPreviewRow({super.key, required this.entity});

  final UserEntity entity;

  /// The "@account" line, or null without an account.
  static String? handleOf(UserEntity user) =>
      user.account.isEmpty ? null : '@${user.account}';

  /// Preview works that may be shown: local R-18/AI blocks and mute hits
  /// are skipped outright — a blurred square this small says nothing.
  List<IllustEntity> _visiblePreviews(WidgetRef ref) {
    final ids = ref.watch(
      userPreviewIdsProvider.select((previews) => previews[entity.id]),
    );
    if (ids == null || ids.isEmpty) return const [];
    final blockFlags = ref.watch(
      settingsProvider.select(
        (async) => (
          r18: async.value?.enableLocalBlockR18 ?? false,
          ai: async.value?.enableLocalBlockAI ?? false,
        ),
      ),
    );
    final mutes = ref.watch(effectiveMutesProvider);
    return [
      for (final illust in ref.watch(illustStoreProvider).getAll(ids))
        if (!isLocallyBlocked(
              illust,
              blockR18: blockFlags.r18,
              blockAI: blockFlags.ai,
            ) &&
            muteHitFor(illust, mutes) == null)
          illust,
    ];
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final previews = _visiblePreviews(ref);
    final colors = ParfaitTheme.colorsOf(context);
    final surface = SurfaceScope.resolveSurface(
      context,
      level: SurfaceLevel.group,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: ParfaitSpacing.md,
        vertical: ParfaitSpacing.sm,
      ),
      child: ParfaitSurface(
        color: surface,
        borderRadius: ParfaitShape.card,
        clipContent: true,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final innerWidth = constraints
                .deflate(ParfaitSpacing.allMd)
                .maxWidth;
            final tileWidth =
                (innerWidth -
                    ParfaitSpacing.xs * (UserRelationPage.previewLimit - 1)) /
                UserRelationPage.previewLimit;
            final decodeWidth = previews.isEmpty
                ? 0
                : PixivImage.feedDecodeWidthOf(context, tileWidth);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  container: true,
                  button: true,
                  child: MiddleClickRegion(
                    onMiddleClick: () =>
                        DesktopWorkspaceTabsScope.maybeOf(
                          context,
                          listen: false,
                        )?.openTargetInBackground(
                          UserTabTarget(userId: entity.id, name: entity.name),
                        ),
                    child: ParfaitTappable(
                      onTap: () => openUser(context, entity.id),
                      semanticButton: false,
                      borderRadius: BorderRadius.zero,
                      hoverColor: colors.hoverOverlay,
                      highlightColor: colors.pressOverlay,
                      focusRingColor: colors.focusRing,
                      child: Padding(
                        padding: ParfaitSpacing.allMd,
                        child: Row(
                          children: [
                            Expanded(
                              child: AuthorSummary(
                                name: entity.name,
                                account: handleOf(entity),
                                imageUrl: entity.profileImageUrl,
                                avatarRadius: 24,
                              ),
                            ),
                            const SizedBox(width: ParfaitSpacing.sm),
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: innerWidth * 0.5,
                              ),
                              child: FollowSwitchButton(
                                userId: entity.id,
                                userName: entity.name,
                                userAccount: entity.account,
                                compact: true,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                if (previews.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      ParfaitSpacing.md,
                      0,
                      ParfaitSpacing.md,
                      ParfaitSpacing.md,
                    ),
                    child: Row(
                      children: [
                        for (
                          var i = 0;
                          i < UserRelationPage.previewLimit;
                          i++
                        ) ...[
                          if (i > 0) const SizedBox(width: ParfaitSpacing.xs),
                          Expanded(
                            child: i < previews.length
                                ? _UserPreviewThumbnail(
                                    entity: previews[i],
                                    tileWidth: tileWidth,
                                    decodeWidth: decodeWidth,
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _UserPreviewThumbnail extends StatelessWidget {
  const _UserPreviewThumbnail({
    required this.entity,
    required this.tileWidth,
    required this.decodeWidth,
  });

  final IllustEntity entity;
  final double tileWidth;
  final int decodeWidth;

  @override
  Widget build(BuildContext context) {
    final url = entity.imageUrls.squareMedium;
    final hasHero = !entity.isUgoira && isTopSquareThumbnail(url);
    final heroScope = 'user-preview-${entity.user.id}';
    final heroTag = illustHeroTag(heroScope, entity.id);
    Widget image = PixivImage.feed(
      url,
      layoutWidth: tileWidth,
      decodeWidth: decodeWidth,
      transitionKey: hasHero ? heroTag : null,
    );
    if (hasHero) {
      image = Hero(
        tag: heroTag,
        curve: MotionTokens.spatialCurve,
        createRectTween: illustHeroRectTween,
        flightShuttleBuilder: illustHeroFlightShuttleBuilder,
        child: IllustHeroCardFrame(
          cropAspect: entity.pageAspectRatioAt(0),
          topSquare: true,
          borderRadius: ParfaitShape.chip,
          child: image,
        ),
      );
    } else {
      image = ClipRSuperellipse(borderRadius: ParfaitShape.chip, child: image);
    }
    final colors = ParfaitTheme.colorsOf(context);
    return PressScale(
      child: Semantics(
        container: true,
        button: true,
        label: entity.title,
        child: AspectRatio(
          aspectRatio: 1,
          child: Stack(
            fit: StackFit.expand,
            children: [
              image,
              MiddleClickRegion(
                onMiddleClick: () => DesktopWorkspaceTabsScope.maybeOf(
                  context,
                  listen: false,
                )?.openTargetInBackground(IllustTabTarget(entity)),
                child: ParfaitTappable(
                  semanticButton: false,
                  borderRadius: ParfaitShape.chip,
                  hoverColor: colors.hoverOverlay,
                  highlightColor: const Color(0x00000000),
                  focusRingColor: colors.focusRing,
                  onTap: () {
                    unawaited(
                      openIllust(
                        context,
                        entity.id,
                        initialEntity: entity,
                        heroScope: heroScope,
                        heroImageUrl: hasHero ? url : null,
                        heroImageDecodeWidth: hasHero ? decodeWidth : null,
                      ),
                    );
                  },
                  child: const SizedBox.expand(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
