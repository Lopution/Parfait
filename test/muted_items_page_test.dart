import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/motion/removal.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/settings/settings_group.dart';
import 'package:parfait/core/mute/mute_store.dart';
import 'package:parfait/core/settings/preference_keys.dart';
import 'package:parfait/features/settings/pages/muted_items_page.dart';

import 'helpers/api_responses.dart';
import 'helpers/fake_account.dart';
import 'helpers/localized_app.dart';
import 'helpers/prompt_host.dart';
import 'helpers/test_preferences.dart';
import 'helpers/waits.dart';

Future<(ProviderContainer, GatedPreferences)> _pump(
  WidgetTester tester, {
  List<Map<String, dynamic>> users = const [],
}) async {
  final prefs = GatedPreferences(keys: {PreferenceKeys.mutesForAccount('100')});
  installPreferencesForTest(prefs);
  final client = MockClient((request) async {
    if (request.method == 'GET' && request.url.path.endsWith('/v1/mute/list')) {
      return jsonResponse(muteListJson(tags: const ['bad-tag'], users: users));
    }
    fail('unexpected ${request.method} ${request.url}');
  });
  final container = await signedInApiContainer(client);
  await tester.pumpWidget(
    localizedApp(
      container: container,
      builder: promptHostBuilder,
      home: MutedItemsPage(),
    ),
  );
  // One-time /v1/mute/list migration seeds 'bad-tag' into local storage.
  await pumpUntil(
    tester,
    () => container.read(muteStoreProvider).serverMigrated,
    step: const Duration(milliseconds: 10),
    frames: 50,
  );
  expect(container.read(muteStoreProvider).tags, {'bad-tag'});
  await tester.pumpAndSettle();
  prefs.writes = 0;
  return (container, prefs);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  Finder row() =>
      find.ancestor(of: find.text('bad-tag'), matching: find.byType(Removable));
  final unmute = find.widgetWithText(ParfaitButton, '解除屏蔽');

  testWidgets('unmuting plays the row exit before persisting the removal', (
    tester,
  ) async {
    final (container, prefs) = await _pump(tester);
    expect(row(), findsOneWidget);

    await tester.tap(unmute);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(prefs.writes, 0, reason: 'the exit plays first');
    expect(find.text('bad-tag'), findsOneWidget);

    await _settle(tester);
    expect(prefs.writes, 1);
    expect(container.read(muteStoreProvider).tags, isEmpty);
    expect(find.text('bad-tag'), findsNothing);
  });

  testWidgets('an empty group says it is empty, off the cards', (tester) async {
    await _pump(tester);
    final hints = find.text('暂无屏蔽条目');
    // Muted users and muted works are both empty.
    expect(hints, findsNWidgets(2));
    expect(
      find.descendant(of: find.byType(SettingsCard), matching: hints),
      findsNothing,
    );
  });

  testWidgets('a failed unmute brings the row back with an error', (
    tester,
  ) async {
    final (container, prefs) = await _pump(tester);
    final failing = Completer<void>()..completeError(StateError('disk full'));
    unawaited(failing.future.catchError((Object _) {}));
    prefs.writeGate = failing.future;

    await tester.tap(unmute);
    await _settle(tester);
    await tester.pumpAndSettle();

    expect(prefs.writes, 1);
    expect(container.read(muteStoreProvider).tags, {'bad-tag'});
    final fade = tester.widget<DirectFadeTransition>(
      find
          .descendant(of: row(), matching: find.byType(DirectFadeTransition))
          .first,
    );
    expect(fade.opacity.value, 1);
    expect(shownPrompt, findsOneWidget);
  });

  testWidgets('a landed unmute offers Undo, which mutes the tag again', (
    tester,
  ) async {
    final (container, prefs) = await _pump(tester);

    await tester.tap(unmute);
    await _settle(tester);
    expect(find.text('已解除屏蔽'), findsOneWidget);
    // No confirmation step: the unmute already landed (D5).
    expect(find.byType(ParfaitDialog), findsNothing);
    expect(container.read(muteStoreProvider).tags, isEmpty);

    await tester.tap(promptAction('撤销'));
    await _settle(tester);
    expect(prefs.writes, 2);
    expect(container.read(muteStoreProvider).tags, {'bad-tag'});
    await tester.pumpAndSettle();
    expect(find.text('bad-tag'), findsOneWidget);
  });

  testWidgets(
    'empty and duplicate tag submits show inline feedback and focus',
    (tester) async {
      await _pump(tester);
      final addButton = find.byTooltip('添加');

      await tester.tap(addButton);
      await tester.pumpAndSettle();
      expect(find.text('请输入要屏蔽的标签'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isTrue,
      );

      await tester.enterText(find.byType(TextField), 'bad-tag');
      await tester.pump();
      await tester.tap(addButton);
      await tester.pumpAndSettle();
      expect(find.text('该标签已在屏蔽列表中'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isTrue,
      );
    },
  );
}
