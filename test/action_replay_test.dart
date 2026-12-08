import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:parfait/core/actionqueue/action_bootstrap.dart';
import 'package:parfait/core/actionqueue/action_models.dart';
import 'package:parfait/core/actionqueue/action_store.dart';
import 'package:parfait/core/auth/account.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/bookmark/bookmark_actions.dart';
import 'package:parfait/core/bookmark/bookmark_models.dart';
import 'package:parfait/core/bookmark/bookmark_store.dart';
import 'package:parfait/core/mutation/mutation_models.dart';
import 'package:parfait/core/network/compat/network_contracts.dart';
import 'package:parfait/core/network/network_restore_signal.dart';
import 'package:parfait/core/user/follow_actions.dart';
import 'package:parfait/core/user/follow_store.dart';

import 'helpers/action_store_faults.dart';
import 'helpers/fake_account.dart';

QueuedMutationApi _mutationFixture() => QueuedMutationApi((url) {
  final path = url.path;
  if (path.contains('follow')) return 'follow';
  if (path.contains('novel')) return 'novel';
  return 'illust';
});

typedef _World = ({
  ProviderContainer container,
  QueuedMutationApi fixture,
  ActionStore store,
});

/// [coldStartPump] reads the pump before the accounts load, the way
/// `ParfaitApp.initState` does at process start.
Future<_World> _makeWorld({
  QueuedMutationApi? fixture,
  ActionStore? store,
  bool coldStartPump = false,
}) async {
  final resolvedFixture = fixture ?? _mutationFixture();
  final resolvedStore = store ?? InMemoryActionStore();
  final container = await signedInApiContainer(
    resolvedFixture.build(),
    others: const [Account(id: '200', userId: 200, name: 'second')],
    overrides: [actionStoreProvider.overrideWithValue(resolvedStore)],
    awaitAccounts: !coldStartPump,
  );
  if (coldStartPump) {
    container.read(actionQueuePumpProvider);
    await container.read(accountStoreProvider.future);
  }
  return (container: container, fixture: resolvedFixture, store: resolvedStore);
}

const _illustKey = BookmarkKey(BookmarkEntityType.illust, 42);

void main() {
  test(
    'offline bookmark add queues the intent and keeps the pending entry',
    () async {
      final world = await _makeWorld();
      world.fixture.failures['illust'] = http.ClientException('offline');

      await world.container.read(bookmarkActionsProvider).toggle(_illustKey);

      final entry = world.container.read(bookmarkStoreProvider)[_illustKey]!;
      expect(entry.isPending, isTrue);
      expect(entry.isQueued, isTrue);
      expect(entry.bookmarked, isFalse, reason: 'confirmed value unchanged');
      expect(entry.shown, isTrue, reason: 'the wish stays shown');
      expect(entry.error, isNull);

      final rows = await world.store.listFor('100');
      expect(rows, hasLength(1));
      expect(rows.single.type, ActionTypes.bookmarkAdd);
      expect(rows.single.dedupeKey, 'bookmark:illust:42');
    },
  );

  test('a tap on a queued bookmark takes the intent back', () async {
    final world = await _makeWorld();
    world.fixture.failures['illust'] = http.ClientException('offline');
    final actions = world.container.read(bookmarkActionsProvider);

    await actions.toggle(_illustKey);
    await actions.toggle(_illustKey);

    final entry = world.container.read(bookmarkStoreProvider)[_illustKey]!;
    expect(entry.shown, isFalse);
    expect(entry.isPending, isFalse);
    expect(entry.error, isNull);
    expect(await world.store.listFor('100'), isEmpty);

    world.fixture.failures.remove('illust');
    await world.container.read(actionQueueProvider).drain('100');
    expect(world.fixture.requests, hasLength(1), reason: 'nothing replays');
  });

  test(
    'connectivity failures and 5xx queue a bookmark, others fail visibly',
    () async {
      for (final (name, failure, status, queued) in [
        (
          'ladder exhaustion',
          const NetworkFailureException(NetworkFailureKind.connect),
          null,
          true,
        ),
        (
          'secure resolver failure',
          const SecureResolutionException('all DoH endpoints failed'),
          null,
          true,
        ),
        ('resolver timeout', TimeoutException('lookup timed out'), null, true),
        ('503', null, 503, true),
        (
          'certificate mismatch',
          const NetworkFailureException(NetworkFailureKind.certificateMismatch),
          null,
          false,
        ),
        ('business rejection', null, 403, false),
      ]) {
        final world = await _makeWorld();
        if (failure != null) world.fixture.failures['illust'] = failure;
        if (status != null) world.fixture.statuses['illust'] = status;

        await world.container.read(bookmarkActionsProvider).toggle(_illustKey);

        final entry = world.container.read(bookmarkStoreProvider)[_illustKey]!;
        expect(entry.isPending, queued, reason: name);
        expect(entry.error, queued ? isNull : isNotNull, reason: name);
        final rows = await world.store.listFor('100');
        expect(rows.map((row) => row.type), [
          if (queued) ActionTypes.bookmarkAdd,
        ], reason: name);
      }
    },
  );

  test(
    'replay commits the still-pending bookmark through the repository',
    () async {
      final world = await _makeWorld();
      world.fixture.failures['illust'] = http.ClientException('offline');

      await world.container.read(bookmarkActionsProvider).toggle(_illustKey);
      expect(world.fixture.requests, hasLength(1));

      world.fixture.failures.remove('illust');
      final queue = world.container.read(actionQueueProvider);
      await queue.drain('100');

      expect(world.fixture.requests, hasLength(2));
      expect(world.fixture.requests.last.url.path, '/v2/illust/bookmark/add');
      final entry = world.container.read(bookmarkStoreProvider)[_illustKey]!;
      expect(entry.bookmarked, isTrue);
      expect(entry.isPending, isFalse);
      expect(await world.store.listFor('100'), isEmpty);
      expect(queue.telemetry.replayed, 1);
    },
  );

  test('bookmark add replay carries restrict and the full tag set', () async {
    final world = await _makeWorld();
    world.fixture.failures['illust'] = http.ClientException('offline');

    await world.container
        .read(bookmarkActionsProvider)
        .addWithRestrict(
          _illustKey,
          BookmarkRestrict.private,
          tags: const ['tag-a', 'tag-b'],
        );
    world.fixture.failures.remove('illust');
    await world.container.read(actionQueueProvider).drain('100');

    final body = Uri.splitQueryString(world.fixture.requests.last.body);
    expect(body['restrict'], 'private');
    expect(body['tags[]'], 'tag-a tag-b');
  });

  test('restart merges a replayed bookmark without a pending op', () async {
    final store = InMemoryActionStore();
    final fixture = _mutationFixture()
      ..failures['illust'] = http.ClientException('offline');

    final first = await _makeWorld(fixture: fixture, store: store);
    await first.container.read(bookmarkActionsProvider).toggle(_illustKey);
    first.container.dispose();

    fixture.failures.remove('illust');
    final second = await _makeWorld(fixture: fixture, store: store);
    await second.container.read(actionQueueProvider).drain('100');

    final entry = second.container.read(bookmarkStoreProvider)[_illustKey]!;
    expect(entry.bookmarked, isTrue);
    expect(entry.isPending, isFalse);
    expect(entry.status, MutationStatus.idle);
  });

  test(
    'add-then-delete across a restart coalesces to the last intent',
    () async {
      final store = InMemoryActionStore();
      final fixture = _mutationFixture()
        ..failures['illust'] = http.ClientException('offline');

      final first = await _makeWorld(fixture: fixture, store: store);
      await first.container.read(bookmarkActionsProvider).toggle(_illustKey);
      first.container.dispose();

      final second = await _makeWorld(fixture: fixture, store: store);
      second.container
          .read(bookmarkStoreProvider.notifier)
          .observeRemote(_illustKey, bookmarked: true, snapshotRevision: 0);
      await second.container.read(bookmarkActionsProvider).toggle(_illustKey);

      var rows = await store.listFor('100');
      expect(rows, hasLength(1));
      expect(rows.single.type, ActionTypes.bookmarkDelete);

      fixture.failures.remove('illust');
      await second.container.read(actionQueueProvider).drain('100');
      expect(
        second.fixture.requests.last.url.path,
        '/v1/illust/bookmark/delete',
      );
      rows = await store.listFor('100');
      expect(rows, isEmpty);
    },
  );

  test(
    'offline follow and unfollow queue and replay into the confirmed state',
    () async {
      for (final (followed, type, path) in [
        (false, ActionTypes.followAdd, '/v1/user/follow/add'),
        (true, ActionTypes.followDelete, '/v1/user/follow/delete'),
      ]) {
        final world = await _makeWorld();
        world.container
            .read(followStoreProvider.notifier)
            .observeRemote(7, followed: followed, snapshotRevision: 0);
        world.fixture.failures['follow'] = http.ClientException('offline');

        await world.container.read(followActionsProvider).toggle(7);

        var entry = world.container.read(followStoreProvider)[7]!;
        expect(entry.isPending, isTrue, reason: type);
        expect(entry.followed, followed, reason: type);
        final rows = await world.store.listFor('100');
        expect(rows.single.type, type);
        expect(rows.single.dedupeKey, 'follow:7');

        world.fixture.failures.remove('follow');
        await world.container.read(actionQueueProvider).drain('100');

        expect(world.fixture.requests.last.url.path, path);
        entry = world.container.read(followStoreProvider)[7]!;
        expect(entry.followed, !followed, reason: type);
        expect(entry.isPending, isFalse, reason: type);
      }
    },
  );

  test('a network restore replays the queue inside its cooldown', () async {
    final world = await _makeWorld();
    world.container.read(actionQueuePumpProvider);
    world.fixture.failures['follow'] = http.ClientException('offline');
    await world.container.read(followActionsProvider).toggle(7);
    await world.container.read(actionQueueProvider).drain('100');
    final offlineRequests = world.fixture.requests.length;

    world.fixture.failures.remove('follow');
    world.container.read(networkRestoreSignalProvider.notifier)
      ..observe(offlineNetworkIdentity)
      ..observe('wifi');
    await pumpEventQueue();

    expect(world.fixture.requests, hasLength(offlineRequests + 1));
    expect(world.fixture.requests.last.url.path, '/v1/user/follow/add');
    expect(await world.store.listFor('100'), isEmpty);
  });

  test('a cold start drains once the account has loaded', () async {
    final store = InMemoryActionStore();
    final fixture = _mutationFixture()
      ..failures['follow'] = http.ClientException('offline');
    final first = await _makeWorld(fixture: fixture, store: store);
    await first.container.read(followActionsProvider).toggle(7);
    first.container.dispose();

    fixture.failures.remove('follow');
    await _makeWorld(fixture: fixture, store: store, coldStartPump: true);
    await pumpEventQueue();

    expect(fixture.requests.last.url.path, '/v1/user/follow/add');
    expect(await store.listFor('100'), isEmpty);
  });

  test('a switched-away account never replays under the next', () {
    fakeAsync((async) {
      late final _World world;
      unawaited(
        _makeWorld(coldStartPump: true).then((created) => world = created),
      );
      async.flushMicrotasks();
      world.fixture.failures['follow'] = http.ClientException('offline');
      unawaited(world.container.read(followActionsProvider).toggle(7));
      async.flushMicrotasks();
      final offlineRequests = world.fixture.requests.length;

      unawaited(
        world.container
            .read(accountStoreProvider.notifier)
            .switchAccount('200'),
      );
      world.fixture.failures.remove('follow');
      async.elapse(const Duration(minutes: 1));

      expect(world.fixture.requests, hasLength(offlineRequests));
      world.container.dispose();
    });
  });

  test('a replay goes out as its owner, else waits for it', () async {
    final store = FaultyActionStore(InMemoryActionStore());
    final world = await _makeWorld(store: store);
    world.container.read(actionQueuePumpProvider);
    final accounts = world.container.read(accountStoreProvider.notifier);
    world.fixture.failures['illust'] = http.ClientException('offline');
    await world.container.read(bookmarkActionsProvider).toggle(_illustKey);
    world.fixture.failures.remove('illust');
    final offlineRequests = world.fixture.requests.length;
    BookmarkEntry? entry() =>
        world.container.read(bookmarkStoreProvider)[_illustKey];

    // Past the parked check, before its request: the switch lands between.
    store.claimGate = Completer<void>();
    final replay = world.container.read(actionQueueProvider).drain('100');
    await pumpEventQueue();
    await accounts.switchAccount('200');
    store.claimGate!.complete();
    await replay;
    expect(world.fixture.requests, hasLength(offlineRequests));
    expect((await store.listFor('100')).single.status, ActionStatus.pending);
    expect(entry(), isNull);

    // Same when the next account must sign in again: no attempt.
    await accounts.markReauthRequired('200');
    store.claimGate = Completer<void>();
    await accounts.switchAccount('100');
    await pumpEventQueue();
    await accounts.switchAccount('200');
    store.claimGate!.complete();
    await pumpEventQueue();
    final row = (await store.listFor('100')).single;
    expect((row.status, row.attempt), (ActionStatus.pending, 0));

    // Back on its owner it replays; a switch mid-flight isolates stores.
    world.fixture.hold = Completer<void>();
    await accounts.switchAccount('100');
    await pumpEventQueue();
    expect(world.fixture.requests, hasLength(offlineRequests + 1));
    expect(
      world.fixture.requests.last.headers['Authorization'],
      'Bearer access-1',
    );
    await accounts.switchAccount('200');
    world.fixture.hold!.complete();
    await pumpEventQueue();
    expect(await store.listFor('100'), isEmpty);
    expect(entry(), isNull);
  });

  test('queue rows never cross the account boundary', () async {
    final world = await _makeWorld();
    world.fixture.failures['illust'] = http.ClientException('offline');
    await world.container.read(bookmarkActionsProvider).toggle(_illustKey);

    await world.container.read(actionQueueProvider).drain('other');
    expect(await world.store.listFor('100'), hasLength(1));
    expect(world.fixture.requests, hasLength(1));
  });

  test(
    'permanent replay failure rolls back queued bookmark and follow so taps and snapshots recover',
    () async {
      final world = await _makeWorld();
      world.fixture.failures['illust'] = http.ClientException('offline');
      world.fixture.failures['follow'] = http.ClientException('offline');

      await world.container.read(bookmarkActionsProvider).toggle(_illustKey);
      await world.container.read(followActionsProvider).toggle(42);
      expect(
        world.container.read(bookmarkStoreProvider)[_illustKey]!.isQueued,
        isTrue,
      );
      expect(world.container.read(followStoreProvider)[42]!.isQueued, isTrue);

      world.fixture.failures.clear();
      world.fixture.statuses['illust'] = 403;
      world.fixture.statuses['follow'] = 403;
      await exhaustReplayAttempts(world.container, world.store);

      final bm = world.container.read(bookmarkStoreProvider)[_illustKey]!;
      final fl = world.container.read(followStoreProvider)[42]!;
      expect(bm.isUnsettled, isFalse);
      expect(bm.shown, isFalse);
      expect(bm.status, MutationStatus.failed);
      expect(fl.isUnsettled, isFalse);
      expect(fl.shown, isFalse);
      expect(fl.status, MutationStatus.failed);
      expect(world.container.read(actionQueueProvider).telemetry.dropped, 2);

      world.fixture.statuses.clear();
      world.container
          .read(bookmarkStoreProvider.notifier)
          .observeRemote(_illustKey, bookmarked: false);
      await world.container.read(bookmarkActionsProvider).toggle(_illustKey);
      await world.container.read(followActionsProvider).toggle(42);
      expect(
        world.container.read(bookmarkStoreProvider)[_illustKey]!.bookmarked,
        isTrue,
      );
      expect(world.container.read(followStoreProvider)[42]!.followed, isTrue);
    },
  );
}
