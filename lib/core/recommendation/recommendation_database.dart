/// Native SQLite connection owner for `recommendation.db` (6 tables, schema v2,
/// `foreign_keys`, and v1->v2 upgrade live in `parfait-storage::recommendation`).
library;

import 'package:parfait_native/parfait_native.dart' as native;

import '../sqlite/sqlite_database.dart';

/// Owns the single lazy SQLite connection used by the local recommendation engine.
class RecommendationDatabase extends SqliteDatabase {
  RecommendationDatabase({super.databasePath})
    : super(
        kind: native.StorageDbKindDto.recommendation,
        databaseName: databaseName,
        schemaVersion: schemaVersion,
        closedMessage: 'recommendation database is closed',
      );

  static const databaseName = 'recommendation.db';
  static const signalsTable = 'rec_signal_events';
  static const softDislikesTable = 'rec_soft_dislikes';
  static const suppressionsTable = 'rec_profile_suppressions';
  static const impressionsTable = 'rec_impressions';
  static const seedCacheTable = 'rec_seed_cache';
  static const accountMetaTable = 'rec_account_meta';
  static const schemaVersion = 2;
}
