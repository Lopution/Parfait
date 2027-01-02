// Standalone `--profile` AOT performance lab entrypoint.
//
// Boots the exact production app graph via [bootParfaitApp] with zero edits to
// `lib/`, zero impact on release APK size or `tool/code_budget.json`, while
// exposing real-time FrameTiming, Layer-Tree structural accounting, 120Hz
// organic pointer synthesis through `_ParfaitBinding.handlePointerEvent` and
// `TouchResampler`, Input-to-First-Frame latency, SQLite stress seeding,
// simulated accessibility semantics, and CPU speed calibration.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:parfait/app/dev_workbench/dev_workbench_bridge.dart';
import 'package:parfait/app/widgets/feed/illust_card.dart';
import 'package:parfait/core/auth/account.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/auth/credential.dart';
import 'package:parfait/core/debug/dev_isolated_stores.dart';
import 'package:parfait/core/debug/dev_telemetry.dart';
import 'package:parfait/core/debug/dev_workbench_agent.dart';
import 'package:parfait/core/download/download_providers.dart';
import 'package:parfait/core/download/download_sink.dart';
import 'package:parfait/core/entity/illust_store.dart';
import 'package:parfait/core/history/history_models.dart';
import 'package:parfait/core/history/history_repository.dart';
import 'package:parfait/core/illust/illust_detail_controller.dart';
import 'package:parfait/core/image/image_worker_providers.dart';
import 'package:parfait/core/log.dart';
import 'package:parfait/core/logging/crash_log.dart';
import 'package:parfait/core/network/dev_transport_override.dart';
import 'package:parfait/core/platform/app_storage_paths.dart';
import 'package:parfait/core/platform/desktop_file_sink.dart';
import 'package:parfait/core/platform/saf_tree.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/core/settings/settings_controller.dart';
import 'package:parfait/core/translation/translation_service.dart';
import 'package:parfait/main.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

Future<void> main(List<String> args) async {
  final options = DevClientOptions.fromRuntime(args);
  await bootParfaitApp(
    resolveDevStoragePaths: () async {
      final root = await AppStoragePaths.resolveDefaultDevRoot();
      return AppStoragePaths.dev(root, profileName: options.profileName);
    },
    additionalOverrides: [
      devTransportProvider.overrideWith(
        () => DevTransportNotifier(options.initialTransportConfig),
      ),
      credentialStoreProvider.overrideWith(
        (ref) => DevFileCredentialStore(
          ref.watch(appStoragePathsProvider).credentialsDir!,
        ),
      ),
      translationCredentialStoreProvider.overrideWith(
        (ref) => DevFileTranslationCredentialStore(
          ref.watch(appStoragePathsProvider).credentialsDir!,
        ),
      ),
      // Keep stress-download writes inside the isolated dev sandbox so running
      // on a real physical phone never pollutes the user's MediaStore gallery.
      downloadSinkFactoryProvider.overrideWith((ref) {
        final devDownloadsDir = ref.watch(appStoragePathsProvider).downloadsDir;
        return DestinationAwareSinkFactory(
          mediaStore: MediaStoreSinkFactory(
            DesktopFileMediaStoreSession(
              baseDirectory: devDownloadsDir == null
                  ? null
                  : () async => devDownloadsDir,
            ),
          ),
          saf: ref.watch(safDocumentSinkFactoryProvider),
        );
      }),
    ],
    beforeRunApp: (paths) async {
      final prefsFile = paths.preferencesFile;
      if (prefsFile != null) {
        SharedPreferencesAsyncPlatform.instance =
            DevFileSharedPreferencesAsyncPlatform(prefsFile);
      }
      devLogListener = (message) =>
          DevTelemetry.instance.record(message, level: 'info', source: 'log');
      CrashLog.devCrashListener = (action, summary) =>
          DevTelemetry.instance.record(
            action == null ? summary : '[$action] $summary',
            level: 'error',
            source: 'crash',
          );
    },
    devWorkbenchBuilder: (router, child) =>
        _PerfLabHost(router: router, options: options, child: child),
  );
}

class _PerfLabHost extends ConsumerStatefulWidget {
  const _PerfLabHost({
    required this.router,
    required this.options,
    required this.child,
  });

  final GoRouter router;
  final DevClientOptions options;
  final Widget child;

  @override
  ConsumerState<_PerfLabHost> createState() => _PerfLabHostState();
}

class _PerfLabHostState extends ConsumerState<_PerfLabHost> {
  static const _accountId = '900001';

  DevWorkbenchAgent? _agent;
  SemanticsHandle? _semanticsHandle;
  int _nextPointerId = 100;

  // Active recording state (zero overhead when idle).
  bool _recording = false;
  developer.TimelineTask? _cujTask;
  String _activeCuj = '';
  final Stopwatch _sessionClock = Stopwatch();
  final List<Map<String, int>> _frames = <Map<String, int>>[];
  final List<int> _inputLatenciesUs = <int>[];
  int? _pendingInputStartUs;
  Map<String, int> _layerPeak = <String, int>{};
  final Map<String, int> _layerSums = <String, int>{};
  int _layerSamples = 0;
  int _dynamicOffscreenFrames = 0;
  int _lastOffscreenSig = -1;
  int _peakImageCacheBytes = 0;
  int _peakLiveImageCount = 0;
  Map<String, Object?> _startEnv = const <String, Object?>{};
  bool _persistentHookInstalled = false;
  double? _textScaleOverride;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _installPersistentLayerHook();
      _startAgent();
    });
  }

  void _installPersistentLayerHook() {
    if (_persistentHookInstalled) return;
    _persistentHookInstalled = true;
    SchedulerBinding.instance.addPersistentFrameCallback(_onPostFrameSample);
  }

  void _startAgent() {
    final origin = widget.options.workbenchUrl;
    if (origin == null) return;
    _agent = DevWorkbenchAgent(
      workbenchOrigin: origin,
      clientId:
          '${Platform.operatingSystem}-${widget.options.profileName}-$pid',
      platformLabel: Platform.operatingSystem,
      token: widget.options.workbenchToken,
      buildSnapshot: _buildSnapshot,
      dispatchCommand: _dispatch,
    )..start();
  }

  @override
  void dispose() {
    _stopTimings();
    _semanticsHandle?.dispose();
    _semanticsHandle = null;
    _agent?.dispose();
    _agent = null;
    super.dispose();
  }

  void _onTimings(List<FrameTiming> timings) {
    if (!_recording) return;
    for (final t in timings) {
      final buildUs = t.buildDuration.inMicroseconds;
      final rasterUs = t.rasterDuration.inMicroseconds;
      final totalUs = t.totalSpan.inMicroseconds;
      final vsyncUs = t.vsyncOverhead.inMicroseconds;
      final startUs = t.timestampInMicroseconds(ui.FramePhase.vsyncStart);
      final finishUs = t.timestampInMicroseconds(ui.FramePhase.rasterFinish);
      _frames.add(<String, int>{
        'b': buildUs,
        'r': rasterUs,
        't': totalUs,
        'v': vsyncUs,
        's': startUs,
        'f': finishUs,
      });
      final pending = _pendingInputStartUs;
      if (pending != null) {
        final elapsed = _sessionClock.elapsedMicroseconds - pending;
        if (elapsed >= 0) _inputLatenciesUs.add(elapsed);
        _pendingInputStartUs = null;
      }
    }
  }

  ({Map<String, int> counts, int offscreenSig})? _sampleLayerTree() {
    final view = RendererBinding.instance.renderViews.firstOrNull;
    if (view == null) return null;
    // ignore: invalid_use_of_protected_member -- Perf-only --profile layer accounting outside lib/
    final rootLayer = view.layer;
    if (rootLayer == null) return null;
    var opacity = 0;
    var backdrop = 0;
    var shaderMask = 0;
    var colorFilter = 0;
    var imageFilter = 0;
    var clipPath = 0;
    var clipRRect = 0;
    var picture = 0;
    var total = 0;
    var offscreenSig = 0;

    void walk(Layer layer) {
      total++;
      if (layer is OpacityLayer) {
        opacity++;
        offscreenSig = Object.hash(
          offscreenSig,
          layer.alpha,
          layer.offset.dx.round(),
          layer.offset.dy.round(),
        );
      } else if (layer is BackdropFilterLayer) {
        backdrop++;
        offscreenSig = Object.hash(offscreenSig, layer.hashCode);
      } else if (layer is ShaderMaskLayer) {
        shaderMask++;
        final r = layer.maskRect;
        offscreenSig = Object.hash(
          offscreenSig,
          r?.width.round(),
          r?.height.round(),
        );
      } else if (layer is ColorFilterLayer) {
        colorFilter++;
      } else if (layer is ImageFilterLayer) {
        imageFilter++;
      } else if (layer is ClipPathLayer) {
        clipPath++;
        final b = layer.clipPath?.getBounds();
        offscreenSig = Object.hash(
          offscreenSig,
          b?.width.round(),
          b?.height.round(),
        );
      } else if (layer is ClipRRectLayer) {
        clipRRect++;
      } else if (layer is PictureLayer) {
        picture++;
      }
      if (layer is ContainerLayer) {
        var child = layer.firstChild;
        while (child != null) {
          walk(child);
          child = child.nextSibling;
        }
      }
    }

    walk(rootLayer);
    return (
      counts: <String, int>{
        'opacity': opacity,
        'backdrop': backdrop,
        'shaderMask': shaderMask,
        'colorFilter': colorFilter,
        'imageFilter': imageFilter,
        'clipPath': clipPath,
        'clipRRect': clipRRect,
        'picture': picture,
        'total': total,
      },
      offscreenSig: offscreenSig,
    );
  }

  void _onPostFrameSample(Duration _) {
    if (!_recording) return;
    final cache = PaintingBinding.instance.imageCache;
    if (cache.currentSizeBytes > _peakImageCacheBytes) {
      _peakImageCacheBytes = cache.currentSizeBytes;
    }
    if (cache.liveImageCount > _peakLiveImageCount) {
      _peakLiveImageCount = cache.liveImageCount;
    }
    final tree = _sampleLayerTree();
    if (tree == null) return;
    final sample = tree.counts;
    final offscreenSig = tree.offscreenSig;
    if (_layerSamples > 0 &&
        ((sample['opacity'] ?? 0) > 0 ||
            (sample['shaderMask'] ?? 0) > 0 ||
            (sample['backdrop'] ?? 0) > 0) &&
        offscreenSig != _lastOffscreenSig) {
      _dynamicOffscreenFrames++;
    }
    _lastOffscreenSig = offscreenSig;
    _layerSamples++;

    for (final e in sample.entries) {
      final prev = _layerPeak[e.key] ?? 0;
      if (e.value > prev) _layerPeak[e.key] = e.value;
      _layerSums[e.key] = (_layerSums[e.key] ?? 0) + e.value;
    }
  }

  void _stopTimings() {
    if (_recording) {
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
      _recording = false;
    }
  }

  String _currentRoute() {
    try {
      return widget.router.state.uri.toString();
    } on Object {
      return widget.router.routeInformationProvider.value.uri.toString();
    }
  }

  int _routeStackDepth() {
    try {
      return widget.router.routerDelegate.currentConfiguration.matches.length;
    } on Object {
      return 0;
    }
  }

  Map<String, Object?> _envStats() {
    final cache = PaintingBinding.instance.imageCache;
    var elements = 0;
    var renderObjects = 0;
    var pixivImages = 0;
    final root = WidgetsBinding.instance.rootElement;
    if (root != null) {
      void count(Element el) {
        elements++;
        if (el is RenderObjectElement) renderObjects++;
        if (el.widget.runtimeType.toString().contains('PixivImage')) {
          pixivImages++;
        }
        el.visitChildren(count);
      }

      root.visitChildren(count);
    }
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    final dpr = view?.devicePixelRatio ?? 1.0;
    final size = view == null ? Size.zero : view.physicalSize / dpr;
    return <String, Object?>{
      'route': _currentRoute(),
      'stackDepth': _routeStackDepth(),
      'viewportW': size.width.round(),
      'viewportH': size.height.round(),
      'dpr': dpr,
      'refreshHz': view?.display.refreshRate ?? 60.0,
      'rssBytes': ProcessInfo.currentRss,
      'maxRssBytes': ProcessInfo.maxRss,
      'imageCacheCount': cache.currentSize,
      'imageCacheBytes': cache.currentSizeBytes,
      'liveImages': cache.liveImageCount,
      'pendingImages': cache.pendingImageCount,
      'elements': elements,
      'renderObjects': renderObjects,
      'pixivImages': pixivImages,
      'semanticsEnabled': SemanticsBinding.instance.semanticsEnabled,
      'errorCount': DevTelemetry.instance.errorCount,
    };
  }

  Future<Map<String, Object?>> _buildSnapshot() async =>
      _recording ? const <String, Object?>{} : <String, Object?>{'ok': true};

  Future<Map<String, Object?>> _dispatch(
    String type,
    Map<String, Object?> args,
  ) async {
    switch (type) {
      case 'loopbackSignIn':
        return _loopbackSignIn(args);
      case 'calibrateCpu':
        return _calibrateCpu();
      case 'configurePerf':
        return _configurePerf(args);
      case 'seedHistory':
        return _seedHistory((args['count'] as num?)?.toInt() ?? 600);
      case 'getVmInfo':
        final info = await developer.Service.getInfo();
        return <String, Object?>{
          'ok': true,
          'serverUri': info.serverUri?.toString(),
          'pid': pid,
          'env': _envStats(),
        };
      case 'navigate':
        final path = args['path']?.toString() ?? '/recommended';
        if (args['push'] == true) {
          unawaited(widget.router.push<void>(path));
        } else {
          widget.router.go(path);
        }
        return <String, Object?>{'ok': true, 'route': _currentRoute()};
      case 'pop':
        var popped = false;
        if (widget.router.canPop()) {
          widget.router.pop();
          popped = true;
        }
        return <String, Object?>{
          'ok': true,
          'popped': popped,
          'route': _currentRoute(),
        };
      case 'findCard':
        return _findCard((args['index'] as num?)?.toInt() ?? 0);
      case 'findTarget':
        return _findTarget(args);
      case 'findWidget':
        return _findWidget(args);
      case 'enqueueStressDownloads':
        return _enqueueStressDownloads((args['count'] as num?)?.toInt() ?? 12);
      case 'envStats':
        return _envStats();
      case 'perfStart':
        return _perfStart(args['cuj']?.toString() ?? 'unnamed');
      case 'perfStop':
        return _perfStop();
      case 'injectGesture':
        return _injectGesture(args);
      case 'clearImageCache':
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        return <String, Object?>{'ok': true};
      case 'setTextScale':
        final rawScale = args['scale'];
        final nextScale = rawScale is num
            ? rawScale.toDouble().clamp(0.5, 3.0)
            : null;
        if (mounted && _textScaleOverride != nextScale) {
          setState(() => _textScaleOverride = nextScale);
        }
        return <String, Object?>{
          'ok': true,
          'textScale': nextScale,
          'env': _envStats(),
        };
      case 'setProfileFlags':
        debugProfileBuildsEnabled = args['builds'] == true;
        debugProfileLayoutsEnabled = args['layouts'] == true;
        debugProfilePaintsEnabled = args['paints'] == true;
        return <String, Object?>{'ok': true};
      case 'dumpLayerOwners':
        return _dumpLayerOwners();
      case 'recentErrors':
        return <String, Object?>{
          'ok': true,
          'count': DevTelemetry.instance.errorCount,
          'errors': [
            for (final e in DevTelemetry.instance.recentErrors(limit: 20))
              '${e.source}: ${e.message}',
          ],
        };
      default:
        throw UnsupportedError('unknown perf command: $type');
    }
  }

  Map<String, Object?> _dumpLayerOwners() {
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return <String, Object?>{'owners': const <Object?>[]};
    final owners = <Map<String, Object?>>[];
    final stack = <String>[];

    void walk(Element el) {
      final wName = el.widget.runtimeType.toString();
      stack.add(wName);
      if (el is RenderObjectElement) {
        final ro = el.renderObject;
        // ignore: invalid_use_of_protected_member -- Perf-only --profile layer attribution outside lib/
        final layer = ro.layer;
        String? kind;
        Object? extra;
        if (layer is OpacityLayer) {
          kind = 'OpacityLayer';
          extra = 'alpha=${layer.alpha}';
        } else if (layer is BackdropFilterLayer) {
          kind = 'BackdropFilterLayer';
        } else if (layer is ShaderMaskLayer) {
          kind = 'ShaderMaskLayer';
        } else if (layer is ClipPathLayer) {
          kind = 'ClipPathLayer';
        } else if (layer is ColorFilterLayer) {
          kind = 'ColorFilterLayer';
        } else if (layer is ImageFilterLayer) {
          kind = 'ImageFilterLayer';
        } else if (ro.runtimeType.toString().contains('DockLens')) {
          kind = 'CustomLayerHandle(DockLens)';
        }
        if (kind != null) {
          final tail = stack.length <= 7
              ? stack.join(' > ')
              : stack.sublist(stack.length - 7).join(' > ');
          final sz = ro is RenderBox && ro.hasSize
              ? '${ro.size.width.round()}x${ro.size.height.round()}'
              : '';
          owners.add(<String, Object?>{
            'kind': kind,
            'ro': ro.runtimeType.toString(),
            'size': sz,
            'extra': ?extra,
            'chain': tail,
          });
        }
      }
      el.visitChildren(walk);
      stack.removeLast();
    }

    root.visitChildren(walk);
    final treeCounts = _sampleLayerTree()?.counts;
    return <String, Object?>{
      'route': _currentRoute(),
      'count': owners.length,
      'owners': owners,
      'restingLayers': ?treeCounts,
    };
  }

  Future<Map<String, Object?>> _loopbackSignIn(
    Map<String, Object?> args,
  ) async {
    await ref
        .read(settingsProvider.notifier)
        .patch((s) => s.copyWith(guideCompleted: true));
    const account = Account(
      id: _accountId,
      userId: 900001,
      name: 'Parfait Dev',
      profileImageUrl: 'https://s.pximg.net/user-profile/avatar_900001.jpg',
    );
    const cred = Credential(
      accessToken: 'dev-loopback-access',
      refreshToken: 'dev-loopback-refresh',
    );
    await ref.read(accountStoreProvider.notifier).upsertAccount(account, cred);
    widget.router.go('/recommended');
    return <String, Object?>{'ok': true, 'accountId': _accountId};
  }

  Future<Map<String, Object?>> _configurePerf(Map<String, Object?> args) async {
    final glassRaw = args['glassMode']?.toString();
    final darkMode = args['darkMode'];
    final hideMuted = args['hideMuted'];
    final a11y = args['accessibilitySemantics'];

    if (glassRaw != null || darkMode is bool || hideMuted is bool) {
      await ref.read(settingsProvider.notifier).patch((s) {
        var next = s;
        if (glassRaw != null) {
          final mode = glassRaw == 'standard'
              ? GlassMaterialMode.standard
              : GlassMaterialMode.none;
          next = next.copyWith(
            appearance: next.appearance.copyWith(glassMode: mode),
          );
        }
        if (darkMode is bool) {
          next = next.copyWith(
            themeCode: darkMode
                ? AppSettings.darkTheme
                : AppSettings.lightTheme,
          );
        }
        if (hideMuted is bool) {
          next = next.copyWith(hideMuted: hideMuted);
        }
        return next;
      });
    }
    if (a11y is bool) {
      if (a11y && _semanticsHandle == null) {
        _semanticsHandle = SemanticsBinding.instance.ensureSemantics();
      } else if (!a11y && _semanticsHandle != null) {
        _semanticsHandle?.dispose();
        _semanticsHandle = null;
      }
    }
    return <String, Object?>{'ok': true, 'env': _envStats()};
  }

  Future<Map<String, Object?>> _seedHistory(int count) async {
    final repo = ref.read(historyRepositoryProvider);
    final baseTime = DateTime.now().toUtc();
    final sw = Stopwatch()..start();
    for (var i = 0; i < count; i++) {
      final iid = 900001 + (i % 240);
      await repo.upsert(
        HistoryRecord(
          accountId: _accountId,
          contentType: HistoryContentType.illust,
          contentId: iid + i * 1000,
          lastViewedAt: baseTime.subtract(Duration(seconds: i * 17)),
          snapshot: HistorySnapshot(
            title: '黄昏の港湾都市・履歴項目 #$i ✨',
            authorName: '蒼井アトリエ',
            authorId: 910001 + (i % 15),
            coverUrl:
                'https://i.pximg.net/c/540x540_70/img-master/img/${iid}_p0.jpg',
            tagsText: 'オリジナル\n風景\n背景\nサイバーパンク\n星空',
          ),
          visibleDuration: const Duration(seconds: 12),
        ),
      );
    }
    sw.stop();
    return <String, Object?>{
      'ok': true,
      'seeded': count,
      'elapsedMs': sw.elapsedMilliseconds,
    };
  }

  Future<Map<String, Object?>> _calibrateCpu() async {
    // 1. JSON decode + sort/filter benchmark (60 realistic illust records x 20 iterations)
    final sampleJson = jsonEncode(<String, Object?>{
      'illusts': [
        for (var i = 0; i < 60; i++)
          <String, Object?>{
            'id': 900001 + i,
            'title': '黄昏の港湾都市・ベンチマーク #$i ✨🎨',
            'width': 1200,
            'height': 1800,
            'tags': [
              for (var t = 0; t < 10; t++)
                <String, Object?>{'name': 'タグ_$t', 'translated_name': '标签_$t'},
            ],
            'user': <String, Object?>{
              'id': 910001 + (i % 15),
              'name': '蒼井アトリエ',
            },
          },
      ],
    });
    final swJson = Stopwatch()..start();
    var sink = 0;
    for (var r = 0; r < 25; r++) {
      final map = jsonDecode(sampleJson) as Map<String, dynamic>;
      final list = (map['illusts'] as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .toList();
      list.sort((a, b) => (b['id'] as int).compareTo(a['id'] as int));
      sink += list.first['id'] as int;
    }
    swJson.stop();

    // 2. SkParagraph CJK/Japanese/Emoji text shaping benchmark (120 paragraphs)
    final swLayout = Stopwatch()..start();
    for (var i = 0; i < 120; i++) {
      final pb = ui.ParagraphBuilder(
        ui.ParagraphStyle(fontSize: 14, maxLines: 2, ellipsis: '…'),
      )..addText('黄昏の港湾都市・残響メモワール #$i 繁花與星塵 ✨🎨🌊');
      final p = pb.build()..layout(const ui.ParagraphConstraints(width: 180));
      sink += p.height.round();
      p.dispose();
    }
    swLayout.stop();

    // 3. Synthetic RGBA image upload/codec benchmark (800x800 pixels)
    final swImg = Stopwatch()..start();
    final pixels = Uint8List(800 * 800 * 4);
    for (var i = 0; i < pixels.length; i += 4) {
      pixels[i] = (i * 13) & 255;
      pixels[i + 1] = (i * 29) & 255;
      pixels[i + 2] = (i * 47) & 255;
      pixels[i + 3] = 255;
    }
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      pixels,
      800,
      800,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    final img = await completer.future;
    sink += img.width;
    img.dispose();
    swImg.stop();

    final jsonMs = swJson.elapsedMicroseconds / 1000.0;
    final layoutMs = swLayout.elapsedMicroseconds / 1000.0;
    final imgMs = swImg.elapsedMicroseconds / 1000.0;
    return <String, Object?>{
      'ok': true,
      'sink': sink,
      'jsonMs': jsonMs,
      'layoutMs': layoutMs,
      'imgMs': imgMs,
      'totalMs': jsonMs + layoutMs + imgMs,
      'env': _envStats(),
    };
  }

  Map<String, Object?> _perfStart(String cuj) {
    _stopTimings();
    _activeCuj = cuj;
    _frames.clear();
    _inputLatenciesUs.clear();
    _pendingInputStartUs = null;
    _layerPeak = <String, int>{};
    _layerSums.clear();
    _layerSamples = 0;
    _dynamicOffscreenFrames = 0;
    _lastOffscreenSig = -1;
    final cache = PaintingBinding.instance.imageCache;
    _peakImageCacheBytes = cache.currentSizeBytes;
    _peakLiveImageCount = cache.liveImageCount;
    _startEnv = _envStats();
    _sessionClock
      ..reset()
      ..start();
    _recording = true;
    _cujTask?.finish();
    _cujTask = developer.TimelineTask()..start('CUJ:$cuj');
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    return <String, Object?>{'ok': true, 'cuj': cuj, 'startEnv': _startEnv};
  }

  Map<String, Object?> _perfStop() {
    _stopTimings();
    _sessionClock.stop();
    _cujTask?.finish();
    _cujTask = null;
    final endEnv = _envStats();
    final endImageCacheBytes = (endEnv['imageCacheBytes'] as int?) ?? 0;
    final endLiveImages = (endEnv['liveImages'] as int?) ?? 0;
    if (endImageCacheBytes > _peakImageCacheBytes) {
      _peakImageCacheBytes = endImageCacheBytes;
    }
    if (endLiveImages > _peakLiveImageCount) {
      _peakLiveImageCount = endLiveImages;
    }
    final layerAvg = <String, double>{
      for (final e in _layerSums.entries)
        e.key: _layerSamples > 0 ? e.value / _layerSamples : 0.0,
    };
    return <String, Object?>{
      'ok': true,
      'cuj': _activeCuj,
      'durationMs': _sessionClock.elapsedMicroseconds / 1000.0,
      'frames': List<Map<String, int>>.of(_frames),
      'inputLatenciesUs': List<int>.of(_inputLatenciesUs),
      'layerSamples': _layerSamples,
      'layerPeak': Map<String, int>.of(_layerPeak),
      'layerAvg': layerAvg,
      'dynamicOffscreenFrames': _dynamicOffscreenFrames,
      'peakImageCacheBytes': _peakImageCacheBytes,
      'peakLiveImageCount': _peakLiveImageCount,
      'startEnv': _startEnv,
      'endEnv': endEnv,
      'imageWorker': ref.read(imageWorkerProvider).toString(),
    };
  }

  Map<String, Object?> _findCard(int index) {
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return <String, Object?>{'found': false};
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    final dpr = view?.devicePixelRatio ?? 1.0;
    final vp = view == null ? Size.zero : view.physicalSize / dpr;
    final rects = <({Rect rect, int illustId})>[];

    void visit(Element el) {
      final w = el.widget;
      if (w is Offstage && w.offstage) return;
      if (w is TickerMode && !w.enabled) return;
      if (w is IllustCard) {
        final ro = el.renderObject;
        if (ro is RenderBox && ro.hasSize && ro.attached && !ro.size.isEmpty) {
          final r = ro.localToGlobal(Offset.zero) & ro.size;
          if (r.center.dy > 80 &&
              r.center.dy < vp.height - 100 &&
              r.center.dx > 0 &&
              r.center.dx < vp.width) {
            rects.add((rect: r, illustId: w.entity.id));
          }
        }
        return;
      }
      el.visitChildren(visit);
    }

    root.visitChildren(visit);
    if (rects.isEmpty) return <String, Object?>{'found': false};
    final chosen = rects[index.clamp(0, rects.length - 1)];
    return <String, Object?>{
      'found': true,
      'count': rects.length,
      'illustId': chosen.illustId,
      'x': chosen.rect.center.dx,
      'y': chosen.rect.center.dy,
      'width': chosen.rect.width,
      'height': chosen.rect.height,
    };
  }

  Map<String, Object?> _findTarget(Map<String, Object?> args) {
    final text = args['text']?.toString();
    final keyName = args['key']?.toString();
    final semantics = args['semantics']?.toString();
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return <String, Object?>{'found': false};
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    final dpr = view?.devicePixelRatio ?? 1.0;
    final vp = view == null ? Size.zero : view.physicalSize / dpr;
    Rect? best;

    void visit(Element el) {
      if (best != null) return;
      final w = el.widget;
      if (w is Offstage && w.offstage) return;
      if (w is TickerMode && !w.enabled) return;
      var hit = false;
      if (keyName != null && keyName.isNotEmpty) {
        final k = w.key;
        if ((k is ValueKey<String> && k.value == keyName) ||
            (k != null && k.toString().contains(keyName))) {
          hit = true;
        }
      }
      if (!hit && text != null && text.isNotEmpty) {
        if (w is Text) {
          final data = w.data ?? w.textSpan?.toPlainText() ?? '';
          if (data.contains(text)) hit = true;
        } else if (w is RichText && w.text.toPlainText().contains(text)) {
          hit = true;
        }
      }
      if (!hit && semantics != null && semantics.isNotEmpty) {
        if (w is Semantics) {
          final lbl = w.properties.label ?? w.properties.tooltip ?? '';
          if (lbl.contains(semantics)) hit = true;
        }
      }
      if (hit) {
        final ro = el.renderObject;
        if (ro is RenderBox && ro.hasSize && ro.attached && !ro.size.isEmpty) {
          final r = ro.localToGlobal(Offset.zero) & ro.size;
          if (r.center.dx >= 0 &&
              r.center.dx <= vp.width &&
              r.center.dy >= 0 &&
              r.center.dy <= vp.height) {
            best = r;
            return;
          }
        }
      }
      el.visitChildren(visit);
    }

    root.visitChildren(visit);
    if (best == null) return <String, Object?>{'found': false};
    return <String, Object?>{
      'found': true,
      'x': best!.center.dx,
      'y': best!.center.dy,
      'width': best!.width,
      'height': best!.height,
    };
  }

  Map<String, Object?> _findWidget(Map<String, Object?> args) {
    final typeName = args['typeName']?.toString() ?? '';
    final index = (args['index'] as num?)?.toInt() ?? 0;
    final minYr = (args['minYr'] as num?)?.toDouble() ?? 0.0;
    final maxYr = (args['maxYr'] as num?)?.toDouble() ?? 1.0;
    final root = WidgetsBinding.instance.rootElement;
    if (root == null || typeName.isEmpty) {
      return <String, Object?>{'found': false};
    }
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    final dpr = view?.devicePixelRatio ?? 1.0;
    final vp = view == null ? Size.zero : view.physicalSize / dpr;
    final hits = <Rect>[];

    void visit(Element el) {
      final w = el.widget;
      if (w is Offstage && w.offstage) return;
      if (w is TickerMode && !w.enabled) return;
      if (w.runtimeType.toString().contains(typeName)) {
        final ro = el.renderObject;
        if (ro is RenderBox && ro.hasSize && ro.attached && !ro.size.isEmpty) {
          final r = ro.localToGlobal(Offset.zero) & ro.size;
          if (r.center.dx >= 0 &&
              r.center.dx <= vp.width &&
              r.center.dy >= vp.height * minYr &&
              r.center.dy <= vp.height * maxYr) {
            hits.add(r);
          }
        }
      }
      el.visitChildren(visit);
    }

    root.visitChildren(visit);
    if (hits.isEmpty) return <String, Object?>{'found': false, 'count': 0};
    final chosen = hits[index.clamp(0, hits.length - 1)];
    return <String, Object?>{
      'found': true,
      'count': hits.length,
      'x': chosen.center.dx,
      'y': chosen.center.dy,
      'left': chosen.left,
      'top': chosen.top,
      'right': chosen.right,
      'bottom': chosen.bottom,
      'width': chosen.width,
      'height': chosen.height,
    };
  }

  Future<Map<String, Object?>> _enqueueStressDownloads(int count) async {
    final store = ref.read(illustStoreProvider);
    var work = store.get(900002);
    if (work == null || !work.hasEveryPageUrl) {
      work = await ref.read(illustDetailRepositoryProvider).fetch(900002);
      store.mergeAll([work], source: EntityMergeSource.detail);
    }
    final urls = <Uri>[];
    for (var i = 0; i < math.min(count, work.pageCount); i++) {
      final raw = work.originalUrlAt(i);
      if (raw != null && raw.isNotEmpty) {
        urls.add(Uri.parse(raw));
      }
    }
    if (urls.isEmpty) {
      return <String, Object?>{'ok': false, 'enqueued': 0};
    }
    final sub = await ref
        .read(illustDownloadCoordinatorProvider)
        .downloadAllPages(work: work, pageUrls: urls);
    return <String, Object?>{'ok': true, 'enqueued': sub.tasks.length};
  }

  /// Sends a single real touch pointer event directly through
  /// `_ParfaitBinding.handlePointerEvent` -> `TouchResampler` -> GestureArena.
  void _emitTouch(
    String kind,
    int pointer,
    Offset pos,
    Duration ts, {
    Offset delta = Offset.zero,
  }) {
    final binding = GestureBinding.instance;
    switch (kind) {
      case 'down':
        binding.handlePointerEvent(
          PointerDownEvent(
            timeStamp: ts,
            pointer: pointer,
            kind: PointerDeviceKind.touch,
            position: pos,
          ),
        );
      case 'move':
        binding.handlePointerEvent(
          PointerMoveEvent(
            timeStamp: ts,
            pointer: pointer,
            kind: PointerDeviceKind.touch,
            position: pos,
            delta: delta,
          ),
        );
      case 'up':
        binding.handlePointerEvent(
          PointerUpEvent(
            timeStamp: ts,
            pointer: pointer,
            kind: PointerDeviceKind.touch,
            position: pos,
          ),
        );
      case 'cancel':
        binding.handlePointerEvent(
          PointerCancelEvent(
            timeStamp: ts,
            pointer: pointer,
            kind: PointerDeviceKind.touch,
            position: pos,
          ),
        );
    }
  }

  Future<Duration> _waitNextFrame() {
    final c = Completer<Duration>();
    SchedulerBinding.instance.scheduleFrameCallback(c.complete);
    SchedulerBinding.instance.scheduleFrame();
    return c.future;
  }

  Future<void> _playStroke({
    required Offset start,
    required Offset end,
    required int durationMs,
    double arcPx = 0.0,
    double jitterPx = 0.0,
    int seed = 1,
    bool easeOut = false,
  }) async {
    final ptr = _nextPointerId++;
    final rng = math.Random(seed);
    final sw = Stopwatch()..start();
    if (_recording) _pendingInputStartUs = _sessionClock.elapsedMicroseconds;
    final baseTs = await _waitNextFrame();
    sw.reset();
    _emitTouch('down', ptr, start, baseTs);
    var prev = start;
    var lastTs = baseTs;
    while (true) {
      final ts = await _waitNextFrame();
      lastTs = ts;
      final elapsedMs = sw.elapsedMicroseconds / 1000.0;
      final u = (elapsedMs / math.max(1, durationMs)).clamp(0.0, 1.0);
      final t = easeOut ? (1 - math.pow(1 - u, 2)).toDouble() : u;
      final arc = math.sin(u * math.pi) * arcPx;
      final jx = jitterPx > 0 ? (rng.nextDouble() * 2 - 1) * jitterPx : 0.0;
      final jy = jitterPx > 0 ? (rng.nextDouble() * 2 - 1) * jitterPx : 0.0;
      final next = Offset(
        start.dx + (end.dx - start.dx) * t + arc + jx,
        start.dy + (end.dy - start.dy) * t + jy,
      );
      _emitTouch('move', ptr, next, ts, delta: next - prev);
      prev = next;
      if (u >= 1.0) break;
    }
    _emitTouch('up', ptr, prev, lastTs);
  }

  Future<Map<String, Object?>> _injectGesture(Map<String, Object?> args) async {
    final kind = args['kind']?.toString() ?? 'tap';
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    final dpr = view?.devicePixelRatio ?? 1.0;
    final vp = view == null ? const Size(411, 914) : view.physicalSize / dpr;

    double rx(String k, double def) =>
        ((args[k] as num?)?.toDouble() ?? def) * vp.width;
    double ry(String k, double def) =>
        ((args[k] as num?)?.toDouble() ?? def) * vp.height;

    switch (kind) {
      case 'tap':
        final x = (args['x'] as num?)?.toDouble() ?? rx('xr', 0.5);
        final y = (args['y'] as num?)?.toDouble() ?? ry('yr', 0.5);
        final ptr = _nextPointerId++;
        final baseTs = SchedulerBinding.instance.currentSystemFrameTimeStamp;
        if (_recording) {
          _pendingInputStartUs = _sessionClock.elapsedMicroseconds;
        }
        _emitTouch('down', ptr, Offset(x, y), baseTs);
        await Future<void>.delayed(const Duration(milliseconds: 52));
        _emitTouch(
          'up',
          ptr,
          Offset(x, y),
          baseTs + const Duration(milliseconds: 52),
        );
        return <String, Object?>{'ok': true};

      case 'slow_thumb_drag':
        // Realistic slow thumb tracking (1-4 px/frame + organic micro-jitter + subtle arc)
        final start = Offset(rx('x0r', 0.52), ry('y0r', 0.72));
        final end = Offset(rx('x1r', 0.46), ry('y1r', 0.30));
        await _playStroke(
          start: start,
          end: end,
          durationMs: (args['durationMs'] as num?)?.toInt() ?? 1100,
          arcPx: (args['arcPx'] as num?)?.toDouble() ?? 14.0,
          jitterPx: 0.9,
          seed: (args['seed'] as num?)?.toInt() ?? 11,
        );
        return <String, Object?>{'ok': true};

      case 'diagonal_fling':
        // Fast one-handed thumb arc fling (15-28 deg off vertical)
        final up = args['up'] != false;
        final start = Offset(
          rx('x0r', up ? 0.58 : 0.44),
          ry('y0r', up ? 0.78 : 0.28),
        );
        final end = Offset(
          rx('x1r', up ? 0.38 : 0.62),
          ry('y1r', up ? 0.22 : 0.78),
        );
        await _playStroke(
          start: start,
          end: end,
          durationMs: (args['durationMs'] as num?)?.toInt() ?? 160,
          arcPx: (args['arcPx'] as num?)?.toDouble() ?? 24.0,
          jitterPx: 0.6,
          seed: (args['seed'] as num?)?.toInt() ?? 23,
        );
        return <String, Object?>{'ok': true};

      case 'interrupt_fling_reversal':
        // High-speed fling caught mid-flight (200ms) and immediately flung opposite
        await _playStroke(
          start: Offset(rx('x0r', 0.55), ry('y0r', 0.80)),
          end: Offset(rx('x1r', 0.45), ry('y1r', 0.20)),
          durationMs: 140,
          arcPx: 18,
          seed: 31,
        );
        await Future<void>.delayed(
          Duration(
            milliseconds: (args['catchAfterMs'] as num?)?.toInt() ?? 190,
          ),
        );
        await _playStroke(
          start: Offset(rx('x0r', 0.48), ry('y0r', 0.32)),
          end: Offset(rx('x1r', 0.56), ry('y1r', 0.82)),
          durationMs: 150,
          arcPx: -16,
          seed: 37,
        );
        return <String, Object?>{'ok': true};

      case 'horizontal_swipe':
        final left = args['left'] != false;
        final abort = args['abort'] == true;
        final y = ry('yr', 0.5);
        final start = Offset(vp.width * (left ? 0.85 : 0.15), y);
        final mid = Offset(vp.width * (left ? 0.55 : 0.45), y + 18);
        final end = Offset(vp.width * (left ? 0.12 : 0.88), y + 14);
        if (!abort) {
          await _playStroke(
            start: start,
            end: end,
            durationMs: (args['durationMs'] as num?)?.toInt() ?? 220,
            arcPx: 0,
            jitterPx: 0.5,
            seed: 41,
          );
        } else {
          // Drag 30% across then rubber-band back and release (tests aborted swipe jank)
          final ptr = _nextPointerId++;
          final baseTs = SchedulerBinding.instance.currentSystemFrameTimeStamp;
          final sw = Stopwatch()..start();
          if (_recording) {
            _pendingInputStartUs = _sessionClock.elapsedMicroseconds;
          }
          _emitTouch('down', ptr, start, baseTs);
          var prev = start;
          for (var i = 1; i <= 16; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 8));
            final u = i / 16.0;
            final pos = Offset.lerp(start, mid, u)!;
            _emitTouch(
              'move',
              ptr,
              pos,
              baseTs + Duration(microseconds: sw.elapsedMicroseconds),
              delta: pos - prev,
            );
            prev = pos;
          }
          for (var i = 1; i <= 12; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 8));
            final u = i / 12.0;
            final pos = Offset.lerp(mid, start, u)!;
            _emitTouch(
              'move',
              ptr,
              pos,
              baseTs + Duration(microseconds: sw.elapsedMicroseconds),
              delta: pos - prev,
            );
            prev = pos;
          }
          _emitTouch(
            'up',
            ptr,
            prev,
            baseTs + Duration(microseconds: sw.elapsedMicroseconds),
          );
        }
        return <String, Object?>{'ok': true};

      case 'pinch_zoom':
        // Dual-finger spread to scale > 1.8x (triggers ImageViewerPage full-resolution decode upgrade)
        final p1 = _nextPointerId++;
        final p2 = _nextPointerId++;
        final center = Offset(vp.width * 0.5, vp.height * 0.5);
        final baseTs = SchedulerBinding.instance.currentSystemFrameTimeStamp;
        final sw = Stopwatch()..start();
        var prev1 = center + const Offset(-40, 0);
        var prev2 = center + const Offset(40, 0);
        if (_recording) {
          _pendingInputStartUs = _sessionClock.elapsedMicroseconds;
        }
        _emitTouch('down', p1, prev1, baseTs);
        _emitTouch('down', p2, prev2, baseTs);
        for (var i = 1; i <= 32; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 8));
          final span = 40.0 + (i / 32.0) * 140.0;
          final n1 = center + Offset(-span, -span * 0.25);
          final n2 = center + Offset(span, span * 0.25);
          final ts = baseTs + Duration(microseconds: sw.elapsedMicroseconds);
          _emitTouch('move', p1, n1, ts, delta: n1 - prev1);
          _emitTouch('move', p2, n2, ts, delta: n2 - prev2);
          prev1 = n1;
          prev2 = n2;
        }
        final endTs = baseTs + Duration(microseconds: sw.elapsedMicroseconds);
        _emitTouch('up', p1, prev1, endTs);
        _emitTouch('up', p2, prev2, endTs);
        return <String, Object?>{'ok': true};

      case 'long_press':
        final x = (args['x'] as num?)?.toDouble() ?? rx('xr', 0.5);
        final y = (args['y'] as num?)?.toDouble() ?? ry('yr', 0.5);
        final holdMs = (args['holdMs'] as num?)?.toInt() ?? 650;
        final ptr = _nextPointerId++;
        final baseTs = SchedulerBinding.instance.currentSystemFrameTimeStamp;
        if (_recording) {
          _pendingInputStartUs = _sessionClock.elapsedMicroseconds;
        }
        _emitTouch('down', ptr, Offset(x, y), baseTs);
        await Future<void>.delayed(Duration(milliseconds: holdMs));
        _emitTouch(
          'up',
          ptr,
          Offset(x, y),
          baseTs + Duration(milliseconds: holdMs),
        );
        return <String, Object?>{'ok': true};

      case 'drag_points':
        final rawPts = (args['points'] as List<dynamic>? ?? const <dynamic>[])
            .cast<Map<dynamic, dynamic>>();
        if (rawPts.length < 2) {
          return <String, Object?>{'ok': false, 'reason': 'need >= 2 points'};
        }
        final pts = <Offset>[
          for (final p in rawPts)
            Offset(
              (p['x'] as num?)?.toDouble() ??
                  ((p['xr'] as num?)?.toDouble() ?? 0.5) * vp.width,
              (p['y'] as num?)?.toDouble() ??
                  ((p['yr'] as num?)?.toDouble() ?? 0.5) * vp.height,
            ),
        ];
        final durationMs = (args['durationMs'] as num?)?.toInt() ?? 900;
        final holdStartMs = (args['holdStartMs'] as num?)?.toInt() ?? 0;
        final ptr = _nextPointerId++;
        if (_recording) {
          _pendingInputStartUs = _sessionClock.elapsedMicroseconds;
        }
        final baseTs = await _waitNextFrame();
        _emitTouch('down', ptr, pts.first, baseTs);
        if (holdStartMs > 0) {
          await Future<void>.delayed(Duration(milliseconds: holdStartMs));
        }
        final segments = pts.length - 1;
        final sw = Stopwatch()..start();
        var prev = pts.first;
        while (true) {
          final ts = await _waitNextFrame();
          final elapsedMs = sw.elapsedMicroseconds / 1000.0;
          final totalU = (elapsedMs / math.max(1, durationMs)).clamp(0.0, 1.0);
          final scaled = totalU * segments;
          final seg = scaled.floor().clamp(0, segments - 1);
          final segU = (scaled - seg).clamp(0.0, 1.0);
          final next = Offset.lerp(pts[seg], pts[seg + 1], segU)!;
          _emitTouch('move', ptr, next, ts, delta: next - prev);
          prev = next;
          if (totalU >= 1.0) break;
        }
        _emitTouch(
          'up',
          ptr,
          prev,
          SchedulerBinding.instance.currentSystemFrameTimeStamp,
        );
        return <String, Object?>{'ok': true};

      default:
        throw ArgumentError.value(kind, 'kind', 'unsupported gesture');
    }
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.maybeOf(context);
    if (mq == null) return widget.child;
    final override = _textScaleOverride;
    return MediaQuery(
      data: override == null
          ? mq
          : mq.copyWith(textScaler: TextScaler.linear(override)),
      child: widget.child,
    );
  }
}
