import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:parfait/app/icons/app_icons.dart';
import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/app_choice_chip.dart';
import 'package:parfait/app/widgets/app_menu_button.dart';
import 'package:parfait/app/widgets/bookmark_switch_button.dart';
import 'package:parfait/app/widgets/filter_menu_button.dart';
import 'package:parfait/app/widgets/follow_switch_button.dart';
import 'package:parfait/app/widgets/func_bottom_nav.dart';
import 'package:parfait/app/widgets/func_bottom_nav_item.dart';
import 'package:parfait/app/widgets/settings/theme_custom_color_sheet.dart';
import 'package:parfait/app/widgets/watchlist_toggle.dart';
import 'package:parfait/core/mute/mute_models.dart';
import 'package:parfait/core/mute/mute_store.dart';
import 'package:parfait/core/recommendation/recommendation_database.dart';
import 'package:parfait/core/recommendation/recommendation_models.dart';
import 'package:parfait/core/recommendation/recommendation_providers.dart';
import 'package:parfait/core/settings/settings_controller.dart';
import 'package:parfait/core/settings/theme_appearance_settings.dart';
import 'package:parfait/core/sqlite/sqlite_database.dart';
import 'package:parfait/core/user/follow_models.dart';
import 'package:parfait/core/user/follow_store.dart';
import 'package:parfait/core/watchlist/watchlist_models.dart';
import 'package:parfait/features/illust/detail/widgets/detail_page_counter.dart';
import 'package:parfait/features/illust/detail/widgets/ugoira_speed_button.dart';
import 'package:parfait/features/search/search_bookmark_filter_section.dart';
import 'package:parfait/features/settings/pages/recommendation_profile_page.dart';
import 'package:parfait/l10n/context.dart';
import 'package:parfait/l10n/lookup.dart';

import '../helpers/api_responses.dart';
import '../helpers/bookmark_world.dart';
import '../helpers/card_world.dart';
import '../helpers/fake_account.dart';
import '../helpers/layer_contract.dart';
import '../helpers/locale_layout.dart';
import '../helpers/profile_world.dart';
import '../helpers/prompt_host.dart';
import '../helpers/waits.dart';
import '../helpers/watchlist_world.dart';

const _phoneViewport = Size(360, 780);
const _sheetViewport = Size(400, 800);
const _mediumViewport = Size(760, 900);

const _zh = Locale('zh', 'CN');
const _en = Locale('en');
const _ru = Locale('ru');

const _navKeys = [
  'homeRecommended',
  'homeRanking',
  'newTitle',
  'searchTitle',
  'homeMe',
];

void _setViewport(WidgetTester tester, Size size) {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Widget _stabilityFrame(Widget child) => Builder(
  builder: (context) => promptHostBuilder(
    context,
    Scaffold(
      body: SafeArea(
        child: Align(alignment: Alignment.topLeft, child: child),
      ),
    ),
  ),
);

Widget _siblingBox() =>
    const SizedBox(key: ValueKey('sibling'), width: 24, height: 24);

/// Real in-memory [RecommendationDatabase] with an optional gate that holds
/// the next DB operation open so tests can inspect genuine pending UI states.
class _GatedRecommendationDatabase extends RecommendationDatabase {
  Completer<void>? writeGate;

  @override
  Future<SqliteConnection> get database async {
    final gate = writeGate;
    if (gate != null) await gate.future;
    return super.database;
  }
}

void main() {
  void registerCase(
    String name, {
    required Size viewport,
    required List<Locale> locales,
    Locale prCoreLocale = _zh,
    double tolerance = 0.5,
    String? knownDefect,
    Future<void> Function(WidgetTester tester)? afterCheck,
    required Future<(Map<String, Finder>, Future<void> Function())> Function(
      WidgetTester tester,
      Locale locale,
    )
    setup,
  }) {
    for (final locale in locales) {
      final isPrCore = locale == prCoreLocale;
      testWidgets('$name [${locale.toLanguageTag()}]', (tester) async {
        _setViewport(tester, viewport);
        final (anchors, action) = await setup(tester, locale);
        await expectStableRects(
          tester,
          anchors: anchors,
          action: action,
          tolerance: tolerance,
          knownDefect: knownDefect,
        );
        if (afterCheck != null) await afterCheck(tester);
      }, tags: isPrCore ? null : const ['matrix']);
    }
  }

  // ── Strict passing anchors (locked permanently) ───────────────────────────

  registerCase(
    'strict: ParfaitButton.primary loading preserves button and sibling rects',
    viewport: _phoneViewport,
    locales: const [_zh, _en, _ru],
    setup: (tester, locale) async {
      final loading = ValueNotifier<bool>(false);
      addTearDown(loading.dispose);
      await tester.pumpWidget(
        localeLayoutApp(
          locale: locale,
          home: _stabilityFrame(
            ValueListenableBuilder<bool>(
              valueListenable: loading,
              builder: (_, isLoading, _) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ParfaitButton.primary(
                    key: const ValueKey('target'),
                    loading: isLoading,
                    onPressed: () {},
                    child: Text(l10nLookupFor(locale, 'confirm')),
                  ),
                  const SizedBox(width: 8),
                  _siblingBox(),
                ],
              ),
            ),
          ),
        ),
      );
      await settleLayout(tester);
      return (
        {
          'target': find.byKey(const ValueKey('target')),
          'sibling': find.byKey(const ValueKey('sibling')),
        },
        () async => loading.value = true,
      );
    },
  );

  registerCase(
    'strict: BookmarkSwitchButton tap preserves button and sibling rects',
    viewport: _phoneViewport,
    locales: const [_zh, _en, _ru],
    setup: (tester, locale) async {
      final container = await bookmarkWorld(BookmarkApi());
      await tester.pumpWidget(
        localeLayoutApp(
          locale: locale,
          container: container,
          home: _stabilityFrame(
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const BookmarkSwitchButton(illustId: 7, title: 'work'),
                const SizedBox(width: 8),
                _siblingBox(),
              ],
            ),
          ),
        ),
      );
      await settleLayout(tester);
      return (
        {
          'target': find.byType(BookmarkSwitchButton),
          'sibling': find.byKey(const ValueKey('sibling')),
        },
        () => tester.tap(find.byType(BookmarkSwitchButton)),
      );
    },
  );

  registerCase(
    'strict: PageCountPill tabular digits preserve pill and sibling rects',
    viewport: _phoneViewport,
    locales: const [_zh, _en, _ru],
    setup: (tester, locale) async {
      final page = ValueNotifier<int>(0);
      addTearDown(page.dispose);
      await tester.pumpWidget(
        localeLayoutApp(
          locale: locale,
          home: _stabilityFrame(
            ValueListenableBuilder<int>(
              valueListenable: page,
              builder: (_, value, _) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  PageCountPill(page: value, count: 12),
                  const SizedBox(width: 8),
                  _siblingBox(),
                ],
              ),
            ),
          ),
        ),
      );
      await settleLayout(tester);
      return (
        {
          'target': find.byType(PageCountPill),
          'sibling': find.byKey(const ValueKey('sibling')),
        },
        () async => page.value = 7,
      );
    },
  );

  // ── Locked interaction stability regressions (Wave 1 + Wave 2) ────────────

  registerCase(
    'AppChoiceChip.toggle checkmark preserves sibling chip rect',
    viewport: _phoneViewport,
    locales: const [_zh, _en, _ru],
    setup: (tester, locale) async {
      final selected = ValueNotifier<bool>(false);
      addTearDown(selected.dispose);
      await tester.pumpWidget(
        localeLayoutApp(
          locale: locale,
          home: _stabilityFrame(
            ValueListenableBuilder<bool>(
              valueListenable: selected,
              builder: (_, isSelected, _) => Wrap(
                spacing: 8,
                children: [
                  AppChoiceChip.toggle(
                    key: const ValueKey('target'),
                    label: const Text('Original'),
                    selected: isSelected,
                    onChanged: (v) => selected.value = v,
                  ),
                  AppChoiceChip.toggle(
                    key: const ValueKey('sibling'),
                    label: const Text('Scenery'),
                    selected: false,
                    onChanged: (_) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await settleLayout(tester);
      return (
        {
          'target': find.byKey(const ValueKey('target')),
          'sibling': find.byKey(const ValueKey('sibling')),
        },
        () => tester.tap(find.byKey(const ValueKey('target'))),
      );
    },
  );

  registerCase(
    'ParfaitChip selection preserves sibling chip rect',
    viewport: _phoneViewport,
    locales: const [_zh, _en, _ru],
    setup: (tester, locale) async {
      final selected = ValueNotifier<bool>(false);
      addTearDown(selected.dispose);
      await tester.pumpWidget(
        localeLayoutApp(
          locale: locale,
          home: _stabilityFrame(
            ValueListenableBuilder<bool>(
              valueListenable: selected,
              builder: (_, isSelected, _) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ParfaitChip(
                    key: const ValueKey('target'),
                    // Authentic Latin Pixiv tag so Roboto Medium->Bold measures real delta.
                    label: const Text('Original art'),
                    selected: isSelected,
                    onSelected: (v) => selected.value = v,
                  ),
                  const SizedBox(width: 8),
                  ParfaitChip(
                    key: const ValueKey('sibling'),
                    label: const Text('Fantasy'),
                    onTap: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await settleLayout(tester);
      return (
        {
          'target': find.byKey(const ValueKey('target')),
          'sibling': find.byKey(const ValueKey('sibling')),
        },
        () => tester.tap(find.byKey(const ValueKey('target'))),
      );
    },
  );

  registerCase(
    'FollowSwitchButton private follow preserves sibling Share button rect',
    viewport: _phoneViewport,
    locales: const [_zh, _en, _ru],
    setup: (tester, locale) async {
      final container = await makeProfileWorld();
      await tester.pumpWidget(
        localeLayoutApp(
          locale: locale,
          container: container,
          home: _stabilityFrame(
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const FollowSwitchButton(
                  userId: 42,
                  userName: 'artist',
                  compact: true,
                ),
                const SizedBox(width: 8),
                ParfaitButton.iconCircle(
                  key: const ValueKey('sibling'),
                  icon: AppIcons.share,
                  tooltip: 'Share',
                  onPressed: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await settleLayout(tester);
      return (
        {
          'target': find.byType(FollowSwitchButton),
          'sibling': find.byKey(const ValueKey('sibling')),
        },
        () async {
          final follows = container.read(followStoreProvider.notifier);
          follows.commit(
            follows.beginAdd(42, restrict: FollowRestrict.private)!,
          );
        },
      );
    },
  );

  registerCase(
    'WatchlistToggle label swap preserves button width and sibling rect',
    viewport: _phoneViewport,
    locales: const [_zh, _en, _ru],
    setup: (tester, locale) async {
      final (container, _) = await makeWatchlistWorld();
      await tester.pumpWidget(
        localeLayoutApp(
          locale: locale,
          container: container,
          home: _stabilityFrame(
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const WatchlistToggle(
                  seriesKey: WatchlistKey(WatchlistType.manga, 123),
                  detailAdded: false,
                ),
                const SizedBox(width: 8),
                _siblingBox(),
              ],
            ),
          ),
        ),
      );
      await settleLayout(tester);
      // Only the active label sits in the widget tree (no ghost opposite text).
      expect(find.text(l10nLookupFor(locale, 'watchlistAdd')), findsOneWidget);
      expect(find.text(l10nLookupFor(locale, 'watchlistRemove')), findsNothing);
      return (
        {
          'target': find.byType(WatchlistToggle),
          'sibling': find.byKey(const ValueKey('sibling')),
        },
        () => tester.tap(find.byType(WatchlistToggle)),
      );
    },
  );

  registerCase(
    'ParfaitPageSearchBar typing first char preserves text field rect',
    viewport: _phoneViewport,
    locales: const [_zh, _en, _ru],
    setup: (tester, locale) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        localeLayoutApp(
          locale: locale,
          home: _stabilityFrame(
            SizedBox(
              width: 320,
              child: ParfaitPageSearchBar(
                controller: controller,
                dockTopRight: true,
              ),
            ),
          ),
        ),
      );
      await settleLayout(tester);
      return (
        {'field': find.byType(ParfaitTextField)},
        () async => controller.text = 'a',
      );
    },
  );

  registerCase(
    'SearchDateRangeRow inside 400dp sheet keeps layout stable on first date',
    viewport: _sheetViewport,
    locales: const [_zh, _en, _ru],
    setup: (tester, locale) async {
      final start = ValueNotifier<DateTime?>(null);
      addTearDown(start.dispose);
      await tester.pumpWidget(
        localeLayoutApp(
          locale: locale,
          home: _stabilityFrame(
            SizedBox(
              width: 400,
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: ValueListenableBuilder<DateTime?>(
                  valueListenable: start,
                  builder: (_, startDate, _) => SearchDateRangeRow(
                    startDate: startDate,
                    endDate: null,
                    reversed: false,
                    onPickStart: () {},
                    onPickEnd: () {},
                    onClearStart: () => start.value = null,
                    onClearEnd: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await settleLayout(tester);
      return (
        {'endDate': find.text(l10nLookupFor(locale, 'searchEndDate'))},
        () async => start.value = DateTime(2026, 1, 1),
      );
    },
  );

  registerCase(
    'FuncBottomNavItem sideBySide at 760dp keeps capsule stable on tab switch',
    viewport: _mediumViewport,
    locales: const [_en],
    prCoreLocale: _en,
    tolerance: 0.25,
    setup: (tester, locale) async {
      final selected = ValueNotifier<int>(4);
      addTearDown(selected.dispose);
      await tester.pumpWidget(
        localeLayoutApp(
          locale: locale,
          home: Scaffold(
            bottomNavigationBar: BottomBarStyleScope(
              floatingBottomBar: true,
              child: ValueListenableBuilder<int>(
                valueListenable: selected,
                builder: (_, index, _) => FuncBottomNav(
                  destinations: [
                    for (final key in _navKeys)
                      FuncBottomNavDestination(
                        icon: AppIcons.home,
                        selectedIcon: AppIcons.homeFilled,
                        label: l10nLookupFor(locale, key),
                      ),
                  ],
                  selectedIndex: index,
                  onSelected: (i) => selected.value = i,
                ),
              ),
            ),
          ),
        ),
      );
      await settleLayout(tester);
      // Each destination mounts exactly one label Text (no ghost FitLabel twin).
      for (final key in _navKeys) {
        expect(find.text(l10nLookupFor(locale, key)), findsOneWidget);
      }
      return (
        {
          'tab1': find.byType(FuncBottomNavItem).at(1),
          'tab2': find.byType(FuncBottomNavItem).at(2),
          'tab4': find.byType(FuncBottomNavItem).at(4),
        },
        () async => selected.value = 1,
      );
    },
  );

  registerCase(
    'ThemeCustomColorSheet preserves swatch rect on hex errorText',
    viewport: _phoneViewport,
    locales: const [_zh, _en, _ru],
    setup: (tester, locale) async {
      await tester.pumpWidget(
        localeLayoutApp(
          locale: locale,
          home: _stabilityFrame(
            Builder(
              builder: (context) => TextButton(
                onPressed: () => unawaited(
                  showCustomAccentColorSheet(
                    context,
                    initialColor: const Color(0xFFE05288),
                    colorStyle: ThemeColorStyle.vivid,
                    pureBlackDarkMode: false,
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await settleLayout(tester);

      final hexInput = find.byKey(const ValueKey('custom-accent-hex-input'));
      await tester.ensureVisible(hexInput);
      await settleLayout(tester);
      final swatch = find.descendant(
        of: find.ancestor(of: hexInput, matching: find.byType(Row)).first,
        matching: find.byWidgetPredicate(
          (w) => w is SizedBox && w.width == 40 && w.height == 40,
        ),
      );
      final textField = find.descendant(
        of: hexInput,
        matching: find.byType(TextField),
      );
      return ({'swatch': swatch}, () => tester.enterText(textField, 'bad'));
    },
  );

  {
    final gates =
        <WidgetTester, (_GatedRecommendationDatabase, Completer<void>)>{};
    registerCase(
      'RecommendationProfilePage delete-pending tag chip preserves sibling rect',
      viewport: _phoneViewport,
      locales: const [_zh, _en, _ru],
      setup: (tester, locale) async {
        final gatedDb = _GatedRecommendationDatabase();
        final gate = Completer<void>();
        gates[tester] = (gatedDb, gate);

        final container = await signedInApiContainer(
          PixivApi(const {}).client,
          overrides: [
            recommendationDatabaseProvider.overrideWith((ref) {
              ref.onDispose(() {
                gatedDb.writeGate = null;
                if (!gate.isCompleted) gate.complete();
                unawaited(gatedDb.close());
              });
              return gatedDb;
            }),
            muteStoreProvider.overrideWith(
              () => SeededMuteStore(const MuteState()),
            ),
          ],
        );
        // Synchronous teardown avoids awaiting on a finished FakeAsync zone.
        addTearDown(() {
          gates.remove(tester);
          gatedDb.writeGate = null;
          if (!gate.isCompleted) gate.complete();
        });
        await container.read(settingsProvider.future);
        final repo = container.read(recommendationRepositoryProvider);
        final now = DateTime.now().toUtc();
        for (final (id, tag, weight) in const [
          (301, 'cyberpunk', 6.0),
          (302, 'scenery', 4.0),
        ]) {
          await repo.recordSignal(
            RecommendationSignal(
              accountId: testerAccount.id,
              contentType: RecommendationContentType.illust,
              workSubtype: WorkSubtype.illust,
              workId: id,
              authorId: 44,
              authorName: 'Mika',
              signalKind: RecommendationSignalKind.bookmark,
              weight: weight,
              tags: [tag],
              occurredAt: now,
            ),
          );
        }

        await tester.pumpWidget(
          localeLayoutApp(
            locale: locale,
            container: container,
            home: Builder(
              builder: (context) =>
                  promptHostBuilder(context, const RecommendationProfilePage()),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () =>
              find.text('#cyberpunk').evaluate().isNotEmpty &&
              find.text('#scenery').evaluate().isNotEmpty,
        );
        await settleLayout(tester);

        final l10n = tester
            .element(find.byType(RecommendationProfilePage))
            .l10n;
        final target = find.ancestor(
          of: find.text('#cyberpunk'),
          matching: find.byType(ParfaitChip),
        );
        final sibling = find.ancestor(
          of: find.text('#scenery'),
          matching: find.byType(ParfaitChip),
        );
        final deleteBtn = find.byTooltip(
          l10n.labelValue(l10n.recommendationRemove, 'cyberpunk'),
        );
        return (
          {'target': target, 'sibling': sibling},
          () async {
            gatedDb.writeGate = gate;
            await tester.tap(deleteBtn);
          },
        );
      },
      afterCheck: (tester) async {
        expect(find.byType(ParfaitSpinner), findsOneWidget);
        final entry = gates.remove(tester);
        if (entry != null) {
          final (gatedDb, gate) = entry;
          gatedDb.writeGate = null;
          if (!gate.isCompleted) gate.complete();
          await settleLayout(tester);
        }
      },
    );
  }

  registerCase(
    'FilterMenuButton lockWidth keeps sibling steady',
    viewport: _phoneViewport,
    locales: const [_en],
    prCoreLocale: _en,
    setup: (tester, locale) async {
      var selected = 'all';
      await tester.pumpWidget(
        localeLayoutApp(
          locale: locale,
          home: _stabilityFrame(
            StatefulBuilder(
              builder: (_, setState) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FilterMenuButton<String>(
                    label: selected == 'all' ? 'All' : 'Illustrations',
                    value: selected,
                    lockWidth: true,
                    options: const [
                      AppMenuEntry(value: 'all', label: 'All'),
                      AppMenuEntry(value: 'illust', label: 'Illustrations'),
                      AppMenuEntry(value: 'novel', label: 'Novels'),
                    ],
                    onChanged: (next) => setState(() => selected = next),
                  ),
                  _siblingBox(),
                ],
              ),
            ),
          ),
        ),
      );
      await settleLayout(tester);
      return (
        {
          'target': find.byType(ParfaitFilterButton),
          'sibling': find.byKey(const ValueKey('sibling')),
        },
        () async {
          await tester.tap(find.byType(ParfaitFilterButton));
          await settleLayout(tester);
          await tester.tap(find.text('Illustrations').last);
        },
      );
    },
  );

  registerCase(
    'UgoiraSpeedButton keeps pill and sibling steady',
    viewport: _phoneViewport,
    locales: const [_en],
    prCoreLocale: _en,
    setup: (tester, locale) async {
      var speed = 1.0;
      await tester.pumpWidget(
        localeLayoutApp(
          locale: locale,
          home: _stabilityFrame(
            StatefulBuilder(
              builder: (_, setState) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  UgoiraSpeedButton(
                    speed: speed,
                    onSelected: (next) => setState(() => speed = next),
                  ),
                  _siblingBox(),
                ],
              ),
            ),
          ),
        ),
      );
      await settleLayout(tester);
      final pill = find.descendant(
        of: find.byType(UgoiraSpeedButton),
        matching: find.byWidgetPredicate(
          (w) => w is DecoratedBox && w.decoration is ShapeDecoration,
        ),
      );
      return (
        {'pill': pill, 'sibling': find.byKey(const ValueKey('sibling'))},
        () async {
          await tester.tap(find.byType(UgoiraSpeedButton));
          await settleLayout(tester);
          await tester.tap(find.text('1.5x').last);
        },
      );
    },
  );

  registerCase(
    'ParfaitSegmented wrap mode keeps sibling steady',
    viewport: _phoneViewport,
    locales: const [_en],
    prCoreLocale: _en,
    setup: (tester, locale) async {
      var selected = 'a';
      await tester.pumpWidget(
        localeLayoutApp(
          locale: locale,
          home: _stabilityFrame(
            StatefulBuilder(
              builder: (_, setState) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ParfaitSegmented<String>(
                    expand: false,
                    selected: selected,
                    options: const [
                      ParfaitSegmentOption(value: 'a', label: 'Standard'),
                      ParfaitSegmentOption(value: 'b', label: 'Comfortable'),
                    ],
                    onSelected: (next) => setState(() => selected = next),
                  ),
                  _siblingBox(),
                ],
              ),
            ),
          ),
        ),
      );
      await settleLayout(tester);
      return (
        {
          'target': find.byType(ParfaitSegmented<String>),
          'sibling': find.byKey(const ValueKey('sibling')),
        },
        () => tester.tap(find.text('Comfortable')),
      );
    },
  );
}
