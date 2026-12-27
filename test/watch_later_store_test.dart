import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/entity/illust_entity.dart';
import 'package:parfait/core/history/history_models.dart';
import 'package:parfait/core/history/history_repository.dart';
import 'package:parfait/core/watchlater/watch_later_database.dart';
import 'package:parfait/core/watchlater/watch_later_repository.dart';
import 'package:parfait/core/watchlater/watch_later_store.dart';

import 'helpers/fake_account.dart';

IllustEntity _illust(int id, {String title = 'work'}) => IllustEntity(
  id: id,
  title: '$title $id',
  type: IllustType.illust,
  imageUrls: const IllustImageUrls(
    squareMedium: 'https://i.pximg.net/s.jpg',
    medium: 'https://i.pximg.net/m.jpg',
    large: 'https://i.pximg.net/l.jpg',
    original: 'https://i.pximg.net/o.jpg',
  ),
  caption: 'cap $id',
  user: const IllustUser(
    id: 7,
    name: 'author',
    account: 'author',
    profileImageUrl: 'https://i.pximg.net/p.jpg',
  ),
  tags: const [IllustTag(name: 'tag', translatedName: 'tag-en')],
  pageCount: 2,
  width: 1000,
  height: 1400,
  xRestrict: 0,
  aiType: 0,
  isBookmarked: false,
  totalView: 10,
  totalBookmarks: 3,
  metaPages: const [
    IllustImageUrls(
      squareMedium: 'https://i.pximg.net/p0s.jpg',
      medium: 'https://i.pximg.net/p0m.jpg',
      large: 'https://i.pximg.net/p0l.jpg',
      width: 1000,
      height: 1400,
    ),
  ],
  metaSinglePageOriginalUrl: null,
  visible: true,
  createDate: '2026-09-01T00:00:00+09:00',
);

void main() {
  late Directory directory;
  late WatchLaterDatabase database;
  late WatchLaterRepository repository;
  late DateTime now;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('watchlater-test-');
    database = WatchLaterDatabase(
      databasePath: path.join(directory.path, 'watchlater.db'),
    );
    now = DateTime.utc(2026, 9, 1);
    repository = WatchLaterRepository(database: database, now: () => now);
  });

  tearDown(() async {
    await database.close();
    await directory.delete(recursive: true);
  });

  test('add persists a full entity payload and list restores it', () async {
    await repository.add('100', _illust(1));
    final entries = await repository.list('100');
    expect(entries, hasLength(1));
    final entity = entries.single.entity;
    expect(entity.id, 1);
    expect(entity.title, 'work 1');
    expect(entity.user.name, 'author');
    expect(entity.pageCount, 2);
    expect(entity.metaPages.single.width, 1000);
    expect(entity.tags.single.translatedName, 'tag-en');
    expect(entity.createDate, '2026-09-01T00:00:00+09:00');
  });

  test(
    're-adding the same work is idempotent and moves it to the front',
    () async {
      await repository.add('100', _illust(1));
      await repository.add('100', _illust(2));
      await repository.add('100', _illust(1));
      final entries = await repository.list('100');
      expect(entries.map((e) => e.entity.id), [1, 2]);
    },
  );

  test('entries are isolated per account', () async {
    await repository.add('100', _illust(1));
    await repository.add('200', _illust(2));
    expect(await repository.list('100'), hasLength(1));
    expect((await repository.list('200')).single.entity.id, 2);
    await repository.removeAll('100', [1]);
    expect(await repository.list('100'), isEmpty);
    expect(await repository.list('200'), hasLength(1));
  });

  test('clear removes only the given account rows', () async {
    await repository.add('100', _illust(1));
    await repository.add('200', _illust(2));
    await repository.clear('100');
    expect(await repository.list('100'), isEmpty);
    expect(await repository.list('200'), hasLength(1));
  });

  group('WatchLaterStore', () {
    late ProviderContainer container;

    setUp(() async {
      container = ProviderContainer.test(
        overrides: [
          accountStoreProvider.overrideWith(
            () => StubAccountStore(accounts: stubAccountPair),
          ),
          watchLaterDatabaseProvider.overrideWithValue(database),
        ],
      );
      await container.read(accountStoreProvider.future);
    });

    test('store lists the current account entries', () async {
      await repository.add('100', _illust(1));
      await repository.add('200', _illust(2));
      final entries = await container.read(watchLaterStoreProvider.future);
      expect(entries.map((e) => e.entity.id), [1]);
    });

    test('add/remove through the store invalidate the list', () async {
      final store = container.read(watchLaterStoreProvider.notifier);
      expect(await store.add(_illust(9)), isTrue);
      await container.read(watchLaterStoreProvider.future);
      expect(store.contains(9), isTrue);
      await store.removeAll([9]);
      await container.read(watchLaterStoreProvider.future);
      expect(store.contains(9), isFalse);
    });

    Future<List<int>> ids() async => [
      for (final entry in await container.read(watchLaterStoreProvider.future))
        entry.entity.id,
    ];

    test('removeAll is undone in the old order', () async {
      for (var id = 1; id <= 4; id++) {
        now = DateTime.utc(2026, 9, id);
        await repository.add('100', _illust(id));
      }
      expect(await ids(), [4, 3, 2, 1]);
      final store = container.read(watchLaterStoreProvider.notifier);

      final removal = await store.removeAll([3, 1, 99]);
      expect(removal!.accountId, '100');
      expect([for (final e in removal.entries) e.entity.id], [3, 1]);
      expect(await ids(), [4, 2]);

      expect(await store.restoreAll(removal), isTrue);
      expect(await ids(), [4, 3, 2, 1]);
    });

    test('removeAll of ids not on the list removes nothing', () async {
      await repository.add('100', _illust(1));
      await container.read(watchLaterStoreProvider.future);
      final store = container.read(watchLaterStoreProvider.notifier);
      expect(await store.removeAll([2]), isNull);
      expect(await ids(), [1]);
    });

    test('undo after an account switch restores nothing', () async {
      await repository.add('100', _illust(1));
      await container.read(watchLaterStoreProvider.future);
      final store = container.read(watchLaterStoreProvider.notifier);
      final removal = await store.removeAll([1]);

      (container.read(accountStoreProvider.notifier) as StubAccountStore)
          .switchCurrentTo('200');
      await container.read(watchLaterStoreProvider.future);
      expect(await store.restoreAll(removal!), isFalse);
      expect(await repository.list('100'), isEmpty);
      expect(await repository.list('200'), isEmpty);
    });

    test(
      'removeAll with captured accountId never deletes another account',
      () async {
        await repository.add('100', _illust(1));
        await repository.add('200', _illust(1));
        final entriesA = await container.read(watchLaterStoreProvider.future);
        final store = container.read(watchLaterStoreProvider.notifier);

        (container.read(accountStoreProvider.notifier) as StubAccountStore)
            .switchCurrentTo('200');
        await container.read(watchLaterStoreProvider.future);

        expect(await store.removeAll([1], accountId: '100'), isNull);
        final removal = await store.removeAll(
          [1],
          accountId: '100',
          entries: entriesA,
        );
        expect(removal?.accountId, '100');
        expect(await repository.list('100'), isEmpty);
        expect(
          [for (final e in await repository.list('200')) e.entity.id],
          [1],
        );
      },
    );
  });

  // A page in a widget test opens both at their default path. Through the
  // isolate their replies never reached the case's fake-async zone, and the
  // isolate went on creating the file while its directory was deleted; in
  // memory, the factory handed the second the first one's database.
  testWidgets(
    'default watch-later and history databases answer in a widget test',
    (tester) async {
      final container = ProviderContainer.test(
        overrides: [accountStoreProvider.overrideWith(StubAccountStore.new)],
      );
      await container.read(accountStoreProvider.future);
      var answered = 0;
      unawaited(
        container.read(watchLaterStoreProvider.future).then((_) => answered++),
      );
      unawaited(
        container
            .read(historyRepositoryProvider)
            .find(
              accountId: '100',
              contentType: HistoryContentType.illust,
              contentId: 1,
            )
            .then((_) => answered++),
      );
      await tester.pump();
      expect(answered, 2);
      final wlDb = await container.read(watchLaterDatabaseProvider).database;
      final histDb = await container.read(historyDatabaseProvider).database;
      final wlList = await wlDb.rawQuery('PRAGMA database_list');
      final histList = await histDb.rawQuery('PRAGMA database_list');
      expect(wlList.first['file'], isEmpty, reason: 'in memory');
      expect(histList.first['file'], isEmpty, reason: 'in memory');
    },
  );
}
