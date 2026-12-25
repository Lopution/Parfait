import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/accessibility/immersive_chrome_policy.dart';
import '../../../app/haptics/app_haptics.dart';
import '../../../app/icons/app_icons.dart';
import '../../../app/icons/ui_icons.dart';
import '../../../app/layout/app_breakpoints.dart';
import '../../../app/motion/hero_chrome.dart' show DirectFadeTransition;
import '../../../app/motion/motion_tokens.dart';
import '../../../app/motion/scroll_hide.dart';
import '../../../app/motion/state_fade.dart';
import '../../../app/navigation/home_shell_metrics.dart';
import '../../../app/navigation/route_animation.dart';
import '../../../app/navigation/route_facade.dart';
import '../../../app/pull_to_refresh.dart';
import '../../../app/ui/chrome/parfait_scaffold.dart';
import '../../../app/ui/controls/parfait_button.dart';
import '../../../app/widgets/app_top_bar.dart';
import '../../../app/widgets/comment_composer.dart';
import '../../../app/widgets/errors/error_details.dart' show showErrorSnackBar;
import '../../../app/widgets/feed/desktop_inspector_scope.dart';
import '../../../app/widgets/feed/feed_states.dart';
import '../../../core/auth/account_store.dart';
import '../../../core/download/download_providers.dart';
import '../../../core/download/download_task.dart' show DownloadEvent;
import '../../../core/entity/illust_entity.dart';
import '../../../core/entity/illust_store.dart';
import '../../../core/illust/illust_detail_controller.dart';
import '../../../core/illust/illust_download_controller.dart';
import '../../../core/settings/appearance_providers.dart';
import '../../../core/settings/settings_controller.dart';
import '../../../l10n/context.dart';
import '../illust_actions.dart';
import 'illust_detail_menu.dart';
import 'illust_detail_scroll.dart';
import 'illust_detail_shells.dart';
import 'related_illusts_section.dart';
import 'widgets/detail_action_bar.dart';
import 'widgets/detail_comment_layer.dart';
import 'widgets/detail_keyboard_shortcuts.dart';
import 'widgets/detail_overlay_frame.dart';
import 'widgets/illust_detail_skeleton.dart';

export '../../../app/widgets/feed/desktop_inspector_scope.dart'
    show IllustEmbeddedBackController;
export 'illust_detail_scroll.dart' show detailFirstImageFrame;

class IllustDetailPage extends ConsumerStatefulWidget {
  const IllustDetailPage({
    super.key,
    required this.illustId,
    this.initialEntity,
    this.heroScope = 'feed',
    this.heroImageUrl,
    this.heroImageDecodeWidth,
    this.embeddedInspector = false,
    this.onCloseInspector,
    this.onOpenFullStage,
    this.embeddedBackController,
  });

  final int illustId;
  final IllustEntity? initialEntity;
  final String heroScope;
  final String? heroImageUrl;

  /// The feed card's decode width for [heroImageUrl] — decoding the hero
  /// phase at this width reuses the feed's decoded cache entry, so the
  /// landing frame does not re-decode the same file at screen width.
  final int? heroImageDecodeWidth;

  /// True when hosted inside the desktop side inspector rather than a route.
  final bool embeddedInspector;
  final VoidCallback? onCloseInspector;
  final ValueChanged<IllustEntity>? onOpenFullStage;
  final IllustEmbeddedBackController? embeddedBackController;

  @override
  ConsumerState<IllustDetailPage> createState() => _IllustDetailPageState();
}

class _IllustDetailPageState extends ConsumerState<IllustDetailPage>
    with TickerProviderStateMixin {
  final IllustDetailScrollController _scroll = IllustDetailScrollController();

  /// Pages picked in download-selection mode; `null` when the mode is off.
  Set<int>? _selectedPages;

  late final AnimationController _barVisibility = AnimationController(
    vsync: this,
    value: widget.embeddedInspector || widget.heroImageUrl == null ? 1 : 0,
  );
  final _scrollHide = ScrollHideTracker();
  bool _composing = false, _touchExploration = false, _autoHideChrome = true;
  final _composerKey = GlobalKey<CommentComposerState>();
  late final AnimationController _topBarEntrance = AnimationController(
    vsync: this,
    value: widget.embeddedInspector || widget.heroImageUrl == null ? 1 : 0,
  );
  Animation<double>? _routeAnimation;
  bool _entered = false,
      _blockMode = false,
      _pagesExpanded = false,
      _collapsing = false;
  late final AnimationController _layoutFade = AnimationController(
    vsync: this,
    value: 1,
  );
  late final Animation<double> _layoutFadeOpacity = Tween(
    begin: 0.55,
    end: 1.0,
  ).animate(_layoutFade);
  StreamSubscription<DownloadEvent>? _downloadEvents;

  @override
  void initState() {
    super.initState();
    _autoHideChrome = ref.read(autoHideFloatingChromeProvider);
    widget.embeddedBackController?.handler = _handleEmbeddedBack;
    _scroll.attachViewerSync(
      getIllustId: () => widget.illustId,
      getContext: () => context,
      isMounted: () => mounted,
      getEntity: () => mounted
          ? _entityOf(ref.read(illustDetailControllerProvider(widget.illustId)))
          : null,
      isPagesExpanded: () => _pagesExpanded,
      onExpandPages: _expandPages,
    );
    _downloadEvents = ref.read(downloadManagerProvider).events.listen((event) {
      if (mounted &&
          _downloadMode &&
          event.snapshot.illustId == widget.illustId) {
        setState(() {});
      }
    });
  }

  @override
  void didUpdateWidget(IllustDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.embeddedBackController != widget.embeddedBackController) {
      if (oldWidget.embeddedBackController?.handler == _handleEmbeddedBack) {
        oldWidget.embeddedBackController?.handler = null;
      }
      widget.embeddedBackController?.handler = _handleEmbeddedBack;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _barVisibility.duration = MotionTokens.resolve(
      context,
      MotionTokens.chrome,
    );
    _touchExploration = pinsImmersiveChromeForAccessibility(context);
    if (_touchExploration && !_downloadMode && !_composing) {
      _barVisibility.value = 1;
    }
    _topBarEntrance.duration = MotionTokens.resolve(
      context,
      MotionTokens.chrome,
    );
    // Reduced motion turned on mid-fade lands the page at once (MOTION-02).
    if (_layoutFade.value < 1 &&
        MotionTokens.resolve(context, MotionTokens.branchSwitch) ==
            Duration.zero) {
      _layoutFade.value = 1;
    }
    final route = RouteAnimationScope.of(context);
    if (!identical(route, _routeAnimation)) {
      _routeAnimation?.removeStatusListener(_onRouteStatus);
      _routeAnimation = route?..addStatusListener(_onRouteStatus);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _onRouteStatus(_routeAnimation?.status ?? AnimationStatus.completed);
        }
      });
    }
    _syncTwoPaneTransitionIfNeeded();
  }

  /// Handles breakpoint crossings in `didChangeDependencies` (where
  /// `HomeShellChrome` and `MediaQuery` changes notify) so `build()` never
  /// triggers layout-fade animations or schedules scroll-sync side effects.
  void _syncTwoPaneTransitionIfNeeded() {
    final async = ref.read(illustDetailControllerProvider(widget.illustId));
    final entity = _entityOf(async);
    if (entity == null || !_rendersContent(async, entity)) return;
    final layout = IllustFirstImageLayout.of(
      context,
      entity,
      expanded: _pagesExpanded,
      embeddedInspector: widget.embeddedInspector,
    );
    if (_scroll.syncTwoPaneTransition(
      context: context,
      entity: entity,
      layout: layout,
      isMounted: () => mounted,
      isPagesExpanded: () => _pagesExpanded,
      onExpandPages: _expandPages,
    )) {
      _fadeLayoutIn(context);
    }
  }

  @override
  void dispose() {
    if (widget.embeddedBackController?.handler == _handleEmbeddedBack) {
      widget.embeddedBackController?.handler = null;
    }
    unawaited(_downloadEvents?.cancel());
    _scroll.dispose();
    _barVisibility.dispose();
    _routeAnimation?.removeStatusListener(_onRouteStatus);
    _topBarEntrance.dispose();
    _layoutFade.dispose();
    super.dispose();
  }

  bool _handleEmbeddedBack() {
    if (_composing) {
      final composer = _composerKey.currentState;
      composer == null ? _closeComposer() : composer.dismiss();
      return true;
    }
    if (_downloadMode) {
      _exitDownloadMode();
      return true;
    }
    if (_blockMode) {
      setState(() => _blockMode = false);
      return true;
    }
    return false;
  }

  void _onRouteStatus(AnimationStatus status) {
    if (_entered) return;
    if (status != AnimationStatus.forward && !status.isCompleted) return;
    _entered = true;
    _topBarEntrance.forward();
    if (!_touchExploration) {
      slideChrome(context, _barVisibility, hidden: false);
    }
  }

  void _fadeLayoutIn(BuildContext context) {
    final duration = MotionTokens.resolve(context, MotionTokens.branchSwitch);
    if (duration == Duration.zero) {
      _layoutFade.value = 1;
      return;
    }
    if (_layoutFade.value >= 1) _layoutFade.value = 0;
    unawaited(
      _layoutFade.animateTo(
        1,
        duration: duration,
        curve: MotionTokens.branchSwitchCurve,
      ),
    );
  }

  Future<void> _collapsePages(double firstPageEnd) async {
    if (_collapsing) return;
    _collapsing = true;
    try {
      await _scroll.clampForCollapse(context, firstPageEnd);
      if (!mounted || _downloadMode) return;
      final pos = _scroll.narrowScroll;
      if (pos.hasClients && pos.offset > firstPageEnd) {
        pos.jumpTo(firstPageEnd);
      }
      setState(() => _pagesExpanded = false);
      _scroll.schedulePostLayoutSync();
    } finally {
      _collapsing = false;
    }
  }

  void _jumpToPage(IllustEntity entity, int page) {
    _scroll.imageIndex = page;
    unawaited(
      _scroll.revealPage(
        page,
        getContext: () => context,
        isMounted: () => mounted,
        entity: entity,
        isPagesExpanded: () => _pagesExpanded,
        onExpandPages: _expandPages,
        allowFirstPage: true,
      ),
    );
  }

  void _expandPagesFromSlot(double removedBand) {
    _scroll.compensateExpandedSlot(removedBand);
    _expandPages();
  }

  void _expandPages() {
    setState(() => _pagesExpanded = true);
    _scroll.schedulePostLayoutSync();
  }

  void _toggleBlockMode() => setState(() => _blockMode = !_blockMode);

  bool _onScrollNotification(ScrollNotification notification) {
    if (!_touchExploration &&
        !_downloadMode &&
        !_composing &&
        _autoHideChrome) {
      final hide = _scrollHide.update(
        notification,
        _barVisibility,
        travel: DetailActionBar.restingExtent(context),
      );
      if (hide != null) slideChrome(context, _barVisibility, hidden: hide);
    }
    final metrics = notification.metrics;
    if (metrics.maxScrollExtent > 0 &&
        metrics.pixels >= metrics.maxScrollExtent - 500) {
      final related = relatedIllustControllerProvider(widget.illustId);
      if (ref.read(related.exists) &&
          ref.read(related).value?.isAllHidden == false) {
        unawaited(ref.read(related.notifier).loadMore());
      }
    }
    return false;
  }

  bool get _downloadMode => _selectedPages != null;

  void _openComposer(CommentComposerInputState surface) {
    final signedIn =
        ref.read(accountStoreProvider).value?.usableCurrent != null;
    if (!signedIn) {
      unawaited(openLogin(context));
      return;
    }
    if (!_composing) {
      setState(() => _composing = true);
      slideChrome(context, _barVisibility, hidden: true);
    }
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _composerKey.currentState?.open(surface),
    );
  }

  void _closeComposer() {
    if (!_composing || !mounted) return;
    setState(() => _composing = false);
    if (!_downloadMode) slideChrome(context, _barVisibility, hidden: false);
  }

  void _enterDownloadMode() {
    if (_downloadMode) return;
    AppHaptics.confirm();
    setState(() {
      _selectedPages = <int>{};
      _pagesExpanded = true;
    });
    _scroll.schedulePostLayoutSync();
    slideChrome(context, _barVisibility, hidden: true);
  }

  void _exitDownloadMode() {
    if (!_downloadMode) return;
    AppHaptics.select();
    setState(() => _selectedPages = null);
    slideChrome(context, _barVisibility, hidden: false);
  }

  void _togglePageSelected(int index) {
    final selected = _selectedPages;
    if (selected == null) return;
    AppHaptics.select();
    setState(() {
      if (!selected.remove(index)) selected.add(index);
    });
  }

  void _selectAllPages(IllustEntity entity) {
    if (_selectedPages == null) return;
    AppHaptics.select();
    setState(() {
      _selectedPages = {for (var i = 0; i < entity.pageCount; i++) i};
    });
  }

  Future<void> _submitSelection(IllustEntity entity) async {
    final selected = _selectedPages;
    if (selected == null || selected.isEmpty) return;
    final download = ref.read(illustDownloadControllerProvider);
    try {
      for (final index in selected.toList()..sort()) {
        await download.download(entity, index);
      }
    } catch (error) {
      if (!mounted) return;
      AppHaptics.error();
      showErrorSnackBar(
        context,
        action: context.l10n.downloadSubmissionFailed,
        error: error,
      );
      return;
    }
    if (!mounted) return;
    showDownloadSubmittedSnackBar(context);
    setState(() => _selectedPages = null);
    if (!_composing) slideChrome(context, _barVisibility, hidden: false);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(autoHideFloatingChromeProvider, (_, autoHide) {
      _autoHideChrome = autoHide;
      if (!autoHide) {
        _scrollHide.reset();
        if (!_downloadMode && !_composing) {
          slideChrome(context, _barVisibility, hidden: false);
        }
      }
    });
    ref.listen<AsyncValue<IllustDetailState>>(
      illustDetailControllerProvider(widget.illustId),
      (_, next) {
        final entity = _entityOf(next);
        if (entity != null && _rendersContent(next, entity)) {
          _syncTwoPaneTransitionIfNeeded();
        }
      },
    );
    final async = ref.watch(illustDetailControllerProvider(widget.illustId));
    final entity = _entityOf(async);
    final twoPane =
        !widget.embeddedInspector &&
        AppBreakpoints.useTwoPaneDetailOf(
          context,
          HomeShellChrome.contentSizeOf(context),
        );
    final rendersContent = entity != null && _rendersContent(async, entity);
    final hideTwoPaneAppBar = !_downloadMode && twoPane && rendersContent;
    final hideInspectorAppBar =
        !_downloadMode && widget.embeddedInspector && rendersContent;
    final immersive =
        !widget.embeddedInspector &&
        !twoPane &&
        (entity == null ? async.isLoading : rendersContent);
    return PopScope(
      canPop:
          widget.embeddedBackController != null ||
          (!_downloadMode && !_composing && !_blockMode),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _handleEmbeddedBack();
      },
      child: RefreshActionAnchor(
        onRefresh: () => ref
            .read(illustDetailControllerProvider(widget.illustId).notifier)
            .reload(),
        child: _wrapNarrowPrimaryScroll(
          enabled: !twoPane && !widget.embeddedInspector,
          child: ParfaitScaffold(
            resizeToAvoidBottomInset: false,
            extendBodyBehindAppBar: immersive,
            appBar: hideTwoPaneAppBar || hideInspectorAppBar
                ? null
                : _downloadMode && entity != null
                ? buildIllustDetailSelectionAppBar(
                    context,
                    selectedCount: _selectedPages?.length ?? 0,
                    onClose: _exitDownloadMode,
                    onSelectAll: () => _selectAllPages(entity),
                    onSubmit: (_selectedPages?.isEmpty ?? true)
                        ? null
                        : () => unawaited(_submitSelection(entity)),
                  )
                : _buildAppBar(
                    context,
                    async,
                    immersive: immersive,
                    twoPane: twoPane,
                  ),
            body: () {
              final body = async.when(
                loading: () => switch (_snapshotEntity()) {
                  final snapshot? => _buildContent(context, snapshot),
                  null => const IllustDetailSkeleton(),
                },
                error: (Object error, StackTrace _) =>
                    _errorView(context, error),
                data: (state) => switch (state) {
                  IllustDetailRestricted(:final entity) => FeedEmpty(
                    icon: AppIcons.eyeOff,
                    title: context.l10n.illustDetailRestricted(entity.id),
                  ),
                  IllustDetailNotFound() => FeedEmpty(
                    icon: AppIcons.searchOff,
                    title: context.l10n.illustDetailNotFound,
                  ),
                  IllustDetailReady(:final entity) => _buildContent(
                    context,
                    entity,
                    detailReady: true,
                  ),
                  IllustDetailError(:final error, :final snapshot) =>
                    _errorOrSnapshot(context, error, snapshot),
                },
              );
              return StateFade(kind: body is IllustDetailSkeleton, child: body);
            }(),
          ),
        ),
      ),
    );
  }

  Widget _wrapNarrowPrimaryScroll({
    required bool enabled,
    required Widget child,
  }) => enabled
      ? PrimaryScrollController(
          controller: _scroll.narrowScroll,
          automaticallyInheritForPlatforms: const {},
          child: child,
        )
      : child;

  bool _rendersContent(
    AsyncValue<IllustDetailState> async,
    IllustEntity? entity,
  ) =>
      entity != null &&
      async.value is! IllustDetailRestricted &&
      async.value is! IllustDetailNotFound;

  PreferredSizeWidget _buildAppBar(
    BuildContext context,
    AsyncValue<IllustDetailState> async, {
    required bool immersive,
    required bool twoPane,
  }) {
    final entity = _entityOf(async);
    final rendersContent = _rendersContent(async, entity);
    if (widget.embeddedInspector) {
      return buildIllustDetailInspectorAppBar(
        context,
        entity: entity,
        moreMenu: entity == null
            ? null
            : _buildMoreMenu(
                entity,
                rendersContent: rendersContent,
                includeShare: true,
                includeInfoJump: false,
              ),
        onOpenFullStage: widget.onOpenFullStage,
        onCloseInspector: widget.onCloseInspector,
      );
    }
    final isModalOverlay = DetailOverlayFrame.isActiveOf(context);
    return AppTopBar(
      automaticallyImplyLeading: !isModalOverlay,
      title: SelectionContainer.disabled(
        child: Text(
          immersive && entity != null
              ? entity.title
              : context.l10n.illustDetailTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      immersion: immersive ? _scroll.immersion : null,
      overArtwork:
          entity == null ||
          IllustFirstImageLayout.of(
            context,
            entity,
            expanded: _pagesExpanded,
          ).artworkUnderBar,
      entrance: immersive ? _topBarEntrance : null,
      actions: [
        if (entity != null && (!twoPane || !rendersContent))
          _buildMoreMenu(
            entity,
            rendersContent: rendersContent,
            includeShare: true,
            includeInfoJump: !twoPane,
          ),
        if (isModalOverlay && (!twoPane || !rendersContent))
          ParfaitButton.iconCircle(
            tooltip: context.l10n.closeButtonTooltip,
            icon: UiIcons.close,
            onPressed: () => unawaited(Navigator.maybePop(context)),
          ),
      ],
    );
  }

  Widget _buildMoreMenu(
    IllustEntity entity, {
    required bool rendersContent,
    required bool includeShare,
    required bool includeInfoJump,
  }) => buildIllustDetailMoreMenu(
    context: context,
    ref: ref,
    entity: entity,
    rendersContent: rendersContent,
    includeShare: includeShare,
    includeInfoJump: includeInfoJump,
    onSelectPages: _enterDownloadMode,
    onInfoJump: () => unawaited(_scroll.scrollToInfo(isMounted: () => mounted)),
  );

  Widget _buildContent(
    BuildContext context,
    IllustEntity entity, {
    bool detailReady = false,
  }) {
    final detailQuality = ref.watch(detailQualityProvider);
    String? detailUrlFor(int index) =>
        detailReady ? entity.detailUrlAt(index, detailQuality) : null;

    final layout = IllustFirstImageLayout.of(
      context,
      entity,
      expanded: _pagesExpanded,
      embeddedInspector: widget.embeddedInspector,
    );
    _scroll.syncContentMetrics(
      trackPages: !entity.isUgoira && entity.pageCount > 1,
      useTwoPane: layout.useTwoPane,
      topChrome: layout.topChrome,
      immersionStart: layout.immersionStart,
    );

    final metaSlivers = buildIllustDetailMetaSlivers(
      context,
      illustId: widget.illustId,
      entity: entity,
      infoAnchorKey: _scroll.infoAnchorKey,
      blockMode: _blockMode,
      onToggleBlockMode: _toggleBlockMode,
      onCompose: _openComposer,
      twoPane: layout.useTwoPane,
      embeddedInspector: widget.embeddedInspector,
    );
    final composerLayer = _composing
        ? Positioned.fill(
            child: SelectionContainer.disabled(
              child: DetailCommentLayer(
                illustId: widget.illustId,
                composerKey: _composerKey,
                onClose: _closeComposer,
              ),
            ),
          )
        : null;

    final Widget layoutBody;
    if (layout.useTwoPane) {
      layoutBody = IllustDetailTwoPaneShell(
        entity: entity,
        detailUrlFor: detailUrlFor,
        downloadMode: _downloadMode,
        selectedPages: _selectedPages ?? const <int>{},
        onToggleSelect: _togglePageSelected,
        onLongPress: _enterDownloadMode,
        heroScope: widget.heroScope,
        initialPage: _scroll.imageIndex,
        onPageChanged: (page) => _scroll.imageIndex = page,
        heroImageUrl: widget.heroImageUrl,
        heroImageDecodeWidth: widget.heroImageDecodeWidth,
        inspectorHeader: DetailInspectorHeader(
          entity: entity,
          moreMenu: _buildMoreMenu(
            entity,
            rendersContent: true,
            includeShare: false,
            includeInfoJump: false,
          ),
        ),
        metaScrollController: _scroll.metaScroll,
        metaSlivers: metaSlivers,
        onScrollNotification: _onScrollNotification,
        composerLayer: composerLayer,
      );
    } else {
      final imageSlivers = buildIllustDetailImageSlivers(
        entity: entity,
        layout: layout,
        scroll: _scroll,
        heroScope: widget.heroScope,
        heroImageUrl: widget.heroImageUrl,
        heroImageDecodeWidth: widget.heroImageDecodeWidth,
        detailReady: detailReady,
        detailUrlFor: detailUrlFor,
        downloadMode: _downloadMode,
        selectedPages: _selectedPages,
        pagesExpanded: _pagesExpanded,
        onTogglePageSelected: _togglePageSelected,
        onEnterDownloadMode: _enterDownloadMode,
        onCollapsePages: () => unawaited(_collapsePages(layout.firstPageEnd)),
        onExpandPages: () =>
            _expandPagesFromSlot(layout.alone - layout.natural),
      );
      final singleColumn = IllustDetailSingleColumnScroll(
        entity: entity,
        scrollController: _scroll.narrowScroll,
        slivers: [...imageSlivers, ...metaSlivers],
        onScrollNotification: _onScrollNotification,
        downloadMode: _downloadMode,
        forceSelectionArea: widget.embeddedInspector,
        topChrome: layout.topChrome,
        topVisiblePage: _scroll.topVisiblePage,
        pagesToggleOnScreen: _scroll.pagesToggleOnScreen,
        canCollapseFromPill: layout.collapsible && _pagesExpanded,
        onCollapsePages: () => unawaited(_collapsePages(layout.firstPageEnd)),
        onJumpToPage: (page) => _jumpToPage(entity, page),
      );
      layoutBody = widget.embeddedInspector
          ? IllustDetailEmbeddedInspectorShell(
              downloadMode: _downloadMode,
              header: DetailEmbeddedInspectorHeader(
                entity: entity,
                moreMenu: _buildMoreMenu(
                  entity,
                  rendersContent: true,
                  includeShare: false,
                  includeInfoJump: true,
                ),
                onOpenFullStage: widget.onOpenFullStage,
                onCloseInspector: widget.onCloseInspector,
              ),
              body: singleColumn,
              composerLayer: composerLayer,
            )
          : IllustDetailNarrowShell(
              entity: entity,
              body: singleColumn,
              barVisibility: _barVisibility,
              onDownloadAll: () =>
                  unawaited(downloadAllIllustPages(context, ref, entity)),
              composerLayer: composerLayer,
            );
    }

    return IllustDetailHistoryScope(
      entity: entity,
      child: DetailKeyboardShortcuts(
        entity: entity,
        activePage: () => _scroll.imageIndex,
        child: DirectFadeTransition(
          key: const ValueKey('detail-layout-fade'),
          opacity: _layoutFadeOpacity,
          child: layoutBody,
        ),
      ),
    );
  }

  IllustEntity? _entityOf(AsyncValue<IllustDetailState> async) =>
      switch (async.value) {
        IllustDetailReady(:final entity) ||
        IllustDetailRestricted(:final entity) => entity,
        IllustDetailError(:final snapshot) => snapshot ?? _snapshotEntity(),
        _ => _snapshotEntity(),
      };

  IllustEntity? _snapshotEntity() =>
      ref.read(illustStoreProvider).get(widget.illustId) ??
      widget.initialEntity;

  Widget _errorView(BuildContext context, Object error) => FeedError(
    title: context.l10n.illustDetailLoadFailed,
    error: error,
    retryLabel: context.l10n.retry,
    onRetry: () => ref
        .read(illustDetailControllerProvider(widget.illustId).notifier)
        .reload(),
  );

  Widget _errorOrSnapshot(
    BuildContext context,
    Object error,
    IllustEntity? snapshot,
  ) => switch (snapshot ?? _snapshotEntity()) {
    final entity? => _buildContent(context, entity),
    null => _errorView(context, error),
  };
}
