import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/app/motion/motion_tokens.dart';
import 'package:parfait/app/motion/state_fade.dart';
import 'package:parfait/app/ui/theme/parfait_theme_data.dart';
import 'package:parfait/app/widgets/feed/feed_states.dart';
import 'package:parfait/app/widgets/parfait_large_title_header.dart';
import 'package:parfait/app/widgets/skeleton/func_skeleton.dart';
import 'package:parfait/core/history/history_models.dart';
import 'package:parfait/core/paging/paged_feed_controller.dart';
import 'package:parfait/features/history/history_body.dart';
import 'package:parfait/features/profile/profile_filtered_feed.dart';
import 'package:parfait/features/ranking/ranking_podium.dart';
import 'package:parfait/features/ranking/ranking_podium_skeleton.dart';
import 'package:parfait/l10n/app_localizations.dart';

import 'helpers/history_world.dart';

class _FeedStateBox extends Notifier<AsyncValue<PagedFeedState>> {
  @override
  AsyncValue<PagedFeedState> build() => const AsyncLoading();

  void emit(AsyncValue<PagedFeedState> next) => state = next;
}

class _ProfileFeedHarnessController extends PagedFeedController {
  @override
  String get feedKey => 'test-profile-filtered';

  @override
  Future<PagedFeedState> build() async => const PagedFeedState(
    ids: [],
    initialPhase: FeedPhase.idle,
    exhausted: true,
  );

  @override
  Future<FeedPage> fetchPageForContext(FeedRequestContext context) async =>
      FeedPage(ids: const [], nextCursor: null);

  @override
  Future<void> loadMore() async {}

  @override
  Future<void> refresh() async {}

  void emit(PagedFeedState next) => state = AsyncData(next);
}

Widget _app(
  Widget child, {
  bool reduce = false,
  Size size = const Size(390, 844),
}) {
  return MediaQuery(
    data: MediaQueryData(size: size, disableAnimations: reduce),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: Localizations(
        locale: const Locale('en'),
        delegates: AppLocalizations.localizationsDelegates,
        child: ParfaitTheme(
          data: ParfaitThemeData.resolve(brightness: Brightness.light),
          child: MotionScope(reduce: reduce, child: child),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets(
    'PagedFeedView hides loader for fast loads (<150ms) and reveals at 150ms',
    (tester) async {
      final box = NotifierProvider<_FeedStateBox, AsyncValue<PagedFeedState>>(
        _FeedStateBox.new,
      );
      var loaderCalls = 0;

      await tester.pumpWidget(
        ProviderScope(
          child: _app(
            PagedFeedView(
              provider: box,
              controller: () => throw UnimplementedError(),
              errorTitle: 'error',
              retryLabel: 'retry',
              listenRefreshError: false,
              loadingBuilder: (_) {
                loaderCalls++;
                return const Text('loader-shown');
              },
              dataBuilder: (_, _, feed) => Text('items:${feed.ids.length}'),
            ),
          ),
        ),
      );

      final container = ProviderScope.containerOf(
        tester.element(find.byType(PagedFeedView)),
      );
      expect(loaderCalls, 0);
      expect(find.text('loader-shown'), findsNothing);

      await tester.pump(const Duration(milliseconds: 149));
      expect(loaderCalls, 0);
      expect(find.text('loader-shown'), findsNothing);

      await tester.pump(const Duration(milliseconds: 1));
      expect(loaderCalls, 1);
      expect(find.text('loader-shown'), findsOneWidget);

      container
          .read(box.notifier)
          .emit(
            const AsyncData(
              PagedFeedState(ids: [1, 2], initialPhase: FeedPhase.idle),
            ),
          );
      await tester.pump();
      expect(find.text('items:2'), findsOneWidget);
      final opacity = tester
          .widget<DirectFadeTransition>(find.byType(DirectFadeTransition))
          .opacity;
      expect(opacity.value, lessThan(1.0));
      await tester.pumpAndSettle();
      expect(opacity.value, 1.0);
    },
  );

  testWidgets(
    'PagedFeedView fast load and early dispose cancel grace timer cleanly',
    (tester) async {
      final box = NotifierProvider<_FeedStateBox, AsyncValue<PagedFeedState>>(
        _FeedStateBox.new,
      );
      var loaderCalls = 0;

      Widget view({required bool reduce}) => ProviderScope(
        child: _app(
          reduce: reduce,
          PagedFeedView(
            provider: box,
            controller: () => throw UnimplementedError(),
            errorTitle: 'error',
            retryLabel: 'retry',
            listenRefreshError: false,
            loadingBuilder: (_) {
              loaderCalls++;
              return const Text('loader-shown');
            },
            dataBuilder: (_, _, feed) => Text('items:${feed.ids.length}'),
          ),
        ),
      );

      await tester.pumpWidget(view(reduce: true));
      final container = ProviderScope.containerOf(
        tester.element(find.byType(PagedFeedView)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(loaderCalls, 0);

      // Reduced motion still respects the 150ms grace period while loading.
      container
          .read(box.notifier)
          .emit(
            const AsyncData(
              PagedFeedState(ids: [7], initialPhase: FeedPhase.idle),
            ),
          );
      await tester.pump();
      expect(loaderCalls, 0);
      expect(find.text('items:1'), findsOneWidget);
      expect(
        tester
            .widget<DirectFadeTransition>(find.byType(DirectFadeTransition))
            .opacity
            .value,
        1.0,
      );

      // Disposing mid-grace leaves zero pending timers.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(view(reduce: false));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(const SizedBox.shrink());
      expect(loaderCalls, 0);
    },
  );

  testWidgets(
    'PagedFeedView skips outer StateFade on FeedError and FeedEmpty',
    (tester) async {
      final box = NotifierProvider<_FeedStateBox, AsyncValue<PagedFeedState>>(
        _FeedStateBox.new,
      );
      await tester.pumpWidget(
        ProviderScope(
          child: _app(
            PagedFeedView(
              provider: box,
              controller: () => throw UnimplementedError(),
              errorTitle: 'error',
              retryLabel: 'retry',
              listenRefreshError: false,
              loadingBuilder: (_) => const Text('loader'),
              emptyBuilder: (_, _) => const FeedEmpty(title: 'empty'),
              dataBuilder: (_, _, _) => const Text('data'),
            ),
          ),
        ),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(PagedFeedView)),
      );

      container
          .read(box.notifier)
          .emit(AsyncError(StateError('boom'), StackTrace.empty));
      await tester.pumpAndSettle();
      expect(find.byType(FeedError), findsOneWidget);
      expect(
        find.ancestor(
          of: find.byType(FeedError),
          matching: find.byType(StateFade),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(FeedError),
          matching: find.byType(StateFade),
        ),
        findsOneWidget,
      );

      container
          .read(box.notifier)
          .emit(
            const AsyncData(
              PagedFeedState(
                ids: [],
                initialPhase: FeedPhase.idle,
                exhausted: true,
              ),
            ),
          );
      await tester.pumpAndSettle();
      expect(find.byType(FeedEmpty), findsOneWidget);
      expect(
        find.ancestor(
          of: find.byType(FeedEmpty),
          matching: find.byType(StateFade),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(FeedEmpty),
          matching: find.byType(StateFade),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'HistoryBody keeps header and filter bar visible during 150ms grace and avoids double StateFade on empty',
    (tester) async {
      final (repository, container) = (await tester.runAsync(() async {
        final repo = await openHistoryRepository(const []);
        final c = await makeHistoryWorld(repo);
        return (repo, c);
      }))!;

      Widget buildHistoryBody(HistoryFeedQuery query) =>
          UncontrolledProviderScope(
            container: container,
            child: _app(
              HistoryBody(
                generation: 0,
                feedQuery: query,
                managing: false,
                selectedKeys: const {},
                headerSliver: const SliverParfaitLargeTitleHeader(
                  title: Text('History Title'),
                ),
                filterSliver: const SliverToBoxAdapter(
                  child: Text('History Filter Bar'),
                ),
                onToggle: (_, _) {},
                onEnterManaging: (_) {},
                onClearFilter: () {},
              ),
            ),
          );

      // Filtered query: header + filter bar stay visible immediately during
      // the 150ms grace while only FeedLoading waits.
      await tester.pumpWidget(
        buildHistoryBody(HistoryFeedQuery(accountId: '100', query: 'no-match')),
      );
      expect(find.text('History Title'), findsOneWidget);
      expect(find.text('History Filter Bar'), findsOneWidget);
      expect(find.byType(FeedLoading), findsNothing);

      await tester.pump(const Duration(milliseconds: 149));
      expect(find.text('History Title'), findsOneWidget);
      expect(find.text('History Filter Bar'), findsOneWidget);
      expect(find.byType(FeedLoading), findsNothing);

      await tester.pump(const Duration(milliseconds: 1));
      expect(find.text('History Title'), findsOneWidget);
      expect(find.text('History Filter Bar'), findsOneWidget);
      expect(find.byType(FeedLoading), findsOneWidget);

      await settleHistory(tester, repository);
      await tester.pumpAndSettle();
      expect(find.text('History Title'), findsOneWidget);
      expect(find.text('History Filter Bar'), findsOneWidget);
      expect(find.byType(FeedEmpty), findsOneWidget);
      expect(
        find.ancestor(
          of: find.byType(FeedEmpty),
          matching: find.byType(StateFade),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(FeedEmpty),
          matching: find.byType(StateFade),
        ),
        findsOneWidget,
      );

      // Unfiltered empty state also keeps a single StateFade.
      await tester.pumpWidget(
        buildHistoryBody(HistoryFeedQuery(accountId: '100')),
      );
      await settleHistory(tester, repository);
      await tester.pumpAndSettle();
      expect(find.byType(FeedEmpty), findsOneWidget);
      expect(
        find.ancestor(
          of: find.byType(FeedEmpty),
          matching: find.byType(StateFade),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(FeedEmpty),
          matching: find.byType(StateFade),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'buildProfileFilteredFeed avoids double StateFade on empty and filtered-empty states',
    (tester) async {
      final provider =
          AsyncNotifierProvider<_ProfileFeedHarnessController, PagedFeedState>(
            _ProfileFeedHarnessController.new,
          );
      final container = ProviderContainer.test();

      Widget buildFeed({String? localFilter}) => UncontrolledProviderScope(
        container: container,
        child: _app(
          buildProfileFilteredFeed<String>(
            provider: provider,
            controller: (ref) => ref.read(provider.notifier),
            loadingBuilder: (_) => const Text('profile-loader'),
            loadItems: (_, ids) => [for (final id in ids) 'work-$id'],
            matchesFilter: (item, query) => item.contains(query),
            sliverBuilder: (_, items, _) => SliverList.list(
              children: [for (final item in items) Text(item)],
            ),
            scrollKey: const PageStorageKey('profile-filtered-test'),
            restorationId: 'profile-filtered-test',
            filterKeyPrefix: 'profile-filtered-test',
            localFilter: localFilter,
            isNested: false,
            deferredCache: false,
          ),
        ),
      );

      await tester.pumpWidget(buildFeed());
      await tester.pumpAndSettle();
      expect(find.byType(FeedEmpty), findsOneWidget);
      expect(
        find.ancestor(
          of: find.byType(FeedEmpty),
          matching: find.byType(StateFade),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(FeedEmpty),
          matching: find.byType(StateFade),
        ),
        findsOneWidget,
      );

      // Non-empty feed with non-matching localFilter also avoids double StateFade.
      await tester.pumpWidget(buildFeed(localFilter: 'nomatch'));
      container
          .read(provider.notifier)
          .emit(
            const PagedFeedState(
              ids: [1, 2],
              initialPhase: FeedPhase.idle,
              exhausted: true,
            ),
          );
      await tester.pumpAndSettle();
      expect(find.byType(FeedEmpty), findsOneWidget);
      expect(
        find.ancestor(
          of: find.byType(FeedEmpty),
          matching: find.byType(StateFade),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(FeedEmpty),
          matching: find.byType(StateFade),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'RankingPodiumSkeleton matches compact and wide layouts without overflow',
    (tester) async {
      for (final (size, key) in const [
        (Size(390, 844), Key('ranking-podium-skeleton-compact')),
        (Size(900, 800), Key('ranking-podium-skeleton-wide')),
        (Size(700, 360), Key('ranking-podium-skeleton-compact')),
      ]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          _app(
            const RankingPodiumSkeleton(label: 'loading'),
            reduce: true,
            size: size,
          ),
        );
        await tester.pump();
        expect(find.byKey(key), findsOneWidget);
        expect(find.byType(FuncSkeleton), findsOneWidget);
        expect(tester.takeException(), isNull);
        expect(
          RankingPodiumSliver.geometryFor(size.width - 28).wide,
          size.width >= 708,
        );
      }
    },
  );
}
