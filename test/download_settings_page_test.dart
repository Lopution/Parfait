import 'dart:async';

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/icons/app_icons.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/settings/settings_control.dart';
import 'package:parfait/core/download/download_destination.dart';
import 'package:parfait/core/download/naming_rule.dart';
import 'package:parfait/core/platform/platform_caps.dart';
import 'package:parfait/core/platform/saf_tree.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/features/settings/network_settings_page.dart';
import 'package:parfait/features/settings/pages/download_destination_page.dart';
import 'package:parfait/features/settings/pages/download_settings_page.dart';

import 'helpers/platform_channels.dart';
import 'helpers/prompt_host.dart';
import 'helpers/settings_world.dart';
import 'helpers/test_preferences.dart';
import 'helpers/localized_app.dart';
import 'helpers/view_size.dart';

Future<void> _pumpPage(
  WidgetTester tester,
  Widget page, {
  Size size = const Size(800, 1200),
  List<Override> overrides = const [],
}) async {
  setViewSize(tester, size);
  await tester.pumpWidget(
    localizedApp(overrides: overrides, builder: promptHostBuilder, home: page),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('on Android an album greys the caption switch out', (
    tester,
  ) async {
    for (final (destination, available) in const [
      (DownloadDestination.builtin, false),
      (DownloadDestination.safFolder('content://tree/x'), true),
    ]) {
      await seedSettings(
        baseTestSettings().copyWith(
          downloadCaption: true,
          downloadDestination: destination,
        ),
      );
      await _pumpPage(
        tester,
        const DownloadSettingsPage(),
        size: const Size(800, 4000),
        overrides: [
          platformCapsProvider.overrideWithValue(
            const PlatformCaps(isAndroid: true),
          ),
        ],
      );
      expect(
        tester.getSemantics(find.widgetWithText(SettingsControl, '同时导出作品简介')),
        isSemantics(
          hasEnabledState: true,
          isEnabled: available,
          hasToggledState: true,
          isToggled: available,
        ),
        reason: '$destination',
      );
      expect(
        find.text('相册不能存放文本文件；下载位置选「文件夹」时可用'),
        available ? findsNothing : findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a field edited during its save stays a draft', (tester) async {
    // (page, field index, first draft, edit typed while the write runs,
    // where the field is stored)
    for (final (page, field, draft, edit, stored)
        in <(Widget, int, String, String, String? Function(AppSettings))>[
          (
            const DownloadSettingsPage(),
            0,
            '{id}_a',
            '{id}_b',
            (settings) => settings.namingRule.template,
          ),
          (
            const DownloadDestinationPage(),
            0,
            'Album',
            'Album 2',
            (settings) => settings.downloadDestination.customAlbumName,
          ),
          (
            const NetworkAdvancedSettingsPage(),
            1,
            'a.example',
            'b.example',
            (settings) => settings.echFrontHost,
          ),
          (
            const NetworkSettingsPage(),
            0,
            'https://a.example',
            'https://b.x',
            (settings) => settings.customImageSource,
          ),
        ]) {
      final preferences = GatedPreferences(keys: settingsKeys);
      installPreferencesForTest(preferences);
      await seedSettings(
        baseTestSettings().copyWith(
          namingRule: const NamingRule(
            preset: NamingPreset.custom,
            template: '{id}',
          ),
        ),
      );
      await _pumpPage(tester, page, size: const Size(800, 4000));
      final input = find.byType(TextField).at(field);
      await tester.enterText(input, draft);
      await tester.pump();
      final saving = Completer<void>();
      preferences.writeGate = saving.future;
      final writes = preferences.writes;
      await tester.tap(find.widgetWithText(ParfaitButton, '保存').first);
      await tester.pump();
      final reason = '${page.runtimeType}';
      // The save is held: its write started and has not landed.
      expect(preferences.writes, greaterThan(writes), reason: reason);
      expect(
        stored(await storedSettings().load()),
        isNot(draft),
        reason: reason,
      );
      await tester.enterText(input, edit);
      saving.complete();
      await tester.pumpAndSettle();

      expect(stored(await storedSettings().load()), draft, reason: reason);
      expect(
        tester.widget<TextField>(input).controller!.text,
        edit,
        reason: reason,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('放弃未保存的修改？'), findsOneWidget, reason: reason);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets(
    'DownloadDestinationPage clears album to default, offers reset row, and exposes copy button & right-click menu',
    (tester) async {
      final clipboard = mockClipboard();
      await seedSettings(
        baseTestSettings().copyWith(
          downloadDestination: DownloadDestination.customAlbum('MyPixiv'),
        ),
      );
      await _pumpPage(tester, const DownloadDestinationPage());
      expect(find.text('恢复默认'), findsOneWidget);

      // Clearing the custom album field enables Save and restores builtin default.
      await tester.enterText(find.byType(TextField), '');
      await tester.pump();
      await tester.tap(find.widgetWithText(ParfaitButton, '保存'));
      await tester.pumpAndSettle();
      expect(
        (await storedSettings().load()).downloadDestination,
        DownloadDestination.builtin,
      );
      expect(find.text('恢复默认'), findsNothing);

      // Custom SAF/folder path exposes visible copy button, right-click menu, and reset.
      await tester.pumpWidget(const SizedBox());
      await seedSettings(
        baseTestSettings().copyWith(
          downloadDestination: DownloadDestination.safFolder(
            r'C:\Users\demo\Pixiv',
          ),
        ),
      );
      await _pumpPage(tester, const DownloadDestinationPage());
      await tester.tap(find.byIcon(AppIcons.copy));
      await tester.pumpAndSettle();
      expect(clipboard.text(), r'C:\Users\demo\Pixiv');

      clipboard.setText(null);
      await tester.tap(
        find.text(r'C:\Users\demo\Pixiv').first,
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('复制'));
      await tester.pumpAndSettle();
      expect(clipboard.text(), r'C:\Users\demo\Pixiv');

      await tester.tap(find.text('恢复默认'));
      await tester.pumpAndSettle();
      expect(
        (await storedSettings().load()).downloadDestination,
        DownloadDestination.builtin,
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'DownloadSettingsPage persists subfolder mode, multi-page subfolder, and page-number padding',
    (tester) async {
      await seedSettings(
        baseTestSettings().copyWith(
          namingRule: const NamingRule(
            preset: NamingPreset.custom,
            template: '{id}_p{page1}.{ext}',
          ),
        ),
      );
      await _pumpPage(tester, const DownloadSettingsPage());

      expect(find.text('子文件夹归类'), findsOneWidget);
      expect(find.text('多图作品单独建文件夹'), findsOneWidget);
      expect(find.text('页码补零对齐'), findsOneWidget);
      expect(find.textContaining('123456_p1.jpg'), findsOneWidget);

      await tester.tap(find.text('页码补零对齐'));
      await tester.pumpAndSettle();
      expect((await storedSettings().load()).downloadPadPageNumbers, isTrue);
      expect(find.textContaining('123456_p01.jpg'), findsOneWidget);

      await tester.tap(find.text('多图作品单独建文件夹'));
      await tester.pumpAndSettle();
      expect(
        (await storedSettings().load()).downloadMultiPageSubfolder,
        isTrue,
      );

      await tester.tap(find.text('子文件夹归类'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('按作者与系列归类').last);
      await tester.pumpAndSettle();
      expect(
        (await storedSettings().load()).downloadSubfolderMode,
        DownloadSubfolderMode.byArtistAndSeries,
      );

      // Pressing Enter on an invalid naming template runs validation and focuses.
      await tester.enterText(find.byType(TextField), 'bad/template');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('模板包含不支持的变量或非法字符'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isTrue,
      );
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'NovelDestinationPage picks folder, copies path, restores default, and hides on iOS',
    (tester) async {
      final clipboard = mockClipboard();
      await seedSettings(baseTestSettings());
      await _pumpPage(tester, const DownloadSettingsPage());
      if (Theme.of(
            tester.element(find.byType(DownloadSettingsPage)),
          ).platform ==
          TargetPlatform.iOS) {
        expect(find.text('小说保存文件夹'), findsNothing);
        expect(find.text('小说'), findsNothing);
        return;
      }
      expect(find.text('图片与相册'), findsOneWidget);
      expect(find.text('小说'), findsOneWidget);
      expect(find.text('小说保存文件夹'), findsOneWidget);
      expect(find.text('未设置（导出 TXT 时选择）'), findsOneWidget);

      // On Android, picking a folder updates settings, exposes copy, and resets.
      await tester.pumpWidget(const SizedBox());
      final picker = FakeSafTreePicker(['content://tree/primary:Novels']);
      await _pumpPage(
        tester,
        const NovelDestinationPage(),
        overrides: [safTreePickerProvider.overrideWithValue(picker)],
      );
      await tester.tap(find.text('指定文件夹'));
      await tester.pumpAndSettle();
      expect(
        (await storedSettings().load()).novelExportSafTreeUri,
        'content://tree/primary:Novels',
      );
      await tester.tap(find.byIcon(AppIcons.copy));
      await tester.pumpAndSettle();
      expect(clipboard.text(), 'content://tree/primary:Novels');

      await tester.tap(find.text('恢复默认'));
      await tester.pumpAndSettle();
      expect((await storedSettings().load()).novelExportSafTreeUri, isNull);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  testWidgets(
    'DownloadDestinationPage preserves trailing spaces while typing',
    (tester) async {
      await seedSettings(
        baseTestSettings().copyWith(
          downloadDestination: DownloadDestination.customAlbum('My'),
        ),
      );
      await _pumpPage(tester, const DownloadDestinationPage());

      final field = find.byType(TextField);
      await tester.enterText(field, 'My ');
      await tester.pump();
      expect(tester.widget<TextField>(field).controller!.text, 'My ');

      await tester.enterText(field, 'My Album');
      await tester.pump();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(
        (await storedSettings().load()).downloadDestination.customAlbumName,
        'My Album',
      );
    },
  );

  testWidgets(
    'NetworkAdvancedSettingsPage shows inline DoH/ECH errors, focuses first invalid field, and guards dirty pop',
    (tester) async {
      await seedSettings(baseTestSettings());
      await _pumpPage(tester, const NetworkAdvancedSettingsPage());

      final dohField = find.byType(TextField).at(0);
      final echField = find.byType(TextField).at(1);
      await tester.enterText(dohField, 'http://not-https');
      await tester.enterText(echField, 'bad host !!');
      await tester.pump();
      await tester.tap(find.widgetWithText(ParfaitButton, '保存'));
      await tester.pumpAndSettle();

      expect(find.text('DoH 地址列表无效'), findsOneWidget);
      expect(find.text('前置主机名无效'), findsOneWidget);
      expect(tester.widget<TextField>(dohField).focusNode!.hasFocus, isTrue);

      // Fix DoH, leave ECH invalid: focus moves to ECH.
      await tester.enterText(dohField, 'https://1.1.1.1/dns-query');
      await tester.pump();
      await tester.tap(find.widgetWithText(ParfaitButton, '保存'));
      await tester.pumpAndSettle();

      expect(find.text('DoH 地址列表无效'), findsNothing);
      expect(find.text('前置主机名无效'), findsOneWidget);
      expect(tester.widget<TextField>(echField).focusNode!.hasFocus, isTrue);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('放弃未保存的修改？'), findsOneWidget);
    },
  );

  testWidgets(
    'DownloadDestinationPage reports invalid album inline and locks duplicate folder pickers',
    (tester) async {
      final picker = _CompleterSafTreePicker();
      await seedSettings(baseTestSettings());
      await _pumpPage(
        tester,
        const DownloadDestinationPage(),
        overrides: [safTreePickerProvider.overrideWithValue(picker)],
      );

      await tester.enterText(find.byType(TextField), '../bad/name');
      await tester.pump();
      await tester.tap(find.widgetWithText(ParfaitButton, '保存'));
      await tester.pumpAndSettle();

      expect(find.text('相册名称无效'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isTrue,
      );

      // Tapping the SAF folder picker twice while a pick is in flight opens it once.
      await tester.tap(find.text('文件夹（系统目录选择）'));
      await tester.pump();
      await tester.tap(find.text('文件夹（系统目录选择）'));
      await tester.pump();
      expect(picker.calls, 1);

      picker.pending.complete('content://tree/primary:Art');
      await tester.pumpAndSettle();
      expect(
        (await storedSettings().load()).downloadDestination,
        DownloadDestination.safFolder('content://tree/primary:Art'),
      );
    },
  );
}

class _CompleterSafTreePicker implements SafTreePicker {
  final Completer<String?> pending = Completer<String?>();
  var calls = 0;

  @override
  Future<String?> pickTree() {
    calls++;
    return pending.future;
  }
}
