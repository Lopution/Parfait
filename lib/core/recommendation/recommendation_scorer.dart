/// X-inspired scoring pipeline backed by `parfait-core::recommend` via
/// `parfait_native`.
library;

import 'package:parfait_native/parfait_native.dart' as native;

import '../mute/mute_models.dart';
import 'recommendation_models.dart';
import 'recommendation_native_codec.dart';
import 'taste_profile_engine.dart';

/// Ranks a pool of pre-filtered candidates for one feed page.
abstract final class RecommendationScorer {
  /// Scores [candidates] and selects up to [pageSize] items, returning both the
  /// selected page and the remaining scored pool sorted by pre-diversity score.
  static ({List<ScoredCandidate> selected, List<ScoredCandidate> remaining})
  rank(
    Iterable<RecommendationCandidate> candidates, {
    required TasteProfile profile,
    required ExplorationTilt tilt,
    required DateTime now,
    int pageSize = 30,
    Set<int> recentViewedIds = const {},
    Map<int, int> recentImpressionCounts = const {},
    NegativeSkipEvidence skipEvidence = NegativeSkipEvidence.empty,
    Set<int> followedAuthorIds = const {},
    MuteFilterSnapshot? blurMutes,
    TagFoldTable? tagFold,
  }) {
    final pool = candidates.toList(growable: false);
    if (pool.isEmpty || pageSize <= 0) {
      return (selected: const [], remaining: const []);
    }
    final dto = native.recommendRankCandidates(
      input: recRankInputToDto(
        pool: pool,
        profile: profile,
        tilt: tilt,
        now: now,
        pageSize: pageSize,
        recentViewedIds: recentViewedIds,
        recentImpressionCounts: recentImpressionCounts,
        skipEvidence: skipEvidence,
        followedAuthorIds: followedAuthorIds,
        blurMutes: blurMutes,
        tagFold: tagFold,
      ),
    );
    return recRankResultFromDto(pool, dto);
  }
}
