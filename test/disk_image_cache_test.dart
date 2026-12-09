@Tags(['socket'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:parfait/core/image/image_worker.dart';
import 'package:parfait/core/image/legacy_image_cache.dart';
import 'package:parfait_native/parfait_native.dart' as native;
import 'package:path/path.dart' as p;

import 'helpers/image_network.dart';
import 'helpers/waits.dart';

Directory _freshDir() => testTempDir('parfait-dcache-');
Uint8List _bytes(int seed, int size) =>
    Uint8List.fromList(List.generate(size, (i) => (seed + i) % 251));
final _cacheErr = pipelineError(native.ImagePipelineErrorKindDto.cache);

native.NativeImagePipeline _openCache(
  Directory dir, [
  Map<String, Object?> o = const {},
]) => openTestNativePipeline(dir, overrides: o).$2;

String _keyFor(native.NativeImagePipeline p, String url) =>
    pipelineSync(p, 'key_for', {'url': url})['key']! as String;

Future<File?> _lookup(
  native.NativeImagePipeline p,
  String url, {
  bool awaitMtime = false,
}) async {
  final path = (await pipelineAsync(p, 'peek_cached', {
    'url': url,
    'awaitMtime': awaitMtime,
  }))['path'];
  return path is String ? File(path) : null;
}

Future<File> _store(
  native.NativeImagePipeline p,
  String url,
  List<List<int>> chunks, {
  int? len,
}) async => File(
  (await pipelineAsync(p, 'store_chunks', {
        'url': url,
        'chunks': chunks,
        'expectedLength': ?len,
      }))['path']!
      as String,
);

void main() {
  test('miss returns null; stored file hits and round-trips bytes', () async {
    final dir = _freshDir();
    final cache = _openCache(dir);
    const url = 'https://i.pximg.net/img-master/img/1_p0_master1200.jpg';
    expect(await _lookup(cache, url), isNull);

    final file = await _store(cache, url, [_bytes(7, 4096)]);
    expect(await file.readAsBytes(), _bytes(7, 4096));
    expect(file.parent.path, dir.path);
    expect(pipelineStats(cache).totalBytes, 4096);
    expect(pipelineStats(cache).entryCount, 1);

    final hit = await _lookup(cache, url);
    expect(hit, isNotNull);
    expect(await hit!.readAsBytes(), _bytes(7, 4096));
  });

  test('key keeps the URL extension and stays stable', () {
    final cache = _openCache(_freshDir());
    const url =
        'https://i.pximg.net/img-original/img/2020/01/01/00/00/01_p0.png';
    final key = _keyFor(cache, url);
    expect(key, matches(RegExp(r'^[0-9a-f]{40}\.png$')));
    expect(_keyFor(cache, url), key);
    expect(
      _keyFor(
        cache,
        'https://i.pximg.net/c/540x540_70/img-master/img/1_p0_master1200.jpg',
      ),
      isNot(key),
    );
    expect(
      _keyFor(cache, 'https://i.pximg.net/favicon.ico?x=1'),
      matches(RegExp(r'^[0-9a-f]{40}(\.ico)?$')),
    );
  });

  test('a half-written tmp file is never a hit and is swept on open', () async {
    final dir = _freshDir();
    final cache = _openCache(dir);
    const url = 'https://i.pximg.net/a.jpg';
    final tmp = File('${dir.path}/${_keyFor(cache, url)}.tmp-1');
    await tmp.writeAsBytes(_bytes(1, 100));

    expect(await _lookup(cache, url), isNull);
    expect(pipelineStats(cache).entryCount, 0);

    final reopened = _openCache(dir);
    expect(await tmp.exists(), isFalse);
    expect(pipelineStats(reopened).entryCount, 0);
  });

  test('a body shorter than the declared length is not committed', () async {
    final dir = _freshDir();
    final cache = _openCache(dir);
    const url = 'https://i.pximg.net/short.jpg';
    await expectLater(
      _store(cache, url, [_bytes(0, 50), _bytes(1, 50)], len: 150),
      throwsA(_cacheErr),
    );
    expect(await _lookup(cache, url), isNull);
    expect(await dir.list().isEmpty, isTrue);
  });

  test(
    'a directory cleared while the app runs is recreated by the next write',
    () async {
      final dir = _freshDir();
      final cache = _openCache(dir);
      await dir.delete(recursive: true);
      const url = 'https://i.pximg.net/after-clear.jpg';
      await _store(cache, url, [
        _bytes(0, 10),
      ], len: 10).timeout(const Duration(seconds: 5));
      expect(await (await _lookup(cache, url))!.readAsBytes(), _bytes(0, 10));
    },
  );

  test(
    'a write the cache cannot hold fails alone and lets go of the body',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final bodyReleased = Completer<bool>();
      unawaited(
        server.forEach((req) async {
          req.response
            ..statusCode = 200
            ..contentLength = 1024
            ..add(_bytes(0, 10));
          await req.response.flush();
          try {
            await req.response.done.timeout(const Duration(seconds: 3));
          } on Object {
            // Client dropped connection as expected.
          }
          if (!bodyReleased.isCompleted) bodyReleased.complete(true);
        }),
      );

      final dir = _freshDir();
      final cache = _openCache(dir, {
        'devLoopbackOrigin': 'http://127.0.0.1:${server.port}',
      });
      await dir.delete(recursive: true);
      File(dir.path).writeAsStringSync('');
      addTearDown(() {
        if (File(dir.path).existsSync()) File(dir.path).deleteSync();
      });

      final unhandled = <Object>[];
      final outcome = Completer<Object?>();
      runZonedGuarded(() {
        unawaited(
          native.ParfaitImagePipelineBridge.fetch(
            pipeline: cache,
            url: 'https://i.pximg.net/nowhere.jpg',
            foreground: true,
          ).then((_) => outcome.complete(null), onError: outcome.complete),
        );
      }, (error, _) => unhandled.add(error));

      expect(
        await outcome.future.timeout(const Duration(seconds: 5)),
        _cacheErr,
      );
      expect(
        await bodyReleased.future.timeout(const Duration(seconds: 5)),
        isTrue,
      );
      expect(unhandled, isEmpty);
    },
  );

  test('oldest entries are evicted once the size cap is exceeded', () async {
    final cache = _openCache(_freshDir(), {'maxCacheBytes': 1000});
    for (var i = 0; i < 4; i++) {
      await _store(cache, 'https://i.pximg.net/$i.jpg', [_bytes(i, 400)]);
    }
    expect(pipelineStats(cache).entryCount, 2);
    expect(await _lookup(cache, 'https://i.pximg.net/0.jpg'), isNull);
    expect(await _lookup(cache, 'https://i.pximg.net/1.jpg'), isNull);
    expect(await _lookup(cache, 'https://i.pximg.net/2.jpg'), isNotNull);
    expect(await _lookup(cache, 'https://i.pximg.net/3.jpg'), isNotNull);
    expect(pipelineStats(cache).totalBytes, 800);
  });

  test('a lookup refreshes recency — the read one survives eviction', () async {
    final cache = _openCache(_freshDir(), {'maxCacheBytes': 1000});
    await _store(cache, 'https://i.pximg.net/0.jpg', [_bytes(0, 400)]);
    await _store(cache, 'https://i.pximg.net/1.jpg', [_bytes(1, 400)]);
    expect(await _lookup(cache, 'https://i.pximg.net/0.jpg'), isNotNull);
    await _store(cache, 'https://i.pximg.net/2.jpg', [_bytes(2, 400)]);
    expect(await _lookup(cache, 'https://i.pximg.net/0.jpg'), isNotNull);
    expect(await _lookup(cache, 'https://i.pximg.net/1.jpg'), isNull);
  });

  test('reopen rebuilds the index and keeps mtime order', () async {
    final dir = _freshDir();
    var cache = _openCache(dir, {
      'initialClockMs': DateTime.utc(2030, 1, 1, 12).millisecondsSinceEpoch,
    });
    await _store(cache, 'https://i.pximg.net/old.jpg', [_bytes(0, 300)]);
    await _store(cache, 'https://i.pximg.net/new.jpg', [_bytes(1, 300)]);
    pipelineSync(cache, 'advance_clock_ms', {
      'deltaMs': const Duration(hours: 1).inMilliseconds,
    });
    expect(
      await _lookup(cache, 'https://i.pximg.net/old.jpg', awaitMtime: true),
      isNotNull,
    );

    cache = _openCache(dir, {'maxCacheBytes': 400});
    expect(pipelineStats(cache).entryCount, 1);
    expect(pipelineStats(cache).totalBytes, 300);
    expect(await _lookup(cache, 'https://i.pximg.net/old.jpg'), isNotNull);
    expect(await _lookup(cache, 'https://i.pximg.net/new.jpg'), isNull);
  });

  test('remove deletes the file and frees the budget', () async {
    final cache = _openCache(_freshDir(), {'maxCacheBytes': 500});
    const url = 'https://i.pximg.net/a.jpg';
    await _store(cache, url, [_bytes(0, 400)]);
    await pipelineAsync(cache, 'evict_url', {'url': url});
    expect(await _lookup(cache, url), isNull);
    expect(pipelineStats(cache).totalBytes, 0);
    await pipelineAsync(cache, 'evict_url', {'url': url});
  });

  test('open creates a missing directory', () async {
    final dir = Directory('${_freshDir().path}/nested/cache');
    final cache = _openCache(dir);
    expect(dir.existsSync(), isTrue);
    await _store(cache, 'https://i.pximg.net/a.jpg', [_bytes(0, 10)]);
    expect(await _lookup(cache, 'https://i.pximg.net/a.jpg'), isNotNull);
  });

  test('a file deleted behind the index misses and frees its budget', () async {
    final cache = _openCache(_freshDir());
    final file = await _store(cache, 'https://i.pximg.net/a.jpg', [
      _bytes(0, 400),
    ]);
    await file.delete();
    expect(await _lookup(cache, 'https://i.pximg.net/a.jpg'), isNull);
    expect(pipelineStats(cache).entryCount, 0);
    expect(pipelineStats(cache).totalBytes, 0);
  });

  group('deleteLegacyImageCache', () {
    late Directory temp;
    late Directory support;
    setUp(() {
      final root = testTempDir('parfait-legacy-');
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
          touch(temp, '$imageCacheDirectoryName/ab/abc123'),
          touch(temp, 'share.png'),
          touch(support, 'logs/crash.log'),
        ];
        final deleted = await deleteLegacyImageCache(
          temp: temp,
          support: support,
        );
        expect(deleted, [
          p.join(temp.path, 'parfait_images'),
          for (final f in index) f.path,
          p.join(support.path, 'widget_snapshot'),
        ]);
        expect(
          Directory(p.join(temp.path, 'parfait_images')).existsSync(),
          isFalse,
        );
        expect(index.where((f) => f.existsSync()), isEmpty);
        expect(kept.where((f) => !f.existsSync()), isEmpty);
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
    final cache = _openCache(testTempDir('parfait_buf_cache_'));
    final chunks = List<List<int>>.generate(
      30,
      (i) => List<int>.filled(10 * 1024, i & 0xff),
    );
    final expected = [for (final c in chunks) ...c];
    final file = await _store(
      cache,
      'https://i.pximg.net/img-original/img/buffered.png',
      chunks,
      len: expected.length,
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
      final bytesA = _bytes(3, 512), bytesB = _bytes(9, 768);

      final seedCache = _openCache(dir);
      await _store(seedCache, urlA, [bytesA]);
      final staleTmp = File('${dir.path}/${_keyFor(seedCache, urlB)}.tmp-0');
      await staleTmp.writeAsBytes(_bytes(1, 64));

      final releaseTail = Completer<void>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      unawaited(
        server.forEach((req) async {
          req.response
            ..statusCode = 200
            ..contentLength = bytesB.length
            ..add(bytesB.sublist(0, 256));
          await req.response.flush();
          await releaseTail.future;
          req.response.add(bytesB.sublist(256));
          await req.response.close();
        }),
      );

      final cache = _openCache(dir, {
        'deferredCacheScan': true,
        'devLoopbackOrigin': 'http://127.0.0.1:${server.port}',
      });
      final storeFuture = native.ParfaitImagePipelineBridge.fetch(
        pipeline: cache,
        url: urlB,
        foreground: true,
      );
      await pollUntil(
        () => dir.listSync().any(
          (f) => f.path.contains('.tmp') && f.path != staleTmp.path,
        ),
      );

      final (hit1, hit2, _) = await (
        pipelineAsync(cache, 'peek_cached', {'url': urlA}),
        pipelineAsync(cache, 'peek_cached', {'url': urlA}),
        pipelineAsync(cache, 'wait_cache_ready'),
      ).wait;
      expect(hit1['bytes'], bytesA.length);
      expect(hit2['bytes'], bytesA.length);
      expect(await staleTmp.exists(), isFalse);

      releaseTail.complete();
      expect(await File((await storeFuture).path).readAsBytes(), bytesB);
      expect(pipelineStats(cache).entryCount, 2);
      expect(pipelineStats(cache).totalBytes, bytesA.length + bytesB.length);
    },
  );
}
