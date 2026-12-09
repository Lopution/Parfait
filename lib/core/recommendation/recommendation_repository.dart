/// Account-scoped SQLite repository backed by `parfait-storage`
/// (`recommendation.db`) for durable recommendation signals, soft dislikes,
/// user profile suppressions, local rebuilds, backup sync, and direct native
/// taste profile synthesis.
library;

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:parfait_native/parfait_native.dart' as native;

import '../entity/illust_entity.dart';
import '../history/history_repository.dart';
import '../mute/mute_models.dart';
import '../network/data_worker.dart';
import '../watchlater/watch_later_repository.dart';
import 'action_probability_model.dart';
import 'recommendation_cache_store.dart';
import 'recommendation_database.dart';
import 'recommendation_maintenance.dart';
import 'recommendation_models.dart';
import 'recommendation_native_codec.dart';
import 'taste_profile_engine.dart';

void _markNativeProfileBuild(Object? _) {}

/// Persists durable recommendation state and delegates ephemeral cache tables
/// (`rec_impressions`, `rec_seed_cache`, `rec_account_meta`) to
/// [RecommendationCacheStore].
class RecommendationRepository {
  RecommendationRepository({
    required RecommendationDatabase database,
    DateTime Function()? now,
    DataWorker worker = const InlineDataWorker(),
  }) : _database = database,
       _now = now ?? _defaultNow {
    _cache = RecommendationCacheStore(
      database: database,
      now: _now,
      worker: worker,
    );
  }

  static DateTime _defaultNow() => clock.now();
  static const int maxSignalsPerAccount = 2000;
  static const double maxSoftPenalty = 3.0;
  static const double workTagSoftPenalty = 0.8;
  static const double workAuthorSoftPenalty = 1.2;

  final RecommendationDatabase _database;
  final DateTime Function() _now;
  late final RecommendationCacheStore _cache;
  final _changes = StreamController<String>.broadcast();
  final _dislikeChanges = StreamController<String>.broadcast();
  int _changeVersion = 0;
  int _structuralVersion = 0;

  /// Monotonic counter incremented on every durable state mutation.
  int get changeVersion => _changeVersion;

  /// Monotonic counter incremented on structural/negative mutations (dislikes,
  /// suppressions, removals, resets) that require immediate profile rebuilds.
  int get structuralVersion => _structuralVersion;

  /// Emits the affected `accountId` on durable writes; [dislikeChanges] fires
  /// only when soft dislikes may have changed.
  Stream<String> get changes => _changes.stream;
  Stream<String> get dislikeChanges => _dislikeChanges.stream;

  void _emitChange(
    String accountId, {
    bool dislikes = false,
    bool structural = true,
    int delta = 1,
  }) {
    _changeVersion += delta;
    if (structural) _structuralVersion++;
    if (!_changes.isClosed) _changes.add(accountId);
    if (dislikes && !_dislikeChanges.isClosed) _dislikeChanges.add(accountId);
  }

  void dispose() {
    unawaited(_changes.close());
    unawaited(_dislikeChanges.close());
  }

  /// Synthesizes [TasteProfile] directly inside Rust from `recommendation.db`
  /// without marshaling up to 2,000 raw signals across FFI.
  Future<TasteProfile> buildProfileFromDb({
    required String accountId,
    RecommendationContentType contentType = RecommendationContentType.illust,
    DateTime? now,
    TagFoldTable? tagFold,
    MuteFilterSnapshot? mutes,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final nowMicros = (now ?? _now()).toUtc().microsecondsSinceEpoch;
    final ct = recContentTypeToDto(contentType);
    final foldDto = tagFold?.toNativeDto();
    final muteDto = recMuteFilterToDto(mutes);
    final dto = await db.runNative<native.RecTasteProfileDto>(
      (handle, useSync) => useSync
          ? native.storageRecBuildProfileSync(
              db: handle,
              accountId: accountId,
              contentType: ct,
              nowMicros: nowMicros,
              tagFold: foldDto,
              mutes: muteDto,
            )
          : native.storageRecBuildProfileAsync(
              db: handle,
              accountId: accountId,
              contentType: ct,
              nowMicros: nowMicros,
              tagFold: foldDto,
              mutes: muteDto,
            ),
    );
    return recTasteProfileFromDto(dto);
  }

  /// Synthesizes [TasteProfile], [NegativeSkipEvidence], and recent impressions
  /// in one Rust `recommendation.db` pass without marshaling raw signals across
  /// FFI.
  Future<
    ({
      TasteProfile profile,
      NegativeSkipEvidence skipEvidence,
      List<ImpressionRecord> impressions,
    })
  >
  buildProfileAndSkipFromDb({
    required String accountId,
    required Set<int> recentViewedIds,
    RecommendationContentType contentType = RecommendationContentType.illust,
    Duration impressionWindow = const Duration(days: 7),
    DateTime? now,
    TagFoldTable? tagFold,
    MuteFilterSnapshot? mutes,
    DataWorker? worker,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final nowMicros = (now ?? _now()).toUtc().microsecondsSinceEpoch;
    final ct = recContentTypeToDto(contentType);
    final viewed = native.Int64List.fromList(
      recentViewedIds.toList(growable: false),
    );
    final foldDto = tagFold?.toNativeDto();
    final muteDto = recMuteFilterToDto(mutes);

    final out = await db.runNative<native.RecDbProfileAndSkipOutputDto>((
      handle,
      useSync,
    ) async {
      if (useSync) {
        final dto = native.storageRecBuildProfileAndSkipSync(
          db: handle,
          accountId: accountId,
          contentType: ct,
          nowMicros: nowMicros,
          impressionWindowMicros: impressionWindow.inMicroseconds,
          recentViewedIds: viewed,
          tagFold: foldDto,
          mutes: muteDto,
        );
        if (worker != null && worker is! IsolateDataWorker) {
          await worker.run(
            _markNativeProfileBuild,
            null,
            label: 'rec.profile_and_skip',
          );
        }
        return dto;
      }
      return native.storageRecBuildProfileAndSkipAsync(
        db: handle,
        accountId: accountId,
        contentType: ct,
        nowMicros: nowMicros,
        impressionWindowMicros: impressionWindow.inMicroseconds,
        recentViewedIds: viewed,
        tagFold: foldDto,
        mutes: muteDto,
      );
    });
    return (
      profile: recTasteProfileFromDto(out.profile),
      skipEvidence: recSkipFromDto(out.skipEvidence),
      impressions: [
        for (final r in out.impressions)
          ImpressionRecord(
            workId: r.workId,
            showCount: r.showCount,
            authorId: r.authorId,
            tags: r.tags,
          ),
      ],
    );
  }

  /// Records or updates one positive interaction signal.
  ///
  /// For [RecommendationSignalKind.dwell], preserves the stronger decayed
  /// weight (`max(decayedOld, newWeight)`) so a brief return glance never
  /// erases an earlier deep view.
  Future<void> recordSignal(RecommendationSignal signal) async {
    _validateAccount(signal.accountId);
    if (signal.workId <= 0 || signal.weight <= 0) return;
    final db = await _database.database;
    await db.call({
      'op': 'rec_record_signal',
      'signal': recSignalToWire(signal),
    });
    _emitChange(signal.accountId, structural: false);
  }

  /// Inserts a batch of non-dwell positive signals (e.g. bookmark warm-up) in
  /// one transaction and emits a single change notification per account.
  Future<void> recordSignalsBatch(List<RecommendationSignal> signals) async {
    final valid = [
      for (final s in signals)
        if (s.accountId.trim().isNotEmpty && s.workId > 0 && s.weight > 0) s,
    ];
    if (valid.isEmpty) return;
    final db = await _database.database;
    await db.call({
      'op': 'rec_record_signals_batch',
      'signals': [for (final s in valid) recSignalToWire(s)],
    });
    final countsByAccount = <String, int>{};
    for (final signal in valid) {
      countsByAccount[signal.accountId] =
          (countsByAccount[signal.accountId] ?? 0) + 1;
    }
    for (final entry in countsByAccount.entries) {
      _emitChange(entry.key, structural: false, delta: entry.value);
    }
  }

  Future<void> removeSignalsForWork({
    required String accountId,
    required RecommendationContentType contentType,
    required int workId,
    required Iterable<RecommendationSignalKind> signalKinds,
  }) async {
    _validateAccount(accountId);
    final kinds = [for (final k in signalKinds) k.storageValue];
    if (kinds.isEmpty) return;
    final db = await _database.database;
    final deleted =
        (await db.call({
                  'op': 'rec_remove_signals_for_work',
                  'account_id': accountId,
                  'content_type': contentType.storageValue,
                  'work_id': workId,
                  'signal_kinds': kinds,
                })
                as num)
            .toInt();
    if (deleted > 0) _emitChange(accountId);
  }

  Future<void> removeSignalsForWorks({
    required String accountId,
    required RecommendationContentType contentType,
    required Iterable<int> workIds,
    required RecommendationSignalKind signalKind,
  }) async {
    _validateAccount(accountId);
    final ids = [
      for (final id in workIds)
        if (id > 0) id,
    ];
    if (ids.isEmpty) return;
    final db = await _database.database;
    final deleted =
        (await db.call({
                  'op': 'rec_remove_signals_for_works',
                  'account_id': accountId,
                  'content_type': contentType.storageValue,
                  'work_ids': ids,
                  'signal_kind': signalKind.storageValue,
                })
                as num)
            .toInt();
    if (deleted > 0) _emitChange(accountId);
  }

  Future<void> removeSignalsByKind({
    required String accountId,
    required RecommendationContentType contentType,
    required RecommendationSignalKind signalKind,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final deleted =
        (await db.call({
                  'op': 'rec_remove_signals_by_kind',
                  'account_id': accountId,
                  'content_type': contentType.storageValue,
                  'signal_kind': signalKind.storageValue,
                })
                as num)
            .toInt();
    if (deleted > 0) _emitChange(accountId);
  }

  Future<List<RecommendationSignal>> loadRecentSignals({
    required String accountId,
    RecommendationContentType contentType = RecommendationContentType.illust,
    int limit = maxSignalsPerAccount,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final rows =
        await db.call({
              'op': 'rec_load_recent_signals',
              'account_id': accountId,
              'content_type': contentType.storageValue,
              'limit': limit,
            })
            as List<Object?>;
    return [
      for (final raw in rows) _signalFromWire(raw! as Map<String, Object?>),
    ];
  }

  /// Records a soft dislike for [entity] plus decaying penalties for its author
  /// and top rare tags in one transaction, returning an exact rollback token
  /// for Undo (`FB-07`).
  Future<SoftDislikeUndoToken> addSoftDislikeForWork({
    required String accountId,
    required IllustEntity entity,
    RecommendationContentType contentType = RecommendationContentType.illust,
    TagFoldTable? tagFold,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final foldDto = tagFold?.toNativeDto();
    final rawToken =
        await db.call({
              'op': 'rec_add_soft_dislike_for_work',
              'account_id': accountId,
              'work_id': entity.id,
              'title': entity.title,
              'author_id': entity.user.id,
              'author_name': entity.user.name,
              'tags': [for (final t in entity.tags) t.name],
              'content_type': contentType.storageValue,
              'now_micros': _now().toUtc().microsecondsSinceEpoch,
              'translated_to_canonical': foldDto?.translatedToCanonical,
              'canonical_display': foldDto?.canonicalDisplay,
            })
            as Map<String, Object?>;
    _emitChange(accountId, dislikes: true);
    return _undoTokenFromWire(rawToken);
  }

  /// Atomically rolls back [token] without erasing penalties from earlier works.
  Future<void> undoSoftDislike(SoftDislikeUndoToken token) async {
    _validateAccount(token.accountId);
    final db = await _database.database;
    await db.call({
      'op': 'rec_undo_soft_dislike',
      'token': _undoTokenToWire(token),
    });
    _emitChange(token.accountId, dislikes: true);
  }

  Future<SoftDislikeEntry?> removeSoftDislike({
    required String accountId,
    required SoftDislikeTargetKind targetKind,
    required String targetKey,
    RecommendationContentType contentType = RecommendationContentType.illust,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final row =
        await db.call({
              'op': 'rec_remove_soft_dislike',
              'account_id': accountId,
              'target_kind': targetKind.storageValue,
              'target_key': targetKey,
              'content_type': contentType.storageValue,
            })
            as Map<String, Object?>?;
    if (row == null) return null;
    _emitChange(accountId, dislikes: true);
    return _softDislikeFromWire(row);
  }

  Future<void> upsertSoftDislike({
    required String accountId,
    required SoftDislikeEntry entry,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    await db.call({
      'op': 'rec_upsert_soft_dislike',
      'account_id': accountId,
      'entry': _softDislikeToWire(entry),
    });
    _emitChange(accountId, dislikes: true);
  }

  Future<List<SoftDislikeEntry>> loadSoftDislikes({
    required String accountId,
    RecommendationContentType? contentType,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final rows =
        await db.call({
              'op': 'rec_load_soft_dislikes',
              'account_id': accountId,
              'content_type': contentType?.storageValue,
            })
            as List<Object?>;
    return [
      for (final raw in rows)
        _softDislikeFromWire(raw! as Map<String, Object?>),
    ];
  }

  Future<Set<int>> loadDislikedWorkIds({
    required String accountId,
    RecommendationContentType contentType = RecommendationContentType.illust,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final ids =
        await db.call({
              'op': 'rec_load_disliked_work_ids',
              'account_id': accountId,
              'content_type': contentType.storageValue,
              'now_micros': _now().toUtc().microsecondsSinceEpoch,
            })
            as List<Object?>;
    return {for (final id in ids) (id! as num).toInt()};
  }

  Future<void> addSuppression({
    required String accountId,
    required ProfileSuppression suppression,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    await db.call({
      'op': 'rec_add_suppression',
      'account_id': accountId,
      'item': _suppressionToWire(suppression),
    });
    _emitChange(accountId);
  }

  Future<void> removeSuppression({
    required String accountId,
    required ProfileSuppressionKind targetKind,
    required String targetKey,
    RecommendationContentType contentType = RecommendationContentType.illust,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final deleted =
        (await db.call({
                  'op': 'rec_remove_suppression',
                  'account_id': accountId,
                  'target_kind': targetKind.storageValue,
                  'target_key': targetKey,
                  'content_type': contentType.storageValue,
                })
                as num)
            .toInt();
    if (deleted > 0) _emitChange(accountId);
  }

  Future<List<ProfileSuppression>> loadSuppressions({
    required String accountId,
    RecommendationContentType? contentType,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final rows =
        await db.call({
              'op': 'rec_load_suppressions',
              'account_id': accountId,
              'content_type': contentType?.storageValue,
            })
            as List<Object?>;
    return [
      for (final raw in rows)
        _suppressionFromWire(raw! as Map<String, Object?>),
    ];
  }

  Future<void> recordEntityImpressions({
    required String accountId,
    required Iterable<IllustEntity> entities,
    RecommendationContentType contentType = RecommendationContentType.illust,
  }) => _cache.recordEntityImpressions(
    accountId: accountId,
    entities: entities,
    contentType: contentType,
  );

  Future<void> recordImpressions({
    required String accountId,
    required Iterable<int> workIds,
    RecommendationContentType contentType = RecommendationContentType.illust,
  }) => _cache.recordImpressions(
    accountId: accountId,
    workIds: workIds,
    contentType: contentType,
  );

  Future<Map<int, int>> loadRecentImpressions({
    required String accountId,
    RecommendationContentType contentType = RecommendationContentType.illust,
    Duration window = const Duration(days: 7),
  }) => _cache.loadRecentImpressions(
    accountId: accountId,
    contentType: contentType,
    window: window,
  );

  Future<List<ImpressionRecord>> loadRecentImpressionDetails({
    required String accountId,
    RecommendationContentType contentType = RecommendationContentType.illust,
    Duration window = const Duration(days: 7),
  }) => _cache.loadRecentImpressionDetails(
    accountId: accountId,
    contentType: contentType,
    window: window,
  );

  Future<List<IllustEntity>?> readSeedCache({
    required String accountId,
    required int seedWorkId,
  }) => _cache.readSeedCache(accountId: accountId, seedWorkId: seedWorkId);

  Future<void> writeSeedCache({
    required String accountId,
    required int seedWorkId,
    required List<IllustEntity> illusts,
  }) => _cache.writeSeedCache(
    accountId: accountId,
    seedWorkId: seedWorkId,
    illusts: illusts,
  );

  Future<RecommendationAccountMeta> readAccountMeta(String accountId) =>
      _cache.readAccountMeta(accountId);

  Future<void> markBookmarkWarmup(String accountId) =>
      _cache.markBookmarkWarmup(accountId);

  Future<void> clearEphemeralCaches(String accountId) =>
      _cache.clearEphemeralCaches(accountId);

  /// Rebuilds `'dwell'` and `'watch_later'` signals from `history.db` and
  /// `watchlater.db` atomically while preserving explicit bookmark/download/
  /// warmup signals, soft dislikes, and suppressions.
  Future<int> rebuildFromLocalSources({
    required String accountId,
    required HistoryRepository historyRepository,
    required WatchLaterRepository watchLaterRepository,
    IllustEntity? Function(int id)? lookupEntity,
  }) async {
    _validateAccount(accountId);
    final count = await rebuildRecommendationSignals(
      db: await _database.database,
      accountId: accountId,
      now: _now(),
      historyRepository: historyRepository,
      watchLaterRepository: watchLaterRepository,
      lookupEntity: lookupEntity,
    );
    _emitChange(accountId);
    return count;
  }

  Future<RecommendationBackupData> exportBackup(String accountId) async {
    _validateAccount(accountId);
    final db = await _database.database;
    final raw =
        await db.call({'op': 'rec_export_backup', 'account_id': accountId})
            as Map<String, Object?>;
    return RecommendationBackupData(
      softDislikes: [
        for (final item in raw['soft_dislikes']! as List<Object?>)
          _softDislikeFromWire(item! as Map<String, Object?>),
      ],
      suppressions: [
        for (final item in raw['suppressions']! as List<Object?>)
          _suppressionFromWire(item! as Map<String, Object?>),
      ],
    );
  }

  Future<void> mergeBackup({
    required String accountId,
    required RecommendationBackupData data,
  }) async {
    _validateAccount(accountId);
    if (data.isEmpty) return;
    final db = await _database.database;
    await db.call({
      'op': 'rec_merge_backup',
      'account_id': accountId,
      'data': _backupToWire(data),
    });
    _emitChange(accountId, dislikes: data.softDislikes.isNotEmpty);
  }

  Future<void> replaceBackup({
    required String accountId,
    required RecommendationBackupData data,
  }) async {
    _validateAccount(accountId);
    final db = await _database.database;
    await db.call({
      'op': 'rec_replace_backup',
      'account_id': accountId,
      'data': _backupToWire(data),
    });
    _emitChange(accountId, dislikes: true);
  }

  Future<void> clearAccountData(String accountId) async {
    _validateAccount(accountId);
    final db = await _database.database;
    await db.call({
      'op': 'rec_clear_account_data',
      'account_id': accountId,
      'now_micros': _now().toUtc().microsecondsSinceEpoch,
    });
    _emitChange(accountId, dislikes: true);
  }

  static void _validateAccount(String accountId) {
    if (accountId.trim().isEmpty) {
      throw ArgumentError.value(accountId, 'accountId', 'must not be empty');
    }
  }

  static RecommendationSignal _signalFromWire(Map<String, Object?> row) =>
      RecommendationSignal(
        accountId: row['account_id']! as String,
        contentType: RecommendationContentType.fromStorage(row['content_type']),
        workSubtype: WorkSubtype.fromStorage(row['work_subtype']),
        workId: (row['work_id']! as num).toInt(),
        authorId: (row['author_id']! as num).toInt(),
        authorName: row['author_name']! as String,
        signalKind: RecommendationSignalKind.fromStorage(row['signal_kind']),
        weight: (row['weight']! as num).toDouble(),
        tags: [for (final tag in row['tags']! as List<Object?>) tag! as String],
        occurredAt: DateTime.fromMicrosecondsSinceEpoch(
          (row['occurred_at_micros']! as num).toInt(),
          isUtc: true,
        ),
      );

  static Map<String, Object?> _softDislikeToWire(SoftDislikeEntry entry) => {
    'content_type': entry.contentType.storageValue,
    'target_kind': entry.targetKind.storageValue,
    'target_key': entry.targetKey,
    'display_label': entry.displayLabel,
    'penalty': entry.penalty,
    'created_at_micros': entry.createdAt.toUtc().microsecondsSinceEpoch,
  };

  static SoftDislikeEntry _softDislikeFromWire(Map<String, Object?> row) =>
      SoftDislikeEntry(
        contentType: RecommendationContentType.fromStorage(row['content_type']),
        targetKind: SoftDislikeTargetKind.fromStorage(row['target_kind']),
        targetKey: row['target_key']! as String,
        displayLabel: row['display_label']! as String,
        penalty: (row['penalty']! as num).toDouble(),
        createdAt: DateTime.fromMicrosecondsSinceEpoch(
          (row['created_at_micros']! as num).toInt(),
          isUtc: true,
        ),
      );

  static Map<String, Object?> _undoTokenToWire(SoftDislikeUndoToken token) => {
    'account_id': token.accountId,
    'content_type': token.contentType.storageValue,
    'touched_keys': [
      for (final (kind, key) in token.touchedKeys) [kind.storageValue, key],
    ],
    'previous_rows': [
      for (final prev in token.previousRows) _softDislikeToWire(prev),
    ],
  };

  static SoftDislikeUndoToken _undoTokenFromWire(Map<String, Object?> raw) =>
      SoftDislikeUndoToken(
        accountId: raw['account_id']! as String,
        contentType: RecommendationContentType.fromStorage(raw['content_type']),
        touchedKeys: [
          for (final rawPair in raw['touched_keys']! as List<Object?>)
            (() {
              final pair = rawPair! as List<Object?>;
              return (
                SoftDislikeTargetKind.fromStorage(pair[0]),
                pair[1]! as String,
              );
            })(),
        ],
        previousRows: [
          for (final prev in raw['previous_rows']! as List<Object?>)
            _softDislikeFromWire(prev! as Map<String, Object?>),
        ],
      );

  static Map<String, Object?> _suppressionToWire(ProfileSuppression item) => {
    'content_type': item.contentType.storageValue,
    'target_kind': item.targetKind.storageValue,
    'target_key': item.targetKey,
    'display_label': item.displayLabel,
    'created_at_micros': item.createdAt.toUtc().microsecondsSinceEpoch,
  };

  static ProfileSuppression _suppressionFromWire(Map<String, Object?> row) =>
      ProfileSuppression(
        contentType: RecommendationContentType.fromStorage(row['content_type']),
        targetKind: ProfileSuppressionKind.fromStorage(row['target_kind']),
        targetKey: row['target_key']! as String,
        displayLabel: row['display_label']! as String,
        createdAt: DateTime.fromMicrosecondsSinceEpoch(
          (row['created_at_micros']! as num).toInt(),
          isUtc: true,
        ),
      );

  static Map<String, Object?> _backupToWire(RecommendationBackupData data) => {
    'soft_dislikes': [
      for (final item in data.softDislikes) _softDislikeToWire(item),
    ],
    'suppressions': [
      for (final item in data.suppressions) _suppressionToWire(item),
    ],
  };
}
