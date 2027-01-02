part of 'novel_reader_stage.dart';

/// Labeled action folded into the mobile (`< 480dp`) overflow sheet.
class NovelReaderOverflowAction {
  const NovelReaderOverflowAction({
    required this.icon,
    required this.label,
    required this.onSelected,
    this.enabled = true,
  });
  final IconData icon;
  final String label;
  final VoidCallback onSelected;
  final bool enabled;
}

extension _NovelReaderStageSheets on _NovelReaderStageState {
  void _showTopActionsSheet(
    BuildContext context,
    List<NovelReaderOverflowAction> Function(BuildContext) builder,
  ) => unawaited(
    _showReaderSideSheet(
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: ParfaitSpacing.sm),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final a in builder(ctx))
                ParfaitRow(
                  enabled: a.enabled,
                  leading: Icon(
                    a.icon,
                    color: ParfaitTheme.colorsOf(ctx).textPrimary,
                  ),
                  title: Text(a.label),
                  onTap: () => _popAndRun(ctx, a.onSelected),
                ),
            ],
          ),
        ),
      ),
    ),
  );

  void _popAndRun(BuildContext ctx, VoidCallback run) {
    final done = ModalRoute.of(ctx)?.completed;
    Navigator.of(ctx).pop();
    unawaited(
      (done ?? Future<void>.value()).then((_) => mounted ? run() : null),
    );
  }

  void _showProgressSheet(BuildContext context) {
    final l10n = context.l10n;
    final pageCount = _pageCount;
    final chapters = _readerHandle.chapters?.call() ?? const [];
    final initialPage = _displayPage;
    final initialAnchor = _anchor;
    var preview = initialPage;
    var confirmed = false;
    _scrubbingProgress = true;
    void previewPage(int p) => _readerHandle.goToPage?.call(p, animate: false);
    unawaited(
      _showReaderSideSheet(
        isScrollControlled: true,
        builder: (sheetCtx) => StatefulBuilder(
          builder: (ctx, setSheetState) {
            final pct = pageCount <= 1
                ? 100
                : ((preview + 1) / pageCount * 100).round();
            void close() => Navigator.of(sheetCtx).pop();
            void jumpTo(int page) {
              confirmed = true;
              close();
              _scrubbingProgress = false;
              if (page != _displayPage) previewPage(page);
              if (_anchor != initialAnchor) {
                if (_anchor != null) _persistAnchor(_anchor!);
                bilingualPageSettled();
              }
            }

            void setPreview(int next) {
              if (next == preview) return;
              setSheetState(() => preview = next);
              previewPage(next);
            }

            final desktop = useWideOverlay(ctx);
            final type = ParfaitTheme.of(ctx).typography;
            final rs = type.bodyMedium.tabular;
            final digits = '8' * pageCount.toString().length;
            final rSample = '$digits/$digits · 100%';
            final rLbl = l10n.novelProgressRestore;
            final rWidth = _cachedLabelWidth(ctx, rSample, rs) + 1;
            final restoreW = math.max(
              ParfaitSpacing.touchMin,
              _cachedLabelWidth(ctx, rLbl, type.labelLarge) + ParfaitSpacing.lg,
            );
            final restoreBtn = preview != initialPage
                ? ParfaitButton.quiet(
                    onPressed: () => setPreview(initialPage),
                    child: Text(rLbl),
                  )
                : SizedBox(width: restoreW, height: ParfaitSpacing.touchMin);
            return Padding(
              padding: MediaQuery.paddingOf(ctx).add(
                EdgeInsets.fromLTRB(
                  ParfaitSpacing.xl,
                  desktop ? ParfaitSpacing.lg : 0,
                  ParfaitSpacing.xl,
                  ParfaitSpacing.xl,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _ReaderSheetHeader(
                    title: l10n.novelReadingProgress,
                    showClose: desktop,
                    onClose: close,
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: ParfaitSlider(
                          value: preview.toDouble().clamp(
                            0.0,
                            (pageCount - 1).toDouble(),
                          ),
                          min: 0,
                          max: (pageCount - 1).toDouble(),
                          onChanged: pageCount <= 1
                              ? null
                              : (v) => setPreview(v.round()),
                        ),
                      ),
                      const SizedBox(width: ParfaitSpacing.sm),
                      ConstrainedBox(
                        constraints: BoxConstraints(minWidth: rWidth),
                        child: Text(
                          '${preview + 1}/$pageCount · $pct%',
                          textAlign: TextAlign.end,
                          maxLines: 1,
                          style: rs,
                        ),
                      ),
                    ],
                  ),
                  SizedBox(
                    width: double.infinity,
                    child: Wrap(
                      alignment: WrapAlignment.end,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: ParfaitSpacing.sm,
                      runSpacing: ParfaitSpacing.xs,
                      children: [
                        restoreBtn,
                        ParfaitButton.quiet(
                          onPressed: close,
                          child: Text(l10n.cancel),
                        ),
                        ParfaitButton.primary(
                          onPressed: () => jumpTo(preview),
                          child: Text(l10n.searchApply),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: ParfaitSpacing.sm,
                        children: [
                          ?_markerSection(onJump: jumpTo),
                          if (chapters.isNotEmpty) ...[
                            const ParfaitDivider(),
                            Text(l10n.novelChapters, style: type.titleSmall),
                            _chapterList(ctx, chapters, onTap: jumpTo),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ).whenComplete(() {
        if (confirmed) return;
        if (preview != initialPage) previewPage(initialPage);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _scrubbingProgress = false;
          if (_anchor != initialAnchor) bilingualPageSettled();
        });
      }),
    );
  }

  double _cachedLabelWidth(BuildContext c, String t, TextStyle s) =>
      LabelFit.measureLabel(
        t,
        LabelFit.paintedStyle(c, DefaultTextStyle.of(c).style.merge(s)),
        MediaQuery.textScalerOf(c),
        Directionality.of(c),
        locale: Localizations.maybeLocaleOf(c),
      ).ceilToDouble();

  Widget? _markerSection({required ValueChanged<int> onJump}) {
    final marker = widget.spec.marker;
    final document = widget.spec.novel.markup;
    if (marker == null || document == null) return null;
    final starts = document.pixivPageStarts;
    final anchor = _readerHandle.displayAnchor?.call() ?? _anchor;
    return _NovelMarkerSection(
      binding: marker,
      pixivPages: starts.length,
      current: switch (anchor) {
        final a? => document.pixivPageOf(a.paragraphId) ?? 1,
        null => 1,
      },
      screenPageOf: (p) => _readerHandle.layout?.call()?.pageIndexForAnchor(
        NovelAnchor(
          paragraphId: starts[math.min(p, starts.length) - 1],
          offset: 0,
        ),
      ),
      onJump: onJump,
    );
  }

  Widget _chapterList(
    BuildContext context,
    List<({String title, int pageIndex})> chapters, {
    required ValueChanged<int> onTap,
  }) {
    final h = MediaQuery.sizeOf(context).height;
    final floor = h < AppBreakpoints.compactHeight
        ? 2 * _NovelChapterList.rowExtent
        : 240.0;
    return _NovelChapterList(
      chapters: chapters,
      current: chapters.lastIndexWhere((c) => c.pageIndex <= _displayPage),
      height: math.min(
        chapters.length * _NovelChapterList.rowExtent,
        math.max(floor, h / 2),
      ),
      onTap: onTap,
    );
  }

  void _showReaderSettings(BuildContext anchorContext) {
    final l10n = anchorContext.l10n;
    var draft = _settings;
    _showReaderSettingsPopover(
      anchorContext: anchorContext,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          void setDraft(NovelReaderSettings next) {
            if (next != draft) setSheetState(() => draft = next);
          }

          void apply(NovelReaderSettings next) {
            setSheetState(() => draft = next);
            _applySettings(next);
          }

          final desktop = useWideOverlay(ctx);
          final parfait = ParfaitTheme.of(ctx);
          final pad = MediaQuery.paddingOf(ctx);
          return SingleChildScrollView(
            padding: pad.add(
              EdgeInsets.fromLTRB(
                ParfaitSpacing.lg,
                desktop ? ParfaitSpacing.lg : 0,
                ParfaitSpacing.lg,
                ParfaitSpacing.xl,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: ParfaitSpacing.sm,
              children: [
                if (desktop)
                  _ReaderSheetHeader(
                    title: l10n.novelReaderSettings,
                    onClose: () => Navigator.of(sheetCtx).pop(),
                  ),
                _SettingsSliderRow(
                  label: l10n.novelFontSize,
                  value: draft.fontSize,
                  valueLabel: '${draft.fontSize.round()}',
                  min: NovelReaderSettings.minFontSize,
                  max: NovelReaderSettings.maxFontSize,
                  divisions: 18,
                  onChanged: (v) =>
                      setDraft(draft.copyWith(fontSize: v.roundToDouble())),
                  onChangeEnd: (v) =>
                      apply(draft.copyWith(fontSize: v.roundToDouble())),
                ),
                _SettingsSliderRow(
                  label: l10n.novelLineHeight,
                  value: draft.lineHeight,
                  valueLabel: draft.lineHeight.toStringAsFixed(1),
                  min: NovelReaderSettings.minLineHeight,
                  max: NovelReaderSettings.maxLineHeight,
                  divisions: 11,
                  onChanged: (v) => setDraft(
                    draft.copyWith(lineHeight: (v * 10).round() / 10),
                  ),
                  onChangeEnd: (v) =>
                      apply(draft.copyWith(lineHeight: (v * 10).round() / 10)),
                ),
                _chipSection(parfait, l10n.novelReadingMode, [
                  for (final (turn, lbl) in [
                    (NovelPageTurn.scroll, l10n.novelPageTurnScroll),
                    (NovelPageTurn.pages, l10n.novelPageTurnPages),
                  ])
                    AppChoiceChip(
                      label: Text(lbl),
                      selected: draft.pageTurn == turn,
                      onSelected: () => apply(draft.copyWith(pageTurn: turn)),
                    ),
                ]),
                _chipSection(parfait, l10n.novelSpreadMode, [
                  for (final (m, lbl) in [
                    (NovelSpreadMode.off, l10n.novelSpreadOff),
                    (NovelSpreadMode.auto, l10n.novelSpreadAuto),
                    (NovelSpreadMode.landscape, l10n.novelSpreadLandscape),
                    (NovelSpreadMode.always, l10n.novelSpreadAlways),
                  ])
                    AppChoiceChip(
                      label: Text(lbl),
                      selected: draft.spreadMode == m,
                      onSelected: () => apply(
                        draft.copyWith(
                          spreadMode: m,
                          pageTurn:
                              m != NovelSpreadMode.off &&
                                  draft.pageTurn == NovelPageTurn.scroll
                              ? NovelPageTurn.pages
                              : null,
                        ),
                      ),
                    ),
                ]),
                _chipSection(parfait, l10n.novelReaderTheme, [
                  for (final (theme, lbl) in [
                    (NovelReaderTheme.system, l10n.novelThemeSystem),
                    (NovelReaderTheme.paper, l10n.novelThemePaper),
                    (NovelReaderTheme.sepia, l10n.novelThemeSepia),
                    (NovelReaderTheme.night, l10n.novelThemeNight),
                  ])
                    AppChoiceChip(
                      avatar: _themeSwatch(ctx, theme),
                      label: Text(lbl),
                      selected: draft.theme == theme,
                      onSelected: () => apply(draft.copyWith(theme: theme)),
                    ),
                ]),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _chipSection(ParfaitThemeData p, String title, List<Widget> chips) =>
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: ParfaitSpacing.xs,
        children: [
          Text(
            title,
            style: p.typography.bodyMedium.copyWith(
              color: p.colors.textPrimary,
            ),
          ),
          Wrap(
            spacing: ParfaitSpacing.sm,
            runSpacing: ParfaitSpacing.xs,
            children: chips,
          ),
        ],
      );

  Widget _themeSwatch(BuildContext context, NovelReaderTheme theme) {
    final bg = novelReaderPalette(theme).background;
    final p = novelReaderPalette(NovelReaderTheme.paper).background!;
    final n = novelReaderPalette(NovelReaderTheme.night).background!;
    final c = ParfaitTheme.colorsOf(context).textPrimary
        .withValues(alpha: 0.25);
    return SizedBox.square(
      dimension: ParfaitSpacing.md,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: bg,
          gradient: bg == null
              ? LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [p, n],
                  stops: const [0.5, 0.5],
                )
              : null,
          border: Border.all(color: c),
        ),
      ),
    );
  }
}

class _ReaderSheetHeader extends StatelessWidget {
  const _ReaderSheetHeader({
    required this.title,
    required this.onClose,
    this.showClose = true,
  });

  final String title;
  final VoidCallback onClose;
  final bool showClose;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final label = Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.typography.titleMedium.copyWith(
        color: theme.colors.textPrimary,
      ),
    );
    if (!showClose) return label;
    return Row(
      children: [
        Expanded(child: label),
        ParfaitButton.iconCircle(
          tooltip: context.l10n.closeButtonTooltip,
          onPressed: onClose,
          icon: UiIcons.close,
          diameter: 36,
        ),
      ],
    );
  }
}

class _SettingsSliderRow extends StatelessWidget {
  const _SettingsSliderRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.valueLabel,
    this.onChangeEnd,
    this.divisions,
  });

  final String label;
  final double value, min, max;
  final String? valueLabel;
  final int? divisions;
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    final text = value.toStringAsFixed(value == value.roundToDouble() ? 0 : 1);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: theme.typography.bodyMedium.copyWith(
                  color: theme.colors.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: ParfaitSpacing.sm),
            Text(
              text,
              textAlign: TextAlign.end,
              style: theme.typography.bodySmall
                  .copyWith(color: theme.colors.textSecondary)
                  .tabular,
            ),
          ],
        ),
        ParfaitSlider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions,
          label: valueLabel,
          onChanged: onChanged,
          onChangeEnd: onChangeEnd,
        ),
      ],
    );
  }
}

enum _ChromeEdge { top, bottom }

/// Sliding chrome bar staying hittable until dismissed, then offstage.
class _ChromeBar extends StatelessWidget {
  const _ChromeBar({
    required this.animation,
    required this.edge,
    required this.shown,
    required this.child,
  });

  final Animation<double> animation;
  final _ChromeEdge edge;
  final bool shown;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final isTop = edge == _ChromeEdge.top;
    final slide = Tween<Offset>(
      begin: Offset(0, isTop ? -1 : 1),
      end: Offset.zero,
    ).chain(CurveTween(curve: MotionTokens.chromeCurve)).animate(animation);
    return Positioned(
      top: isTop ? 0 : null,
      bottom: isTop ? null : 0,
      left: 0,
      right: 0,
      child: Visibility(
        visible: shown,
        maintainState: true,
        child: DirectFadeTransition(
          opacity: animation,
          alwaysIncludeSemantics: true,
          child: SlideTransition(position: slide, child: child),
        ),
      ),
    );
  }
}

/// Progress-sheet chapters list scrolled to [current] on open.
class _NovelChapterList extends StatefulWidget {
  const _NovelChapterList({
    required this.chapters,
    required this.current,
    required this.height,
    required this.onTap,
  });

  static const rowExtent = 48.0;
  final List<({String title, int pageIndex})> chapters;
  final int current;
  final double height;
  final ValueChanged<int> onTap;

  @override
  State<_NovelChapterList> createState() => _NovelChapterListState();
}

class _NovelChapterListState extends State<_NovelChapterList> {
  late final _controller = ScrollController(
    initialScrollOffset: ((widget.current - 1) * _NovelChapterList.rowExtent)
        .clamp(
          0.0,
          widget.chapters.length * _NovelChapterList.rowExtent - widget.height,
        ),
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    return SizedBox(
      height: widget.height,
      child: ListView.builder(
        controller: _controller,
        primary: false,
        itemCount: widget.chapters.length,
        itemBuilder: (context, index) {
          final chapter = widget.chapters[index];
          return ParfaitRow(
            minHeight: _NovelChapterList.rowExtent,
            selected: index == widget.current,
            contentPadding: EdgeInsets.zero,
            title: Text(
              chapter.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Text(
              '${chapter.pageIndex + 1}',
              style: theme.typography.bodySmall
                  .copyWith(color: theme.colors.textSecondary)
                  .tabular,
            ),
            onTap: () => widget.onTap(chapter.pageIndex),
          );
        },
      ),
    );
  }
}

/// Progress-sheet Pixiv bookmark row for adding, jumping, moving, or removing.
class _NovelMarkerSection extends ConsumerWidget {
  const _NovelMarkerSection({
    required this.binding,
    required this.pixivPages,
    required this.current,
    required this.screenPageOf,
    required this.onJump,
  });

  final NovelMarkerBinding binding;
  final int pixivPages, current;
  final int? Function(int pixivPage) screenPageOf;
  final ValueChanged<int> onJump;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final page = ref.watch(binding.page);
    final pending = ref.watch(binding.pending);
    if (page == null && pixivPages <= 1) return const SizedBox.shrink();
    Future<void> write(int? next) async {
      final failed = deferErrorSnackBar(
        context,
        action: l10n.novelMarkerFailed,
      );
      try {
        await binding.write(next);
      } on Object catch (error, stack) {
        failed(error, stack);
      }
    }

    const progress = ParfaitSpinner(size: 18, strokeWidth: 2);
    final screenPage = page == null ? null : screenPageOf(page);
    final theme = ParfaitTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: ParfaitSpacing.sm),
        const ParfaitDivider(),
        if (page == null)
          ParfaitRow(
            enabled: !pending,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(AppIcons.watchLaterAdd),
            title: Text(l10n.novelMarkerAdd),
            trailing: pending ? progress : null,
            onTap: () => unawaited(write(current)),
          )
        else
          ParfaitRow(
            enabled: !pending,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(AppIcons.watchLaterFilled),
            title: Text(l10n.novelMarker),
            trailing: EdgeIconButtons(
              children: [
                if (page != current)
                  ParfaitButton.quiet(
                    onPressed: pending ? null : () => unawaited(write(current)),
                    child: Text(l10n.novelMarkerMove),
                  ),
                if (screenPage != null)
                  Text(
                    '${screenPage + 1}',
                    style: theme.typography.bodySmall
                        .copyWith(color: theme.colors.textSecondary)
                        .tabular,
                  ),
                if (pending)
                  const SizedBox.square(
                    dimension: ParfaitSpacing.touchMin,
                    child: Center(child: progress),
                  )
                else
                  ParfaitButton.iconCircle(
                    tooltip: l10n.novelMarkerDelete,
                    onPressed: () => unawaited(write(null)),
                    icon: AppIcons.watchLaterRemove,
                  ),
              ],
            ),
            onTap: screenPage == null ? null : () => onJump(screenPage),
          ),
      ],
    );
  }
}
