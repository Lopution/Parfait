//! Pure-Rust on-device personalized recommendation engine (`parfait-core::recommend`).
//!
//! Zero Flutter, FRB, SQLite, Tokio, Regex, or Chrono dependencies.

pub mod models;
pub mod probability;
pub mod profile;
pub mod scorer;
pub mod tags;

pub use models::{
    ActionHeadEvidence, ActionPredictions, CandidateSource, CandidateWork, ExplorationTilt,
    ImpressionRecord, MuteFilter, NegativeSkipEvidence, ProfileSuppression, ProfileSuppressionKind,
    RankResult, RankedAuthor, RankedTag, RecommendationContentType, RecommendationReasonKind,
    RecommendationSignal, RecommendationSignalKind, ScoredCandidateRef, SeedCandidate,
    SoftDislikeEntry, SoftDislikeTargetKind, TasteProfile, WorkSubtype,
};
pub use probability::{
    build_negative_skip_evidence, parse_iso8601_utc_micros, predict_action_probabilities,
    PredictionOutput,
};
pub use profile::{
    build_taste_profile, dwell_weight_for_duration_ms, recency_decay_micros,
    select_diverse_author_seeds, MAX_PROFILE_AUTHORS, MAX_PROFILE_TAGS, MAX_SEEDS_PER_SUBTYPE,
    MICROSECONDS_PER_DAY, SEED_HALF_LIFE_DAYS, SIGNAL_HALF_LIFE_DAYS, SOFT_DISLIKE_HALF_LIFE_DAYS,
    WORK_DISLIKE_TTL_DAYS,
};
pub use scorer::{
    apply_author_diversity, apply_oon_multiplier, rank_candidates, AUTHOR_DIVERSITY_DECAY,
    AUTHOR_DIVERSITY_FLOOR, W_BOOKMARK, W_DOWNLOAD, W_DWELL, W_NEGATIVE,
};
pub use tags::{
    build_tag_alias_map, encode_recommendation_tags, extract_rare_work_tags,
    infer_subtype_from_tags, is_generic_stop_tag, normalize_tag_key, split_recommendation_tags,
    tag_specificity_multiplier, TagFoldTable,
};
