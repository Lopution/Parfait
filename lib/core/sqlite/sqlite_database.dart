/// Shared native Rust SQLite (`parfait-storage` via `parfait_native`)
/// connection lifecycle owner for all 6 local app databases (`actions.db`,
/// `history.db`, `feeds.db`, `watchlater.db`, `local_novels.db`,
/// `recommendation.db`).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:parfait_native/parfait_native.dart' as native;
import 'package:path/path.dart' as path;

import '../network/native_runtime_gate.dart';
import '../platform/app_storage_paths.dart';

/// Sentinel database path instructing `parfait-storage` to open an isolated
/// private in-memory SQLite instance (`TEST-07`).
const String inMemoryDatabasePath = ':memory:';

/// Execution strategy for crossing the native SQLite FFI boundary.
enum SqliteExecutionMode {
  /// Synchronous FFI inside a Dart microtask so `testWidgets` (`FakeAsync`)
  /// flushes database replies without waiting on external `ReceivePort`s.
  syncInProcess,

  /// Offloads disk SQLite I/O onto Rust's `tokio::task::spawn_blocking` pool.
  asyncBlockingPool,
}

/// Selects the native SQLite execution mode.
SqliteExecutionMode sqliteExecutionMode({required bool isTest}) => isTest
    ? SqliteExecutionMode.syncInProcess
    : SqliteExecutionMode.asyncBlockingPool;

/// SQLite / filesystem error thrown by `parfait-storage`.
class DatabaseException implements Exception {
  const DatabaseException(this.message);

  final String message;

  @override
  String toString() => 'DatabaseException($message)';
}

/// Maps a structured [native.StorageFfiError] to the domain Dart exception type
/// expected by repositories and tests (`SQLITE-01`, `SQLITE-02`).
Never throwMappedStorageError(native.StorageFfiError error) {
  switch (error.kind) {
    case native.StorageFfiErrorKind.closed:
    case native.StorageFfiErrorKind.downgradeRefused:
      throw StateError(error.message);
    case native.StorageFfiErrorKind.invalidArgument:
      throw ArgumentError(error.message);
    case native.StorageFfiErrorKind.corruptData:
      throw FormatException(error.message);
    case native.StorageFfiErrorKind.sqlite:
    case native.StorageFfiErrorKind.io:
      throw DatabaseException(error.message);
  }
}

/// Live connection handle wrapping one `NativeStorageDb` instance.
class SqliteConnection {
  SqliteConnection(this._handle, {required bool useSync})
    : _useSync = useSync,
      _bypassGate = false,
      _gateState = _SerialGate();

  SqliteConnection._scoped(this._handle, this._useSync, this._gateState)
    : _bypassGate = true;

  final native.NativeStorageDb _handle;
  final bool _useSync;
  final bool _bypassGate;
  final _SerialGate _gateState;

  native.NativeStorageDb get rawHandle => _handle;

  bool get useSync => _useSync;

  bool get isOpen => !native.storageIsClosedSync(db: _handle);

  Future<void> _waitGate() async {
    if (_bypassGate) return;
    while (_gateState.pending != null) {
      await _gateState.pending;
    }
  }

  /// Runs a native storage FFI call under this connection's serial gate,
  /// mapping [native.StorageFfiError] to domain exceptions.
  Future<T> runNative<T>(
    FutureOr<T> Function(native.NativeStorageDb handle, bool useSync) op,
  ) async {
    await _waitGate();
    try {
      return await op(_handle, _useSync);
    } on native.StorageFfiError catch (error) {
      throwMappedStorageError(error);
    }
  }

  /// Dispatches one typed command object to `parfait-storage` and decodes its
  /// JSON response.
  Future<Object?> call(Map<String, Object?> request) =>
      runNative((handle, useSync) async {
        final encoded = jsonEncode(request);
        final raw = useSync
            ? native.storageCallSync(db: handle, requestJson: encoded)
            : await native.storageCallAsync(db: handle, requestJson: encoded);
        return jsonDecode(raw);
      });

  /// Executes a raw SQL batch (used by diagnostic and schema-upgrade tests).
  @visibleForTesting
  Future<void> execute(String sql) async {
    await call({'op': 'raw_exec_batch', 'sql': sql});
  }

  /// Inserts one row into [table] via a parameterized SQL `INSERT` (tests).
  @visibleForTesting
  Future<int> insert(String table, Map<String, Object?> values) async {
    final cols = values.keys.toList(growable: false);
    final placeholders = List.filled(cols.length, '?').join(', ');
    final args = [for (final k in cols) values[k]];
    final res =
        await call({
              'op': 'raw_exec_params',
              'sql':
                  'INSERT INTO $table (${cols.join(', ')}) VALUES ($placeholders)',
              'params_json': jsonEncode(args),
            })
            as Map<String, Object?>;
    return (res['rowid']! as num).toInt();
  }

  /// Executes a raw query or PRAGMA and returns column-keyed maps (tests).
  @visibleForTesting
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) async {
    final decoded =
        await call({
              'op': 'raw_query',
              'sql': sql,
              if (arguments != null && arguments.isNotEmpty)
                'params_json': jsonEncode(arguments),
            })
            as List<Object?>;
    return [for (final row in decoded) (row! as Map<String, Object?>)];
  }

  /// Reads `PRAGMA user_version` (tests).
  @visibleForTesting
  Future<int> getVersion() async {
    final rows = await rawQuery('PRAGMA user_version');
    return (rows.single.values.first! as num).toInt();
  }

  /// Runs [action] exclusively ahead of other Dart callers on this connection
  /// (used by tests to stage a concurrent failure before a queued write).
  @visibleForTesting
  Future<T> transaction<T>(
    Future<T> Function(SqliteConnection txn) action,
  ) async {
    await _waitGate();
    final completer = Completer<void>();
    _gateState.pending = completer.future;
    final scoped = SqliteConnection._scoped(_handle, _useSync, _gateState);
    try {
      return await action(scoped);
    } finally {
      if (identical(_gateState.pending, completer.future)) {
        _gateState.pending = null;
      }
      completer.complete();
    }
  }

  Future<void> close() async {
    if (_useSync) {
      native.storageCloseSync(db: _handle);
    } else {
      await native.storageCloseAsync(db: _handle);
    }
  }
}

class _SerialGate {
  Future<void>? pending;
}

/// Owns one lazy native SQLite connection, serializing concurrent opens and
/// closes (`SQLITE-01`, `SQLITE-02`).
class SqliteDatabase {
  SqliteDatabase({
    required native.StorageDbKindDto kind,
    required String databaseName,
    required int schemaVersion,
    String? closedMessage,
    String? databasePath,
    @visibleForTesting bool? useInMemoryByDefault,
    @visibleForTesting bool? useSyncBridge,
    @visibleForTesting Future<String> Function()? resolveDatabasesDir,
    @visibleForTesting
    Future<native.NativeStorageDb> Function(
      native.StorageDbKindDto kind,
      String? path,
    )?
    openHandle,
    @visibleForTesting
    Future<void> Function(SqliteConnection conn)? onConfigure,
  }) : assert(schemaVersion >= 1),
       _kind = kind,
       _databaseName = databaseName,
       _closedMessage = closedMessage ?? '$databaseName is closed',
       _databasePath = databasePath,
       _useInMemoryByDefault =
           useInMemoryByDefault ??
           (Platform.environment['FLUTTER_TEST'] == 'true'),
       _useSyncBridge =
           useSyncBridge ??
           (sqliteExecutionMode(
                 isTest: Platform.environment['FLUTTER_TEST'] == 'true',
               ) ==
               SqliteExecutionMode.syncInProcess),
       _resolveDatabasesDir =
           resolveDatabasesDir ?? AppStoragePaths.resolveDefaultDatabasesDir,
       _openHandle = openHandle,
       _onConfigure = onConfigure;

  final native.StorageDbKindDto _kind;
  final String _databaseName;
  final String _closedMessage;
  final String? _databasePath;
  final bool _useInMemoryByDefault;
  final bool _useSyncBridge;
  final Future<String> Function() _resolveDatabasesDir;
  final Future<native.NativeStorageDb> Function(
    native.StorageDbKindDto kind,
    String? path,
  )?
  _openHandle;
  final Future<void> Function(SqliteConnection conn)? _onConfigure;

  Future<SqliteConnection>? _databaseFuture;
  Future<void>? _closeFuture;

  bool get _closed => _closeFuture != null;

  /// Lazily opens and caches the single connection, serializing first access.
  Future<SqliteConnection> get database {
    if (_closed) {
      return Future<SqliteConnection>.error(StateError(_closedMessage));
    }
    return _databaseFuture ??= _open();
  }

  Future<SqliteConnection> _open() async {
    final resolvedPath = _databasePath ?? await _defaultPath();
    if (_closed) {
      throw StateError(_closedMessage);
    }
    final isInMemory = resolvedPath == inMemoryDatabasePath;
    if (!native.ParfaitNative.isInitialized) {
      await (NativeRuntimeGate.ready ?? native.ParfaitNative.init());
      if (_closed) throw StateError(_closedMessage);
    }

    if (!isInMemory && _databasePath == null) {
      final legacy = AppStoragePaths.legacyDesktopSqfliteDatabasePath(
        _databaseName,
      );
      if (legacy != null &&
          legacy != resolvedPath &&
          File(legacy).existsSync() &&
          !File(resolvedPath).existsSync()) {
        try {
          if (_useSyncBridge) {
            native.storageMigrateLegacyFileSync(
              fromPath: legacy,
              toPath: resolvedPath,
            );
          } else {
            await native.storageMigrateLegacyFileAsync(
              fromPath: legacy,
              toPath: resolvedPath,
            );
          }
        } on native.StorageFfiError catch (error) {
          throwMappedStorageError(error);
        }
        if (_closed) throw StateError(_closedMessage);
      }
    }

    final nativePath = isInMemory ? null : resolvedPath;
    final native.NativeStorageDb handle;
    try {
      if (_openHandle case final opener?) {
        handle = await opener(_kind, nativePath);
      } else if (_useSyncBridge) {
        handle = native.storageOpenSync(kind: _kind, path: nativePath);
      } else {
        handle = await native.storageOpenAsync(kind: _kind, path: nativePath);
      }
    } on native.StorageFfiError catch (error) {
      throwMappedStorageError(error);
    }

    final conn = SqliteConnection(handle, useSync: _useSyncBridge);
    if (_onConfigure case final configure?) {
      try {
        await configure(conn);
      } catch (_) {
        if (conn.isOpen) await conn.close();
        rethrow;
      }
    }
    return conn;
  }

  /// Under `flutter test`, an omitted path resolves in memory so widget tests
  /// leave no files or rows behind. Production resolves `<dir>/<name>`.
  Future<String> _defaultPath() async {
    if (_useInMemoryByDefault) {
      return inMemoryDatabasePath;
    }
    return path.join(await _resolveDatabasesDir(), _databaseName);
  }

  /// Closes the connection idempotently, awaiting any in-flight open or close.
  Future<void> close() => _closeFuture ??= _close();

  Future<void> _close() async {
    final future = _databaseFuture;
    _databaseFuture = null;
    if (future == null) return;
    final SqliteConnection db;
    try {
      db = await future;
    } on Object {
      // The open failed (e.g. a refused downgrade) or aborted on close.
      return;
    }
    if (db.isOpen) await db.close();
  }
}

/// Opens a raw SQLite file without enforcing an app schema (for tests seeding
/// legacy v1/v2 or future v(N+1) database files).
@visibleForTesting
Future<SqliteConnection> openRawSqliteDatabase(
  String filePath, {
  int? version,
  Future<void> Function(SqliteConnection db)? onCreate,
}) async {
  if (!native.ParfaitNative.isInitialized) {
    await (NativeRuntimeGate.ready ?? native.ParfaitNative.init());
  }
  final handle = native.storageOpenSync(
    kind: native.StorageDbKindDto.raw,
    path: filePath,
  );
  final conn = SqliteConnection(handle, useSync: true);
  if (onCreate != null) {
    await onCreate(conn);
  }
  if (version != null) {
    await conn.execute('PRAGMA user_version = $version');
  }
  return conn;
}
