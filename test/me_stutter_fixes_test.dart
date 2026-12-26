import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/app/navigation/func_page.dart';
import 'package:parfait/app/navigation/home_shell_metrics.dart';
import 'package:parfait/app/ui/glass/liquid_glass_surface.dart';
import 'package:parfait/app/ui/theme/glass_scope.dart';
import 'package:parfait/app/widgets/ambient_wash.dart';
import 'package:parfait/app/widgets/func_bottom_nav.dart';
import 'package:parfait/app/widgets/pixiv_image_surface.dart';
import 'package:parfait/core/history/history_models.dart';
import 'package:parfait/core/platform/app_root_pipeline_owner.dart';
import 'package:parfait/core/settings/theme_appearance_settings.dart';
import 'package:parfait/core/translation/translation_credentials.dart';
import 'package:parfait/features/settings/me_dashboard_page.dart';
import 'package:parfait/features/settings/me_recent_history.dart';

import 'helpers/app_root_binding.dart';
import 'helpers/connectivity_channels.dart';
import 'helpers/history_world.dart';
import 'helpers/localized_app.dart';

class _Img extends ImageProvider<Object> {
  const _Img(this.id, this.src);
  final int id;
  final ui.Image src;
  @override
  Future<Object> obtainKey(ImageConfiguration c) => SynchronousFuture(id);
  @override
  ImageStreamCompleter loadImage(Object k, ImageDecoderCallback d) =>
      OneFrameImageStreamCompleter(
        SynchronousFuture(ImageInfo(image: src.clone())),
      );
}

void main() {
  AppRootTestBinding();
  late ui.Image base;
  setUpAll(() async {
    final r = ui.PictureRecorder();
    Canvas(r).drawRect(const Rect.fromLTWH(0, 0, 4, 4), Paint());
    final p = r.endRecording();
    base = await p.toImage(4, 4);
    p.dispose();
  });
  tearDownAll(() => base.dispose());
  tearDown(() {
    OffscreenImageReleaseQueue.debugReset();
    PaintingBinding.instance.imageCache.clear();
  });

  testWidgets('OffscreenImageReleaseQueue staggers, pauses, and cancels', (
    t,
  ) async {
    final on = ValueNotifier(true);
    addTearDown(on.dispose);
    Widget tile(int i) => SizedBox.square(
      dimension: 12,
      child: PixivImageSurface(
        image: _Img(i, base),
        placeholderColor: const Color(0xFFEEEEEE),
        errorBuilder: (_, _) => const SizedBox.shrink(),
      ),
    );
    final row = Row(children: [for (var i = 0; i < 9; i++) tile(i)]);
    await t.pumpWidget(
      localizedApp(
        body: ValueListenableBuilder<bool>(
          valueListenable: on,
          builder: (_, v, c) => TickerMode(enabled: v, child: c!),
          child: row,
        ),
      ),
    );
    await t.pump();
    final hold = AppRootPipelineOwner.holdSemantics();
    on.value = false;
    await t.pump();
    expect(OffscreenImageReleaseQueue.debugPendingCount, 9);
    expect(OffscreenImageReleaseQueue.debugIsListeningMotion, isTrue);
    hold();
    await t.pump(kSemanticsPushInterval + const Duration(milliseconds: 1));
    expect(OffscreenImageReleaseQueue.debugPendingCount, 5);
    final h2 = AppRootPipelineOwner.holdSemantics();
    await t.pump();
    expect(OffscreenImageReleaseQueue.debugPendingCount, 5);
    on.value = true;
    await t.pump();
    expect(OffscreenImageReleaseQueue.debugPendingCount, 0);
    expect(OffscreenImageReleaseQueue.debugIsListeningMotion, isFalse);
    h2();
    await t.pump(kSemanticsPushInterval + const Duration(milliseconds: 1));
    await t.pump();
  });

  test(
    'SecureTranslationCredentialStore caches and invalidates presence',
    () async {
      const ch = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
      final bm =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final map = <String, String>{};
      var probes = 0;
      String? failKey;
      bm.setMockMethodCallHandler(ch, (c) async {
        final args = c.arguments as Map<Object?, Object?>;
        final k = args['key'] as String;
        if (c.method == 'containsKey') {
          probes++;
          return map.containsKey(k);
        }
        if (c.method == 'write' && k == failKey) {
          throw PlatformException(code: 'io');
        }
        if (c.method == 'write') map[k] = args['value'] as String;
        if (c.method == 'delete') map.remove(k);
        return null;
      });
      addTearDown(() => bm.setMockMethodCallHandler(ch, null));
      final s = SecureTranslationCredentialStore();
      const b = BaiduTranslationCredentials(appId: 'a', secret: 'b');
      expect(
        [await s.hasBaidu(), await s.hasBaidu(), probes],
        [false, false, 1],
      );
      await s.writeBaidu(b);
      expect([await s.hasBaidu(), probes], [true, 1]);
      failKey = 'replica.translation.v1.baidu.secret';
      await expectLater(
        s.writeBaidu(b),
        throwsA(isA<TranslationCredentialsStoreException>()),
      );
      failKey = null;
      expect([await s.hasBaidu(), probes], [true, 3]);
      await s.deleteAll();
      expect([await s.hasBaidu(), await s.hasLlm(), probes], [false, false, 3]);
    },
  );

  testWidgets('AmbientWash defers uncached resolution while motion is active', (
    t,
  ) async {
    final hold = AppRootPipelineOwner.holdSemantics();
    final box = SizedBox.square(
      dimension: 64,
      child: AmbientWash(image: _Img(99, base)),
    );
    await t.pumpWidget(localizedApp(body: box));
    await t.pump();
    final wash = find.descendant(
      of: find.byType(AmbientWash),
      matching: find.byType(CustomPaint),
    );
    final cache = PaintingBinding.instance.imageCache;
    expect([wash.evaluate().isEmpty, cache.pendingImageCount], [true, 0]);
    hold();
    await t.pump(kSemanticsPushInterval + const Duration(milliseconds: 1));
    expect(cache.pendingImageCount > 0 || wash.evaluate().isNotEmpty, isTrue);
  });

  testWidgets('Me push skips rebuilds, suppresses inert glass, and reorders', (
    t,
  ) async {
    answerConnectivityChannels();
    HistoryRecord rec(int id, int min) => HistoryRecord(
      accountId: '100',
      contentType: HistoryContentType.illust,
      contentId: id,
      lastViewedAt: DateTime(2026, 1, 1, 12).subtract(Duration(minutes: min)),
      snapshot: HistorySnapshot(title: 'w$id', authorName: 'a'),
    );
    final repo = (await t.runAsync(
      () => openHistoryRepository([rec(1, 1), rec(2, 2)]),
    ))!;
    final world = (await t.runAsync(() => makeHistoryWorld(repo)))!;
    final navKey = GlobalKey<NavigatorState>();
    final extent = ValueNotifier<double>(70);
    addTearDown(extent.dispose);
    final nav = Navigator(
      key: navKey,
      pages: const [
        FuncPage<void>(
          key: ValueKey('me'),
          child: BranchRootScaffold(branchIndex: 4, child: MeDashboardPage()),
        ),
      ],
      onDidRemovePage: (_) {},
    );
    final shell = HomeShellChrome(
      bottomBarExtent: 70,
      bottomBarVisibleExtent: extent,
      bottomBarVisibility: const AlwaysStoppedAnimation(1),
      onBranchRootScroll: (_) => false,
      child: nav,
    );
    await t.pumpWidget(
      localizedApp(
        container: world,
        home: GlassScope(
          mode: GlassMaterialMode.standard,
          child: LiquidGlassHost(child: shell),
        ),
      ),
    );
    final titles = find.descendant(
      of: find.byType(MeRecentHistory),
      matching: find.byWidgetPredicate(
        (w) => w is Semantics && (w.properties.label?.startsWith('w') ?? false),
      ),
    );
    List<int> order() => [
      for (final s in t.widgetList<Semantics>(titles))
        int.parse(s.properties.label!.substring(1)),
    ];
    await settleHistory(t, repo);
    expect(order(), [1, 2]);
    final rebuilt = <Widget>[];
    final prev = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (e, once) {
      rebuilt.add(e.widget);
      prev?.call(e, once);
    };
    try {
      unawaited(
        navKey.currentState!.push<void>(
          PageRouteBuilder<void>(
            transitionDuration: const Duration(milliseconds: 200),
            pageBuilder: (_, _, _) => const SizedBox.expand(),
          ),
        ),
      );
      await t.pump();
    } finally {
      debugOnRebuildDirtyWidget = prev;
    }
    expect(rebuilt.whereType<MeDashboardPage>(), isEmpty);
    expect(rebuilt.whereType<MeRecentHistory>(), isEmpty);
    await t.pumpAndSettle();
    final bar = t.element(find.byType(FuncBottomNav, skipOffstage: false));
    expect(LiquidGlassSuppressionScope.isSuppressedOf(bar), isTrue);
    expect(
      LiquidGlassSurface.resolveEffectiveMode(bar),
      GlassMaterialMode.none,
    );
    await t.runAsync(() => repo.upsert(rec(2, 0)));
    navKey.currentState!.pop();
    await t.pumpAndSettle();
    await settleHistory(t, repo);
    await t.pumpAndSettle();
    expect(order(), [2, 1]);
  });
}
