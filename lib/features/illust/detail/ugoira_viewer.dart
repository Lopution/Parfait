import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../app/clipboard.dart';
import '../../../app/navigation/route_animation.dart';
import '../../../app/pixiv_image.dart';
import '../../../app/motion/hero_transition.dart';
import '../../../app/widgets/display_actions.dart';
import '../../../app/widgets/feed/feed_states.dart';
import '../../../core/entity/illust_entity.dart';
import '../../../core/entity/illust_store.dart';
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
import '../../../app/ui/ui.dart';
import '../../../app/icons/app_icons.dart';
import '../../../app/icons/ui_icons.dart';
import 'widgets/ugoira_overlays.dart';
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
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  UgoiraAsset? _asset;
  UgoiraFrameCache<ui.Image>? _cache;
  UgoiraScheduler? _scheduler;
  CancelToken? _loadCancelToken;
  Future<void>? _loadFuture;
  Future<void>? _decodeFuture;
  int? _decodeIndex;
  late final Ticker _ticker;
  void Function(Duration delta)? _onTick;
  Duration _lastTickElapsed = Duration.zero;
  final ValueNotifier<int> _frameTick = ValueNotifier<int>(0);
  List<double> _cumulativeProgress = const [];

  /// Frame indexes that failed decoding in the current archive.  A failed
  /// frame must not be retried on every scheduler tick: doing so used to
  /// produce a rapid pause/resume loop (and apparent frame corruption) while
  /// the ZIP was still being decoded.
  final Set<int> _failedFrames = <int>{};
  UgoiraFailure? _failure;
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
  Route<dynamic>? _route;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_handleTicker);
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
  }

  // Muted VSync tickers advance wall-clock elapsed while hidden; skip catch-up
  // bursts longer than 250ms when the route returns.
  static const _maxTickDeltaUs = 250000;

  void _handleTicker(Duration elapsed) {
    final delta = elapsed - _lastTickElapsed;
    _lastTickElapsed = elapsed;
    if (delta <= Duration.zero || delta.inMicroseconds > _maxTickDeltaUs) {
      return;
    }
    _onTick?.call(delta);
  }

  UgoiraTickCancel _startVsyncTick(void Function(Duration delta) onTick) {
    _onTick = onTick;
    _lastTickElapsed = Duration.zero;
    if (_ticker.isActive) _ticker.stop();
    _ticker.start();
    return () {
      if (identical(_onTick, onTick)) {
        _onTick = null;
        if (_ticker.isActive) _ticker.stop();
      }
    };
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
    if (!TickerMode.getValuesNotifier(context).value.enabled) return false;
    final route = _route;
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
    _route = RouteAnimationScope.routeOf(context);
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

  void _onVisibilityChanged(VisibilityInfo info) {
    if (_disposed) return;
    final activeScheduler = _scheduler;
    _visible = info.visibleFraction > 0;
    if (activeScheduler == null) return;
    if (!_visible) {
      activeScheduler.stop();
    } else {
      unawaited(_startPlaybackIfReady(activeScheduler));
    }
  }

  @override
  Widget build(BuildContext context) {
    final exportState = ref.watch(
      ugoiraExportControllerProvider.select((m) => m[widget.illustId]),
    );
    final scheduler = _scheduler;
    final aspectRatio = widget.width > 0 && widget.height > 0
        ? widget.width / widget.height
        : 1.0;

    return VisibilityDetector(
      key: ValueKey('ugoira-${widget.illustId}'),
      onVisibilityChanged: _onVisibilityChanged,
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
                      _buildCover(),
                      if (_loading)
                        const FeedLoading()
                      else if (_failure case final failure?)
                        UgoiraErrorOverlay(
                          failure: failure,
                          onRetry: _togglePlayback,
                        )
                      else if (scheduler == null || !scheduler.isPlaying)
                        const UgoiraPlayOverlay(),
                      PositionedDirectional(
                        start: 7,
                        bottom: 7,
                        child: DecoratedBox(
                          decoration: ShapeDecoration(
                            shape: const RoundedSuperellipseBorder(
                              borderRadius: ParfaitShape.control,
                            ),
                            color: ParfaitTheme.colorsOf(context).imageControl,
                          ),
                          child: Icon(
                            AppIcons.ugoira,
                            color: ParfaitTheme.colorsOf(
                              context,
                            ).onImageControl,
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
                          child: RepaintBoundary(
                            child: IgnorePointer(
                              child: SizedBox(
                                height: 3,
                                child: ColoredBox(
                                  color: const Color(0x61000000),
                                  child: Align(
                                    alignment: AlignmentDirectional.centerStart,
                                    child: ValueListenableBuilder<int>(
                                      valueListenable: _frameTick,
                                      builder: (context, _, child) =>
                                          FractionallySizedBox(
                                            widthFactor: _playbackProgress(),
                                            heightFactor: 1,
                                            child: child,
                                          ),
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
                        ),
                      // Always-visible GIF export entry backed by the app-level
                      // controller: works on demand before playback starts and
                      // exposes live progress + cancel across detail re-entries.
                      PositionedDirectional(
                        end: 7,
                        bottom: 7,
                        child: UgoiraExportButton(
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

  Widget _buildCover() {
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
        Positioned.fill(
          child: RepaintBoundary(
            child: ValueListenableBuilder<int>(
              valueListenable: _frameTick,
              builder: (context, _, _) {
                final frame = _currentImage(_scheduler, _cache);
                if (frame == null) return const SizedBox.shrink();
                return RawImage(
                  image: frame,
                  fit: BoxFit.fitWidth,
                  width: double.infinity,
                );
              },
            ),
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
        child: ClipRSuperellipse(
          borderRadius: ParfaitShape.artwork,
          child: image,
        ),
      ),
    );
  }

  ui.Image? _currentImage(
    UgoiraScheduler? scheduler,
    UgoiraFrameCache<ui.Image>? cache,
  ) {
    if (scheduler == null || cache == null) return null;
    final current = cache.peek(scheduler.currentIndex);
    if (current != null) {
      _lastFrameIndex = scheduler.currentIndex;
      cache.pinnedKey = _lastFrameIndex;
      return current;
    }
    final previousIndex = _lastFrameIndex;
    return previousIndex == null ? null : cache.peek(previousIndex);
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
      _cumulativeProgress = _buildCumulativeProgress(asset);
      _cache = cache;
      _scheduler = scheduler;
      await _ensureFrame(0);
      if (!_disposed &&
          mounted &&
          identical(_scheduler, scheduler) &&
          _cache?.peek(0) != null) {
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
    if (scheduler != null && cache != null && cache.get(index) == null) {
      scheduler.suspend();
      unawaited(
        _ensureFrame(index).then((_) {
          if (!_disposed && mounted && !_failedFrames.contains(index)) {
            unawaited(_startPlaybackIfReady(scheduler));
          }
        }),
      );
      return;
    }
    _lastFrameIndex = index;
    if (cache != null) cache.pinnedKey = index;
    _prefetchNext(index);
    if (mounted) _frameTick.value++;
  }

  void _prefetchNext(int index) {
    final asset = _asset;
    final scheduler = _scheduler;
    if (_disposed ||
        asset == null ||
        scheduler == null ||
        !scheduler.isPlaying ||
        asset.frameCount <= 1) {
      return;
    }
    unawaited(_ensureFrame((index + 1) % asset.frameCount));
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
      _playRequested = false;
      if (scheduler.isPlaying) scheduler.pause();
      if (mounted) setState(() {});
      return;
    }
    if (cache.peek(index) == null) {
      scheduler.suspend();
      await _ensureFrame(index);
      if (_disposed ||
          !mounted ||
          !identical(_scheduler, scheduler) ||
          !_frameReady ||
          !_playRequested ||
          !_visible ||
          !_appResumed ||
          cache.peek(index) == null ||
          _failedFrames.contains(index)) {
        if (_failedFrames.contains(index)) {
          _playRequested = false;
          if (scheduler.isPlaying) scheduler.pause();
          if (mounted) setState(() {});
        }
        return;
      }
    }
    final wasPlaying = scheduler.isPlaying;
    cache.get(index);
    _lastFrameIndex = index;
    cache.pinnedKey = index;
    if (!wasPlaying) {
      scheduler.play();
    } else {
      scheduler.start();
    }
    _prefetchNext(index);
    if (!mounted) return;
    if (!wasPlaying) {
      setState(() {});
    } else {
      _frameTick.value++;
    }
  }

  Future<void> _ensureFrame(int index) {
    final asset = _asset;
    final cache = _cache;
    if (asset == null || cache == null || _disposed) return Future.value();
    if (cache.peek(index) != null) return Future.value();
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
    _cumulativeProgress = const [];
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
      final current = _scheduler?.currentIndex;
      final lastBefore = _lastFrameIndex;
      final hadLast = lastBefore != null && cache.peek(lastBefore) != null;
      cache.put(index, image, pinnedKey: lastBefore ?? current);
      image = null;
      if (hadLast && cache.peek(lastBefore) == null) {
        _lastFrameIndex = null;
        if (cache.pinnedKey == lastBefore) cache.pinnedKey = null;
      }
      if (mounted && (current == index || _lastFrameIndex == null)) {
        if (current == index) {
          _lastFrameIndex = index;
          cache.pinnedKey = index;
        }
        _frameTick.value++;
      }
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
    final clampedStart = startAt >= 0 && startAt < frames.length ? startAt : 0;
    return UgoiraScheduler(
      delays: delays,
      onFrame: _onFrame,
      startTick: _startVsyncTick,
      initialIndex: clampedStart,
    );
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

  static List<double> _buildCumulativeProgress(UgoiraAsset asset) {
    final frames = asset.metadata.frames;
    if (frames.isEmpty) return const [];
    final totalMs = frames.fold<int>(0, (sum, frame) => sum + frame.delayMs);
    if (totalMs <= 0) {
      return List<double>.generate(
        frames.length,
        (i) => ((i + 1) / frames.length).clamp(0.0, 1.0),
        growable: false,
      );
    }
    var played = 0;
    return List<double>.generate(frames.length, (i) {
      played += frames[i].delayMs;
      return (played / totalMs).clamp(0.0, 1.0);
    }, growable: false);
  }

  double _playbackProgress() {
    final scheduler = _scheduler;
    final table = _cumulativeProgress;
    if (scheduler == null || table.isEmpty) return 0;
    final index = scheduler.currentIndex;
    return index < table.length ? table[index] : 1.0;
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
    _ticker.dispose();
    _frameTick.dispose();
    _cache?.clear();
    final asset = _asset;
    if (asset != null) unawaited(asset.dispose());
    super.dispose();
  }

  /// Archive/decode failures get a specific localized headline; anything
  /// else gets the generic one plus its category sentence. Either way the
  /// raw error goes to the crash log.
  UgoiraFailure _friendlyError(BuildContext context, Object error) {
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
