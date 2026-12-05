import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// The stored body did not match the length the response declared — the
/// file is deleted rather than committed, because a truncated image would
/// decode as garbage on the next hit.
class ImageCacheIncomplete implements Exception {
  const ImageCacheIncomplete(this.path, this.expected, this.received);

  final String path;
  final int expected;
  final int received;

  @override
  String toString() =>
      'ImageCacheIncomplete: $path expected $expected bytes, got $received';
}

/// On-disk image store owned by the background image worker.
///
/// Keys are `sha1` of the *canonical* request URL (before mirror rewriting),
/// so a mirror switch never invalidates entries. Files are written to
/// `<key>.tmp` and renamed onto `<key><ext>` atomically, so a hit can never
/// observe a partially written file; leftover `.tmp` files are swept on
/// open.
///
/// The index is in-memory and rebuilt from a directory scan on open —
/// no sqlite, no platform channels, both of which the worker isolate cannot
/// (and the main isolate should not) pay for during scroll. Eviction is
/// LRU by last access; hits update the in-memory order and the file mtime
/// so a restart keeps the same recency order.
class DiskImageCache {
  DiskImageCache._(
    this._dir, {
    this.maxBytes = defaultMaxBytes,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// The worker cache directory name under the system temp dir.
  static const directoryName = 'parfait_images_v2';

  /// Cache size ceiling.
  static const defaultMaxBytes = 256 * 1024 * 1024;

  static final _keyPattern = RegExp(r'^[0-9a-f]{40}(\.[a-z0-9]{1,5})?$');
  static final _extensionPattern = RegExp(r'\.([a-z0-9]{1,5})$');

  final Directory _dir;
  final int maxBytes;
  final DateTime Function() _clock;

  /// URL keys in LRU order — oldest first. Entry order and file mtime both
  /// express last access; the order is the authority while running, mtime
  /// is how the next launch rebuilds it.
  static const _mtimeTouchInterval = Duration(minutes: 10);

  final LinkedHashMap<String, _CacheEntry> _entries =
      LinkedHashMap<String, _CacheEntry>();
  final Set<String> _removedDuringScan = <String>{};
  final Set<String> _activeTmpNames = <String>{};
  var _tmpNonce = 0;
  var _totalBytes = 0;
  var _scanning = false;
  Future<void>? _scanFuture;

  int get totalBytes => _totalBytes;
  int get entryCount => _entries.length;
  Future<void> get scanComplete => _scanFuture ?? Future<void>.value();

  /// Opens the store over [dir] (created when missing), sweeping
  /// interrupted writes and rebuilding the index synchronously. Throws when
  /// [dir] cannot be created or listed — a store that cannot start must not
  /// pretend to exist (the worker reports the init failure instead of silently
  /// fetching without a cache).
  static DiskImageCache open(
    Directory dir, {
    int maxBytes = defaultMaxBytes,
    DateTime Function()? clock,
  }) {
    dir.createSync(recursive: true);
    return DiskImageCache._(dir, maxBytes: maxBytes, clock: clock).._scan();
  }

  /// Opens [dir] without blocking startup on a full directory stat scan.
  /// Call [finishScan] once ready; until the scan completes, [lookupEntry]
  /// falls back to direct content-addressed file probes so cached cold-start
  /// images render immediately.
  static DiskImageCache openDeferred(
    Directory dir, {
    int maxBytes = defaultMaxBytes,
    DateTime Function()? clock,
  }) {
    dir.createSync(recursive: true);
    return DiskImageCache._(dir, maxBytes: maxBytes, clock: clock)
      .._scanning = true;
  }

  /// Asynchronously populates the LRU index and sweeps `.tmp` files after
  /// [openDeferred] so the worker isolate can serve hits concurrently.
  Future<void> finishScan() {
    if (!_scanning) return _scanFuture ?? Future<void>.value();
    return _scanFuture ??= _scanAsync();
  }

  /// Content-addressed file base for [url]: sha1 hex plus the URL's own
  /// extension, so a saved/shared file keeps a sensible suffix.
  static String keyFor(String url) {
    final digest = sha1.convert(utf8.encode(url)).toString();
    final lastSegment = Uri.tryParse(url)?.pathSegments.lastOrNull ?? '';
    final match = _extensionPattern.firstMatch(lastSegment.toLowerCase());
    return match == null ? digest : '$digest${match.group(0)}';
  }

  /// The cached file for [url], or null on a miss (absent index entry or a
  /// file that vanished since the scan). A hit moves the entry to the LRU
  /// tail and updates its mtime once [_mtimeTouchInterval] has elapsed.
  Future<File?> lookup(String url) async => (await lookupEntry(url))?.$1;

  /// Like [lookup], returning the indexed byte size alongside [File] to avoid
  /// a second `stat`/`length` syscall on every cache hit. Pass
  /// [awaitMtime] `false` on scroll hot paths to avoid blocking hits on flash
  /// inode updates.
  Future<(File, int)?> lookupEntry(String url, {bool awaitMtime = true}) async {
    final key = keyFor(url);
    final now = _clock();
    final entry = _entries[key];
    final file = File(_filePath(key));
    if (entry == null) {
      if (!_scanning || _removedDuringScan.contains(key)) return null;
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) return null;
      // Re-check: a concurrent store, remove, or scan completion may have
      // raced while awaiting stat().
      if (_removedDuringScan.contains(key)) return null;
      if (!_scanning) {
        final current = _entries.remove(key);
        if (current == null) return null;
        final touch = now.difference(current.accessed) >= _mtimeTouchInterval;
        _entries[key] = _CacheEntry(
          current.size,
          touch ? now : current.accessed,
        );
        if (touch) {
          await _touchMtime(file, now, awaitMtime: awaitMtime);
        }
        return (file, current.size);
      }
      final existing = _entries.remove(key);
      if (existing != null) {
        _entries[key] = existing;
        return (file, existing.size);
      }
      _entries[key] = _CacheEntry(stat.size, now);
      _totalBytes += stat.size;
      await _touchMtime(
        file,
        now,
        previous: stat.modified,
        awaitMtime: awaitMtime,
      );
      return (file, stat.size);
    }
    if (!await file.exists()) {
      if (identical(_entries[key], entry)) {
        _entries.remove(key);
        _totalBytes -= entry.size;
      }
      return null;
    }
    final current = _entries.remove(key);
    if (current == null) return null;
    final touch = now.difference(current.accessed) >= _mtimeTouchInterval;
    _entries[key] = _CacheEntry(current.size, touch ? now : current.accessed);
    if (touch) {
      await _touchMtime(file, now, awaitMtime: awaitMtime);
    }
    return (file, current.size);
  }

  Future<void> _touchMtime(
    File file,
    DateTime now, {
    DateTime? previous,
    required bool awaitMtime,
  }) async {
    if (previous != null && now.difference(previous) < _mtimeTouchInterval) {
      return;
    }
    if (!awaitMtime) {
      unawaited(file.setLastModified(now).catchError((Object _) => file));
      return;
    }
    try {
      // Persisted recency: the next launch rebuilds LRU order from mtimes.
      await file.setLastModified(now);
    } on Object {
      // A read-only filesystem hit still counts as a hit.
    }
  }

  /// Buffers small TLS chunks (4–16 KiB) before writing through
  /// [RandomAccessFile.writeFrom] (matching download sink coalescing while
  /// keeping IMG-12's no-IOSink rule).
  static const _writeBufferBytes = 256 * 1024;

  /// Streams [body] into a temp file and commits it under [url]'s key.
  /// When [expectedLength] is given and the received byte count differs the
  /// partial file is deleted and [ImageCacheIncomplete] is thrown — only a
  /// complete body ever lands under a real key.
  Future<File> store(
    String url,
    Stream<List<int>> body, {
    int? expectedLength,
  }) async {
    final key = keyFor(url);
    final tmpName =
        '$key.tmp-${_clock().microsecondsSinceEpoch}-${++_tmpNonce}';
    final tmp = File('${_dir.path}/$tmpName');
    _activeTmpNames.add(tmpName);
    var written = 0;
    try {
      RandomAccessFile? file;
      try {
        // An explicit open with awaited writes, not an IOSink: a sink whose
        // file cannot be opened reports the error as uncaught, which ends the
        // worker isolate, and never completes its flush.
        try {
          file = await tmp.open(mode: FileMode.write);
        } on FileSystemException {
          // The system's "clear cache" can remove the directory while the app
          // runs; recreate it on demand rather than calling mkdir on every
          // write.
          await _dir.create(recursive: true);
          file = await tmp.open(mode: FileMode.write);
        }
      } on Object {
        // Nothing was read: release the body and its connection.
        await body.listen(null).cancel();
        rethrow;
      }
      final buffer = BytesBuilder(copy: false);
      try {
        await for (final chunk in body) {
          if (chunk.isEmpty) continue;
          written += chunk.length;
          if (buffer.isEmpty && chunk.length >= _writeBufferBytes) {
            await file.writeFrom(chunk);
          } else {
            buffer.add(chunk);
            if (buffer.length >= _writeBufferBytes) {
              await file.writeFrom(buffer.takeBytes());
            }
          }
        }
        if (buffer.isNotEmpty) {
          await file.writeFrom(buffer.takeBytes());
        }
        await file.close();
        file = null;
        if (expectedLength != null && expectedLength != written) {
          await tmp.delete();
          throw ImageCacheIncomplete(tmp.path, expectedLength, written);
        }
        await tmp.rename(_filePath(key));
      } on Object {
        if (file != null) {
          try {
            await file.close();
          } on Object {
            // Best-effort cleanup: the original error is the one that matters.
          }
        }
        if (await tmp.exists()) {
          try {
            await tmp.delete();
          } on Object {
            // Best-effort cleanup: the original error is the one that matters.
          }
        }
        rethrow;
      }
    } finally {
      _activeTmpNames.remove(tmpName);
    }
    _track(key, written);
    return File(_filePath(key));
  }

  /// Commits an in-memory [bytes] body (tests).
  Future<File> storeBytes(String url, Uint8List bytes) =>
      store(url, Stream<List<int>>.value(bytes), expectedLength: bytes.length);

  Future<void> remove(String url) async {
    final key = keyFor(url);
    if (_scanning) _removedDuringScan.add(key);
    final entry = _entries.remove(key);
    if (entry != null) {
      _totalBytes -= entry.size;
    } else if (!_scanning) {
      return;
    }
    try {
      await File(_filePath(key)).delete();
    } on Object {
      // Already gone — the index stays authoritative.
    }
  }

  Future<void> _scanAsync() async {
    try {
      final found = <(String key, _CacheEntry)>[];
      try {
        await for (final entity in _dir.list()) {
          if (entity is! File) continue;
          final name = entity.uri.pathSegments.last;
          if (name.contains('.tmp')) {
            if (_activeTmpNames.contains(name)) continue;
            try {
              await entity.delete();
            } on FileSystemException {
              // Already gone, or held by another writer; the next open retries.
            }
            continue;
          }
          if (!_keyPattern.hasMatch(name)) continue;
          if (_entries.containsKey(name) || _removedDuringScan.contains(name)) {
            continue;
          }
          final stat = await entity.stat();
          if (stat.type != FileSystemEntityType.file) continue;
          found.add((name, _CacheEntry(stat.size, stat.modified)));
        }
      } on FileSystemException {
        // Directory cleared externally (OS cache wipe or test teardown).
        return;
      }
      found.sort((a, b) => a.$2.accessed.compareTo(b.$2.accessed));
      final recent = Map<String, _CacheEntry>.of(_entries);
      _entries.clear();
      for (final (key, entry) in found) {
        if (recent.containsKey(key) || _removedDuringScan.contains(key)) {
          continue;
        }
        _entries[key] = entry;
        _totalBytes += entry.size;
      }
      _entries.addAll(recent);
    } finally {
      _scanning = false;
      _removedDuringScan.clear();
      _evictIfNeeded();
    }
  }

  void _scan() {
    final found = <(String key, _CacheEntry)>[];
    for (final entity in _dir.listSync()) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (name.contains('.tmp')) {
        // Interrupted write — a real key only ever exists complete. Swept
        // inline like the rest of the scan, so a reopened cache never races
        // its own cleanup.
        try {
          entity.deleteSync();
        } on FileSystemException {
          // Already gone, or held by another writer; the next open retries.
        }
        continue;
      }
      if (!_keyPattern.hasMatch(name)) continue;
      final stat = entity.statSync();
      found.add((name, _CacheEntry(stat.size, stat.modified)));
    }
    found.sort((a, b) => a.$2.accessed.compareTo(b.$2.accessed));
    for (final (key, entry) in found) {
      _entries[key] = entry;
      _totalBytes += entry.size;
    }
    _evictIfNeeded();
  }

  void _track(String key, int size) {
    _removedDuringScan.remove(key);
    final existing = _entries.remove(key);
    if (existing != null) _totalBytes -= existing.size;
    _entries[key] = _CacheEntry(size, _clock());
    _totalBytes += size;
    if (!_scanning) _evictIfNeeded();
  }

  void _evictIfNeeded() {
    while (_totalBytes > maxBytes && _entries.isNotEmpty) {
      final key = _entries.keys.first;
      _totalBytes -= _entries.remove(key)!.size;
      unawaited(File(_filePath(key)).delete().catchError((_) => File('')));
    }
  }

  String _filePath(String key) => '${_dir.path}/$key';
}

class _CacheEntry {
  const _CacheEntry(this.size, this.accessed);

  final int size;
  final DateTime accessed;
}
