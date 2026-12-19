import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cupertino_ui/cupertino_ui.dart';

import 'package:parfait/app/icons/app_icons.dart';
import 'package:parfait/app/ui/controls/parfait_button.dart';
import 'package:parfait/app/widgets/follow_switch_button.dart';
import 'package:parfait/core/user/follow_models.dart';
import 'package:parfait/core/auth/account.dart';
import 'package:parfait/core/user/follow_store.dart';

import 'helpers/api_responses.dart';
import 'helpers/fake_account.dart';
import 'helpers/prompt_host.dart';
import 'helpers/profile_world.dart';
import 'helpers/localized_app.dart';

Future<ProviderContainer> _world({required FollowApi follows}) =>
    signedInApiContainer(
      PixivApi(follows.routes).client,
      account: const Account(id: '100', userId: 100, name: 'me'),
    );

Future<void> _pump(
  WidgetTester tester,
  ProviderContainer container,
  Widget child,
) => tester.pumpWidget(
  localizedApp(
    container: container,
    locale: const Locale('zh', 'CN'),
    builder: promptHostBuilder,
    body: Center(child: child),
  ),
);

void main() {
  testWidgets('the button flips before the server answers and rolls back on '
      'failure', (tester) async {
    final follows = FollowApi();
    final container = await _world(follows: follows);
    await _pump(
      tester,
      container,
      const FollowSwitchButton(userId: 7, userName: 'u'),
    );
    final gate = follows.gate = Completer<void>();
    follows.failure = failing(400);

    await tester.tap(find.byType(FollowSwitchButton));
    await tester.pump();
    expect(find.text('已关注'), findsOneWidget);
    expect(find.byType(CupertinoActivityIndicator), findsNothing);
    expect(
      tester.getSize(find.byType(FollowSwitchButton)),
      const Size(116, 48),
    );

    gate.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text('关注'), findsOneWidget);
    expect(find.textContaining('关注操作失败'), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('the sheet offers direct actions for each follow state', (
    tester,
  ) async {
    final follows = FollowApi();
    final container = await _world(follows: follows);
    final shown = ValueNotifier(true);
    addTearDown(shown.dispose);
    await _pump(
      tester,
      container,
      ValueListenableBuilder(
        valueListenable: shown,
        builder: (_, show, _) => show
            ? const FollowSwitchButton(userId: 7, userName: 'u')
            : const SizedBox(),
      ),
    );
    Future<void> openSheet() async {
      await tester.longPress(find.byType(FollowSwitchButton));
      await tester.pumpAndSettle();
    }

    Finder action(String label) => find.ancestor(
      of: find.text(label),
      matching: find.byType(ParfaitButton),
    );
    FollowRestrict? restrict() =>
        container.read(followStoreProvider)[7]?.restrict;

    // Not followed: follow publicly (primary) or privately.
    await openSheet();
    final primaryButton = find.byWidgetPredicate(
      (widget) =>
          widget is ParfaitButton &&
          widget.variant == ParfaitButtonVariant.primary,
    );
    expect(primaryButton, findsOneWidget);
    expect(
      find.descendant(of: primaryButton, matching: find.text('公开关注')),
      findsOneWidget,
    );
    expect(action('私密关注'), findsOneWidget);
    expect(find.text('取消关注'), findsNothing);
    for (final button in [action('公开关注'), action('私密关注')]) {
      expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
    }
    await tester.tapAndSettle(action('私密关注'));
    expect(follows.requests, ['add:7:private']);
    expect(restrict(), FollowRestrict.private);

    // Followed privately: make public or unfollow.
    await openSheet();
    expect(action('改为私密关注'), findsNothing);
    expect(action('取消关注'), findsOneWidget);
    await tester.tapAndSettle(action('改为公开关注'));
    expect(follows.requests.last, 'add:7:public');
    expect(restrict(), FollowRestrict.public);

    // Followed publicly: make private or unfollow — with Undo.
    await openSheet();
    expect(action('改为公开关注'), findsNothing);
    expect(action('改为私密关注'), findsOneWidget);
    await tester.tapAndSettle(action('取消关注'));
    expect(follows.requests.last, 'delete:7');
    await tester.tapAndSettle(promptAction('撤销'));
    expect(follows.requests.last, 'add:7:public');
    expect(container.read(followStoreProvider)[7]?.followed, isTrue);

    // A refresh takes the button away under the open sheet: the pick
    // still goes out, and its failure still says why.
    await openSheet();
    shown.value = false;
    await tester.pump();
    follows.failure = failing(400);
    await tester.tapAndSettle(action('改为私密关注'));
    expect(follows.requests.last, 'add:7:private');
    expect(find.textContaining('关注操作失败'), findsOneWidget);
  });

  testWidgets('private follow shows followedPrivately with lock cue while '
      'public follow shows followed', (tester) async {
    final follows = FollowApi();
    final container = await _world(follows: follows);
    await _pump(
      tester,
      container,
      const FollowSwitchButton(userId: 7, userName: 'u'),
    );

    final semantics = tester.ensureSemantics();
    try {
      final store = container.read(followStoreProvider.notifier);
      store.observeRemote(7, followed: true, restrict: FollowRestrict.private);
      await tester.pumpAndSettle();
      expect(find.text('私密关注中'), findsOneWidget);
      expect(find.byIcon(AppIcons.lock), findsOneWidget);
      expect(
        tester.getSemantics(find.bySemanticsLabel('私密关注中')),
        isSemantics(
          label: '私密关注中',
          isButton: true,
          hasToggledState: true,
          isToggled: true,
          hasTapAction: true,
        ),
      );

      store.observeRemote(7, followed: true, restrict: FollowRestrict.public);
      await tester.pumpAndSettle();
      expect(find.text('已关注'), findsOneWidget);
      expect(find.text('私密关注中'), findsNothing);
      expect(find.byIcon(AppIcons.lock), findsNothing);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('private follow renders inside an unbounded Row without layout '
      'errors', (tester) async {
    final follows = FollowApi();
    final container = await _world(follows: follows);
    container
        .read(followStoreProvider.notifier)
        .observeRemote(7, followed: true, restrict: FollowRestrict.private);
    await _pump(
      tester,
      container,
      const Row(
        mainAxisSize: MainAxisSize.min,
        children: [FollowSwitchButton(userId: 7, userName: 'u')],
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('私密关注中'), findsOneWidget);
    expect(find.byIcon(AppIcons.lock), findsOneWidget);
  });
}
