import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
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
import '../../ui/ui.dart';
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
import 'feed_grid.dart' show FeedCardEnv, FeedItemExtent;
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

  static List<WarmText> warmTexts(BuildContext context, IllustEntity entity) =>
      [
        warmLine(context, entity.title, _titleStyle(context)),
        warmLine(context, entity.user.name, _authorStyle(context)),
      ];

  static TextStyle _titleStyle(BuildContext context) =>
      ParfaitTheme.of(context).typography.labelLarge
          .copyWith(fontWeight: FontWeight.bold);

  static TextStyle _authorStyle(BuildContext context) =>
      ParfaitTheme.of(context).typography.bodySmall;

  @override
  State<IllustCard> createState() => _IllustCardState();
}

/// Hands the same body back while a parent rebuild passes the same inputs, and
/// registers directly with any enclosing [IllustPagerScope] so cards skip an
/// extra [IllustPagerAnchor] stateful wrapper per slot.
class _IllustCardState extends State<IllustCard> {
  final _pressWarmup = _PressWarmup();
  IllustPagerSource? _pagerSource;
  late Widget _body = _IllustCardBody(widget, _pressWarmup);

  void _rebuildForPager() => setState(() {});

  @override
  void initState() {
    super.initState();
    _pagerSource = IllustPagerScope.maybeOf(context)
      ?..attachCard(widget.entity.id, context, _rebuildForPager);
  }

  @override
  void dispose() {
    _pagerSource?.detachCard(widget.entity.id, context);
    _pressWarmup.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(IllustCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.entity.id != oldWidget.entity.id) {
      _pagerSource
        ?..detachCard(oldWidget.entity.id, context)
        ..attachCard(widget.entity.id, context, _rebuildForPager);
    }
    if (!identical(widget.entity, oldWidget.entity) ||
        widget.heroScope != oldWidget.heroScope ||
        widget.rank != oldWidget.rank ||
        !identical(widget.meta, oldWidget.meta) ||
        !identical(widget.onLongPress, oldWidget.onLongPress)) {
      _body = _IllustCardBody(widget, _pressWarmup);
    }
  }

  @override
  Widget build(BuildContext context) {
    final source = _pagerSource;
    return source == null
        ? _body
        : HeroMode(enabled: source.cardFlies(widget.entity.id), child: _body);
  }
}

/// Lays the detail page's text out between frames while a finger rests
/// on the card ([illustDetailWarmTexts]), so the frame that pushes the
/// page finds it shaped. A press that turns into a scroll or a long press
/// drops what is left, and so does the push: the page lays it out then.
class _PressWarmup {
  FeedTextWarmup? _warmup;

  void start(BuildContext context, IllustEntity entity) =>
      (_warmup ??= FeedTextWarmup())
        ..clear()
        ..add(
          illustDetailWarmTexts(context, entity),
          item: 0,
          textScaler: MediaQuery.textScalerOf(context),
          textDirection: Directionality.of(context),
        );

  void stop() => _warmup?.clear();
  void dispose() => _warmup?.dispose();
}

class _IllustCardBody extends StatelessWidget {
  const _IllustCardBody(this.card, this.pressWarmup);

  final IllustCard card;
  final _PressWarmup pressWarmup;

  IllustEntity get entity => card.entity;

  @override
  Widget build(BuildContext context) {
    final scope = FeedItemExtent.maybeScopeOf(context);
    final env = scope?.env;
    final gridHit = env == null ? null : muteHitFor(entity, env.mutes);
    if (env != null && gridHit == null) {
      return _buildCard(context, scope, env, env.quality, null, false);
    }
    return Consumer(
      builder: (context, ref, _) {
        final PreviewQuality quality =
            env?.quality ?? ref.watch(previewQualityProvider);
        final hit =
            gridHit ??
            ref.watch(
              effectiveMutesProvider.select((s) => muteHitFor(entity, s)),
            );
        final revealed =
            hit != null &&
            ref.watch(
              revealedMuteIdsProvider.select((ids) => ids.contains(entity.id)),
            );
        return _buildCard(context, scope, env, quality, hit, revealed);
      },
    );
  }

  Widget _buildCard(
    BuildContext context,
    FeedItemExtent? scope,
    FeedCardEnv? env,
    PreviewQuality quality,
    MuteHit? mutedHit,
    bool revealed,
  ) {
    final muted = mutedHit != null && !revealed;
    Widget body(double width) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _preview(context, scope, env, width, quality, mutedHit, muted),
        const SizedBox(height: ParfaitSpacing.xs),
        _title(context, scope, env, width),
      ],
    );
    final width = scope?.width;
    final col = width != null
        ? body(width)
        : LayoutBuilder(builder: (_, c) => body(c.maxWidth));
    final hasSelection =
        env?.hasSelectionContainer ??
        (SelectionContainer.maybeOf(context) != null);
    return hasSelection ? SelectionContainer.disabled(child: col) : col;
  }

  Widget _preview(
    BuildContext context,
    FeedItemExtent? scope,
    FeedCardEnv? env,
    double cardWidth,
    PreviewQuality quality,
    MuteHit? mutedHit,
    bool muted,
  ) {
    final decodeW =
        scope?.decodeWidth ?? PixivImage.feedDecodeWidthOf(context, cardWidth);
    final preview = illustCardPreview(
      entity,
      quality: quality,
      cardPhysicalWidth: decodeW,
    );
    final heroTag = illustHeroTag(card.heroScope, entity.id);
    final hasHero = switch (preview.crop) {
      IllustCardCrop.none || IllustCardCrop.top => true,
      IllustCardCrop.topSquare => !entity.isUgoira,
      IllustCardCrop.square => false,
    };
    final standIn = preview.crop == IllustCardCrop.topSquare && hasHero
        ? entity.previewUrl(quality)
        : null;
    final inspector = env == null
        ? DesktopInspectorScope.watchOf(context)
        : null;
    final inspectorId = env?.inspectorId ?? inspector?.selectedId;
    final onInspect = env?.onInspect ?? inspector?.onInspect;
    final ratioOverride = scope?.heightRatio;
    final image = _image(
      env,
      preview,
      heroTag,
      cardWidth,
      decodeW,
      muted: muted,
      hasHero: hasHero,
      cropped: ratioOverride != null,
    );
    final longPress =
        card.onLongPress ??
        () {
          AppHaptics.longPress();
          unawaited(showCardActionSheet(context, entity));
        };
    void secondaryTap(TapUpDetails d) => unawaited(
      card.onLongPress == null
          ? showCardActionsMenu(context, entity, d.globalPosition, kind: d.kind)
          : showDisplayActions(
              context,
              position: d.globalPosition,
              kind: d.kind,
              onLongPress: card.onLongPress!,
              actions: [
                DisplayAction(
                  icon: UiIcons.checklist,
                  label: context.l10n.manage,
                  onSelected: card.onLongPress!,
                ),
              ],
            ),
    );

    final isPointer = env?.isPointer ?? isPointerInput(context);
    final sel = env != null
        ? env.selection
        : FeedSelectionScope.maybeOf(context);
    void primaryTap([bool preload = true]) {
      if (sel != null &&
          sel.handleCardPrimaryTap(
            entity.id,
            ParfaitTheme.of(context).platform,
          )) {
        return;
      }
      if (muted) {
        ProviderScope.containerOf(
          context,
          listen: false,
        ).read(revealedMuteIdsProvider.notifier).reveal(entity.id);
        return;
      }
      pressWarmup.stop();
      if (preload) _preload(context, preview, decodeW, standIn);
      final heroUrl = hasHero ? preview.url : null;
      final heroDecodeW = hasHero ? decodeW : null;
      final pager = IllustPagerScope.maybeOf(context);
      if (onInspect != null) {
        onInspect(
          DesktopInspectorTarget(
            entity: entity,
            heroScope: card.heroScope,
            heroImageUrl: heroUrl,
            heroImageDecodeWidth: heroDecodeW,
            pagerSource: pager,
          ),
        );
      } else {
        unawaited(
          openIllust(
            context,
            entity.id,
            initialEntity: entity,
            heroScope: card.heroScope,
            heroImageUrl: heroUrl,
            heroImageDecodeWidth: heroDecodeW,
            pagerSource: pager,
          ),
        );
      }
    }

    final label = muted
        ? context.l10n.labelValue(
            context.l10n.mutedContent,
            '${entity.title}, ${entity.user.name}',
          )
        : (card.rank == null &&
              !entity.isR18 &&
              !entity.isUgoira &&
              entity.pageCount <= 1 &&
              !entity.isAi)
        ? '${entity.title}, ${entity.user.name}'
        : [
            if (card.rank case final r?) context.l10n.rankLabel(r),
            entity.title,
            entity.user.name,
            if (entity.isR18) 'R-18',
            if (entity.isUgoira) context.l10n.badgeUgoira,
            if (entity.pageCount > 1)
              context.l10n.illustPagesTotal(entity.pageCount),
            if (entity.isAi) context.l10n.badgeAi,
          ].join(', ');

    Widget surface = Semantics(
      container: true,
      button: true,
      image: true,
      label: label,
      onTap: primaryTap,
      onLongPress: longPress,
      child: GestureDetector(
        excludeFromSemantics: true,
        onTapDown: muted
            ? null
            : (_) {
                _preload(context, preview, decodeW, standIn);
                pressWarmup.start(context, entity);
              },
        onTapCancel: muted ? null : pressWarmup.stop,
        onTap: () => primaryTap(false),
        onLongPress: isPointer ? null : longPress,
        onSecondaryTapUp: secondaryTap,
        child: _surface(
          context,
          env,
          image,
          isPointer: isPointer,
          hasMuteHost: mutedHit != null,
          mutedLabel: muted ? mutedHit?.label : null,
          size: Size(
            cardWidth,
            cardWidth * (ratioOverride ?? preview.heightRatio),
          ),
          inspectorId: inspectorId,
        ),
      ),
    );
    final tabs = muted
        ? null
        : DesktopWorkspaceTabsScope.maybeOf(context, listen: false);
    if (tabs != null) {
      surface = MiddleClickRegion(
        onMiddleClick: () {
          if (sel?.hasSelection ?? false) return;
          tabs.openTargetInBackground(IllustTabTarget(entity));
        },
        child: surface,
      );
    }
    return isPointer
        ? _CardFocus(onActivate: primaryTap, onMenu: longPress, child: surface)
        : surface;
  }

  Widget _image(
    FeedCardEnv? env,
    IllustCardPreview preview,
    String heroTag,
    double width,
    int decodeW, {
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
        decodeWidth: decodeW,
        fit: BoxFit.cover,
        alignment: cropped || preview.crop == IllustCardCrop.top
            ? Alignment.topCenter
            : Alignment.center,
        placeholderColor: env?.placeholderColor,
        transitionKey: heroTag,
        tierKey: tier == null ? null : entity.imageTierKeyAt(0),
        tier: tier,
        tierUpgrade: false,
        blur: muted ? MutedCover.blurSigma : null,
        worker: env?.worker,
      ),
    );
    return muted || !hasHero
        ? framed
        : Hero(
            tag: heroTag,
            curve: MotionTokens.spatialCurve,
            createRectTween: illustHeroRectTween,
            flightShuttleBuilder: illustHeroFlightShuttleBuilder,
            transitionOnUserGestures: true,
            child: framed,
          );
  }

  Widget _surface(
    BuildContext context,
    FeedCardEnv? env,
    Widget image, {
    required bool isPointer,
    required bool hasMuteHost,
    required String? mutedLabel,
    required Size size,
    required ValueListenable<int?>? inspectorId,
  }) {
    final badges = mutedLabel == null
        ? _badges(context, env)
        : const <Widget>[];
    final revealed = badges.isEmpty && inspectorId == null
        ? image
        : Stack(
            fit: StackFit.expand,
            children: [
              image,
              if (badges.length == 1) badges.single,
              if (badges.length > 1)
                ExcludeSemantics(
                  child: HeroChrome(
                    child: Stack(fit: StackFit.expand, children: badges),
                  ),
                ),
              if (inspectorId != null)
                _InspectorSelectionBorder(
                  inspectorId: inspectorId,
                  entityId: entity.id,
                ),
            ],
          );
    final box = SizedBox.fromSize(
      size: size,
      child: hasMuteHost
          ? MutedCoverHost(
              mutedLabel: mutedLabel,
              image: image,
              child: revealed,
            )
          : revealed,
    );
    return isPointer ? _HoverLayer(muted: mutedLabel != null, child: box) : box;
  }

  List<Widget> _badges(BuildContext context, FeedCardEnv? env) {
    final active =
        (entity.isR18 ? 1 : 0) +
        (entity.isUgoira ? 1 : 0) +
        (entity.pageCount > 1 ? 1 : 0) +
        (entity.isAi ? 1 : 0);
    if (active == 0) return const <Widget>[];
    // Wrap a lone badge tightly so its fade-back OpacityLayer matches the
    // badge bounds instead of the whole card; keep one shared layer for 2+.
    Widget wrap(Widget badge) =>
        active == 1 ? ExcludeSemantics(child: HeroChrome(child: badge)) : badge;
    final l10n = context.l10n;
    final sel = env != null
        ? env.selection
        : FeedSelectionScope.maybeOf(context);
    final watchesCorner =
        (sel?.enabled ?? false) ||
        context.getInheritedWidgetOfExactType<FeedSelectionCornerScope>() !=
            null;
    final r18 = entity.isR18 ? wrap(const EntityBadge(label: 'R-18')) : null;
    return [
      if (r18 != null)
        watchesCorner
            ? Builder(
                builder: (ctx) {
                  final (d, c) = MotionTokens.springCurve(
                    ctx,
                    MotionSpring.spatialFast,
                  );
                  return AnimatedPositionedDirectional(
                    start: FeedSelectionCornerScope.topStartOccupiedOf(ctx)
                        ? 38
                        : 7,
                    top: 7,
                    duration: d,
                    curve: c,
                    child: r18,
                  );
                },
              )
            : PositionedDirectional(start: 7, top: 7, child: r18),
      if (entity.isUgoira)
        PositionedDirectional(
          start: 7,
          bottom: 7,
          child: wrap(
            EntityBadge(
              icon: AppIcons.ugoira,
              semanticsLabel: l10n.badgeUgoira,
            ),
          ),
        ),
      if (entity.pageCount > 1)
        PositionedDirectional(
          end: 7,
          top: 7,
          child: wrap(
            EntityBadge(
              icon: AppIcons.multiPage,
              label: AppFormat.count(context, entity.pageCount),
              semanticsLabel: l10n.illustPagesTotal(entity.pageCount),
            ),
          ),
        ),
      if (entity.isAi)
        PositionedDirectional(
          end: 7,
          bottom: 7,
          child: wrap(EntityBadge(label: 'AI', semanticsLabel: l10n.badgeAi)),
        ),
    ];
  }

  Widget _title(
    BuildContext context,
    FeedItemExtent? scope,
    FeedCardEnv? env,
    double width,
  ) {
    final r = card.rank;
    final metrics = scope?.extentMetrics;
    final s = r == null
        ? 0.0
        : (metrics?.textScale ?? MediaQuery.textScalerOf(context).scale(1));
    final stack = r != null && illustCardRankStacks(r, width, s);
    Widget? label = r == null ? null : EntityRankLabel(r);
    if (label != null && metrics != null) {
      final labelHeight = r! <= 3
          ? metrics.rankPodiumHeight
          : metrics.rankHeight;
      if (labelHeight > 0) {
        label = SizedBox(
          height: labelHeight,
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            widthFactor: 1.0,
            child: label,
          ),
        );
      }
    }
    Widget line(String text, TextStyle style, double? lockedHeight) {
      final child = Text(
        text,
        locale: contentLocale(context, text),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
        strutStyle: StrutStyle.fromTextStyle(style, forceStrutHeight: true),
      );
      if (lockedHeight == null) return child;
      return SizedBox(
        height: lockedHeight,
        child: Align(alignment: AlignmentDirectional.centerStart, child: child),
      );
    }

    final lines = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        line(
          entity.title,
          env?.titleStyle ?? IllustCard._titleStyle(context),
          metrics?.titleHeight,
        ),
        line(
          entity.user.name,
          env?.authorStyle ?? IllustCard._authorStyle(context),
          metrics?.authorHeight,
        ),
      ],
    );
    final excluded = ExcludeSemantics(
      child: label == null || stack
          ? lines
          : Row(
              spacing: ParfaitSpacing.sm,
              children: [
                label,
                Expanded(child: lines),
              ],
            ),
    );
    final text = card.meta == null
        ? excluded
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [excluded, card.meta!],
          );
    final top = Row(
      children: [
        const SizedBox(width: IllustCard.textIndent),
        Expanded(child: stack ? ExcludeSemantics(child: label!) : text),
        BookmarkSwitchButton(illustId: entity.id, title: entity.title),
      ],
    );
    if (!stack) return top;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        top,
        Padding(
          padding: const EdgeInsetsDirectional.only(
            start: IllustCard.textIndent,
            end: ParfaitSpacing.xs,
          ),
          child: text,
        ),
      ],
    );
  }

  void _preload(
    BuildContext context,
    IllustCardPreview preview,
    int decodeW,
    String? standIn,
  ) {
    void warm(
      String url,
      int width, {
      String? tierKey,
      IllustImageTier? tier,
      ImageFetchPriority priority = ImageFetchPriority.background,
    }) => unawaited(
      PixivImage.preload(
        context,
        url,
        tierKey: tierKey,
        tier: tier,
        memCacheWidth: width,
        priority: priority,
      ),
    );
    warm(
      preview.url,
      decodeW,
      tierKey: preview.tier == null ? null : entity.imageTierKeyAt(0),
      tier: preview.tier,
    );
    if (entity.user.profileImageUrl case final avatar?) {
      warm(avatar, PixivImage.decodeWidthOf(context, 48, listen: false));
    }
    final detailQuality = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(detailQualityProvider);
    final detailUrl = entity.detailUrlAt(0, detailQuality);
    final screenW = PixivImage.screenDecodeWidthOf(context, listen: false);
    if (detailQuality != DetailQuality.original && detailUrl != preview.url) {
      warm(
        detailUrl,
        screenW,
        tierKey: entity.imageTierKeyAt(0),
        tier: detailQuality.tier,
        priority: ImageFetchPriority.foreground,
      );
    }
    if (standIn != null && standIn != detailUrl) {
      warm(standIn, screenW, priority: ImageFetchPriority.foreground);
    }
  }
}

class _InspectorSelectionBorder extends StatefulWidget {
  const _InspectorSelectionBorder({
    required this.inspectorId,
    required this.entityId,
  });

  final ValueListenable<int?> inspectorId;
  final int entityId;

  @override
  State<_InspectorSelectionBorder> createState() =>
      _InspectorSelectionBorderState();
}

class _InspectorSelectionBorderState extends State<_InspectorSelectionBorder> {
  var _selected = false;

  void _onChanged() {
    final next = widget.inspectorId.value == widget.entityId;
    if (next != _selected && mounted) {
      setState(() => _selected = next);
    }
  }

  @override
  void initState() {
    super.initState();
    _selected = widget.inspectorId.value == widget.entityId;
    widget.inspectorId.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(_InspectorSelectionBorder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.inspectorId, widget.inspectorId)) {
      oldWidget.inspectorId.removeListener(_onChanged);
      widget.inspectorId.addListener(_onChanged);
    }
    _selected = widget.inspectorId.value == widget.entityId;
  }

  @override
  void dispose() {
    widget.inspectorId.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => !_selected
      ? const SizedBox.shrink()
      : Positioned.fill(
          child: IgnorePointer(
            child: _artworkBorder(
              const SizedBox.expand(),
              color: ParfaitTheme.colorsOf(context).accentGraphic,
            ),
          ),
        );
}

Widget _artworkBorder(Widget child, {Color? color, double width = 2}) =>
    DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: color == null
          ? const BoxDecoration()
          : BoxDecoration(
              border: Border.all(color: color, width: width),
              borderRadius: ParfaitShape.artwork,
            ),
      child: child,
    );

class _HoverLayer extends StatefulWidget {
  const _HoverLayer({required this.muted, required this.child});
  final bool muted;
  final Widget child;
  @override
  State<_HoverLayer> createState() => _HoverLayerState();
}

class _HoverLayerState extends State<_HoverLayer> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    final border = _hovered && !widget.muted
        ? (ParfaitTheme.of(context).isDark
              ? const Color(0x4DFFFFFF)
              : ParfaitTheme.colorsOf(context).textPrimary
                    .withValues(alpha: 0.24))
        : null;
    return ScrollAwareHoverRegion(
      cursor: SystemMouseCursors.click,
      onHover: (h) {
        if (_hovered != h) setState(() => _hovered = h);
      },
      child: _artworkBorder(widget.child, color: border, width: 1.5),
    );
  }
}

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
  late final Map<Type, Action<Intent>> _actions = {
    ActivateIntent: CallbackAction<ActivateIntent>(
      onInvoke: (_) => widget.onActivate(),
    ),
    _CardMenuIntent: CallbackAction<_CardMenuIntent>(
      onInvoke: (_) => widget.onMenu(),
    ),
  };

  @override
  Widget build(BuildContext context) => FocusableActionDetector(
    onShowFocusHighlight: (show) => setState(() => _focused = show),
    shortcuts: const <ShortcutActivator, Intent>{
      SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
      SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
      SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      SingleActivator(LogicalKeyboardKey.contextMenu): _CardMenuIntent(),
      SingleActivator(LogicalKeyboardKey.f10, shift: true): _CardMenuIntent(),
    },
    actions: _actions,
    child: _artworkBorder(
      widget.child,
      color: _focused ? ParfaitTheme.colorsOf(context).focusRing : null,
    ),
  );
}

class _CardMenuIntent extends Intent {
  const _CardMenuIntent();
}
