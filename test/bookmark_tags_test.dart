import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parfait/core/bookmark/bookmark_models.dart';
import 'package:parfait/core/bookmark/bookmark_repository.dart';
import 'package:parfait/core/bookmark/bookmark_tags_controller.dart';
import 'package:parfait/core/network/api_error.dart';
import 'package:parfait/core/novel/novel_repository.dart';
import 'package:parfait/core/user/user_repository.dart';

import 'helpers/api_responses.dart';
import 'helpers/fake_account.dart';
import 'helpers/illust_fixtures.dart';
import 'helpers/profile_world.dart';

import 'package:parfait/app/ui/ui.dart';
import 'package:parfait/app/widgets/app_top_bar.dart';
import 'package:parfait/core/entity/illust_store.dart';
import 'package:parfait/core/paging/feed_snapshot_store.dart';
import 'package:parfait/core/profile/profile_feed_controller.dart';
import 'package:parfait/core/profile/profile_models.dart';
import 'package:parfait/features/profile/bookmark_tag_feed_page.dart';

import 'helpers/memory_feed_snapshot_store.dart';
import 'helpers/localized_app.dart';

/// Two bookmarked works with tags, for the bookmark tag feed, as
/// illustrations and as novels.
UserApi _users() => UserApi(
  bookmarks: [
    _illust(1, 'Blue Sky', [
      {'name': '空', 'translated_name': 'blue'},
    ]),
    _illust(2, 'Sakura', [
      {'name': '花'},
    ]),
  ],
  novelBookmarks: [
    {
      ...novelJson(1, title: 'Blue Sky'),
      'tags': [
        {'name': '空', 'translated_name': 'blue'},
      ],
    },
    {
      ...novelJson(2, title: 'Sakura'),
      'tags': [
        {'name': '花'},
      ],
    },
  ],
);

Map<String, dynamic> _illust(
  int id,
  String title,
  List<Map<String, dynamic>> tags,
) => {...illustJson(id, bookmarked: true), 'title': title, 'tags': tags};

Future<ProviderContainer> _makeContainer(
  UserApi users, [
  Map<String, ApiRoute> routes = const {},
]) => signedInApiContainer(
  PixivApi({...backgroundRoutes, ...users.routes, ...routes}).client,
  overrides: [
    feedSnapshotStoreProvider.overrideWithValue(MemoryFeedSnapshotStore()),
    illustStoreProvider.overrideWithValue(IllustStore()),
  ],
);

typedef _RecordedRequest = ({String method, Uri uri, Map<String, String> body});

typedef World = (ProviderContainer, List<_RecordedRequest>);

Future<World> _makeWorld(Map<String, Object> responses) async {
  final requests = <_RecordedRequest>[];
  final mock = MockClient((request) async {
    requests.add((
      method: request.method,
      uri: request.url,
      body: request.method == 'POST'
          ? Uri.splitQueryString(request.body)
          : const {},
    ));
    final response = responses['${request.method} ${request.url.path}'];
    if (response is int) return http.Response('', response);
    if (response is Map<String, dynamic>) return jsonResponse(response);
    return jsonResponse({'message': '', 'is_success': true});
  });
  return (await signedInApiContainer(mock), requests);
}

Future<(BookmarkRepository, List<_RecordedRequest>)> _bookmarkRepo([
  Map<String, Object> responses = const {},
]) async {
  final (container, requests) = await _makeWorld(responses);
  return (container.read(bookmarkRepositoryProvider), requests);
}

void main() {
  test('add with tags space-joins into a single tags[] field', () async {
    final (repository, requests) = await _bookmarkRepo();

    await repository.addIllust(
      42,
      BookmarkRestrict.private,
      tags: const ['illustration', 'オリジナル'],
    );

    expect(requests.single.uri.path, '/v2/illust/bookmark/add');
    expect(requests.single.body['illust_id'], '42');
    expect(requests.single.body['restrict'], 'private');
    expect(requests.single.body['tags[]'], 'illustration オリジナル');
  });

  test('fetchDetail parses illust bookmark_detail payload', () async {
    final (repository, requests) = await _bookmarkRepo({
      'GET /v2/illust/bookmark/detail': {
        'bookmark_detail': {
          'is_bookmarked': true,
          'restrict': 'private',
          'tags': [
            {'name': 'procreate', 'is_registered': true},
            {'name': 'らくがき', 'is_registered': false},
          ],
        },
      },
    });

    final detail = await repository.fetchDetail(
      const BookmarkKey(BookmarkEntityType.illust, 42),
    );

    expect(requests.single.uri.queryParameters['illust_id'], '42');
    expect(detail.isBookmarked, isTrue);
    expect(detail.restrict, BookmarkRestrict.private);
    expect(detail.tagNames, ['procreate', 'らくがき']);
    expect(detail.tags.first.isRegistered, isTrue);
    expect(detail.tags.last.isRegistered, isFalse);
  });

  test('fetchDetail dispatches the novel endpoint', () async {
    final (repository, requests) = await _bookmarkRepo({
      'GET /v2/novel/bookmark/detail': {
        'bookmark_detail': {
          'is_bookmarked': false,
          'restrict': 'public',
          'tags': <dynamic>[],
        },
      },
    });

    final detail = await repository.fetchDetail(
      const BookmarkKey(BookmarkEntityType.novel, 77),
    );

    expect(requests.single.uri.path, '/v2/novel/bookmark/detail');
    expect(requests.single.uri.queryParameters['novel_id'], '77');
    expect(detail.isBookmarked, isFalse);
    expect(detail.restrict, BookmarkRestrict.public);
    expect(detail.tags, isEmpty);
  });

  test('fetchUserTags pages with pinned identity parameters', () async {
    final (repository, requests) = await _bookmarkRepo({
      'GET /v1/user/bookmark-tags/illust': {
        'bookmark_tags': [
          {'name': 'procreate', 'count': 3},
          {'name': 'らくがき', 'count': 1},
        ],
        'next_url':
            'https://app-api.pixiv.net/v1/user/bookmark-tags/illust'
            '?user_id=100&restrict=private&offset=30',
      },
    });

    final page = await repository.fetchUserTags(
      100,
      entityType: BookmarkEntityType.illust,
      restrict: BookmarkRestrict.private,
    );

    expect(requests.single.uri.path, '/v1/user/bookmark-tags/illust');
    expect(requests.single.uri.queryParameters['user_id'], '100');
    expect(requests.single.uri.queryParameters['restrict'], 'private');
    expect(page.tags, [
      const UserBookmarkTag(name: 'procreate', count: 3),
      const UserBookmarkTag(name: 'らくがき', count: 1),
    ]);
    expect(page.nextUrl, isNotNull);
    expect(
      repository.validateUserTagsCursor(
        100,
        entityType: BookmarkEntityType.illust,
        restrict: BookmarkRestrict.private,
        cursor: page.nextUrl!,
      ),
      isTrue,
    );
  });

  test('validateUserTagsCursor rejects a mismatched restrict', () async {
    final (repository, _) = await _bookmarkRepo();
    expect(
      repository.validateUserTagsCursor(
        100,
        entityType: BookmarkEntityType.illust,
        restrict: BookmarkRestrict.public,
        cursor:
            'https://app-api.pixiv.net/v1/user/bookmark-tags/illust'
            '?user_id=100&restrict=private&offset=30',
      ),
      isFalse,
    );
  });

  test('fetchUserTags rejects a malformed payload', () async {
    final (repository, _) = await _bookmarkRepo({
      'GET /v1/user/bookmark-tags/novel': {'bookmark_tags': 'nope'},
    });
    await expectLater(
      repository.fetchUserTags(
        100,
        entityType: BookmarkEntityType.novel,
        restrict: BookmarkRestrict.public,
      ),
      throwsA(isA<ApiError>()),
    );
  });

  test('fetchBookmarks carries the tag parameter onto the wire', () async {
    final (container, requests) = await _makeWorld({
      'GET /v1/user/bookmarks/illust': {
        'illusts': <dynamic>[],
        'next_url': null,
      },
    });
    final repository = container.read(userRepositoryProvider);

    await repository.fetchBookmarks(
      100,
      restrict: UserRestrict.private,
      tag: 'procreate',
    );

    final query = requests.single.uri.queryParameters;
    expect(requests.single.uri.path, '/v1/user/bookmarks/illust');
    expect(query['tag'], 'procreate');
    expect(query['restrict'], 'private');
  });

  test('a bookmarks cursor pins the tag alongside restrict, for illusts and '
      'novels', () async {
    final (container, _) = await _makeWorld({});
    final users = container.read(userRepositoryProvider);
    final novels = container.read(novelRepositoryProvider);
    for (final kind in ['illust', 'novel']) {
      bool valid(String query, {String? tag}) {
        final cursor =
            'https://app-api.pixiv.net/v1/user/bookmarks/$kind'
            '?user_id=100&restrict=private$query&offset=30';
        return kind == 'illust'
            ? users.validateBookmarksCursor(
                100,
                restrict: UserRestrict.private,
                tag: tag,
                cursor: cursor,
              )
            : novels.validateUserBookmarksCursor(
                100,
                restrict: UserRestrict.private,
                tag: tag,
                cursor: cursor,
              );
      }

      expect(valid('&tag=procreate', tag: 'procreate'), isTrue, reason: kind);
      expect(
        valid('&tag=other', tag: 'procreate'),
        isFalse,
        reason: '$kind: a cursor from a different tag must not resume',
      );
      expect(
        valid(''),
        isTrue,
        reason: '$kind: untagged feeds keep accepting untagged cursors',
      );
    }
    // Neither list resumes from the other's cursor.
    expect(
      novels.validateUserBookmarksCursor(
        100,
        restrict: UserRestrict.private,
        cursor:
            'https://app-api.pixiv.net/v1/user/bookmarks/illust'
            '?user_id=100&restrict=private&offset=30',
      ),
      isFalse,
    );
  });

  test('userBookmarkTagsProvider pages via next_url', () async {
    final page = <String, dynamic>{
      'bookmark_tags': [
        {'name': 'a', 'count': 1},
      ],
      'next_url':
          'https://app-api.pixiv.net/v1/user/bookmark-tags/illust'
          '?user_id=100&restrict=public&offset=30',
    };
    final (container, requests) = await _makeWorld({
      'GET /v1/user/bookmark-tags/illust': page,
    });
    const query = (BookmarkEntityType.illust, BookmarkRestrict.public);

    final first = await container.read(userBookmarkTagsProvider(query).future);
    expect(first.tags.single.name, 'a');
    expect(first.hasMore, isTrue);

    // Second call serves the cursor URL — the mock keys on method+path, so a
    // paged response arrives through the same route.
    await container.read(userBookmarkTagsProvider(query).notifier).loadMore();
    final state = container.read(userBookmarkTagsProvider(query)).value!;
    expect(state.tags, hasLength(2));
    expect(requests, hasLength(2));
    expect(requests.last.uri.queryParameters['offset'], '30');

    // That page was the last: no further page is asked for.
    page['next_url'] = null;
    await container.read(userBookmarkTagsProvider(query).notifier).loadMore();
    await container.read(userBookmarkTagsProvider(query).notifier).loadMore();
    expect(
      container.read(userBookmarkTagsProvider(query)).value!.hasMore,
      isFalse,
    );
    expect(requests, hasLength(3));
  });

  group('bookmark tag feed page', () {
    testWidgets('bookmark tag filter only changes loaded works locally', (
      tester,
    ) async {
      for (final kind in BookmarkEntityType.values) {
        final repository = _users();
        final container = await _makeContainer(repository);

        await tester.pumpWidget(
          localizedApp(
            container: container,
            home: BookmarkTagFeedPage(
              tag: 'draw',
              kind: kind,
              restrict: BookmarkRestrict.private,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(repository.requests, [
          if (kind == BookmarkEntityType.novel)
            'novel-bookmarks:100:private:draw'
          else
            'bookmarks:100:private:draw',
        ]);
        if (kind == BookmarkEntityType.novel) {
          expect(find.text('小说 · 私密'), findsOneWidget);
        }

        final filter = find.byType(TextField);
        await tester.enterText(filter, 'BLUE');
        await tester.pump();
        expect(find.text('Blue Sky'), findsOneWidget, reason: kind.name);
        expect(find.text('Sakura'), findsNothing, reason: kind.name);
        expect(repository.requests, hasLength(1));

        await tester.enterText(filter, 'no matching work');
        await tester.pump();
        expect(find.text('已加载内容中无匹配'), findsOneWidget, reason: kind.name);
        expect(repository.requests, hasLength(1));

        await tester.enterText(filter, '');
        await tester.pump();
        expect(find.text('Blue Sky'), findsOneWidget, reason: kind.name);
        expect(find.text('Sakura'), findsOneWidget, reason: kind.name);
        expect(repository.requests, hasLength(1));
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('a novel filter that matches nothing keeps the list tail', (
      tester,
    ) async {
      var nextPages = 0;
      final container = await _makeContainer(_users(), {
        '/v1/user/bookmarks/novel': (request) {
          if (!request.url.queryParameters.containsKey('offset')) {
            return jsonResponse({
              'novels': [novelJson(1, title: 'Blue Sky')],
              'next_url': nextUrl(request, 30),
            });
          }
          // The next page fails once, then answers.
          return ++nextPages == 1
              ? failing(503)(request)
              : jsonResponse(
                  pageJson('novels', [novelJson(3, title: 'Blue Lagoon')]),
                );
        },
      });
      await tester.pumpWidget(
        localizedApp(
          container: container,
          home: const BookmarkTagFeedPage(
            tag: 'draw',
            kind: BookmarkEntityType.novel,
            restrict: BookmarkRestrict.private,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('加载更多失败'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'lagoon');
      await tester.pump();
      expect(find.text('已加载内容中无匹配'), findsOneWidget);
      // The failed tail stays below the centred empty state; scrolling to
      // it pages on and finds the match.
      expect(find.text('加载更多失败', skipOffstage: false), findsOneWidget);
      await tester.drag(find.text('已加载内容中无匹配'), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(find.text('Blue Lagoon'), findsOneWidget);
      expect(nextPages, 2);
    });

    test(
      'the untagged list and a tag spelled null keep apart snapshots',
      () async {
        final container = await _makeContainer(_users());
        String snapshotKey(String? tag) => container
            .read(
              profileIllustFeedProvider(
                ProfileFeedKey(
                  userId: 100,
                  kind: ProfileFeedKind.bookmarks,
                  bookmarkTag: tag,
                ),
              ).notifier,
            )
            .feedKey;

        expect(snapshotKey(null), isNot(snapshotKey('null')));
      },
    );

    testWidgets(
      'expands search bar preferred height at 2.0x and keeps resizeToAvoidBottomInset false',
      (tester) async {
        final container = await _makeContainer(_users());
        await tester.pumpWidget(
          localizedApp(
            container: container,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(2.0)),
              child: child!,
            ),
            home: const BookmarkTagFeedPage(
              tag: 'draw',
              restrict: BookmarkRestrict.public,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(
          tester
              .widget<ParfaitScaffold>(find.byType(ParfaitScaffold))
              .resizeToAvoidBottomInset,
          isFalse,
        );
        final bar = tester.widget<AppTopBar>(find.byType(AppTopBar));
        expect(bar.bottom!.preferredSize.height, greaterThan(60));
      },
    );

    testWidgets(
      'pads tail by keyboard viewInsets so bottom works scroll above IME',
      (tester) async {
        final users = UserApi(
          bookmarks: [
            for (var i = 1; i <= 16; i++) _illust(i, 'Work $i', const []),
          ],
        );
        final container = await _makeContainer(users);
        const keyboardHeight = 260.0;
        await tester.pumpWidget(
          localizedApp(
            container: container,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                viewInsets: const EdgeInsets.only(bottom: keyboardHeight),
              ),
              child: child!,
            ),
            home: const BookmarkTagFeedPage(
              tag: 'draw',
              restrict: BookmarkRestrict.public,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scrollable = tester.state<ScrollableState>(
          find.byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          ),
        );
        // Lazy masonry grids extend maxScrollExtent as lower tiles materialize.
        for (var step = 0; step < 5; step++) {
          scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
          await tester.pump();
        }
        await tester.pumpAndSettle();

        final viewportBottom = tester
            .getBottomLeft(find.byType(BookmarkTagFeedPage))
            .dy;
        final lastCardBottom = tester.getBottomLeft(find.text('Work 16')).dy;
        expect(
          lastCardBottom,
          lessThanOrEqualTo(viewportBottom - keyboardHeight),
        );
        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
