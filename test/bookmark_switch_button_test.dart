import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:parfait/app/haptics/haptics_driver.dart';
import 'package:parfait/app/icons/app_icons.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/bookmark_switch_button.dart';
import 'package:parfait/app/widgets/settings/settings_control.dart';
import 'package:parfait/app/widgets/tag_chips.dart';
import 'package:parfait/core/auth/account.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/bookmark/bookmark_models.dart';
import 'package:parfait/core/bookmark/bookmark_store.dart';
import 'package:parfait/core/entity/illust_store.dart';
import 'package:parfait/core/settings/settings_controller.dart';

import 'helpers/api_responses.dart';
import 'helpers/bookmark_world.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/localized_app.dart';
import 'helpers/prompt_host.dart';
import 'helpers/recording_haptics.dart';

const _workKey = BookmarkKey(BookmarkEntityType.illust, 1);

const _prefillDetail = BookmarkDetail(
  isBookmarked: true,
  restrict: BookmarkRestrict.private,
  tags: [
    BookmarkTagFacet(name: 'procreate', isRegistered: true),
    BookmarkTagFacet(name: 'らくがき', isRegistered: false),
  ],
);

Future<(ProviderContainer, BookmarkApi)> _pump(
  WidgetTester tester, {
  Future<void> Function(ProviderContainer, BookmarkApi)? beforePump,
}) async {
  final repository = BookmarkApi();
  final container = await bookmarkWorld(
    repository,
    others: const [Account(id: '200', userId: 200, name: 'b')],
  );
  await beforePump?.call(container, repository);
  await tester.pumpWidget(
    localizedApp(
      container: container,
      builder: promptHostBuilder,
      body: const Center(
        child: BookmarkSwitchButton(illustId: 1, title: 'work 1'),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (container, repository);
}

SettingsControl _privateSwitch(WidgetTester tester) =>
    tester.widget<SettingsControl>(find.widgetWithText(SettingsControl, '私密'));

Future<void> _openSheet(WidgetTester tester, {bool settle = true}) async {
  await tester.longPress(find.byType(BookmarkSwitchButton));
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }
}

Future<void> _tapAndSettle(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _seedBookmarked(
  WidgetTester tester,
  ProviderContainer container,
  BookmarkApi repository, {
  BookmarkDetail detail = _prefillDetail,
}) async {
  repository.detail = detail;
  container
      .read(bookmarkStoreProvider.notifier)
      .observeRemote(_workKey, bookmarked: true, snapshotRevision: 0);
  await tester.pump();
}

void main() {
  testWidgets('unknown state shows outline heart; tap sends public add (R3)', (
    tester,
  ) async {
    final (container, repository) = await _pump(tester);

    expect(find.byIcon(AppIcons.heart), findsOneWidget);
    expect(find.bySemanticsLabel('收藏插画：work 1'), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel('收藏插画：work 1')),
      isSemantics(
        label: '收藏插画：work 1',
        isButton: true,
        hasToggledState: true,
        isToggled: false,
        hasTapAction: true,
      ),
    );

    final scaleBefore = tester.element(
      find.descendant(
        of: find.byType(BookmarkSwitchButton),
        matching: find.byType(ScaleTransition),
      ),
    );
    await tester.tap(find.byType(BookmarkSwitchButton));
    await tester.pump();

    expect(repository.adds, hasLength(1));
    expect(repository.adds.single.$1, 1);
    expect(repository.adds.single.$2, 'public');
    expect(container.read(bookmarkStoreProvider)[_workKey]!.bookmarked, isTrue);
    await tester.pump();
    expect(
      identical(
        scaleBefore,
        tester.element(
          find.descendant(
            of: find.byType(BookmarkSwitchButton),
            matching: find.byType(ScaleTransition),
          ),
        ),
      ),
      isTrue,
    );
    expect(find.byIcon(AppIcons.heartFilled), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel('收藏插画：work 1')),
      isSemantics(
        label: '收藏插画：work 1',
        isButton: true,
        hasToggledState: true,
        isToggled: true,
        hasTapAction: true,
      ),
    );
  });

  testWidgets('a failed add says why, also once its heart is gone', (
    tester,
  ) async {
    final (container, repository) = await _pump(tester);
    final gate = repository.addGate = Completer<void>();
    repository.addFailure = failing(400);

    await tester.tap(find.byType(BookmarkSwitchButton));
    await tester.pump();
    await tester.pumpWidget(
      localizedApp(
        container: container,
        builder: promptHostBuilder,
        body: const SizedBox(),
      ),
    );
    gate.complete();
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('收藏操作失败'), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets(
    'bookmarked long press opens the edit sheet prefilled from detail',
    (tester) async {
      final (container, repository) = await _pump(tester);
      await _seedBookmarked(tester, container, repository);
      await _openSheet(tester);

      expect(find.text('编辑收藏'), findsOneWidget);
      expect(find.text('procreate'), findsOneWidget);
      expect(find.text('らくがき'), findsOneWidget);

      await _tapAndSettle(tester, find.text('保存'));
      expect(repository.adds, hasLength(1));
      expect(repository.adds.single.$2, 'private');
      expect(repository.adds.single.$3, ['procreate', 'らくがき']);
    },
  );

  testWidgets('edit sheet locks the whole form while the detail prefills', (
    tester,
  ) async {
    final (container, repository) = await _pump(tester);
    repository.detailGate = Completer<void>();
    await _seedBookmarked(tester, container, repository);
    await _openSheet(tester, settle: false);

    // Detail still in flight: every editable control is inert.
    expect(find.byType(ParfaitSpinner), findsOneWidget);
    expect(_privateSwitch(tester).onChanged, isNull);
    await tester.tap(find.text('私密'));
    await tester.pump();
    expect(_privateSwitch(tester).value, isFalse);

    // Arriving detail populates the persisted state and resumes editing.
    repository.detailGate!.complete();
    await tester.pumpAndSettle();
    expect(_privateSwitch(tester).onChanged, isNotNull);
    expect(_privateSwitch(tester).value, isTrue);
    expect(find.text('procreate'), findsOneWidget);
    expect(find.text('らくがき'), findsOneWidget);

    await _tapAndSettle(tester, find.text('保存'));
    expect(repository.adds, hasLength(1));
    expect(repository.adds.single.$2, 'private');
    expect(repository.adds.single.$3, ['procreate', 'らくがき']);
  });

  testWidgets('dirty draft asks before closing via cancel button', (
    tester,
  ) async {
    final (_, repository) = await _pump(tester);
    await _openSheet(tester);

    // Clean draft: cancel closes directly.
    await _tapAndSettle(tester, find.text('取消'));
    expect(find.text('收藏插画'), findsNothing);

    // Dirty draft: cancel asks first.
    await _openSheet(tester);
    await _tapAndSettle(tester, find.text('私密'));
    await _tapAndSettle(tester, find.text('取消'));
    expect(find.text('放弃未保存的修改？'), findsOneWidget);
    expect(find.text('收藏插画'), findsOneWidget);
    expect(repository.adds, isEmpty);

    // Stay: dialog cancel keeps the sheet and its draft.
    await _tapAndSettle(tester, find.text('取消').last);
    expect(find.text('收藏插画'), findsOneWidget);
    expect(_privateSwitch(tester).value, isTrue);

    // Leave: discard confirms and pops the sheet.
    await _tapAndSettle(tester, find.text('取消'));
    await _tapAndSettle(tester, find.text('放弃修改'));
    expect(find.text('收藏插画'), findsNothing);
    expect(repository.adds, isEmpty);
  });

  testWidgets('a submit outlives its sheet but not its account', (
    tester,
  ) async {
    final haptics = recordHaptics();
    final (container, repository) = await _pump(tester);
    final accounts = container.read(accountStoreProvider.notifier);
    for (final switches in [
      <String>[],
      ['200'],
      ['200', '100'],
    ]) {
      await accounts.future;
      final gate = repository.addGate = Completer<void>();
      await _openSheet(tester);
      await tester.tap(find.text('保存'));
      await tester.pump();
      expect(
        tester
            .widget<ParfaitButton>(find.widgetWithText(ParfaitButton, '保存'))
            .loading,
        isTrue,
      );
      for (final id in switches) {
        await accounts.switchAccount(id);
      }
      if (switches.isEmpty) {
        tester.state<NavigatorState>(find.byType(Navigator)).pop();
      } else {
        container
            .read(bookmarkStoreProvider.notifier)
            .observeRemote(_workKey, bookmarked: true);
      }
      final felt = haptics.roles.length;
      gate.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        haptics.roles.skip(felt),
        switches.isEmpty ? [HapticRole.success] : isEmpty,
        reason: 'switches: $switches',
      );
      if (switches.isNotEmpty) {
        tester.state<NavigatorState>(find.byType(Navigator)).pop();
        await tester.pumpAndSettle();
      }
      await accounts.switchAccount('100');
      await tester.pumpAndSettle();
    }
  });

  testWidgets('failed confirm keeps the sheet open and preserves the draft', (
    tester,
  ) async {
    final (_, repository) = await _pump(tester);
    repository.addFailure = failing(400);

    await _openSheet(tester);
    await _tapAndSettle(tester, find.text('私密'));
    await tester.enterText(find.byType(TextField), '新タグ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await _tapAndSettle(tester, find.text('保存'));

    expect(find.text('收藏插画'), findsOneWidget);
    expect(find.textContaining('收藏操作失败'), findsOneWidget);
    expect(repository.adds, hasLength(1));
    expect(_privateSwitch(tester).value, isTrue);
    expect(find.text('新タグ'), findsOneWidget);

    repository.addFailure = null;
    await _tapAndSettle(tester, find.text('保存'));
    expect(find.text('收藏插画'), findsNothing);
    expect(repository.adds, hasLength(2));
    for (final (_, restrict, tags) in repository.adds) {
      expect(restrict, 'private');
      expect(tags, ['新タグ']);
    }
  });

  testWidgets('residual tag input text merges into the submitted tags', (
    tester,
  ) async {
    final (_, repository) = await _pump(tester);
    await _openSheet(tester);

    await tester.enterText(find.byType(TextField), '途中タグ');
    await _tapAndSettle(tester, find.text('保存'));

    expect(find.text('收藏插画'), findsNothing);
    expect(repository.adds, hasLength(1));
    expect(repository.adds.single.$3, ['途中タグ']);
  });

  testWidgets('unsubmitted tag text triggers PopScope discard confirmation', (
    tester,
  ) async {
    await _pump(tester);
    await _openSheet(tester);

    await tester.enterText(find.byType(TextField), '未提交标签');
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('放弃未保存的修改？'), findsOneWidget);
    await _tapAndSettle(tester, find.text('取消').last);
    expect(find.text('收藏插画'), findsOneWidget);
  });

  testWidgets(
    'prefill failure keeps private switch locked so retry preserves tags',
    (tester) async {
      final (container, repository) = await _pump(tester);
      repository.detailFailure = failing(500);
      await _seedBookmarked(
        tester,
        container,
        repository,
        detail: const BookmarkDetail(
          isBookmarked: true,
          restrict: BookmarkRestrict.public,
          tags: [BookmarkTagFacet(name: 'keep-tag', isRegistered: true)],
        ),
      );

      await _openSheet(tester);
      expect(find.text('重试'), findsOneWidget);
      expect(_privateSwitch(tester).onChanged, isNull);

      repository.detailFailure = null;
      await _tapAndSettle(tester, find.text('重试'));
      expect(_privateSwitch(tester).onChanged, isNotNull);
      expect(find.text('keep-tag'), findsOneWidget);

      await _tapAndSettle(tester, find.text('私密'));
      await _tapAndSettle(tester, find.text('保存'));
      expect(repository.adds.single.$2, 'private');
      expect(repository.adds.single.$3, ['keep-tag']);
    },
  );

  testWidgets(
    'bookmark sheet offers work tags and seeds new bookmarks from defaults',
    (tester) async {
      final (_, repository) = await _pump(
        tester,
        beforePump: (container, _) async {
          await container.read(settingsProvider.future);
          await container
              .read(settingsProvider.notifier)
              .patch(
                (s) => s.copyWith(
                  defaultBookmarkRestrict: BookmarkRestrict.private,
                ),
              );
          container.read(illustStoreProvider).mergeAll([
            parseIllust({
              ...illustJson(1),
              'tags': [
                {'name': '風景', 'translated_name': 'scenery'},
                {'name': 'オリジナル', 'translated_name': 'original'},
              ],
            }),
          ]);
        },
      );

      await _openSheet(tester);
      expect(_privateSwitch(tester).value, isTrue);
      expect(find.text('作品标签'), findsOneWidget);
      expect(find.byType(TagChip), findsNWidgets(2));

      await _tapAndSettle(tester, find.byType(TagChip).first);
      await _tapAndSettle(tester, find.text('保存'));
      expect(repository.adds.single.$2, 'private');
      expect(repository.adds.single.$3, ['風景']);
    },
  );
}
