import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/core/auth/account_store.dart';
import 'package:parfait/core/bookmark/bookmark_models.dart';
import 'package:parfait/core/bookmark/bookmark_store.dart';
import 'package:parfait/core/entity/illust_store.dart';
import 'package:parfait/core/user/follow_store.dart';
import 'helpers/fake_account.dart';
import 'helpers/illust_fixtures.dart';

void main() {
  late ProviderContainer container;

  setUp(() async {
    container = ProviderContainer.test(
      overrides: [
        accountStoreProvider.overrideWith(
          () => StubAccountStore(accounts: stubAccountPair),
        ),
      ],
    );
    await container.read(accountStoreProvider.future);
  });

  BookmarkStore store() => container.read(bookmarkStoreProvider.notifier);

  group('BookmarkStore mutation lifecycle', () {
    test(
      'begin is non-optimistic and pending suppresses duplicates (R4/R5)',
      () {
        const key = BookmarkKey(BookmarkEntityType.illust, 1);

        final op = store().beginAdd(key, BookmarkRestrict.public)!;
        expect(op, isNotNull);
        expect(
          store().entryOf(key)!.bookmarked,
          isFalse,
          reason: 'must not flip before commit',
        );
        expect(store().entryOf(key)!.isPending, isTrue);

        expect(
          store().beginAdd(key, BookmarkRestrict.private),
          isNull,
          reason: 'pending entry suppresses a second begin',
        );
        final reversed = store().beginDelete(key);
        expect(
          reversed,
          isNotNull,
          reason: 'an opposite operation supersedes the old pending add',
        );
        expect(op.envelope.owner.isCancelled, isTrue);
      },
    );

    test('commit flips confirmed state and bumps the revision gate (R4)', () {
      const key = BookmarkKey(BookmarkEntityType.illust, 1);
      final s = store();
      final revisionAtFetch = s.revisionNow();

      final op = s.beginAdd(key, BookmarkRestrict.private)!;
      expect(s.revisionNow(), greaterThan(revisionAtFetch));
      s.commit(op);

      final entry = s.entryOf(key)!;
      expect(entry.bookmarked, isTrue);
      expect(entry.restrict, BookmarkRestrict.private);
      expect(entry.isPending, isFalse);
      expect(entry.confirmedRevision, op.revision);
      expect(entry.error, isNull);
    });

    test('delete commit clears bookmark and restrict', () {
      const key = BookmarkKey(BookmarkEntityType.illust, 9);
      final s = store();
      s.observeRemote(key, bookmarked: true, snapshotRevision: 0);

      final op = s.beginDelete(key)!;
      s.commit(op);

      final entry = s.entryOf(key)!;
      expect(entry.bookmarked, isFalse);
      expect(entry.restrict, isNull);
    });

    test('fail restores confirmed view and surfaces the error (R5)', () {
      const key = BookmarkKey(BookmarkEntityType.illust, 2);
      final s = store();

      final op = s.beginDelete(key)!;
      s.fail(op, const FormatException('boom'));

      final entry = s.entryOf(key)!;
      expect(entry.bookmarked, isFalse);
      expect(entry.isPending, isFalse);
      expect(entry.error, isA<FormatException>());
    });

    test('late completion of a superseded op is dropped (R5)', () {
      const key = BookmarkKey(BookmarkEntityType.illust, 3);
      final s = store();

      final first = s.beginAdd(key, BookmarkRestrict.public)!;
      // Settle the first op as failed, then complete a second one.
      s.fail(first, StateError('stale'));
      final second = s.beginAdd(key, BookmarkRestrict.public)!;
      s.commit(second);
      expect(s.entryOf(key)!.bookmarked, isTrue);

      // A late commit of the FIRST op must not change anything.
      s.commit(first);
      expect(s.entryOf(key)!.bookmarked, isTrue);
      expect(s.entryOf(key)!.confirmedRevision, second.revision);

      // A late fail of the second op must not un-confirm it either.
      s.fail(second, StateError('late'));
      expect(s.entryOf(key)!.bookmarked, isTrue);
      expect(s.entryOf(key)!.error, isNull);
    });
  });

  group('BookmarkStore remote snapshot merge (R2)', () {
    test('seeds unknown keys from remote values', () {
      const key = BookmarkKey(BookmarkEntityType.illust, 10);
      store().observeRemote(key, bookmarked: true, snapshotRevision: 0);
      expect(store().entryOf(key)!.bookmarked, isTrue);
    });

    test('ignores snapshots older than the local confirmation', () {
      const key = BookmarkKey(BookmarkEntityType.illust, 11);
      final s = store();

      final op = s.beginAdd(key, BookmarkRestrict.public)!;
      s.commit(op);
      final confirmedAt = s.revisionNow();

      // Fetch started BEFORE the commit → stale snapshot → ignored.
      s.observeRemote(
        key,
        bookmarked: false,
        snapshotRevision: confirmedAt - 1,
      );
      expect(s.entryOf(key)!.bookmarked, isTrue);

      // Fetch started AFTER the commit → fresh snapshot may differ.
      s.observeRemote(
        key,
        bookmarked: false,
        snapshotRevision: confirmedAt + 1,
      );
      expect(s.entryOf(key)!.bookmarked, isFalse);
    });

    test('ignores snapshots while an operation is pending', () {
      const key = BookmarkKey(BookmarkEntityType.illust, 12);
      final s = store();
      s.beginAdd(key, BookmarkRestrict.public);
      s.observeRemote(key, bookmarked: false, snapshotRevision: 999);
      expect(
        s.entryOf(key)!.bookmarked,
        isFalse,
        reason: 'the pending op owns the truth until it settles',
      );
    });

    test('a page of snapshots lands as one write, a repeat as none', () {
      // A feed page merges ~30 works: one map write per work copied the
      // whole store and woke every bookmark listener 30 times on the frame
      // the page landed.
      var writes = 0;
      container.listen(
        bookmarkStoreProvider,
        (_, _) => writes++,
        fireImmediately: false,
      );
      final page = <BookmarkSnapshot>[
        for (var id = 100; id < 130; id++)
          (
            key: BookmarkKey(BookmarkEntityType.illust, id),
            bookmarked: id.isEven,
            restrict: null,
          ),
      ];

      store().observeRemoteAll(page, snapshotRevision: 0);
      expect(writes, 1);
      // Unseen default-false items stay sparse (omitted from state map).
      expect(
        store().entryOf(const BookmarkKey(BookmarkEntityType.illust, 101)),
        isNull,
      );
      expect(
        store()
            .entryOf(const BookmarkKey(BookmarkEntityType.illust, 102))!
            .bookmarked,
        isTrue,
      );

      store().observeRemoteAll(page, snapshotRevision: 0);
      expect(writes, 1, reason: 'an unchanged page must not notify');

      store().observeRemoteAll(const [
        (
          key: BookmarkKey(BookmarkEntityType.illust, 999),
          bookmarked: false,
          restrict: null,
        ),
      ], snapshotRevision: 0);
      expect(writes, 1, reason: 'unseen false snapshots emit zero writes');
    });

    test('a batch still gates each snapshot on its own entry', () {
      const pending = BookmarkKey(BookmarkEntityType.illust, 140);
      const confirmed = BookmarkKey(BookmarkEntityType.illust, 141);
      const fresh = BookmarkKey(BookmarkEntityType.illust, 142);
      final s = store();
      s.beginAdd(pending, BookmarkRestrict.public);
      s.commit(s.beginAdd(confirmed, BookmarkRestrict.public)!);
      final staleRevision = s.revisionNow() - 1;

      s.observeRemoteAll([
        (key: pending, bookmarked: true, restrict: null),
        (key: confirmed, bookmarked: false, restrict: null),
        (key: fresh, bookmarked: true, restrict: null),
      ], snapshotRevision: staleRevision);

      expect(s.entryOf(pending)!.isPending, isTrue);
      expect(s.entryOf(pending)!.bookmarked, isFalse);
      expect(s.entryOf(confirmed)!.bookmarked, isTrue);
      expect(s.entryOf(fresh)!.bookmarked, isTrue);
    });

    test(
      'keyed listeners fire only for mutated keys and confirmed matches are no-ops',
      () {
        const k1 = BookmarkKey(BookmarkEntityType.illust, 101);
        const k2 = BookmarkKey(BookmarkEntityType.illust, 102);
        final s = store();
        var k1Hits = 0;
        var k2Hits = 0;
        var stateWrites = 0;
        void onK1() => k1Hits++;
        void onK2() => k2Hits++;
        s.addKeyListener(k1, onK1);
        s.addKeyListener(k2, onK2);
        final sub = container.listen(
          bookmarkStoreProvider,
          (_, _) => stateWrites++,
        );
        addTearDown(() {
          s.removeKeyListener(k1, onK1);
          s.removeKeyListener(k2, onK2);
          sub.close();
        });

        final op = s.beginAdd(k1, BookmarkRestrict.public)!;
        s.commit(op);
        expect(k1Hits, 2);
        expect(k2Hits, 0);

        // Re-observing the confirmed entry with matching value must not write
        // state or wake listeners.
        final rev = s.revisionNow();
        final writesBefore = stateWrites;
        k1Hits = 0;
        s.observeRemoteAll([
          (key: k1, bookmarked: true, restrict: null),
        ], snapshotRevision: rev);
        expect(stateWrites, writesBefore);
        expect(k1Hits, 0);

        // Mutating k2 notifies only k2, never k1.
        s.observeRemoteAll([
          (key: k2, bookmarked: true, restrict: null),
        ], snapshotRevision: s.revisionNow());
        expect(k1Hits, 0);
        expect(k2Hits, 1);
      },
    );
  });

  group('BookmarkStore account scoping (R8)', () {
    test('state resets when the current account changes', () {
      const key = BookmarkKey(BookmarkEntityType.illust, 20);
      final op = store().beginAdd(key, BookmarkRestrict.public)!;
      store().commit(op);
      expect(container.read(bookmarkStoreProvider)[key]!.bookmarked, isTrue);

      (container.read(accountStoreProvider.notifier) as StubAccountStore)
          .switchCurrentTo('200');
      container.invalidate(bookmarkStoreProvider);

      expect(
        container.read(bookmarkStoreProvider)[key],
        isNull,
        reason: 'account B must not observe account A bookmark state',
      );
    });

    test('a payload fetched under account A stays out of account B', () {
      const key = BookmarkKey(BookmarkEntityType.illust, 21);
      final old = container.read(illustStoreProvider)
        ..mergeAll([parseIllust(illustJson(21, pageCount: 2))]);
      final revision = old.revisionNow();
      final follows = container.read(followStoreProvider.notifier);

      (container.read(accountStoreProvider.notifier) as StubAccountStore)
          .switchCurrentTo('200');
      container.read(illustStoreProvider);
      container.read(followStoreProvider);
      store().observeRemote(
        key,
        bookmarked: true,
        snapshotRevision: revision.bookmark,
      );
      follows.observeRemoteAll([
        (userId: 7, followed: true, restrict: null),
      ], snapshotRevision: revision.follow);
      expect(container.read(bookmarkStoreProvider)[key], isNull);
      expect(container.read(followStoreProvider)[7], isNull);

      // The retired store of account A takes nothing and forwards nothing.
      old
        ..mergeAll([parseIllust(illustJson(22, bookmarked: true))])
        ..updateBookmark(21, true);
      expect(old.get(22), isNull);
      expect(old.get(21)!.isBookmarked, isFalse);
      expect(
        old.applyPageDimensions(21, const [(width: 1, height: 2)]),
        isFalse,
      );
      expect(
        container.read(bookmarkStoreProvider),
        isEmpty,
        reason: 'the retired store must not forward to B',
      );

      // Captured under B, it lands.
      store().observeRemote(
        key,
        bookmarked: true,
        snapshotRevision: store().revisionNow(),
      );
      expect(container.read(bookmarkStoreProvider)[key]!.bookmarked, isTrue);
    });
  });
}
