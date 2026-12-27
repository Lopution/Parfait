import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:parfait/app/layout/card_columns.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/entity_row.dart';
import 'package:parfait/app/widgets/novel_download_actions.dart';
import 'package:parfait/app/widgets/novel_entry.dart';
import 'package:parfait/core/download/download_manager.dart';
import 'package:parfait/core/download/download_providers.dart';
import 'package:parfait/core/download/download_sink.dart';
import 'package:parfait/core/download/download_task.dart';
import 'package:parfait/core/download/novel_txt_formatter.dart';
import 'package:parfait/core/mute/mute_models.dart';
import 'package:parfait/core/mute/mute_store.dart';
import 'package:parfait/core/novel/novel_entity.dart';
import 'package:parfait/core/platform/platform_caps.dart';
import 'package:parfait/core/platform/saf_tree.dart';
import 'package:parfait/core/settings/settings_controller.dart';
import 'package:parfait/core/user/user_entity.dart';

import 'helpers/card_world.dart';
import 'helpers/download_world.dart';
import 'helpers/localized_app.dart';
import 'helpers/prompt_host.dart';
import 'helpers/settings_world.dart';
import 'helpers/waits.dart';

NovelEntity _novel(
  int id, {
  List<NovelTag> tags = const [],
  int totalBookmarks = 0,
  int xRestrict = 0,
  int novelAiType = 0,
}) => NovelEntity(
  id: id,
  title: 'novel $id',
  caption: '',
  user: const UserEntity(id: 8, name: 'author', account: 'author'),
  tags: tags,
  textLength: 4321,
  contentVersion: 'v$id',
  paragraphs: const [],
  totalBookmarks: totalBookmarks,
  xRestrict: xRestrict,
  novelAiType: novelAiType,
);

Widget _host(Widget child, {MuteState mutes = const MuteState()}) =>
    localizedApp(
      overrides: [muteStoreProvider.overrideWith(() => SeededMuteStore(mutes))],
      body: child,
    );

void main() {
  testWidgets(
    'R-18, R-18G and AI marks appear in meta and semantics until muted',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          _host(
            NovelEntry.compact(
              entity: _novel(
                12,
                xRestrict: 1,
                novelAiType: 2,
                totalBookmarks: 99,
              ),
            ),
          ),
        );
        String visibleMeta() => tester
            .widgetList<Text>(
              find.descendant(
                of: find.byType(NovelEntry),
                matching: find.byType(Text),
              ),
            )
            .map(
              (t) => (t.data ?? '')
                  .replaceAll('\u2060', '')
                  .replaceAll('\u00A0', ' '),
            )
            .join('\n');
        expect(visibleMeta(), contains('R-18 · AI 生成'));
        expect(visibleMeta(), contains('99 次收藏'));
        expect(
          find.bySemanticsLabel(
            RegExp(r'novel 12, author, R-18, AI 生成, 99 次收藏'),
          ),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          _host(
            NovelEntry.compact(
              entity: _novel(
                13,
                xRestrict: 2,
                tags: [const NovelTag(name: 't1')],
              ),
            ),
            mutes: const MuteState(tags: {'t1'}),
          ),
        );
        expect(visibleMeta(), isNot(contains('R-18G')));
        await tester.tap(find.byType(NovelEntry));
        await tester.pump();
        expect(visibleMeta(), contains('R-18G'));
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'exportPixivNovelTxtAction offers folder picker on Android album and auto-retries on pick',
    (tester) async {
      await seedSettings(baseTestSettings());
      final payloads = NovelTxtPayloadStore();
      final sinks = MemorySinkFactory();
      final manager = DownloadManager(
        transport: FakeTransport(),
        sinkFactory: sinks,
        customExecutor:
            ({
              required request,
              required snapshot,
              required sink,
              required cancelToken,
              required checkOwner,
              required onProgress,
            }) => NovelTxtDownloadExecutor(payloads: payloads).execute(
              request: request,
              snapshot: snapshot,
              sink: sink,
              cancelToken: cancelToken,
              checkOwner: checkOwner,
              onProgress: onProgress,
            ),
      );

      final picker = FakeSafTreePicker([null, 'content://tree/novels']);
      final markup = NovelContentMapper.parse('正文内容', images: false);
      final novel = NovelEntity(
        id: 77,
        title: 'Story 77',
        caption: '',
        user: const UserEntity(id: 8, name: 'author', account: 'author'),
        tags: const [],
        textLength: 4,
        contentVersion: 'v1',
        contentAvailable: true,
        paragraphs: markup.paragraphs,
        markup: markup,
      );

      await tester.pumpWidget(
        localizedApp(
          overrides: [
            platformCapsProvider.overrideWithValue(
              const PlatformCaps(isAndroid: true),
            ),
            safTreePickerProvider.overrideWithValue(picker),
            novelTxtPayloadStoreProvider.overrideWithValue(payloads),
            downloadManagerProvider.overrideWithValue(manager),
          ],
          builder: promptHostBuilder,
          body: Consumer(
            builder: (context, ref, _) {
              ref.watch(settingsProvider);
              return Center(
                child: FilledButton(
                  onPressed: () =>
                      exportPixivNovelTxtAction(context, ref, novel),
                  child: const Text('export'),
                ),
              );
            },
          ),
        ),
      );
      await pumpUntil(
        tester,
        () =>
            ProviderScope.containerOf(tester.element(find.text('export')))
                .read(settingsProvider)
                .hasValue,
      );

      await tester.tap(find.text('export'));
      await pumpUntil(tester, () => find.text('选择文件夹').evaluate().isNotEmpty);
      expect(find.text('导出 TXT 需要先选择保存文件夹'), findsOneWidget);

      // Canceling the folder picker leaves settings unchanged and queues nothing.
      await tester.tap(promptAction('选择文件夹'));
      await tester.pump(const Duration(milliseconds: 100));
      expect((await storedSettings().load()).novelExportSafTreeUri, isNull);
      expect(manager.tasks, isEmpty);

      // Picking a folder persists the URI and immediately retries the export.
      await tester.tap(find.text('export'));
      await pumpUntil(tester, () => find.text('选择文件夹').evaluate().isNotEmpty);
      await tester.tap(promptAction('选择文件夹'));
      await pumpUntil(
        tester,
        () => find.text('已加入 TXT 下载队列').evaluate().isNotEmpty,
      );
      expect(
        (await storedSettings().load()).novelExportSafTreeUri,
        'content://tree/novels',
      );
      expect(manager.tasks.single.status, DownloadStatus.succeeded);
      await tester.pump(const Duration(seconds: 5));
      await manager.dispose();
    },
  );

  testWidgets('spread EntityRow uses group surface and Wrap metadata', (
    tester,
  ) async {
    final oled = ParfaitThemeData.resolve(
      brightness: Brightness.dark,
      pureBlack: true,
    );
    await tester.pumpWidget(
      _host(
        ParfaitTheme(
          data: oled,
          child: CardCellScope(
            columns: 2,
            child: SizedBox(
              width: 480,
              child: NovelEntry.regular(entity: _novel(20, totalBookmarks: 45)),
            ),
          ),
        ),
      ),
    );
    final row = find.byType(EntityRow);
    final decoration =
        tester
                .widget<DecoratedBox>(
                  find
                      .descendant(of: row, matching: find.byType(DecoratedBox))
                      .first,
                )
                .decoration
            as ShapeDecoration;
    expect(decoration.color, oled.colors.surfaces.group);
    expect(decoration.color, isNot(oled.colors.surfaces.pageGrouped));
    expect(
      find.descendant(of: row, matching: find.byType(Wrap)),
      findsOneWidget,
    );
  });
}
