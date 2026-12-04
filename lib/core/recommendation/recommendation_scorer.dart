/// Pure-Dart X-inspired scoring pipeline (`xai-org/x-algorithm` paradigm):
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

import 'dart:math' as math;

import '../mute/mute_models.dart';
import '../mute/mute_predicate.dart';
import 'action_probability_model.dart';
import 'recommendation_models.dart';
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
    final pool = candidates.toList();
    if (pool.isEmpty || pageSize <= 0) {
      return (selected: const [], remaining: const []);
    }

    // Combined corpus DF (profile history + current pool), folded through both
    // translation table and co-occurrence synonym aliases.
    final dfMap = Map<String, int>.of(profile.tagDocumentFrequency);
    final corpusSize = profile.observedWorkCount + pool.length;
    final candidateCanonicalTags = <int, List<String>>{};
    for (final candidate in pool) {
      final seen = <String>{};
      final tags = <String>[];
      for (final tag in candidate.entity.tags) {
        final raw = tag.name.trim();
        if (raw.isEmpty) continue;
        final folded = tagFold?.foldKey(raw) ?? normalizeTagKey(raw);
        final key = profile.canonicalAlias(folded);
        if (seen.add(key)) {
          tags.add(key);
          dfMap[key] = (dfMap[key] ?? 0) + 1;
        }
      }
      candidateCanonicalTags[candidate.entity.id] = tags;
    }

    final scored = <_ScoredWork>[];
    for (final candidate in pool) {
      final entity = candidate.entity;
      if (profile.dislikedWorkIds.contains(entity.id)) continue;

      final tags = candidateCanonicalTags[entity.id] ?? const <String>[];

      // Stage 1: Phoenix-style multi-head ActionProbabilityModel.
      final predictionResult = ActionProbabilityModel.predict(
        candidate: candidate,
        canonicalTags: tags,
        profile: profile,
        skipEvidence: skipEvidence,
        followedAuthorIds: followedAuthorIds,
        dfMap: dfMap,
        corpusSize: corpusSize,
        now: now,
      );
      final p = predictionResult.predictions;

      // Stage 2: WeightedScorer (linear sum of action probabilities minus
      // seen/repeat-impression decay and blur-mute penalty).
      final isRecentViewed = recentViewedIds.contains(entity.id);
      final showCount = recentImpressionCounts[entity.id] ?? 0;
      final seenPenalty =
          (isRecentViewed ? 2.5 : 0.0) +
          (showCount > 0 ? 0.8 * math.min(showCount, 3) : 0.0);
      final blurMuted =
          blurMutes != null && muteHitFor(entity, blurMutes) != null;
      final blurMutePenalty = blurMuted ? 3.0 : 0.0;

      final weightedScore =
          wDwell * p.pDwell +
          wBookmark * p.pBookmark +
          wDownload * p.pDownload -
          wNegative * p.pNegative -
          seenPenalty -
          blurMutePenalty;

      // Stage 3: OonScorer (In-Network vs Out-of-Network multiplier).
      final oonScore = applyOonMultiplier(
        weightedScore,
        isInNetwork: candidate.source.isInNetwork,
        tilt: tilt,
      );

      final authorId = entity.user.id;
      final reason = _reasonFor(
        candidate: candidate,
        tagEvidence: predictionResult.tagEvidence,
        authorEvidence: predictionResult.authorEvidence,
      );

      scored.add(
        _ScoredWork(
          candidate: candidate,
          predictions: p,
          rawScore: oonScore,
          tagEvidence: predictionResult.tagEvidence,
          explorePrior: p.pBookmark + 0.5 * p.pDwell,
          isRecentViewedOrImpressed: isRecentViewed || showCount > 0,
          isTopProfileAuthor: profile.authorWeights.containsKey(authorId),
          isPenalized: blurMuted || p.pNegative >= 0.15,
          reason: reason,
          matchedTags: predictionResult.matchedTags,
        ),
      );
    }

    if (scored.isEmpty) {
      return (selected: const [], remaining: const []);
    }

    final targetCount = math.min(pageSize, scored.length);

    // Reserve Out-of-Network explore slots only when profile is warm enough
    // to distinguish out-of-bubble items; on cold start base quality dominates.
    final exploreCount = profile.isWarm
        ? (targetCount * tilt.exploreRatio).round().clamp(0, targetCount ~/ 2)
        : 0;

    final explorePool =
        scored
            .where(
              (item) =>
                  item.candidate.source ==
                      CandidateSource.officialRecommended &&
                  !item.isTopProfileAuthor &&
                  item.tagEvidence < 0.25 &&
                  !item.isRecentViewedOrImpressed &&
                  !item.isPenalized,
            )
            .toList()
          ..sort((a, b) => b.explorePrior.compareTo(a.explorePrior));

    final explorePicks = <_ScoredWork>[];
    final explorePickedIds = <int>{};
    final exploreAuthors = <int>{};
    for (final item in explorePool) {
      if (explorePicks.length >= exploreCount) break;
      final authorId = item.candidate.entity.user.id;
      if (!exploreAuthors.add(authorId)) continue;
      explorePicks.add(item);
      explorePickedIds.add(item.candidate.entity.id);
    }

    // Stage 4: AuthorDiversityScorer + TopKSelector.
    final personalizedTarget = targetCount - explorePicks.length;
    final available = [
      for (final item in scored)
        if (!explorePickedIds.contains(item.candidate.entity.id)) item,
    ];
    final authorCounts = <int, int>{};
    final personalizedPicks = <ScoredCandidate>[];

    while (personalizedPicks.length < personalizedTarget &&
        available.isNotEmpty) {
      var bestIndex = 0;
      var bestEffective = double.negativeInfinity;
      for (var i = 0; i < available.length; i++) {
        final item = available[i];
        final kAuthor = authorCounts[item.candidate.entity.user.id] ?? 0;
        final eff = applyAuthorDiversity(item.rawScore, priorCount: kAuthor);
        if (eff > bestEffective) {
          bestEffective = eff;
          bestIndex = i;
        }
      }
      final picked = available.removeAt(bestIndex);
      final authorId = picked.candidate.entity.user.id;
      authorCounts[authorId] = (authorCounts[authorId] ?? 0) + 1;
      personalizedPicks.add(
        ScoredCandidate(
          candidate: picked.candidate,
          rawScore: picked.rawScore,
          finalScore: bestEffective,
          reason: picked.reason,
          predictions: picked.predictions,
          matchedTags: picked.matchedTags,
        ),
      );
    }

    // Interleave Out-of-Network explore picks evenly across the page.
    final selected = _interleave(personalizedPicks, [
      for (final item in explorePicks)
        ScoredCandidate(
          candidate: item.candidate,
          rawScore: item.rawScore,
          finalScore: item.explorePrior,
          reason: RecommendationReasonKind.explorePick,
          predictions: item.predictions,
        ),
    ]);

    available.sort((a, b) => b.rawScore.compareTo(a.rawScore));
    final remaining = [
      for (final item in available)
        ScoredCandidate(
          candidate: item.candidate,
          rawScore: item.rawScore,
          finalScore: item.rawScore,
          reason: item.reason,
          predictions: item.predictions,
          matchedTags: item.matchedTags,
        ),
    ];

    return (selected: selected, remaining: remaining);
  }

  /// Applies X's `OonScorer` multiplier symmetrically so positive and negative
  /// scores remain monotonic across the real line.
  static double applyOonMultiplier(
    double score, {
    required bool isInNetwork,
    required ExplorationTilt tilt,
  }) {
    final mult = isInNetwork ? tilt.inNetworkMultiplier : tilt.oonMultiplier;
    if (mult == 1.0) return score;
    return score > 0 ? score * mult : score / mult;
  }

  /// Applies X's `AuthorDiversityScorer` formula
  /// `((1 - floor) * decay^k + floor)` for positive scores and symmetric
  /// subtractive attenuation for non-positive scores.
  static double applyAuthorDiversity(double score, {required int priorCount}) {
    if (priorCount <= 0) return score;
    if (score > 0) {
      final mult =
          (1.0 - authorDiversityFloor) *
              math.pow(authorDiversityDecay, priorCount).toDouble() +
          authorDiversityFloor;
      return score * mult;
    }
    return score - 0.8 * priorCount;
  }

  static RecommendationReasonKind _reasonFor({
    required RecommendationCandidate candidate,
    required double tagEvidence,
    required double authorEvidence,
  }) {
    if (candidate.source.isInNetwork) {
      return RecommendationReasonKind.inNetworkFollow;
    }
    if (candidate.source == CandidateSource.relatedSeed) {
      return RecommendationReasonKind.relatedSeed;
    }
    if (authorEvidence >= 0.45 && authorEvidence >= tagEvidence) {
      return RecommendationReasonKind.likedAuthor;
    }
    if (tagEvidence >= 0.25) {
      return RecommendationReasonKind.matchedTags;
    }
    return RecommendationReasonKind.qualityFallback;
  }

  static List<ScoredCandidate> _interleave(
    List<ScoredCandidate> primary,
    List<ScoredCandidate> explore,
  ) {
    if (explore.isEmpty) return primary;
    if (primary.isEmpty) return explore;
    final total = primary.length + explore.length;
    final stride = math.max(2, total ~/ explore.length);
    final result = <ScoredCandidate>[];
    var pIdx = 0;
    var eIdx = 0;
    for (var slot = 0; slot < total; slot++) {
      final wantsExplore =
          eIdx < explore.length &&
          ((slot + 1) % stride == 0 || pIdx >= primary.length);
      if (wantsExplore) {
        result.add(explore[eIdx++]);
      } else {
        result.add(primary[pIdx++]);
      }
    }
    return result;
  }
}

class _ScoredWork {
  const _ScoredWork({
    required this.candidate,
    required this.predictions,
    required this.rawScore,
    required this.tagEvidence,
    required this.explorePrior,
    required this.isRecentViewedOrImpressed,
    required this.isTopProfileAuthor,
    required this.isPenalized,
    required this.reason,
    required this.matchedTags,
  });

  final RecommendationCandidate candidate;
  final ActionPredictions predictions;
  final double rawScore;
  final double tagEvidence;
  final double explorePrior;
  final bool isRecentViewedOrImpressed;
  final bool isTopProfileAuthor;
  final bool isPenalized;
  final RecommendationReasonKind reason;
  final List<String> matchedTags;
}
