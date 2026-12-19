import 'package:flutter/widgets.dart';

import '../../../../app/ui/ui.dart';

import '../../../../app/motion/app_overlays.dart';
import '../../../../app/motion/motion_tokens.dart';
import '../../../../app/motion/reveal.dart';
import '../../../../app/navigation/route_animation.dart';
import '../../../../app/pixiv_image.dart';
import '../../../../core/entity/illust_entity.dart';
import '../../../../l10n/context.dart';
import '../../../../app/icons/ui_icons.dart';

/// Page position over the artwork ("N / M"), shared by the narrow scroll
/// body and the two-pane pager. Hidden for single-page works, while [page]
/// is null (no artwork on screen) and until the route's entry transition
/// settles; it fades in and out rather than cutting. The count itself
/// never takes pointer input.
///
/// With [onCollapse], an expanded illustration set gets a collapse pill
/// under the count that comes and goes with it, so folding the set back
/// never needs a scroll to its end. Callers drop [onCollapse] while the
/// collapse button at the end is on screen; the pill fades out for it.
class DetailPageCounter extends StatefulWidget {
  const DetailPageCounter({
    super.key,
    required this.page,
    required this.count,
    this.onCollapse,
    this.onTapPill,
  });

  /// Zero-based page shown as `page + 1`; null hides the pill.
  final int? page;
  final int count;
  final VoidCallback? onCollapse;

  /// Optional tap handler on the counter pill (used on expanded multi-P detail
  /// to open a quick thumbnail jump sheet). When null, taps pass through to
  /// the artwork underneath (`DETAIL-11`).
  final VoidCallback? onTapPill;

  @override
  State<DetailPageCounter> createState() => _DetailPageCounterState();
}

class _DetailPageCounterState extends State<DetailPageCounter>
    with SingleTickerProviderStateMixin {
  /// The pill stays out of the entry flight so the Hero lands clean, then
  /// fades in once the route settles. Once shown it stays — on pop it
  /// slides away with the page, not with a Hero.
  bool _routeTransitionComplete = true;
  Animation<double>? _routeAnimation;
  late final AnimationController _fade = AnimationController(vsync: this)
    ..addStatusListener((status) {
      // A finished fade-out drops the pill from the tree.
      if (status.isDismissed && mounted) setState(() {});
    });

  /// The page the pill last showed, kept through its fade-out.
  int? _shownPage;

  bool get _visible =>
      widget.count >= 2 && widget.page != null && _routeTransitionComplete;

  @override
  void initState() {
    super.initState();
    _shownPage = widget.page;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _fade.duration = MotionTokens.resolve(context, MotionTokens.stateFade);
    final animation = RouteAnimationScope.of(context);
    if (!identical(animation, _routeAnimation)) {
      _routeAnimation?.removeStatusListener(_handleRouteAnimationStatus);
      _routeAnimation = animation;
      // Attached unconditionally: a route that is not a FuncPage provides
      // ModalRoute.animation, a proxy that reports `completed` for the
      // route's offstage first frame (hero measurement) and notifies a
      // `forward` as it re-points to the real entrance animation. A `home:`
      // initial route reports completed and never notifies.
      _routeTransitionComplete =
          animation == null || animation.status == AnimationStatus.completed;
      animation?.addStatusListener(_handleRouteAnimationStatus);
    }
    _syncFade();
  }

  @override
  void didUpdateWidget(covariant DetailPageCounter oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncFade();
  }

  void _handleRouteAnimationStatus(AnimationStatus status) {
    if (!mounted) return;
    switch (status) {
      case AnimationStatus.completed:
        if (!_routeTransitionComplete) {
          setState(() => _routeTransitionComplete = true);
          _syncFade();
        }
      case AnimationStatus.forward:
        // The entrance transition is running — keep the pill hidden.
        if (_routeTransitionComplete) {
          setState(() => _routeTransitionComplete = false);
          _fade.value = 0;
        }
      // reverse/dismissed belong to the outgoing flight: leave the pill as
      // it is — it slides away with the page and never joins a Hero.
      case AnimationStatus.reverse || AnimationStatus.dismissed:
        break;
    }
  }

  void _syncFade() {
    if (_visible) {
      _shownPage = widget.page;
      _fade.forward();
    } else {
      _fade.reverse();
    }
  }

  @override
  void dispose() {
    _routeAnimation?.removeStatusListener(_handleRouteAnimationStatus);
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final page = _shownPage;
    // The "multi-page only" check lives here so neither caller repeats it.
    if (widget.count < 2 || page == null || (!_visible && _fade.isDismissed)) {
      return const SizedBox.shrink();
    }
    // Callers hand over the whole image area via Positioned.fill; the pill
    // pins itself to the top edge, matching the viewer's counter placement.
    final onCollapse = widget.onCollapse;
    return Align(
      alignment: AlignmentDirectional.topEnd,
      child: Padding(
        padding: const EdgeInsets.all(ParfaitSpacing.md),
        child: IgnorePointer(
          ignoring: !_visible,
          child: ExcludeSemantics(
            excluding: !_visible,
            child: FadeTransition(
              opacity: _fade,
              // ExcludeSemantics owns the hidden state, so the label is
              // there from the first frame of the fade-in.
              alwaysIncludeSemantics: true,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (widget.onTapPill case final onTapPill?)
                    Semantics(
                      button: true,
                      label: context.l10n.viewerPageLabel(
                        page + 1,
                        widget.count,
                      ),
                      child: ParfaitTappable(
                        key: const Key('detail-page-counter-button'),
                        onTap: onTapPill,
                        borderRadius: ParfaitShape.pill,
                        minHitSize: const Size.square(ParfaitSpacing.touchMin),
                        child: ExcludeSemantics(
                          child: PageCountPill(page: page, count: widget.count),
                        ),
                      ),
                    )
                  else
                    IgnorePointer(
                      child: Semantics(
                        label: context.l10n.viewerPageLabel(
                          page + 1,
                          widget.count,
                        ),
                        child: ExcludeSemantics(
                          child: PageCountPill(page: page, count: widget.count),
                        ),
                      ),
                    ),
                  Reveal(
                    child: onCollapse == null
                        ? null
                        : _CollapsePill(onPressed: onCollapse),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Folds an expanded set back to its first image. Dark like the count it
/// hangs under; its touch target reaches the 48dp minimum around a
/// smaller visible pill.
class _CollapsePill extends StatelessWidget {
  const _CollapsePill({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    return ParfaitTappable(
      key: const Key('illust-collapse-pages-floating'),
      onTap: onPressed,
      borderRadius: ParfaitShape.pill,
      minHitSize: const Size.square(ParfaitSpacing.touchMin),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: colors.imageControl,
          shape: const StadiumBorder(),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 32),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: ParfaitSpacing.md),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  UiIcons.expandLess,
                  size: 18,
                  color: colors.onImageControl,
                ),
                const SizedBox(width: ParfaitSpacing.xs),
                Text(
                  context.l10n.detailCollapsePages,
                  style: theme.typography.labelMedium.copyWith(
                    color: colors.onImageControl,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The dark "N / M" capsule over artwork: the detail page's counter and
/// the viewer's jump button wear the same one, so the page position reads
/// the same on both sides of the Hero.
class PageCountPill extends StatelessWidget {
  const PageCountPill({super.key, required this.page, required this.count});

  /// Zero-based page shown as `page + 1`.
  final int page;
  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final colors = theme.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.imageControl,
        borderRadius: ParfaitShape.pill,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: ParfaitSpacing.md,
          vertical: ParfaitSpacing.xs,
        ),
        child: Text(
          '${page + 1} / $count',
          // Tabular figures keep the pill width stable while the page
          // digits change during a scroll.
          style: theme.typography.labelMedium.copyWith(
            color: colors.onImageControl,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}

/// Opens a compact adaptive thumbnail sheet for jumping straight to any page
/// in an expanded multi-page detail view; awaits route dismissal before
/// invoking [onJumpToPage] (`DETAIL-05`).
Future<void> showDetailPageJumpSheet(
  BuildContext context, {
  required IllustEntity entity,
  required int currentPage,
  required ValueChanged<int> onJumpToPage,
}) async {
  TransitionRoute<int>? sheetRoute;
  final page = await showAppAdaptiveDialog<int>(
    context: context,
    maxWidth: 480,
    showDragHandle: true,
    builder: (sheetContext) {
      sheetRoute ??= ModalRoute.of(sheetContext) as TransitionRoute<int>?;
      final colors = ParfaitTheme.colorsOf(sheetContext);
      final maxHeight = MediaQuery.sizeOf(sheetContext).height * 0.55;
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: GridView.builder(
            shrinkWrap: true,
            padding: const EdgeInsets.all(ParfaitSpacing.lg),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 108,
              mainAxisSpacing: ParfaitSpacing.sm,
              crossAxisSpacing: ParfaitSpacing.sm,
            ),
            itemCount: entity.pageCount,
            itemBuilder: (context, index) {
              final active = index == currentPage;
              return Semantics(
                key: ValueKey('detail-jump-page-$index'),
                button: true,
                selected: active,
                label: context.l10n.viewerPageLabel(
                  index + 1,
                  entity.pageCount,
                ),
                excludeSemantics: true,
                child: ParfaitTappable(
                  onTap: () => Navigator.of(sheetContext).pop(index),
                  borderRadius: ParfaitShape.artwork,
                  child: DecoratedBox(
                    position: DecorationPosition.foreground,
                    decoration: BoxDecoration(
                      borderRadius: ParfaitShape.artwork,
                      border: Border.all(
                        color: active
                            ? colors.accentGraphic
                            : colors.neutralHairline,
                        width: active ? 2 : 1,
                      ),
                    ),
                    child: ClipRSuperellipse(
                      borderRadius: ParfaitShape.artwork,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          PixivImage.feed(
                            entity.squareUrlAt(index) ??
                                entity.imageUrls.squareMedium,
                            layoutWidth: 96,
                          ),
                          PositionedDirectional(
                            bottom: ParfaitSpacing.xs,
                            end: ParfaitSpacing.xs,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: colors.imageControl,
                                borderRadius: ParfaitShape.pill,
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: ParfaitSpacing.xs,
                                  vertical: ParfaitSpacing.xxs,
                                ),
                                child: Text(
                                  '${index + 1}',
                                  style: ParfaitTheme.of(context)
                                      .typography
                                      .labelSmall
                                      .copyWith(
                                        color: colors.onImageControl,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
    },
  );
  if (page == null) return;
  await sheetRoute?.completed;
  if (!context.mounted) return;
  onJumpToPage(page);
}
