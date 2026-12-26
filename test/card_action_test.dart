import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:parfait/app/haptics/haptics_driver.dart';
import 'package:parfait/app/icons/ui_icons.dart';
import 'package:parfait/app/layout/window_layout_spec.dart';
import 'package:parfait/app/pixiv_image.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/card_actions/illust_card_actions.dart';
import 'package:parfait/app/widgets/card_actions/ios_card_context_menu.dart';
import 'package:parfait/app/widgets/feed/illust_card.dart';
import 'package:parfait/app/widgets/feed/muted_cover.dart';
import 'package:parfait/core/mute/mute_models.dart';
import 'package:parfait/core/mute/mute_store.dart';
import 'package:parfait/core/settings/preference_keys.dart';
import 'package:parfait/core/share/share_service.dart';
import 'package:parfait/core/watchlater/watch_later_database.dart';
import 'package:parfait/core/watchlater/watch_later_repository.dart';
import 'package:parfait/core/watchlater/watch_later_store.dart';
import 'package:parfait/features/settings/pages/muted_items_page.dart';

import 'helpers/card_world.dart';
import 'helpers/fake_account.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/localized_app.dart';
import 'helpers/prompt_host.dart';
import 'helpers/recording_haptics.dart';
import 'helpers/recording_share_service.dart';
import 'helpers/test_preferences.dart';
import 'helpers/view_size.dart';
import 'helpers/waits.dart';

/// Records the payloads the card sheet hands to the platform share
/// boundary — the system sheet itself is plugin territory.
Widget _cardApp(ProviderContainer container, Widget home) {
  return localizedApp(
    container: container,
    builder: promptHostBuilder,
    body: Center(child: SizedBox(width: 300, child: home)),
  );
}

Future<void> _openSheet(WidgetTester tester) async {
  await tester.longPress(find.byType(IllustCard));
  await tester.pumpAndSettle();
}

Future<void> _tapEntry(WidgetTester tester, String label) async {
  await tester.tap(find.widgetWithText(ParfaitRow, label));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('long-press opens the sheet with all registered actions', (
    tester,
  ) async {
    final (container, _, _) = await makeCardWorld();
    await tester.pumpWidget(
      _cardApp(container, IllustCard(entity: parseIllust(illustJson(7)))),
    );
    await _openSheet(tester);

    final actions = container.read(illustCardActionsProvider);
    // Bookmarking stays with the card's heart.
    expect(actions.map((a) => a.id), [
      'download',
      'watch-later',
      'mute-work',
      'mute-user',
      'share',
    ]);
    for (final label in ['下载', '稍后再看', '屏蔽此作品', '屏蔽作者', '分享']) {
      expect(
        find.widgetWithText(ParfaitRow, label),
        findsOneWidget,
        reason: 'sheet should offer "$label"',
      );
      expect(find.bySemanticsLabel(label), findsWidgets);
    }
    expect(find.widgetWithText(ParfaitRow, '收藏'), findsNothing);
  });

  testWidgets('unmuting from the card offers Undo', (tester) async {
    final (container, _, _) = await makeCardWorld();
    await container
        .read(muteStoreProvider.notifier)
        .muteWork(const MutedWork(illustId: 7));
    await tester.pumpWidget(
      _cardApp(container, IllustCard(entity: parseIllust(illustJson(7)))),
    );
    await _openSheet(tester);
    await _tapEntry(tester, '解除屏蔽此作品');
    expect(container.read(muteStoreProvider).isWorkMuted(7), isFalse);
    expect(find.text('已解除屏蔽'), findsOneWidget);

    await tester.tap(promptAction('撤销'));
    await tester.pumpAndSettle();
    expect(container.read(muteStoreProvider).isWorkMuted(7), isTrue);
  });

  testWidgets('watch-later action adds, then the sheet offers remove', (
    tester,
  ) async {
    final (container, _, repository) = await makeCardWorld();
    final entity = parseIllust(illustJson(9));
    await tester.pumpWidget(_cardApp(container, IllustCard(entity: entity)));
    await _openSheet(tester);
    await _tapEntry(tester, '稍后再看');
    await tester.pump();
    await tester.pump();

    expect(find.text('已加入稍后再看'), findsOneWidget);
    expect((await repository.list('100')).map((e) => e.entity.id), [9]);

    await _openSheet(tester);
    expect(find.widgetWithText(ParfaitRow, '从稍后再看移除'), findsOneWidget);
    await _tapEntry(tester, '从稍后再看移除');
    await tester.pump();
    await tester.pump();
    expect(await repository.list('100'), isEmpty);
  });

  testWidgets('watch-later removal offers undo restoring the entry', (
    tester,
  ) async {
    // Undo is the light-tick role.
    final haptics = recordHaptics();
    final (container, _, repository) = await makeCardWorld();
    final entity = parseIllust(illustJson(9));
    const originalAddedAt = 1726800000000;
    await repository.restoreAll('100', [
      WatchLaterEntry(addedAt: originalAddedAt, entity: entity),
    ]);
    await tester.pumpWidget(_cardApp(container, IllustCard(entity: entity)));
    await tester.pump();
    await _openSheet(tester);
    await _tapEntry(tester, '从稍后再看移除');
    await tester.pump();
    await tester.pump();

    // The removal snackbar carries the undo action.
    expect(find.text('已从稍后再看移除'), findsOneWidget);
    expect(find.text('撤销'), findsOneWidget);
    expect(await repository.list('100'), isEmpty);

    // Opening the sheet by long-press played longPress.
    expect(haptics.roles, [HapticRole.longPress]);
    await tester.tap(find.text('撤销'));
    expect(haptics.roles, [HapticRole.longPress, HapticRole.select]);
    await tester.pump();
    await tester.pump();
    final restored = await repository.list('100');
    expect(restored.map((e) => e.entity.id), [9]);
    // Undo pins the original timestamp — the row keeps its old position.
    expect(restored.single.addedAt, originalAddedAt);
  });

  // Gone under the open sheet too, as when a refresh lands: the action
  // ran on the dead card's context and threw before it saved.
  for (final underSheet in [false, true]) {
    testWidgets('a watch-later save that fails after its card is gone says so'
        '${underSheet ? ', gone under the open sheet' : ''}', (tester) async {
      final container = await signedInApiContainer(CardApiFixture().build());
      final shown = ValueNotifier(true);
      addTearDown(shown.dispose);
      await tester.pumpWidget(
        _cardApp(
          container,
          ValueListenableBuilder(
            valueListenable: shown,
            builder: (_, show, _) => show
                ? IllustCard(entity: parseIllust(illustJson(9)))
                : const SizedBox(),
          ),
        ),
      );
      // The save queues behind this transaction, which then drops its table.
      final db = await container.read(watchLaterDatabaseProvider).database;
      final gate = Completer<void>();
      final broken = db.transaction((txn) async {
        await gate.future;
        await txn.execute('DROP TABLE ${WatchLaterDatabase.table}');
      });
      await _openSheet(tester);
      shown.value = !underSheet;
      await tester.pump();
      await _tapEntry(tester, '稍后再看');
      shown.value = false;
      await tester.pumpAndSettle();
      gate.complete();
      await broken;
      await tester.pumpAndSettle();
      expect(find.textContaining('稍后再看保存失败'), findsOneWidget);
    });
  }

  testWidgets(
    'download action surfaces submission failure for an entity without '
    'original URLs',
    (tester) async {
      final (container, _, _) = await makeCardWorld();
      // Multi-page work without metaPages: originalUrlAt yields nothing,
      // so downloadAll throws FormatException — the adapter must catch
      // and report instead of propagating.
      final entity = parseIllust(illustJson(13, pageCount: 3));
      await tester.pumpWidget(_cardApp(container, IllustCard(entity: entity)));
      await _openSheet(tester);
      await _tapEntry(tester, '下载');
      expect(find.textContaining('下载失败'), findsOneWidget);
    },
  );

  testWidgets('share hands the formatted payload over; a clipboard fallback '
      'confirms the copy', (tester) async {
    final share = RecordingShareService();
    final (container, _, _) = await makeCardWorld(shareService: share);
    await tester.pumpWidget(
      _cardApp(container, IllustCard(entity: parseIllust(illustJson(15)))),
    );
    await _openSheet(tester);
    await _tapEntry(tester, '分享');

    expect(
      share.lastPayload?.text,
      'illust 15 | author #Pixiv https://www.pixiv.net/artworks/15',
    );
    expect(find.text('链接已复制'), findsNothing);

    share.outcome = ShareOutcome.copiedToClipboard;
    await _openSheet(tester);
    await _tapEntry(tester, '分享');

    expect(find.text('链接已复制'), findsOneWidget);
  });

  testWidgets('mute-work action toggles the local work mute', (tester) async {
    final (container, fixture, _) = await makeCardWorld();
    final entity = parseIllust(illustJson(31));
    await tester.pumpWidget(_cardApp(container, IllustCard(entity: entity)));
    await _openSheet(tester);
    await _tapEntry(tester, '屏蔽此作品');
    await tester.pump();
    await tester.pump();

    expect(
      container.read(muteStoreProvider.select((s) => s.isWorkMuted(31))),
      isTrue,
    );
    // The management list shows what was kept at mute time.
    final kept = container.read(muteStoreProvider).works[31]!;
    expect(kept.title, entity.title);
    expect(kept.thumbnailUrl, entity.imageUrls.squareMedium);
    // Work mute is local-only: no mute/edit request may leave the client.
    expect(
      fixture.posts.where((u) => u.path.endsWith('/v1/mute/edit')),
      isEmpty,
    );

    await _openSheet(tester);
    expect(find.widgetWithText(ParfaitRow, '解除屏蔽此作品'), findsOneWidget);
  });

  testWidgets('mute-author action persists locally without hitting mute/edit', (
    tester,
  ) async {
    final (container, fixture, _) = await makeCardWorld();
    final entity = parseIllust(illustJson(33));
    await tester.pumpWidget(_cardApp(container, IllustCard(entity: entity)));
    await _openSheet(tester);
    await _tapEntry(tester, '屏蔽作者');
    await tester.pump();
    await tester.pump();

    expect(
      fixture.posts.where((u) => u.path.endsWith('/v1/mute/edit')),
      isEmpty,
    );
    expect(
      container.read(
        muteStoreProvider.select((s) => s.isUserMuted(entity.user.id)),
      ),
      isTrue,
    );

    await _openSheet(tester);
    expect(find.widgetWithText(ParfaitRow, '解除屏蔽作者'), findsOneWidget);
  });

  testWidgets('muted card blurs the cover and tap reveals in place', (
    tester,
  ) async {
    final (container, _, _) = await makeCardWorld();
    final entity = parseIllust(illustJson(51));
    await container
        .read(muteStoreProvider.notifier)
        .muteWork(const MutedWork(illustId: 51));
    await tester.pumpWidget(_cardApp(container, IllustCard(entity: entity)));
    await tester.pump();

    expect(find.byType(MutedCover), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('已屏蔽.*illust 51')), findsOneWidget);
    expect(
      tester.state(find.byType(MutedCoverHost)),
      isNot(isA<TickerProvider>()),
    );

    await tester.tap(find.byType(MutedCover));
    await tester.pump();

    // Reveal swaps the cover for the normal card; the mute itself is
    // untouched (session-local presentation only).
    expect(find.byType(MutedCover), findsNothing);
    expect(
      container.read(muteStoreProvider.select((s) => s.isWorkMuted(51))),
      isTrue,
    );
    await tester.pump(const Duration(milliseconds: 50));
    final hostFade = find.descendant(
      of: find.byType(MutedCoverHost),
      matching: find.byType(DirectFadeTransition),
    );
    expect(hostFade, findsOneWidget);
    final transition = tester.widget<DirectFadeTransition>(hostFade);
    expect(transition.alwaysIncludeSemantics, isTrue);
    expect(transition.opacity.value, greaterThan(0));
    expect(transition.opacity.value, lessThan(1));
    final childBeforeSettle = tester.element(
      find.descendant(
        of: find.byType(MutedCoverHost),
        matching: find.byType(PixivImage),
      ),
    );
    await tester.pumpAndSettle();
    expect(hostFade, findsNothing);
    final childAfterSettle = tester.element(
      find.descendant(
        of: find.byType(MutedCoverHost),
        matching: find.byType(PixivImage),
      ),
    );
    expect(identical(childBeforeSettle, childAfterSettle), isTrue);
  });

  testWidgets('failed tag add keeps the input for a retry', (tester) async {
    final prefs = GatedPreferences(
      keys: {PreferenceKeys.mutesForAccount('100')},
    );
    installPreferencesForTest(prefs);
    final (container, _, _) = await makeCardWorld();
    await tester.pumpWidget(_cardApp(container, const MutedItemsPage()));
    await pumpUntil(
      tester,
      () => container.read(muteStoreProvider).serverMigrated,
      step: const Duration(milliseconds: 10),
      frames: 50,
    );
    await tester.pumpAndSettle();

    final failing = Completer<void>()..completeError(StateError('disk full'));
    unawaited(failing.future.catchError((Object _) {}));
    prefs.writeGate = failing.future;
    await tester.enterText(find.byType(TextField), 'tagFail');
    await tester.tap(find.byIcon(UiIcons.add));
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(
      field.controller!.text,
      'tagFail',
      reason: 'a rejected write keeps the draft so it can be retried',
    );
    expect(
      container.read(muteStoreProvider.select((s) => s.isTagMuted('tagFail'))),
      isFalse,
    );

    // The same draft succeeds once local storage recovers.
    prefs.writeGate = null;
    await tester.tap(find.byIcon(UiIcons.add));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    expect(
      container.read(muteStoreProvider.select((s) => s.isTagMuted('tagFail'))),
      isTrue,
    );
  });

  testWidgets(
    'ParfaitCardContextMenu groups mute actions, highlights on touch-slide, and runs after retract',
    (tester) async {
      setViewSize(tester, const Size(360, 780));
      final haptics = recordHaptics();
      final share = RecordingShareService();
      final (container, _, _) = await makeCardWorld(shareService: share);
      await tester.pumpWidget(
        WindowEnvironmentOverride(
          targetPlatform: TargetPlatform.iOS,
          child: _cardApp(
            container,
            IllustCard(entity: parseIllust(illustJson(42))),
          ),
        ),
      );
      await _openSheet(tester);
      expect(find.byType(ParfaitCardContextMenu), findsOneWidget);

      final colors = ParfaitTheme.colorsOf(
        tester.element(find.byType(ParfaitCardContextMenu)),
      );
      // Mute actions are grouped at the bottom and painted in danger color.
      final shareRect = tester.getRect(find.widgetWithText(ParfaitRow, '分享'));
      final muteRect = tester.getRect(find.widgetWithText(ParfaitRow, '屏蔽此作品'));
      expect(muteRect.top, greaterThan(shareRect.bottom));
      expect(
        tester.widget<Text>(find.text('屏蔽此作品')).style?.color,
        colors.danger,
      );

      // Touch-down highlights first row, slide highlights target with select haptic.
      final dlRow = find.widgetWithText(ParfaitRow, '下载');
      final shareRow = find.widgetWithText(ParfaitRow, '分享');
      final g = await tester.startGesture(
        tester.getCenter(dlRow),
        kind: PointerDeviceKind.touch,
      );
      await tester.pump();
      await g.moveTo(tester.getCenter(shareRow));
      await tester.pump();
      final shareBg = tester.widget<ColoredBox>(
        find.ancestor(of: shareRow, matching: find.byType(ColoredBox)).first,
      );
      expect(shareBg.color, colors.pressOverlay);
      expect(haptics.roles.where((r) => r == HapticRole.select).length, 1);
      expect(share.lastPayload, isNull);

      // Release starts retract; action runs strictly after dismiss finishes.
      await g.up();
      await tester.pump();
      expect(share.lastPayload, isNull);
      await tester.pumpAndSettle();
      expect(find.byType(ParfaitCardContextMenu), findsNothing);
      expect(share.lastPayload?.text, contains('artworks/42'));
    },
  );
}
