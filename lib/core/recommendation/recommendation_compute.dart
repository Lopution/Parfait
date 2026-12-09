/// Recommendation computation tasks kept off the UI isolate (`PAGING-08`):
/// SQLite row parsing stays isolate-sendable on `DataWorker`, while native
/// Rust taste profiling, skip-evidence aggregation, and candidate ranking run
/// on Rust's blocking thread pool under [IsolateDataWorker] and inline via
/// `DataWorker` in tests.
library;

import 'package:parfait_native/parfait_native.dart' as native;

import '../mute/mute_models.dart';
import '../network/data_worker.dart';
import '../network/rhttp_gate.dart';
import 'action_probability_model.dart';
import 'recommendation_maintenance.dart';
import 'recommendation_models.dart';
import 'recommendation_native_codec.dart';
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

Future<void> _ensureNativeReady() =>
    RhttpGate.ready ?? native.ParfaitNative.init();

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

/// Runs taste profile synthesis off the UI thread (Rust blocking pool under
/// [IsolateDataWorker], or via [worker] in tests).
Future<TasteProfile> runBuildTasteProfile(
  DataWorker worker,
  BuildTasteProfileInput input, {
  String label = 'rec.profile.build',
}) async {
  if (worker is IsolateDataWorker) {
    await _ensureNativeReady();
    final dto = await native.recommendBuildTasteProfileAsync(
      input: recBuildProfileInputToDto(
        signals: input.signals,
        softDislikes: input.softDislikes,
        suppressions: input.suppressions,
        now: input.now,
        tagFold: input.tagFold,
        mutes: input.mutes,
      ),
    );
    return recTasteProfileFromDto(dto);
  }
  return worker.run(buildTasteProfileTask, input, label: label);
}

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

native.RecBuildProfileAndSkipInputDto _profileAndSkipToDto(
  BuildProfileAndSkipInput input,
) => native.RecBuildProfileAndSkipInputDto(
  signals: [for (final s in input.signals) recSignalToDto(s)],
  softDislikes: [for (final d in input.softDislikes) recSoftDislikeToDto(d)],
  suppressions: [for (final s in input.suppressions) recSuppressionToDto(s)],
  impressions: [for (final r in input.impressions) recImpressionToDto(r)],
  recentViewedIds: native.Int64List.fromList(
    input.recentViewedIds.toList(growable: false),
  ),
  nowMicros: input.now.microsecondsSinceEpoch,
  tagFold: input.tagFold.toNativeDto(),
  mutes: recMuteFilterToDto(input.mutes),
);

/// Builds both [TasteProfile] and [NegativeSkipEvidence] in one native call.
({TasteProfile profile, NegativeSkipEvidence skipEvidence})
buildProfileAndSkipEvidenceTask(BuildProfileAndSkipInput input) {
  final out = native.recommendBuildProfileAndSkip(
    input: _profileAndSkipToDto(input),
  );
  return (
    profile: recTasteProfileFromDto(out.profile),
    skipEvidence: recSkipFromDto(out.skipEvidence),
  );
}

/// Runs combined profile + skip synthesis off the UI thread.
Future<({TasteProfile profile, NegativeSkipEvidence skipEvidence})>
runBuildProfileAndSkipEvidence(
  DataWorker worker,
  BuildProfileAndSkipInput input, {
  String label = 'rec.profile_and_skip',
}) async {
  if (worker is IsolateDataWorker) {
    await _ensureNativeReady();
    final out = await native.recommendBuildProfileAndSkipAsync(
      input: _profileAndSkipToDto(input),
    );
    return (
      profile: recTasteProfileFromDto(out.profile),
      skipEvidence: recSkipFromDto(out.skipEvidence),
    );
  }
  return worker.run(buildProfileAndSkipEvidenceTask, input, label: label);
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

/// Runs skip-evidence aggregation off the UI thread.
Future<NegativeSkipEvidence> runBuildSkipEvidence(
  DataWorker worker,
  BuildSkipEvidenceInput input, {
  String label = 'rec.skip_evidence',
}) async {
  if (worker is IsolateDataWorker) {
    if (input.impressions.isEmpty) return NegativeSkipEvidence.empty;
    await _ensureNativeReady();
    final dto = await native.recommendBuildSkipEvidenceAsync(
      input: native.RecBuildSkipInputDto(
        impressions: [for (final r in input.impressions) recImpressionToDto(r)],
        engagedWorkIds: native.Int64List.fromList(
          {
            ...input.profile.positiveWorkIds,
            ...input.recentViewedIds,
          }.toList(growable: false),
        ),
        profile: recTasteProfileToDto(input.profile),
        tagFold: input.tagFold.toNativeDto(),
      ),
    );
    return recSkipFromDto(dto);
  }
  return worker.run(buildSkipEvidenceTask, input, label: label);
}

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

/// Runs multi-head candidate ranking and diversity selection off the UI thread.
Future<({List<ScoredCandidate> selected, List<ScoredCandidate> remaining})>
runRankRecommendationCandidates(
  DataWorker worker,
  RankCandidatesInput input, {
  String label = 'rec.rank',
}) async {
  if (worker is IsolateDataWorker) {
    final pool = input.candidates;
    if (pool.isEmpty || input.pageSize <= 0) {
      return (
        selected: const <ScoredCandidate>[],
        remaining: const <ScoredCandidate>[],
      );
    }
    await _ensureNativeReady();
    final dto = await native.recommendRankCandidatesAsync(
      input: recRankInputToDto(
        pool: pool,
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
      ),
    );
    return recRankResultFromDto(pool, dto);
  }
  return worker.run(rankRecommendationCandidatesTask, input, label: label);
}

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
