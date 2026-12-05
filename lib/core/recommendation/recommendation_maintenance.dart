/// Rebuild and backup-sync helpers for `recommendation.db`, kept in a separate
/// module so [RecommendationRepository] stays concise and single-purpose.
library;

import 'dart:math' as math;

import 'package:sqflite/sqflite.dart';

import '../entity/illust_entity.dart';
import '../history/history_models.dart';
import '../history/history_repository.dart';
import '../watchlater/watch_later_repository.dart';
import 'recommendation_database.dart';
import 'recommendation_models.dart';
import 'taste_profile_engine.dart';

/// Rebuilds `'dwell'` and `'watch_later'` signals for [accountId] from
/// `history.db` and `watchlater.db` in one atomic transaction.
Future<int> rebuildRecommendationSignals({
  required Database db,
  required String accountId,
  required DateTime now,
  required int maxSignalsPerAccount,
  required HistoryRepository historyRepository,
  required WatchLaterRepository watchLaterRepository,
  IllustEntity? Function(int id)? lookupEntity,
}) async {
  final historyRows = await historyRepository.all(accountId: accountId);
  final watchLaterRows = await watchLaterRepository.list(accountId);
  final nowMicros = now.toUtc().microsecondsSinceEpoch;

  final rebuilt = <RecommendationSignal>[];
  for (final record in historyRows) {
    if (record.contentType != HistoryContentType.illust) continue;
    final weight = dwellWeightForDuration(record.visibleDuration);
    if (weight <= 0) continue;
    final live = lookupEntity?.call(record.contentId);
    final tags = live != null
        ? [for (final t in live.tags) t.name]
        : splitRecommendationTags(record.snapshot.tagsText);
    final subtype = live != null
        ? WorkSubtype.fromIllustType(live.type)
        : _inferSubtypeFromTags(tags);
    rebuilt.add(
      RecommendationSignal(
        accountId: accountId,
        contentType: RecommendationContentType.illust,
        workSubtype: subtype,
        workId: record.contentId,
        authorId: live?.user.id ?? record.snapshot.authorId ?? 0,
        authorName: live?.user.name ?? record.snapshot.authorName,
        signalKind: RecommendationSignalKind.dwell,
        weight: weight,
        tags: tags,
        occurredAt: record.lastViewedAt,
      ),
    );
  }

  for (final entry in watchLaterRows) {
    final entity = entry.entity;
    rebuilt.add(
      RecommendationSignal(
        accountId: accountId,
        contentType: RecommendationContentType.illust,
        workSubtype: WorkSubtype.fromIllustType(entity.type),
        workId: entity.id,
        authorId: entity.user.id,
        authorName: entity.user.name,
        signalKind: RecommendationSignalKind.watchLater,
        weight: RecommendationSignalKind.watchLater.baseWeight,
        tags: [for (final t in entity.tags) t.name],
        occurredAt: DateTime.fromMillisecondsSinceEpoch(
          entry.addedAt,
          isUtc: true,
        ),
      ),
    );
  }

  await db.transaction((txn) async {
    await txn.delete(
      RecommendationDatabase.signalsTable,
      where:
          "account_id = ? AND content_type = 'illust' AND signal_kind IN ('dwell', 'watch_later')",
      whereArgs: [accountId],
    );
    final batch = txn.batch();
    for (final signal in rebuilt) {
      batch.insert(RecommendationDatabase.signalsTable, {
        'account_id': signal.accountId,
        'content_type': signal.contentType.storageValue,
        'work_subtype': signal.workSubtype.storageValue,
        'work_id': signal.workId,
        'author_id': signal.authorId,
        'author_name': signal.authorName,
        'signal_kind': signal.signalKind.storageValue,
        'weight': signal.weight,
        'tags_text': encodeRecommendationTags(signal.tags),
        'occurred_at': signal.occurredAt.toUtc().microsecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
    await pruneRecommendationSignals(
      txn,
      accountId,
      RecommendationContentType.illust,
      maxSignalsPerAccount,
    );
    await txn.rawInsert(
      '''
      INSERT INTO ${RecommendationDatabase.accountMetaTable}
        (account_id, last_rebuilt_at)
      VALUES (?, ?)
      ON CONFLICT(account_id) DO UPDATE SET
        last_rebuilt_at = excluded.last_rebuilt_at
      ''',
      [accountId, nowMicros],
    );
  });
  return rebuilt.length;
}

/// Atomically merges backup dislikes and suppressions into [accountId].
Future<void> mergeRecommendationBackup({
  required Database db,
  required String accountId,
  required RecommendationBackupData data,
}) async {
  if (data.isEmpty) return;
  await db.transaction((txn) async {
    for (final item in data.softDislikes) {
      await txn.rawInsert(
        '''
        INSERT INTO ${RecommendationDatabase.softDislikesTable}
          (account_id, content_type, target_kind, target_key, display_label, penalty, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(account_id, content_type, target_kind, target_key) DO UPDATE SET
          display_label = CASE WHEN excluded.created_at >= created_at THEN excluded.display_label ELSE display_label END,
          penalty = MAX(penalty, excluded.penalty),
          created_at = MAX(created_at, excluded.created_at)
        ''',
        [
          accountId,
          item.contentType.storageValue,
          item.targetKind.storageValue,
          item.targetKey,
          item.displayLabel,
          item.penalty,
          item.createdAt.toUtc().microsecondsSinceEpoch,
        ],
      );
    }
    for (final item in data.suppressions) {
      await txn.rawInsert(
        '''
        INSERT INTO ${RecommendationDatabase.suppressionsTable}
          (account_id, content_type, target_kind, target_key, display_label, created_at)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(account_id, content_type, target_kind, target_key) DO UPDATE SET
          display_label = CASE WHEN excluded.created_at >= created_at THEN excluded.display_label ELSE display_label END,
          created_at = MAX(created_at, excluded.created_at)
        ''',
        [
          accountId,
          item.contentType.storageValue,
          item.targetKind.storageValue,
          item.targetKey,
          item.displayLabel,
          item.createdAt.toUtc().microsecondsSinceEpoch,
        ],
      );
    }
  });
}

/// Atomically replaces [accountId]'s dislikes and suppressions from backup.
Future<void> replaceRecommendationBackup({
  required Database db,
  required String accountId,
  required RecommendationBackupData data,
}) async {
  await db.transaction((txn) async {
    await txn.delete(
      RecommendationDatabase.softDislikesTable,
      where: 'account_id = ?',
      whereArgs: [accountId],
    );
    await txn.delete(
      RecommendationDatabase.suppressionsTable,
      where: 'account_id = ?',
      whereArgs: [accountId],
    );
    final batch = txn.batch();
    for (final item in data.softDislikes) {
      batch.insert(RecommendationDatabase.softDislikesTable, {
        'account_id': accountId,
        'content_type': item.contentType.storageValue,
        'target_kind': item.targetKind.storageValue,
        'target_key': item.targetKey,
        'display_label': item.displayLabel,
        'penalty': item.penalty,
        'created_at': item.createdAt.toUtc().microsecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    for (final item in data.suppressions) {
      batch.insert(RecommendationDatabase.suppressionsTable, {
        'account_id': accountId,
        'content_type': item.contentType.storageValue,
        'target_kind': item.targetKind.storageValue,
        'target_key': item.targetKey,
        'display_label': item.displayLabel,
        'created_at': item.createdAt.toUtc().microsecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  });
}

Future<void> pruneRecommendationSignals(
  Transaction txn,
  String accountId,
  RecommendationContentType contentType,
  int maxSignalsPerAccount,
) async {
  await txn.rawDelete(
    '''
    DELETE FROM ${RecommendationDatabase.signalsTable}
    WHERE id IN (
      SELECT id FROM ${RecommendationDatabase.signalsTable}
      WHERE account_id = ? AND content_type = ?
      ORDER BY occurred_at DESC, id DESC
      LIMIT -1 OFFSET ?
    )
    ''',
    [accountId, contentType.storageValue, maxSignalsPerAccount],
  );
}

Future<int> removeRecommendationSignalsForWorks({
  required Database db,
  required String accountId,
  required RecommendationContentType contentType,
  required Iterable<int> workIds,
  required RecommendationSignalKind signalKind,
}) async {
  final ids = [
    for (final id in workIds)
      if (id > 0) id,
  ];
  if (ids.isEmpty) return 0;
  var deleted = 0;
  const chunkSize = 200;
  await db.transaction((txn) async {
    for (var i = 0; i < ids.length; i += chunkSize) {
      final chunk = ids.sublist(i, math.min(i + chunkSize, ids.length));
      final placeholders = List.filled(chunk.length, '?').join(', ');
      deleted += await txn.delete(
        RecommendationDatabase.signalsTable,
        where:
            'account_id = ? AND content_type = ? AND signal_kind = ? '
            'AND work_id IN ($placeholders)',
        whereArgs: [
          accountId,
          contentType.storageValue,
          signalKind.storageValue,
          ...chunk,
        ],
      );
    }
  });
  return deleted;
}

String? encodeRecommendationTags(List<String> tags) {
  final cleaned = <String>[];
  final seen = <String>{};
  for (final raw in tags) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) continue;
    if (seen.add(normalizeTagKey(trimmed))) cleaned.add(trimmed);
  }
  return cleaned.isEmpty ? null : cleaned.join('\n');
}

List<String> splitRecommendationTags(String? raw) {
  if (raw == null || raw.isEmpty) return const [];
  return [
    for (final line in raw.split('\n'))
      if (line.trim().isNotEmpty) line.trim(),
  ];
}

WorkSubtype _inferSubtypeFromTags(List<String> tags) {
  for (final tag in tags) {
    final norm = normalizeTagKey(tag);
    if (norm == '漫画' || norm == '漫畫' || norm == 'manga' || norm == '4コマ') {
      return WorkSubtype.manga;
    }
  }
  return WorkSubtype.unknown;
}
