/// On-device multi-head action probability model backed by
/// `parfait-core::recommend` via `parfait_native`: predicts explicit
/// probabilities (`P(dwell)`, `P(bookmark)`, `P(download)`, `P(negative)`)
/// from the user's chronological action sequence, soft dislikes, and skips.
library;

import 'package:parfait_native/parfait_native.dart' as native;

import 'recommendation_models.dart';
import 'recommendation_native_codec.dart';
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
  return native.recommendBuildTagAliasMap(
    workTags: {
      for (final MapEntry(:key, :value) in workTags.entries)
        key: value.toList(growable: false),
    },
    dfMap: dfMap,
    rawTagScores: rawTagScores,
  );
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
  final out = native.recommendSelectDiverseAuthorSeeds(
    seeds: [for (final s in seeds) recSeedToDto(s)],
    maxSeeds: maxSeeds,
  );
  return [for (final dto in out) recSeedFromDto(dto)];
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
    return recSkipFromDto(
      native.recommendBuildSkipEvidence(
        input: native.RecBuildSkipInputDto(
          impressions: [for (final r in impressions) recImpressionToDto(r)],
          engagedWorkIds: native.Int64List.fromList(
            engagedWorkIds.toList(growable: false),
          ),
          profile: recTasteProfileToDto(profile),
          tagFold: tagFold?.toNativeDto(),
        ),
      ),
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
    final out = native.recommendPredictActionProbabilities(
      input: native.RecPredictInputDto(
        candidate: recCandidateToDto(candidate),
        canonicalTags: canonicalTags,
        profile: recTasteProfileToDto(profile),
        skipEvidence: recSkipToDto(skipEvidence),
        followedAuthorIds: native.Int64List.fromList(
          followedAuthorIds.toList(growable: false),
        ),
        dfMap: dfMap,
        corpusSize: corpusSize,
        nowMicros: now.microsecondsSinceEpoch,
      ),
    );
    return (
      predictions: recPredictionsFromDto(out.predictions),
      matchedTags: out.matchedTags,
      tagEvidence: out.tagEvidence,
      authorEvidence: out.authorEvidence,
    );
  }
}
