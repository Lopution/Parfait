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

(LocalNovelEncoding, int, String) _decodeAndWriteLocalNovelBytes(
  ({
    Uint8List bytes,
    String targetDirPath,
    String fileName,
    int maxChars,
    int maxParagraphs,
  })
  input,
) {
  final (text, encoding) = decodeLocalNovelText(input.bytes);
  final (charCount, destPath) = _validateAndWriteText(
    text,
    targetDirPath: input.targetDirPath,
    fileName: input.fileName,
    maxChars: input.maxChars,
    maxParagraphs: input.maxParagraphs,
  );
  return (encoding, charCount, destPath);
}

(LocalNovelEncoding, int, String) _importLocalNovelFileToPath(
  ({
    String sourcePath,
    String targetDirPath,
    int maxBytes,
    int maxChars,
    int maxParagraphs,
  })
  input,
) {
  final bytes = File(input.sourcePath).readAsBytesSync();
  if (bytes.length > input.maxBytes) {
    throw DocumentTooLargeException(input.maxBytes);
  }
  return _decodeAndWriteLocalNovelBytes((
    bytes: bytes,
    targetDirPath: input.targetDirPath,
    fileName: path.basename(input.sourcePath),
    maxChars: input.maxChars,
    maxParagraphs: input.maxParagraphs,
  ));
}

(int, String) _normalizeAndWriteLocalNovel(
  ({
    String text,
    String? destPath,
    String? targetDirPath,
    String? fileName,
    int maxChars,
    int maxParagraphs,
  })
  input,
) {
  final normalized = input.text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  return _validateAndWriteText(
    normalized,
    destPath: input.destPath,
    targetDirPath: input.targetDirPath,
    fileName: input.fileName,
    maxChars: input.maxChars,
    maxParagraphs: input.maxParagraphs,
  );
}

String _titleOfFileName(String fileName) {
  final base = path.basename(fileName);
  final dot = base.lastIndexOf('.');
  return dot > 0 ? base.substring(0, dot) : base;
}

File _createUniqueFileSync(String dirPath, String fileName) {
  Directory(dirPath).createSync(recursive: true);
  var stem = _titleOfFileName(
    fileName,
  ).replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  if (stem.isEmpty) stem = 'novel';
  for (var suffix = 0; ; suffix++) {
    final candidate = File(
      path.join(dirPath, suffix == 0 ? '$stem.txt' : '$stem-$suffix.txt'),
    );
    try {
      candidate.createSync(exclusive: true);
      return candidate;
    } on PathExistsException {
      continue;
    }
  }
}

(int, String) _validateAndWriteText(
  String text, {
  String? destPath,
  String? targetDirPath,
  String? fileName,
  required int maxChars,
  required int maxParagraphs,
}) {
  if (text.length > maxChars) {
    throw LocalNovelTooLargeException(
      kind: LocalNovelLimitKind.chars,
      actual: text.length,
      limit: maxChars,
    );
  }
  var paragraphs = 1;
  for (var i = 0; i < text.length; i++) {
    if (text.codeUnitAt(i) == 0x0A) paragraphs += 1;
  }
  if (paragraphs > maxParagraphs) {
    throw LocalNovelTooLargeException(
      kind: LocalNovelLimitKind.paragraphs,
      actual: paragraphs,
      limit: maxParagraphs,
    );
  }
  final File dest;
  if (destPath != null) {
    dest = File(destPath);
    dest.parent.createSync(recursive: true);
  } else {
    dest = _createUniqueFileSync(targetDirPath!, fileName!);
  }
  try {
    dest.writeAsStringSync(text, flush: true);
  } on Object {
    if (destPath == null) {
      try {
        dest.deleteSync();
      } on Object {
        // Best-effort cleanup of the newly created placeholder file.
      }
    }
    rethrow;
  }
  return (text.length, dest.path);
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
    return _importWithWorker(
      fileName: fileName,
      write: () => _worker.run(_decodeAndWriteLocalNovelBytes, (
        bytes: bytes,
        targetDirPath: targetDir.path,
        fileName: fileName,
        maxChars: maxImportChars,
        maxParagraphs: maxImportParagraphs,
      ), label: 'local_novel.decode_write'),
    );
  }

  /// Imports a TXT file directly from [sourcePath] inside [_worker] so neither
  /// raw file bytes nor the decoded string bounce through the UI isolate.
  Future<LocalNovel> importFile({
    required String sourcePath,
    required Directory targetDir,
  }) async {
    final stat = await File(sourcePath).stat();
    if (stat.type != FileSystemEntityType.file) {
      throw FileSystemException('Not a regular file', sourcePath);
    }
    if (stat.size > maxImportBytes) {
      throw const DocumentTooLargeException(maxImportBytes);
    }
    return _importWithWorker(
      fileName: path.basename(sourcePath),
      write: () => _worker.run(_importLocalNovelFileToPath, (
        sourcePath: sourcePath,
        targetDirPath: targetDir.path,
        maxBytes: maxImportBytes,
        maxChars: maxImportChars,
        maxParagraphs: maxImportParagraphs,
      ), label: 'local_novel.import_file'),
    );
  }

  Future<LocalNovel> _importWithWorker({
    required String fileName,
    required Future<(LocalNovelEncoding, int, String)> Function() write,
  }) async {
    final importedAt = DateTime.now();
    final (encoding, charCount, filePath) = await write();
    final file = File(filePath);
    final int id;
    try {
      final db = await _database.database;
      id =
          ((await db.call({
                    'op': 'local_novels_insert',
                    'title': _titleOfFileName(fileName),
                    'author': null,
                    'path': filePath,
                    'char_count': charCount,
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
      title: _titleOfFileName(fileName),
      path: filePath,
      charCount: charCount,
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
      final (charCount, _) = await _worker.run(_normalizeAndWriteLocalNovel, (
        text: text,
        destPath: existing.path,
        targetDirPath: null,
        fileName: null,
        maxChars: maxImportChars,
        maxParagraphs: maxImportParagraphs,
      ), label: 'local_novel.normalize_write');
      final clampedOffset = existing.readOffset?.clamp(0, charCount);
      await db.call({
        'op': 'local_novels_update_pixiv',
        'id': existing.id,
        'title': title,
        'author': author,
        'char_count': charCount,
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
        charCount: charCount,
        importedAt: importedAt,
        encoding: LocalNovelEncoding.utf8,
        readOffset: clampedOffset,
        pixivNovelId: pixivNovelId,
        pixivSeriesId: pixivSeriesId,
        pixivSeriesTitle: pixivSeriesTitle,
      );
    }
    final (charCount, filePath) = await _worker
        .run(_normalizeAndWriteLocalNovel, (
          text: text,
          destPath: null,
          targetDirPath: targetDir.path,
          fileName: '$title.txt',
          maxChars: maxImportChars,
          maxParagraphs: maxImportParagraphs,
        ), label: 'local_novel.normalize_write');
    final file = File(filePath);
    final int id;
    try {
      id =
          ((await db.call({
                    'op': 'local_novels_insert',
                    'title': title,
                    'author': author,
                    'path': filePath,
                    'char_count': charCount,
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
      path: filePath,
      charCount: charCount,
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
