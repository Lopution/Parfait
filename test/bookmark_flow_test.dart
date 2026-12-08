import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parfait/core/bookmark/bookmark_actions.dart';
import 'package:parfait/core/bookmark/bookmark_models.dart';
import 'package:parfait/core/bookmark/bookmark_store.dart';
import 'package:parfait/core/entity/illust_entity.dart';
import 'package:parfait/core/entity/illust_store.dart';
import 'package:parfait/core/novel/novel_entity.dart';
import 'package:parfait/core/novel/novel_store.dart';
import 'package:parfait/core/settings/settings_controller.dart';
import 'package:parfait/core/user/user_entity.dart';

import 'helpers/api_responses.dart';
import 'helpers/bookmark_world.dart';
import 'helpers/fake_account.dart';
import 'helpers/illust_fixtures.dart';

class _RecordedRequest {
  _RecordedRequest(this.method, this.uri, this.body);

  final String method;
  final Uri uri;
  final Map<String, String> body;
}

/// HTTP transport recording bookmark calls; [gate] observes each request
/// and the response waits for the future it returns, to hold the pending
/// phase open.
class _BookmarkApiFixture {
  _BookmarkApiFixture({this.gate});

  final FutureOr<void> Function(_RecordedRequest request)? gate;

  final List<_RecordedRequest> requests = [];

  int addStatus = 200;
  int deleteStatus = 200;

  http.Client build() {
    return MockClient((request) async {
      final recorded = _RecordedRequest(
        request.method,
        request.url,
        Uri.splitQueryString(request.body),
      );
      requests.add(recorded);
      await gate?.call(recorded);
      final status = request.url.path.endsWith('/add')
          ? addStatus
          : deleteStatus;
      return jsonResponse({'message': '', 'is_success': status == 200}, status);
    });
  }
}

typedef World = (ProviderContainer, _BookmarkApiFixture);

Future<World> _makeWorld({
  FutureOr<void> Function(_RecordedRequest request)? gate,
  int addStatus = 200,
  int deleteStatus = 200,
}) async {
  final fixture = _BookmarkApiFixture(gate: gate)
    ..addStatus = addStatus
    ..deleteStatus = deleteStatus;
  final container = await signedInApiContainer(fixture.build());
  return (container, fixture);
}

void main() {
  test(
    'short press sends exactly one public add and confirms (R3/R4)',
    () async {
      final (container, fixture) = await _makeWorld();
      const key = BookmarkKey(BookmarkEntityType.illust, 42);

      await container.read(bookmarkActionsProvider).toggle(key);

      expect(fixture.requests, hasLength(1));
      expect(fixture.requests.single.uri.path, '/v2/illust/bookmark/add');
      expect(fixture.requests.single.body['illust_id'], '42');
      expect(fixture.requests.single.body['restrict'], 'public');
      expect(container.read(bookmarkStoreProvider)[key]!.bookmarked, isTrue);
      expect(container.read(bookmarkStoreProvider)[key]!.isPending, isFalse);
    },
  );

  test('short press on a bookmarked work sends delete (R6)', () async {
    final (container, fixture) = await _makeWorld();
    const key = BookmarkKey(BookmarkEntityType.illust, 42);
    container
        .read(bookmarkStoreProvider.notifier)
        .observeRemote(key, bookmarked: true, snapshotRevision: 0);

    await container.read(bookmarkActionsProvider).toggle(key);

    // A remote observation carries no tags, so the detail is read first —
    // Undo needs the visibility and tags the delete removes.
    expect(fixture.requests.map((r) => r.uri.path), [
      '/v2/illust/bookmark/detail',
      '/v1/illust/bookmark/delete',
    ]);
    expect(fixture.requests.last.body['illust_id'], '42');
    expect(container.read(bookmarkStoreProvider)[key]!.bookmarked, isFalse);
  });

  test('the shown value flips before the server answers', () async {
    final inFlight = Completer<void>();
    final release = Completer<void>();
    final (container, fixture) = await _makeWorld(
      gate: (_) {
        if (!inFlight.isCompleted) inFlight.complete();
        return release.future;
      },
    );
    const key = BookmarkKey(BookmarkEntityType.illust, 7);

    final action = container.read(bookmarkActionsProvider).toggle(key);
    final entry = container.read(bookmarkStoreProvider)[key]!;
    expect(entry.shown, isTrue, reason: 'flipped on the tap itself');
    expect(entry.bookmarked, isFalse, reason: 'not confirmed yet');
    await inFlight.future;
    expect(container.read(bookmarkStoreProvider)[key]!.isPending, isTrue);

    release.complete();
    await action;
    final settled = container.read(bookmarkStoreProvider)[key]!;
    expect(settled.bookmarked, isTrue);
    expect(settled.wish, isNull);
  });

  test('failure restores the confirmed icon and surfaces error (R5)', () async {
    // 403 is a business rejection: connectivity-class failures enqueue for
    // replay instead (see action_replay_test), so the visible-failure path
    // is exercised with a status the queue cannot fix.
    final (container, _) = await _makeWorld(addStatus: 403);
    const key = BookmarkKey(BookmarkEntityType.illust, 8);

    await container.read(bookmarkActionsProvider).toggle(key);

    final entry = container.read(bookmarkStoreProvider)[key]!;
    expect(entry.bookmarked, isFalse);
    expect(entry.shown, isFalse, reason: 'rolled back');
    expect(entry.isPending, isFalse);
    expect(entry.error, isNotNull);
  });

  test('a failure the user already tapped away from stays silent', () async {
    final release = Completer<void>();
    final (container, fixture) = await _makeWorld(
      addStatus: 403,
      gate: (_) => release.future,
    );
    const key = BookmarkKey(BookmarkEntityType.illust, 8);
    final actions = container.read(bookmarkActionsProvider);

    final add = actions.toggle(key);
    await actions.toggle(key);
    expect(container.read(bookmarkStoreProvider)[key]!.shown, isFalse);
    release.complete();
    await add;

    final entry = container.read(bookmarkStoreProvider)[key]!;
    expect(entry.shown, isFalse);
    expect(entry.error, isNull);
    expect(fixture.requests, hasLength(1));
  });

  group('rapid taps settle on the last one, one request at a time', () {
    const key = BookmarkKey(BookmarkEntityType.illust, 9);

    Future<(ProviderContainer, _BookmarkApiFixture, Completer<void>)>
    heldWorld() async {
      final release = Completer<void>();
      final (container, fixture) = await _makeWorld(
        gate: (request) =>
            request.uri.path.endsWith('/add') ? release.future : null,
      );
      return (container, fixture, release);
    }

    test('an odd number of taps sends only the first request', () async {
      final (container, fixture, release) = await heldWorld();
      final actions = container.read(bookmarkActionsProvider);
      final shown = <bool>[];
      container.listen(
        bookmarkStoreProvider.select((state) => state[key]?.shown),
        (_, next) => shown.add(next!),
      );

      final first = actions.toggle(key);
      await actions.toggle(key);
      await actions.toggle(key);
      release.complete();
      await first;

      expect(fixture.requests.map((r) => r.uri.path), [
        '/v2/illust/bookmark/add',
      ]);
      expect(shown, [true, false, true], reason: 'one flip per tap, no jump');
      expect(container.read(bookmarkStoreProvider)[key]!.bookmarked, isTrue);
    });

    test('an even number of taps follows up once the first answers', () async {
      final (container, fixture, release) = await heldWorld();
      final actions = container.read(bookmarkActionsProvider);

      final first = actions.toggle(key);
      await actions.toggle(key);
      await Future<void>.delayed(Duration.zero);
      expect(fixture.requests, hasLength(1), reason: 'never two in flight');
      release.complete();
      await first;

      expect(fixture.requests.map((r) => r.uri.path), [
        '/v2/illust/bookmark/add',
        '/v1/illust/bookmark/delete',
      ]);
      final entry = container.read(bookmarkStoreProvider)[key]!;
      expect(entry.bookmarked, isFalse);
      expect(entry.shown, isFalse);
      expect(entry.wish, isNull);
    });

    test('tapping back mid-delete keeps a private bookmark private', () async {
      final release = Completer<void>();
      final (container, fixture) = await _makeWorld(
        gate: (request) =>
            request.uri.path.endsWith('/delete') ? release.future : null,
      );
      final actions = container.read(bookmarkActionsProvider);
      await actions.addWithRestrict(
        key,
        BookmarkRestrict.private,
        tags: const ['cat'],
      );

      final delete = actions.toggle(key);
      await actions.toggle(key);
      release.complete();
      await delete;

      expect(fixture.requests.map((r) => r.uri.path), [
        '/v2/illust/bookmark/add',
        '/v1/illust/bookmark/delete',
        '/v2/illust/bookmark/add',
      ]);
      expect(fixture.requests.last.body['restrict'], 'private');
      expect(fixture.requests.last.body['tags[]'], 'cat');
      expect(container.read(bookmarkStoreProvider)[key]!.bookmarked, isTrue);
    });
  });

  test('sheet confirm sends the chosen restrict (R3)', () async {
    final (container, fixture) = await _makeWorld();
    const key = BookmarkKey(BookmarkEntityType.illust, 10);

    await container
        .read(bookmarkActionsProvider)
        .addWithRestrict(key, BookmarkRestrict.private);

    expect(fixture.requests.single.uri.path, '/v2/illust/bookmark/add');
    expect(fixture.requests.single.body['restrict'], 'private');
    expect(
      container.read(bookmarkStoreProvider)[key]!.restrict,
      BookmarkRestrict.private,
    );
  });

  test(
    'feed merge gates a stale snapshot behind a local confirmation (R2)',
    () async {
      final (container, _) = await _makeWorld();
      const key = BookmarkKey(BookmarkEntityType.illust, 11);
      final store = container.read(illustStoreProvider);

      // Entity arrives unbookmarked and merges before any local action.
      store.mergeAll([_entity(11, bookmarked: false)]);
      expect(store.get(11)!.isBookmarked, isFalse);

      // Local add confirms at revision R; a refetch that STARTED before R
      // must not clear it.
      final staleRevision = store.revisionNow();
      await container.read(bookmarkActionsProvider).toggle(key);
      store.mergeAll([
        _entity(11, bookmarked: false),
      ], snapshotRevision: staleRevision);
      expect(container.read(bookmarkStoreProvider)[key]!.bookmarked, isTrue);
      expect(
        store.get(11)!.isBookmarked,
        isTrue,
        reason: 'entity payload follows the canonical store',
      );

      // A refetch started after the confirmation is fresh and applies.
      store.mergeAll([
        _entity(11, bookmarked: false),
      ], snapshotRevision: store.revisionNow());
      expect(container.read(bookmarkStoreProvider)[key]!.bookmarked, isFalse);
    },
  );

  test(
    'novel toggle hits the novel endpoints and mirrors to the store',
    () async {
      final (container, fixture) = await _makeWorld();
      const key = BookmarkKey(BookmarkEntityType.novel, 77);
      // Bind onConfirmed (owned by illustStoreProvider) and seed the entity.
      container.read(illustStoreProvider);
      container.read(novelStoreProvider.notifier).mergeAll([_novel(77)]);

      await container.read(bookmarkActionsProvider).toggle(key);
      expect(fixture.requests.single.uri.path, '/v2/novel/bookmark/add');
      expect(fixture.requests.single.body['novel_id'], '77');
      expect(fixture.requests.single.body['restrict'], 'public');
      expect(container.read(novelStoreProvider)[77]!.isBookmarked, isTrue);

      await container.read(bookmarkActionsProvider).toggle(key);
      expect(fixture.requests.last.uri.path, '/v1/novel/bookmark/delete');
      expect(fixture.requests.last.body['novel_id'], '77');
      expect(container.read(novelStoreProvider)[77]!.isBookmarked, isFalse);
    },
  );

  test('addWithRestrict sends tags[] and stores them on the entry', () async {
    final (container, fixture) = await _makeWorld();
    const key = BookmarkKey(BookmarkEntityType.illust, 20);

    await container
        .read(bookmarkActionsProvider)
        .addWithRestrict(
          key,
          BookmarkRestrict.private,
          tags: const ['procreate', 'らくがき'],
        );

    expect(fixture.requests.single.body['tags[]'], 'procreate らくがき');
    final entry = container.read(bookmarkStoreProvider)[key]!;
    expect(entry.bookmarked, isTrue);
    expect(entry.restrict, BookmarkRestrict.private);
    expect(entry.tags, ['procreate', 'らくがき']);
  });

  test('delete clears the confirmed tags', () async {
    final (container, _) = await _makeWorld();
    const key = BookmarkKey(BookmarkEntityType.illust, 21);
    final actions = container.read(bookmarkActionsProvider);

    await actions.addWithRestrict(
      key,
      BookmarkRestrict.public,
      tags: const ['tag-a'],
    );
    await actions.toggle(key); // bookmarked → delete

    final entry = container.read(bookmarkStoreProvider)[key]!;
    expect(entry.bookmarked, isFalse);
    expect(entry.tags, isEmpty);
  });

  test('remote snapshots never touch the confirmed tags', () async {
    final (container, _) = await _makeWorld();
    const key = BookmarkKey(BookmarkEntityType.illust, 22);

    await container
        .read(bookmarkActionsProvider)
        .addWithRestrict(key, BookmarkRestrict.public, tags: const ['tag-a']);

    container
        .read(bookmarkStoreProvider.notifier)
        .observeRemote(
          key,
          bookmarked: true,
          snapshotRevision: container
              .read(bookmarkStoreProvider.notifier)
              .revisionNow(),
        );

    expect(container.read(bookmarkStoreProvider)[key]!.tags, ['tag-a']);
  });

  test('novel feed merge cannot erase a pending local bookmark', () async {
    final inFlight = Completer<void>();
    final (container, fixture) = await _makeWorld(
      gate: (_) {
        if (!inFlight.isCompleted) inFlight.complete();
      },
    );
    const key = BookmarkKey(BookmarkEntityType.novel, 78);
    container.read(illustStoreProvider);
    final novels = container.read(novelStoreProvider.notifier);
    novels.mergeAll([_novel(78)]);

    final action = container.read(bookmarkActionsProvider).toggle(key);
    await inFlight.future;

    // A feed snapshot landing mid-mutation must not apply over the pending op.
    novels.mergeAll([_novel(78, bookmarked: false)]);
    expect(
      container.read(bookmarkStoreProvider)[key]!.isPending,
      isTrue,
      reason: 'snapshot gated behind the pending mutation',
    );

    await action;
    expect(container.read(bookmarkStoreProvider)[key]!.bookmarked, isTrue);
    expect(container.read(novelStoreProvider)[78]!.isBookmarked, isTrue);
  });

  group('BookmarkActions undo snapshot', () {
    const key = BookmarkKey(BookmarkEntityType.illust, 1);

    Future<(ProviderContainer, BookmarkApi)> world() async {
      final repository = BookmarkApi();
      return (await bookmarkWorld(repository), repository);
    }

    test('an add confirmed here is its own snapshot — no lookup', () async {
      final (container, repository) = await world();
      final actions = container.read(bookmarkActionsProvider);
      await actions.addWithRestrict(
        key,
        BookmarkRestrict.private,
        tags: const ['a', 'b'],
      );
      repository.detailFailure = failing(500);

      await actions.toggle(key);
      await actions.toggle(key);

      expect(repository.deletes, [1]);
      final (_, restrict, tags) = repository.adds.last;
      expect(restrict, 'private');
      expect(tags, ['a', 'b']);
    });

    test(
      'a remotely observed bookmark is read from the server first',
      () async {
        final (container, repository) = await world();
        container
            .read(bookmarkStoreProvider.notifier)
            .observeRemote(
              key,
              bookmarked: true,
              restrict: BookmarkRestrict.private,
            );
        repository.detail = const BookmarkDetail(
          isBookmarked: true,
          restrict: BookmarkRestrict.private,
          tags: [
            BookmarkTagFacet(name: 'kept', isRegistered: true),
            BookmarkTagFacet(name: 'suggested', isRegistered: false),
          ],
        );
        final actions = container.read(bookmarkActionsProvider);

        await actions.toggle(key);
        await actions.toggle(key);

        expect(repository.deletes, [1]);
        final (_, restrict, tags) = repository.adds.single;
        expect(restrict, 'private');
        expect(tags, ['kept']);
      },
    );

    test(
      'an unreadable original still deletes, and comes back public',
      () async {
        final (container, repository) = await world();
        container
            .read(bookmarkStoreProvider.notifier)
            .observeRemote(key, bookmarked: true);
        repository.detailFailure = failing(500);
        final actions = container.read(bookmarkActionsProvider);

        await actions.toggle(key);
        expect(repository.deletes, [1]);
        expect(container.read(bookmarkStoreProvider)[key]!.bookmarked, isFalse);

        await actions.toggle(key);
        expect(repository.adds.single.$2, 'public');
      },
    );

    test(
      'fresh toggle applies defaultBookmarkRestrict and bookmarkAttachWorkTags without overriding undo restore',
      () async {
        final repository = BookmarkApi();
        final container = await bookmarkWorld(repository);
        addTearDown(container.dispose);
        await container.read(settingsProvider.future);
        await container
            .read(settingsProvider.notifier)
            .patch(
              (s) => s.copyWith(
                defaultBookmarkRestrict: BookmarkRestrict.private,
                bookmarkAttachWorkTags: true,
              ),
            );
        final entity = parseIllust({
          ...illustJson(1),
          'tags': [
            for (var i = 1; i <= 12; i++) {'name': 'tag$i'},
          ],
        });
        container.read(illustStoreProvider).mergeAll([entity]);
        final actions = container.read(bookmarkActionsProvider);

        await actions.toggle(key);
        expect(repository.adds.single.$2, 'private');
        expect(repository.adds.single.$3, [
          for (var i = 1; i <= 10; i++) 'tag$i',
        ]);

        // Unbookmark then re-add restores removed state rather than duplicating defaults.
        await actions.toggle(key);
        await actions.toggle(key);
        expect(repository.adds.last.$2, 'private');
        expect(repository.adds.last.$3, [
          for (var i = 1; i <= 10; i++) 'tag$i',
        ]);
      },
    );
  });
}

IllustEntity _entity(int id, {required bool bookmarked}) =>
    parseIllust(illustJson(id, bookmarked: bookmarked));

NovelEntity _novel(int id, {bool bookmarked = false}) => NovelEntity(
  id: id,
  title: 'novel $id',
  caption: '',
  user: const UserEntity(id: 8, name: 'author', account: 'author'),
  tags: const [],
  textLength: 0,
  contentVersion: 'v$id',
  paragraphs: const [],
  isBookmarked: bookmarked,
);
