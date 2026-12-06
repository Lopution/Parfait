/// Isolate-sendable recommendation computation tasks run on `DataWorker`
/// (`PAGING-08`): SQLite row parsing, taste profile synthesis, skip-evidence
/// aggregation, and candidate ranking stay off the UI isolate.
library;

import '../mute/mute_models.dart';
import 'action_probability_model.dart';
import 'recommendation_maintenance.dart';
import 'recommendation_models.dart';
import 'recommendation_scorer.dart';
import 'taste_profile_engine.dart';

/// Minimum SQLite row count before offloading row-to-model parsing onto
/// `DataWorker` (below this threshold inline parsing avoids IPC overhead).
const int recommendationWorkerRowThreshold = 32;

/// Parses raw `rec_signal_events` rows into typed [RecommendationSignal]s.
List<RecommendationSignal> parseRecommendationSignalRows(
  List<Map<String, Object?>> rows,
) => [for (final row in rows) recommendationSignalFromRow(row)];

/// Decodes a single `rec_signal_events` row.
RecommendationSignal recommendationSignalFromRow(Map<String, Object?> row) =>
    RecommendationSignal(
      accountId: row['account_id'] as String,
      contentType: RecommendationContentType.fromStorage(row['content_type']),
      workSubtype: WorkSubtype.fromStorage(row['work_subtype']),
      workId: (row['work_id'] as num).toInt(),
      authorId: (row['author_id'] as num?)?.toInt() ?? 0,
      authorName: (row['author_name'] as String?) ?? '',
      signalKind: RecommendationSignalKind.fromStorage(row['signal_kind']),
      weight: (row['weight'] as num).toDouble(),
      tags: splitRecommendationTags(row['tags_text'] as String?),
      occurredAt: DateTime.fromMicrosecondsSinceEpoch(
        (row['occurred_at'] as num).toInt(),
        isUtc: true,
      ),
    );

/// Parses raw `rec_impressions` rows into typed [ImpressionRecord]s.
List<ImpressionRecord> parseImpressionRows(List<Map<String, Object?>> rows) => [
  for (final row in rows) impressionRecordFromRow(row),
];

/// Decodes a single `rec_impressions` row.
ImpressionRecord impressionRecordFromRow(Map<String, Object?> row) =>
    ImpressionRecord(
      workId: (row['work_id'] as num).toInt(),
      showCount: (row['show_count'] as num).toInt(),
      authorId: (row['author_id'] as num?)?.toInt() ?? 0,
      tags: splitRecommendationTags(row['tags_text'] as String?),
    );

/// Sendable input for [buildTasteProfileTask].
typedef BuildTasteProfileInput = ({
  List<RecommendationSignal> signals,
  List<SoftDislikeEntry> softDislikes,
  List<ProfileSuppression> suppressions,
  DateTime now,
  TagFoldTable tagFold,
  MuteFilterSnapshot mutes,
});

/// Top-level worker entry point for [TasteProfileEngine.buildProfile].
TasteProfile buildTasteProfileTask(BuildTasteProfileInput input) =>
    TasteProfileEngine.buildProfile(
      signals: input.signals,
      softDislikes: input.softDislikes,
      suppressions: input.suppressions,
      now: input.now,
      tagFold: input.tagFold,
      mutes: input.mutes,
    );

/// Sendable input for [buildProfileAndSkipEvidenceTask].
typedef BuildProfileAndSkipInput = ({
  List<RecommendationSignal> signals,
  List<SoftDislikeEntry> softDislikes,
  List<ProfileSuppression> suppressions,
  List<ImpressionRecord> impressions,
  Set<int> recentViewedIds,
  DateTime now,
  TagFoldTable tagFold,
  MuteFilterSnapshot mutes,
});

/// Builds both [TasteProfile] and [NegativeSkipEvidence] in one worker turn.
({TasteProfile profile, NegativeSkipEvidence skipEvidence})
buildProfileAndSkipEvidenceTask(BuildProfileAndSkipInput input) {
  final profile = TasteProfileEngine.buildProfile(
    signals: input.signals,
    softDislikes: input.softDislikes,
    suppressions: input.suppressions,
    now: input.now,
    tagFold: input.tagFold,
    mutes: input.mutes,
  );
  final skipEvidence = NegativeSkipEvidence.fromImpressions(
    impressions: input.impressions,
    engagedWorkIds: {...profile.positiveWorkIds, ...input.recentViewedIds},
    profile: profile,
    tagFold: input.tagFold,
  );
  return (profile: profile, skipEvidence: skipEvidence);
}

/// Sendable input for [buildSkipEvidenceTask].
typedef BuildSkipEvidenceInput = ({
  List<ImpressionRecord> impressions,
  Set<int> recentViewedIds,
  TasteProfile profile,
  TagFoldTable tagFold,
});

/// Top-level worker entry point for [NegativeSkipEvidence.fromImpressions].
NegativeSkipEvidence buildSkipEvidenceTask(BuildSkipEvidenceInput input) =>
    NegativeSkipEvidence.fromImpressions(
      impressions: input.impressions,
      engagedWorkIds: {
        ...input.profile.positiveWorkIds,
        ...input.recentViewedIds,
      },
      profile: input.profile,
      tagFold: input.tagFold,
    );

/// Sendable input for [rankRecommendationCandidatesTask].
typedef RankCandidatesInput = ({
  List<RecommendationCandidate> candidates,
  TasteProfile profile,
  ExplorationTilt tilt,
  DateTime now,
  int pageSize,
  Set<int> recentViewedIds,
  Map<int, int> recentImpressionCounts,
  NegativeSkipEvidence skipEvidence,
  Set<int> followedAuthorIds,
  MuteFilterSnapshot? blurMutes,
  TagFoldTable tagFold,
});

/// Top-level worker entry point for [RecommendationScorer.rank].
({List<ScoredCandidate> selected, List<ScoredCandidate> remaining})
rankRecommendationCandidatesTask(RankCandidatesInput input) =>
    RecommendationScorer.rank(
      input.candidates,
      profile: input.profile,
      tilt: input.tilt,
      now: input.now,
      pageSize: input.pageSize,
      recentViewedIds: input.recentViewedIds,
      recentImpressionCounts: input.recentImpressionCounts,
      skipEvidence: input.skipEvidence,
      followedAuthorIds: input.followedAuthorIds,
      blurMutes: input.blurMutes,
      tagFold: input.tagFold,
    );

/// Decodes a `rec_soft_dislikes` SQLite row.
SoftDislikeEntry softDislikeFromRow(Map<String, Object?> row) =>
    SoftDislikeEntry(
      contentType: RecommendationContentType.fromStorage(row['content_type']),
      targetKind: SoftDislikeTargetKind.fromStorage(row['target_kind']),
      targetKey: row['target_key'] as String,
      displayLabel: (row['display_label'] as String?) ?? '',
      penalty: (row['penalty'] as num).toDouble(),
      createdAt: DateTime.fromMicrosecondsSinceEpoch(
        (row['created_at'] as num).toInt(),
        isUtc: true,
      ),
    );

/// Decodes a `rec_profile_suppressions` SQLite row.
ProfileSuppression suppressionFromRow(Map<String, Object?> row) =>
    ProfileSuppression(
      contentType: RecommendationContentType.fromStorage(row['content_type']),
      targetKind: ProfileSuppressionKind.fromStorage(row['target_kind']),
      targetKey: row['target_key'] as String,
      displayLabel: (row['display_label'] as String?) ?? '',
      createdAt: DateTime.fromMicrosecondsSinceEpoch(
        (row['created_at'] as num).toInt(),
        isUtc: true,
      ),
    );
