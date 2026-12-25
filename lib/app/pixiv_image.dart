import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'ui/ui.dart';

import 'motion/motion_tokens.dart';
import 'image_tier_cache.dart';
import '../core/entity/illust_entity.dart';
import '../core/image/blurred_image.dart';
import '../core/image/image_demand.dart';
import '../core/image/image_worker.dart';
import '../core/image/image_worker_providers.dart';
import '../core/image/jpeg_edge_safe_resize_image.dart';
import '../core/image/worker_image_provider.dart';
import '../core/log.dart';
import '../core/network/network_restore_signal.dart';
import '../l10n/context.dart';
import 'widgets/image_load_progress.dart';
import 'widgets/pixiv_image_surface.dart';
import 'icons/app_icons.dart';
import 'icons/ui_icons.dart';

export '../core/image/image_demand.dart' show ImageFetchPriority;
export 'widgets/image_load_progress.dart';

/// Outcome of [PixivImage.preload].
enum ImagePreloadResult {
  decoded,

  /// Still queued when nobody wanted the URL any more; never fetched.
  dropped,
  failed,
}

/// A decoded entry: the URL and the width it was decoded at.
typedef _HistoryEntry = (String url, int? decodeWidth);

/// Shared Pixiv CDN image widget. Every image loads through the background
/// image worker (which sends the Referer the CDN requires), so it must sit
/// under a [ProviderScope].
class PixivImage extends ConsumerStatefulWidget {
  const PixivImage({
    super.key,
    required this.url,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.alignment = Alignment.center,
    this.placeholderColor,
    this.placeholderWidget,
    this.fade = true,
    this.sizeToImage = false,
    this.transitionKey,
    this.filterColor,
    this.filterBlendMode,
    int? memCacheWidth,
    this.filterQuality = FilterQuality.low,
    this.tierKey,
    this.tier,
    this.tierUpgrade = true,
    this.progress,
    this.blur,
    this.worker,
  }) : _explicitMemCacheWidth = memCacheWidth,
       _logicalDecodeWidth = null,
       _useScreenDecodeWidth = false,
       assert(
         blur == null || memCacheWidth != null,
         'a blurred image needs its decode width',
       );

  /// Delay before surfacing an indeterminate handshake indicator during slow
  /// TLS/DNS/ECH stalls, reusing [ImageLoadProgressOverlay.showDelay] so cache
  /// hits and fast loads never flash a spinner.
  static const handshakeDelay = ImageLoadProgressOverlay.showDelay;

  /// Feed/row card variant: decode width derives from [layoutWidth] (the
  /// box the image paints into) at the ambient display's DPR, unless an
  /// explicit [decodeWidth] overrides it.
  const PixivImage.feed(
    this.url, {
    super.key,
    required double layoutWidth,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.width,
    this.height,
    this.placeholderColor,
    this.placeholderWidget,
    this.transitionKey,
    this.tierKey,
    this.tier,
    this.tierUpgrade = true,
    int? decodeWidth,
    this.blur,
    this.worker,
  }) : fade = true,
       sizeToImage = false,
       filterColor = null,
       filterBlendMode = null,
       filterQuality = FilterQuality.low,
       progress = null,
       _explicitMemCacheWidth = decodeWidth,
       _logicalDecodeWidth = decodeWidth == null ? layoutWidth : null,
       _useScreenDecodeWidth = false;

  /// Avatar variant: decode width derives from the avatar box [size].
  const PixivImage.avatar(
    String url, {
    Key? key,
    required double size,
    BoxFit fit = BoxFit.cover,
    Widget? placeholderWidget,
  }) : this.feed(
         url,
         key: key,
         layoutWidth: size,
         fit: fit,
         placeholderWidget: placeholderWidget,
       );

  /// Detail variant: decode at the screen width.
  const PixivImage.detail(
    this.url, {
    super.key,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.filterColor,
    this.filterBlendMode,
    this.transitionKey,
    this.tierKey,
    this.tier,
    this.tierUpgrade = true,
    this.placeholderColor,
    this.placeholderWidget,
    this.progress,
    // Hero hand-off phase: decode at the source card's width so the first
    // frame is the exact cache entry the feed already decoded — without
    // this, the detail page re-decodes the same file at screen width and
    // the landing frame flashes the placeholder.
    int? decodeWidth,
  }) : width = null,
       height = null,
       fade = true,
       sizeToImage = false,
       filterQuality = FilterQuality.low,
       blur = null,
       worker = null,
       _explicitMemCacheWidth = decodeWidth,
       _logicalDecodeWidth = null,
       _useScreenDecodeWidth = decodeWidth == null;

  /// Hero hand-off variant: keeps the transition history keyed by [tag] so a
  /// rebuilt endpoint reuses the last displayed quality as its placeholder.
  const PixivImage.hero(
    String url, {
    Key? key,
    required Object? tag,
    BoxFit fit = BoxFit.cover,
    Alignment alignment = Alignment.center,
    Color? placeholderColor,
    String? tierKey,
    IllustImageTier? tier,
    bool tierUpgrade = true,
    int? decodeWidth,
  }) : this.detail(
         url,
         key: key,
         fit: fit,
         alignment: alignment,
         placeholderColor: placeholderColor,
         transitionKey: tag,
         tierKey: tierKey,
         tier: tier,
         tierUpgrade: tierUpgrade,
         decodeWidth: decodeWidth,
       );

  /// Decode width for a logical [layoutWidth] box: the box's physical pixel
  /// width (`layoutWidth x DPR`) so the decoded bitmap is 1:1 sharp on
  /// screen. The codec never upscales, so sources narrower than the target
  /// decode at their native width — the effective cost ceiling is the
  /// *source tier* chosen for the slot, not this value.
  ///
  /// The former `layoutWidth x 1.5` cap was removed on purpose: on
  /// DPR >= 2 devices it decoded feed cards at half their display
  /// resolution, which read as blurry, aliased thumbnails.
  static int decodeWidthFor(double layoutWidth, {double? devicePixelRatio}) =>
      (layoutWidth * (devicePixelRatio ?? _devicePixelRatio)).round().clamp(
        1,
        100000,
      );

  /// Decode width for a logical [layoutWidth] box under [context]'s ambient
  /// display DPR. Inside [State.build], this subscribes only to
  /// `MediaQuery`'s DPR aspect; pass `listen: false` from callbacks.
  static int decodeWidthOf(
    BuildContext context,
    double layoutWidth, {
    bool listen = true,
  }) => decodeWidthFor(
    layoutWidth,
    devicePixelRatio: _dprOf(context, listen: listen),
  );

  /// Quantized decode width for feed cards (64px buckets above 64px) so
  /// continuous desktop window resizes reuse decoded image cache entries.
  static int feedDecodeWidthFor(
    double layoutWidth, {
    double? devicePixelRatio,
  }) {
    final raw = decodeWidthFor(layoutWidth, devicePixelRatio: devicePixelRatio);
    if (raw <= 64) return raw;
    return (((raw + 63) ~/ 64) * 64).clamp(1, 100000);
  }

  static int feedDecodeWidthOf(
    BuildContext context,
    double layoutWidth, {
    bool listen = true,
  }) => feedDecodeWidthFor(
    layoutWidth,
    devicePixelRatio: _dprOf(context, listen: listen),
  );

  static double _dprOf(BuildContext context, {bool listen = true}) {
    final dpr = listen
        ? MediaQuery.maybeDevicePixelRatioOf(context)
        : context
              .getInheritedWidgetOfExactType<MediaQuery>()
              ?.data
              .devicePixelRatio;
    return dpr ?? _devicePixelRatio;
  }

  static double get _devicePixelRatio =>
      WidgetsBinding.instance.platformDispatcher.views.first.devicePixelRatio;

  /// Screen-width decode target under [context]'s ambient `MediaQuery`. Inside
  /// [State.build], subscribes only to `size` and `devicePixelRatio`; pass
  /// `listen: false` from callbacks.
  static int screenDecodeWidthOf(BuildContext context, {bool listen = true}) {
    final logicalWidth = listen
        ? MediaQuery.maybeSizeOf(context)?.width
        : context.getInheritedWidgetOfExactType<MediaQuery>()?.data.size.width;
    return logicalWidth == null
        ? screenDecodeWidth
        : decodeWidthFor(
            logicalWidth,
            devicePixelRatio: _dprOf(context, listen: listen),
          );
  }

  /// Screen-width decode target for detail images.
  static int get screenDecodeWidth {
    final view = WidgetsBinding.instance.platformDispatcher.views.first;
    final dpr = view.devicePixelRatio;
    return (view.physicalSize.width / (dpr == 0 ? 1 : dpr) * dpr).round().clamp(
      1,
      100000,
    );
  }

  final String url;
  final BoxFit fit;
  final double? width;
  final double? height;
  final Alignment alignment;

  /// Loading/error backdrop. When null the widget resolves the ambient
  /// theme's `surfaces.inset` — the same tier the surrounding card paints, so
  /// an empty slot reads as card surface, not a grey hole. Full-bleed surfaces
  /// (the viewer's black stage) pass an explicit color.
  final Color? placeholderColor;

  /// Optional custom placeholder (avatar shimmer etc.). When null the
  /// default [ColoredBox] with [placeholderColor] is used.
  final Widget? placeholderWidget;

  /// When false the image appears instantly instead of crossfading in.
  ///
  /// When true (default) the crossfade applies **only while the image is not
  /// yet completed in the Flutter image cache**: newly loaded artwork
  /// crossfades from the placeholder (smooth loading animation), while an
  /// already-decoded image (Hero flight hand-off target, a card scrolled
  /// back in) appears instantly — Glide skips memory-cache hits the same way.
  final bool fade;

  /// Lays the box out at the decoded image's own aspect ratio, as large as
  /// the constraints allow ([AspectFitBox]), for images whose ratio nothing
  /// knows up front (article images). Off, a bounded max width pins the
  /// box's width — see build.
  final bool sizeToImage;

  /// Stable identity for an image that participates in a Hero hand-off.
  ///
  /// Hero temporarily removes the endpoint child from the tree while it
  /// flies. Keeping a small URL history by this key lets a newly rebuilt
  /// endpoint use the last displayed quality as its placeholder, even when
  /// the image element itself was disposed during the flight.
  /// Ordinary images can leave this null.
  final Object? transitionKey;
  final Color? filterColor;
  final BlendMode? filterBlendMode;

  /// Sampling quality for the decoded image. Image-grid apps commonly
  /// render at `low`/`none`; `medium` costs real raster time per image
  /// during scroll.
  final FilterQuality filterQuality;

  final int? _explicitMemCacheWidth;
  final double? _logicalDecodeWidth;
  final bool _useScreenDecodeWidth;

  /// Decode-width cap in pixels for this image, or null for unlimited
  /// (viewer). See R8 decode-width caps.
  int? get memCacheWidth {
    if (_explicitMemCacheWidth case final width?) return width;
    if (_logicalDecodeWidth case final layoutWidth?) {
      return decodeWidthFor(layoutWidth);
    }
    if (_useScreenDecodeWidth) return screenDecodeWidth;
    return null;
  }

  /// Per-(work,page) key + the tier [url] represents, enabling
  /// [IllustTierCache] upgrade: when a higher tier of the same page was
  /// already decoded, the higher URL is requested instead so the painted
  /// result never regresses to a blurrier tier.
  final String? tierKey;
  final IllustImageTier? tier;

  /// Whether a cached higher tier may replace [url] (default true). Feed
  /// cards keep this off: they always paint their configured preview tier,
  /// since an upgraded file decodes to the same output size anyway and only
  /// adds file-read cost.
  final bool tierUpgrade;

  /// Receives the download progress of the image this widget resolves, for
  /// an [ImageLoadProgressOverlay] placed outside any Hero. The owner keeps
  /// the notifier at least as long as this widget.
  final ValueNotifier<ImageLoadProgress>? progress;

  /// Blurs the image by this Gaussian sigma in logical pixels, once at
  /// decode ([BlurredImage]): a work the user muted. [memCacheWidth] is
  /// taken as the box's physical width. A blurred image paints no other
  /// decode in its place, since every stand-in is a sharp frame of the
  /// work.
  final double? blur;

  /// Optional pre-resolved [ImageWorker] hoisted by a parent grid so feed
  /// cards avoid per-card `ref.watch(imageWorkerProvider)` subscriptions.
  final ImageWorker? worker;

  /// [blur] as a share of the image's width.
  double? _blurPerWidthAt(int? decodeWidth, double dpr) =>
      blur != null && decodeWidth != null ? blur! * dpr / decodeWidth : null;

  @override
  ConsumerState<PixivImage> createState() => _PixivImageState();

  // Keep this bounded: a long feed can create many Hero tags over time.
  // (url, decodeWidth) per transition key — the placeholder for a quality
  // hand-off must decode the previous tier at the SAME width it was decoded
  // before, or it misses the decoded cache entry and shows the flat color
  // box while it re-decodes (the first-open flash after the Hero lands).
  static final LinkedHashMap<Object, List<_HistoryEntry>> _transitionHistory =
      LinkedHashMap<Object, List<_HistoryEntry>>();
  static const _maxTransitionKeys = 256;
  static const _maxUrlsPerKey = 4;

  /// The provider the widget resolves for [url], wrapped the way the
  /// widget wraps it — the same key is the same decoded entry.
  static ImageProvider _imageProvider(
    String url,
    int? decodeWidth, {
    required ImageWorker worker,
    ImageFetchPriority priority = ImageFetchPriority.foreground,
    double? blurPerWidth,
  }) {
    final base = WorkerImageProvider(
      worker,
      url,
      priority: priority,
      maxDecodePixels: decodeWidth == null ? 24000000 : null,
    );
    final ImageProvider decoded = decodeWidth == null
        ? base
        : JpegEdgeSafeResizeImage.appliesTo(url)
        ? JpegEdgeSafeResizeImage(base, width: decodeWidth)
        : BoundedResizeImage(base, width: decodeWidth);
    return blurPerWidth == null
        ? decoded
        : BlurredImage(decoded, sigmaPerWidth: blurPerWidth);
  }

  static ImageWorker _workerOf(BuildContext context) =>
      ProviderScope.containerOf(
        context,
        listen: false,
      ).read(imageWorkerProvider);

  /// The worker-backed provider for [url] decoded [decodeWidth] pixels
  /// wide, for code that reads the pixels instead of painting them.
  static ImageProvider providerFor(
    BuildContext context,
    String url, {
    required int decodeWidth,
  }) => _imageProvider(url, decodeWidth, worker: _workerOf(context));

  /// Decode-width-qualified completion log. The visible widget resolves
  /// `ResizeImage(provider, memCacheWidth)`, so checking `statusForKey` on the
  /// raw provider never matched — every capped image reported "not complete"
  /// and crossfaded in from transparent on every first frame (the flash).
  /// We therefore track completion ourselves, keyed by the exact decode
  /// width the widget resolves.
  ///
  /// The log records "decoded at least once" while the real imageCache
  /// evicts on LRU pressure — so it is bounded FIFO and only ever used for
  /// choices whose stale hit is benign (history placeholder, width
  /// promotion). The fade decision cannot trust it: `PixivImageSurface`'s own
  /// `wasSynchronouslyLoaded` is the accurate signal for "decoded now".
  static const _maxCompletedDecodes = 1024;
  static final LinkedHashSet<String> _completedDecodes = LinkedHashSet();

  /// The latest completed decode of each URL, same bound: the one entry a
  /// stand-in for that URL can paint without fetching anything.
  static final LinkedHashMap<String, _HistoryEntry> _lastDecodeOfUrl =
      LinkedHashMap();

  /// Records a decode; false when it was already recorded.
  static bool _markCompleted(_HistoryEntry entry) {
    _lastDecodeOfUrl
      ..remove(entry.$1)
      ..[entry.$1] = entry;
    if (_lastDecodeOfUrl.length > _maxCompletedDecodes) {
      _lastDecodeOfUrl.remove(_lastDecodeOfUrl.keys.first);
    }
    if (!_completedDecodes.add(_decodeKey(entry))) return false;
    if (_completedDecodes.length > _maxCompletedDecodes) {
      _completedDecodes.remove(_completedDecodes.first);
    }
    return true;
  }

  static String _decodeKey(_HistoryEntry entry) =>
      '${entry.$2 ?? 0}|${entry.$1}';

  /// True when [entry]'s decode already completed — meaning the first
  /// frame can render instantly with no crossfade.
  static bool _imageCompleted(_HistoryEntry entry) =>
      _completedDecodes.contains(_decodeKey(entry));

  static final Expando<LinkedHashMap<String, Object>> _liveKeyCache = Expando();

  /// Resolves the synchronous cache key for `(url, decodeWidth)` on [worker],
  /// or null if the provider resolved asynchronously.
  static Object? _syncImageKey(
    String url,
    int? decodeWidth,
    ImageWorker worker,
  ) {
    Object? key;
    unawaited(
      _imageProvider(
        url,
        decodeWidth,
        worker: worker,
      ).obtainKey(ImageConfiguration.empty).then((v) => key = v),
    );
    return key;
  }

  static bool _statusLive(Object? key) {
    if (key == null) return false;
    final status = PaintingBinding.instance.imageCache.statusForKey(key);
    return status.tracked && !status.pending;
  }

  /// True when [entry]'s decode completed AND is still resident in Flutter's
  /// `imageCache` (`keepAlive` or `live`).
  static bool _isLiveInImageCache(_HistoryEntry entry, ImageWorker worker) {
    final decodeKey = _decodeKey(entry);
    if (!_completedDecodes.contains(decodeKey)) return false;
    final map = _liveKeyCache[worker] ??= LinkedHashMap();
    var key = map[decodeKey];
    if (key == null) {
      key = _syncImageKey(entry.$1, entry.$2, worker);
      if (key == null) return false;
      map[decodeKey] = key;
      if (map.length > _maxCompletedDecodes) map.remove(map.keys.first);
    }
    return _statusLive(key);
  }

  static _HistoryEntry? _rememberTransitionUrl(
    Object? key,
    _HistoryEntry current,
    ImageWorker worker,
  ) {
    if (key == null || current.$1.isEmpty) return null;
    final history = _transitionHistory.putIfAbsent(
      key,
      () => <_HistoryEntry>[],
    );
    // The hand-off placeholder must be an entry whose decode is still resident
    // in `imageCache`: an aborted tier or an evicted entry would paint the flat
    // colour box and start a duplicate concurrent decode.
    _HistoryEntry? previous;
    for (final candidate in history.reversed) {
      if (candidate == current) continue;
      if (_isLiveInImageCache(candidate, worker)) {
        previous = candidate;
        break;
      }
    }
    // (url, width) is the decode identity — a rebuild with either changed
    // is a different cache entry and belongs in history.
    if (history.isEmpty || history.last != current) {
      history.add(current);
      if (history.length > _maxUrlsPerKey) {
        history.removeRange(0, history.length - _maxUrlsPerKey);
      }
    }
    while (_transitionHistory.length > _maxTransitionKeys) {
      _transitionHistory.remove(_transitionHistory.keys.first);
    }
    return previous;
  }

  /// Paint the last completed cache entry directly while the next entry is
  /// resolving. Uses [Image] instead of nesting [PixivImage] so the stand-in
  /// never starts a second network fetch or flashes a flat color during Hero
  /// or tier/decode-width transitions.
  static Widget _lastDecodedFrame(
    _HistoryEntry entry, {
    required ImageWorker worker,
    BoxFit fit = BoxFit.contain,
    double? width,
    double? height,
    Alignment alignment = Alignment.center,
    Color? filterColor,
    BlendMode? filterBlendMode,
    FilterQuality filterQuality = FilterQuality.low,
  }) {
    final (url, decodeWidth) = entry;
    return Image(
      image: _imageProvider(url, decodeWidth, worker: worker),
      width: width,
      height: height,
      fit: fit,
      alignment: alignment,
      color: filterColor,
      colorBlendMode: filterBlendMode,
      filterQuality: filterQuality,
      gaplessPlayback: true,
      excludeFromSemantics: true,
      errorBuilder: (_, _, _) => SizedBox(width: width, height: height),
    );
  }

  /// The best image of [tierKey] (an [IllustTierCache] key) that has
  /// already been decoded, at the width it was decoded at: a stand-in that
  /// paints a decode which already happened instead of starting a load.
  /// Null when no tier of it has been decoded or its entry was evicted from
  /// Flutter's `imageCache`.
  static Widget? decodedStandIn(
    BuildContext context,
    String tierKey, {
    BoxFit fit = BoxFit.contain,
  }) {
    final url = IllustTierCache.best(tierKey);
    final entry = url == null ? null : _lastDecodeOfUrl[url];
    if (entry == null) return null;
    final worker = _workerOf(context);
    if (!_isLiveInImageCache(entry, worker)) return null;
    return _lastDecodedFrame(entry, worker: worker, fit: fit);
  }

  /// Records a decode on its first frame: `PixivImageSurface` only fires this
  /// once a frame exists, so no second listener has to follow the stream.
  /// Later builds of a recorded decode return at the first check.
  static void _recordFrame(
    _HistoryEntry entry,
    String? tierKey,
    IllustImageTier? tier,
  ) {
    if (_markCompleted(entry) && tierKey != null && tier != null) {
      IllustTierCache.record(tierKey, tier, entry.$1);
    }
  }

  /// Starts decoding through the same provider/cache identity as [build].
  /// An image error completes the future normally, so callers can start
  /// this without delaying navigation; the visible widget still owns its
  /// placeholder and error state.
  ///
  /// [priority] is background for speculative warm-up. Preloads the user
  /// just asked for (a tapped card's detail image, the viewer page) pass
  /// foreground so they never queue behind other warm-up, and hold the URL
  /// until the target page has had time to mount.
  ///
  /// The warm-up lands on the decoded entry the widget showing the image
  /// resolves. A background preload is only kept while something wants its
  /// URL — a widget showing it or a prefetch window on the worker's demand.
  ///
  /// Completes with the outcome; never with an image error.
  static Future<ImagePreloadResult> preload(
    BuildContext context,
    String url, {
    String? tierKey,
    IllustImageTier? tier,
    int? memCacheWidth,
    ImageFetchPriority priority = ImageFetchPriority.background,
  }) async {
    final resolved = tierKey != null && tier != null
        ? IllustTierCache.resolve(tierKey, tier, url)
        : (url, tier);
    final worker = _workerOf(context);
    if (priority == ImageFetchPriority.foreground) {
      worker.demand.holdFor(resolved.$1, _userPreloadHold);
    }
    // The visible widget's ResizeImage wrapping, so the warmed entry is the
    // exact cache key it resolves — a different decode width is a different
    // decoded entry and the hand-off still shows a placeholder.
    final imageProvider = _imageProvider(
      resolved.$1,
      memCacheWidth,
      worker: worker,
      priority: priority,
    );
    ImagePreloadResult? failure;
    await precacheImage(
      imageProvider,
      context,
      // Without onError a failed warm-up is reported through
      // FlutterError.onError and lands in the crash log. The visible widget
      // shows (and retries) its own failure; here it is only noise.
      onError: (error, _) {
        // A dropped fetch is the scheduler working as intended.
        if (error is ImageFetchDropped) {
          failure = ImagePreloadResult.dropped;
          return;
        }
        failure = ImagePreloadResult.failed;
        log('PixivImage.preload ${resolved.$1}: $error');
      },
    );
    // A failed image must not be recorded as decoded: the tier cache would
    // then upgrade later requests to a URL that never loaded.
    if (failure case final failure?) return failure;
    _markCompleted((resolved.$1, memCacheWidth));
    if (tierKey != null && resolved.$2 != null) {
      IllustTierCache.record(tierKey, resolved.$2!, resolved.$1);
    }
    return ImagePreloadResult.decoded;
  }

  /// How long a user-requested preload stays wanted without a widget; the
  /// target page normally mounts and takes over well within it.
  static const _userPreloadHold = Duration(seconds: 10);

  /// Whether [url] is decoded at [decodeWidth] in the image cache now, as
  /// [preload] with the same arguments leaves it: a widget resolving it
  /// paints it in the frame it is first built.
  static bool isDecoded(
    BuildContext context,
    String url, {
    String? tierKey,
    IllustImageTier? tier,
    required int decodeWidth,
  }) {
    final resolved = tierKey != null && tier != null
        ? IllustTierCache.resolve(tierKey, tier, url).$1
        : url;
    return _statusLive(
      _syncImageKey(resolved, decodeWidth, _workerOf(context)),
    );
  }
}

class _PixivImageState extends ConsumerState<PixivImage> with TickerModeWatch {
  /// The decode the last build would fade in as a cold load; null when
  /// that build ruled the fade out for another reason.
  _HistoryEntry? _coldLoad;

  /// A ticker-mode flip only changes the output of a cold load still in
  /// flight: a decoded image paints synchronously and never fades.
  @override
  void didChangeTickerMode(bool enabled) {
    final coldLoad = _coldLoad;
    if (coldLoad == null || PixivImage._imageCompleted(coldLoad)) return;
    setState(() {});
  }

  /// The URL this element was asked to paint last build. Feed lists
  /// recycle card elements by index, so a pull-to-refresh can land a
  /// *different work* on the same element: `url` changes while the element
  /// — and `PixivImageSurface`'s retained old frame — stays. That is a slot
  /// hand-off, not a cold load.
  String? _lastShownUrl;

  /// The URL this element registered in [_demand], so a queued fetch for
  /// it is not dropped while it is on screen.
  String? _heldUrl;
  ImageDemand? _demand;

  /// Holds the new URL before releasing the old one, so a rebuild with the
  /// same URL never drops to zero holders.
  void _hold(ImageDemand demand, String url) {
    if (identical(demand, _demand) && url == _heldUrl) return;
    demand.hold(url);
    _release();
    _demand = demand;
    _heldUrl = url;
  }

  void _release() {
    final url = _heldUrl;
    if (url != null) _demand?.release(url);
    _heldUrl = null;
  }

  /// Waits before each automatic retry of a transient failure.
  static const _retryBackoff = [
    Duration(seconds: 1),
    Duration(seconds: 3),
    Duration(seconds: 8),
  ];

  /// HTTP statuses that a retry cannot fix.
  static const _permanentStatuses = {403, 404, 410};

  /// Smallest image box that shows a manual retry button; smaller slots
  /// (avatars, chips) keep the broken-image icon.
  static const _retryButtonMinSize = 48.0;

  /// Automatic retries used for the current URL.
  int _attempt = 0;

  /// Key of the network image; each bump is a fresh resolve.
  int _load = 0;
  Timer? _retryTimer;
  var _retryScheduled = false;

  /// The entry on screen as a failure a retry can fix, for a regained
  /// network to reload; null once a reload starts.
  (_HistoryEntry, double?)? _fixableFailure;
  ProviderSubscription<int>? _networkRestoreSub;

  void _listenForNetworkRestore() {
    _networkRestoreSub ??= ref.listenManual(networkRestoreSignalProvider, (
      _,
      _,
    ) {
      final failure = _fixableFailure;
      if (failure == null) return;
      _resetRetry();
      _reload(
        failure.$1,
        widget.worker ?? ref.read(imageWorkerProvider),
        automatic: false,
        blurPerWidth: failure.$2,
      );
    });
  }

  void _resetRetry() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _retryScheduled = false;
    _attempt = 0;
    _fixableFailure = null;
    _networkRestoreSub?.close();
    _networkRestoreSub = null;
  }

  @override
  void didUpdateWidget(covariant PixivImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) _resetRetry();
  }

  @override
  void dispose() {
    _networkRestoreSub?.close();
    _networkRestoreSub = null;
    _retryTimer?.cancel();
    _detachProgress();
    _release();
    super.dispose();
  }

  /// What [_trackProgress] last attached for: notifier, decode, worker, load
  /// generation, and whether the slow-handshake indicator is armed.
  Object? _progressKey;
  Object? _progressImageKey;
  ValueNotifier<ImageLoadProgress>? _progressNotifier;
  bool _progressSettled = false;

  /// Anti-flash timer armed during slow TLS/DNS/ECH handshakes before first
  /// bytes or a decoded frame arrive; cancelled in [_detachProgress],
  /// [_onSurfaceLoadSettled], and [dispose] so tests never retain pending timers.
  Timer? _handshakeTimer;
  bool _slowHandshake = false;

  /// Ends the worker progress subscription.
  void Function()? _unwatchProgress;

  void _cancelHandshake() {
    _handshakeTimer?.cancel();
    _handshakeTimer = null;
  }

  /// Arms a one-shot [PixivImage.handshakeDelay] timer that only triggers when
  /// the widget is still mounted, unresolved, and backed by a live worker
  /// backend (skipping unstarted stub workers in headless UI tests).
  void _armHandshake(ImageWorker worker, VoidCallback onSlow) {
    _cancelHandshake();
    _handshakeTimer = Timer(PixivImage.handshakeDelay, () {
      _handshakeTimer = null;
      if (!mounted || _progressSettled) return;
      if (worker.live != null) {
        onSlow();
      } else if (worker.state == ImageWorkerState.starting) {
        _armHandshake(worker, onSlow);
      }
    });
  }

  /// Subscribes to the worker's byte progress for [entry] without resolving a
  /// duplicate image stream (which would bypass `ScrollAwareImageProvider`).
  /// Attaches after the frame so notifying a sibling overlay never fires
  /// mid-build.
  ///
  /// When [showHandshake] is true (cache miss with no preview/placeholder image
  /// already visible), also arms a delayed indeterminate progress cue so slow
  /// TLS/DNS/ECH handshakes before first bytes do not leave the frame blank:
  /// - With `widget.progress` attached (detail/viewer), flips the notifier to
  ///   `ImageLoadProgress.loading()` until bytes arrive or decoding settles.
  /// - Without `widget.progress`, reveals a subtle 16dp `ParfaitSpinner` inside
  ///   the placeholder on slots `>= 48dp` (honoring reduced-motion).
  void _trackProgress(
    _HistoryEntry entry,
    ImageWorker worker, {
    required double? blurPerWidth,
    required bool showHandshake,
  }) {
    final imageKey = (entry, worker, _load, blurPerWidth);
    if (imageKey != _progressImageKey) {
      _progressImageKey = imageKey;
      _progressSettled = _slowHandshake = false;
      _cancelHandshake();
    }
    final notifier = widget.progress;
    if (notifier == null && _progressNotifier == null && !showHandshake) {
      _progressKey = null;
      return;
    }
    final key = (notifier, imageKey, showHandshake);
    if (key == _progressKey) return;
    _progressKey = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _progressKey != key) return;
      _progressNotifier?.value = const ImageLoadProgress.idle();
      _detachProgress();
      if (_progressSettled) return;
      if (notifier != null) {
        _unwatchProgress = worker.watchProgress(entry.$1, (received, total) {
          _cancelHandshake();
          notifier.value = ImageLoadProgress.ofBytes(received, total);
        });
        _progressNotifier = notifier;
        if (showHandshake) {
          _armHandshake(worker, () {
            if (!notifier.value.loading) {
              notifier.value = const ImageLoadProgress.loading();
            }
          });
        }
      } else if (showHandshake) {
        _armHandshake(worker, () => setState(() => _slowHandshake = true));
      }
    });
  }

  /// Called by `PixivImageSurface` once the current load resolves (first frame
  /// or terminal error). Cancels any armed slow-handshake timer, clears the
  /// inline handshake spinner state, and resets an external progress notifier
  /// back to idle — deferring via post-frame callback when invoked mid-build.
  void _onSurfaceLoadSettled() {
    _progressSettled = true;
    _cancelHandshake();
    final hadSlow = _slowHandshake;
    _slowHandshake = false;
    final notifier = _progressNotifier ?? widget.progress;
    _unwatchProgress?.call();
    _unwatchProgress = null;
    final resetNotifier = notifier != null && notifier.value.loading;
    if (!resetNotifier && !hadSlow) return;
    void apply() {
      if (!mounted || !_progressSettled) return;
      if (resetNotifier) notifier.value = const ImageLoadProgress.idle();
      if (hadSlow) setState(() {});
    }

    WidgetsBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks
        ? WidgetsBinding.instance.addPostFrameCallback((_) => apply())
        : apply();
  }

  void _detachProgress() {
    _cancelHandshake();
    _unwatchProgress?.call();
    _unwatchProgress = _progressNotifier = null;
  }

  /// Schedules automatic retry up to [_retryBackoff].length times; false if
  /// permanent, local-network blocked, or retries are spent.
  bool _retrying(
    Object error,
    _HistoryEntry entry,
    ImageWorker worker, {
    required double? blurPerWidth,
  }) {
    if (error is LocalNetworkBlocked) return false;
    final status = error is FetchFailure ? error.statusCode : null;
    if (_permanentStatuses.contains(status)) return false;
    _fixableFailure = (entry, blurPerWidth);
    _listenForNetworkRestore();
    if (_attempt >= _retryBackoff.length) return false;
    if (!_retryScheduled) {
      _retryScheduled = true;
      final delay = _retryBackoff[_attempt];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // A URL change in the meantime reset the schedule.
        if (!mounted || !_retryScheduled) return;
        _retryTimer = Timer(delay, () {
          _retryTimer = null;
          _reload(entry, worker, automatic: true, blurPerWidth: blurPerWidth);
        });
      });
    }
    return true;
  }

  /// Permanent or exhausted failure: offers manual tap-to-retry with button
  /// semantics (`l10n.imageRetry`) across all slot sizes.
  ///
  /// Slots `>= 48dp` show `ParfaitButton.iconCircle`; compact slots (`< 48dp`,
  /// such as avatars and chips) scale the broken-image icon cleanly inside the
  /// slot without overflowing while keeping the whole box tappable and
  /// screen-reader-labelled as a retry button.
  Widget _errorView(
    _HistoryEntry entry,
    ImageWorker worker, {
    required double? blurPerWidth,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final tip = context.maybeL10n?.imageRetry ?? 'Retry';
        void retry() => _reload(
          entry,
          worker,
          automatic: false,
          blurPerWidth: blurPerWidth,
        );
        final minDim = math.min(constraints.maxWidth, constraints.maxHeight);
        if (minDim < _retryButtonMinSize) {
          return Semantics(
            button: true,
            label: tip,
            onTap: retry,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: retry,
              child: Center(
                child: Icon(
                  AppIcons.illustBroken,
                  size: (minDim * 0.6).clamp(12.0, 20.0),
                ),
              ),
            ),
          );
        }
        return Center(
          child: ParfaitButton.iconCircle(
            icon: UiIcons.refresh,
            tooltip: tip,
            onPressed: retry,
          ),
        );
      },
    );
  }

  /// Drops the failed entry from the image cache — the same
  /// `ResizeImage`-wrapped key the visible widget resolves, which the
  /// loader's own eviction does not reach — then resolves again.
  void _reload(
    _HistoryEntry entry,
    ImageWorker worker, {
    required bool automatic,
    required double? blurPerWidth,
  }) {
    final provider = PixivImage._imageProvider(
      entry.$1,
      entry.$2,
      worker: worker,
      blurPerWidth: blurPerWidth,
    );
    unawaited(
      provider.evict().then((_) {
        if (!mounted) return;
        _networkRestoreSub?.close();
        setState(() {
          _attempt = automatic ? _attempt + 1 : 0;
          _retryScheduled = false;
          _fixableFailure = _networkRestoreSub = null;
          _load++;
        });
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final widget = this.widget;
    var imageUrl = widget.url;
    var effectiveTier = widget.tier;
    if (widget.tierKey != null && widget.tier != null && widget.tierUpgrade) {
      // Serve the best cached tier for this page: a request for medium after
      // large already decoded paints large instead of re-fetching (and
      // briefly flashing) the blurrier URL.
      (imageUrl, effectiveTier) = IllustTierCache.resolve(
        widget.tierKey!,
        widget.tier!,
        widget.url,
      );
    }
    final ImageWorker worker = widget.worker ?? ref.watch(imageWorkerProvider);
    _HistoryEntry entryAt(int? width) => (imageUrl, width);
    final dpr = widget._logicalDecodeWidth != null || widget.blur != null
        ? PixivImage._dprOf(context)
        : null;
    final targetDecodeWidth =
        widget._explicitMemCacheWidth ??
        (widget._logicalDecodeWidth != null
            ? PixivImage.decodeWidthFor(
                widget._logicalDecodeWidth,
                devicePixelRatio: dpr,
              )
            : widget._useScreenDecodeWidth
            ? PixivImage.screenDecodeWidthOf(context)
            : null);
    final blurPerWidth = dpr == null
        ? null
        : widget._blurPerWidthAt(targetDecodeWidth, dpr);
    // Reuse a live uncapped or wider decode (`IMG-03`) to avoid flashing when a
    // detail page re-lands after the viewer decoded a wider/original frame.
    var current = entryAt(targetDecodeWidth);
    var currentLive = PixivImage._isLiveInImageCache(current, worker);
    if (current.$2 case final width? when !currentLive) {
      final uncapped = entryAt(null);
      final last = PixivImage._lastDecodeOfUrl[imageUrl];
      final wider = PixivImage._isLiveInImageCache(uncapped, worker)
          ? uncapped
          : (last != null &&
                (last.$2 == null || last.$2! >= width) &&
                PixivImage._isLiveInImageCache(last, worker))
          ? last
          : null;
      if (wider != null) {
        current = wider;
        currentLive = true;
      }
    }
    final (_, effectiveWidth) = current;
    _hold(worker.demand, imageUrl);
    // Every stand-in below is a sharp frame of the work: a blurred image
    // takes none, or it would show what the user hid while it resolves.
    final previousTransition = blurPerWidth == null
        ? PixivImage._rememberTransitionUrl(
            widget.transitionKey,
            current,
            worker,
          )
        : null;
    // Progressive underlay: when no transition history exists — e.g. swiping
    // to a viewer page that never had a Hero — a lower tier already resident
    // in Flutter's imageCache paints beneath the resolving higher tier at zero
    // network cost without starting a duplicate decode.
    final underlayUrl =
        previousTransition == null &&
            blurPerWidth == null &&
            widget.tierKey != null &&
            effectiveTier != null &&
            !currentLive
        ? IllustTierCache.bestBelow(widget.tierKey!, effectiveTier)
        : null;
    // The tier record does not say which width decoded it; paint the decode
    // that is actually resident in imageCache — anything else would start a
    // duplicate decode.
    final underlayEntry = switch (underlayUrl == null
        ? null
        : PixivImage._lastDecodeOfUrl[underlayUrl]) {
      final entry? when PixivImage._isLiveInImageCache(entry, worker) => entry,
      _ => null,
    };
    // A completed current frame resolves synchronously and never reaches the
    // placeholder at all — so whenever a decoded-once previous entry exists,
    // it is always the better stand-in while the next tier resolves. Only the
    // absence of history falls back to the flat colour box or slow-handshake
    // indicator.
    final transitionPlaceholder =
        previousTransition == null && underlayEntry == null
        ? widget.placeholderWidget
        : PixivImage._lastDecodedFrame(
            previousTransition ?? underlayEntry!,
            worker: worker,
            fit: widget.fit,
            width: widget.width,
            height: widget.height,
            alignment: widget.alignment,
            filterColor: widget.filterColor,
            filterBlendMode: widget.filterBlendMode,
            filterQuality: widget.filterQuality,
          );
    _trackProgress(
      current,
      worker,
      blurPerWidth: blurPerWidth,
      showHandshake: !currentLive && transitionPlaceholder == null,
    );
    // A tier/width hand-off swaps onto an already-decoded frame. Fading the
    // new frame in leaves a half-transparent composite over the dissolving
    // old frame and the page background — the "contrast dip" flash.
    // Glide replaces the drawable instantly in that case; the crossfade
    // is only for a real cold load (placeholder colour → image).
    // `PixivImageSurface` separately skips fades when the first frame lands
    // synchronously.
    //
    // A slot hand-off is the same story one level down: this element was
    // already committed to a different URL (a recycled feed slot now
    // showing a different work, or a quality swap on the same slot).
    // `PixivImageSurface` retains whatever old frame exists via gapless
    // playback, so the replacement must be instant — fading work B in over
    // retained work A reads as a cross-work dissolve on every refreshed slot.
    //
    // Frozen tickers (a route transition owns the budget) must not arm a
    // fade: the outgoing snapshot would bake a half-transparent frame and
    // the fade resuming after landing reads as the image reloading. Read
    // without a dependency; [didChangeTickerMode] rebuilds the cold loads
    // the flip affects.
    final slotHandoff = _lastShownUrl != null && _lastShownUrl != imageUrl;
    _coldLoad =
        widget.fade &&
            previousTransition == null &&
            underlayEntry == null &&
            !slotHandoff
        ? current
        : null;
    final crossfade = _coldLoad != null && tickersEnabled;
    _lastShownUrl = imageUrl;
    final placeholderColor =
        widget.placeholderColor ??
        ParfaitTheme.colorsOf(context).surfaces.inset;
    // `PixivImageSurface` stacks the transient placeholder over the image so
    // dissolving it never lets the page background dip through mid-fade.
    final fadeOutDuration = crossfade
        ? MotionTokens.resolve(context, MotionTokens.imageFade)
        : Duration.zero;
    // An image waiting for its retry still reads as loading: a stall the
    // retry fixes never flashes the broken icon.
    Widget failed(BuildContext context, Object error) =>
        _retrying(error, current, worker, blurPerWidth: blurPerWidth)
        ? (transitionPlaceholder ?? ColoredBox(color: placeholderColor))
        : ColoredBox(
            color: placeholderColor,
            child: _errorView(current, worker, blurPerWidth: blurPerWidth),
          );
    // Avoid double-rendering spinners when a preview stand-in is already on
    // screen or when an external `ImageLoadProgressOverlay` owns progress.
    final WidgetBuilder? customPlaceholder = transitionPlaceholder != null
        ? (_) => transitionPlaceholder
        : _slowHandshake && widget.progress == null
        ? (_) => ColoredBox(
            color: placeholderColor,
            child: LayoutBuilder(
              builder: (context, c) =>
                  math.min(c.maxWidth, c.maxHeight) < _retryButtonMinSize
                  ? const SizedBox.shrink()
                  : Center(
                      child: ParfaitSpinner(
                        size: 16,
                        strokeWidth: 2,
                        color: ParfaitTheme.colorsOf(
                          context,
                        ).textSecondary.withValues(alpha: 0.55),
                        excludeFromSemantics: true,
                      ),
                    ),
            ),
          )
        : null;
    return PixivImageSurface(
      key: ValueKey((_load, blurPerWidth != null)),
      image: PixivImage._imageProvider(
        imageUrl,
        effectiveWidth,
        worker: worker,
        blurPerWidth: blurPerWidth,
      ),
      placeholderColor: placeholderColor,
      customPlaceholderBuilder: customPlaceholder,
      errorBuilder: failed,
      width: widget.width,
      height: widget.height,
      fillBoundedWidth: widget.width == null && !widget.sizeToImage,
      fit: widget.fit,
      alignment: widget.alignment,
      color: widget.filterColor,
      colorBlendMode: widget.filterBlendMode,
      filterQuality: widget.filterQuality,
      gaplessPlayback: true,
      sizeToImage: widget.sizeToImage,
      fadeOutDuration: fadeOutDuration,
      fadeOutCurve: MotionTokens.imageFadeCurve,
      onFirstFrame: () =>
          PixivImage._recordFrame(current, widget.tierKey, effectiveTier),
      onLoadSettled: _onSurfaceLoadSettled,
    );
  }
}

/// Sizes its child to the largest box within the constraints that keeps
/// the child's natural aspect ratio, scaling up as well as down: what
/// [BoxFit.contain] does to an image's pixels, done to its layout box. A
/// decoded image alone only ever shrinks to fit, so an image with fewer
/// pixels than the column stayed small, and one pinned to the column width
/// under a height cap left bars beside it.
///
/// The natural size is the child's dry layout under unbounded constraints
/// (an image's pixel size); the child must support dry layout.
class AspectFitBox extends SingleChildRenderObjectWidget {
  const AspectFitBox({super.key, super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderAspectFitBox();
}

class _RenderAspectFitBox extends RenderProxyBox {
  Size _fit(BoxConstraints constraints) {
    final natural = child?.getDryLayout(const BoxConstraints());
    if (natural == null || natural.isEmpty) return constraints.smallest;
    final scale = math.min(
      constraints.maxWidth / natural.width,
      constraints.maxHeight / natural.height,
    );
    return constraints.constrain(scale.isFinite ? natural * scale : natural);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => _fit(constraints);

  @override
  void performLayout() {
    size = _fit(constraints);
    child?.layout(BoxConstraints.tight(size));
  }
}
