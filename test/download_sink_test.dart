import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/core/download/download_recovery.dart';
import 'package:parfait/core/download/download_sink.dart';
import 'package:parfait/core/download/download_transport.dart';
import 'package:parfait/core/download/pixiv_download_transport.dart';
import 'package:parfait/core/download/resume_anchor.dart';
import 'package:parfait/core/platform/android_platform_interfaces.dart';
import 'package:parfait/core/platform/desktop_file_sink.dart';
import 'package:parfait/core/platform/saf_tree.dart';

import 'helpers/waits.dart';

const _owner = DownloadOutputOwner(ownerId: 'o1', jobId: 'j1', accountId: 'a1');

SafDownloadSink _safSink(SafDocumentSink doc, {bool staged = false}) =>
    SafDownloadSink(doc, owner: null, staged: staged);

ResumeAnchor _anchor(ResumeAnchorKind kind, String locator, [int bytes = 1]) =>
    ResumeAnchor(kind: kind, locator: locator, storedBytes: bytes);

void main() {
  test(
    'SAF finalize failure remains recoverable and deletes the document',
    () async {
      final document = _FakeSafDocument(failClose: true);
      final sink = _safSink(document);

      await expectLater(sink.finalize(), throwsA(isA<StateError>()));
      await sink.abort();

      expect(document.closeCalls, 1);
      expect(document.deleteCalls, 1);
    },
  );

  test(
    'Desktop staged sinks deduplicate concurrent/sequential collisions and abort without committing',
    () async {
      final dir = testTempDir('desktop-sink-safety');
      final factory = DesktopSafDocumentSinkFactory();
      Future<SafDocumentSink> createStaged(String name) => factory.create(
        treeUri: dir.path,
        displayName: name,
        mimeType: 'image/jpeg',
        staged: true,
      );

      // P1-6: SafDownloadSink.abort() must never invoke close() (commit) on a
      // desktop staged sink — aborted bytes must vanish completely.
      final abortedSink = _safSink(
        await createStaged('aborted.jpg'),
        staged: true,
      );
      await abortedSink.write(const [1, 2, 3, 4]);
      await abortedSink.abort();
      expect(dir.listSync(), isEmpty);

      // P0-1: two concurrent downloads with the same filename get distinct
      // `.part` files and distinct committed files; a sequential third never
      // overwrites the first.
      final first = await createStaged('untitled.jpg');
      final second = await createStaged('untitled.jpg');
      await first.write(const [10, 11]);
      await second.write(const [20, 21, 22]);
      final uri1 = await (first as StagedSafDocument).commitStaged();
      final uri2 = await (second as StagedSafDocument).commitStaged();
      expect(uri1, isNot(uri2));
      expect(await File.fromUri(Uri.parse(uri1)).readAsBytes(), [10, 11]);
      expect(await File.fromUri(Uri.parse(uri2)).readAsBytes(), [20, 21, 22]);

      final third = await createStaged('untitled.jpg');
      await third.write(const [30]);
      final uri3 = await (third as StagedSafDocument).commitStaged();
      expect({uri1, uri2, uri3}, hasLength(3));
      expect(await File.fromUri(Uri.parse(uri1)).readAsBytes(), [10, 11]);
      expect(await File.fromUri(Uri.parse(uri3)).readAsBytes(), [30]);
    },
  );

  test('HttpDownloadTransport rejects non-443 HTTPS download ports', () async {
    final transport = HttpDownloadTransport(
      allowedHosts: const {'i.pximg.net'},
      requireHttps: true,
    );
    addTearDown(transport.dispose);
    await expectLater(
      transport.open(
        Uri.parse('https://i.pximg.net:8443/img.jpg'),
        headers: const <String, String>{},
        cancelToken: DownloadCancelToken(),
      ),
      throwsA(isA<DownloadTransportException>()),
    );
  });

  test('SAF abort after finalize does not delete a visible document', () async {
    final document = _FakeSafDocument();
    final sink = _safSink(document);

    expect(await sink.finalize(), document.uri);
    await sink.abort();

    expect(document.closeCalls, 1);
    expect(document.deleteCalls, 0);
  });

  test(
    'SAF coalesces channel writes and flushes the final remainder',
    () async {
      final document = _FakeSafDocument();
      final sink = _safSink(document);

      await sink.write(List<int>.filled(downloadChannelWriteSize - 1, 1));
      expect(document.writes, isEmpty);

      await sink.write([2, 3]);
      expect(document.writes, hasLength(1));
      expect(document.writes.single, hasLength(downloadChannelWriteSize));
      expect(document.writes.single.last, 2);

      await sink.finalize();
      expect(document.writes, hasLength(2));
      expect(document.writes.last, [3]);
    },
  );

  test(
    'SAF coalescing writer reuses buffer sequentially and isolates re-entrant writes',
    () async {
      final seen = <List<int>>[];
      final firstGate = Completer<void>();
      final firstStarted = Completer<void>();
      final doc = _FakeSafDocument(
        onWrite: (bytes) async {
          seen.add(bytes);
          if (seen.length == 1) {
            firstStarted.complete();
            await firstGate.future;
          }
        },
      );
      final sink = _safSink(doc);
      final first = sink.write(List<int>.filled(downloadChannelWriteSize, 1));
      await firstStarted.future;
      final second = sink.write(List<int>.filled(downloadChannelWriteSize, 2));
      firstGate.complete();
      await Future.wait([first, second]);

      expect(seen, hasLength(2));
      expect(identical(seen[0], seen[1]), isFalse);
      // second finishes before firstGate releases; neither buffer aliases.
      expect(doc.writes[0].first, 2);
      expect(doc.writes[1].first, 1);

      await sink.write(List<int>.filled(downloadChannelWriteSize, 3));
      expect(seen, hasLength(3));
      expect(identical(seen[0], seen[2]), isTrue);
      expect(doc.writes[2].first, 3);
    },
  );

  test('SAF abort discards buffered channel writes', () async {
    final document = _FakeSafDocument();
    final sink = _safSink(document);

    await sink.write(List<int>.filled(downloadChannelWriteSize - 1, 1));
    await sink.abort();

    expect(document.writes, isEmpty);
  });

  test('SAF staged finalize renames through commitStaged', () async {
    final document = _FakeStagedSafDocument();
    final sink = _safSink(document, staged: true);

    expect(await sink.finalize(), 'content://fake/saf/renamed');
    expect(document.commitCalls, 1);
  });

  test('SAF staged sink without a renamable document fails visibly', () {
    final sink = _safSink(_FakeSafDocument(), staged: true);
    expect(sink.finalize(), throwsStateError);
  });

  test('SAF detach produces a saf anchor and seals the sink', () async {
    final document = _FakeStagedSafDocument();
    final sink = _safSink(document, staged: true);

    await sink.write([1, 2, 3]);
    final anchor = await sink.detach();

    expect(anchor!.kind, ResumeAnchorKind.saf);
    expect(anchor.locator, document.uri);
    expect(anchor.storedBytes, 3);
    expect(document.detachCalls, 1);

    // Dead sink: abort preserves the detached output, writes throw.
    await sink.abort();
    expect(document.deleteCalls, 0);
    expect(() => sink.write([1]), throwsStateError);
  });

  test('SAF detach refuses a non-resumable document', () async {
    expect(await _safSink(_FakeSafDocument()).detach(), isNull);
  });

  test('MediaStoreSinkFactory resumes an anchor through the session', () async {
    final session = _FakeResumableSession(storedBytes: 42);
    final factory = MediaStoreSinkFactory(session);

    final sink = await factory.resumeOwned(
      _anchor(ResumeAnchorKind.mediaStore, '9', 42),
      _owner,
    );

    expect(session.lastResumedId, 9);
    expect(session.lastOwnerId, 'o1');
    expect((sink! as ResumableDownloadSink).storedBytes, 42);
  });

  test('MediaStoreSinkFactory refuses anchors it cannot serve', () async {
    final factory = MediaStoreSinkFactory(_FakeResumableSession());

    // SAF anchors belong to the saf factory path; file anchors need ResumableFileMediaStoreSession.
    for (final anchor in [
      _anchor(ResumeAnchorKind.saf, 'content://doc/1'),
      _anchor(ResumeAnchorKind.file, '/tmp/x.part'),
    ]) {
      expect(await factory.resumeOwned(anchor, _owner), isNull);
    }
    // A missing/foreign row is a null refusal from the session itself.
    final session = _FakeResumableSession()..next = null;
    expect(
      await MediaStoreSinkFactory(
        session,
      ).resumeOwned(_anchor(ResumeAnchorKind.mediaStore, 'gone'), _owner),
      isNull,
    );
  });

  test('DestinationAwareSinkFactory exposes MediaStore pending rows', () async {
    const item = PendingMediaStoreItem(
      id: 4,
      ownerId: 'o1',
      displayName: 'a.jpg',
    );
    final session = _FakeResumableSession()..pending.add(item);
    final DownloadSinkFactory factory = DestinationAwareSinkFactory(
      mediaStore: MediaStoreSinkFactory(session),
      saf: const DesktopSafDocumentSinkFactory(),
    );
    final recoverable = factory as RecoverableDownloadSinkFactory;

    expect(await recoverable.listPending(), [item]);
    expect(await recoverable.cleanupPending(4, owner: _owner), isTrue);
    expect(session.abortedPending, [(4, 'o1')]);
  });
}

class _FakeSafDocument implements SafDocumentSink {
  _FakeSafDocument({this.failClose = false, this.onWrite});

  final bool failClose;
  final Future<void> Function(List<int> bytes)? onWrite;
  @override
  final String uri = 'content://fake/saf/1';
  var closeCalls = 0;
  var deleteCalls = 0;
  final writes = <List<int>>[];

  @override
  Future<void> write(List<int> bytes) async {
    await onWrite?.call(bytes);
    writes.add(List<int>.from(bytes));
  }

  @override
  Future<void> close() async {
    closeCalls++;
    if (failClose) throw StateError('close failed');
  }

  @override
  Future<void> delete() async {
    deleteCalls++;
  }
}

class _FakeStagedSafDocument extends _FakeSafDocument
    implements StagedSafDocument, ResumableSafDocument {
  var commitCalls = 0;
  var detachCalls = 0;

  @override
  String get resumeLocator => uri;

  @override
  Future<void> detachSaf() async {
    detachCalls++;
    await close();
  }

  @override
  Future<String> commitStaged() async {
    commitCalls++;
    await close();
    return 'content://fake/saf/renamed';
  }
}

class _FakeResumableSession
    implements
        MediaStoreSession,
        ResumableMediaStoreSession,
        RecoverableMediaStoreSession {
  _FakeResumableSession({this.storedBytes = 0});

  final int storedBytes;
  final pending = <PendingMediaStoreItem>[];
  final abortedPending = <(int, String)>[];
  int? lastResumedId;
  String? lastOwnerId;
  ResumedPendingItem? _next;
  bool _hasNext = true;

  set next(ResumedPendingItem? value) {
    _next = value;
    _hasNext = value != null;
  }

  @override
  Future<MediaStoreHandle> begin({
    required String displayName,
    required String mimeType,
    String? relativePath,
  }) => throw UnimplementedError();

  @override
  Future<List<PendingMediaStoreItem>> listPending() async => pending;

  @override
  Future<bool> abortPending(int id, {required String ownerId}) async {
    abortedPending.add((id, ownerId));
    return true;
  }

  @override
  Future<ResumedPendingItem?> resumePending(
    int id, {
    required String ownerId,
  }) async {
    lastResumedId = id;
    lastOwnerId = ownerId;
    if (!_hasNext) return null;
    return _next ??
        ResumedPendingItem(
          handle: _FakeMediaStoreHandle(),
          storedBytes: storedBytes,
        );
  }
}

class _FakeMediaStoreHandle implements MediaStoreHandle {
  @override
  int get id => 9;

  @override
  Future<void> write(List<int> bytes) async {}

  @override
  Future<Uri> finalize() async => Uri.parse('content://media/9');

  @override
  Future<void> abort() async {}
}
