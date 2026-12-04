import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/layout/input_modality.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/feed/illust_card.dart';
import 'package:parfait/app/widgets/selectable_tile.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/watchlater/watch_later_database.dart';
import 'package:parfait/core/watchlater/watch_later_repository.dart';
import 'package:parfait/core/watchlater/watch_later_store.dart';
import 'package:parfait/features/watchlater/watchlater_page.dart';

import 'helpers/card_world.dart';
import 'helpers/fake_account.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/prompt_host.dart';
import 'helpers/localized_app.dart';
import 'package:parfait/app/icons/ui_icons.dart';
import 'package:parfait/app/ui/ui.dart';

Widget _app(ProviderContainer container, {InputModality? inputModality}) {
  final page = inputModality == null
      ? const WatchLaterPage()
      : InputModalityScope(
          initialModality: inputModality,
          child: const WatchLaterPage(),
        );
  return localizedApp(
    container: container,
    builder: promptHostBuilder,
    home: page,
  );
}

/// Works 1–3, added in that order: the list shows 3, 2, 1.
Future<void> _seed(WatchLaterRepository repository) {
  return repository.restoreAll('100', [
    for (var id = 1; id <= 3; id++)
      WatchLaterEntry(addedAt: id * 1000, entity: parseIllust(illustJson(id))),
  ]);
}

Future<List<int>> _ids(WatchLaterRepository repository) async => [
  for (final entry in await repository.list('100')) entry.entity.id,
];

/// While managing, the tile takes the gestures; the card underneath is
/// absorbed.
Finder _tile(int id) => find.ancestor(
  of: find.text('illust $id'),
  matching: find.byType(SelectableTile),
);

Future<void> _settle(WidgetTester tester) => tester.pumpAndSettle();

void main() {
  late ProviderContainer container;
  late WatchLaterRepository repository;

  Future<void> pumpPage(
    WidgetTester tester, {
    InputModality? inputModality,
  }) async {
    final (world, _, memory) = await makeCardWorld();
    container = world;
    repository = memory;
    await _seed(repository);
    await tester.pumpWidget(_app(container, inputModality: inputModality));
    await _settle(tester);
  }

  Future<void> enterManaging(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(ParfaitButton, '管理'));
    await tester.pump();
  }

  testWidgets('several works are removed at once and undone in place', (
    tester,
  ) async {
    await pumpPage(tester);
    expect(await _ids(repository), [3, 2, 1]);

    await enterManaging(tester);
    await tester.tap(_tile(3).first);
    await tester.tap(_tile(1).first);
    await tester.pump();
    expect(find.text('2'), findsOneWidget);
    expect(
      tester.getSemantics(_tile(3).first),
      isSemantics(isSelected: true, hasSelectedState: true),
    );

    await tester.tap(find.byTooltip('从稍后再看移除'));
    await _settle(tester);
    expect(await _ids(repository), [2]);
    expect(find.byType(IllustCard), findsOneWidget);
    // Removing leaves selection mode; no confirmation came first.
    expect(find.widgetWithText(ParfaitButton, '管理'), findsOneWidget);
    expect(find.text('已从稍后再看移除'), findsOneWidget);

    await tester.tap(promptAction('撤销'));
    await _settle(tester);
    expect(await _ids(repository), [3, 2, 1]);
    expect(find.byType(IllustCard), findsNWidgets(3));
  });

  testWidgets('a page closed during the exit still removes the works', (
    tester,
  ) async {
    await pumpPage(tester);
    await enterManaging(tester);
    await tester.tap(_tile(3).first);
    await tester.pump();
    await tester.tap(find.byTooltip('从稍后再看移除'));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(await _ids(repository), [2, 1]);
  });

  testWidgets('a removal that fails brings the works back and says so', (
    tester,
  ) async {
    container = await signedInApiContainer(CardApiFixture().build());
    await _seed(container.read(watchLaterRepositoryProvider));
    await tester.pumpWidget(_app(container));
    await _settle(tester);
    final db = await container.read(watchLaterDatabaseProvider).database;
    await db.execute('DROP TABLE ${WatchLaterDatabase.table}');

    await enterManaging(tester);
    await tester.tap(_tile(3).first);
    await tester.pump();
    await tester.tap(find.byTooltip('从稍后再看移除'));
    await _settle(tester);
    expect(find.byType(IllustCard), findsNWidgets(3));
    expect(find.textContaining('稍后再看保存失败'), findsOneWidget);
  });

  testWidgets('select all, and the remove action needs a selection', (
    tester,
  ) async {
    await pumpPage(tester);
    await enterManaging(tester);

    final remove = find
        .ancestor(
          of: find.byIcon(UiIcons.removeCircle),
          matching: find.byType(ParfaitTappable),
        )
        .first;
    expect(tester.widget<ParfaitTappable>(remove).onTap, isNull);
    await tester.tap(find.byTooltip('全选'));
    await tester.pump();
    expect(find.text('3'), findsOneWidget);
    expect(tester.widget<ParfaitTappable>(remove).onTap, isNotNull);
  });

  testWidgets('long press opens the sheet, or selects while managing', (
    tester,
  ) async {
    await pumpPage(tester);
    await tester.longPress(_tile(2).first);
    await _settle(tester);
    expect(find.widgetWithText(ParfaitRow, '从稍后再看移除'), findsOneWidget);

    await tester.tapAt(const Offset(10, 10));
    await _settle(tester);
    await enterManaging(tester);
    await tester.longPress(_tile(2).first);
    await _settle(tester);
    expect(find.byType(ParfaitRow), findsNothing);
    expect(find.text('1'), findsOneWidget);
  });

  testWidgets(
    'pointer managing supports Shift+Click range selection and Ctrl+A select all',
    (tester) async {
      await pumpPage(tester, inputModality: InputModality.pointer);
      await tester.tap(
        find.widgetWithText(ParfaitButton, '管理'),
        kind: PointerDeviceKind.mouse,
      );
      await _settle(tester);

      await tester.tap(_tile(3).first, kind: PointerDeviceKind.mouse);
      await _settle(tester);
      expect(find.text('1'), findsOneWidget);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      try {
        await tester.tap(_tile(1).first, kind: PointerDeviceKind.mouse);
      } finally {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      }
      await _settle(tester);
      expect(find.text('3'), findsOneWidget);

      // Exit managing and re-enter with an empty selection, then test Ctrl+A.
      await tester.tap(
        find.byIcon(UiIcons.close),
        kind: PointerDeviceKind.mouse,
      );
      await _settle(tester);
      await tester.tap(
        find.widgetWithText(ParfaitButton, '管理'),
        kind: PointerDeviceKind.mouse,
      );
      await _settle(tester);
      expect(find.text('0'), findsOneWidget);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      try {
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      } finally {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      }
      await _settle(tester);
      expect(find.text('3'), findsOneWidget);

      // In managing mode, Tab focuses the tile itself (never the inner card)
      // and Enter/Space toggles selection without opening the work.
      await tester.tap(
        find.byIcon(UiIcons.close),
        kind: PointerDeviceKind.mouse,
      );
      await _settle(tester);
      await tester.tap(
        find.widgetWithText(ParfaitButton, '管理'),
        kind: PointerDeviceKind.mouse,
      );
      await _settle(tester);
      expect(find.text('0'), findsOneWidget);
      final exclude = tester.widget<ExcludeFocus>(
        find.descendant(
          of: _tile(3).first,
          matching: find.byType(ExcludeFocus),
        ),
      );
      expect(exclude.excluding, isTrue);
      final tileNode = Focus.of(
        tester.element(
          find
              .descendant(
                of: _tile(3).first,
                matching: find.byType(GestureDetector),
              )
              .first,
        ),
      );
      tileNode.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      expect(find.text('1'), findsOneWidget);
      expect(find.byType(WatchLaterPage), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await _settle(tester);
      expect(find.text('0'), findsOneWidget);
    },
  );

  testWidgets(
    'popping mid-exit keeps Undo on previous route and account switch never deletes the other account',
    (tester) async {
      final world = ProviderContainer.test(
        overrides: [
          accountStoreProvider.overrideWith(
            () => StubAccountStore(accounts: stubAccountPair),
          ),
        ],
      );
      await world.read(accountStoreProvider.future);
      repository = world.read(watchLaterRepositoryProvider);
      await _seed(repository);
      await repository.restoreAll('200', [
        WatchLaterEntry(addedAt: 5000, entity: parseIllust(illustJson(3))),
      ]);
      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        localizedApp(
          container: world,
          builder: promptHostBuilder,
          home: Navigator(
            key: navKey,
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('home')),
            ),
          ),
        ),
      );
      await _settle(tester);

      navKey.currentState!.push<void>(
        MaterialPageRoute<void>(builder: (_) => const WatchLaterPage()),
      );
      await _settle(tester);
      await enterManaging(tester);
      await tester.tap(_tile(3).first);
      await tester.pump();
      await tester.tap(find.byTooltip('从稍后再看移除'));
      await tester.pump();
      navKey.currentState!.pop();
      await _settle(tester);
      expect(await _ids(repository), [2, 1]);
      expect(find.text('已从稍后再看移除'), findsOneWidget);
      await tester.tap(promptAction('撤销'));
      await _settle(tester);
      expect(await _ids(repository), [3, 2, 1]);

      navKey.currentState!.push<void>(
        MaterialPageRoute<void>(builder: (_) => const WatchLaterPage()),
      );
      await _settle(tester);
      await enterManaging(tester);
      await tester.tap(_tile(3).first);
      await tester.pump();
      await tester.tap(find.byTooltip('从稍后再看移除'));
      await tester.pump();
      (world.read(accountStoreProvider.notifier) as StubAccountStore)
          .switchCurrentTo('200');
      await _settle(tester);
      expect(await _ids(repository), [2, 1]);
      expect([for (final e in await repository.list('200')) e.entity.id], [3]);
      expect(find.text('已从稍后再看移除'), findsNothing);
    },
  );

  testWidgets('externally removing the last watch-later item exits managing', (
    tester,
  ) async {
    await pumpPage(tester);
    await enterManaging(tester);
    expect(find.byTooltip('从稍后再看移除'), findsOneWidget);

    await container.read(watchLaterStoreProvider.notifier).removeAll(const [
      1,
      2,
      3,
    ]);
    await _settle(tester);
    expect(find.byTooltip('从稍后再看移除'), findsNothing);
    expect(find.text('稍后再看'), findsOneWidget);
  });
}
