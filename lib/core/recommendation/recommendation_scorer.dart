/// X-inspired scoring pipeline backed by `parfait-core::recommend` via
/// `parfait_native`:
///
/// 1. `ActionProbabilityModel` predicts per-action engagement probabilities
///    `(P(dwell), P(bookmark), P(download), P(negative))`.
/// 2. `WeightedScorer` combines predicted probabilities linearly with seen and
///    blur-mute penalties.
/// 3. `OonScorer` applies the `ExplorationTilt` In-Network vs Out-of-Network
///    multiplier symmetrically across positive and negative scores.
/// 4. `AuthorDiversityScorer` applies X's exponential floor decay
///    `(1 - floor) * decay^k + floor` during greedy top-K selection alongside
///    evenly interleaved Out-of-Network exploration slots.
library;

import 'package:parfait_native/parfait_native.dart' as native;

import '../mute/mute_models.dart';
import 'action_probability_model.dart';
import 'recommendation_models.dart';
import 'recommendation_native_codec.dart';
import 'taste_profile_engine.dart';

/// Ranks a pool of pre-filtered candidates for one feed page.
abstract final class RecommendationScorer {
  // WeightedScorer linear weights over predicted action probabilities.
  static const double wDwell = 1.0;
  static const double wBookmark = 2.6;
  static const double wDownload = 3.0;
  static const double wNegative = 4.5;

  // AuthorDiversityScorer parameters matching X's `(1 - floor) * decay^k + floor`.
  static const double authorDiversityDecay = 0.45;
  static const double authorDiversityFloor = 0.25;

  /// Scores [candidates] and selects up to [pageSize] items using the
  /// `ActionProbabilityModel -> WeightedScorer -> OonScorer -> AuthorDiversityScorer`
  /// pipeline plus [tilt] exploration slot interleaving.
  ///
  /// Returns both the selected page and the remaining scored pool sorted by
  /// pre-diversity score so unselected strong candidates can compete on the
  /// next page.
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

  /// Applies X's `OonScorer` multiplier symmetrically so positive and negative
  /// scores remain monotonic across the real line.
  static double applyOonMultiplier(
    double score, {
    required bool isInNetwork,
    required ExplorationTilt tilt,
  }) => native.recommendApplyOonMultiplier(
    score: score,
    isInNetwork: isInNetwork,
    tilt: recTiltToDto(tilt),
  );

  /// Applies X's `AuthorDiversityScorer` formula
  /// `((1 - floor) * decay^k + floor)` for positive scores and symmetric
  /// subtractive attenuation for non-positive scores.
  static double applyAuthorDiversity(double score, {required int priorCount}) =>
      native.recommendApplyAuthorDiversity(
        score: score,
        priorCount: priorCount,
      );
}
