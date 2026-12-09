/// Local-novel library index: decoded TXT files copied into the app support
/// directory and indexed in `local_novels.db` via `parfait-storage::local_novels`.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import '../log.dart';
import '../network/data_worker.dart';
import '../platform/app_storage_paths.dart';
import '../platform/saf_tree.dart';
import 'local_novel_database.dart';
import 'local_novel_decoder.dart';

/// One indexed local novel.
class LocalNovel {
  const LocalNovel({
    required this.id,
    required this.title,
    required this.path,
    required this.charCount,
    required this.importedAt,
    this.author,
    this.encoding,
    this.readOffset,
    this.pixivNovelId,
    this.pixivSeriesId,
    this.pixivSeriesTitle,
  });

  final int id;
  final String title;
  final String? author;
  final String path;
  final int charCount;
  final DateTime importedAt;
  final LocalNovelEncoding? encoding;
  final int? readOffset;
  final int? pixivNovelId;
  final int? pixivSeriesId;
  final String? pixivSeriesTitle;

  bool get isPixivCached => pixivNovelId != null || pixivSeriesId != null;

  File get file => File(path);

  LocalNovel withReadOffset(int? readOffset) => LocalNovel(
    id: id,
    title: title,
    author: author,
    path: path,
    charCount: charCount,
    importedAt: importedAt,
    encoding: encoding,
    readOffset: readOffset,
    pixivNovelId: pixivNovelId,
    pixivSeriesId: pixivSeriesId,
    pixivSeriesTitle: pixivSeriesTitle,
  );
}

enum LocalNovelLimitKind { chars, paragraphs }

class LocalNovelTooLargeException implements Exception {
  const LocalNovelTooLargeException({
    required this.kind,
    required this.actual,
    required this.limit,
  });

  final LocalNovelLimitKind kind;
  final int actual;
  final int limit;

  @override
  String toString() =>
      'LocalNovelTooLargeException(${kind.name}: $actual > $limit)';
}

(String, LocalNovelEncoding, int) _decodeAndCountLocalNovel(Uint8List bytes) {
  final (text, encoding) = decodeLocalNovelText(bytes);
  var count = 1;
  for (var i = 0; i < text.length; i++) {
    if (text.codeUnitAt(i) == 0x0A) count += 1;
  }
  return (text, encoding, count);
}

class LocalNovelRepository {
  LocalNovelRepository({
    required LocalNovelDatabase database,
    DataWorker worker = const InlineDataWorker(),
  }) : _database = database,
       _worker = worker;

  final LocalNovelDatabase _database;
  final DataWorker _worker;

  static const maxImportBytes = 64 * 1024 * 1024;
  static const maxImportChars = 4 * 1024 * 1024;
  static const maxImportParagraphs = 100000;

  static Future<Directory> defaultNovelsDirectory() async {
    final support = await AppStoragePaths.active.resolveSupportDir();
    return Directory(path.join(support.path, 'local_novels'));
  }

  Future<List<LocalNovel>> list() async {
    final db = await _database.database;
    final rows = (await db.call({'op': 'local_novels_list'}))! as List<Object?>;
    return [for (final row in rows) _fromWire(row! as Map<String, Object?>)];
  }

  Future<LocalNovel?> get(int id) async {
    final db = await _database.database;
    final raw = await db.call({'op': 'local_novels_get', 'id': id});
    return raw == null ? null : _fromWire(raw as Map<String, Object?>);
  }

  Future<LocalNovel> importBytes({
    required String fileName,
    required Uint8List bytes,
    required Directory targetDir,
  }) async {
    if (bytes.length > maxImportBytes) {
      throw const DocumentTooLargeException(maxImportBytes);
    }
    final (text, encoding, paragraphs) = await _worker.run(
      _decodeAndCountLocalNovel,
      bytes,
      label: 'local_novel.decode',
    );
    if (text.length > maxImportChars) {
      throw LocalNovelTooLargeException(
        kind: LocalNovelLimitKind.chars,
        actual: text.length,
        limit: maxImportChars,
      );
    }
    if (paragraphs > maxImportParagraphs) {
      throw LocalNovelTooLargeException(
        kind: LocalNovelLimitKind.paragraphs,
        actual: paragraphs,
        limit: maxImportParagraphs,
      );
    }
    await targetDir.create(recursive: true);
    final file = await _createUniqueFile(targetDir, fileName);

    final importedAt = DateTime.now();
    final int id;
    try {
      await file.writeAsString(text, flush: true);
      final db = await _database.database;
      id =
          ((await db.call({
                    'op': 'local_novels_insert',
                    'title': _titleOf(fileName),
                    'author': null,
                    'path': file.path,
                    'char_count': text.length,
                    'imported_at_ms': importedAt.millisecondsSinceEpoch,
                    'read_offset': null,
                    'encoding': encoding.name,
                    'pixiv_novel_id': null,
                    'pixiv_series_id': null,
                    'pixiv_series_title': null,
                  }))!
                  as num)
              .toInt();
    } on Object {
      try {
        await file.delete();
      } on FileSystemException catch (error) {
        log('local novel: orphaned file not removed: $error');
      }
      rethrow;
    }
    return LocalNovel(
      id: id,
      title: _titleOf(fileName),
      path: file.path,
      charCount: text.length,
      importedAt: importedAt,
      encoding: encoding,
    );
  }

  final Map<String, Future<void>> _pixivSaveLocks = {};

  Future<LocalNovel> savePixivNovel({
    required String title,
    required String? author,
    required String text,
    required Directory targetDir,
    int? pixivNovelId,
    int? pixivSeriesId,
    String? pixivSeriesTitle,
  }) async {
    final lockKey = pixivNovelId != null
        ? 'novel:$pixivNovelId'
        : (pixivSeriesId != null ? 'series:$pixivSeriesId' : null);
    if (lockKey == null) {
      return _savePixivNovelUnlocked(
        title: title,
        author: author,
        text: text,
        targetDir: targetDir,
        pixivNovelId: pixivNovelId,
        pixivSeriesId: pixivSeriesId,
        pixivSeriesTitle: pixivSeriesTitle,
      );
    }
    final previous = _pixivSaveLocks[lockKey];
    final gate = Completer<void>();
    _pixivSaveLocks[lockKey] = gate.future;
    try {
      if (previous != null) await previous;
      return await _savePixivNovelUnlocked(
        title: title,
        author: author,
        text: text,
        targetDir: targetDir,
        pixivNovelId: pixivNovelId,
        pixivSeriesId: pixivSeriesId,
        pixivSeriesTitle: pixivSeriesTitle,
      );
    } finally {
      if (identical(_pixivSaveLocks[lockKey], gate.future)) {
        unawaited(_pixivSaveLocks.remove(lockKey));
      }
      gate.complete();
    }
  }

  Future<LocalNovel> _savePixivNovelUnlocked({
    required String title,
    required String? author,
    required String text,
    required Directory targetDir,
    int? pixivNovelId,
    int? pixivSeriesId,
    String? pixivSeriesTitle,
  }) async {
    final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (normalized.length > maxImportChars) {
      throw LocalNovelTooLargeException(
        kind: LocalNovelLimitKind.chars,
        actual: normalized.length,
        limit: maxImportChars,
      );
    }
    var paragraphs = 1;
    for (var i = 0; i < normalized.length; i++) {
      if (normalized.codeUnitAt(i) == 0x0A) paragraphs += 1;
    }
    if (paragraphs > maxImportParagraphs) {
      throw LocalNovelTooLargeException(
        kind: LocalNovelLimitKind.paragraphs,
        actual: paragraphs,
        limit: maxImportParagraphs,
      );
    }
    await targetDir.create(recursive: true);
    final db = await _database.database;
    LocalNovel? existing;
    if (pixivNovelId != null) {
      final raw = await db.call({
        'op': 'local_novels_find_by_pixiv_novel_id',
        'pixiv_novel_id': pixivNovelId,
      });
      if (raw != null) existing = _fromWire(raw as Map<String, Object?>);
    } else if (pixivSeriesId != null) {
      final raw = await db.call({
        'op': 'local_novels_find_by_pixiv_series_only',
        'pixiv_series_id': pixivSeriesId,
      });
      if (raw != null) existing = _fromWire(raw as Map<String, Object?>);
    }
    final importedAt = DateTime.now();
    if (existing != null) {
      final file = File(existing.path);
      await file.parent.create(recursive: true);
      await file.writeAsString(normalized, flush: true);
      final clampedOffset = existing.readOffset?.clamp(0, normalized.length);
      await db.call({
        'op': 'local_novels_update_pixiv',
        'id': existing.id,
        'title': title,
        'author': author,
        'char_count': normalized.length,
        'imported_at_ms': importedAt.millisecondsSinceEpoch,
        'read_offset': clampedOffset,
        'encoding': LocalNovelEncoding.utf8.name,
        'pixiv_novel_id': pixivNovelId,
        'pixiv_series_id': pixivSeriesId,
        'pixiv_series_title': pixivSeriesTitle,
      });
      return LocalNovel(
        id: existing.id,
        title: title,
        author: author,
        path: existing.path,
        charCount: normalized.length,
        importedAt: importedAt,
        encoding: LocalNovelEncoding.utf8,
        readOffset: clampedOffset,
        pixivNovelId: pixivNovelId,
        pixivSeriesId: pixivSeriesId,
        pixivSeriesTitle: pixivSeriesTitle,
      );
    }
    final file = await _createUniqueFile(targetDir, '$title.txt');
    final int id;
    try {
      await file.writeAsString(normalized, flush: true);
      id =
          ((await db.call({
                    'op': 'local_novels_insert',
                    'title': title,
                    'author': author,
                    'path': file.path,
                    'char_count': normalized.length,
                    'imported_at_ms': importedAt.millisecondsSinceEpoch,
                    'read_offset': null,
                    'encoding': LocalNovelEncoding.utf8.name,
                    'pixiv_novel_id': pixivNovelId,
                    'pixiv_series_id': pixivSeriesId,
                    'pixiv_series_title': pixivSeriesTitle,
                  }))!
                  as num)
              .toInt();
    } on Object {
      try {
        await file.delete();
      } on FileSystemException catch (error) {
        log('local novel: orphaned file not removed: $error');
      }
      rethrow;
    }
    return LocalNovel(
      id: id,
      title: title,
      author: author,
      path: file.path,
      charCount: normalized.length,
      importedAt: importedAt,
      encoding: LocalNovelEncoding.utf8,
      pixivNovelId: pixivNovelId,
      pixivSeriesId: pixivSeriesId,
      pixivSeriesTitle: pixivSeriesTitle,
    );
  }

  Future<void> delete(LocalNovel novel) async {
    final db = await _database.database;
    await db.call({'op': 'local_novels_delete', 'id': novel.id});
    final file = novel.file;
    if (await file.exists()) {
      await file.delete();
    }
  }

  Future<void> updateReadOffset(int id, int offset) async {
    final db = await _database.database;
    await db.call({
      'op': 'local_novels_update_read_offset',
      'id': id,
      'offset': offset,
    });
  }

  Future<File> _createUniqueFile(Directory dir, String fileName) async {
    var stem = _titleOf(fileName).replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    if (stem.isEmpty) stem = 'novel';
    for (var suffix = 0; ; suffix++) {
      final candidate = File(
        path.join(dir.path, suffix == 0 ? '$stem.txt' : '$stem-$suffix.txt'),
      );
      try {
        return await candidate.create(exclusive: true);
      } on PathExistsException {
        continue;
      }
    }
  }

  static String _titleOf(String fileName) {
    final base = path.basename(fileName);
    final dot = base.lastIndexOf('.');
    return dot > 0 ? base.substring(0, dot) : base;
  }

  LocalNovel _fromWire(Map<String, Object?> row) => LocalNovel(
    id: (row['id']! as num).toInt(),
    title: row['title']! as String,
    author: row['author'] as String?,
    path: row['path']! as String,
    charCount: (row['char_count'] as num?)?.toInt() ?? 0,
    importedAt: DateTime.fromMillisecondsSinceEpoch(
      (row['imported_at_ms']! as num).toInt(),
    ),
    encoding: LocalNovelEncoding.values.asNameMap()[row['encoding'] as String?],
    readOffset: (row['read_offset'] as num?)?.toInt(),
    pixivNovelId: (row['pixiv_novel_id'] as num?)?.toInt(),
    pixivSeriesId: (row['pixiv_series_id'] as num?)?.toInt(),
    pixivSeriesTitle: row['pixiv_series_title'] as String?,
  );
}

final localNovelDatabaseProvider = Provider<LocalNovelDatabase>((ref) {
  final database = LocalNovelDatabase(
    databasePath: ref
        .watch(appStoragePathsProvider)
        .databasePath(LocalNovelDatabase.databaseName),
  );
  ref.onDispose(database.close);
  return database;
});

final localNovelRepositoryProvider = Provider<LocalNovelRepository>((ref) {
  return LocalNovelRepository(
    database: ref.watch(localNovelDatabaseProvider),
    worker: ref.watch(dataWorkerProvider),
  );
});
