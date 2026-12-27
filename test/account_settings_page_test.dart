import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/motion/removal.dart';
import 'package:parfait/core/auth/account.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/features/settings/settings_page.dart';

import 'helpers/fake_account.dart';
import 'helpers/localized_app.dart';
import 'helpers/prompt_host.dart';
import 'helpers/settings_world.dart';
import 'helpers/test_preferences.dart';

import 'package:parfait/app/icons/app_icons.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/feed/feed_states.dart' show FeedEmpty;

void main() {
  for (final closed in [false, true]) {
    testWidgets(
      closed
          ? 'a removal that fails after its page closed is reported'
          : 'a removal that fails is reported and its row comes back',
      (tester) async {
        final navigator = GlobalKey<NavigatorState>();
        final preferences = GatedPreferences();
        installPreferencesForTest(preferences);
        await seedAccounts(const [
          Account(id: '1', userId: 1, name: 'first'),
          Account(id: '2', userId: 2, name: 'second'),
        ], currentId: '1');
        await seedSettings(baseTestSettings());
        await tester.pumpWidget(
          localizedApp(
            overrides: [
              credentialStoreProvider.overrideWithValue(FakeCredentialStore()),
            ],
            builder: promptHostBuilder,
            navigatorKey: navigator,
            home: const SizedBox(),
          ),
        );
        unawaited(
          navigator.currentState!.push(
            MaterialPageRoute<void>(builder: (_) => AccountSettingsPage()),
          ),
        );
        await tester.pumpAndSettle();
        final second = find.widgetWithText(ParfaitRow, 'second');
        await tester.tap(
          find.descendant(of: second, matching: find.byIcon(AppIcons.trash)),
        );
        await tester.pumpAndSettle();
        preferences.writeGate = Future<void>.error(StateError('disk full'))
          ..ignore();

        await tester.tap(find.widgetWithText(ParfaitButton, '移除账号'));
        await tester.pump();
        if (closed) {
          // The stack is replaced, without a transition, while the row
          // plays its exit.
          unawaited(
            navigator.currentState!.pushAndRemoveUntil(
              PageRouteBuilder<void>(
                pageBuilder: (_, _, _) => const SizedBox(),
                transitionDuration: Duration.zero,
              ),
              (_) => false,
            ),
          );
        }
        await tester.pumpAndSettle();

        expect(find.textContaining('设置保存失败'), findsOneWidget);
        if (closed) {
          expect(find.byType(AccountSettingsPage), findsNothing);
        } else {
          expect(
            tester
                .getSize(
                  find.ancestor(of: second, matching: find.byType(Removable)),
                )
                .height,
            greaterThan(0),
          );
        }
        preferences.writeGate = null;
        expect((await storedAccounts().load()).accounts, hasLength(2));
      },
    );
  }

  testWidgets('empty account list renders unified FeedEmpty with add action', (
    tester,
  ) async {
    await seedAccounts(const []);
    await seedSettings(baseTestSettings());
    await tester.pumpWidget(
      localizedApp(
        overrides: [
          credentialStoreProvider.overrideWithValue(FakeCredentialStore()),
        ],
        builder: promptHostBuilder,
        home: const AccountSettingsPage(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(FeedEmpty), findsOneWidget);
    expect(find.text('暂无账号'), findsOneWidget);
    expect(find.widgetWithText(ParfaitButton, '添加账号'), findsOneWidget);
  });
}
