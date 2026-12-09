/// Local-source signal rebuild and tag serialization helpers for
/// `recommendation.db`, kept separate so [RecommendationRepository] stays
/// concise and single-purpose.
library;

import '../entity/illust_entity.dart';
import '../history/history_models.dart';
import '../history/history_repository.dart';
import '../sqlite/sqlite_database.dart';
import '../watchlater/watch_later_repository.dart';
import 'recommendation_models.dart';
import 'taste_profile_engine.dart';

/// Serializes [signal] into the JSON wire format expected by `parfait-storage`.
Map<String, Object?> recSignalToWire(RecommendationSignal signal) => {
  'account_id': signal.accountId,
  'content_type': signal.contentType.storageValue,
  'work_subtype': signal.workSubtype.storageValue,
  'work_id': signal.workId,
  'author_id': signal.authorId,
  'author_name': signal.authorName,
  'signal_kind': signal.signalKind.storageValue,
  'weight': signal.weight,
  'tags': signal.tags,
  'occurred_at_micros': signal.occurredAt.toUtc().microsecondsSinceEpoch,
};

/// Rebuilds `'dwell'` and `'watch_later'` signals for [accountId] from
/// `history.db` and `watchlater.db` in one atomic `parfait-storage` transaction.
Future<int> rebuildRecommendationSignals({
  required SqliteConnection db,
  required String accountId,
  required DateTime now,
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

  final count =
      await db.call({
            'op': 'rec_rebuild_signals_from_sources',
            'account_id': accountId,
            'rebuilt': [for (final s in rebuilt) recSignalToWire(s)],
            'now_micros': nowMicros,
          })
          as num;
  return count.toInt();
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
