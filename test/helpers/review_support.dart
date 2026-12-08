import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'package:parfait/app/app.dart';
import 'package:parfait/app/layout/input_modality.dart';
import 'package:parfait/app/layout/window_layout_spec.dart';
import 'package:parfait/app/scroll_behavior.dart';
import 'package:parfait/app/theme/system_colors.dart';
import 'package:parfait/app/ui/theme/material_host_adapter.dart';
import 'package:parfait/app/window/desktop_title_bar.dart';
import 'package:parfait/core/platform/android_intent_channel.dart';
import 'package:parfait/core/platform/intent_router.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/core/settings/settings_controller.dart';
import 'package:parfait/l10n/app_localizations.dart';
import 'package:parfait/l10n/app_localizations_delegates.dart';

import 'pixiv_router.dart';
import 'review_device.dart';
import 'review_world.dart';

export 'review_device.dart';
export 'review_fixtures.dart';
export 'review_world.dart';

const zhCN = Locale('zh', 'CN');

/// Runs one E2E/smoke scene and restores the virtual device afterwards.
Future<T> reviewScene<T>(
  WidgetTester tester,
  Future<T> Function() body, {
  bool semantics = true,
  VoidCallback? onDispose,
}) async {
  final handle = semantics ? tester.ensureSemantics() : null;
  try {
    return await body();
  } finally {
    handle?.dispose();
    await tester.pumpWidget(const SizedBox());
    onDispose?.call();
    await _drainIo(tester, maxTurns: 6);
    await tester.pump(const Duration(minutes: 2));
    await _drainIo(tester, maxTurns: 4);
    resetReviewDevice(tester);
  }
}

/// Boots the real app — `createPixivRouter` inside [AppChrome] over [world].
Future<GoRouter> pumpReviewApp(
  WidgetTester tester, {
  required ReviewWorld world,
  String location = '/recommended',
  Brightness brightness = Brightness.light,
  Locale locale = zhCN,
  double textScale = 1.0,
  ReviewDevice? device,
  List<String>? fontFamilyFallback,
}) async {
  final activeDevice = device ?? reviewDevice;
  applyReviewDevice(
    tester,
    locale: locale,
    textScale: textScale,
    brightness: brightness,
    device: activeDevice,
  );
  final effectivePlatform = activeDevice.targetPlatform;
  final effectiveCaps = activeDevice.platformCaps;
  await tester.runAsync(() async {
    final settings = world.container.read(settingsProvider.notifier);
    await world.container.read(settingsProvider.future);
    await settings.patch(
      (s) => s.copyWith(languageTag: locale.toLanguageTag()),
    );
  });
  VisibilityDetectorController.instance.updateInterval = Duration.zero;
  final router = pixivRouter(location);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: world.container,
      child: Consumer(
        builder: (context, ref, _) {
          final settings = ref.watch(settingsProvider).value;
          final follow = settings?.followSystemColors ?? false;
          final pureBlack = settings?.pureBlackDarkMode ?? false;
          final system = follow
              ? ref.watch(systemColorSchemesProvider).value
              : null;
          final theme = replicaTheme(
            brightness,
            systemAccent: brightness == Brightness.dark
                ? system?.dark.primary
                : system?.light.primary,
            pureBlack: pureBlack,
            fontFamilyFallback: fontFamilyFallback,
          ).copyWith(platform: effectivePlatform);
          return MaterialApp.router(
            theme: theme,
            darkTheme: theme,
            themeMode: brightness == Brightness.dark
                ? ThemeMode.dark
                : ThemeMode.light,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: locale,
            debugShowCheckedModeBanner: false,
            routerConfig: router,
            scrollBehavior: const FuncScrollBehavior(),
            builder: (context, child) => WindowEnvironmentOverride(
              displaySize: activeDevice.displaySize,
              targetPlatform: effectivePlatform,
              platformCaps: effectiveCaps,
              desktopMetrics: activeDevice.desktopMetrics,
              desktopActions: DesktopWindowActions.noop,
              child: InputModalityScope(
                initialModality:
                    activeDevice.inputModality ??
                    defaultInputModalityFor(effectivePlatform),
                child: AppChrome(
                  settings:
                      ref.watch(settingsProvider).value ??
                      AppSettings.defaults(),
                  router: router,
                  intentSource: const _NoIntents(),
                  child: child!,
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
  await tester.pump();
  return router;
}

Future<bool> settleReview(
  WidgetTester tester, {
  bool settle = true,
  Duration limit = const Duration(seconds: 10),
}) async {
  const frame = Duration(milliseconds: 100);
  await _drainIo(tester, maxTurns: 40);
  if (!settle) {
    await tester.pump(limit ~/ 4);
    return false;
  }
  final phase = tester.binding.semanticsEnabled
      ? EnginePhase.sendSemanticsUpdate
      : EnginePhase.flushSemantics;
  for (var waited = Duration.zero; waited < limit; waited += frame) {
    if (!tester.binding.hasScheduledFrame &&
        PaintingBinding.instance.imageCache.pendingImageCount == 0) {
      return true;
    }
    await _drainIo(tester, maxTurns: 3);
    await tester.pump(frame, phase);
  }
  return !tester.binding.hasScheduledFrame &&
      PaintingBinding.instance.imageCache.pendingImageCount == 0;
}

Future<void> revealForReview(WidgetTester tester, Finder target) async {
  ScrollableState? main;
  for (final state in tester.stateList<ScrollableState>(
    find.byType(Scrollable),
  )) {
    if (state.position.axis != Axis.vertical) continue;
    if (main == null ||
        state.position.maxScrollExtent > main.position.maxScrollExtent) {
      main = state;
    }
  }
  if (main == null) {
    if (target.evaluate().isEmpty) fail('no vertical scroll to reveal $target');
    await Scrollable.ensureVisible(tester.element(target.first));
    return;
  }
  final position = main.position;
  while (target.evaluate().isEmpty &&
      position.pixels < position.maxScrollExtent) {
    position.jumpTo(
      (position.pixels + position.viewportDimension / 2).clamp(
        0,
        position.maxScrollExtent,
      ),
    );
    await settleReview(tester, limit: const Duration(seconds: 1));
  }
  if (target.evaluate().isEmpty) fail('$target is not on the page');
  await Scrollable.ensureVisible(tester.element(target.first), alignment: 0.5);
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _drainIo(WidgetTester tester, {required int maxTurns}) async {
  var quiet = 0;
  for (var i = 0; i < maxTurns; i++) {
    final pendingImages = PaintingBinding.instance.imageCache.pendingImageCount;
    final delay = pendingImages > 0
        ? const Duration(milliseconds: 1)
        : Duration.zero;
    await tester.runAsync(() => Future<void>.delayed(delay));
    await tester.pump();
    final busy =
        tester.binding.hasScheduledFrame ||
        PaintingBinding.instance.imageCache.pendingImageCount > 0;
    if (busy) {
      quiet = 0;
    } else if (i >= 2 && ++quiet >= 2) {
      break;
    }
  }
}

class _NoIntents implements AndroidIntentSource {
  const _NoIntents();

  @override
  Future<AndroidIntentResult> readInitial() async =>
      const IgnoredAndroidIntent('e2e');

  @override
  Stream<AndroidIntentResult> get onNewIntent => const Stream.empty();
}
