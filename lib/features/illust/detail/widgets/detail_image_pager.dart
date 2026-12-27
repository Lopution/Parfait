import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';

import '../../../../l10n/context.dart';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../../app/ui/ui.dart';

import '../../../../app/motion/hero_transition.dart';
import '../../../../app/motion/motion_tokens.dart';
import '../../../../app/motion/swipe_paging.dart';
import '../../../../app/navigation/viewer_session.dart';
import '../../../../app/pixiv_image.dart';
import '../../../../app/widgets/artwork_controls.dart';
import '../../../../core/entity/illust_entity.dart';
import '../detail_page_activity.dart';
import '../ugoira_viewer.dart';
import 'detail_page_counter.dart';
import 'page_image.dart';
import '../../../../app/icons/ui_icons.dart';

/// The two-pane detail page's left pane: a horizontal page pager that keeps
/// each page fitted (contain) inside the pane height, with the shared
/// `DetailPageCounter` overlay and arrow-key paging. Narrow surfaces never
/// see this widget — they keep the vertical image list inside the single
/// scroll view.
class DetailImagePager extends StatefulWidget {
  const DetailImagePager({
    super.key,
    required this.entity,
    required this.detailUrlFor,
    required this.downloadMode,
    required this.selectedPages,
    required this.onToggleSelect,
    required this.onLongPress,
    required this.heroTag,
    required this.heroScope,
    this.heroImageUrl,
    this.heroImageDecodeWidth,
    this.initialPage = 0,
    this.onPageChanged,
  });

  final IllustEntity entity;

  /// Same contract as `_buildContent`'s `detailUrlFor`: detail-quality URL
  /// for [index] once the detail payload has landed, else null.
  final String? Function(int index) detailUrlFor;
  final bool downloadMode;
  final VoidCallback onLongPress;

  /// Selection-mode state owned by the detail page: which page indexes are
  /// selected and the per-page toggle callback.
  final Set<int> selectedPages;
  final ValueChanged<int> onToggleSelect;
  final String heroTag;
  final String heroScope;
  final String? heroImageUrl;
  final int? heroImageDecodeWidth;

  /// The image the pane opens on. The detail page keeps the reader's image
  /// across a switch to the single-column layout and back (NAV-21).
  final int initialPage;

  /// The image the pane settled on, so the detail page can bring the
  /// single-column list back to it.
  final ValueChanged<int>? onPageChanged;

  @override
  State<DetailImagePager> createState() => _DetailImagePagerState();
}

class _DetailImagePagerState extends State<DetailImagePager>
    with SingleTickerProviderStateMixin, SwipePaging {
  late final PageController _controller = PageController(
    initialPage: _clamp(widget.initialPage),
  );
  final Stopwatch _wheelCooldown = Stopwatch();

  /// How far the set is pulled past its first or last image, in pages. The
  /// controller stays between those; the pane slides by this instead.
  final ValueNotifier<double> _overscroll = ValueNotifier(0);

  late int _page = _clamp(widget.initialPage);
  bool _hovered = false;

  IllustEntity get entity => widget.entity;

  int get _count => entity.isUgoira ? 1 : entity.pageCount;

  int _clamp(int page) =>
      page.clamp(0, entity.isUgoira ? 0 : entity.pageCount - 1);

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
    addViewerPageListener(_handleViewerPage);
  }

  @override
  void didUpdateWidget(DetailImagePager oldWidget) {
    super.didUpdateWidget(oldWidget);
    final entityChanged = widget.entity.id != oldWidget.entity.id;
    final initialChanged = widget.initialPage != oldWidget.initialPage;
    if (entityChanged || initialChanged) {
      final target = _clamp(widget.initialPage);
      if (target != _page) {
        _page = target;
        if (_controller.hasClients && _controller.page?.round() != target) {
          _controller.jumpToPage(target);
        }
      }
      return;
    }
    final clamped = _clamp(_page);
    if (clamped != _page) {
      _page = clamped;
      if (_controller.hasClients) {
        _controller.jumpToPage(clamped);
      }
    }
  }

  @override
  int get pageCount => _count;

  @override
  double get pagePosition {
    final inRange = _controller.hasClients
        ? (_controller.page ?? _page.toDouble())
        : _page.toDouble();
    return inRange + _overscroll.value;
  }

  @override
  void showPagePosition(double position) {
    final inRange = position.clamp(0.0, _count - 1.0);
    _overscroll.value = position - inRange;
    if (!_controller.hasClients) return;
    final extent = _controller.position.viewportDimension;
    if (extent <= 0) return;
    _controller.jumpTo(inRange * extent);
  }

  @override
  void landOnPage(int page) {
    _overscroll.value = 0;
    if (!_controller.hasClients) {
      _setPage(page);
      return;
    }
    _controller.jumpToPage(page);
    _setPage(page);
  }

  void _setPage(int page) {
    if (_page == page) return;
    setState(() => _page = page);
    widget.onPageChanged?.call(page);
  }

  /// At the first or last image a swipe outwards goes to the enclosing work
  /// pager when it has a work that way (B7), and otherwise pulls the pane
  /// on a rubber band.
  bool _yieldsTo(double dx) {
    final forward =
        (dx < 0) == (Directionality.of(context) == TextDirection.ltr);
    final edge = forward ? _count - 1.0 : 0.0;
    if (pageSettling || (pagePosition - edge).abs() > 1e-3) return false;
    return SwipePagerScope.maybeOf(context)?.canPage(forward) ?? false;
  }

  void _handleViewerPage(int illustId, int page) {
    if (!mounted || illustId != widget.entity.id) return;
    if (!(context.getInheritedWidgetOfExactType<DetailPageActivity>()?.active ??
        true)) {
      return;
    }
    if (page < 0 || page >= _count || page == _page) return;
    stopPaging();
    _overscroll.value = 0;
    if (_controller.hasClients) _controller.jumpToPage(page);
    _setPage(page);
  }

  @override
  void dispose() {
    removeViewerPageListener(_handleViewerPage);
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    _controller.dispose();
    _overscroll.dispose();
    super.dispose();
  }

  bool _handleKeyEvent(KeyEvent event) {
    if (!mounted || event is! KeyDownEvent) return false;
    if (_count < 2) return false;
    if (!DetailPageActivity.of(context)) return false;
    if (!TickerMode.valuesOf(context).enabled) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    if (primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>() !=
        null) {
      return false;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed) {
      return false;
    }
    final next = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => _page - 1,
      LogicalKeyboardKey.arrowRight => _page + 1,
      _ => null,
    };
    if (next == null || next < 0 || next >= _count) return false;
    turnPage(context, _controller, next);
    return true;
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (!mounted || _count < 2 || event is! PointerScrollEvent) return;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed || keyboard.isMetaPressed) return;
    final dx = event.scrollDelta.dx;
    final dy = event.scrollDelta.dy;
    final useVertical = dy.abs() >= dx.abs();
    final delta = useVertical ? dy : dx;
    if (delta == 0) return;
    if (_wheelCooldown.isRunning && _wheelCooldown.elapsedMilliseconds < 180) {
      return;
    }
    final ltr = Directionality.of(context) == TextDirection.ltr;
    final forward = useVertical ? delta > 0 : (ltr ? delta > 0 : delta < 0);
    final next = _page + (forward ? 1 : -1);
    if (next < 0 || next >= _count) return;
    _wheelCooldown
      ..reset()
      ..start();
    turnPage(context, _controller, next);
  }

  @override
  Widget build(BuildContext context) {
    final count = _count;
    final ltr = Directionality.of(context) == TextDirection.ltr;
    final l10n = context.l10n;
    final showButtons = count >= 2 && !widget.downloadMode;
    final showFilmstrip =
        showButtons && MediaQuery.sizeOf(context).height >= 420;
    final stage = Stack(
      fit: StackFit.expand,
      children: [
        ValueListenableBuilder<double>(
          valueListenable: _overscroll,
          builder: (context, overscroll, child) => FractionalTranslation(
            translation: Offset(ltr ? -overscroll : overscroll, 0),
            child: child,
          ),
          child: PageView.builder(
            controller: _controller,
            // The drag is the paging gesture above, which can hand a
            // swipe at either end to the enclosing work pager.
            physics: const NeverScrollableScrollPhysics(),
            itemCount: count,
            onPageChanged: _setPage,
            itemBuilder: (context, index) {
              final child = entity.isUgoira
                  ? UgoiraViewer(
                      illustId: entity.id,
                      previewUrl: entity.imageUrls.large,
                      detailUrl: widget.detailUrlFor(0),
                      heroImageUrl: widget.heroImageUrl,
                      heroTier: widget.heroImageUrl == null
                          ? null
                          : entity.imageTierOf(widget.heroImageUrl!),
                      width: entity.width,
                      height: entity.height,
                      // Ugoira has no pages: it never participates in
                      // the selection mode and keeps its export action
                      // always visible instead.
                      heroTag: widget.heroTag,
                      flightShuttleBuilder: illustHeroFlightShuttleBuilder,
                      heroDecodeWidth: widget.heroImageDecodeWidth,
                      heroPopUrl: widget.heroImageUrl,
                      heroPopDecodeWidth: widget.heroImageDecodeWidth,
                      tier: entity.imageTierOf(
                        widget.detailUrlFor(0) ?? entity.imageUrls.large,
                      ),
                    )
                  : DetailPageImage(
                      key: ValueKey<Object?>('illust-page-${entity.id}-$index'),
                      entity: entity,
                      index: index,
                      heroTag: index == 0
                          ? widget.heroTag
                          : '${widget.heroTag}-$index',
                      heroScope: widget.heroScope,
                      heroImageUrl: index == 0 ? widget.heroImageUrl : null,
                      heroImageDecodeWidth: index == 0
                          ? widget.heroImageDecodeWidth
                          : null,
                      detailUrl: widget.detailUrlFor(index),
                      downloadMode: widget.downloadMode,
                      selected: widget.selectedPages.contains(index),
                      onToggleSelect: () => widget.onToggleSelect(index),
                      onLongPress: widget.onLongPress,
                    );
              // Contain inside the fixed-height pane via loose Center
              // constraints so panoramas keep their scrollable 280dp
              // viewport (DETAIL-03) and mixed-aspect multi-page works
              // size to each page's decoded dimensions (DETAIL-01).
              return Center(child: child);
            },
          ),
        ),
        // The overlay hides itself for single-page works and ugoira
        // (count collapses to 1 above) and waits out the entry flight.
        // Selection mode hides it: the page's badge takes the same
        // top-end corner.
        if (!widget.downloadMode)
          Positioned.fill(
            child: DetailPageCounter(page: _page, count: count),
          ),
        if (showButtons && _page > 0)
          _pagerArrowButton(
            context,
            isNext: false,
            tooltip: l10n.viewerPreviousPage,
            onPressed: () => turnPage(context, _controller, _page - 1),
          ),
        if (showButtons && _page < count - 1)
          _pagerArrowButton(
            context,
            isNext: true,
            tooltip: l10n.viewerNextPage,
            onPressed: () => turnPage(context, _controller, _page + 1),
          ),
      ],
    );
    return MouseRegion(
      onEnter: showButtons
          ? (_) {
              if (!_hovered) setState(() => _hovered = true);
            }
          : null,
      onExit: showButtons
          ? (_) {
              if (_hovered) setState(() => _hovered = false);
            }
          : null,
      child: Listener(
        onPointerSignal: count >= 2 ? _handlePointerSignal : null,
        child: swipeGestures(
          yieldsTo: _yieldsTo,
          child: showFilmstrip
              ? Column(
                  children: [
                    Expanded(child: stage),
                    const SizedBox(height: ParfaitSpacing.sm),
                    HeroChrome(
                      child: _DetailFilmstrip(
                        entity: entity,
                        count: count,
                        currentPage: _page,
                        onSelectPage: (i) => turnPage(context, _controller, i),
                      ),
                    ),
                  ],
                )
              : stage,
        ),
      ),
    );
  }

  Widget _pagerArrowButton(
    BuildContext context, {
    required bool isNext,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    final icon = isNext ? UiIcons.chevronRight : UiIcons.chevronLeft;
    final colors = ParfaitTheme.colorsOf(context);
    return PositionedDirectional(
      start: isNext ? null : ParfaitSpacing.sm,
      end: isNext ? ParfaitSpacing.sm : null,
      bottom: ParfaitSpacing.md,
      child: IgnorePointer(
        ignoring: !_hovered,
        child: DirectAnimatedOpacity(
          opacity: _hovered ? 1.0 : 0.0,
          duration: MotionTokens.resolve(context, MotionTokens.stateFade),
          curve: MotionTokens.stateFadeCurve,
          // Unboxed white glyph with a dark drop halo so the chevron reads on
          // white and black artwork without occluding it with a disc.
          child: ArtworkControls(
            glyph: colors.onImageControl,
            halo: const Color(0xFF000000),
            child: ParfaitButton.iconCircle(
              key: Key(isNext ? 'detail-pager-next' : 'detail-pager-prev'),
              tooltip: tooltip,
              onPressed: onPressed,
              icon: icon,
              iconSize: 28,
            ),
          ),
        ),
      ),
    );
  }
}

/// Quiet horizontal thumbnail strip below the two-pane detail stage for
/// multi-page works so desktop/tablet readers can jump directly to any page.
class _DetailFilmstrip extends StatefulWidget {
  const _DetailFilmstrip({
    required this.entity,
    required this.count,
    required this.currentPage,
    required this.onSelectPage,
  });

  static const double _thumbExtent = 36;
  static const double _activeBorderWidth = 1.5;

  /// Fixed outer slot shared by active and inactive thumbs so border width
  /// differences never shrink inactive items and skew trailing capsule inset.
  static const double _itemExtent =
      _thumbExtent + ParfaitSpacing.xxs * 2 + _activeBorderWidth * 2;

  /// A thumb slot inside the strip's symmetric padding.
  static const double _stripHeight = _itemExtent + ParfaitSpacing.xs * 2;

  final IllustEntity entity;
  final int count;
  final int currentPage;
  final ValueChanged<int> onSelectPage;

  @override
  State<_DetailFilmstrip> createState() => _DetailFilmstripState();
}

class _DetailFilmstripState extends State<_DetailFilmstrip> {
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    if (widget.currentPage > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToCurrent(animate: false);
      });
    }
  }

  @override
  void didUpdateWidget(_DetailFilmstrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.currentPage != oldWidget.currentPage ||
        widget.entity.id != oldWidget.entity.id) {
      final animate = widget.entity.id == oldWidget.entity.id;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToCurrent(animate: animate);
      });
    }
  }

  void _scrollToCurrent({required bool animate}) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    if (position.maxScrollExtent <= 0) return;
    const stride = _DetailFilmstrip._itemExtent + ParfaitSpacing.xs;
    final itemStart = ParfaitSpacing.xs + widget.currentPage * stride;
    final itemEnd = itemStart + _DetailFilmstrip._itemExtent;
    final target = ((itemStart + itemEnd - position.viewportDimension) / 2)
        .clamp(0.0, position.maxScrollExtent);
    if ((target - position.pixels).abs() < 0.5) return;
    final duration = animate
        ? MotionTokens.resolve(context, MotionTokens.spatial)
        : Duration.zero;
    if (duration == Duration.zero) {
      _scroll.jumpTo(target);
    } else {
      unawaited(
        _scroll.animateTo(
          target,
          duration: duration,
          curve: MotionTokens.spatialCurve,
        ),
      );
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  String _thumbUrl(int index) {
    if (index < widget.entity.metaPages.length) {
      final urls = widget.entity.metaPages[index];
      return urls.squareMedium.isNotEmpty ? urls.squareMedium : urls.medium;
    }
    return widget.entity.imageUrls.squareMedium;
  }

  @override
  Widget build(BuildContext context) {
    final parfait = ParfaitTheme.of(context);
    final colors = parfait.colors;
    final stripBg = parfait.isDark
        ? colors.surfaces.pageGrouped.withValues(alpha: 0.88)
        : colors.surfaces.group.withValues(alpha: 0.92);
    final totalWidth =
        widget.count * _DetailFilmstrip._itemExtent +
        math.max(0, widget.count - 1) * ParfaitSpacing.xs +
        ParfaitSpacing.xs * 2;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxHeight: _DetailFilmstrip._stripHeight,
        ),
        child: ParfaitSurface(
          key: const Key('detail-stage-filmstrip'),
          color: stripBg,
          borderRadius: ParfaitShape.card,
          borderSide: BorderSide(color: colors.neutralHairline),
          clipContent: true,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: totalWidth,
              maxHeight: _DetailFilmstrip._stripHeight,
            ),
            child: ListView.separated(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.all(ParfaitSpacing.xs),
              itemCount: widget.count,
              separatorBuilder: (_, _) =>
                  const SizedBox(width: ParfaitSpacing.xs),
              itemBuilder: (_, i) => _FilmstripThumb(
                key: ValueKey('detail-filmstrip-thumb-$i'),
                url: _thumbUrl(i),
                active: i == widget.currentPage,
                pageNumber: i + 1,
                onTap: () => widget.onSelectPage(i),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FilmstripThumb extends StatelessWidget {
  const _FilmstripThumb({
    super.key,
    required this.url,
    required this.active,
    required this.pageNumber,
    required this.onTap,
  });

  final String url;
  final bool active;
  final int pageNumber;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    return Semantics(
      button: true,
      selected: active,
      label: '$pageNumber',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: SizedBox.square(
            dimension: _DetailFilmstrip._itemExtent,
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: ParfaitShape.badge,
                border: Border.all(
                  color: active ? colors.accentGraphic : colors.neutralHairline,
                  width: active ? _DetailFilmstrip._activeBorderWidth : 1,
                ),
              ),
              child: Center(
                child: ClipRSuperellipse(
                  borderRadius: ParfaitShape.coverCompact,
                  child: SizedBox.square(
                    dimension: _DetailFilmstrip._thumbExtent,
                    child: DecoratedBox(
                      // A neutral dark veil on the other pages: a foreground
                      // paint, no per-thumb opacity layer.
                      position: DecorationPosition.foreground,
                      decoration: active
                          ? const BoxDecoration()
                          : const BoxDecoration(color: Color(0x59000000)),
                      child: PixivImage.avatar(
                        url,
                        size: _DetailFilmstrip._thumbExtent,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
