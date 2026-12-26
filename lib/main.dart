import 'dart:async';

import 'package:flutter/rendering.dart' show PipelineOwner;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:parfait_native/parfait_native.dart' as native;

import 'app/app.dart';
import 'app/system_ui.dart' show resolveKeepBottomOverlayForImmersive;
import 'app/window/desktop_window.dart';
import 'core/image/legacy_image_cache.dart';
import 'core/log.dart';
import 'core/logging/crash_log.dart';
import 'core/network/native_runtime_gate.dart';
import 'core/platform/app_root_pipeline_owner.dart';
import 'core/platform/app_storage_paths.dart';
import 'core/platform/native_warmup.dart';
import 'core/platform/performance_hint_bridge.dart';
import 'core/platform/platform_caps.dart';
import 'core/platform/raster_affinity.dart';
import 'core/platform/touch_resampler.dart';

/// Entrypoint: initializes the native Rust transport (`parfait-net`) before the
/// first widget builds, since every native Pixiv API, image, download and
/// diagnostic request funnels through the shared policy client. The ordinary
/// login WebView keeps its platform-owned browser transport.
///
/// `ParfaitTransport.init` (forwarding to `ParfaitNative.init`) is idempotent.
/// A failure here means the native `libparfait_native.so` could not be loaded
/// for this ABI — the app must not silently pretend networking works, so the
/// error propagates instead of being swallowed.
/// App binding: keeps the decoded image cache across background trips.
///
/// Android posts TRIM_MEMORY_UI_HIDDEN on every backgrounding — even when
/// the system is not under real pressure — and the stock
/// [PaintingBinding.handleMemoryPressure] answers it with
/// `imageCache.clear()`. Every decoded artwork is then evicted, so
/// returning to the app re-loads and re-fades every image. Glide-based
/// Android clients only trim on genuinely high pressure; matching them
/// means keeping the decoded cache and letting the OS reclaim the process
/// before the 256MB cap matters. The chain's `didHaveMemoryPressure`
/// observer fan-out is dropped with it — the observer list is private to
/// [WidgetsBinding] and nothing in the app or its plugins registers one.
class _ParfaitBinding extends WidgetsFlutterBinding {
  /// Replaces `WidgetsFlutterBinding.ensureInitialized` so the app runs on
  /// this binding. Call once, in main(), before anything touches binding
  /// state — the constructor registers itself as the singleton.
  static void ensureInitialized() {
    _ParfaitBinding();
  }

  // Replicates the stock chain with one distinction: decoded frames are
  // evicted only when the pressure signal arrives while the app is actually
  // resumed — the genuine low-memory case. TRIM_MEMORY_UI_HIDDEN arrives
  // hidden/paused on every backgrounding, where clearing the cache would
  // just force a re-decode-and-fade of every image on return. The
  // call-super contract is skipped intentionally — super would reintroduce
  // the unconditional clear this override exists to control.
  @override
  // ignore: must_call_super
  void handleMemoryPressure() {
    rootBundle.clear();
    imageCache.clearLiveImages();
    final lifecycle = SchedulerBinding.instance.lifecycleState;
    if (lifecycle == null || lifecycle == AppLifecycleState.resumed) {
      imageCache.clear();
    }
  }

  // Throttles semantics pushes to the platform; see AppRootPipelineOwner.
  @override
  PipelineOwner createRootPipelineOwner() => AppRootPipelineOwner();

  late final _touch = TouchResampler(
    dispatch: super.handlePointerEvent,
    requestFrame: scheduleFrame,
  );

  // Without frames (in the background) a queued move would wait for good.
  @override
  void handlePointerEvent(PointerEvent event) {
    if (!kTouchResample) return super.handlePointerEvent(event);
    _touch.add(event, queue: framesEnabled);
  }

  // The refresh period the engine adds to a vsync to stamp its frame; 60 Hz
  // until the display reports a rate.
  Duration get _framePeriod {
    final rate = platformDispatcher.implicitView?.display.refreshRate ?? 0;
    final hz = rate.isFinite && rate > 0 ? rate : 60.0;
    return Duration(microseconds: (1e6 / hz).round());
  }

  @override
  void handleAppLifecycleStateChanged(AppLifecycleState state) {
    super.handleAppLifecycleStateChanged(state);
    if (!framesEnabled) _touch.flush();
  }

  // The frame's touch moves go out first, so this frame's animations and
  // layout already see them. A move still queued asks for the next frame
  // only after super, which clears the scheduled-frame flag.
  @override
  void handleBeginFrame(Duration? rawTimeStamp) {
    // The warm-up frame has no vsync time to sample at.
    if (rawTimeStamp != null) _touch.sample(rawTimeStamp, _framePeriod);
    super.handleBeginFrame(rawTimeStamp);
    if (_touch.hasPending) scheduleFrame();
  }
}

Future<void> main() => bootParfaitApp();

/// Shared boot sequence used by both production (`main`) and isolated dev
/// (`main_dev.dart`). Production omits all dev overrides so startup paths and
/// storage locations remain identical to release builds.
Future<void> bootParfaitApp({
  Future<AppStoragePaths> Function()? resolveDevStoragePaths,
  Future<void> Function(AppStoragePaths paths)? beforeRunApp,
  List<Override> additionalOverrides = const [],
  Widget Function(GoRouter router, Widget child)? devWorkbenchBuilder,
}) async {
  await runZonedGuarded(() async {
    _ParfaitBinding.ensureInitialized();
    if (resolveDevStoragePaths != null) {
      final devPaths = await resolveDevStoragePaths();
      AppStoragePaths.setActive(devPaths);
      await devPaths.ensureCreated();
    }
    final activePaths = AppStoragePaths.active;
    if (beforeRunApp != null) {
      await beforeRunApp(activePaths);
    }
    // R3: local crash capture before anything else can throw — file logging
    // only, no remote telemetry.
    CrashLog.install(await activePaths.resolveSupportDir());
    await _run(
      devStoragePaths: activePaths.isDev ? activePaths : null,
      additionalOverrides: additionalOverrides,
      devWorkbenchBuilder: devWorkbenchBuilder,
    );
  }, CrashLog.record);
}

Future<void> _run({
  AppStoragePaths? devStoragePaths,
  List<Override> additionalOverrides = const [],
  Widget Function(GoRouter router, Widget child)? devWorkbenchBuilder,
}) async {
  // High refresh is requested per-surface in MainActivity
  // (onFlutterSurfaceViewCreated → Surface.setFrameRate to the panel's top
  // rate): OEM builds throttle vsync *delivery* to ~60Hz a few seconds after
  // the last touch, and only a touch or an explicit surface frame-rate vote
  // restores it — return animations always play after the touch ends, so
  // they were the only animations stuck in the throttled window.
  // preferredDisplayModeId is deliberately NOT pinned: it neither stopped
  // the throttle nor is needed once the surface votes for its own rate.
  // Decoded-thumbnail cache: 160MB keeps the active feed + detail pages
  // resident once offscreen tabs unpin _liveImages, curbing Vulkan VRAM
  // pressure and kgsl allocator fragmentation on 4x-DPR phones.
  PaintingBinding.instance.imageCache.maximumSizeBytes = 160 << 20;
  // Initialize the unified Rust native library (parfait_native) before runApp
  // so synchronous parfait-core FFI helpers and the parfait-net transport are
  // ready on the first frame.
  await (NativeRuntimeGate.ready = native.ParfaitTransport.init());
  if (PlatformCaps.system().isAndroid) unawaited(freeRasterThreads());
  installPerformanceHintBridge();
  // The desktop window is placed before the first frame: the saved size and
  // position, fitted to a display's work area, instead of the runner's
  // phone-adjacent default. A failure keeps the runner's window and is
  // logged; it must not stop the app from starting.
  try {
    await prepareDesktopWindow();
  } on Object catch (error) {
    log('window: desktop window setup failed: $error');
  }
  runApp(
    ProviderScope(
      overrides: [
        if (devStoragePaths != null)
          appStoragePathsProvider.overrideWithValue(devStoragePaths),
        ...additionalOverrides,
      ],
      child: ParfaitApp(devWorkbenchBuilder: devWorkbenchBuilder),
    ),
  );
  unawaited(_deleteLegacyImageCache());
  unawaited(_warmUpNativeChannels());
}

/// Pays the slow first calls of a few platform channels on a still screen
/// after startup, not inside the first detail page transition.
Future<void> _warmUpNativeChannels() async {
  if (!PlatformCaps.system().isAndroid) return;
  await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  await warmUpWhenQuiet([
    ...androidChannelWarmupSteps(),
    resolveKeepBottomOverlayForImmersive,
  ]);
}

/// The image cache the worker replaced can hold hundreds of MB. It goes
/// once the first frame is on screen, off the startup path; every launch
/// checks again, which costs a few stats.
Future<void> _deleteLegacyImageCache() async {
  await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  final paths = AppStoragePaths.active;
  final deleted = await deleteLegacyImageCache(
    temp: await paths.resolveTempDir(),
    support: await paths.resolveSupportDir(),
  );
  if (deleted.isNotEmpty) log('deleted the legacy image cache: $deleted');
}
