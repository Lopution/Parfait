import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/app/icons/ui_icons.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/card_actions/illust_card_actions.dart';
import 'package:parfait/app/widgets/danger_filled_button.dart';
import 'package:parfait/app/widgets/settings/settings_action_tile.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/illust/recommended_feed_controller.dart';
import 'package:parfait/core/illust/recommended_repository.dart';
import 'package:parfait/core/image/image_worker_providers.dart';
import 'package:parfait/core/mute/mute_models.dart';
import 'package:parfait/core/mute/mute_store.dart';
import 'package:parfait/core/recommendation/recommendation_models.dart';
import 'package:parfait/core/recommendation/recommendation_providers.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/core/settings/settings_controller.dart';
import 'package:parfait/features/home/recommended/recommended_home_page.dart';
import 'package:parfait/features/illust/detail/illust_detail_menu.dart';
import 'package:parfait/features/settings/pages/recommendation_profile_page.dart';
import 'package:parfait/features/settings/settings_catalog.dart';

import 'helpers/api_responses.dart';
import 'helpers/card_world.dart';
import 'helpers/fake_account.dart';
import 'helpers/fake_settings.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/image_network.dart';
import 'helpers/localized_app.dart';
import 'helpers/prompt_host.dart';
import 'helpers/waits.dart';

Map<String, dynamic> _workJson(
  int id, {
  int authorId = 10,
  String tag = 'sky',
}) {
  final j = illustJson(id, totalBookmarks: 200, totalView: 1000);
  j['user'] = {
    'id': authorId,
    'name': 'Artist$authorId',
    'account': 'a$authorId',
    'profile_image_urls': {'medium': 'https://i.pximg.net/u$authorId.jpg'},
  };
  j['tags'] = [
    {'name': tag},
  ];
  return j;
}

void main() {
  testWidgets(
    'RecommendedHomePage omits duplicate top-bar recommendation button while Me/Settings mode switches feed',
    (tester) async {
      await seedSettings(AppSettings.defaults());
      final api = PixivApi({
        '/v1/illust/recommended': answer({
          'illusts': [for (var i = 1; i <= 6; i++) _workJson(i, authorId: i)],
          'next_url': null,
        }),
        '/v2/illust/follow': answer({'illusts': <Object>[], 'next_url': null}),
        '/v1/user/bookmarks/illust': answer({
          'illusts': <Object>[],
          'next_url': null,
        }),
        '/v1/novel/recommended': answer({
          'novels': <Object>[],
          'next_url': null,
        }),
      });
      final container = await signedInApiContainer(
        api.client,
        overrides: [
          imageWorkerProvider.overrideWithValue(stalledImageWorker()),
          muteStoreProvider.overrideWith(
            () => SeededMuteStore(const MuteState()),
          ),
        ],
      );
      await container.read(settingsProvider.future);

      await tester.pumpWidget(
        localizedApp(
          container: container,
          locale: const Locale('zh'),
          builder: promptHostBuilder,
          home: const RecommendedHomePage(),
        ),
      );
      await tester.pumpAndSettle();

      // Recommendation preferences live solely in Me -> Recommendation Profile.
      expect(find.byIcon(UiIcons.displaySettings), findsNothing);

      await container
          .read(settingsProvider.notifier)
          .patch(
            (s) =>
                s.copyWith(recommendationMode: RecommendationMode.personalized),
          );
      await tester.pumpAndSettle();

      expect(
        container.read(recommendationModeProvider),
        RecommendationMode.personalized,
      );
      expect(find.byIcon(UiIcons.displaySettings), findsNothing);

      await tester.tap(find.text('小说'));
      await tester.pumpAndSettle();
      expect(find.byIcon(UiIcons.displaySettings), findsNothing);
    },
  );

  testWidgets(
    'soft-dislike card & detail actions avoid activating unvisited tabs and support exact Undo',
    (tester) async {
      await seedSettings(
        AppSettings.defaults().copyWith(
          recommendationMode: RecommendationMode.personalized,
        ),
      );
      final api = PixivApi({
        '/v1/illust/recommended': answer({
          'illusts': [
            _workJson(101, authorId: 11),
            _workJson(102, authorId: 12),
          ],
          'next_url': null,
        }),
        '/v2/illust/follow': answer({'illusts': <Object>[], 'next_url': null}),
        '/v1/user/bookmarks/illust': answer({
          'illusts': <Object>[],
          'next_url': null,
        }),
      });
      final container = await signedInApiContainer(
        api.client,
        overrides: [
          muteStoreProvider.overrideWith(
            () => SeededMuteStore(const MuteState()),
          ),
        ],
      );
      await container.read(settingsProvider.future);

      // Actions provider includes notInterestedCardAction only in personalized mode.
      expect(
        container
            .read(illustCardActionsProvider)
            .any((a) => a.id == 'not-interested'),
        isTrue,
      );

      const illustKey = (type: RecommendedContentType.illust);
      const mangaKey = (type: RecommendedContentType.manga);
      final sub = container.listen(
        recommendedFeedProvider(illustKey),
        (_, _) {},
      );
      addTearDown(sub.close);
      final initial = await container.read(
        recommendedFeedProvider(illustKey).future,
      );
      expect(initial.ids, containsAll([101, 102]));
      expect(container.read(recommendedFeedProvider(mangaKey).exists), isFalse);

      final entity101 = parseIllust(
        _workJson(101, authorId: 11, tag: 'cyberpunk'),
      );
      final entity102 = parseIllust(
        _workJson(102, authorId: 12, tag: 'cyberpunk'),
      );

      late BuildContext capturedContext;
      await tester.pumpWidget(
        localizedApp(
          container: container,
          locale: const Locale('zh'),
          builder: promptHostBuilder,
          home: ParfaitScaffold(
            body: Consumer(
              builder: (context, ref, _) {
                capturedContext = context;
                return buildIllustDetailMoreMenu(
                  context: context,
                  ref: ref,
                  entity: entity102,
                  rendersContent: true,
                  includeShare: false,
                  includeInfoJump: false,
                  onSelectPages: () {},
                  onInfoJump: () {},
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Run card action on 101: removes 101 from illust feed without touching manga.
      await notInterestedCardAction.run(capturedContext, container, entity101);
      await tester.pumpAndSettle();

      expect(container.read(dislikedWorkIdsProvider), contains(101));
      expect(
        container.read(recommendedFeedProvider(illustKey)).requireValue.ids,
        [102],
      );
      expect(container.read(recommendedFeedProvider(mangaKey).exists), isFalse);
      expect(find.text('已减少同类推荐'), findsOneWidget);

      // Detail ⋮ menu on the sole remaining item 102 keeps 102 in feed (preserveLastFeedItem).
      await tester.tap(find.byIcon(UiIcons.more));
      await tester.pumpAndSettle();
      expect(find.text('不感兴趣'), findsOneWidget);
      await tester.tap(find.text('不感兴趣'));
      await tester.pumpAndSettle();
      expect(container.read(dislikedWorkIdsProvider), containsAll([101, 102]));
      expect(
        container.read(recommendedFeedProvider(illustKey)).requireValue.ids,
        [102],
      );

      // Undo the detail soft-dislike on 102 -> unmarks 102 while keeping 101 intact.
      await tester.tap(promptAction('撤销'));
      await tester.pumpAndSettle();
      expect(container.read(dislikedWorkIdsProvider), {101});
    },
  );

  testWidgets(
    'RecommendationProfilePage supports signed-out hint, tag/dislike removal with Undo, rebuild and confirmed clear',
    (tester) async {
      // Signed-out state disables maintenance actions and displays hint.
      final signedOutContainer = ProviderContainer.test(
        overrides: [
          accountStoreProvider.overrideWith(
            () => StubAccountStore(accounts: const []),
          ),
          muteStoreProvider.overrideWith(
            () => SeededMuteStore(const MuteState()),
          ),
        ],
      );
      await tester.pumpWidget(
        localizedApp(
          container: signedOutContainer,
          locale: const Locale('zh'),
          builder: promptHostBuilder,
          home: const RecommendationProfilePage(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('登录账号后即可查看和管理本地推荐偏好'), findsOneWidget);
      final rebuildTile = tester.widget<SettingsActionTile>(
        find.byWidgetPredicate(
          (w) =>
              w is SettingsActionTile &&
              w.setting == Setting.recommendationRebuildProfile,
        ),
      );
      expect(rebuildTile.enabled, isFalse);

      // Signed-in state with seeded signals & soft-dislike.
      final api = PixivApi(const {});
      final container = await signedInApiContainer(
        api.client,
        overrides: [
          muteStoreProvider.overrideWith(
            () => SeededMuteStore(const MuteState()),
          ),
        ],
      );
      final repo = container.read(recommendationRepositoryProvider);
      final now = DateTime.now().toUtc();
      // Seed 12 distinct tags and 8 distinct authors to verify Top-10 chip cap
      // and Top-6 author display cap.
      await repo.recordSignal(
        RecommendationSignal(
          accountId: testerAccount.id,
          contentType: RecommendationContentType.illust,
          workSubtype: WorkSubtype.illust,
          workId: 301,
          authorId: 44,
          authorName: 'Mika',
          signalKind: RecommendationSignalKind.bookmark,
          weight: 6.0,
          tags: const ['cyberpunk'],
          occurredAt: now,
        ),
      );
      for (var i = 1; i <= 11; i++) {
        await repo.recordSignal(
          RecommendationSignal(
            accountId: testerAccount.id,
            contentType: RecommendationContentType.illust,
            workSubtype: WorkSubtype.illust,
            workId: 310 + i,
            authorId: i <= 7 ? 50 + i : 50 + (i % 7),
            authorName: 'Artist$i',
            signalKind: RecommendationSignalKind.dwell,
            weight: 2.0 - i * 0.1,
            tags: ['tag_$i'],
            occurredAt: now.subtract(Duration(hours: i)),
          ),
        );
      }
      await repo.addSoftDislikeForWork(
        accountId: testerAccount.id,
        entity: parseIllust(_workJson(401, authorId: 88, tag: 'mecha')),
      );

      await tester.pumpWidget(
        localizedApp(
          container: container,
          locale: const Locale('zh'),
          builder: promptHostBuilder,
          home: const RecommendationProfilePage(),
        ),
      );
      await pumpUntil(
        tester,
        () => find.text('#cyberpunk').evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();

      // Compact Top-10 chip cloud & Top-6 artists cap.
      expect(find.byType(ParfaitChip), findsNWidgets(10));
      expect(find.text('#cyberpunk'), findsOneWidget);
      expect(find.text('#tag_11'), findsNothing);
      expect(find.text('Mika'), findsOneWidget);
      expect(find.text('Artist7'), findsNothing);

      // Remove preferred tag chip -> disappears, Undo brings it back.
      await tester.tap(find.byTooltip('移除：cyberpunk'));
      await tester.pumpAndSettle();
      expect(find.text('#cyberpunk'), findsNothing);
      await tester.tap(promptAction('撤销'));
      await tester.pumpAndSettle();
      expect(find.text('#cyberpunk'), findsOneWidget);

      // Rebuild from local history shows completion feedback.
      await tester.scrollUntilVisible(
        find.text('清空推荐数据'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('从本地记录重建画像'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('从本地记录重建画像'));
      await tester.pumpAndSettle();
      expect(find.text('推荐画像已重建'), findsOneWidget);

      // Clear data confirms via dialog and wipes signals + dislikes.
      await tester.ensureVisible(find.text('清空推荐数据'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清空推荐数据'));
      await tester.pumpAndSettle();
      expect(find.text('清空本地推荐数据？'), findsOneWidget);
      await tester.tap(find.widgetWithText(DangerFilledButton, '确定'));
      await tester.pumpAndSettle();
      expect(find.text('已清空本地推荐数据'), findsOneWidget);
      expect(
        await repo.loadRecentSignals(accountId: testerAccount.id),
        isEmpty,
      );
      expect(await repo.loadSoftDislikes(accountId: testerAccount.id), isEmpty);

      // Account-scoped guard: stale account calls cannot pollute active account.
      container
          .read(dislikedWorkIdsProvider.notifier)
          .markDisliked('other-account', 7777);
      expect(container.read(dislikedWorkIdsProvider), isNot(contains(7777)));
    },
  );

  testWidgets(
    'RecommendationProfilePage completes author removal cleanly if popped mid-exit',
    (tester) async {
      final api = PixivApi(const {});
      final container = await signedInApiContainer(
        api.client,
        overrides: [
          muteStoreProvider.overrideWith(
            () => SeededMuteStore(const MuteState()),
          ),
        ],
      );
      final repo = container.read(recommendationRepositoryProvider);
      await repo.recordSignal(
        RecommendationSignal(
          accountId: testerAccount.id,
          contentType: RecommendationContentType.illust,
          workSubtype: WorkSubtype.illust,
          workId: 501,
          authorId: 77,
          authorName: 'PopArtist',
          signalKind: RecommendationSignalKind.bookmark,
          weight: 6.0,
          tags: const ['pop_tag'],
          occurredAt: DateTime.now().toUtc(),
        ),
      );

      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        localizedApp(
          container: container,
          locale: const Locale('zh'),
          builder: promptHostBuilder,
          home: Navigator(
            key: navKey,
            onGenerateRoute: (_) => PageRouteBuilder<void>(
              pageBuilder: (_, _, _) =>
                  const ParfaitScaffold(body: Center(child: Text('root-page'))),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      navKey.currentState!.push<void>(
        PageRouteBuilder<void>(
          pageBuilder: (_, _, _) => const RecommendationProfilePage(),
        ),
      );
      await pumpUntil(
        tester,
        () => find.text('PopArtist').evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();

      // Tap remove on PopArtist, then pop immediately during playExit.
      await tester.tap(find.bySemanticsLabel('移除：PopArtist'));
      await tester.pump();
      navKey.currentState!.pop();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('root-page'), findsOneWidget);
      expect(find.text('已移除偏好画师'), findsOneWidget);
      expect(
        (await repo.loadSuppressions(
          accountId: testerAccount.id,
        )).map((s) => s.targetKey),
        contains('77'),
      );
    },
  );
}
