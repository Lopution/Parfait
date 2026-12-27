import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:parfait/app/layout/card_columns.dart';
import 'package:parfait/app/pixiv_image.dart';
import 'package:parfait/app/ui/theme/parfait_theme_data.dart';
import 'package:parfait/app/widgets/feed/feed_grid.dart';
import 'package:parfait/app/widgets/feed/illust_card.dart';
import 'package:parfait/app/widgets/feed/illust_card_layout.dart';
import 'package:parfait/app/widgets/re_tap_scroll.dart';
import 'package:parfait/core/entity/illust_entity.dart';
import 'package:parfait/core/entity/stored_entities.dart';
import 'package:parfait/core/mute/mute_models.dart';
import 'package:parfait/core/mute/mute_store.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/core/settings/settings_controller.dart';

import 'helpers/card_world.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/localized_app.dart';

/// An entity: equal only to itself (never const, which would share one).
class _Entity {
  _Entity(this.id, [this.label = 'a']);

  final int id;
  final String label;
}

void main() {
  for (final grid in [true, false]) {
    testWidgets('a ${grid ? 'grid' : 'card list'} shows a changed entity or '
        'input on its cards', (tester) async {
      Future<void> show(List<_Entity> items, {String deps = 'scope'}) {
        Widget card(BuildContext context, int index) => SizedBox(
          height: 100,
          child: Text('${items[index].id}${items[index].label} $deps'),
        );
        return tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: CustomScrollView(
                slivers: [
                  if (grid)
                    IllustFeedGrid(
                      itemCount: items.length,
                      items: items,
                      itemDeps: deps,
                      itemBuilder: card,
                    )
                  else
                    SliverCardList(
                      itemCount: items.length,
                      items: items,
                      itemDeps: deps,
                      itemBuilder: card,
                    ),
                ],
              ),
            ),
          ),
        );
      }

      final first = [for (var id = 0; id < 4; id++) _Entity(id)];
      await show(first);
      // The same entities again (a load-more phase change, a store merging
      // other entities), then one replaced.
      await show([...first]);
      final changed = [...first]..[1] = _Entity(1, 'b');
      await show(changed);
      expect(find.text('1b scope'), findsOneWidget);
      expect(find.text('1a scope'), findsNothing);

      await show(changed, deps: 'other');
      expect(find.textContaining(' other'), findsNWidgets(4));
    });
  }

  testWidgets('deep reTapScrollToTop uses masonry cache without walking '
      'skipped cards or snapping to zero, and cross-column resize anchors '
      'the visible item', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final builtOnJump = <int>[];
    var recording = false;

    Widget buildTree(FeedDensity density) => ProviderScope(
      overrides: [feedDensityProvider.overrideWithValue(density)],
      child: MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            controller: controller,
            scrollCacheExtent: kFeedCacheExtent,
            slivers: [
              IllustFeedGrid(
                itemCount: 300,
                itemBuilder: (_, index) {
                  if (recording) builtOnJump.add(index);
                  return SizedBox(
                    height: 180.0 + (index % 3) * 40.0,
                    child: Text('item $index'),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );

    await tester.pumpWidget(buildTree(FeedDensity.standard));

    // Scroll deep into the masonry grid (hundreds of cards past index 0).
    for (var i = 0; i < 12; i++) {
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -1400));
      await tester.pump();
    }
    expect(
      controller.offset,
      greaterThan(controller.position.viewportDimension * 6),
    );

    recording = true;
    reTapScrollToTop(tester.element(find.byType(CustomScrollView)), controller);
    await tester.pump();
    recording = false;

    // First frame after deep jump lands near one viewport (animated descent
    // intact) and builds only the visible window at plan.start instead of
    // walking skipped cards back from the deep offset.
    expect(
      controller.offset,
      greaterThan(controller.position.viewportDimension * 0.5),
    );
    expect(builtOnJump.length, lessThan(35));
    expect(builtOnJump, isNot(contains(80)));

    await tester.pumpAndSettle();
    expect(controller.offset, 0);
    expect(find.text('item 0'), findsOneWidget);

    // Deep-scroll cross-column resize: 0.9.0 trades O(1) snap-to-top for
    // anchor-preserving in-place relayout (re-measuring 0..anchor once on
    // column-count changes while keeping the first visible item on screen).
    for (var i = 0; i < 12; i++) {
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -1400));
      await tester.pump();
    }
    expect(
      controller.offset,
      greaterThan(controller.position.viewportDimension * 6),
    );
    final anchorLabel = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data!)
        .firstWhere((label) {
          final rect = tester.getRect(find.text(label));
          return rect.bottom > 0 && rect.top < 600;
        });
    await tester.pumpWidget(buildTree(FeedDensity.compact));
    expect(tester.takeException(), isNull);
    expect(controller.offset, greaterThan(0));
    expect(find.text(anchorLabel), findsOneWidget);
  });

  test('stored entities list theirs in order and differ once one is '
      'replaced', () {
    final a = _Entity(1);
    final b = _Entity(2);
    final store = {1: a, 2: b};
    final ids = [2, 1, 3];
    expect(StoredEntities(store, ids).items, [b, a]);
    expect(
      StoredEntities(store, ids),
      isNot(StoredEntities({...store, 1: _Entity(1)}, ids)),
    );
  });

  testWidgets('exactIllustExtent matches unconstrained IllustCard height '
      'across scales/scripts/ranks and skips offscreen builds on deep jump', (
    tester,
  ) async {
    final samples = <IllustEntity>[
      parseIllust(
        illustJson(1, width: 800, height: 1200, title: 'English Title'),
      ),
      parseIllust(illustJson(2, width: 1600, height: 900, title: '日本語タイトル🎨✨')),
      parseIllust(
        illustJson(3, width: 1000, height: 2500, title: 'Русский заголовок'),
      ),
      parseIllust(illustJson(4, width: 1000, height: 8000, title: '')),
    ];

    for (final textScale in [1.0, 1.6]) {
      for (final (width, rank) in [
        (180.0, null),
        (140.0, 1), // stacked podium rank
        (140.0, 12), // stacked regular rank
        (260.0, 12), // inline regular rank
      ]) {
        for (final entity in samples) {
          late double predicted;
          await tester.pumpWidget(
            localizedApp(
              overrides: [
                muteStoreProvider.overrideWith(
                  () => SeededMuteStore(const MuteState()),
                ),
              ],
              body: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
                child: Builder(
                  builder: (context) {
                    final theme = ParfaitTheme.of(context);
                    final decodeW = PixivImage.feedDecodeWidthFor(
                      width,
                      devicePixelRatio: 1.0,
                    );
                    final metrics = IllustCardExtentMetrics.measure(
                      context,
                      titleStyle: theme.typography.labelLarge.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                      authorStyle: theme.typography.bodySmall,
                      rankStyle: theme.typography.rank,
                      rankPodiumStyle: theme.typography.rankPodium,
                      includeRank: rank != null,
                    );
                    predicted = metrics.extentFor(
                      entity,
                      width: width,
                      decodeWidth: decodeW,
                      quality: PreviewQuality.medium,
                      rank: rank,
                    );
                    return Align(
                      alignment: Alignment.topLeft,
                      child: SizedBox(
                        width: width,
                        child: FeedItemExtent(
                          width: width,
                          decodeWidth: decodeW,
                          extentMetrics: metrics,
                          child: IllustCard(entity: entity, rank: rank),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          );
          final actual = tester.getSize(find.byType(IllustCard)).height;
          expect(
            predicted,
            moreOrLessEquals(actual, epsilon: 1e-4),
            reason: 'id=${entity.id} width=$width rank=$rank scale=$textScale',
          );
          expect(tester.takeException(), isNull);
        }
      }
    }

    // Unmount the single-card scope before mounting the grid with extra
    // Riverpod overrides.
    await tester.pumpWidget(const SizedBox.shrink());

    // Deep jump + cross-column density resize with exactIllustExtent builds
    // only the visible window instead of laying out skipped cards 0..anchor.
    final entities = [
      for (var i = 0; i < 200; i++)
        parseIllust(
          illustJson(
            1000 + i,
            width: 800,
            height: 600 + (i % 5) * 300,
            title: 'Work #$i 🎨',
          ),
        ),
    ];
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final built = <int>{};

    Widget buildGrid(FeedDensity density) => localizedApp(
      overrides: [
        feedDensityProvider.overrideWithValue(density),
        muteStoreProvider.overrideWith(
          () => SeededMuteStore(const MuteState()),
        ),
      ],
      body: CustomScrollView(
        controller: controller,
        scrollCacheExtent: kFeedCacheExtent,
        slivers: [
          IllustFeedGrid(
            itemIds: [for (final e in entities) e.id],
            itemCount: entities.length,
            items: entities,
            exactIllustExtent: true,
            illustRank: (i) => i + 1,
            itemBuilder: (context, index) {
              built.add(index);
              return IllustCard(entity: entities[index], rank: index + 1);
            },
          ),
        ],
      ),
    );

    await tester.pumpWidget(buildGrid(FeedDensity.standard));
    expect(tester.takeException(), isNull);
    final initialMax = controller.position.maxScrollExtent;
    expect(initialMax, greaterThan(10000));

    built.clear();
    controller.jumpTo(initialMax * 0.75);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(built, isNotEmpty);
    expect(built.length, lessThan(25));
    expect(built, isNot(contains(50)));

    built.clear();
    await tester.pumpWidget(buildGrid(FeedDensity.compact));
    expect(tester.takeException(), isNull);
    expect(built.length, lessThan(35));
    expect(built, isNot(contains(20)));
  });
}
