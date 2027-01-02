import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/app/icons/ui_icons.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/core/updater/update_download.dart';
import 'package:parfait/core/updater/update_providers.dart';
import 'package:parfait/core/updater/update_service.dart';
import 'package:parfait/features/settings/settings_page.dart';

import 'helpers/prompt_host.dart';
import 'helpers/settings_world.dart';
import 'helpers/test_preferences.dart';
import 'helpers/updater_fakes.dart';
import 'helpers/localized_app.dart';

Finder _btn(String label) => find.widgetWithText(ParfaitButton, label);

UpdateCheckResult _availableCheck() => UpdateCheckResult(
  status: UpdateCheckStatus.available,
  release: fakeUpdateRelease(),
);

void main() {
  Future<void> pumpAbout(
    WidgetTester tester, {
    UpdateService? service,
    bool settle = true,
  }) async {
    final effectiveService =
        service ??
        UpdateService(
          manifestTransport: UnusedManifestTransport(),
          platform: FakeUpdatePlatform(
            capability: const UpdateCapability.fdroid(),
          ),
        );
    // Tall enough that the update block below the about rows is built.
    tester.view.physicalSize = const Size(800, 3000);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      localizedApp(
        overrides: [
          updateServiceProvider.overrideWith((ref) async => effectiveService),
        ],
        builder: promptHostBuilder,
        home: const AboutSettingsPage(),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump();
    }
  }

  testWidgets(
    'F-Droid About explains store updates without an updater button',
    (tester) async {
      await pumpAbout(tester);

      expect(find.text('此构建由 F-Droid 管理更新。'), findsOneWidget);
      expect(_btn('检查更新'), findsNothing);
    },
  );

  testWidgets('apply canceled reports cancellation, failed the generic text', (
    tester,
  ) async {
    for (final (result, shown, hidden) in [
      (
        const UpdateApplyResult(status: UpdateApplyStatus.canceled),
        '已取消更新安装',
        '更新检查或安装失败，请稍后重试',
      ),
      (
        const UpdateApplyResult(
          status: UpdateApplyStatus.failed,
          errorCode: 'install_failed',
        ),
        '更新检查或安装失败，请稍后重试',
        '已取消更新安装',
      ),
    ]) {
      // A fresh tree and provider scope per row.
      await tester.pumpWidget(const SizedBox());
      await pumpAbout(
        tester,
        service: _StubUpdateService(
          checkResult: _availableCheck(),
          applyResult: result,
        ),
      );

      await tester.tapButton('检查更新');
      await tester.tapButton('下载并安装');
      await tester.tapAndSettle(
        find.descendant(
          of: find.byType(ParfaitDialog),
          matching: _btn('下载并安装'),
        ),
      );

      expect(find.text(shown), findsOneWidget);
      expect(find.text(hidden), findsNothing);
    }
  });

  testWidgets(
    'in-flight update download keeps progress and cancel button across About re-entry',
    (tester) async {
      final service = _RememberedCheckUpdateService(
        _availableCheck(),
        _HangingUpdateDownloader(),
      );
      await pumpAbout(tester, service: service);
      await tester.tapButton('下载并安装');
      await tester.tap(
        find.descendant(
          of: find.byType(ParfaitDialog),
          matching: _btn('下载并安装'),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('正在下载并验证…'), findsOneWidget);
      expect(find.byType(ParfaitProgressBar), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await pumpAbout(tester, service: service, settle: false);
      expect(find.text('正在下载并验证…'), findsOneWidget);
      expect(find.byType(ParfaitProgressBar), findsOneWidget);
      expect(_btn('取消'), findsOneWidget);
      expect(_btn('下载并安装'), findsNothing);

      await tester.tapButton('取消');
      expect(find.text('已取消更新安装'), findsOneWidget);
      expect(_btn('下载并安装'), findsOneWidget);
    },
  );

  testWidgets(
    'GitHub About exposes update source dialog with one-tap latency probe',
    (tester) async {
      await pumpAbout(
        tester,
        service: _StubUpdateService(
          checkResult: const UpdateCheckResult(
            status: UpdateCheckStatus.noUpdate,
          ),
          probeResults: {
            UpdateMirror.directValue: const UpdateSourceProbeResult(
              source: UpdateMirror.directValue,
              reachable: false,
              errorCode: 'timeout',
            ),
            UpdateMirror.builtInPrefixes.first: UpdateSourceProbeResult(
              source: UpdateMirror.builtInPrefixes.first,
              reachable: true,
              latencyMs: 180,
              statusCode: 200,
            ),
          },
        ),
      );

      expect(find.text('更新源'), findsOneWidget);
      await tester.tapText('更新源');
      await tester.tapText('测速');

      expect(find.text('180 ms'), findsOneWidget);
      expect(find.text('不可达'), findsWidgets);
    },
  );

  testWidgets(
    'GitHub About omits empty idle subtitle, shows source chevron, and keeps re-check on release',
    (tester) async {
      await pumpAbout(
        tester,
        service: _StubUpdateService(checkResult: _availableCheck()),
      );

      expect(find.text(''), findsNothing);
      expect(find.byIcon(UiIcons.chevronRight), findsWidgets);

      await tester.tapButton('检查更新');
      expect(find.text('v9.9.9'), findsOneWidget);
      expect(_btn('下载并安装'), findsOneWidget);
      expect(find.byTooltip('检查更新'), findsOneWidget);
    },
  );

  testWidgets(
    'GitHub About stays overflow-free on ru/compact 320dp @ 1.3x across states',
    (tester) async {
      tester.view
        ..physicalSize = const Size(320, 640)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final service = _StubUpdateService(checkResult: _availableCheck());
      await tester.pumpWidget(
        localizedApp(
          locale: const Locale('ru'),
          overrides: [
            updateServiceProvider.overrideWith((ref) async => service),
          ],
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.3)),
            child: promptHostBuilder(context, child),
          ),
          home: const AboutSettingsPage(),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final checkBtn = find.widgetWithText(
        ParfaitButton,
        'Проверить обновления',
      );
      await tester.scrollUntilVisible(checkBtn, 200);
      await tester.ensureVisible(checkBtn);
      await tester.pumpAndSettle();
      await tester.tap(checkBtn);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byTooltip('Проверить обновления'), findsOneWidget);
    },
  );

  testWidgets(
    'AboutUpdateSourceDialog locks concurrent saves against double-pop and reveals custom error',
    (tester) async {
      final preferences = GatedPreferences(keys: settingsKeys);
      installPreferencesForTest(preferences);
      await seedSettings(baseTestSettings());
      await pumpAbout(
        tester,
        service: _StubUpdateService(
          checkResult: const UpdateCheckResult(
            status: UpdateCheckStatus.noUpdate,
          ),
        ),
      );

      await tester.tapText('更新源');
      await tester.tapText('自定义加速地址');
      await tester.enterText(find.byType(TextField), 'http://insecure.invalid');
      await tester.pump();
      await tester.tap(_btn('保存'));
      await tester.pumpAndSettle();
      expect(find.text('请输入有效的公开 HTTPS 地址（不含路径参数或本机地址）'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isTrue,
      );

      final saving = Completer<void>();
      preferences.writeGate = saving.future;
      final beforeWrites = preferences.writes;
      await tester.tap(find.text('直连 GitHub'));
      await tester.pump();
      // Second tap & back navigation while in flight must not double-write or pop.
      await tester.tap(find.text('直连 GitHub'));
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(preferences.writes, beforeWrites + 1);
      expect(find.byType(ParfaitDialog), findsOneWidget);
      final customSave = tester.widget<ParfaitButton>(_btn('保存'));
      expect(customSave.loading, isFalse);
      expect(customSave.onPressed, isNull);

      saving.complete();
      await tester.pumpAndSettle();
      expect(find.byType(ParfaitDialog), findsNothing);
      expect(find.byType(AboutSettingsPage), findsOneWidget);
    },
  );
}

/// Serves the staged check/apply results — the github-flavoured capability
/// keeps the update controls rendered while the service internals never run.
class _StubUpdateService extends UpdateService {
  _StubUpdateService({
    required this.checkResult,
    this.applyResult,
    this.probeResults = const {},
  }) : super(
         manifestTransport: UnusedManifestTransport(),
         platform: FakeUpdatePlatform(),
       );

  final UpdateCheckResult checkResult;
  final UpdateApplyResult? applyResult;
  final Map<String, UpdateSourceProbeResult> probeResults;

  @override
  Future<UpdateCapability> capability() async =>
      const UpdateCapability.github();

  @override
  Future<UpdateCheckResult> check({
    UpdateChannel channel = UpdateChannel.stable,
  }) async => checkResult;

  @override
  Future<UpdateApplyResult> apply(
    UpdateRelease release, {
    bool confirmed = false,
  }) async =>
      applyResult ??
      const UpdateApplyResult(status: UpdateApplyStatus.installStarted);

  @override
  Future<UpdateSourceProbeResult> probeSource(
    String source, {
    Duration timeout = const Duration(seconds: 6),
  }) async =>
      probeResults[source] ??
      UpdateSourceProbeResult(
        source: source,
        reachable: false,
        errorCode: 'network',
      );
}

UpdateRelease fakeUpdateRelease() =>
    UpdateRelease(manifest: const _FakeUpdateManifest(), rawManifest: const []);

class _FakeUpdateManifest implements UpdateManifestLike {
  const _FakeUpdateManifest();

  @override
  String get repository => 'Lopution/Parfait';
  @override
  String get tag => 'v9.9.9';
  @override
  UpdateChannel get channel => UpdateChannel.stable;
  @override
  UpdateVersionLike get version => const _FakeUpdateVersion('9.9.9');
  @override
  int get versionCode => 999;
  @override
  UpdateReleaseAsset get asset => UpdateReleaseAsset(
    url: Uri.parse('https://example.invalid/app.apk'),
    exactSize: 1,
    sha256: '',
    packageName: 'com.example.parfait',
    signingCertificateSha256: '',
  );
}

class _FakeUpdateVersion implements UpdateVersionLike {
  const _FakeUpdateVersion(this.text);

  final String text;

  @override
  bool get isPrerelease => false;

  @override
  int compareTo(UpdateVersionLike other) => 0;

  @override
  String toString() => text;
}

class _HangingUpdateDownloader implements UpdateApkDownloader {
  final _pending = Completer<UpdateApplyResult>();
  @override
  Future<UpdateApplyResult> recover(UpdateRelease release) async =>
      const UpdateApplyResult(
        status: UpdateApplyStatus.failed,
        errorCode: 'no_recoverable_update',
      );
  @override
  Future<UpdateApplyResult> download(UpdateRelease release) => _pending.future;
  @override
  Future<bool> cleanup(String path) async => true;
  @override
  Future<void> cancel() async {
    if (!_pending.isCompleted) {
      _pending.complete(
        const UpdateApplyResult(status: UpdateApplyStatus.canceled),
      );
    }
  }

  @override
  Future<void> pruneInstalled(int installedBaseVersionCode) async {}
}

class _RememberedCheckUpdateService extends UpdateService {
  _RememberedCheckUpdateService(this._remembered, UpdateApkDownloader d)
    : super(
        manifestTransport: UnusedManifestTransport(),
        platform: FakeUpdatePlatform(),
        downloader: d,
      );
  final UpdateCheckResult _remembered;
  @override
  UpdateCheckResult? get lastCheck => _remembered;
}
