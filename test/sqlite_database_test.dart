import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:parfait_native/parfait_native.dart' as native;
import 'package:path/path.dart' as path;

import 'package:parfait/core/sqlite/sqlite_database.dart';

import 'helpers/waits.dart';

void main() {
  SqliteDatabase subject({
    _GatedNativeOpener? opener,
    bool? inMemory,
    String? databasePath,
    Future<void> Function(SqliteConnection conn)? onConfigure,
  }) => SqliteDatabase(
    kind: native.StorageDbKindDto.watchLater,
    databaseName: 'sample.db',
    schemaVersion: 1,
    databasePath: databasePath,
    useInMemoryByDefault: inMemory,
    resolveDatabasesDir: opener?.resolveDir,
    openHandle: opener?.openHandle,
    onConfigure: onConfigure,
  );

  test('sqliteDatabaseFactory selects mobile sqflite or FLUTTER_TEST FFI', () {
    final prod = sqliteExecutionMode(isTest: false);
    final testMode = sqliteExecutionMode(isTest: true);
    expect(prod, SqliteExecutionMode.asyncBlockingPool);
    expect(prod == SqliteExecutionMode.syncInProcess, isFalse);
    expect(testMode, SqliteExecutionMode.syncInProcess);
  });

  test('concurrent first database access opens once', () async {
    final gate = Completer<void>();
    final opener = _GatedNativeOpener(openGate: gate);
    final db = subject(opener: opener);
    addTearDown(db.close);

    final futures = [db.database, db.database];
    gate.complete();
    final opened = await Future.wait(futures);
    expect(identical(opened[0], opened[1]), isTrue);
    expect(opener.openCalls, hasLength(1));
  });

  test(
    'concurrent close waits for in-flight openDatabase to finish closing',
    () async {
      final gate = Completer<void>();
      final opener = _GatedNativeOpener(openGate: gate);
      final db = subject(opener: opener);

      final openFuture = db.database;
      await Future<void>.delayed(Duration.zero);

      var done1 = false;
      var done2 = false;
      final c1 = db.close().then((_) => done1 = true);
      final c2 = db.close().then((_) => done2 = true);
      await Future<void>.delayed(Duration.zero);
      expect([done1, done2], [false, false]);

      gate.complete();
      final conn = await openFuture;
      await Future.wait([c1, c2]);
      expect([done1, done2, conn.isOpen], [true, true, false]);
    },
  );

  test(
    'close during async default path skips openDatabase and rejects open',
    () async {
      final pathGate = Completer<void>();
      final opener = _GatedNativeOpener(pathGate: pathGate);
      final db = subject(opener: opener, inMemory: false);

      final openError = expectLater(db.database, throwsStateError);
      await Future<void>.delayed(Duration.zero);
      final closeFuture = db.close();
      pathGate.complete();
      await Future.wait([closeFuture, openError]);
      expect(opener.openCalls, isEmpty);
    },
  );

  test(
    'routes default path to memory in test and <databasesPath>/<name> when enabled',
    () async {
      final dir = testTempDir('parfait-sqlite-');
      final expectedDisk = path.join(dir.path, 'sample.db');
      for (final (inMem, expectedNativePath, expectedOnDisk) in [
        (true, null, false),
        (false, expectedDisk, true),
      ]) {
        final opener = _GatedNativeOpener(dir: dir.path);
        final db = subject(opener: opener, inMemory: inMem);
        await db.database;
        await db.close();
        expect(opener.openCalls.single.$2, expectedNativePath);
        expect(opener.openCalls.single.$2 != null, expectedOnDisk);
      }
    },
  );

  test(
    'close is safe when never opened or failed and blocks later opens',
    () async {
      final closed = subject();
      await closed.close();
      await expectLater(closed.database, throwsStateError);

      final opener = _GatedNativeOpener(openError: StateError('fail'));
      final failed = subject(opener: opener);
      await expectLater(failed.database, throwsStateError);
      await failed.close();
    },
  );

  test(
    'configures busy_timeout and disk WAL before caller onConfigure',
    () async {
      final dir = testTempDir('parfait-wal-');
      Future<Object?> pragma(SqliteConnection db, String name) async =>
          (await db.rawQuery('PRAGMA $name')).single.values.first;
      final diskEvents = <String>[];
      final disk = subject(
        databasePath: path.join(dir.path, 'disk.db'),
        onConfigure: (db) async =>
            diskEvents.add('${await pragma(db, 'journal_mode')}'.toLowerCase()),
      );
      addTearDown(disk.close);
      final diskDb = await disk.database;
      expect(diskEvents, ['wal']);
      expect(await pragma(diskDb, 'busy_timeout'), 5000);
      // PRAGMA synchronous = NORMAL (1) pairs with WAL to avoid per-tx fsyncs.
      expect(await pragma(diskDb, 'synchronous'), 1);

      final mem = subject(inMemory: true);
      addTearDown(mem.close);
      final memDb = await mem.database;
      expect(await pragma(memDb, 'busy_timeout'), 5000);
      expect('${await pragma(memDb, 'journal_mode')}'.toLowerCase(), 'memory');
    },
  );
}

class _GatedNativeOpener {
  _GatedNativeOpener({this.openGate, this.pathGate, this.openError, this.dir});

  final Completer<void>? openGate;
  final Completer<void>? pathGate;
  final Object? openError;
  final String? dir;
  final List<(native.StorageDbKindDto, String?)> openCalls = [];

  Future<native.NativeStorageDb> openHandle(
    native.StorageDbKindDto kind,
    String? dbPath,
  ) async {
    openCalls.add((kind, dbPath));
    if (openGate case final gate?) await gate.future;
    if (openError case final error?) throw error;
    return native.storageOpenSync(kind: kind, path: dbPath);
  }

  Future<String> resolveDir() async {
    if (pathGate case final gate?) await gate.future;
    return dir ?? '.';
  }
}
