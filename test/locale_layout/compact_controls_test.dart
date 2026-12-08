import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/layout/form_factor.dart';
import 'package:parfait/app/ui/chrome/parfait_tab_bar.dart';
import 'package:parfait/app/widgets/fit_label.dart';
import 'package:parfait/app/widgets/follow_switch_button.dart';
import 'package:parfait/app/widgets/func_bottom_nav.dart';
import 'package:parfait/app/widgets/shell_rail.dart';
import 'package:parfait/core/auth/account.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/auth/credential.dart';
import 'package:parfait/core/illust/ranking_repository.dart';
import 'package:parfait/core/novel/novel_repository.dart';
import 'package:parfait/core/search/search_models.dart';
import 'package:parfait/core/spotlight/spotlight_models.dart';
import 'package:parfait/core/user/follow_store.dart';
import 'package:parfait/features/ranking/ranking_date.dart';
import 'package:parfait/l10n/app_localizations.dart';
import 'package:parfait/l10n/lookup.dart';

import '../helpers/fake_account.dart';
import '../helpers/locale_layout.dart';

/// Every top tab row's real labels.
final _tabGroups = <String, List<String>>{
  'ranking': [for (final mode in RankingMode.values) mode.labelKey],
  'novel ranking': [for (final mode in NovelRankingMode.values) mode.labelKey],
  'new': ['newFollowing', 'newEveryone', 'newMyPixiv'],
  'search results': [for (final type in SearchResultType.values) type.labelKey],
  'search home': [
    for (final type in const [SearchResultType.illust, SearchResultType.novel])
      type.labelKey,
  ],
  'spotlight': [
    for (final category in SpotlightCategory.values) category.labelKey,
  ],
  'bookmark tags': ['restrictPublic', 'restrictPrivate'],
  'watchlist': ['watchlistManga', 'watchlistNovel'],
  'recommended': [
    'recommendedIllust',
    'recommendedManga',
    'recommendedNovel',
    'recommendedUser',
  ],
  // Five tabs: the common case. The work tabs carry no counts.
  'profile (mine)': [
    'profileBookmarked',
    'profileFollowing',
    'profileFans',
    'profileMyPixiv',
    'profileIllust',
  ],
  'profile (others)': [
    'profileIllust',
    'profileManga',
    'profileBookmarked',
    'profileFollowing',
    'profileAbout',
  ],
};

const _bottomBar = [
  'homeRecommended',
  'homeRanking',
  'newTitle',
  'searchTitle',
  'homeMe',
];

Future<void> _pumpControl(
  WidgetTester tester,
  Locale locale,
  Widget Function(String Function(String key) text) build, {
  ProviderContainer? container,
}) async {
  await tester.pumpWidget(
    localeLayoutApp(
      locale: locale,
      container: container,
      home: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Align(
              alignment: Alignment.topCenter,
              child: Builder(
                builder: (context) =>
                    build((key) => l10nLookupFor(locale, key)),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await settleLayout(tester);
}

Future<void> _pumpBottomBar(WidgetTester tester, Locale locale) async {
  await tester.pumpWidget(
    localeLayoutApp(
      locale: locale,
      home: Scaffold(
        bottomNavigationBar: FuncBottomNav(
          destinations: [
            for (final key in _bottomBar)
              FuncBottomNavDestination(
                icon: Icons.circle_outlined,
                label: l10nLookupFor(locale, key),
              ),
          ],
          selectedIndex: 0,
          onSelected: (_) {},
        ),
      ),
    ),
  );
  await settleLayout(tester);
}

void main() {
  for (final MapEntry(key: name, value: keys) in _tabGroups.entries) {
    localeLayoutMatrix('tab bar: $name', (tester, locale, profile) async {
      await _pumpControl(
        tester,
        locale,
        (text) => DefaultTabController(
          length: keys.length,
          child: ParfaitTabBar(labels: [for (final key in keys) text(key)]),
        ),
      );
      expectLocaleLayoutIntact(tester, locale: locale, profile: profile);
    });
  }

  localeLayoutMatrix('bottom bar', (tester, locale, profile) async {
    await _pumpBottomBar(tester, locale);
    expectLocaleLayoutIntact(tester, locale: locale, profile: profile);
  });

  testWidgets('a turned phone\'s bottom bar keeps every label whole', (
    tester,
  ) async {
    // The narrowest side-by-side bar at the largest label scale.
    tester.view
      ..physicalSize = const Size(600, 360)
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final locale in AppLocalizations.supportedLocales) {
      await _pumpBottomBar(tester, locale);
      expectLocaleLayoutIntact(
        tester,
        locale: locale,
        profile: LayoutProfile.regular,
      );
    }
  });

  testWidgets(
    'compact ShellRail keeps every label untruncated across locales',
    (tester) async {
      tester.view
        ..physicalSize = const Size(1180, 820)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final locale in AppLocalizations.supportedLocales) {
        await tester.pumpWidget(
          localeLayoutApp(
            locale: locale,
            home: Scaffold(
              body: Row(
                children: [
                  SizedBox(
                    width: ShellRail.width,
                    child: ShellRail(
                      destinations: [
                        for (final key in _bottomBar)
                          FuncBottomNavDestination(
                            icon: Icons.circle_outlined,
                            label: l10nLookupFor(locale, key),
                          ),
                      ],
                      selectedIndex: 0,
                      onSelected: (_) {},
                      form: FormFactor.touch,
                      expanded: false,
                      onToggle: () {},
                      onBookmarks: () {},
                      onDownloads: () {},
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await settleLayout(tester);
        expectLocaleLayoutIntact(
          tester,
          locale: locale,
          profile: LayoutProfile.regular,
        );
        for (final label in tester.widgetList<FitLabel>(
          find.byType(FitLabel),
        )) {
          expect(
            label.fit.truncates,
            isFalse,
            reason: '${locale.toLanguageTag()} ${label.text} truncated',
          );
        }
      }
    },
  );

  localeLayoutMatrix('ranking date bar', (tester, locale, profile) async {
    await _pumpControl(
      tester,
      locale,
      (text) =>
          RankingDateBar(date: DateTime(2025, 12, 28), onBackToLatest: () {}),
    );
    expectLocaleLayoutIntact(tester, locale: locale, profile: profile);
  });

  for (final followed in [false, true]) {
    localeLayoutMatrix(
      'follow button (${followed ? 'followed' : 'not followed'})',
      (tester, locale, profile) async {
        await seedAccounts([
          const Account(id: '100', userId: 100, name: 'me'),
        ], currentId: '100');
        final container = ProviderContainer.test(
          overrides: accountProviderOverrides(
            credentialStore: FakeCredentialStore(
              values: const {
                '100': Credential(accessToken: 'a', refreshToken: 'r'),
              },
            ),
          ),
        );
        await container.read(accountStoreProvider.future);
        if (followed) {
          final follows = container.read(followStoreProvider.notifier);
          follows.commit(follows.beginAdd(42)!);
        }
        // Standalone (detail author row, profile header) and in a list
        // tile's trailing slot capped at half the row (user lists).
        await _pumpControl(
          tester,
          locale,
          container: container,
          (text) => Column(
            children: [
              const FollowSwitchButton(userId: 42, userName: 'u'),
              ListTile(
                title: const Text('sample user'),
                trailing: LayoutBuilder(
                  builder: (context, constraints) => ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: constraints.maxWidth * 0.5,
                    ),
                    child: const FollowSwitchButton(
                      userId: 42,
                      userName: 'u',
                      compact: true,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
        expectLocaleLayoutIntact(tester, locale: locale, profile: profile);
      },
    );
  }
}
