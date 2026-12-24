import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:parfait/app/layout/card_columns.dart';
import 'package:parfait/app/layout/sliver_width_builder.dart';
import 'package:parfait/app/ui/theme/material_host_adapter.dart';
import 'package:parfait/app/widgets/feed/feed_grid.dart';
import 'package:parfait/app/widgets/skeleton/illust_grid_skeleton.dart';
import 'package:parfait/core/settings/app_settings.dart';
import 'package:parfait/core/settings/settings_controller.dart';
import 'helpers/view_size.dart';

Future<void> _pumpLight(
  WidgetTester tester,
  Widget home, {
  Key? scopeKey,
  List<Override> overrides = const [],
  MediaQueryData? mediaQuery,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      key: scopeKey,
      overrides: overrides,
      child: MaterialApp(
        theme: replicaTheme(Brightness.light),
        home: mediaQuery == null
            ? home
            : MediaQuery(data: mediaQuery, child: home),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  test('illustColumnsFor derives columns from the extent and density', () {
    const columns = {
      FeedDensity.compact: [3, 3, 5, 7, 10, 13, 8, 3, 3],
      FeedDensity.standard: [2, 2, 3, 4, 6, 8, 5, 2, 2],
      FeedDensity.comfortable: [1, 1, 1, 2, 3, 4, 2, 1, 1],
    };
    const extents = <double>[320, 374, 600, 840, 1200, 1600, 984, 0, -50];
    for (final MapEntry(key: density, value: expected) in columns.entries) {
      expect(
        [for (final extent in extents) illustColumnsFor(extent, density)],
        expected,
        reason: density.name,
      );
    }
  });

  test('card lists take a column per 400dp, at most three', () {
    expect(CardColumns.of(390), 1);
    expect(CardColumns.of(815), 2);
    expect(CardColumns.of(1199), 2);
    expect(CardColumns.of(1359), 3);
    expect(CardColumns.of(2400), 3);
    expect(CardColumns.rowCount(5, 2), 3);
  });

  testWidgets('a width-built sliver takes taps after a scroll and follows a '
      'width change', (tester) async {
    setViewSize(tester, const Size(400, 600));
    final widths = <double>[];
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: CustomScrollView(
          slivers: [
            SliverWidthBuilder(
              builder: (context, width) {
                widths.add(width);
                return SliverList.builder(
                  itemCount: 30,
                  itemBuilder: (context, index) => GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => taps++,
                    child: SizedBox(key: ValueKey(index), height: 100),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey(6)));
    expect(taps, 1);

    setViewSize(tester, const Size(500, 600));
    await tester.pump();
    expect(widths.last, 500);
  });

  testWidgets(
    'IllustFeedGrid counts columns on the sliver extent, not the window',
    (tester) async {
      setViewSize(tester, const Size(800, 600));
      const columns = {
        FeedDensity.standard: 2,
        FeedDensity.compact: 3,
        FeedDensity.comfortable: 1,
      };
      for (final MapEntry(key: density, value: expected) in columns.entries) {
        await _pumpLight(
          tester,
          Scaffold(
            body: Row(
              children: [
                const SizedBox(width: 400),
                Expanded(
                  child: CustomScrollView(
                    slivers: [
                      IllustFeedGrid(
                        itemCount: 4,
                        itemBuilder: (_, _) => const SizedBox(height: 40),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          scopeKey: ValueKey(density),
          overrides: [feedDensityProvider.overrideWithValue(density)],
        );
        final grid = tester.widget<SliverMasonryGrid>(
          find.byType(SliverMasonryGrid),
        );
        final delegate =
            grid.gridDelegate
                as SliverSimpleGridDelegateWithFixedCrossAxisCount;
        expect(delegate.crossAxisCount, expected, reason: density.name);
      }
    },
  );

  testWidgets('a refresh that moves visible works to the head lays out', (
    tester,
  ) async {
    setViewSize(tester, const Size(400, 800));
    final before = [for (var id = 1; id <= 40; id++) id];
    var ids = before;
    late StateSetter refresh;
    await _pumpLight(
      tester,
      StatefulBuilder(
        builder: (context, setState) {
          refresh = setState;
          return Scaffold(
            body: CustomScrollView(
              slivers: [
                IllustFeedGrid(
                  itemCount: ids.length,
                  itemIds: ids,
                  itemBuilder: (context, index) => SizedBox(
                    height: 60 + (ids[index] * 37 % 7) * 30,
                    child: Text('work ${ids[index]}'),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -1500));
    await tester.pump();
    refresh(() => ids = [25, 26, 27, 100, 101, ...before.take(24)]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'scrolled IllustFeedGrid survives cross-column resizes and taps without blanking',
    (tester) async {
      setViewSize(tester, const Size(1100, 800));
      final ids = [for (var i = 1; i <= 80; i++) i];
      var tapped = 0;
      await _pumpLight(
        tester,
        Scaffold(
          body: CustomScrollView(
            slivers: [
              IllustFeedGrid(
                itemCount: ids.length,
                itemIds: ids,
                itemBuilder: (context, index) => GestureDetector(
                  onTap: () => tapped++,
                  child: SizedBox(
                    height: 90 + (ids[index] * 41 % 6) * 35,
                    child: Text('item ${ids[index]}'),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -1800));
      await tester.pump();

      for (final width in const [850.0, 620.0, 1250.0, 500.0, 1050.0]) {
        setViewSize(tester, Size(width, 800));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.takeException(), isNull, reason: 'width $width');
        final visible = find.byType(GestureDetector).hitTestable();
        expect(visible, findsWidgets, reason: 'visible items at $width');
        await tester.tap(visible.first);
        await tester.pump();
      }
      expect(tapped, 5);
    },
  );

  testWidgets(
    'FoldPosture.book splits IllustFeedGrid, IllustGridSkeleton, and SliverCardList around hingeBounds',
    (tester) async {
      for (final (width, hinge) in [
        (760.0, const Rect.fromLTWH(372, 0, 16, 700)),
        (800.0, const Rect.fromLTWH(392, 0, 16, 700)),
      ]) {
        final data = MediaQueryData(
          size: Size(width, 700),
          displayFeatures: [
            ui.DisplayFeature(
              bounds: hinge,
              type: ui.DisplayFeatureType.hinge,
              state: ui.DisplayFeatureState.postureHalfOpened,
            ),
          ],
        );

        await _pumpLight(
          tester,
          Scaffold(
            body: CustomScrollView(
              slivers: [
                IllustFeedGrid(
                  itemCount: 8,
                  itemIds: const [1, 2, 3, 4, 5, 6, 7, 8],
                  itemBuilder: (_, i) =>
                      SizedBox(key: ValueKey('grid-$i'), height: 80),
                ),
              ],
            ),
          ),
          mediaQuery: data,
        );
        for (var i = 0; i < 8; i++) {
          final rect = tester.getRect(find.byKey(ValueKey('grid-$i')));
          expect(
            rect.right <= hinge.left + 0.01 || rect.left >= hinge.right - 0.01,
            isTrue,
            reason: 'grid-$i $rect crossed hinge $hinge at width $width',
          );
        }

        await _pumpLight(
          tester,
          Scaffold(
            body: CustomScrollView(
              slivers: [
                SliverCardList(
                  itemCount: 4,
                  itemBuilder: (_, i) =>
                      SizedBox(key: ValueKey('row-$i'), height: 64),
                ),
              ],
            ),
          ),
          mediaQuery: data,
        );
        for (var i = 0; i < 4; i++) {
          final rect = tester.getRect(find.byKey(ValueKey('row-$i')));
          expect(
            rect.right <= hinge.left + 0.01 || rect.left >= hinge.right - 0.01,
            isTrue,
            reason: 'row-$i $rect crossed hinge $hinge at width $width',
          );
        }

        await _pumpLight(
          tester,
          const Scaffold(body: IllustGridSkeleton(label: 'loading')),
          mediaQuery: data,
        );
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'IllustFeedGrid survives partial first-visible-item ID replacement when scrolled (FEED-04)',
    (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      var ids = List<int>.generate(40, (i) => i + 1);
      late StateSetter setHostState;
      await _pumpLight(
        tester,
        StatefulBuilder(
          builder: (_, setState) {
            setHostState = setState;
            return Scaffold(
              body: CustomScrollView(
                controller: controller,
                slivers: [
                  IllustFeedGrid(
                    itemCount: ids.length,
                    itemIds: ids,
                    itemBuilder: (_, i) => SizedBox(
                      key: ValueKey('card-${ids[i]}'),
                      height: 180 + (ids[i] % 3) * 40.0,
                      child: Text('item-${ids[i]}'),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      );
      controller.jumpTo(900);
      await tester.pump();
      expect(tester.takeException(), isNull);

      // Replace only a subset of scrolled-window IDs while keeping later visible
      // IDs intact so SliverMultiBoxAdaptor exercises in-place partial updates.
      setHostState(() {
        ids = [...ids];
        for (var i = 4; i <= 10; i++) {
          ids[i] = 1000 + i;
        }
      });
      await tester.pump();
      expect(tester.takeException(), isNull);
      controller.jumpTo(960);
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );
}
