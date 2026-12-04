import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../app/clipboard.dart';
import '../../../app/navigation/route_animation.dart';
import '../../../app/pixiv_image.dart';
import '../../../app/motion/hero_transition.dart';
import '../../../app/theme/func_tokens.dart';
import '../../../app/widgets/app_spinner.dart';
import '../../../app/widgets/display_actions.dart';
import '../../../app/widgets/errors/error_details.dart';
import '../../../app/widgets/feed/feed_states.dart';
import '../../../core/entity/illust_entity.dart';
import '../../../core/entity/illust_store.dart';
import '../../../core/errors/error_category.dart';
import '../../../core/network/api_error.dart';
import '../../../core/network/pixiv_http_client.dart';
import '../../../core/share/share_service.dart';
import '../../../core/ugoira/ugoira_cache.dart';
import '../../../core/ugoira/ugoira_decoder.dart';
import '../../../core/ugoira/ugoira_providers.dart';
import '../../../core/ugoira/ugoira_repository.dart';
import '../../../core/ugoira/ugoira_scheduler.dart';
import '../../../core/ugoira/ugoira_zip.dart';
import '../../../app/widgets/app_snack_bar.dart';
import '../../../l10n/context.dart';
import '../../../app/theme/func_semantic_tokens.dart';
import '../../../app/ui/theme/material_host_adapter.dart';
import '../../../app/ui/ui.dart';
import '../../../app/icons/app_icons.dart';
import '../../../app/icons/ui_icons.dart';
import 'widgets/ugoira_speed_button.dart';
import 'ugoira_export_action.dart';

/// Inline beta56-compatible Ugoira surface. The cover, play affordance and
/// paused overlay stay in the detail page; ZIP/decode/export resources are
/// owned by this widget and are torn down on route/lifecycle changes.
class UgoiraViewer extends ConsumerStatefulWidget {
  const UgoiraViewer({
    super.key,
    required this.illustId,
    required this.previewUrl,
    required this.width,
    required this.height,
    this.heroTag,
    this.flightShuttleBuilder,
    this.heroImageUrl,
    this.heroDecodeWidth,
    this.heroTier,
    this.detailUrl,
    this.heroPopUrl,
    this.heroPopDecodeWidth,
    this.tier,
  });

  final int illustId;

  /// Always-available fallback URL ([IllustEntity.imageUrls.large]); the
  /// cover only reaches it once the Hero hand-off phase is over and no
  /// detail-tier URL exists.
  final String previewUrl;

  /// Detail-quality URL once the detail payload is merged — same role as
  /// [DetailPageImage.detailUrl].
  final String? detailUrl;

  /// Feed-provided preview URL for the opening Hero hand-off. While the
  /// route transition is running the cover must stay on this exact cache
  /// entry — switching to the detail URL mid-flight leaves the shuttle on
  /// the grey placeholder until a fresh screen-width decode finishes.
  final String? heroImageUrl;

  /// The quality tier [heroImageUrl] represents.
  final IllustImageTier? heroTier;

  /// The quality tier the non-hero cover URL represents — feeds the
  /// per-(work,page) tier registry so later higher-tier requests can serve
  /// from cache.
  final IllustImageTier? tier;
  final int width;
  final int height;
  final Object? heroTag;
  final HeroFlightShuttleBuilder? flightShuttleBuilder;

  /// Decode width of the feed image that opened this detail route. Keeping
  /// the first Hero frame at that width lets the existing card texture travel
  /// into the detail page without a second large texture upload.
  final int? heroDecodeWidth;

  /// Lightweight destination texture used only during a reverse Hero flight.
  /// Keeping it separate from the animated cover prevents a decoded frame or
  /// original-sized upload from replacing the destination card mid-flight.
  final String? heroPopUrl;
  final int? heroPopDecodeWidth;

  @override
  ConsumerState<UgoiraViewer> createState() => _UgoiraViewerState();
}

class _UgoiraViewerState extends ConsumerState<UgoiraViewer>
    with WidgetsBindingObserver {
  UgoiraAsset? _asset;
  UgoiraFrameCache<ui.Image>? _cache;
  UgoiraScheduler? _scheduler;
  CancelToken? _loadCancelToken;
  Future<void>? _loadFuture;
  Future<void>? _decodeFuture;
  int? _decodeIndex;

  /// Frame indexes that failed decoding in the current archive.  A failed
  /// frame must not be retried on every scheduler tick: doing so used to
  /// produce a rapid pause/resume loop (and apparent frame corruption) while
  /// the ZIP was still being decoded.
  final Set<int> _failedFrames = <int>{};
  _UgoiraFailure? _failure;
  var _loading = false;
  var _frameReady = false;
  var _playRequested = false;
  var _visible = true;
  var _appResumed = true;
  int? _lastFrameIndex;
  var _disposed = false;
  final FocusNode _focusNode = FocusNode();
  bool _hovered = false;
  bool _focused = false;
  double _speed = 1.0;

  /// Same hand-off guard as DetailPageImage: detail data can land while the
  /// route is still flying. The cover keeps the feed preview URL (and its
  /// card-width decode) until the transition completes, then upgrades
  /// gaplessly. Without this the first frame after landing is a fresh
  /// screen-width decode and the shuttle spends the flight on grey.
  bool _routeTransitionComplete = true;
  Animation<double>? _routeAnimation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
  }

  bool _handleKeyEvent(KeyEvent event) {
    final key = event.logicalKey;
    final isActivate =
        key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter;
    if (_disposed || !mounted || event is! KeyDownEvent || !isActivate) {
      return false;
    }
    if (!TickerMode.valuesOf(context).enabled) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    if (!_hovered && !_focusNode.hasFocus) return false;
    if (primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>() !=
        null) {
      return false;
    }
    _togglePlayback();
    return true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animation = RouteAnimationScope.of(context);
    if (identical(animation, _routeAnimation)) return;
    _routeAnimation?.removeStatusListener(_handleRouteAnimationStatus);
    _routeAnimation = animation;
    if (animation == null || animation.status == AnimationStatus.completed) {
      _routeTransitionComplete = true;
    } else {
      _routeTransitionComplete = false;
      animation.addStatusListener(_handleRouteAnimationStatus);
    }
  }

  void _handleRouteAnimationStatus(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.completed && !_routeTransitionComplete) {
      setState(() => _routeTransitionComplete = true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final scheduler = _scheduler;
    if (state == AppLifecycleState.resumed) {
      _appResumed = true;
      if (scheduler != null) unawaited(_startPlaybackIfReady(scheduler));
    } else {
      _appResumed = false;
      scheduler?.stop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final exportState = ref.watch(
      ugoiraExportControllerProvider.select((m) => m[widget.illustId]),
    );
    final scheduler = _scheduler;
    final cache = _cache;
    final currentImage = _currentImage(scheduler, cache);
    final aspectRatio = widget.width > 0 && widget.height > 0
        ? widget.width / widget.height
        : 1.0;

    return VisibilityDetector(
      key: ValueKey('ugoira-${widget.illustId}'),
      onVisibilityChanged: (info) {
        if (_disposed) return;
        final activeScheduler = _scheduler;
        _visible = info.visibleFraction > 0;
        if (activeScheduler == null) return;
        if (!_visible) {
          activeScheduler.stop();
        } else {
          unawaited(_startPlaybackIfReady(activeScheduler));
        }
      },
      child: MouseRegion(
        onEnter: (_) => _hovered = true,
        onExit: (_) => _hovered = false,
        child: Focus(
          focusNode: _focusNode,
          onFocusChange: (focused) => setState(() => _focused = focused),
          child: Semantics(
            button: true,
            label: (scheduler?.isPlaying ?? false)
                ? context.l10n.ugoiraPause
                : context.l10n.ugoiraPlay,
            onTap: _togglePlayback,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _togglePlayback,
              onLongPress: () {},
              onSecondaryTapUp: _openContextMenu,
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  border: _focused
                      ? Border.all(
                          color: ParfaitTheme.colorsOf(context).focusRing,
                          width: 2,
                        )
                      : null,
                ),
                child: AspectRatio(
                  aspectRatio: aspectRatio,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      _buildCover(currentImage),
                      if (_loading)
                        const FeedLoading()
                      else if (_failure case final failure?)
                        _ErrorOverlay(
                          failure: failure,
                          onRetry: _togglePlayback,
                        )
                      else if (scheduler == null || !scheduler.isPlaying)
                        const _PlayOverlay(),
                      PositionedDirectional(
                        start: 7,
                        bottom: 7,
                        child: DecoratedBox(
                          decoration: const ShapeDecoration(
                            shape: RoundedSuperellipseBorder(
                              borderRadius: FuncShape.control,
                            ),
                            color: FuncTokens.imageControl,
                          ),
                          child: const Icon(
                            AppIcons.ugoira,
                            color: FuncTokens.white,
                            size: 30,
                          ),
                        ),
                      ),
                      PositionedDirectional(
                        start: 40,
                        bottom: 0,
                        child: UgoiraSpeedButton(
                          speed: _speed,
                          onSelected: _setSpeed,
                        ),
                      ),
                      if (_asset != null)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: IgnorePointer(
                            child: SizedBox(
                              height: 3,
                              child: ColoredBox(
                                color: const Color(0x61000000),
                                child: Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: FractionallySizedBox(
                                    widthFactor: _playbackProgress(
                                      _asset,
                                      scheduler,
                                    ),
                                    heightFactor: 1,
                                    child: ColoredBox(
                                      color: ParfaitTheme.colorsOf(
                                        context,
                                      ).accentGraphic,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      // Always-visible GIF export entry backed by the app-level
                      // controller: works on demand before playback starts and
                      // exposes live progress + cancel across detail re-entries.
                      Positioned(
                        right: 7,
                        bottom: 7,
                        child: _ExportButton(
                          exportState: exportState,
                          onExport: _export,
                          onCancel: _cancelExport,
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
    );
  }

  Widget _buildCover(ui.Image? currentImage) {
    // Keep the network cover mounted even after a decoded GIF frame appears.
    // Apart from avoiding a blank frame when playback is starting/stopping,
    // this makes preview URL changes use the same gapless PixivImage path as
    // still and multi-page works. The decoded frame simply paints above the
    // cover while it is available.
    // Hero hand-off phase: while the route is flying (or the detail payload
    // has not produced a URL yet) the cover stays on the feed card's URL at
    // the feed card's decode width — the exact decoded cache entry. A cached
    // detail otherwise promotes the cover to the detail tier mid-flight and
    // the shuttle renders the grey placeholder until that decode lands.
    final onHeroPhase =
        widget.heroImageUrl != null &&
        (widget.detailUrl == null || !_routeTransitionComplete);
    final coverUrl = onHeroPhase
        ? widget.heroImageUrl!
        : (widget.detailUrl ?? widget.previewUrl);
    final image = Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: PixivImage.hero(
            coverUrl,
            tag: widget.heroTag,
            fit: BoxFit.fitWidth,
            tierKey: '${widget.illustId}_0',
            tier: onHeroPhase ? widget.heroTier : widget.tier,
            // A recorded higher tier must not replace the feed URL during
            // the flight — the upgrade would point at an undecoded entry.
            tierUpgrade: !onHeroPhase,
            decodeWidth: onHeroPhase ? widget.heroDecodeWidth : null,
          ),
        ),
        if (currentImage != null)
          Positioned.fill(
            child: RawImage(
              image: currentImage,
              fit: BoxFit.fitWidth,
              width: double.infinity,
            ),
          ),
      ],
    );
    final tag = widget.heroTag;
    if (tag == null) return image;
    final popUrl = widget.heroPopUrl;
    final popChild = popUrl == null
        ? null
        : SizedBox.expand(
            child: PixivImage.detail(
              popUrl,
              fit: BoxFit.fitWidth,
              transitionKey: tag,
              decodeWidth: widget.heroPopDecodeWidth,
              tierUpgrade: false,
            ),
          );
    final curve = illustHeroCurve(context);
    return Hero(
      tag: tag,
      curve: curve,
      reverseCurve: curve,
      createRectTween: illustHeroRectTween,
      flightShuttleBuilder: widget.flightShuttleBuilder,
      child: IllustHeroFlightChild(
        popChild: popChild,
        child: ClipRSuperellipse(borderRadius: FuncShape.card, child: image),
      ),
    );
  }

  ui.Image? _currentImage(
    UgoiraScheduler? scheduler,
    UgoiraFrameCache<ui.Image>? cache,
  ) {
    if (scheduler == null || cache == null) return null;
    final current = cache.get(scheduler.currentIndex);
    if (current != null) {
      _lastFrameIndex = scheduler.currentIndex;
      return current;
    }
    final previousIndex = _lastFrameIndex;
    return previousIndex == null ? null : cache.get(previousIndex);
  }

  void _togglePlayback() {
    if (_disposed) return;
    if (_failure != null) {
      _playRequested = true;
      unawaited(_loadAndPlay());
      return;
    }
    final scheduler = _scheduler;
    if (scheduler == null || !_frameReady) {
      _playRequested = true;
      unawaited(_loadAndPlay());
      return;
    }
    if (scheduler.isPlaying) {
      _playRequested = false;
      scheduler.pause();
    } else {
      _playRequested = true;
      unawaited(_startPlaybackIfReady(scheduler));
    }
    setState(() {});
  }

  Future<void> _loadAndPlay() async {
    await _load(play: true);
  }

  Future<void> _load({required bool play}) {
    return _loadFuture ??= _performLoad(play: play);
  }

  Future<void> _performLoad({required bool play}) async {
    if (!mounted) return;
    _playRequested = play;
    _frameReady = false;
    _failedFrames.clear();
    if (_scheduler != null) _releaseLoadedResources();
    setState(() {
      _loading = true;
      _failure = null;
    });
    final cancelToken = CancelToken();
    _loadCancelToken = cancelToken;
    try {
      final repository = ref.read(ugoiraRepositoryProvider);
      final asset = await repository.load(
        widget.illustId,
        cancelToken: cancelToken,
      );
      if (_disposed) {
        await asset.dispose();
        return;
      }
      final cache = UgoiraFrameCache<ui.Image>(
        maxBytes: asset.limits.maxDecodedWindowBytes,
        sizeOf: (image) => image.width * image.height * 4,
        dispose: (image) => image.dispose(),
        loopAware: true,
      );
      final scheduler = _buildScheduler(asset);
      _asset = asset;
      _cache = cache;
      _scheduler = scheduler;
      await _ensureFrame(0);
      if (!_disposed &&
          mounted &&
          identical(_scheduler, scheduler) &&
          _cache?.get(0) != null) {
        _frameReady = true;
        if (_playRequested) unawaited(_startPlaybackIfReady(scheduler));
      }
    } on ApiCancelled {
      if (!_disposed) {
        setState(() {
          _failure = (
            message: context.l10n.ugoiraLoadCanceled,
            details: null,
            categorized: false,
          );
        });
      }
    } catch (error) {
      if (!_disposed) {
        setState(() => _failure = _friendlyError(context, error));
      }
    } finally {
      _loadCancelToken = null;
      if (!_disposed && mounted) {
        setState(() => _loading = false);
      }
      _loadFuture = null;
    }
  }

  void _onFrame(int index) {
    if (_disposed) return;
    final scheduler = _scheduler;
    final cache = _cache;
    final asset = _asset;
    if (scheduler != null && cache != null && cache.get(index) == null) {
      scheduler.suspend();
      unawaited(
        _ensureFrame(index).then((_) {
          if (!_disposed && mounted && !_failedFrames.contains(index)) {
            unawaited(_startPlaybackIfReady(scheduler));
          }
        }),
      );
    } else if (scheduler != null &&
        scheduler.isPlaying &&
        asset != null &&
        asset.frameCount > 1) {
      unawaited(_ensureFrame((index + 1) % asset.frameCount));
    }
    if (mounted) setState(() {});
  }

  Future<void> _startPlaybackIfReady(UgoiraScheduler scheduler) async {
    if (_disposed ||
        !mounted ||
        !identical(_scheduler, scheduler) ||
        !_frameReady ||
        !_playRequested ||
        !_visible ||
        !_appResumed) {
      return;
    }
    final cache = _cache;
    if (cache == null) return;
    final index = scheduler.currentIndex;
    if (_failedFrames.contains(index)) {
      // Keep the last successfully decoded frame visible and stop the
      // scheduler.  Retrying a known-bad frame on every tick is what caused
      // GIFs to jump/flash before the archive had finished loading.
      _playRequested = false;
      if (scheduler.isPlaying) scheduler.pause();
      if (mounted) setState(() {});
      return;
    }
    if (cache.get(index) == null) {
      scheduler.suspend();
      await _ensureFrame(index);
      if (_disposed ||
          !mounted ||
          !identical(_scheduler, scheduler) ||
          !_frameReady ||
          !_playRequested ||
          !_visible ||
          !_appResumed ||
          cache.get(index) == null ||
          _failedFrames.contains(index)) {
        if (_failedFrames.contains(index)) {
          _playRequested = false;
          if (scheduler.isPlaying) scheduler.pause();
          if (mounted) setState(() {});
        }
        return;
      }
    }
    if (!scheduler.isPlaying) {
      scheduler.play();
    } else {
      scheduler.start();
    }
    if (mounted) setState(() {});
  }

  Future<void> _ensureFrame(int index) {
    final asset = _asset;
    final cache = _cache;
    if (asset == null || cache == null || _disposed) return Future.value();
    if (cache.get(index) != null) return Future.value();
    if (_failedFrames.contains(index)) return Future.value();
    final active = _decodeFuture;
    if (active != null) {
      if (_decodeIndex == index) return active;
      return active.then((_) => _ensureFrame(index));
    }
    final future = _decodeOne(asset, cache, index);
    _decodeFuture = future;
    _decodeIndex = index;
    return future.whenComplete(() {
      if (identical(_decodeFuture, future)) {
        _decodeFuture = null;
        _decodeIndex = null;
        final scheduler = _scheduler;
        if (scheduler != null && scheduler.currentIndex != index) {
          unawaited(_ensureFrame(scheduler.currentIndex));
        }
      }
    });
  }

  void _releaseLoadedResources() {
    final scheduler = _scheduler;
    final cache = _cache;
    final asset = _asset;
    _scheduler = null;
    _cache = null;
    _asset = null;
    _frameReady = false;
    _lastFrameIndex = null;
    _failedFrames.clear();
    scheduler?.dispose();
    cache?.clear();
    if (asset != null) unawaited(asset.dispose());
  }

  int? _targetDecodeWidth() {
    if (!mounted) return null;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || box.size.width <= 0) return null;
    return PixivImage.feedDecodeWidthOf(context, box.size.width, listen: false);
  }

  Future<void> _decodeOne(
    UgoiraAsset asset,
    UgoiraFrameCache<ui.Image> cache,
    int index,
  ) async {
    ui.Image? image;
    try {
      image = await asset.decodeFrame(index, targetWidth: _targetDecodeWidth());
      if (_disposed || !identical(_asset, asset)) return;
      cache.put(index, image);
      image = null;
      if (mounted) setState(() {});
    } catch (error) {
      if (!_disposed && identical(_asset, asset)) {
        _failedFrames.add(index);
        final scheduler = _scheduler;
        if (scheduler != null && scheduler.currentIndex == index) {
          _playRequested = false;
          if (scheduler.isPlaying) scheduler.pause();
        }
        setState(() => _failure = _friendlyError(context, error));
      }
    } finally {
      image?.dispose();
    }
  }

  void _export() {
    if (_disposed || !mounted) return;
    unawaited(startUgoiraGifExport(context, ref, widget.illustId));
  }

  void _cancelExport() {
    if (_disposed) return;
    ref.read(ugoiraExportControllerProvider.notifier).cancel(widget.illustId);
  }

  UgoiraScheduler _buildScheduler(UgoiraAsset asset, {int startAt = 0}) {
    final frames = asset.metadata.frames;
    final delays = [
      for (final frame in frames)
        Duration(milliseconds: math.max(16, (frame.delayMs / _speed).round())),
    ];
    var initializing = startAt > 0;
    final scheduler = UgoiraScheduler(
      delays: delays,
      onFrame: (index) {
        if (!initializing) _onFrame(index);
      },
    );
    if (startAt > 0 && startAt < frames.length) {
      final elapsed = delays
          .take(startAt)
          .fold<Duration>(Duration.zero, (sum, delay) => sum + delay);
      scheduler
        ..play()
        ..advance(elapsed)
        ..pause();
    }
    initializing = false;
    return scheduler;
  }

  void _setSpeed(double speed) {
    if (_disposed || _speed == speed) return;
    _speed = speed;
    final asset = _asset;
    final old = _scheduler;
    if (asset == null || old == null) {
      setState(() {});
      return;
    }
    final current = old.currentIndex;
    final wasPlaying = _playRequested;
    old.dispose();
    final next = _buildScheduler(asset, startAt: current);
    _scheduler = next;
    setState(() {});
    if (wasPlaying) unawaited(_startPlaybackIfReady(next));
  }

  double _playbackProgress(UgoiraAsset? asset, UgoiraScheduler? scheduler) {
    if (asset == null || scheduler == null) return 0;
    final frames = asset.metadata.frames;
    if (frames.isEmpty) return 0;
    final totalMs = frames.fold<int>(0, (sum, frame) => sum + frame.delayMs);
    if (totalMs <= 0) {
      return ((scheduler.currentIndex + 1) / frames.length).clamp(0.0, 1.0);
    }
    final playedMs = frames
        .take(scheduler.currentIndex + 1)
        .fold<int>(0, (sum, frame) => sum + frame.delayMs);
    return (playedMs / totalMs).clamp(0.0, 1.0);
  }

  void _openContextMenu(TapUpDetails details) {
    final l10n = context.l10n;
    final scheduler = _scheduler;
    final playing = scheduler?.isPlaying ?? false;
    final exporting =
        ref.read(ugoiraExportControllerProvider)[widget.illustId]?.isActive ==
        true;
    unawaited(
      showDisplayActions(
        context,
        position: details.globalPosition,
        kind: details.kind,
        onLongPress: () {},
        actions: [
          DisplayAction(
            icon: playing ? UiIcons.pause : UiIcons.play,
            label: playing
                ? l10n.pauseDownload
                : scheduler == null
                ? l10n.start
                : l10n.resumeDownload,
            onSelected: _togglePlayback,
          ),
          DisplayAction(
            icon: exporting ? UiIcons.close : AppIcons.download,
            label: exporting ? l10n.cancel : l10n.ugoiraSaveGif,
            onSelected: exporting ? _cancelExport : _export,
          ),
          DisplayAction(
            icon: AppIcons.share,
            label: l10n.share,
            onSelected: () => unawaited(
              _share(origin: shareOriginAt(context, details.globalPosition)),
            ),
          ),
          DisplayAction(
            icon: AppIcons.link,
            label: l10n.copyLink,
            onSelected: () => unawaited(
              copyToClipboard(
                context,
                'https://www.pixiv.net/artworks/${widget.illustId}',
                message: l10n.linkCopied,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _share({Rect? origin}) async {
    final entity = ref.read(illustStoreProvider).get(widget.illustId);
    final outcome = await ref
        .read(shareServiceProvider)
        .share(
          SharePayload.illust(
            id: widget.illustId,
            title:
                entity?.title ??
                '${context.l10n.illustDetailTitle} #${widget.illustId}',
            author: entity?.user.name ?? '',
          ),
          sharePositionOrigin: origin != null
              ? clampShareOrigin(context, origin)
              : shareOriginOf(context),
        );
    if (outcome == ShareOutcome.copiedToClipboard && mounted) {
      showAppSnackBar(context, context.l10n.linkCopied);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    _focusNode.dispose();
    _routeAnimation?.removeStatusListener(_handleRouteAnimationStatus);
    WidgetsBinding.instance.removeObserver(this);
    _loadCancelToken?.cancel();
    _scheduler?.dispose();
    _cache?.clear();
    final asset = _asset;
    if (asset != null) unawaited(asset.dispose());
    super.dispose();
  }

  /// Archive/decode failures get a specific localized headline; anything
  /// else gets the generic one plus its category sentence. Either way the
  /// raw error goes to the crash log.
  _UgoiraFailure _friendlyError(BuildContext context, Object error) {
    return switch (error) {
      UgoiraArchiveException() => (
        message: context.l10n.ugoiraArchiveInvalid,
        details: error,
        categorized: false,
      ),
      UgoiraDecodeException() => (
        message: context.l10n.ugoiraFrameCorrupt,
        details: error,
        categorized: false,
      ),
      _ => (
        message: context.l10n.ugoiraLoadFailed,
        details: error,
        categorized: true,
      ),
    };
  }
}

class _PlayOverlay extends StatelessWidget {
  const _PlayOverlay();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Icon(AppIcons.playCircle, size: 70, color: FuncTokens.white),
    );
  }
}

/// A failure the overlay presents: [message] is the headline, [details] the
/// raw error it records in the crash log, and [categorized] whether the headline
/// is generic enough to need the category sentence under it.
typedef _UgoiraFailure = ({String message, Object? details, bool categorized});

class _ErrorOverlay extends StatelessWidget {
  const _ErrorOverlay({required this.failure, required this.onRetry});

  final _UgoiraFailure failure;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final error = failure.details;
    return ColoredBox(
      color: const Color(0x99000000),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(FuncSpacing.lg),
          // The scrim is dark regardless of the app theme, so the overlay
          // pins a dark scheme — otherwise the retry button would take
          // light-surface colors and disappear.
          child: ParfaitThemeScope.dark(
            context: context,
            child: Builder(
              builder: (context) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    failure.message,
                    style: TextStyle(color: FuncTokens.white),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: FuncSpacing.sm),
                    if (failure.categorized)
                      Text(
                        errorCategoryText(context, categorizeError(error)),
                        style: TextStyle(
                          fontSize: 12,
                          color: FuncTokens.white.withAlpha(204),
                        ),
                      ),
                    FailureReport(action: failure.message, error: error),
                  ],
                  const SizedBox(height: FuncSpacing.sm),
                  ParfaitButton.quiet(
                    onPressed: onRetry,
                    child: Text(context.l10n.retry),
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

/// Always-visible GIF export entry (R5). Unlocks on-demand archive fetch
/// without requiring playback first; while exporting, expands into a compact
/// progress + cancel capsule that stays synchronized across detail re-entries.
class _ExportButton extends StatelessWidget {
  const _ExportButton({
    required this.exportState,
    required this.onExport,
    required this.onCancel,
  });

  final UgoiraExportTaskState? exportState;
  final VoidCallback onExport;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final phase = exportState?.phase;
    if (exportState?.isActive == true) {
      final progress = exportState!.progress;
      final tooltip = phase == UgoiraExportPhase.preparing
          ? l10n.ugoiraPreparingExport
          : l10n.ugoiraExporting(((progress ?? 0) * 100).round());
      final colors = ParfaitTheme.colorsOf(context);
      return ParfaitSurface(
        color: colors.surfaces.pageGallery,
        borderRadius: ParfaitShape.pill,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ParfaitTooltip(
              message: tooltip,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(
                  start: FuncSpacing.md,
                  end: FuncSpacing.xs,
                ),
                child: AppSpinner(
                  size: 20,
                  value: progress == null || progress == 0 ? null : progress,
                  strokeWidth: 2,
                ),
              ),
            ),
            ParfaitButton.iconCircle(
              tooltip: l10n.cancel,
              onPressed: onCancel,
              icon: UiIcons.close,
              iconSize: 18,
            ),
          ],
        ),
      );
    }

    final colors = ParfaitTheme.colorsOf(context);
    final (tooltip, iconData, iconColor) = switch (phase) {
      UgoiraExportPhase.failed => (
        l10n.retry,
        UiIcons.errorOutline,
        colors.danger,
      ),
      UgoiraExportPhase.succeeded => (
        l10n.ugoiraSaveGif,
        AppIcons.downloadDone,
        colors.accentGraphic,
      ),
      _ => (l10n.ugoiraSaveGif, AppIcons.download, colors.textPrimary),
    };

    return ParfaitSurface(
      color: colors.surfaces.pageGallery,
      borderRadius: ParfaitShape.pill,
      child: ParfaitButton.iconCircle(
        tooltip: tooltip,
        onPressed: onExport,
        icon: iconData,
        foregroundColor: iconColor,
      ),
    );
  }
}
