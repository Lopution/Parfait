import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:parfait/app/layout/card_columns.dart';
import 'package:parfait/app/widgets/feed/feed_grid.dart';
import 'package:parfait/app/widgets/re_tap_scroll.dart';
import 'package:parfait/core/entity/stored_entities.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/core/settings/settings_controller.dart';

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

  testWidgets('deep reTapScrollToTop resets masonry sliver in O(1) without '
      'walking skipped cards or snapping to zero', (tester) async {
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
    // intact) and builds only the top ~25 items instead of walking 150+ back.
    expect(
      controller.offset,
      greaterThan(controller.position.viewportDimension * 0.5),
    );
    expect(builtOnJump.length, lessThan(35));
    expect(builtOnJump, isNot(contains(80)));

    await tester.pumpAndSettle();
    expect(controller.offset, 0);
    expect(find.text('item 0'), findsOneWidget);

    // Deep-scroll cross-column resize must NOT seed and walk from index 0:
    // it keeps O(1) scrollOffsetCorrection and never builds skipped mid items.
    for (var i = 0; i < 12; i++) {
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -1400));
      await tester.pump();
    }
    expect(
      controller.offset,
      greaterThan(controller.position.viewportDimension * 6),
    );
    builtOnJump.clear();
    recording = true;
    await tester.pumpWidget(buildTree(FeedDensity.compact));
    recording = false;
    expect(builtOnJump.length, lessThan(40));
    expect(builtOnJump, isNot(contains(80)));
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
}
