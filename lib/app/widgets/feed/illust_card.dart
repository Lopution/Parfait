import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/entity/illust_entity.dart';
import '../../format/app_format.dart';
import '../../format/content_locale.dart';
import '../../../core/mute/mute_predicate.dart';
import '../../../core/mute/mute_store.dart';
import '../../../core/settings/app_settings.dart';
import '../../../core/settings/settings_controller.dart';
import '../../../l10n/context.dart';
import '../../layout/input_modality.dart';
import '../../ui/theme/parfait_theme_data.dart';
import '../../ui/tokens/parfait_shape.dart';
import '../../ui/tokens/parfait_spacing.dart';
import '../../motion/hero_transition.dart';
import '../../motion/motion_tokens.dart';
import '../smooth_wheel_scroll.dart';
import '../../navigation/route_facade.dart';
import '../../pixiv_image.dart';
import '../../image_tier_cache.dart';
import '../../widgets/bookmark_switch_button.dart';
import '../card_actions/card_action_sheet.dart';
import '../display_actions.dart';
import '../entity_row.dart';
import '../middle_click_region.dart';
import '../../window/desktop_workspace_tabs.dart';
import 'desktop_inspector_scope.dart';
import 'feed_grid.dart' show FeedItemExtent;
import 'illust_pager_source.dart';
import 'feed_selection.dart';
import 'feed_text_warmup.dart';
import 'illust_card_layout.dart';
import 'muted_cover.dart';
import '../../haptics/app_haptics.dart';
import '../../icons/app_icons.dart';
import '../../icons/ui_icons.dart';

/// Illust preview card replicating beta56 IllustPreviewer semantics:
/// R-18 top-left, ugoira gif bottom-left, page count top-right, AI
/// bottom-right, title (14 bold) + user name (12) beneath the image.
class IllustCard extends StatefulWidget {
  /// The default key follows the work id so a feed refresh keeps each
  /// element attached to its own work instead of recycling the slot for a
  /// different one — the image widget then sees a slot hand-off only when
  /// the element genuinely changed works. The scope disambiguates the same
  /// work appearing in two feeds at once (e.g. ranking + search copies).
  IllustCard({
    Key? key,
    required this.entity,
    this.heroScope = 'feed',
    this.rank,
    this.meta,
    this.onLongPress,
  }) : super(key: key ?? ValueKey('illust-$heroScope-${entity.id}'));

  /// Left indent of the title/author block under the card image. The
  /// skeleton's text bones use the same value.
  static const textIndent = ParfaitSpacing.md;

  final IllustEntity entity;
  final String heroScope;

  /// Ranking position (ranking lists), a column before the title and
  /// author ([EntityRankLabel]), read as "No. n, title".
  final int? rank;

  /// Optional meta line under the author (the history page's date row).
  /// Rendered as the caller hands it over — typically [EntityMetaText].
  final Widget? meta;

  /// Long-press override; defaults to the shared card action sheet.
  /// Management pages (history selection mode) supply their own so the
  /// gesture enters selection instead of opening actions.
  final VoidCallback? onLongPress;

  /// The title and author lines exactly as a card for [entity] lays them
  /// out under [context], for [FeedTextWarmup].
  static List<WarmText> warmTexts(BuildContext context, IllustEntity entity) =>
      [
        warmLine(context, entity.title, _titleStyle(context)),
        warmLine(context, entity.user.name, _authorStyle(context)),
      ];

  static final Expando<TextStyle> _titleStyleCache = Expando<TextStyle>();

  static TextStyle _titleStyle(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    return _titleStyleCache[theme] ??= theme.typography.labelLarge.copyWith(
      fontWeight: FontWeight.bold,
    );
  }

  static TextStyle _authorStyle(BuildContext context) =>
      ParfaitTheme.of(context).typography.bodySmall;

  @override
  State<IllustCard> createState() => _IllustCardState();
}

/// Hands the same body back while a parent rebuild passes the same inputs.
/// A feed grid rebuilds every built card on each feed state change (a
/// load-more phase flip, an appended page); the unchanged body instance
/// lets the element skip the whole card subtree. The body still rebuilds
/// on its own provider and inherited dependencies.
///
/// Inside a feed grid the card is an [IllustPagerAnchor] of the grid's
/// pager.
class _IllustCardState extends State<IllustCard> {
  final _pressWarmup = _PressWarmup();
  late Widget _shown = _wrap();

  Widget _wrap() => IllustPagerAnchor(
    illustId: widget.entity.id,
    child: _IllustCardBody(widget, _pressWarmup),
  );

  @override
  void dispose() {
    _pressWarmup.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(IllustCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.entity, oldWidget.entity) ||
        widget.heroScope != oldWidget.heroScope ||
        widget.rank != oldWidget.rank ||
        !identical(widget.meta, oldWidget.meta) ||
        !identical(widget.onLongPress, oldWidget.onLongPress)) {
      _shown = _wrap();
    }
  }

  @override
  Widget build(BuildContext context) => _shown;
}

/// Lays the detail page's text out between frames while a finger rests
/// on the card ([illustDetailWarmTexts]), so the frame that pushes the
/// page finds it shaped. A press that turns into a scroll or a long press
/// drops what is left, and so does the push: the page lays it out then.
class _PressWarmup {
  FeedTextWarmup? _warmup;

  void start(BuildContext context, IllustEntity entity) {
    (_warmup ??= FeedTextWarmup())
      ..clear()
      ..add(
        illustDetailWarmTexts(context, entity),
        item: 0,
        textScaler: MediaQuery.textScalerOf(context),
        textDirection: Directionality.of(context),
      );
  }

  void stop() => _warmup?.clear();

  void dispose() => _warmup?.dispose();
}

class _IllustCardBody extends ConsumerWidget {
  const _IllustCardBody(this.card, this.pressWarmup);

  final IllustCard card;
  final _PressWarmup pressWarmup;

  IllustEntity get entity => card.entity;
  String get heroScope => card.heroScope;
  int? get rank => card.rank;
  Widget? get meta => card.meta;
  VoidCallback? get onLongPress => card.onLongPress;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      SelectionContainer.disabled(child: _buildColumn(context, ref));

  Widget _buildColumn(BuildContext context, WidgetRef ref) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildPreview(context, ref),
        const SizedBox(height: ParfaitSpacing.xs),
        _buildTitle(context),
      ],
    );
  }

  Widget _buildPreview(BuildContext context, WidgetRef ref) {
    // The grid publishes the resolved column width — reading it skips the
    // per-card LayoutBuilder entirely. The fallback keeps direct (non-grid)
    // usages working.
    final inheritedWidth = FeedItemExtent.maybeOf(context);
    if (inheritedWidth != null) {
      return _buildPreviewWithWidth(context, ref, inheritedWidth);
    }
    return LayoutBuilder(
      builder: (context, constraints) =>
          _buildPreviewWithWidth(context, ref, constraints.maxWidth),
    );
  }

  Widget _buildPreviewWithWidth(
    BuildContext context,
    WidgetRef ref,
    double cardWidth,
  ) {
    final cardDecodeWidth = PixivImage.feedDecodeWidthOf(context, cardWidth);
    // Beta56 IllustPreviewer semantics: the preview height follows the
    // original aspect ratio up to 1:2. Taller works crop to the top of
    // `large` or switch to the square thumbnail (illustCardPreview).
    final quality = ref.watch(previewQualityProvider);
    final preview = illustCardPreview(
      entity,
      quality: quality,
      cardPhysicalWidth: cardDecodeWidth,
    );
    final heroTag = illustHeroTag(heroScope, entity.id);
    // An author's square thumbnail is a different image from the detail
    // page's: that card opens without a Hero and hands the detail no first
    // frame. pixiv's own is the top of the detail image, but an ugoira's
    // cover lays out no such top square.
    final hasHero = switch (preview.crop) {
      IllustCardCrop.none || IllustCardCrop.top => true,
      IllustCardCrop.topSquare => !entity.isUgoira,
      IllustCardCrop.square => false,
    };
    // Mute presentation (default blur mode): a hit renders the blurred
    // cover and the first tap reveals in place instead of opening the
    // detail. Hide mode never reaches here — the feed filter already
    // removed the id. Reveal is session-local and never edits the store.
    final mutedHit = ref.watch(
      effectiveMutesProvider.select((s) => muteHitFor(entity, s)),
    );
    final revealed =
        mutedHit != null &&
        ref.watch(
          revealedMuteIdsProvider.select((ids) => ids.contains(entity.id)),
        );
    final muted = mutedHit != null && !revealed;
    // The page of a top-square card shows the whole work at the feed's tier
    // under the square while its page image loads (TRANS-23).
    final standInUrl = preview.crop == IllustCardCrop.topSquare && hasHero
        ? entity.previewUrl(quality)
        : null;
    void openDetail({bool preload = true}) {
      pressWarmup.stop();
      if (preload) {
        _preloadTransitionImages(
          context,
          ref,
          preview,
          cardDecodeWidth,
          standInUrl: standInUrl,
        );
      }
      unawaited(
        openIllust(
          context,
          entity.id,
          initialEntity: entity,
          heroScope: heroScope,
          heroImageUrl: hasHero ? preview.url : null,
          heroImageDecodeWidth: hasHero ? cardDecodeWidth : null,
          pagerSource: IllustPagerScope.maybeOf(context),
        ),
      );
    }

    final inspector = DesktopInspectorScope.watchOf(context);
    final heightRatioOverride = FeedItemExtent.maybeHeightRatioOf(context);
    final previewHeight =
        cardWidth * (heightRatioOverride ?? preview.heightRatio);
    final image = _buildImage(
      preview,
      heroTag,
      cardWidth,
      cardDecodeWidth,
      muted: muted,
      hasHero: hasHero,
      cropped: heightRatioOverride != null,
    );
    void reveal() =>
        ref.read(revealedMuteIdsProvider.notifier).reveal(entity.id);

    final longPress =
        onLongPress ??
        () {
          AppHaptics.longPress();
          unawaited(showCardActionSheet(context, entity));
        };
    // The card's secondary click: on a PC the same actions open beside the
    // pointer (R11); elsewhere (a pen's right-click on a touch screen) the
    // long-press presentation runs as before. A caller's own long press
    // (history's selection entry) stays the card's one entry here too, so
    // the right-click does not fall through to the card actions.
    void secondaryTap(TapUpDetails details) {
      final own = onLongPress;
      if (own == null) {
        unawaited(
          showCardActionsMenu(
            context,
            entity,
            details.globalPosition,
            kind: details.kind,
          ),
        );
        return;
      }
      unawaited(
        showDisplayActions(
          context,
          position: details.globalPosition,
          kind: details.kind,
          onLongPress: own,
          actions: [
            DisplayAction(
              icon: UiIcons.checklist,
              label: context.l10n.manage,
              onSelected: own,
            ),
          ],
        ),
      );
    }

    final isPointer = isPointerInput(context);

    void primaryTap([bool preload = true]) {
      final selection = FeedSelectionScope.maybeOf(context);
      if (selection != null &&
          selection.handleCardPrimaryTap(
            entity.id,
            ParfaitTheme.of(context).platform,
          )) {
        return;
      }
      if (muted) {
        reveal();
      } else if (inspector != null) {
        pressWarmup.stop();
        if (preload) {
          _preloadTransitionImages(
            context,
            ref,
            preview,
            cardDecodeWidth,
            standInUrl: standInUrl,
          );
        }
        inspector.onInspect(
          DesktopInspectorTarget(
            entity: entity,
            heroScope: heroScope,
            heroImageUrl: hasHero ? preview.url : null,
            heroImageDecodeWidth: hasHero ? cardDecodeWidth : null,
            pagerSource: IllustPagerScope.maybeOf(context),
          ),
        );
      } else {
        openDetail(preload: preload);
      }
    }

    Widget card = Semantics(
      container: true,
      button: true,
      image: true,
      // The one stop for the work: the title and author lines under the
      // image are left out of semantics, so the label carries them (and
      // the rank) instead of a screen reader reading them twice.
      label: muted
          ? context.l10n.labelValue(
              context.l10n.mutedContent,
              '${entity.title}, ${entity.user.name}',
            )
          : [
              if (rank case final rank?) context.l10n.rankLabel(rank),
              entity.title,
              entity.user.name,
              if (entity.isR18) 'R-18',
              if (entity.isUgoira) context.l10n.badgeUgoira,
              if (entity.pageCount > 1)
                context.l10n.illustPagesTotal(entity.pageCount),
              if (entity.isAi) context.l10n.badgeAi,
            ].join(', '),
      onTap: primaryTap,
      onLongPress: longPress,
      child: GestureDetector(
        excludeFromSemantics: true,
        onTapDown: muted
            ? null
            : (_) {
                _preloadTransitionImages(
                  context,
                  ref,
                  preview,
                  cardDecodeWidth,
                  standInUrl: standInUrl,
                );
                pressWarmup.start(context, entity);
              },
        onTapCancel: muted ? null : pressWarmup.stop,
        onTap: () => primaryTap(false),
        onLongPress: isPointer ? null : longPress,
        onSecondaryTapUp: secondaryTap,
        child: _previewSurface(
          context,
          image,
          isPointer: isPointer,
          mutedLabel: muted ? mutedHit.label : null,
          size: Size(cardWidth, previewHeight),
          inspector: inspector,
        ),
      ),
    );
    final tabs =
        muted || (FeedSelectionScope.maybeOf(context)?.hasSelection ?? false)
        ? null
        : DesktopWorkspaceTabsScope.maybeOf(context, listen: false);
    if (tabs != null) {
      card = MiddleClickRegion(
        onMiddleClick: () =>
            tabs.openTargetInBackground(IllustTabTarget(entity)),
        child: card,
      );
    }

    return isPointer
        ? _CardFocus(onActivate: primaryTap, onMenu: longPress, child: card)
        : card;
  }

  Widget _buildImage(
    IllustCardPreview preview,
    String heroTag,
    double width,
    int decodeWidth, {
    required bool muted,
    required bool hasHero,
    bool cropped = false,
  }) {
    final tier = preview.tier;
    final framed = IllustHeroCardFrame(
      cropAspect:
          cropped ||
              preview.crop == IllustCardCrop.top ||
              preview.crop == IllustCardCrop.topSquare
          ? entity.pageAspectRatioAt(0)
          : null,
      topSquare: !cropped && preview.crop == IllustCardCrop.topSquare,
      child: PixivImage.feed(
        preview.url,
        layoutWidth: width,
        width: width,
        decodeWidth: decodeWidth,
        fit: BoxFit.cover,
        alignment: cropped || preview.crop == IllustCardCrop.top
            ? Alignment.topCenter
            : Alignment.center,
        transitionKey: heroTag,
        // Record the painted tier but never upgrade it: the feed always
        // renders its configured preview tier — an upgraded file would
        // decode to the same output size and only cost extra file reads.
        // The square crop is no tier and records nothing.
        tierKey: tier == null ? null : entity.imageTierKeyAt(0),
        tier: tier,
        tierUpgrade: false,
        blur: muted ? MutedCover.blurSigma : null,
      ),
    );
    // A muted cover never flies: a tap reveals it in place.
    if (muted || !hasHero) return framed;
    // Only the image participates in the detail Hero flight. Badges belong to
    // the feed viewport; when the whole Stack was the Hero, the page-count
    // badge was scaled and left as a large ghost during pop.
    //
    // The card frame (rounded clip) sits INSIDE the Hero child (R7 Ugoira):
    // Hero flight renders the raw child, so a clip outside the Hero only
    // applied after the flight finished — the image snapped from square to
    // rounded on pop.
    return Hero(
      tag: heroTag,
      curve: MotionTokens.spatialCurve,
      createRectTween: illustHeroRectTween,
      flightShuttleBuilder: illustHeroFlightShuttleBuilder,
      transitionOnUserGestures: true,
      child: framed,
    );
  }

  Widget _previewSurface(
    BuildContext context,
    Widget image, {
    required bool isPointer,
    required String? mutedLabel,
    required Size size,
    required DesktopInspectorScope? inspector,
  }) {
    final Widget inner;
    if (mutedLabel != null) {
      inner = MutedCover(reasonLabel: mutedLabel, child: image);
    } else {
      final badges = _buildBadges(context);
      inner = badges.isEmpty && inspector == null
          ? image
          : Stack(
              fit: StackFit.expand,
              children: [
                image,
                if (badges.isNotEmpty)
                  ExcludeSemantics(
                    child: HeroChrome(
                      child: Stack(fit: StackFit.expand, children: badges),
                    ),
                  ),
                if (inspector != null)
                  ValueListenableBuilder<int?>(
                    valueListenable: inspector.selectedId,
                    builder: (context, selectedId, _) => selectedId != entity.id
                        ? const SizedBox.shrink()
                        : Positioned.fill(
                            child: IgnorePointer(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: ParfaitShape.artwork,
                                  border: Border.all(
                                    color: ParfaitTheme.colorsOf(
                                      context,
                                    ).accentGraphic,
                                    width: 2,
                                  ),
                                ),
                              ),
                            ),
                          ),
                  ),
              ],
            );
    }
    final box = SizedBox(width: size.width, height: size.height, child: inner);
    return isPointer ? _HoverLayer(muted: mutedLabel != null, child: box) : box;
  }

  List<Widget> _buildBadges(BuildContext context) {
    final l10n = context.l10n;
    // Check both feed multi-select and enclosing SelectableTile corner scopes.
    final watchesCorner =
        (FeedSelectionScope.maybeOf(context)?.enabled ?? false) ||
        context.getInheritedWidgetOfExactType<FeedSelectionCornerScope>() !=
            null;
    return [
      if (entity.isR18)
        watchesCorner
            ? Builder(
                builder: (context) {
                  final occupied = FeedSelectionCornerScope.topStartOccupiedOf(
                    context,
                  );
                  final (d, c) = MotionTokens.springCurve(
                    context,
                    MotionSpring.spatialFast,
                  );
                  return AnimatedPositionedDirectional(
                    start: occupied ? 38 : 7,
                    top: 7,
                    duration: d,
                    curve: c,
                    child: const EntityBadge(label: 'R-18'),
                  );
                },
              )
            : const PositionedDirectional(
                start: 7,
                top: 7,
                child: EntityBadge(label: 'R-18'),
              ),
      if (entity.isUgoira)
        PositionedDirectional(
          start: 7,
          bottom: 7,
          child: EntityBadge(
            icon: AppIcons.ugoira,
            semanticsLabel: l10n.badgeUgoira,
          ),
        ),
      if (entity.pageCount > 1)
        PositionedDirectional(
          end: 7,
          top: 7,
          child: EntityBadge(
            icon: AppIcons.multiPage,
            label: AppFormat.count(context, entity.pageCount),
            semanticsLabel: l10n.illustPagesTotal(entity.pageCount),
          ),
        ),
      if (entity.isAi)
        PositionedDirectional(
          end: 7,
          bottom: 7,
          child: EntityBadge(label: 'AI', semanticsLabel: l10n.badgeAi),
        ),
    ];
  }

  bool _stacksRankAboveTitle(BuildContext context, int rank, double width) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final minInlineWidth = rank <= 3 ? 164 + 44 * scale : 140 + 28 * scale;
    return width < minInlineWidth;
  }

  Widget _buildTitle(BuildContext context) {
    // Clean metadata row below the artwork: 12px indent, title/author stack,
    // bookmark heart on the right so the image itself stays completely unoccluded.
    final heart = BookmarkSwitchButton(
      illustId: entity.id,
      title: entity.title,
    );
    final textLines = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          entity.title,
          locale: contentLocale(context, entity.title),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: IllustCard._titleStyle(context),
        ),
        Text(
          entity.user.name,
          locale: contentLocale(context, entity.user.name),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: IllustCard._authorStyle(context),
        ),
      ],
    );
    Widget inline(Widget block) => Row(
      children: [
        const SizedBox(width: IllustCard.textIndent),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Read through the image's label (H2).
              ExcludeSemantics(child: block),
              ?meta,
            ],
          ),
        ),
        heart,
      ],
    );
    final rank = this.rank;
    if (rank == null) return inline(textLines);
    final inlineRanked = inline(
      Row(
        children: [
          EntityRankLabel(rank),
          const SizedBox(width: ParfaitSpacing.sm),
          Expanded(child: textLines),
        ],
      ),
    );
    Widget forWidth(double width) {
      if (!_stacksRankAboveTitle(context, rank, width)) return inlineRanked;
      // Narrow ranked cards stack rank + full 48dp heart above full-width text.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const SizedBox(width: IllustCard.textIndent),
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: ExcludeSemantics(child: EntityRankLabel(rank)),
                ),
              ),
              heart,
            ],
          ),
          Padding(
            padding: const EdgeInsetsDirectional.only(
              start: IllustCard.textIndent,
              end: ParfaitSpacing.xs,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ExcludeSemantics(child: textLines),
                ?meta,
              ],
            ),
          ),
        ],
      );
    }

    final inheritedWidth = FeedItemExtent.maybeOf(context);
    if (inheritedWidth != null) return forWidth(inheritedWidth);
    return LayoutBuilder(
      builder: (context, constraints) => forWidth(constraints.maxWidth),
    );
  }

  void _preloadTransitionImages(
    BuildContext context,
    WidgetRef ref,
    IllustCardPreview preview,
    int decodeWidth, {
    required String? standInUrl,
  }) {
    final previewUrl = preview.url;
    final previewTier = preview.tier;
    // Warm the exact decoded entry the feed card displays AND the detail
    // hero phase reuses (same ResizeImage width): the whole feed -> detail
    // hand-off then hits an already-decoded frame.
    unawaited(
      PixivImage.preload(
        context,
        previewUrl,
        tierKey: previewTier == null ? null : entity.imageTierKeyAt(0),
        tier: previewTier,
        memCacheWidth: decodeWidth,
      ),
    );
    final avatarUrl = entity.user.profileImageUrl;
    if (avatarUrl != null) {
      unawaited(
        PixivImage.preload(
          context,
          avatarUrl,
          memCacheWidth: PixivImage.decodeWidthOf(context, 48, listen: false),
        ),
      );
    }
    // Warm the detail-tier page-0 image too: the detail page swaps off the
    // preview URL as soon as its payload lands, and without this the bigger
    // variant still starts from zero on open. Original stays lazy — a
    // cancelled tap must not burn a multi-MB fetch on a background lane.
    // The user is waiting for this one, so it must not queue behind feed
    // prefetch. It decodes at the page's width, as the copy below does:
    // the page then paints these entries.
    final detailQuality = ref.read(detailQualityProvider);
    final detailUrl = entity.detailUrlAt(0, detailQuality);
    if (detailQuality != DetailQuality.original && detailUrl != previewUrl) {
      unawaited(
        PixivImage.preload(
          context,
          detailUrl,
          tierKey: entity.imageTierKeyAt(0),
          tier: detailQuality.tier,
          memCacheWidth: PixivImage.screenDecodeWidthOf(context, listen: false),
          priority: ImageFetchPriority.foreground,
        ),
      );
    }
    // The copy the flight carries under the square; the page image covers
    // it when it is that file.
    if (standInUrl != null && standInUrl != detailUrl) {
      unawaited(
        PixivImage.preload(
          context,
          standInUrl,
          memCacheWidth: PixivImage.screenDecodeWidthOf(context, listen: false),
          priority: ImageFetchPriority.foreground,
        ),
      );
    }
  }
}

/// The M3 hover state layer over the preview, subtle border highlight, and
/// link cursor: with a mouse the card otherwise gave no sign it opens. Touch
/// never hovers, so on a phone this is an empty decoration and the card body
/// never rebuilds for it.
class _HoverLayer extends StatefulWidget {
  const _HoverLayer({required this.muted, required this.child});

  final bool muted;
  final Widget child;

  @override
  State<_HoverLayer> createState() => _HoverLayerState();
}

class _HoverLayerState extends State<_HoverLayer> {
  var _hovered = false;

  void _setHovered(bool hovered) {
    if (_hovered != hovered) setState(() => _hovered = hovered);
  }

  @override
  Widget build(BuildContext context) {
    BoxDecoration decoration = const BoxDecoration();
    if (_hovered && !widget.muted) {
      final theme = ParfaitTheme.of(context);
      final hoverBorder = theme.isDark
          ? const Color(0xFFFFFFFF).withValues(alpha: 0.30)
          : theme.colors.textPrimary.withValues(alpha: 0.24);
      decoration = BoxDecoration(
        border: Border.all(color: hoverBorder, width: 1.5),
        borderRadius: ParfaitShape.artwork,
      );
    }
    return ScrollAwareHoverRegion(
      cursor: SystemMouseCursors.click,
      onHover: _setHovered,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: decoration,
        child: widget.child,
      ),
    );
  }
}

/// A card's keyboard stop: Tab and the arrow keys reach it, Enter opens the
/// work, and the menu key (or Shift+F10) runs its long press — the same
/// actions a mouse and a finger get (PAGE-18). The focus ring is drawn over
/// the preview in the theme's primary colour, the way a button's focus
/// state reads.
class _CardFocus extends StatefulWidget {
  const _CardFocus({
    required this.onActivate,
    required this.onMenu,
    required this.child,
  });

  final VoidCallback onActivate;
  final VoidCallback onMenu;
  final Widget child;

  @override
  State<_CardFocus> createState() => _CardFocusState();
}

class _CardFocusState extends State<_CardFocus> {
  var _focused = false;
  late final Map<Type, Action<Intent>> _actions = <Type, Action<Intent>>{
    ActivateIntent: CallbackAction<ActivateIntent>(
      onInvoke: (_) {
        widget.onActivate();
        return null;
      },
    ),
    _CardMenuIntent: CallbackAction<_CardMenuIntent>(
      onInvoke: (_) {
        widget.onMenu();
        return null;
      },
    ),
  };

  @override
  Widget build(BuildContext context) {
    return FocusableActionDetector(
      onShowFocusHighlight: (show) => setState(() => _focused = show),
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.contextMenu): _CardMenuIntent(),
        SingleActivator(LogicalKeyboardKey.f10, shift: true): _CardMenuIntent(),
      },
      actions: _actions,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: _focused
            ? BoxDecoration(
                border: Border.all(
                  color: ParfaitTheme.colorsOf(context).focusRing,
                  width: 2,
                ),
                borderRadius: ParfaitShape.artwork,
              )
            : const BoxDecoration(),
        child: widget.child,
      ),
    );
  }
}

/// The keyboard's menu key and Shift+F10: the card's long press.
class _CardMenuIntent extends Intent {
  const _CardMenuIntent();
}
