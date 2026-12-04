/// On-device multi-head action probability model following `xai-org/x-algorithm`'s
/// Phoenix scorer paradigm: predicts explicit probabilities for each user action
/// (`P(dwell)`, `P(bookmark)`, `P(download)`, `P(negative)`) from the user's
/// chronological action sequence, explicit soft dislikes, and implicit skips.
library;

import 'dart:math' as math;

import '../entity/illust_entity.dart';
import 'recommendation_models.dart';
import 'taste_profile_engine.dart';

/// Builds an exact co-occurrence synonym fold map (e.g. `bluearchive` ->
/// `ブルーアーカイブ`) so bilingual/abbreviated Pixiv tags neither double-count
/// in action prediction nor duplicate entries in the Taste Profile UI.
Map<String, String> buildTagAliasMap({
  required Map<int, Set<String>> workTags,
  required Map<String, int> dfMap,
  required Map<String, double> rawTagScores,
}) {
  if (workTags.length < 2) return const {};

  final candidates =
      [
        for (final entry in dfMap.entries)
          if (entry.value >= 2 && !isGenericStopTag(entry.key)) entry.key,
      ]..sort((a, b) {
        final byDf = (dfMap[b] ?? 0).compareTo(dfMap[a] ?? 0);
        if (byDf != 0) return byDf;
        return (rawTagScores[b] ?? 0.0).compareTo(rawTagScores[a] ?? 0.0);
      });

  final top = candidates.take(100).toList(growable: false);
  if (top.length < 2) return const {};
  final topSet = top.toSet();

  final tagWorks = <String, Set<int>>{};
  for (final MapEntry(key: workId, value: tags) in workTags.entries) {
    for (final tag in tags) {
      if (topSet.contains(tag)) {
        tagWorks.putIfAbsent(tag, () => <int>{}).add(workId);
      }
    }
  }

  final aliasToRoot = <String, String>{};
  for (var i = 0; i < top.length; i++) {
    final root = top[i];
    if (aliasToRoot.containsKey(root)) continue;
    final rootWorks = tagWorks[root];
    if (rootWorks == null || rootWorks.length < 2) continue;

    for (var j = i + 1; j < top.length; j++) {
      final other = top[j];
      if (aliasToRoot.containsKey(other)) continue;
      final otherWorks = tagWorks[other];
      if (otherWorks == null || otherWorks.length < 2) continue;

      var cooccur = 0;
      for (final w in otherWorks) {
        if (rootWorks.contains(w)) cooccur++;
      }
      if (cooccur < 2) continue;
      final containment = cooccur / otherWorks.length;
      final reverseOverlap = cooccur / rootWorks.length;
      if (containment >= 0.75 && reverseOverlap >= 0.45) {
        aliasToRoot[other] = root;
      }
    }
  }
  return aliasToRoot;
}

/// Orders [seeds] by decayed action score while spreading picks across distinct
/// authors so `/v2/illust/related` does not spend its budget on one artist.
List<SeedCandidate> selectDiverseAuthorSeeds(
  List<SeedCandidate> seeds, {
  required int maxSeeds,
}) {
  if (seeds.length <= 1 || maxSeeds <= 0) {
    return seeds.take(maxSeeds).toList(growable: false);
  }
  final sorted = List<SeedCandidate>.of(seeds)
    ..sort((a, b) => b.score.compareTo(a.score));

  final selected = <SeedCandidate>[];
  final seenAuthors = <int>{};
  final deferred = <SeedCandidate>[];

  for (final seed in sorted) {
    if (selected.length >= maxSeeds) break;
    if (seed.authorId > 0 && !seenAuthors.add(seed.authorId)) {
      deferred.add(seed);
      continue;
    }
    selected.add(seed);
  }
  for (final seed in deferred) {
    if (selected.length >= maxSeeds) break;
    selected.add(seed);
  }
  return selected;
}

/// Implicit negative evidence aggregated from shown-and-ignored impressions
/// (`rec_impressions`) to feed the `P(negative)` head alongside explicit soft
/// dislikes.
class NegativeSkipEvidence {
  const NegativeSkipEvidence({
    this.tagSkipRates = const {},
    this.authorSkipRates = const {},
  });

  static const empty = NegativeSkipEvidence();

  final Map<String, double> tagSkipRates;
  final Map<int, double> authorSkipRates;

  static NegativeSkipEvidence fromImpressions({
    required List<ImpressionRecord> impressions,
    required Set<int> engagedWorkIds,
    required TasteProfile profile,
    TagFoldTable? tagFold,
  }) {
    if (impressions.isEmpty) return empty;
    final skippedTagWorks = <String, Set<int>>{};
    final skippedAuthorWorks = <int, Set<int>>{};

    for (final record in impressions) {
      if (engagedWorkIds.contains(record.workId)) continue;
      if (record.authorId > 0) {
        skippedAuthorWorks
            .putIfAbsent(record.authorId, () => <int>{})
            .add(record.workId);
      }
      for (final raw in record.tags) {
        final trimmed = raw.trim();
        if (trimmed.isEmpty) continue;
        final folded = tagFold?.foldKey(trimmed) ?? normalizeTagKey(trimmed);
        final canonical = profile.canonicalAlias(folded);
        if (isGenericStopTag(canonical)) continue;
        skippedTagWorks
            .putIfAbsent(canonical, () => <int>{})
            .add(record.workId);
      }
    }

    final tagRates = <String, double>{};
    for (final MapEntry(key: tag, value: works) in skippedTagWorks.entries) {
      if (works.length < 4) continue;
      // Laplace-smoothed skip intensity above threshold, softened by positive
      // tag affinity so a popular interest isn't over-penalized by casual scrolling.
      final raw = ((works.length - 3) / (works.length + 2)).clamp(0.0, 0.7);
      final affinity = profile.tagWeights[tag] ?? 0.0;
      tagRates[tag] = raw * (1.0 - 0.5 * affinity);
    }

    final authorRates = <int, double>{};
    for (final MapEntry(key: authorId, value: works)
        in skippedAuthorWorks.entries) {
      if (works.length < 3) continue;
      final raw = ((works.length - 2) / (works.length + 2)).clamp(0.0, 0.7);
      final affinity = profile.authorWeights[authorId] ?? 0.0;
      authorRates[authorId] = raw * (1.0 - 0.5 * affinity);
    }

    return NegativeSkipEvidence(
      tagSkipRates: tagRates,
      authorSkipRates: authorRates,
    );
  }
}

/// Predicts per-action engagement probabilities `(pDwell, pBookmark, pDownload,
/// pNegative)` for one candidate work via logistic log-odds shifts from the
/// candidate's smoothed engagement base rate.
abstract final class ActionProbabilityModel {
  static ({
    ActionPredictions predictions,
    List<String> matchedTags,
    double tagEvidence,
    double authorEvidence,
  })
  predict({
    required RecommendationCandidate candidate,
    required List<String> canonicalTags,
    required TasteProfile profile,
    required NegativeSkipEvidence skipEvidence,
    required Set<int> followedAuthorIds,
    required Map<String, int> dfMap,
    required int corpusSize,
    required DateTime now,
  }) {
    final entity = candidate.entity;
    final authorId = entity.user.id;
    final isFollowed =
        candidate.source.isInNetwork ||
        followedAuthorIds.contains(authorId) ||
        entity.user.isFollowed == true;

    // Smoothed Bayesian engagement base rate from Pixiv stats + freshness.
    final baseRate = _smoothedEngagementBase(entity, now);

    // Per-head canonical tag log-odds evidence (Top-3 IDF-weighted matches).
    final dwellTags = _topTagAffinity(
      canonicalTags: canonicalTags,
      weights: profile.dwellEvidence.tagWeights.isNotEmpty
          ? profile.dwellEvidence.tagWeights
          : profile.tagWeights,
      dfMap: dfMap,
      corpusSize: corpusSize,
    );
    final bookmarkTags = _topTagAffinity(
      canonicalTags: canonicalTags,
      weights: profile.bookmarkEvidence.tagWeights.isNotEmpty
          ? profile.bookmarkEvidence.tagWeights
          : profile.tagWeights,
      dfMap: dfMap,
      corpusSize: corpusSize,
    );
    final downloadTags = _topTagAffinity(
      canonicalTags: canonicalTags,
      weights: profile.downloadEvidence.tagWeights.isNotEmpty
          ? profile.downloadEvidence.tagWeights
          : profile.tagWeights,
      dfMap: dfMap,
      corpusSize: corpusSize,
    );

    // Per-head author evidence (live FollowStore provides a modest prior;
    // when a head has its own history, non-matching authors only receive a
    // light cross-head transfer prior rather than overriding the head).
    final dislikeAuthor = profile.dislikedAuthorPenalties[authorId] ?? 0.0;
    final followPrior = isFollowed && dislikeAuthor == 0.0 ? 0.20 : 0.0;
    final baseAuthor = profile.authorWeights[authorId] ?? 0.0;
    final dwellAuthor = math.max(
      followPrior,
      _headAuthorEvidence(
        head: profile.dwellEvidence,
        authorId: authorId,
        fallbackAuthorWeight: baseAuthor,
        coldFallbackScale: 1.0,
      ),
    );
    final bookmarkAuthor = math.max(
      followPrior * 0.8,
      _headAuthorEvidence(
        head: profile.bookmarkEvidence,
        authorId: authorId,
        fallbackAuthorWeight: baseAuthor,
        coldFallbackScale: 0.8,
      ),
    );
    final downloadAuthor = _headAuthorEvidence(
      head: profile.downloadEvidence,
      authorId: authorId,
      fallbackAuthorWeight: baseAuthor,
      coldFallbackScale: 0.6,
    );

    // Item-to-item collaborative retrieval evidence from /v2/illust/related.
    final relatedHits = candidate.relatedHitCount > 0
        ? candidate.relatedHitCount
        : (candidate.source == CandidateSource.relatedSeed ? 1 : 0);
    final cfShift = profile.isWarm && relatedHits > 0
        ? 0.55 * math.log(1.0 + relatedHits)
        : 0.0;

    // Positive heads: sigmoid(logit(base prior) + user evidence shifts).
    final pDwell = _sigmoid(
      _logit(0.12 + 0.30 * baseRate) +
          1.9 * dwellTags.score +
          1.4 * dwellAuthor +
          0.9 * cfShift,
    );
    final pBookmark = _sigmoid(
      _logit(0.05 + 0.25 * baseRate) +
          2.2 * bookmarkTags.score +
          1.8 * bookmarkAuthor +
          1.1 * cfShift,
    );
    final pDownload = _sigmoid(
      _logit(0.02 + 0.12 * baseRate) +
          2.0 * downloadTags.score +
          1.9 * downloadAuthor +
          0.6 * cfShift,
    );

    // Negative head: combines explicit soft dislikes + implicit CTR skips.
    var explicitTagNeg = 0.0;
    var implicitTagNeg = 0.0;
    for (final key in canonicalTags) {
      final dislike = profile.dislikedTagPenalties[key];
      if (dislike != null && dislike > 0) explicitTagNeg += dislike;
      final skip = skipEvidence.tagSkipRates[key];
      if (skip != null && skip > implicitTagNeg) implicitTagNeg = skip;
    }
    final implicitAuthorNeg = skipEvidence.authorSkipRates[authorId] ?? 0.0;
    final negEvidence =
        2.2 * (explicitTagNeg + dislikeAuthor) +
        1.1 * (implicitTagNeg + implicitAuthorNeg);
    final pNegative = _sigmoid(_logit(0.03) + negEvidence);

    return (
      predictions: ActionPredictions(
        pDwell: pDwell,
        pBookmark: pBookmark,
        pDownload: pDownload,
        pNegative: pNegative,
      ),
      matchedTags: bookmarkTags.matched.isNotEmpty
          ? bookmarkTags.matched
          : dwellTags.matched,
      tagEvidence: math.max(dwellTags.score, bookmarkTags.score),
      authorEvidence: math.max(dwellAuthor, bookmarkAuthor),
    );
  }

  static double _headAuthorEvidence({
    required ActionHeadEvidence head,
    required int authorId,
    required double fallbackAuthorWeight,
    required double coldFallbackScale,
  }) {
    if (head.authorWeights.isEmpty) {
      return fallbackAuthorWeight * coldFallbackScale;
    }
    return head.authorWeights[authorId] ?? fallbackAuthorWeight * 0.25;
  }

  static ({double score, List<String> matched}) _topTagAffinity({
    required List<String> canonicalTags,
    required Map<String, double> weights,
    required Map<String, int> dfMap,
    required int corpusSize,
  }) {
    if (canonicalTags.isEmpty || weights.isEmpty) {
      return (score: 0.0, matched: const []);
    }
    final hits = <(String key, double value)>[];
    for (final key in canonicalTags) {
      final w = weights[key];
      if (w == null || w <= 0) continue;
      final specificity = tagSpecificityMultiplier(
        key,
        df: dfMap[key] ?? 0,
        corpusSize: corpusSize,
      );
      hits.add((key, w * specificity));
    }
    if (hits.isEmpty) return (score: 0.0, matched: const []);
    hits.sort((a, b) => b.$2.compareTo(a.$2));
    final top = hits.take(3).toList(growable: false);
    final avg =
        top.fold<double>(0.0, (sum, entry) => sum + entry.$2) / top.length;
    return (score: avg, matched: [for (final entry in top) entry.$1]);
  }

  static double _smoothedEngagementBase(IllustEntity entity, DateTime now) {
    final bookmarks = math.max(0, entity.totalBookmarks);
    final views = math.max(1, entity.totalView);
    final smoothedRate = (bookmarks + 10.0) / (views + 200.0);
    final rateTerm = (smoothedRate / 0.15).clamp(0.0, 1.0);
    final popTerm = math.min(
      1.0,
      math.log(1.0 + bookmarks) / math.log(1.0 + 5000.0),
    );
    final recency = _recencyFactor(entity.createDate, now);
    return (0.60 * rateTerm + 0.25 * popTerm + 0.15 * recency).clamp(0.0, 1.0);
  }

  static double _recencyFactor(String? rawCreateDate, DateTime now) {
    if (rawCreateDate == null || rawCreateDate.isEmpty) return 0.5;
    final parsed = DateTime.tryParse(rawCreateDate);
    if (parsed == null) return 0.5;
    final ageDays = math.max(
      0.0,
      now.toUtc().difference(parsed.toUtc()).inMicroseconds /
          Duration.microsecondsPerDay,
    );
    return math.pow(2.0, -ageDays / 60.0).toDouble();
  }

  static double _logit(double p) {
    final clamped = p.clamp(1e-4, 1.0 - 1e-4);
    return math.log(clamped / (1.0 - clamped));
  }

  static double _sigmoid(double x) => 1.0 / (1.0 + math.exp(-x));
}
