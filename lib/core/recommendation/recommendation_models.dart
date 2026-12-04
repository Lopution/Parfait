/// Domain models for Parfait's on-device personalized recommendation engine.
library;

import '../entity/illust_entity.dart';

/// User-facing feed mode for Home Recommended (`illust` and `manga` tabs).
enum RecommendationMode {
  /// Direct pass-through of Pixiv's `/v1/illust/recommended`.
  official('official'),

  /// On-device taste profile + dual-source recall + weighted diversity rerank.
  personalized('personalized');

  const RecommendationMode(this.storageValue);

  final String storageValue;

  static RecommendationMode fromStorage(Object? value) {
    for (final mode in values) {
      if (mode.storageValue == value) return mode;
    }
    return RecommendationMode.official;
  }
}

/// Balances In-Network / close taste against Out-of-Network discovery (`OonScorer`).
enum ExplorationTilt {
  /// Favors In-Network followed artists & close taste (~10% explore slots).
  focused(
    'focused',
    relatedShare: 0.50,
    exploreRatio: 0.10,
    inNetworkMultiplier: 1.15,
    oonMultiplier: 0.88,
  ),

  /// Default balance between In-Network and Out-of-Network (~20% explore slots).
  balanced(
    'balanced',
    relatedShare: 0.35,
    exploreRatio: 0.20,
    inNetworkMultiplier: 1.00,
    oonMultiplier: 1.00,
  ),

  /// Elevates Out-of-Network discovery (~35% explore slots).
  explore(
    'explore',
    relatedShare: 0.15,
    exploreRatio: 0.35,
    inNetworkMultiplier: 0.82,
    oonMultiplier: 1.18,
  );

  const ExplorationTilt(
    this.storageValue, {
    required this.relatedShare,
    required this.exploreRatio,
    required this.inNetworkMultiplier,
    required this.oonMultiplier,
  });

  final String storageValue;
  final double relatedShare;
  final double exploreRatio;

  /// `OonScorer` multiplier applied to In-Network (`Thunder`) candidates.
  final double inNetworkMultiplier;

  /// `OonScorer` multiplier applied to Out-of-Network (`Phoenix`) candidates.
  final double oonMultiplier;

  static ExplorationTilt fromStorage(Object? value) {
    for (final tilt in values) {
      if (tilt.storageValue == value) return tilt;
    }
    return ExplorationTilt.balanced;
  }
}

/// Content domain discriminator persisted in `recommendation.db` so future
/// novel support can coexist without a breaking schema migration.
enum RecommendationContentType {
  illust('illust'),
  novel('novel');

  const RecommendationContentType(this.storageValue);

  final String storageValue;

  static RecommendationContentType fromStorage(Object? value) {
    for (final type in values) {
      if (type.storageValue == value) return type;
    }
    throw FormatException('unknown recommendation content type: $value');
  }
}

/// Distinguishes illust/ugoira vs manga works for seed selection.
enum WorkSubtype {
  illust('illust'),
  manga('manga'),
  unknown('unknown');

  const WorkSubtype(this.storageValue);

  final String storageValue;

  static WorkSubtype fromIllustType(IllustType type) => switch (type) {
    IllustType.manga => WorkSubtype.manga,
    IllustType.illust || IllustType.ugoira => WorkSubtype.illust,
  };

  static WorkSubtype fromStorage(Object? value) {
    for (final subtype in values) {
      if (subtype.storageValue == value) return subtype;
    }
    return WorkSubtype.unknown;
  }
}

/// Positive user interaction kinds recorded in `rec_signal_events`.
enum RecommendationSignalKind {
  dwell('dwell', baseWeight: 1.0),
  bookmark('bookmark', baseWeight: 3.0),
  watchLater('watch_later', baseWeight: 2.0),
  download('download', baseWeight: 2.5),
  bookmarkWarmup('bookmark_warmup', baseWeight: 2.2);

  const RecommendationSignalKind(this.storageValue, {required this.baseWeight});

  final String storageValue;
  final double baseWeight;

  static RecommendationSignalKind fromStorage(Object? value) {
    for (final kind in values) {
      if (kind.storageValue == value) return kind;
    }
    throw FormatException('unknown recommendation signal kind: $value');
  }
}

/// Target granularity for explicit soft dislikes ("not interested").
enum SoftDislikeTargetKind {
  work('work'),
  tag('tag'),
  author('author');

  const SoftDislikeTargetKind(this.storageValue);

  final String storageValue;

  static SoftDislikeTargetKind fromStorage(Object? value) {
    for (final kind in values) {
      if (kind.storageValue == value) return kind;
    }
    throw FormatException('unknown soft dislike target kind: $value');
  }
}

/// Target granularity for profile suppressions removed on the management page.
enum ProfileSuppressionKind {
  tag('tag'),
  author('author');

  const ProfileSuppressionKind(this.storageValue);

  final String storageValue;

  static ProfileSuppressionKind fromStorage(Object? value) {
    for (final kind in values) {
      if (kind.storageValue == value) return kind;
    }
    throw FormatException('unknown profile suppression kind: $value');
  }
}

/// Origin of a candidate work inside the In-Network + Out-of-Network mixer
/// (`Thunder` following feed vs `Phoenix` recommended & related retrieval).
enum CandidateSource {
  inNetworkFollow,
  officialRecommended,
  relatedSeed;

  bool get isInNetwork => this == CandidateSource.inNetworkFollow;
}

/// One persisted positive signal row in `rec_signal_events`.
class RecommendationSignal {
  const RecommendationSignal({
    required this.accountId,
    required this.contentType,
    required this.workSubtype,
    required this.workId,
    required this.authorId,
    required this.authorName,
    required this.signalKind,
    required this.weight,
    required this.tags,
    required this.occurredAt,
  });

  final String accountId;
  final RecommendationContentType contentType;
  final WorkSubtype workSubtype;
  final int workId;

  /// `0` when reconstructed from a legacy history row without `author_id`.
  final int authorId;
  final String authorName;
  final RecommendationSignalKind signalKind;
  final double weight;
  final List<String> tags;
  final DateTime occurredAt;
}

/// One persisted soft-dislike entry in `rec_soft_dislikes`.
class SoftDislikeEntry {
  const SoftDislikeEntry({
    required this.contentType,
    required this.targetKind,
    required this.targetKey,
    required this.displayLabel,
    required this.penalty,
    required this.createdAt,
  });

  final RecommendationContentType contentType;
  final SoftDislikeTargetKind targetKind;
  final String targetKey;
  final String displayLabel;
  final double penalty;
  final DateTime createdAt;

  Map<String, Object> toBackupJson() => {
    'contentType': contentType.storageValue,
    'targetKind': targetKind.storageValue,
    'targetKey': targetKey,
    'displayLabel': displayLabel,
    'penalty': penalty,
    'createdAt': createdAt.toUtc().toIso8601String(),
  };
}

/// Exact transactional rollback token captured when recording a soft dislike so
/// Undo restores shared tag/author penalties without erasing earlier dislikes.
class SoftDislikeUndoToken {
  const SoftDislikeUndoToken({
    required this.accountId,
    required this.contentType,
    required this.touchedKeys,
    required this.previousRows,
  });

  final String accountId;
  final RecommendationContentType contentType;
  final List<(SoftDislikeTargetKind, String)> touchedKeys;
  final List<SoftDislikeEntry> previousRows;
}

/// One user-removed profile tag or author in `rec_profile_suppressions`.
class ProfileSuppression {
  const ProfileSuppression({
    required this.contentType,
    required this.targetKind,
    required this.targetKey,
    required this.displayLabel,
    required this.createdAt,
  });

  final RecommendationContentType contentType;
  final ProfileSuppressionKind targetKind;
  final String targetKey;
  final String displayLabel;
  final DateTime createdAt;

  Map<String, Object> toBackupJson() => {
    'contentType': contentType.storageValue,
    'targetKind': targetKind.storageValue,
    'targetKey': targetKey,
    'displayLabel': displayLabel,
    'createdAt': createdAt.toUtc().toIso8601String(),
  };
}

/// Learned tag preference surfaced to the scorer and profile management page.
class RankedTag {
  const RankedTag({
    required this.canonicalKey,
    required this.displayLabel,
    required this.weight,
  });

  final String canonicalKey;
  final String displayLabel;

  /// Normalized weight in `(0, 1]`.
  final double weight;
}

/// Learned author preference surfaced to the scorer and profile management page.
class RankedAuthor {
  const RankedAuthor({
    required this.authorId,
    required this.authorName,
    required this.weight,
  });

  final int authorId;
  final String authorName;

  /// Normalized weight in `(0, 1]`.
  final double weight;
}

/// Per-action normalized tag and author evidence learned from the user's
/// chronological action sequence for one prediction head (`dwell`, `bookmark`,
/// or `download`).
class ActionHeadEvidence {
  const ActionHeadEvidence({
    this.tagWeights = const {},
    this.authorWeights = const {},
  });

  static const empty = ActionHeadEvidence();

  final Map<String, double> tagWeights;
  final Map<int, double> authorWeights;
}

/// Multi-action probability predictions emitted by `ActionProbabilityModel`
/// (on-device equivalent of X's Phoenix multi-head scorer) before combining
/// linearly in `WeightedScorer`.
class ActionPredictions {
  const ActionPredictions({
    required this.pDwell,
    required this.pBookmark,
    required this.pDownload,
    required this.pNegative,
  });

  final double pDwell;
  final double pBookmark;
  final double pDownload;
  final double pNegative;
}

/// Persisted impression metadata used for seen decay and implicit negative
/// signal calibration (works shown repeatedly without engagement).
class ImpressionRecord {
  const ImpressionRecord({
    required this.workId,
    required this.showCount,
    this.authorId = 0,
    this.tags = const [],
  });

  final int workId;
  final int showCount;
  final int authorId;
  final List<String> tags;
}

/// High-scoring local work eligible to seed `/v2/illust/related`.
class SeedCandidate {
  const SeedCandidate({
    required this.workId,
    required this.subtype,
    required this.score,
    this.authorId = 0,
  });

  final int workId;
  final WorkSubtype subtype;
  final double score;
  final int authorId;
}

/// Synthesized local taste profile and per-action evidence hydrated from the
/// user's chronological action sequence.
class TasteProfile {
  const TasteProfile({
    this.positiveSignalCount = 0,
    this.topTags = const [],
    this.tagWeights = const {},
    this.topAuthors = const [],
    this.authorWeights = const {},
    this.dwellEvidence = ActionHeadEvidence.empty,
    this.bookmarkEvidence = ActionHeadEvidence.empty,
    this.downloadEvidence = ActionHeadEvidence.empty,
    this.dislikedWorkIds = const {},
    this.dislikedTagPenalties = const {},
    this.dislikedAuthorPenalties = const {},
    this.seedsBySubtype = const {},
    this.tagDocumentFrequency = const {},
    this.observedWorkCount = 0,
    this.aliasToCanonical = const {},
    this.positiveWorkIds = const {},
  });

  static const empty = TasteProfile();

  final int positiveSignalCount;
  final List<RankedTag> topTags;
  final Map<String, double> tagWeights;
  final List<RankedAuthor> topAuthors;
  final Map<int, double> authorWeights;
  final ActionHeadEvidence dwellEvidence;
  final ActionHeadEvidence bookmarkEvidence;
  final ActionHeadEvidence downloadEvidence;
  final Set<int> dislikedWorkIds;
  final Map<String, double> dislikedTagPenalties;
  final Map<int, double> dislikedAuthorPenalties;
  final Map<WorkSubtype, List<SeedCandidate>> seedsBySubtype;
  final Map<String, int> tagDocumentFrequency;
  final int observedWorkCount;

  /// Co-occurrence synonym fold map (e.g. `bluearchive` -> `ブルーアーカイブ`).
  final Map<String, String> aliasToCanonical;

  /// Distinct work IDs that produced positive signals (used to exclude engaged
  /// works from implicit negative skip signals).
  final Set<int> positiveWorkIds;

  bool get isWarm => positiveSignalCount >= 5;

  /// Resolves a normalized tag key through co-occurrence synonym aliases.
  String canonicalAlias(String normalizedKey) =>
      aliasToCanonical[normalizedKey] ?? normalizedKey;
}

/// Candidate work entering the local scorer.
class RecommendationCandidate {
  const RecommendationCandidate({
    required this.entity,
    required this.source,
    this.fromLocalCache = false,
    this.seedWorkId,
    this.relatedHitCount = 0,
    this.fetchRevision,
  });

  final IllustEntity entity;
  final CandidateSource source;
  final bool fromLocalCache;
  final int? seedWorkId;

  /// Number of distinct `/v2/illust/related` seeds that endorsed this work
  /// (item-to-item collaborative filtering co-occurrence signal).
  final int relatedHitCount;

  /// `IllustStore` revision captured before the live network fetch that
  /// returned [entity] (`STORE-05`); null for cached entries.
  final ({int bookmark, int follow})? fetchRevision;

  RecommendationCandidate copyWith({
    IllustEntity? entity,
    CandidateSource? source,
    bool? fromLocalCache,
    int? seedWorkId,
    int? relatedHitCount,
    ({int bookmark, int follow})? fetchRevision,
  }) => RecommendationCandidate(
    entity: entity ?? this.entity,
    source: source ?? this.source,
    fromLocalCache: fromLocalCache ?? this.fromLocalCache,
    seedWorkId: seedWorkId ?? this.seedWorkId,
    relatedHitCount: relatedHitCount ?? this.relatedHitCount,
    fetchRevision: fetchRevision ?? this.fetchRevision,
  );
}

/// Explainable reason tag attached to a ranked candidate.
enum RecommendationReasonKind {
  inNetworkFollow,
  matchedTags,
  likedAuthor,
  relatedSeed,
  explorePick,
  qualityFallback,
}

/// Candidate paired with its predicted action probabilities, weighted score,
/// and primary reason.
class ScoredCandidate {
  const ScoredCandidate({
    required this.candidate,
    required this.rawScore,
    required this.finalScore,
    required this.reason,
    this.predictions,
    this.matchedTags = const [],
  });

  final RecommendationCandidate candidate;
  final double rawScore;
  final double finalScore;
  final RecommendationReasonKind reason;
  final ActionPredictions? predictions;
  final List<String> matchedTags;
}

/// Account metadata row from `rec_account_meta`.
class RecommendationAccountMeta {
  const RecommendationAccountMeta({this.bookmarkWarmupAt, this.lastRebuiltAt});

  final DateTime? bookmarkWarmupAt;
  final DateTime? lastRebuiltAt;
}

/// Backup payload for the optional `recommendation` section of `BackupEnvelope`.
class RecommendationBackupData {
  const RecommendationBackupData({
    this.softDislikes = const [],
    this.suppressions = const [],
  });

  final List<SoftDislikeEntry> softDislikes;
  final List<ProfileSuppression> suppressions;

  bool get isEmpty => softDislikes.isEmpty && suppressions.isEmpty;

  Map<String, Object> toJson() => {
    'softDislikes': [for (final item in softDislikes) item.toBackupJson()],
    'suppressions': [for (final item in suppressions) item.toBackupJson()],
  };
}
