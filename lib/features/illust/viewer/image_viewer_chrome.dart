part of 'image_viewer_page.dart';

/// Manga-reader page scrubber: dragging or pointer hovering shows the target
/// page's thumbnail and label above the track; releasing jumps straight there.
class _PageScrubber extends StatefulWidget {
  const _PageScrubber({
    super.key,
    required this.count,
    required this.current,
    required this.value,
    required this.dragging,
    required this.onChanged,
    required this.onChangeEnd,
    required this.pageLabel,
    required this.thumbnailUrl,
    this.onHoverPageChanged,
  });

  static const double thumbnailExtent = 72;
  static const double _trackHeight = 48;
  static const double _trackHorizontalInset = 24;

  final int count;
  final int current;
  final int value;
  final bool dragging;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;
  final String Function(int page) pageLabel;
  final String? Function(int page) thumbnailUrl;
  final ValueChanged<int?>? onHoverPageChanged;

  @override
  State<_PageScrubber> createState() => _PageScrubberState();
}

class _PageScrubberState extends State<_PageScrubber> {
  int? _hoverPage;

  void _setHoverPage(int? page) {
    if (_hoverPage == page) return;
    setState(() => _hoverPage = page);
    widget.onHoverPageChanged?.call(page);
  }

  int _pageForOffset(double dx, double width) {
    if (widget.count <= 1) return 0;
    final effectiveWidth = math.max(
      1.0,
      width - _PageScrubber._trackHorizontalInset * 2,
    );
    final fraction =
        ((dx - _PageScrubber._trackHorizontalInset) / effectiveWidth).clamp(
          0.0,
          1.0,
        );
    return (fraction * (widget.count - 1)).round().clamp(0, widget.count - 1);
  }

  @override
  Widget build(BuildContext context) {
    final colors = ParfaitTheme.colorsOf(context);
    final color = colors.onImageControl;
    final previewPage = widget.dragging ? widget.value : _hoverPage;
    final thumbnail = previewPage == null
        ? null
        : widget.thumbnailUrl(previewPage);
    final horizontalFraction = previewPage == null || widget.count <= 1
        ? 0.5
        : previewPage / (widget.count - 1);
    final (previewDuration, previewCurve) = MotionTokens.springCurve(
      context,
      MotionSpring.effectsFast,
    );
    return LayoutBuilder(
      builder: (context, constraints) => MouseRegion(
        onHover: (event) => _setHoverPage(
          _pageForOffset(event.localPosition.dx, constraints.maxWidth),
        ),
        onExit: (_) => _setHoverPage(null),
        child: SizedBox(
          height: _PageScrubber._trackHeight,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                // No scrim under the chrome: ParfaitSlider.scrubber paints a
                // white active run and translucent light inactive run over a
                // soft dark halo with a shadowed thumb, keeping position
                // legible on white and black artwork.
                child: ParfaitSlider.scrubber(
                  min: 0,
                  max: (widget.count - 1).toDouble(),
                  divisions: widget.count - 1,
                  value: widget.value.toDouble(),
                  onChanged: widget.onChanged,
                  onChangeEnd: widget.onChangeEnd,
                ),
              ),
              // After the slider: appearing mid-drag/hover, it must not shift
              // the slider's slot, or the slider is rebuilt and the drag dies.
              // Above the track, over the artwork: display only, so it may
              // overflow the scrubber's own box.
              Positioned(
                left: 0,
                right: 0,
                bottom: _PageScrubber._trackHeight,
                child: IgnorePointer(
                  child: AnimatedSwitcher(
                    duration: previewDuration,
                    switchInCurve: previewCurve,
                    switchOutCurve: previewCurve,
                    transitionBuilder: (child, animation) => FadeTransition(
                      opacity: animation,
                      alwaysIncludeSemantics: true,
                      child: ScaleTransition(
                        scale: animation.drive(
                          Tween<double>(begin: 0.92, end: 1.0),
                        ),
                        alignment: Alignment.bottomCenter,
                        child: child,
                      ),
                    ),
                    child: previewPage == null
                        ? const SizedBox.shrink(
                            key: ValueKey('scrubber-preview-empty'),
                          )
                        : Padding(
                            key: const ValueKey('scrubber-preview-bubble'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: ParfaitSpacing.sm,
                            ),
                            child: Align(
                              alignment: Alignment(
                                horizontalFraction * 2 - 1,
                                1,
                              ),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: colors.imageControl,
                                  borderRadius: ParfaitShape.control,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(
                                    ParfaitSpacing.xs,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (thumbnail != null)
                                        ClipRSuperellipse(
                                          borderRadius: ParfaitShape.badge,
                                          child: SizedBox.square(
                                            dimension:
                                                _PageScrubber.thumbnailExtent,
                                            child: PixivImage.avatar(
                                              thumbnail,
                                              key: ValueKey(thumbnail),
                                              size:
                                                  _PageScrubber.thumbnailExtent,
                                            ),
                                          ),
                                        ),
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: ParfaitSpacing.xs,
                                          vertical: ParfaitSpacing.xxs,
                                        ),
                                        child: Text(
                                          widget.pageLabel(previewPage),
                                          style: TextStyle(
                                            color: color,
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Top chrome bar for [ImageViewerPage]: back pill and `n / total` counter.
Widget _buildViewerTopBar(
  BuildContext context, {
  required int pageCount,
  required int activePage,
  required VoidCallback onBack,
  required VoidCallback onOpenPageSheet,
}) {
  final leadingInset = DesktopChromeMetrics.maybeOf(context)?.leadingInset ?? 0;
  return SafeArea(
    bottom: false,
    child: Padding(
      padding: EdgeInsetsDirectional.only(
        start: leadingInset > 0 ? 0 : ParfaitSpacing.sm,
        end: ParfaitSpacing.sm,
      ),
      child: Row(
        children: [
          if (leadingInset > 0) SizedBox(width: leadingInset),
          ArtworkControls.pill(
            context: context,
            darkSurface: true,
            child: ParfaitBackButton(
              color: ParfaitTheme.colorsOf(context).onImageControl,
              onPressed: onBack,
            ),
          ),
          const Spacer(),
          if (pageCount > 0)
            ParfaitTappable(
              key: const Key('viewer-page-counter'),
              borderRadius: ParfaitShape.pill,
              minSize: const Size.square(ParfaitSpacing.touchMin),
              onTap: onOpenPageSheet,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: ParfaitSpacing.sm,
                ),
                child: Center(
                  child: ParfaitTooltip(
                    message: context.l10n.viewerJumpToPage,
                    child: PageCountPill(page: activePage, count: pageCount),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

/// Wide-layout docked info panel beside the viewer stage (`>= 840dp`).
class _ViewerInfoPanel extends StatelessWidget {
  const _ViewerInfoPanel({
    required this.entity,
    required this.onClose,
    required this.onSaveAll,
    required this.onOpenDetail,
    required this.onOpenAuthor,
    required this.onOpenTag,
  });

  static const double width = 320;

  final IllustEntity entity;
  final VoidCallback onClose;
  final VoidCallback onSaveAll;
  final VoidCallback onOpenDetail;
  final VoidCallback onOpenAuthor;
  final ValueChanged<String> onOpenTag;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final createDate = DateTime.tryParse(entity.createDate ?? '');
    final dateText = createDate == null
        ? null
        : AppFormat.date(context, createDate);
    final plainCaption = captionPlainText(entity.caption);
    final metaParts = <String>[
      ?dateText,
      '#${entity.id}',
      l10n.illustPagesTotal(entity.pageCount),
      if (entity.width > 0 && entity.height > 0)
        '${entity.width} × ${entity.height}',
    ];

    Widget pad(Widget child, [double h = ParfaitSpacing.md]) => Padding(
      padding: EdgeInsets.symmetric(horizontal: h),
      child: child,
    );

    return ParfaitThemeScope.dark(
      context: context,
      elevated: true,
      child: Builder(
        builder: (context) {
          final parfait = ParfaitTheme.of(context);
          final colors = parfait.colors;
          final typography = parfait.typography;
          final showCaptionDivider =
              DesktopChromeMetrics.maybeOf(context)?.showCustomButtons ?? false;
          final infoList = ListView(
            padding: const EdgeInsets.symmetric(vertical: ParfaitSpacing.md),
            children: [
              pad(Text(entity.title, style: typography.titleMedium)),
              const SizedBox(height: ParfaitSpacing.sm),
              pad(
                entity.user.id > 0
                    ? AuthorRow(
                        userId: entity.user.id,
                        name: entity.user.name,
                        avatarUrl: entity.user.profileImageUrl,
                        onTap: onOpenAuthor,
                      )
                    : AuthorSummary(
                        name: entity.user.name,
                        imageUrl: entity.user.profileImageUrl,
                        avatarRadius: 16,
                        compact: true,
                        padding: const EdgeInsets.symmetric(
                          vertical: ParfaitSpacing.xs,
                        ),
                      ),
              ),
              const SizedBox(height: ParfaitSpacing.xs),
              pad(
                Text(
                  metaParts.join(' · '),
                  style: typography.bodySmall.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ),
              if (entity.tags.isNotEmpty) ...[
                const SizedBox(height: ParfaitSpacing.md),
                pad(
                  TagChips(
                    children: [
                      for (final tag in entity.tags)
                        TagChip(
                          label: tag.name,
                          translated: tag.translatedName,
                          onTap: () => onOpenTag(tag.name),
                        ),
                    ],
                  ),
                  ParfaitSpacing.md - ParfaitSpacing.xs,
                ),
              ],
              if (plainCaption.isNotEmpty) ...[
                const SizedBox(height: ParfaitSpacing.md),
                pad(Text(plainCaption, style: typography.bodySmall)),
              ],
            ],
          );
          // The panel docks at the end edge; its start side meets the stage.
          final rtl = Directionality.of(context) == TextDirection.rtl;
          return SizedBox(
            key: const Key('viewer-info-panel'),
            width: width,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surfaces.pageGrouped,
                border: BorderDirectional(
                  start: BorderSide(color: colors.neutralHairline),
                ),
              ),
              child: SafeArea(
                left: rtl,
                right: !rtl,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (showCaptionDivider)
                      ParfaitDivider(color: colors.neutralHairline),
                    Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        ParfaitSpacing.md,
                        ParfaitSpacing.sm,
                        ParfaitSpacing.xs,
                        ParfaitSpacing.xs,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              l10n.viewerInfo,
                              style: typography.titleSmall.copyWith(
                                color: colors.textPrimary,
                              ),
                            ),
                          ),
                          ParfaitButton.iconCircle(
                            tooltip: context.l10n.closeButtonTooltip,
                            onPressed: onClose,
                            icon: UiIcons.chevronRight,
                          ),
                        ],
                      ),
                    ),
                    ParfaitDivider(color: colors.neutralHairline),
                    Expanded(child: ParfaitSelectionArea(child: infoList)),
                    ParfaitDivider(color: colors.neutralHairline),
                    ViewerInfoPanelActions(
                      entity: entity,
                      onSaveAll: onSaveAll,
                      onOpenDetail: onOpenDetail,
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Slides the viewer down off the screen while its route pops, for a
/// drag-to-dismiss without a Hero to carry the image back. The slide runs
/// from wherever the pop starts, so it never jumps.
class _ExitSlide extends StatefulWidget {
  const _ExitSlide({required this.slidesOut, required this.child});

  /// Asked as the pop starts, before the viewer can rebuild.
  final bool Function() slidesOut;
  final Widget child;

  @override
  State<_ExitSlide> createState() => _ExitSlideState();
}

class _ExitSlideState extends State<_ExitSlide> {
  Animation<double>? _route;

  /// The route value when the pop began; null while not popping.
  double? _popFrom;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = RouteAnimationScope.of(context);
    if (identical(route, _route)) return;
    _route?.removeStatusListener(_onStatus);
    _route = route?..addStatusListener(_onStatus);
  }

  void _onStatus(AnimationStatus status) {
    final route = _route;
    if (route == null || !mounted) return;
    final popFrom = status == AnimationStatus.reverse && widget.slidesOut()
        ? route.value
        : null;
    if (popFrom != _popFrom) setState(() => _popFrom = popFrom);
  }

  @override
  void dispose() {
    _route?.removeStatusListener(_onStatus);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final popFrom = _popFrom;
    // One shape whether popping or not, so the start of a pop never
    // rebuilds the viewer below.
    return AnimatedBuilder(
      animation: _route ?? kAlwaysCompleteAnimation,
      builder: (context, child) {
        final route = _route;
        final progress = route == null || popFrom == null || popFrom <= 0
            ? 0.0
            : ((popFrom - route.value) / popFrom).clamp(0.0, 1.0);
        return FractionalTranslation(
          translation: Offset(0, MotionTokens.pageCurve.transform(progress)),
          child: child,
        );
      },
      child: widget.child,
    );
  }
}

enum _ChromeEdge { top, bottom }

/// One chrome bar (top or bottom). Hidden chrome stays mounted — dropping
/// the subtree raced the semantics flush ('!child.attached' in
/// SemanticsNode._replaceChildren when a page turn lands mid-hide), so the
/// bar fades via Opacity and drops out of semantics/hit-testing instead.
class _ChromeEdgeBar extends StatefulWidget {
  const _ChromeEdgeBar({
    required this.visible,
    required this.edge,
    required this.child,
  });

  final bool visible;
  final _ChromeEdge edge;
  final Widget child;

  @override
  State<_ChromeEdgeBar> createState() => _ChromeEdgeBarState();
}

class _ChromeEdgeBarState extends State<_ChromeEdgeBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      value: widget.visible ? 1 : 0,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller.duration = MotionTokens.resolve(context, MotionTokens.chrome);
  }

  @override
  void didUpdateWidget(covariant _ChromeEdgeBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible != widget.visible) {
      if (widget.visible) {
        _controller.forward();
      } else {
        _controller.reverse();
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: widget.edge == _ChromeEdge.top ? 0 : null,
      bottom: widget.edge == _ChromeEdge.bottom ? 0 : null,
      left: 0,
      right: 0,
      child: ExcludeFocus(
        excluding: !widget.visible,
        child: ExcludeSemantics(
          excluding: !widget.visible,
          child: IgnorePointer(
            ignoring: !widget.visible,
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, child) => Opacity(
                opacity: _controller.value,
                // alwaysIncludeSemantics: ExcludeSemantics owns the hidden
                // state; the Opacity stays semantics-complete so the tree
                // never sees a node vanish mid-flush.
                alwaysIncludeSemantics: true,
                child: child,
              ),
              // The stage is always black, whatever the theme.
              child: ArtworkControls(
                glyph: ParfaitTheme.colorsOf(context).onImageControl,
                halo: const Color(0xFF000000),
                child: widget.child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ViewerPageNavButton extends StatelessWidget {
  const _ViewerPageNavButton({
    super.key,
    required this.visible,
    required this.alignment,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final bool visible;
  final AlignmentGeometry alignment;
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final isStart = alignment == AlignmentDirectional.centerStart;
    return Positioned.directional(
      textDirection: Directionality.of(context),
      start: isStart ? ParfaitSpacing.md : null,
      end: isStart ? null : ParfaitSpacing.md,
      top: 0,
      bottom: 0,
      child: Center(
        child: ExcludeFocus(
          excluding: !visible,
          child: ExcludeSemantics(
            excluding: !visible,
            child: IgnorePointer(
              ignoring: !visible,
              child: AnimatedOpacity(
                opacity: visible ? 1 : 0,
                alwaysIncludeSemantics: true,
                duration: MotionTokens.resolve(context, MotionTokens.chrome),
                child: ParfaitSurface(
                  color: const Color(0x8A000000),
                  borderRadius: ParfaitShape.pill,
                  clipContent: true,
                  child: ParfaitButton.iconCircle(
                    foregroundColor: ParfaitTheme.colorsOf(
                      context,
                    ).onImageControl,
                    tooltip: tooltip,
                    onPressed: onPressed,
                    icon: icon,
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

/// The jump sheet's thumbnail grid: about [_cellExtent] per cell, at least
/// [_minColumns] across. The current page carries a primary outline and
/// opens scrolled into view.
class _PageJumpGrid extends StatefulWidget {
  const _PageJumpGrid({
    required this.count,
    required this.current,
    required this.thumbnailFor,
    required this.onSelected,
  });

  static const double _cellExtent = 96;
  static const int _minColumns = 3;
  static const double _spacing = ParfaitSpacing.sm;
  static const double _padding = ParfaitSpacing.lg;

  /// The grid scrolls past this share of the screen height.
  static const double _maxHeightFactor = 0.6;

  final int count;
  final int current;
  final String Function(int page) thumbnailFor;
  final ValueChanged<int> onSelected;

  @override
  State<_PageJumpGrid> createState() => _PageJumpGridState();
}

class _PageJumpGridState extends State<_PageJumpGrid> {
  ScrollController? _scroll;

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const spacing = _PageJumpGrid._spacing;
        const padding = _PageJumpGrid._padding;
        final inner = constraints.maxWidth - padding * 2;
        final columns = math.max(
          _PageJumpGrid._minColumns,
          ((inner + spacing) / (_PageJumpGrid._cellExtent + spacing)).floor(),
        );
        final cell = (inner - spacing * (columns - 1)) / columns;
        final rows = (widget.count / columns).ceil();
        final rowExtent = cell + spacing;
        final contentHeight = rows * rowExtent - spacing + padding * 2;
        final height = math.min(
          contentHeight,
          MediaQuery.sizeOf(context).height * _PageJumpGrid._maxHeightFactor,
        );
        // The current page's row opens with one row of context above it.
        final currentRow = widget.current ~/ columns;
        _scroll ??= ScrollController(
          initialScrollOffset: ((currentRow - 1) * rowExtent).clamp(
            0,
            math.max(0, contentHeight - height),
          ),
        );
        return SizedBox(
          height: height,
          child: GridView.builder(
            controller: _scroll,
            padding: const EdgeInsets.all(padding),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisSpacing: spacing,
              crossAxisSpacing: spacing,
            ),
            itemCount: widget.count,
            itemBuilder: (context, page) => _PageThumbnail(
              page: page,
              count: widget.count,
              url: widget.thumbnailFor(page),
              extent: cell,
              current: page == widget.current,
              onTap: () => widget.onSelected(page),
            ),
          ),
        );
      },
    );
  }
}

class _PageThumbnail extends StatelessWidget {
  const _PageThumbnail({
    required this.page,
    required this.count,
    required this.url,
    required this.extent,
    required this.current,
    required this.onTap,
  });

  static const double _outline = 2;
  static const double _badgeInset = ParfaitSpacing.xs;

  final int page;
  final int count;
  final String url;
  final double extent;
  final bool current;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // The viewer stage is always black: the brand pink, not the light
    // theme's deeper accent, reads on it (THEME-14).
    final primary = ParfaitTheme.colorsOf(context).accentFill;
    return Semantics(
      key: ValueKey('viewer-jump-page-$page'),
      container: true,
      button: true,
      selected: current,
      label: context.l10n.viewerPageLabel(page + 1, count),
      onTap: onTap,
      excludeSemantics: true,
      child: ClipRSuperellipse(
        borderRadius: ParfaitShape.artwork,
        child: Stack(
          fit: StackFit.expand,
          children: [
            PixivImage.feed(url, layoutWidth: extent),
            PositionedDirectional(
              start: _badgeInset,
              bottom: _badgeInset,
              child: EntityBadge(label: '${page + 1}'),
            ),
            ParfaitTappable(
              semanticButton: false,
              borderRadius: ParfaitShape.artwork,
              onTap: onTap,
              child: const SizedBox.expand(),
            ),
            if (current)
              IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: ParfaitShape.artwork,
                    border: Border.all(color: primary, width: _outline),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
