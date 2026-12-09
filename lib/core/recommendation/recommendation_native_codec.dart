/// Compact Dart <-> `parfait_native` DTO mappers for `parfait-core::recommend`.
library;

import 'package:parfait_native/parfait_native.dart' as native;

import '../mute/mute_models.dart';
import 'action_probability_model.dart';
import 'recommendation_models.dart';
import 'taste_profile_engine.dart';

native.RecContentTypeDto recContentTypeToDto(RecommendationContentType v) =>
    switch (v) {
      RecommendationContentType.illust => native.RecContentTypeDto.illust,
      RecommendationContentType.novel => native.RecContentTypeDto.novel,
    };

native.RecWorkSubtypeDto recWorkSubtypeToDto(WorkSubtype v) => switch (v) {
  WorkSubtype.illust => native.RecWorkSubtypeDto.illust,
  WorkSubtype.manga => native.RecWorkSubtypeDto.manga,
  WorkSubtype.unknown => native.RecWorkSubtypeDto.unknown,
};

WorkSubtype recWorkSubtypeFromDto(native.RecWorkSubtypeDto v) => switch (v) {
  native.RecWorkSubtypeDto.illust => WorkSubtype.illust,
  native.RecWorkSubtypeDto.manga => WorkSubtype.manga,
  native.RecWorkSubtypeDto.unknown => WorkSubtype.unknown,
};

native.RecSignalKindDto recSignalKindToDto(RecommendationSignalKind v) =>
    switch (v) {
      RecommendationSignalKind.dwell => native.RecSignalKindDto.dwell,
      RecommendationSignalKind.bookmark => native.RecSignalKindDto.bookmark,
      RecommendationSignalKind.watchLater => native.RecSignalKindDto.watchLater,
      RecommendationSignalKind.download => native.RecSignalKindDto.download,
      RecommendationSignalKind.bookmarkWarmup =>
        native.RecSignalKindDto.bookmarkWarmup,
    };

native.RecSoftDislikeKindDto recSoftDislikeKindToDto(SoftDislikeTargetKind v) =>
    switch (v) {
      SoftDislikeTargetKind.work => native.RecSoftDislikeKindDto.work,
      SoftDislikeTargetKind.tag => native.RecSoftDislikeKindDto.tag,
      SoftDislikeTargetKind.author => native.RecSoftDislikeKindDto.author,
    };

native.RecSuppressionKindDto recSuppressionKindToDto(
  ProfileSuppressionKind v,
) => switch (v) {
  ProfileSuppressionKind.tag => native.RecSuppressionKindDto.tag,
  ProfileSuppressionKind.author => native.RecSuppressionKindDto.author,
};

native.RecCandidateSourceDto recCandidateSourceToDto(CandidateSource v) =>
    switch (v) {
      CandidateSource.inNetworkFollow =>
        native.RecCandidateSourceDto.inNetworkFollow,
      CandidateSource.officialRecommended =>
        native.RecCandidateSourceDto.officialRecommended,
      CandidateSource.relatedSeed => native.RecCandidateSourceDto.relatedSeed,
    };

native.RecExplorationTiltDto recTiltToDto(ExplorationTilt v) => switch (v) {
  ExplorationTilt.focused => native.RecExplorationTiltDto.focused,
  ExplorationTilt.balanced => native.RecExplorationTiltDto.balanced,
  ExplorationTilt.explore => native.RecExplorationTiltDto.explore,
};

RecommendationReasonKind recReasonFromDto(
  native.RecReasonKindDto v,
) => switch (v) {
  native.RecReasonKindDto.inNetworkFollow =>
    RecommendationReasonKind.inNetworkFollow,
  native.RecReasonKindDto.matchedTags => RecommendationReasonKind.matchedTags,
  native.RecReasonKindDto.likedAuthor => RecommendationReasonKind.likedAuthor,
  native.RecReasonKindDto.relatedSeed => RecommendationReasonKind.relatedSeed,
  native.RecReasonKindDto.explorePick => RecommendationReasonKind.explorePick,
  native.RecReasonKindDto.qualityFallback =>
    RecommendationReasonKind.qualityFallback,
};

native.RecMuteFilterDto? recMuteFilterToDto(MuteFilterSnapshot? mutes) =>
    mutes == null
    ? null
    : native.RecMuteFilterDto(
        tags: mutes.tags.toList(growable: false),
        userIds: native.Int64List.fromList(
          mutes.users.keys.toList(growable: false),
        ),
        workIds: native.Int64List.fromList(
          mutes.workIds.toList(growable: false),
        ),
      );

native.RecSignalDto recSignalToDto(RecommendationSignal s) =>
    native.RecSignalDto(
      accountId: s.accountId,
      contentType: recContentTypeToDto(s.contentType),
      workSubtype: recWorkSubtypeToDto(s.workSubtype),
      workId: s.workId,
      authorId: s.authorId,
      authorName: s.authorName,
      signalKind: recSignalKindToDto(s.signalKind),
      weight: s.weight,
      tags: s.tags,
      occurredAtMicros: s.occurredAt.microsecondsSinceEpoch,
    );

native.RecSoftDislikeDto recSoftDislikeToDto(SoftDislikeEntry d) =>
    native.RecSoftDislikeDto(
      contentType: recContentTypeToDto(d.contentType),
      targetKind: recSoftDislikeKindToDto(d.targetKind),
      targetKey: d.targetKey,
      displayLabel: d.displayLabel,
      penalty: d.penalty,
      createdAtMicros: d.createdAt.microsecondsSinceEpoch,
    );

native.RecSuppressionDto recSuppressionToDto(ProfileSuppression s) =>
    native.RecSuppressionDto(
      contentType: recContentTypeToDto(s.contentType),
      targetKind: recSuppressionKindToDto(s.targetKind),
      targetKey: s.targetKey,
      displayLabel: s.displayLabel,
      createdAtMicros: s.createdAt.microsecondsSinceEpoch,
    );

native.RecImpressionDto recImpressionToDto(ImpressionRecord r) =>
    native.RecImpressionDto(
      workId: r.workId,
      showCount: r.showCount,
      authorId: r.authorId,
      tags: r.tags,
    );

native.RecSeedCandidateDto recSeedToDto(SeedCandidate s) =>
    native.RecSeedCandidateDto(
      workId: s.workId,
      subtype: recWorkSubtypeToDto(s.subtype),
      score: s.score,
      authorId: s.authorId,
    );

SeedCandidate recSeedFromDto(native.RecSeedCandidateDto d) => SeedCandidate(
  workId: d.workId,
  subtype: recWorkSubtypeFromDto(d.subtype),
  score: d.score,
  authorId: d.authorId,
);

ActionPredictions recPredictionsFromDto(native.RecActionPredictionsDto d) =>
    ActionPredictions(
      pDwell: d.pDwell,
      pBookmark: d.pBookmark,
      pDownload: d.pDownload,
      pNegative: d.pNegative,
    );

native.RecTasteProfileDto recTasteProfileToDto(TasteProfile p) =>
    native.RecTasteProfileDto(
      positiveSignalCount: p.positiveSignalCount,
      topTags: [
        for (final t in p.topTags)
          native.RecRankedTagDto(
            canonicalKey: t.canonicalKey,
            displayLabel: t.displayLabel,
            weight: t.weight,
          ),
      ],
      tagWeights: p.tagWeights,
      topAuthors: [
        for (final a in p.topAuthors)
          native.RecRankedAuthorDto(
            authorId: a.authorId,
            authorName: a.authorName,
            weight: a.weight,
          ),
      ],
      authorWeights: p.authorWeights,
      dwellEvidence: native.RecActionHeadEvidenceDto(
        tagWeights: p.dwellEvidence.tagWeights,
        authorWeights: p.dwellEvidence.authorWeights,
      ),
      bookmarkEvidence: native.RecActionHeadEvidenceDto(
        tagWeights: p.bookmarkEvidence.tagWeights,
        authorWeights: p.bookmarkEvidence.authorWeights,
      ),
      downloadEvidence: native.RecActionHeadEvidenceDto(
        tagWeights: p.downloadEvidence.tagWeights,
        authorWeights: p.downloadEvidence.authorWeights,
      ),
      dislikedWorkIds: native.Int64List.fromList(
        p.dislikedWorkIds.toList(growable: false),
      ),
      dislikedTagPenalties: p.dislikedTagPenalties,
      dislikedAuthorPenalties: p.dislikedAuthorPenalties,
      illustSeeds: [
        for (final s
            in p.seedsBySubtype[WorkSubtype.illust] ?? const <SeedCandidate>[])
          recSeedToDto(s),
      ],
      mangaSeeds: [
        for (final s
            in p.seedsBySubtype[WorkSubtype.manga] ?? const <SeedCandidate>[])
          recSeedToDto(s),
      ],
      tagDocumentFrequency: p.tagDocumentFrequency,
      observedWorkCount: p.observedWorkCount,
      aliasToCanonical: p.aliasToCanonical,
      positiveWorkIds: native.Int64List.fromList(
        p.positiveWorkIds.toList(growable: false),
      ),
    );

TasteProfile recTasteProfileFromDto(native.RecTasteProfileDto d) =>
    TasteProfile(
      positiveSignalCount: d.positiveSignalCount,
      topTags: [
        for (final t in d.topTags)
          RankedTag(
            canonicalKey: t.canonicalKey,
            displayLabel: t.displayLabel,
            weight: t.weight,
          ),
      ],
      tagWeights: d.tagWeights,
      topAuthors: [
        for (final a in d.topAuthors)
          RankedAuthor(
            authorId: a.authorId,
            authorName: a.authorName,
            weight: a.weight,
          ),
      ],
      authorWeights: d.authorWeights,
      dwellEvidence: ActionHeadEvidence(
        tagWeights: d.dwellEvidence.tagWeights,
        authorWeights: d.dwellEvidence.authorWeights,
      ),
      bookmarkEvidence: ActionHeadEvidence(
        tagWeights: d.bookmarkEvidence.tagWeights,
        authorWeights: d.bookmarkEvidence.authorWeights,
      ),
      downloadEvidence: ActionHeadEvidence(
        tagWeights: d.downloadEvidence.tagWeights,
        authorWeights: d.downloadEvidence.authorWeights,
      ),
      dislikedWorkIds: d.dislikedWorkIds.inner.toSet(),
      dislikedTagPenalties: d.dislikedTagPenalties,
      dislikedAuthorPenalties: d.dislikedAuthorPenalties,
      seedsBySubtype: {
        WorkSubtype.illust: [for (final s in d.illustSeeds) recSeedFromDto(s)],
        WorkSubtype.manga: [for (final s in d.mangaSeeds) recSeedFromDto(s)],
      },
      tagDocumentFrequency: d.tagDocumentFrequency,
      observedWorkCount: d.observedWorkCount,
      aliasToCanonical: d.aliasToCanonical,
      positiveWorkIds: d.positiveWorkIds.inner.toSet(),
    );

native.RecNegativeSkipEvidenceDto recSkipToDto(NegativeSkipEvidence e) =>
    native.RecNegativeSkipEvidenceDto(
      tagSkipRates: e.tagSkipRates,
      authorSkipRates: e.authorSkipRates,
    );

NegativeSkipEvidence recSkipFromDto(native.RecNegativeSkipEvidenceDto d) =>
    NegativeSkipEvidence(
      tagSkipRates: d.tagSkipRates,
      authorSkipRates: d.authorSkipRates,
    );

native.RecCandidateWorkDto recCandidateToDto(RecommendationCandidate c) =>
    native.RecCandidateWorkDto(
      workId: c.entity.id,
      authorId: c.entity.user.id,
      authorIsFollowed: c.entity.user.isFollowed == true,
      tags: [for (final tag in c.entity.tags) tag.name],
      totalBookmarks: c.entity.totalBookmarks,
      totalView: c.entity.totalView,
      createDate: c.entity.createDate,
      source: recCandidateSourceToDto(c.source),
      relatedHitCount: c.relatedHitCount,
    );

native.RecBuildProfileInputDto recBuildProfileInputToDto({
  required List<RecommendationSignal> signals,
  required List<SoftDislikeEntry> softDislikes,
  required List<ProfileSuppression> suppressions,
  required DateTime now,
  TagFoldTable? tagFold,
  MuteFilterSnapshot? mutes,
}) => native.RecBuildProfileInputDto(
  signals: [for (final s in signals) recSignalToDto(s)],
  softDislikes: [for (final d in softDislikes) recSoftDislikeToDto(d)],
  suppressions: [for (final s in suppressions) recSuppressionToDto(s)],
  nowMicros: now.microsecondsSinceEpoch,
  tagFold: tagFold?.toNativeDto(),
  mutes: recMuteFilterToDto(mutes),
);

native.RecRankInputDto recRankInputToDto({
  required List<RecommendationCandidate> pool,
  required TasteProfile profile,
  required ExplorationTilt tilt,
  required DateTime now,
  required int pageSize,
  required Set<int> recentViewedIds,
  required Map<int, int> recentImpressionCounts,
  required NegativeSkipEvidence skipEvidence,
  required Set<int> followedAuthorIds,
  required MuteFilterSnapshot? blurMutes,
  required TagFoldTable? tagFold,
}) => native.RecRankInputDto(
  candidates: [for (final c in pool) recCandidateToDto(c)],
  profile: recTasteProfileToDto(profile),
  tilt: recTiltToDto(tilt),
  nowMicros: now.microsecondsSinceEpoch,
  pageSize: pageSize,
  recentViewedIds: native.Int64List.fromList(
    recentViewedIds.toList(growable: false),
  ),
  recentImpressionCounts: recentImpressionCounts,
  skipEvidence: recSkipToDto(skipEvidence),
  followedAuthorIds: native.Int64List.fromList(
    followedAuthorIds.toList(growable: false),
  ),
  blurMutes: recMuteFilterToDto(blurMutes),
  tagFold: tagFold?.toNativeDto(),
);

({List<ScoredCandidate> selected, List<ScoredCandidate> remaining})
recRankResultFromDto(
  List<RecommendationCandidate> pool,
  native.RecRankOutputDto dto,
) {
  ScoredCandidate mapRef(native.RecScoredCandidateRefDto r) => ScoredCandidate(
    candidate: pool[r.candidateIndex],
    rawScore: r.rawScore,
    finalScore: r.finalScore,
    reason: recReasonFromDto(r.reason),
    predictions: recPredictionsFromDto(r.predictions),
    matchedTags: r.matchedTags,
  );
  return (
    selected: [for (final r in dto.selected) mapRef(r)],
    remaining: [for (final r in dto.remaining) mapRef(r)],
  );
}
