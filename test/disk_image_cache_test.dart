import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/core/image/disk_image_cache.dart';
import 'package:parfait/core/image/legacy_image_cache.dart';
import 'package:path/path.dart' as p;

import 'helpers/waits.dart';

Directory _freshDir() {
  final dir = Directory.systemTemp.createTempSync('parfait-dcache-');
  addTearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });
  return dir;
}

Uint8List _bytes(int seed, int size) =>
    Uint8List.fromList(List.generate(size, (i) => (seed + i) % 251));

void main() {
  test('miss returns null; stored file hits and round-trips bytes', () async {
    final dir = _freshDir();
    final cache = DiskImageCache.open(dir);
    const url = 'https://i.pximg.net/img-master/img/1_p0_master1200.jpg';
    expect(await cache.lookup(url), isNull);

    final file = await cache.storeBytes(url, _bytes(7, 4096));
    expect(await file.readAsBytes(), _bytes(7, 4096));
    expect(file.parent.path, dir.path);
    expect(cache.totalBytes, 4096);
    expect(cache.entryCount, 1);

    final hit = await cache.lookup(url);
    expect(hit, isNotNull);
    expect(await hit!.readAsBytes(), _bytes(7, 4096));
  });

  test('key keeps the URL extension and stays stable', () {
    const url =
        'https://i.pximg.net/img-original/img/2020/01/01/00/00/01_p0.png';
    final key = DiskImageCache.keyFor(url);
    expect(key, matches(RegExp(r'^[0-9a-f]{40}\.png$')));
    expect(DiskImageCache.keyFor(url), key);
    expect(
      DiskImageCache.keyFor(
        'https://i.pximg.net/c/540x540_70/img-master/img/1_p0_master1200.jpg',
      ),
      isNot(key),
    );
    // Extensionless or odd paths still get a pure hash name.
    expect(
      DiskImageCache.keyFor('https://i.pximg.net/favicon.ico?x=1'),
      matches(RegExp(r'^[0-9a-f]{40}(\.ico)?$')),
    );
  });

  test('a half-written tmp file is never a hit and is swept on open', () async {
    final dir = _freshDir();
    final cache = DiskImageCache.open(dir);
    const url = 'https://i.pximg.net/a.jpg';
    // Simulate an interrupted write: a dangling .tmp sibling of the key.
    final key = DiskImageCache.keyFor(url);
    final tmp = File('${dir.path}/$key.tmp-1');
    await tmp.writeAsBytes(_bytes(1, 100));

    expect(await cache.lookup(url), isNull);
    expect(cache.entryCount, 0);

    final reopened = DiskImageCache.open(dir);
    expect(await tmp.exists(), isFalse);
    expect(reopened.entryCount, 0);
  });

  test('a body shorter than the declared length is not committed', () async {
    final dir = _freshDir();
    final cache = DiskImageCache.open(dir);
    const url = 'https://i.pximg.net/short.jpg';
    await expectLater(
      cache.store(
        url,
        Stream<List<int>>.fromIterable([_bytes(0, 50), _bytes(1, 50)]),
        expectedLength: 150,
      ),
      throwsA(isA<ImageCacheIncomplete>()),
    );
    expect(await cache.lookup(url), isNull);
    // No stray tmp file is left behind either.
    expect(await dir.list().isEmpty, isTrue);
  });

  test(
    'a directory cleared while the app runs is recreated by the next write',
    () async {
      final dir = _freshDir();
      final cache = DiskImageCache.open(dir);
      await dir.delete(recursive: true);
      const url = 'https://i.pximg.net/after-clear.jpg';
      // The network body arrives after the temp file is opened.
      Stream<List<int>> body() async* {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        yield _bytes(0, 10);
      }

      await cache
          .store(url, body(), expectedLength: 10)
          .timeout(const Duration(seconds: 5));
      expect(await (await cache.lookup(url))!.readAsBytes(), _bytes(0, 10));
    },
  );

  test(
    'a write the cache cannot hold fails alone and lets go of the body',
    () async {
      final dir = _freshDir();
      final cache = DiskImageCache.open(dir);
      // A file where the directory was: nothing can be created under it.
      await dir.delete(recursive: true);
      File(dir.path).writeAsStringSync('');
      addTearDown(() => File(dir.path).deleteSync());
      var released = false;
      // The cache cancels this body; the case checks that it does.
      // ignore: close_sinks
      final body = StreamController<List<int>>(onCancel: () => released = true);
      final unhandled = <Object>[];
      final outcome = Completer<Object?>();
      runZonedGuarded(() {
        unawaited(
          cache
              .store('https://i.pximg.net/nowhere.jpg', body.stream)
              .then((_) => outcome.complete(null), onError: outcome.complete),
        );
      }, (error, _) => unhandled.add(error));
      Timer(const Duration(milliseconds: 20), () => body.add(_bytes(0, 10)));
      expect(
        await outcome.future.timeout(const Duration(seconds: 5)),
        isA<FileSystemException>(),
      );
      expect(released, isTrue);
      // An uncaught error would end the worker isolate.
      expect(unhandled, isEmpty);
    },
  );

  test('oldest entries are evicted once the size cap is exceeded', () async {
    final dir = _freshDir();
    final cache = DiskImageCache.open(dir, maxBytes: 1000);
    for (var i = 0; i < 4; i++) {
      await cache.storeBytes('https://i.pximg.net/$i.jpg', _bytes(i, 400));
    }
    expect(cache.entryCount, 2); // 800 <= 1000; the two oldest are gone
    expect(await cache.lookup('https://i.pximg.net/0.jpg'), isNull);
    expect(await cache.lookup('https://i.pximg.net/1.jpg'), isNull);
    expect(await cache.lookup('https://i.pximg.net/2.jpg'), isNotNull);
    expect(await cache.lookup('https://i.pximg.net/3.jpg'), isNotNull);
    expect(cache.totalBytes, 800);
  });

  test('a lookup refreshes recency — the read one survives eviction', () async {
    final dir = _freshDir();
    final cache = DiskImageCache.open(dir, maxBytes: 1000);
    await cache.storeBytes('https://i.pximg.net/0.jpg', _bytes(0, 400));
    await cache.storeBytes('https://i.pximg.net/1.jpg', _bytes(1, 400));
    // Read 0 again: now 1 is the oldest.
    expect(await cache.lookup('https://i.pximg.net/0.jpg'), isNotNull);
    await cache.storeBytes('https://i.pximg.net/2.jpg', _bytes(2, 400));
    expect(await cache.lookup('https://i.pximg.net/0.jpg'), isNotNull);
    expect(await cache.lookup('https://i.pximg.net/1.jpg'), isNull);
  });

  test('reopen rebuilds the index and keeps mtime order', () async {
    final dir = _freshDir();
    var now = DateTime(2030, 1, 1, 12);
    var cache = DiskImageCache.open(dir, clock: () => now);
    await cache.storeBytes('https://i.pximg.net/old.jpg', _bytes(0, 300));
    await cache.storeBytes('https://i.pximg.net/new.jpg', _bytes(1, 300));
    // Touch the older file so it survives the next cap check post-restart.
    now = now.add(const Duration(hours: 1));
    expect(await cache.lookup('https://i.pximg.net/old.jpg'), isNotNull);

    cache = DiskImageCache.open(dir, maxBytes: 400);
    // Over cap already at scan: the untouched (older-mtime) entry is
    // evicted before the cache reports ready.
    expect(cache.entryCount, 1);
    expect(cache.totalBytes, 300);
    expect(await cache.lookup('https://i.pximg.net/old.jpg'), isNotNull);
    expect(await cache.lookup('https://i.pximg.net/new.jpg'), isNull);
  });

  test('remove deletes the file and frees the budget', () async {
    final dir = _freshDir();
    final cache = DiskImageCache.open(dir, maxBytes: 500);
    await cache.storeBytes('https://i.pximg.net/a.jpg', _bytes(0, 400));
    await cache.remove('https://i.pximg.net/a.jpg');
    expect(await cache.lookup('https://i.pximg.net/a.jpg'), isNull);
    expect(cache.totalBytes, 0);
    await cache.remove('https://i.pximg.net/a.jpg'); // idempotent
  });

  test('open creates a missing directory', () async {
    final dir = Directory('${_freshDir().path}/nested/cache');
    final cache = DiskImageCache.open(dir);
    expect(dir.existsSync(), isTrue);
    await cache.storeBytes('https://i.pximg.net/a.jpg', _bytes(0, 10));
    expect(await cache.lookup('https://i.pximg.net/a.jpg'), isNotNull);
  });

  test('a file deleted behind the index misses and frees its budget', () async {
    final dir = _freshDir();
    final cache = DiskImageCache.open(dir);
    final file = await cache.storeBytes(
      'https://i.pximg.net/a.jpg',
      _bytes(0, 400),
    );
    await file.delete();
    expect(await cache.lookup('https://i.pximg.net/a.jpg'), isNull);
    expect(cache.entryCount, 0);
    expect(cache.totalBytes, 0);
  });

  group('deleteLegacyImageCache', () {
    late Directory temp;
    late Directory support;

    setUp(() {
      final root = Directory.systemTemp.createTempSync('parfait-legacy-');
      addTearDown(() => root.delete(recursive: true));
      temp = Directory(p.join(root.path, 'temp'))..createSync();
      support = Directory(p.join(root.path, 'support'))..createSync();
    });

    File touch(Directory dir, String path) => File(p.join(dir.path, path))
      ..createSync(recursive: true)
      ..writeAsStringSync('x');

    test(
      'the old image files, their index and the widget snapshot go, nothing else',
      () async {
        touch(temp, 'parfait_images/abc123.jpg');
        final index = [
          touch(support, 'parfait_images.db'),
          touch(support, 'parfait_images.db-journal'),
          touch(support, 'parfait_images.json'),
        ];
        touch(support, 'widget_snapshot/images/1.jpg');
        final kept = [
          touch(temp, '${DiskImageCache.directoryName}/ab/abc123'),
          touch(temp, 'share.png'),
          touch(support, 'logs/crash.log'),
        ];

        final deleted = await deleteLegacyImageCache(
          temp: temp,
          support: support,
        );

        expect(deleted, [
          p.join(temp.path, 'parfait_images'),
          for (final file in index) file.path,
          p.join(support.path, 'widget_snapshot'),
        ]);
        expect(
          Directory(p.join(temp.path, 'parfait_images')).existsSync(),
          isFalse,
        );
        expect(index.where((file) => file.existsSync()), isEmpty);
        expect(kept.where((file) => !file.existsSync()), isEmpty);
      },
    );

    test('a launch with nothing left deletes nothing', () async {
      expect(
        await deleteLegacyImageCache(temp: temp, support: support),
        isEmpty,
      );
    });
  });

  test('buffered multi-chunk write (>256 KiB) commits exact bytes', () async {
    final dir = Directory.systemTemp.createTempSync('parfait_buf_cache_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final cache = DiskImageCache.open(dir);
    // 300 KiB across 30 x 10 KiB chunks spans both a full flush and tail flush.
    final chunks = List<List<int>>.generate(
      30,
      (i) => List<int>.filled(10 * 1024, i & 0xff),
    );
    final expected = [for (final c in chunks) ...c];
    final file = await cache.store(
      'https://i.pximg.net/img-original/img/buffered.png',
      Stream<List<int>>.fromIterable(chunks),
      expectedLength: expected.length,
    );
    expect(await file.length(), expected.length);
    expect(await file.readAsBytes(), expected);
  });

  test(
    'openDeferred async scan keeps active store tmp files and avoids double-counting concurrent lookups',
    () async {
      final dir = _freshDir();
      const urlA = 'https://i.pximg.net/deferred-a.jpg';
      const urlB = 'https://i.pximg.net/deferred-b.jpg';
      final bytesA = _bytes(3, 512);
      final bytesB = _bytes(9, 768);

      // Seed one committed file and one stale interrupted .tmp file on disk.
      final seedCache = DiskImageCache.open(dir);
      await seedCache.storeBytes(urlA, bytesA);
      final staleTmp = File('${dir.path}/${DiskImageCache.keyFor(urlB)}.tmp-0');
      await staleTmp.writeAsBytes(_bytes(1, 64));

      final cache = DiskImageCache.openDeferred(dir);
      final body = StreamController<List<int>>();
      final storeFuture = cache.store(
        urlB,
        body.stream,
        expectedLength: bytesB.length,
      );
      // Wait until store() actually opens its active .tmp file on disk before
      // starting finishScan().
      body.add(bytesB.sublist(0, 256));
      await pollUntil(
        () => dir.listSync().any(
          (f) => f.path.contains('.tmp-') && f.path != staleTmp.path,
        ),
      );

      // Concurrently probe urlA twice and run finishScan() while urlB is writing.
      final (hit1, hit2, _) = await (
        cache.lookupEntry(urlA),
        cache.lookupEntry(urlA),
        cache.finishScan(),
      ).wait;
      expect(hit1?.$2, bytesA.length);
      expect(hit2?.$2, bytesA.length);
      expect(await staleTmp.exists(), isFalse);

      // Finish streaming urlB: its active .tmp file must survive the scan.
      body.add(bytesB.sublist(256));
      await body.close();
      final storedB = await storeFuture;
      expect(await storedB.readAsBytes(), bytesB);
      expect(cache.entryCount, 2);
      expect(cache.totalBytes, bytesA.length + bytesB.length);
    },
  );
}
