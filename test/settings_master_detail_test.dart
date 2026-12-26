import 'dart:async';

import 'package:parfait/app/ui/ui.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/layout/content_widths.dart';
import 'package:parfait/app/widgets/parfait_large_title_header.dart'
    show ParfaitLargeTitleHeader;
import 'package:parfait/app/widgets/master_detail_workspace.dart'
    show MasterDetailIndexScope;
import 'package:parfait/app/window/desktop_command_bar_scope.dart'
    show DesktopCommandBarScope;
import 'package:parfait/app/widgets/settings/settings_anchor.dart'
    show SettingsFocusScope;
import 'package:parfait/app/widgets/settings/settings_group.dart'
    show SettingsCard;
import 'package:parfait/core/auth/credential.dart';
import 'package:parfait/core/download/naming_rule.dart';
import 'package:parfait/core/network/compat/network_providers.dart';
import 'package:parfait/core/paging/feed_snapshot_store.dart';
import 'package:parfait/core/translation/translation_service.dart'
    show translationCredentialStoreProvider;
import 'package:parfait/core/user/user_entity.dart';
import 'package:parfait/core/watchlater/watch_later_repository.dart';
import 'package:parfait/core/watchlater/watch_later_store.dart';
import 'package:parfait/features/settings/network_probe_page.dart';
import 'package:parfait/features/settings/network_settings_page.dart';
import 'package:parfait/features/settings/settings_catalog.dart';
import 'package:parfait/features/settings/settings_page.dart';
import 'package:parfait/l10n/app_localizations_zh.dart';

import 'helpers/api_responses.dart';
import 'helpers/fake_account.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/localized_app.dart';
import 'helpers/memory_feed_snapshot_store.dart';
import 'helpers/pixiv_router.dart';
import 'helpers/prompt_host.dart';
import 'helpers/settings_world.dart';
import 'helpers/view_size.dart';

List<Override> _overrides() => [
  translationCredentialStoreProvider.overrideWithValue(FakeTranslationStore()),
  networkAccessPolicyProvider.overrideWithValue(stubNetworkPolicy()),
  ...accountProviderOverrides(
    credentialStore: FakeCredentialStore(
      values: const {'100': Credential(accessToken: 'a', refreshToken: 'r')},
    ),
  ),
];

Future<GoRouter> _pumpDesktopRouter(
  WidgetTester tester,
  String path, {
  Size size = const Size(1280, 800),
  ProviderContainer? container,
}) async {
  setViewSize(tester, size);
  final router = pixivRouter(path);
  await tester.pumpWidget(
    localizedRouterApp(
      router,
      container: container,
      overrides: container == null ? _overrides() : null,
      builder: promptHostBuilder,
    ),
  );
  await tester.pumpAndSettle();
  return router;
}

void main() {
  final zh = AppLocalizationsZh();

  testWidgets(
    'wide desktop uses master-detail with nested navigation; below 840dp stays single column',
    (tester) async {
      final router = await _pumpDesktopRouter(tester, settingsIndexPath);

      // Master-detail mounts the initial detail page without a redundant back button.
      // The wide index pane flattens groups (no SettingsCard).
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.byType(AccountSettingsPage), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(MasterDetailIndexScope),
          matching: find.byType(SettingsCard),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(AccountSettingsPage),
          matching: find.byType(ParfaitBackButton),
        ),
        findsNothing,
      );

      // Selecting Network swaps the detail pane without popping SettingsPage,
      // and the detail pane still renders SettingsCard containers.
      final networkRow = find.text(SettingsPageRef.network.title(zh));
      await tester.ensureVisible(networkRow);
      await tester.pump();
      await tester.tapAndSettle(networkRow);
      expect(find.byType(NetworkSettingsPage), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(NetworkSettingsPage),
          matching: find.byType(SettingsCard),
        ),
        findsWidgets,
      );
      expect(router.state.uri.path, settingsIndexPath);

      // Pushing a child inside the detail pane keeps SettingsPage mounted.
      final advancedLabel = SettingsPageRef.networkAdvanced.title(zh);
      await tester.scrollUntilVisible(
        find.text(advancedLabel),
        300,
        scrollable: find.descendant(
          of: find.byType(NetworkSettingsPage),
          matching: find.byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          ),
        ),
      );
      await tester.pump();
      await tester.tapText(advancedLabel);
      expect(find.byType(NetworkAdvancedSettingsPage), findsOneWidget);
      final nestedBack = find.descendant(
        of: find.byType(NetworkAdvancedSettingsPage),
        matching: find.byType(ParfaitBackButton),
      );
      expect(nestedBack, findsOneWidget);

      await tester.tapAndSettle(nestedBack);
      expect(find.byType(NetworkSettingsPage), findsOneWidget);
      expect(find.byType(SettingsPage), findsOneWidget);

      // Below 840dp content width falls back to the single-column index with SettingsCard.
      setViewSize(tester, const Size(800, 8000));
      await tester.pump();
      expect(find.byType(NetworkSettingsPage), findsNothing);
      expect(find.byType(MasterDetailIndexScope), findsNothing);
      expect(find.byType(SettingsCard), findsWidgets);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  Future<(ProviderContainer, PixivApi)> makeMeWorld() async {
    final api = PixivApi({
      ...backgroundRoutes,
      ...shellRoutes,
      '/v1/user/detail': answer(
        userDetailJson(
          const UserEntity(id: 100, name: 'tester', account: 'tester'),
        ),
      ),
      '/v1/user/bookmarks/illust': answer(pageJson('illusts', const [])),
      '/v1/user/bookmark-tags/illust': answer({
        'bookmark_tags': const <Map<String, Object?>>[],
        'next_url': null,
      }),
    });
    final container = await signedInApiContainer(
      api.client,
      overrides: [
        feedSnapshotStoreProvider.overrideWithValue(MemoryFeedSnapshotStore()),
      ],
    );
    return (container, api);
  }

  testWidgets(
    'offstage Me dashboard defers profile and bookmark requests until visible',
    (tester) async {
      final (container, api) = await makeMeWorld();
      final router = await _pumpDesktopRouter(
        tester,
        '/recommended',
        container: container,
      );

      for (final path in const [
        '/v1/user/detail',
        '/v1/user/bookmarks/illust',
        '/v1/user/bookmark-tags/illust',
      ]) {
        expect(api.sent(path), isEmpty);
      }

      router.go('/settings');
      await tester.pumpAndSettle();

      for (final path in const [
        '/v1/user/detail',
        '/v1/user/bookmarks/illust',
        '/v1/user/bookmark-tags/illust',
      ]) {
        expect(api.sent(path), hasLength(1));
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'wide settings prompts confirmDiscardDraft on category switch and outer pop for dirty root and child forms',
    (tester) async {
      await seedSettings(
        baseTestSettings().copyWith(
          namingRule: const NamingRule(
            preset: NamingPreset.custom,
            template: '{id}',
          ),
        ),
      );
      final router = await _pumpDesktopRouter(
        tester,
        '/recommended',
        size: const Size(1280, 1200),
      );
      unawaited(router.push('/settings/download'));
      await tester.pumpAndSettle();

      // Dirty the root DownloadSettingsPage custom template field.
      await tester.enterText(
        find.descendant(
          of: find.byType(DownloadSettingsPage),
          matching: find.byType(TextField),
        ),
        '{title}_{id}',
      );
      await tester.pumpAndSettle();

      // Category switch prompts; cancel keeps draft and page.
      await tester.tapText(SettingsPageRef.about.title(zh));
      expect(find.text('放弃未保存的修改？'), findsOneWidget);
      await tester.tapButton('取消');
      expect(find.byType(DownloadSettingsPage), findsOneWidget);

      // Outer pop also prompts; cancel stays, discard leaves SettingsPage.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('放弃未保存的修改？'), findsOneWidget);
      await tester.tapButton('取消');
      expect(find.byType(SettingsPage), findsOneWidget);

      // Confirm category switch transitions cleanly to About.
      await tester.tapText(SettingsPageRef.about.title(zh));
      await tester.tapButton('放弃修改');
      expect(find.byType(AboutSettingsPage), findsOneWidget);

      // Dirty nested child (DownloadDestinationPage) also guards rail switch.
      await tester.tapText(SettingsPageRef.download.title(zh));
      await tester.tapAndSettle(
        find.descendant(
          of: find.byType(DownloadSettingsPage),
          matching: find.text(SettingsPageRef.downloadDestination.title(zh)),
        ),
      );
      await tester.enterText(
        find.descendant(
          of: find.byType(DownloadDestinationPage),
          matching: find.byType(TextField),
        ),
        'MyAlbum',
      );
      await tester.pumpAndSettle();
      await tester.tapText(SettingsPageRef.about.title(zh));
      expect(find.text('放弃未保存的修改？'), findsOneWidget);
      await tester.tapButton('放弃修改');
      expect(find.byType(AboutSettingsPage), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'wide Me dashboard forwards back to exit WatchLater managing mode before popping Me',
    (tester) async {
      final (container, _) = await makeMeWorld();
      await container.read(watchLaterRepositoryProvider).restoreAll('100', [
        WatchLaterEntry(addedAt: 1000, entity: parseIllust(illustJson(77))),
      ]);
      final router = await _pumpDesktopRouter(
        tester,
        '/recommended',
        container: container,
      );
      router.go('/settings');
      await tester.pumpAndSettle();

      await tester.tapAndSettle(
        find.descendant(
          of: find.bySubtype<ListView>().first,
          matching: find.text(zh.watchLaterTitle),
        ),
      );
      await tester.tapButton(zh.manage);
      expect(find.byTooltip(zh.selectAll), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byTooltip(zh.selectAll), findsNothing);
      expect(router.state.uri.path, '/settings');

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/recommended');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'SettingsAdaptiveHost preserves unsaved leaf drafts across 840dp resize and guards dirty didUpdateWidget switches',
    (tester) async {
      await seedSettings(baseTestSettings());
      final router = await _pumpDesktopRouter(
        tester,
        '/settings/download/destination',
        size: const Size(700, 800),
      );
      expect(find.byType(MasterDetailIndexScope), findsNothing);
      final field = find.descendant(
        of: find.byType(DownloadDestinationPage),
        matching: find.byType(TextField),
      );
      await tester.enterText(field, 'DraftAlbum');
      await tester.pumpAndSettle();

      // Narrow -> wide keeps the leaf subtree alive and avoids double focus scopes.
      setViewSize(tester, const Size(1280, 800));
      await tester.pumpAndSettle();
      expect(find.byType(MasterDetailIndexScope), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, 'DraftAlbum');
      expect(
        find.ancestor(
          of: find.byType(DownloadDestinationPage),
          matching: find.byType(SettingsFocusScope),
        ),
        findsOneWidget,
      );

      // Wide -> narrow also keeps the unsaved draft intact.
      setViewSize(tester, const Size(700, 800));
      await tester.pumpAndSettle();
      expect(find.byType(MasterDetailIndexScope), findsNothing);
      expect(tester.widget<TextField>(field).controller!.text, 'DraftAlbum');

      // External location update on SettingsPage guards dirty drafts and re-syncs router on cancel.
      setViewSize(tester, const Size(1280, 800));
      router.go('/settings/all?section=downloadDestination');
      await tester.pumpAndSettle();
      await tester.enterText(field, 'RouterDraft');
      await tester.pumpAndSettle();

      router.go('/settings/all?section=about');
      await tester.pumpAndSettle();
      expect(find.text('放弃未保存的修改？'), findsOneWidget);
      await tester.tapButton('取消');
      expect(find.byType(DownloadDestinationPage), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, 'RouterDraft');
      expect(
        router.state.uri.toString(),
        '/settings/all?section=downloadDestination',
      );

      router.go('/settings/all?section=about');
      await tester.pumpAndSettle();
      await tester.tapButton('放弃修改');
      expect(find.byType(AboutSettingsPage), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    '600dp desktop settings header keeps trailing + action inside 600dp column and NetworkProbePage uses a single grouped card',
    (tester) async {
      final router = await _pumpDesktopRouter(tester, settingsIndexPath);

      final pageRect = tester.getRect(find.byType(AccountSettingsPage));
      final addRect = tester.getRect(find.byTooltip(zh.addAccount));
      expect(
        addRect.right,
        lessThanOrEqualTo(pageRect.left + ContentWidths.settings + 0.5),
      );
      expect(addRect.left, greaterThan(pageRect.left + 400));

      router.go('/settings/network/probe');
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(NetworkProbePage),
          matching: find.byType(SettingsCard),
        ),
        findsOneWidget,
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'ParfaitLargeTitleHeader hides in workspace scopes and holds height when preserveSpaceOnly',
    (tester) async {
      Widget wrap(Widget child) => localizedApp(
        home: Align(alignment: Alignment.topLeft, child: child),
      );
      const header = ParfaitLargeTitleHeader(title: Text('Settings'));
      await tester.pumpWidget(wrap(header));
      final naturalHeight = tester
          .getSize(find.byType(ParfaitLargeTitleHeader))
          .height;
      expect(naturalHeight, greaterThan(0));
      await tester.pumpWidget(
        wrap(
          const ParfaitLargeTitleHeader(
            title: Text('Settings'),
            preserveSpaceOnly: true,
          ),
        ),
      );
      expect(
        tester.getSize(find.byType(ParfaitLargeTitleHeader)).height,
        naturalHeight,
      );
      expect(
        tester
            .widget<DirectOpacity>(
              find.descendant(
                of: find.byType(ParfaitLargeTitleHeader),
                matching: find.byType(DirectOpacity),
              ),
            )
            .opacity,
        0.0,
      );
      for (final scoped in [
        const MasterDetailIndexScope(child: header),
        const EmbeddedHeaderScope(child: header),
        const DesktopCommandBarScope(active: true, child: header),
      ]) {
        await tester.pumpWidget(wrap(scoped));
        expect(
          tester.getSize(find.byType(ParfaitLargeTitleHeader)).height,
          0.0,
        );
      }
    },
  );
}
