/// Per-generation session state and cached account context loader for
/// `RecommendationMixer`.
library;

import '../entity/illust_entity.dart';
import '../history/history_models.dart';
import '../history/history_repository.dart';
import '../mute/mute_models.dart';
import '../network/data_worker.dart';
import 'recommendation_compute.dart';
import 'recommendation_models.dart';
import 'recommendation_repository.dart';
import 'taste_profile_engine.dart';

/// Minimum wall-clock interval before passive positive signals trigger a
/// mid-session profile rebuild for established profiles.
const Duration passiveProfileRefreshInterval = Duration(minutes: 2);

/// Minimum passive signal count before triggering a mid-session profile
/// rebuild ahead of [passiveProfileRefreshInterval].
const int passiveProfileRefreshSignals = 5;

/// Maximum impression records kept in memory per session, matching the
/// SQLite retention cap enforced in native storage.
const int maxSessionImpressions = 1500;

/// Mutable state scoped to one personalized feed generation.
class MixerSession {
  MixerSession({required this.generation, this.cursorSeq = 0});

  final int generation;
  int cursorSeq;
  String? officialNextCursor;
  bool officialExhausted = false;
  String? inNetworkNextCursor;
  bool inNetworkExhausted = false;
  int inNetworkFetches = 0;
  int relatedFetches = 0;
  final Set<String> seenOfficialCursors = {};
  final Set<String> seenInNetworkCursors = {};
  final Set<int> usedSeeds = {};
  final Set<int> emittedIds = {};
  final Map<int, Set<int>> relatedSeedHits = {};
  final Map<int, RecommendationCandidate> candidatePool = {};

  TasteProfile? cachedProfile;
  MuteFilterSnapshot? cachedMutes;
  int cachedStructuralVersion = -1;
  int cachedSignalVersion = -1;
  DateTime? cachedProfileBuiltAt;
  Set<int>? cachedViewedIds;
  int cachedHistoryVersion = -1;
  Map<int, ImpressionRecord>? cachedImpressions;
  Map<int, int> cachedImpressionCounts = {};
  NegativeSkipEvidence? cachedSkipEvidence;
  bool impressionsDirty = false;

  void pruneRelatedSeedHits() {
    if (relatedSeedHits.isEmpty) return;
    relatedSeedHits.removeWhere((id, _) => !candidatePool.containsKey(id));
  }

  void setImpressions(List<ImpressionRecord> items) {
    final start = items.length > maxSessionImpressions
        ? items.length - maxSessionImpressions
        : 0;
    final impressions = <int, ImpressionRecord>{};
    final counts = <int, int>{};
    for (var i = start; i < items.length; i++) {
      final item = items[i];
      impressions[item.workId] = item;
      counts[item.workId] = item.showCount;
    }
    cachedImpressions = impressions;
    cachedImpressionCounts = counts;
    impressionsDirty = true;
  }

  void recordEmittedImpressions(List<IllustEntity> entities) {
    pruneRelatedSeedHits();
    final map = cachedImpressions;
    if (map == null) return;
    final counts = cachedImpressionCounts;
    for (final e in entities) {
      final prev = map.remove(e.id);
      final nextCount = (prev?.showCount ?? 0) + 1;
      map[e.id] = ImpressionRecord(
        workId: e.id,
        showCount: nextCount,
        authorId: e.user.id,
        tags: [for (final t in e.tags) t.name],
      );
      counts[e.id] = nextCount;
    }
    while (map.length > maxSessionImpressions) {
      final evictedId = map.keys.first;
      map.remove(evictedId);
      counts.remove(evictedId);
    }
    impressionsDirty = true;
  }
}

/// Loads (or reuses from [session]) the taste profile, recent viewed work IDs,
/// impression counts, and skip evidence, offloading synthesis to [worker].
Future<(TasteProfile, Set<int>, Map<int, int>, NegativeSkipEvidence)>
loadMixerAccountContext(
  String accountId, {
  required MixerSession session,
  required RecommendationRepository repository,
  required HistoryRepository historyRepository,
  required DataWorker worker,
  required TagFoldTable tagFold,
  required DateTime now,
  required MuteFilterSnapshot mutes,
}) async {
  final repoVersion = repository.changeVersion;
  final structuralVersion = repository.structuralVersion;
  final historyVersion = historyRepository.changeVersion;

  final cachedProfile = session.cachedProfile;
  final structuralChanged =
      session.cachedStructuralVersion != structuralVersion;
  final passiveDelta = repoVersion - session.cachedSignalVersion;
  final passiveDue =
      passiveDelta > 0 &&
      cachedProfile != null &&
      (cachedProfile.observedWorkCount < 10 ||
          passiveDelta >= passiveProfileRefreshSignals ||
          session.cachedProfileBuiltAt == null ||
          now.difference(session.cachedProfileBuiltAt!) >=
              passiveProfileRefreshInterval);
  final needProfile =
      cachedProfile == null ||
      !identical(session.cachedMutes, mutes) ||
      structuralChanged ||
      passiveDue;
  final needViewed =
      session.cachedViewedIds == null ||
      session.cachedHistoryVersion != historyVersion;
  final needImpressions =
      session.cachedImpressions == null || structuralChanged;

  final historyFuture = needViewed
      ? historyRepository.recentContentIds(
          accountId: accountId,
          contentType: HistoryContentType.illust,
          since: now.toUtc().subtract(const Duration(days: 30)),
        )
      : null;

  if (needProfile) {
    if (historyFuture != null) {
      session
        ..cachedViewedIds = await historyFuture
        ..cachedHistoryVersion = historyVersion;
    }
    final viewedIds = session.cachedViewedIds ?? const <int>{};
    if (needImpressions) {
      final built = await repository.buildProfileAndSkipFromDb(
        accountId: accountId,
        recentViewedIds: viewedIds,
        now: now,
        tagFold: tagFold,
        mutes: mutes,
        worker: worker,
      );
      session
        ..setImpressions(built.impressions)
        ..cachedProfile = built.profile
        ..cachedMutes = mutes
        ..cachedStructuralVersion = structuralVersion
        ..cachedSignalVersion = repoVersion
        ..cachedProfileBuiltAt = now
        ..cachedSkipEvidence = built.skipEvidence
        ..impressionsDirty = false;
      return (
        built.profile,
        viewedIds,
        session.cachedImpressionCounts,
        built.skipEvidence,
      );
    }
    final impressionList =
        session.cachedImpressions?.values.toList(growable: false) ??
        const <ImpressionRecord>[];
    final profile = await repository.buildProfileFromDb(
      accountId: accountId,
      now: now,
      tagFold: tagFold,
      mutes: mutes,
    );
    final skipEvidence = await runBuildSkipEvidence(worker, (
      impressions: impressionList,
      recentViewedIds: viewedIds,
      profile: profile,
      tagFold: tagFold,
    ), label: 'rec.profile_and_skip');
    session
      ..cachedProfile = profile
      ..cachedMutes = mutes
      ..cachedStructuralVersion = structuralVersion
      ..cachedSignalVersion = repoVersion
      ..cachedProfileBuiltAt = now
      ..cachedSkipEvidence = skipEvidence
      ..impressionsDirty = false;
    return (profile, viewedIds, session.cachedImpressionCounts, skipEvidence);
  }

  final impressionsFuture = needImpressions
      ? repository.loadRecentImpressionDetails(accountId: accountId)
      : null;
  if (historyFuture != null || impressionsFuture != null) {
    final (viewed, impressions) = await (
      historyFuture ?? Future<Set<int>?>.value(null),
      impressionsFuture ?? Future<List<ImpressionRecord>?>.value(null),
    ).wait;
    if (viewed != null) {
      session
        ..cachedViewedIds = viewed
        ..cachedHistoryVersion = historyVersion;
    }
    if (impressions != null) session.setImpressions(impressions);
  }

  final viewedIds = session.cachedViewedIds ?? const <int>{};
  final impressionList =
      session.cachedImpressions?.values.toList(growable: false) ??
      const <ImpressionRecord>[];
  final impressionCounts = session.cachedImpressionCounts;

  final NegativeSkipEvidence skipEvidence;
  final existingSkip = session.cachedSkipEvidence;
  if (existingSkip == null || needViewed || session.impressionsDirty) {
    skipEvidence = await runBuildSkipEvidence(worker, (
      impressions: impressionList,
      recentViewedIds: viewedIds,
      profile: cachedProfile,
      tagFold: tagFold,
    ), label: 'rec.skip_evidence');
    session
      ..cachedSkipEvidence = skipEvidence
      ..impressionsDirty = false;
  } else {
    skipEvidence = existingSkip;
  }
  return (cachedProfile, viewedIds, impressionCounts, skipEvidence);
}
