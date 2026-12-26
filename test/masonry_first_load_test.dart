import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/app/motion/motion_tokens.dart';
import 'package:parfait/app/motion/state_fade.dart';
import 'package:parfait/app/ui/theme/parfait_theme_data.dart';
import 'package:parfait/app/widgets/feed/feed_states.dart';
import 'package:parfait/app/widgets/skeleton/func_skeleton.dart';
import 'package:parfait/core/paging/paged_feed_controller.dart';
import 'package:parfait/features/ranking/ranking_podium.dart';
import 'package:parfait/features/ranking/ranking_podium_skeleton.dart';
import 'package:parfait/l10n/app_localizations.dart';

class _FeedStateBox extends Notifier<AsyncValue<PagedFeedState>> {
  @override
  AsyncValue<PagedFeedState> build() => const AsyncLoading();

  void emit(AsyncValue<PagedFeedState> next) => state = next;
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
