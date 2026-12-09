import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../network/data_worker.dart';
import '../platform/app_storage_paths.dart';
import 'watch_later_database.dart';
import 'watch_later_repository.dart';

final watchLaterDatabaseProvider = Provider<WatchLaterDatabase>((ref) {
  final database = WatchLaterDatabase(
    databasePath: ref
        .watch(appStoragePathsProvider)
        .databasePath(WatchLaterDatabase.databaseName),
  );
  ref.onDispose(database.close);
  return database;
});

final watchLaterRepositoryProvider = Provider<WatchLaterRepository>(
  (ref) => WatchLaterRepository(
    database: ref.watch(watchLaterDatabaseProvider),
    worker: ref.watch(dataWorkerProvider),
  ),
);
