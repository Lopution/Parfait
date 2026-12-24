import 'dart:async';

import 'package:parfait/app/ui/ui.dart';

import 'package:easy_refresh/easy_refresh.dart';
import 'package:flutter/rendering.dart' show ClipRectLayer;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:parfait/app/icons/ui_icons.dart';
import 'package:parfait/app/widgets/feed/feed_states.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/network/api_error.dart';
import 'package:parfait/core/user/follow_actions.dart';
import 'package:parfait/core/user/follow_store.dart';
import 'package:parfait/core/user/user_detail_controller.dart';
import 'package:parfait/core/user/user_entity.dart';
import 'package:parfait/core/user/user_store.dart';
import 'package:parfait/features/profile/profile_header_delegate.dart';
import 'package:parfait/features/profile/profile_novel_feed.dart';
import 'package:parfait/features/profile/profile_skeleton.dart';
import 'package:parfait/features/profile/profile_wide_header.dart'
    show ProfileMinHeightTabBox;
import 'package:parfait/features/profile/user_page.dart';

import 'helpers/api_responses.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/localized_app.dart';
import 'helpers/platform_channels.dart';
import 'helpers/profile_world.dart';
import 'helpers/prompt_host.dart';
import 'helpers/recording_outbound_url_opener.dart';
import 'helpers/view_size.dart';

class _MeasuredProfileHeader extends StatefulWidget {
  const _MeasuredProfileHeader({required this.delegateFor});

  final ReplicaProfileHeaderDelegate Function(
    double? expandedExtent,
    ValueChanged<double> onMeasured,
  )
  delegateFor;

  @override
  State<_MeasuredProfileHeader> createState() => _MeasuredProfileHeaderState();
}

class _MeasuredProfileHeaderState extends State<_MeasuredProfileHeader> {
  double? _extent;

  @override
  Widget build(BuildContext context) {
    final delegate = widget.delegateFor(_extent, (extent) {
      if (_extent == null || (extent - _extent!).abs() > 0.5) {
        setState(() => _extent = extent);
      }
    });
    return SliverPersistentHeader(pinned: true, delegate: delegate);
  }
}

Future<void> _pumpProfile(
  WidgetTester tester,
  ProviderContainer container, {
  int userId = 42,
}) async {
  await tester.pumpWidget(
    localizedApp(
      container: container,
      builder: promptHostBuilder,
      home: UserPage(userId: userId),
    ),
  );
  await tester.pumpAndSettle();
}

List<String> _tabLabels(WidgetTester tester) =>
    tester.widget<ParfaitTabBar>(find.byType(ParfaitTabBar)).labels;

int _selectedTabIndex(WidgetTester tester) =>
    tester.widget<ParfaitTabBar>(find.byType(ParfaitTabBar)).controller!.index;

Future<void> _pumpPushButton(
  WidgetTester tester,
  WidgetBuilder target, {
  ProviderContainer? container,
}) => tester.pumpWidget(
  localizedApp(
    container: container,
    builder: promptHostBuilder,
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => Navigator.of(
              context,
            ).push(MaterialPageRoute<void>(builder: target)),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  ),
);

void main() {
  test('detail and preview payloads normalize without losing profile data', () {
    final detail = UserEntity.fromDetailJson(_detailJson());
    final preview = UserEntity.fromPreviewJson({
      'user': {
        'id': 42,
        'name': 'Updated name',
        'account': 'updated',
        'profile_image_urls': {
          'medium': 'https://i.pximg.net/avatar-updated.png',
        },
        'is_followed': true,
      },
      'is_muted': false,
    });
    final merged = detail.merge(preview);

    expect(merged.name, 'Updated name');
    expect(merged.backgroundImageUrl, 'https://i.pximg.net/background.png');
    expect(merged.totalIllusts, 12);
    expect(merged.isFollowed, isTrue);
    expect(merged.hasDetail, isTrue);
  });

  test(
    'follow action exposes pending state and commits through the store',
    () async {
      final gate = Completer<void>();
      final repository = FollowApi()..gate = gate;
      final container = await makeProfileWorld(follows: repository);
      final userStore = container.read(userStoreProvider.notifier);
      userStore.mergeAll([sampleUser(42)]);

      final action = container.read(followActionsProvider).toggle(42);
      await Future<void>.delayed(Duration.zero);
      final pending = container.read(followStoreProvider)[42]!;
      expect(pending.isPending, isTrue);
      expect(pending.followed, isFalse);
      expect(container.read(userStoreProvider)[42]!.isFollowed, isNull);

      gate.complete();
      await action;
      expect(container.read(followStoreProvider)[42]!.followed, isTrue);
      expect(container.read(followStoreProvider)[42]!.isPending, isFalse);
      expect(container.read(userStoreProvider)[42]!.isFollowed, isTrue);
    },
  );

  test(
    'follow failure restores confirmed state and records the error',
    () async {
      final repository = FollowApi()..failure = failing(400);
      final container = await makeProfileWorld(follows: repository);
      final userStore = container.read(userStoreProvider.notifier);
      userStore.mergeAll([sampleUser(42)]);

      await container.read(followActionsProvider).toggle(42);
      final entry = container.read(followStoreProvider)[42]!;
      expect(entry.followed, isFalse);
      expect(entry.isPending, isFalse);
      expect(entry.error, isA<ApiHttpError>());
    },
  );

  test(
    'follow state and user entities are isolated when account changes',
    () async {
      final container = await makeProfileWorld(twoAccounts: true);
      final userStore = container.read(userStoreProvider.notifier);
      final follows = container.read(followStoreProvider.notifier);
      userStore.mergeAll([sampleUser(42)]);
      follows.observeRemote(42, followed: true, snapshotRevision: 0);

      await container.read(accountStoreProvider.notifier).switchAccount('200');
      await Future<void>.delayed(Duration.zero);

      expect(container.read(userStoreProvider), isEmpty);
      expect(container.read(followStoreProvider), isEmpty);
    },
  );

  test('a page of users lands its follow snapshots as one write', () async {
    final container = await makeProfileWorld();
    var writes = 0;
    container.listen(followStoreProvider, (_, _) => writes++);
    final users = [
      for (var id = 300; id < 330; id++)
        sampleUser(id).copyWith(isFollowed: id.isEven),
    ];

    container.read(userStoreProvider.notifier).mergeAll(users);
    expect(writes, 1);
    expect(container.read(followStoreProvider)[300]!.followed, isTrue);
    expect(container.read(followStoreProvider)[301], isNull);

    container.read(userStoreProvider.notifier).mergeAll(users);
    expect(writes, 1, reason: 'an unchanged page must not notify');
  });

  testWidgets("someone else's overflow mutes them, then offers the unmute", (
    tester,
  ) async {
    var muted = false;
    Widget app() => localizedApp(
      builder: promptHostBuilder,
      body: CustomScrollView(
        slivers: [
          _MeasuredProfileHeader(
            delegateFor: (extent, onMeasured) => ReplicaProfileHeaderDelegate(
              user: sampleUser(42),
              isMe: false,
              selectedTabIndex: 0,
              onShare: (_) {},
              isMuted: muted,
              onToggleMute: () => muted = !muted,
              expandedExtent: extent,
              onExpandedExtentMeasured: onMeasured,
            ),
          ),
        ],
      ),
    );
    await tester.pumpWidget(app());
    await tester.pump();
    await tester.tapAndSettle(find.byIcon(UiIcons.more));
    await tester.tapText('屏蔽作者');
    expect(muted, isTrue);

    await tester.pumpWidget(app());
    await tester.tapAndSettle(find.byIcon(UiIcons.more));
    expect(find.text('解除屏蔽作者'), findsOneWidget);
  });

  testWidgets('header back button stays mounted through the pop animation', (
    tester,
  ) async {
    await _pumpPushButton(
      tester,
      (_) => Scaffold(
        body: CustomScrollView(
          slivers: [
            _MeasuredProfileHeader(
              delegateFor: (extent, onMeasured) => ReplicaProfileHeaderDelegate(
                user: sampleUser(42),
                isMe: true,
                selectedTabIndex: 0,
                onShare: (_) {},
                expandedExtent: extent,
                onExpandedExtentMeasured: onMeasured,
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 1000)),
          ],
        ),
      ),
    );
    await tester.tapText('open');
    expect(find.byType(ParfaitBackButton), findsOneWidget);

    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(ParfaitBackButton), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byType(ParfaitBackButton), findsNothing);
  });

  testWidgets(
    'stale profile error banner can be dismissed without hiding the snapshot',
    (tester) async {
      final repository = UserApi(detailFailure: offline);
      final container = await makeProfileWorld(users: repository);
      container.read(userStoreProvider.notifier).mergeAll([sampleUser(42)]);
      await _pumpProfile(tester, container);

      expect(find.byType(ParfaitInlineBanner), findsOneWidget);
      expect(
        find.byKey(const ValueKey('profile-stale-error-retry')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('profile-stale-error-dismiss')),
        findsOneWidget,
      );
      expect(find.text('ApiNetworkError(network error)'), findsNothing);
      expect(find.text('sample user'), findsOneWidget);

      await tester.tapAndSettle(
        find.byKey(const ValueKey('profile-stale-error-dismiss')),
      );

      expect(find.byType(ParfaitInlineBanner), findsNothing);
      expect(find.text('sample user'), findsOneWidget);
    },
  );

  testWidgets('work tabs follow the types a user has; each list shows its '
      'total', (tester) async {
    final repository = UserApi(
      detail: sampleUser(42).copyWith(
        totalIllusts: 12345,
        totalNovels: 3,
        totalNovelSeries: 2,
        hasDetail: true,
      ),
      works: [illustJson(1, width: 300, height: 400)],
    );
    final novels = answer(pageJson('novels', [novelJson(1)]));
    final container = await makeProfileWorld(
      users: repository,
      routes: {'/v1/user/novels': novels},
    );
    await _pumpProfile(tester, container);

    expect(_tabLabels(tester), ['插画', '小说', '收藏', '关注', '关于']);
    expect(find.text('共 1.2万 件'), findsOneWidget);
    await tester.tapText('收藏');
    expect(find.byKey(const ValueKey('profile-filter-restrict')), findsNothing);
    expect(find.byKey(const ValueKey('profile-filter-tag')), findsNothing);
    expect(find.textContaining('共 '), findsNothing);
    await pickFilterMenu(tester, 'profile-filter-kind', '小说');
    expect(repository.requests, contains('novel-bookmarks:42:public:'));
    expect(find.byType(ProfileNovelFeed), findsOneWidget);
    await tester.tapText('插画');
    expect(find.byType(ChoiceChip), findsNothing);
    expect(repository.requests, contains('works:42:illust:first'));
    expect(find.byType(EasyRefresh), findsOneWidget);

    await tester.tapText('小说');
    expect(find.byType(ProfileNovelFeed), findsOneWidget);
    expect(find.text('共 3 件'), findsOneWidget);
    expect(_selectedTabIndex(tester), 1);
  });

  testWidgets('a profile without works opens on its first other tab', (
    tester,
  ) async {
    final repository = UserApi(
      detail: sampleUser(42).copyWith(hasDetail: true),
    );
    final container = await makeProfileWorld(users: repository);
    await _pumpProfile(tester, container);

    expect(_tabLabels(tester), ['收藏', '关注', '关于']);
    expect(_selectedTabIndex(tester), 0);
    expect(repository.requests, contains('bookmarks:42:public:'));
    expect(
      repository.requests.where((request) => request.startsWith('works:')),
      isEmpty,
    );
  });

  testWidgets('a tab that disappears on refresh falls back to the first', (
    tester,
  ) async {
    final repository = UserApi(
      detail: sampleUser(
        42,
      ).copyWith(totalIllusts: 2, totalManga: 2, hasDetail: true),
    );
    final container = await makeProfileWorld(users: repository);
    await _pumpProfile(tester, container);

    await tester.tapText('收藏');
    repository.detail = repository.detail.copyWith(totalNovels: 1);
    await container.read(userDetailControllerProvider(42).notifier).reload();
    await tester.pumpAndSettle();
    expect(_tabLabels(tester), ['插画', '漫画', '小说', '收藏', '关注', '关于']);
    expect(_selectedTabIndex(tester), 3);

    await tester.tapText('漫画');
    repository.detail = repository.detail.copyWith(totalManga: 0);
    await container.read(userDetailControllerProvider(42).notifier).reload();
    await tester.pumpAndSettle();
    expect(_tabLabels(tester), ['插画', '小说', '收藏', '关注', '关于']);
    expect(_selectedTabIndex(tester), 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a pending profile shows the skeleton and the back button leaves',
    (tester) async {
      final gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      final container = await makeProfileWorld(
        users: UserApi()..detailGate = gate,
      );

      await _pumpPushButton(
        tester,
        (_) => const UserPage(userId: 42),
        container: container,
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump();

      expect(find.byType(ProfileSkeleton), findsOneWidget);
      expect(find.byType(FeedEmpty), findsNothing);
      expect(find.byType(FeedLoading), findsNothing);
      expect(find.byType(ParfaitBackButton), findsOneWidget);

      await tester.tap(find.byType(ParfaitBackButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(UserPage), findsNothing);

      gate.complete();
      await tester.pump();
    },
  );

  testWidgets('profile social links open, report failures, and copy', (
    tester,
  ) async {
    final opener = RecordingOutboundUrlOpener();
    final clipboardWrites = <String>[];
    mockMethodChannel(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboardWrites.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    final user = sampleUser(42).copyWith(
      webpage: 'https://example.test/portfolio',
      twitterUrl: 'https://social.test/sample',
      pawooUrl: 'https://pawoo.test/sample',
    );
    final container = await makeProfileWorld(
      users: UserApi(detail: user),
      outboundUrlOpener: opener,
    );
    await _pumpProfile(tester, container);
    await tester.tapAndSettle(
      find.descendant(
        of: find.byType(ParfaitTabBar),
        matching: find.text('关于'),
      ),
    );
    Future<void> tapKey(String key) async {
      final finder = find.byKey(ValueKey(key));
      await tester.ensureVisible(finder);
      await tester.tapAndSettle(finder);
    }

    await tapKey('profile-link-open-website');
    expect(opener.urls, contains('https://example.test/portfolio'));

    opener.error = StateError('no activity');
    await tapKey('profile-link-open-twitter');
    expect(find.textContaining('无法打开链接'), findsOneWidget);

    await tapKey('profile-link-copy-pawoo');
    expect(clipboardWrites, contains('https://pawoo.test/sample'));
  });

  testWidgets(
    'profile header and pinned tabs render cleanly at 2.0x text scale',
    (tester) async {
      final user = sampleUser(42).copyWith(
        totalFollowUsers: 120,
        totalMyPixivUsers: 12,
        totalIllusts: 4,
        totalManga: 2,
        totalNovels: 1,
        hasDetail: true,
      );
      for (final size in const [Size(390, 844), Size(1024, 768)]) {
        setViewSize(tester, size);
        final container = await makeProfileWorld(
          users: UserApi(
            detail: user,
            works: [illustJson(1, width: 300, height: 400)],
          ),
        );
        await tester.pumpWidget(
          localizedApp(
            container: container,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(2.0)),
              child: promptHostBuilder(context, child),
            ),
            home: const UserPage(userId: 42),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$size');
        expect(
          tester.getSize(find.byKey(const ValueKey('profile-tabs'))).height,
          greaterThan(56),
          reason: '$size',
        );
        if (size.width >= 840) {
          expect(
            tester
                .getSize(
                  find.byKey(const ValueKey('profile-stat-following-header')),
                )
                .height,
            greaterThanOrEqualTo(ParfaitSpacing.touchMin),
          );
        }
        await tester.pumpWidget(const SizedBox());
      }
    },
  );

  testWidgets(
    'ProfileMinHeightTabBox enforces minHeight without per-height rebuilds or idle clipping',
    (tester) async {
      var builds = 0;
      final childKey = GlobalKey();
      final child = RepaintBoundary(
        child: Builder(
          key: childKey,
          builder: (_) {
            builds++;
            return const SizedBox.expand();
          },
        ),
      );
      Widget host(double h) => Center(
        child: SizedBox(
          width: 300,
          height: h,
          child: ProfileMinHeightTabBox(child: child),
        ),
      );

      await tester.pumpWidget(host(300));
      expect(builds, 1);
      expect(tester.getSize(find.byKey(childKey)).height, 300);
      expect(tester.layers.whereType<ClipRectLayer>(), isEmpty);

      await tester.pumpWidget(host(220));
      expect(builds, 1);
      expect(tester.getSize(find.byKey(childKey)).height, 220);
      expect(tester.layers.whereType<ClipRectLayer>(), isEmpty);

      await tester.pumpWidget(host(100));
      expect(builds, 1);
      expect(
        tester.getSize(find.byKey(childKey)).height,
        ProfileMinHeightTabBox.minHeight,
      );
      expect(tester.layers.whereType<ClipRectLayer>(), isNotEmpty);
    },
  );
}

Map<String, dynamic> _detailJson() => {
  'user': {
    'id': 42,
    'name': 'sample user',
    'account': 'sample',
    'profile_image_urls': {'medium': 'https://i.pximg.net/avatar.png'},
    'comment': 'hello',
    'is_followed': false,
  },
  'profile': {
    'background_image_url': 'https://i.pximg.net/background.png',
    'total_follow_users': 4,
    'total_mypixiv_users': 3,
    'total_illusts': 12,
    'total_manga': 2,
    'total_novels': 1,
    'total_illust_bookmarks_public': 5,
    'total_illust_series': 1,
    'total_novel_series': 1,
  },
};
