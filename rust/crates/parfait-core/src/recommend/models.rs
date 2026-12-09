//! Domain models for Parfait's on-device personalized recommendation engine.

use std::collections::{HashMap, HashSet};

/// Content domain discriminator persisted in `recommendation.db`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum RecommendationContentType {
    Illust,
    Novel,
}

impl RecommendationContentType {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Illust => "illust",
            Self::Novel => "novel",
        }
    }

    pub fn from_storage(raw: &str) -> Option<Self> {
        match raw {
            "illust" => Some(Self::Illust),
            "novel" => Some(Self::Novel),
            _ => None,
        }
    }
}

/// Distinguishes illust/ugoira vs manga works for seed selection.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum WorkSubtype {
    Illust,
    Manga,
    Unknown,
}

impl WorkSubtype {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Illust => "illust",
            Self::Manga => "manga",
            Self::Unknown => "unknown",
        }
    }

    pub fn from_storage(raw: &str) -> Self {
        match raw {
            "illust" => Self::Illust,
            "manga" => Self::Manga,
            _ => Self::Unknown,
        }
    }
}

/// Positive user interaction kinds recorded in `rec_signal_events`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum RecommendationSignalKind {
    Dwell,
    Bookmark,
    WatchLater,
    Download,
    BookmarkWarmup,
}

impl RecommendationSignalKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Dwell => "dwell",
            Self::Bookmark => "bookmark",
            Self::WatchLater => "watch_later",
            Self::Download => "download",
            Self::BookmarkWarmup => "bookmark_warmup",
        }
    }

    pub fn base_weight(self) -> f64 {
        match self {
            Self::Dwell => 1.0,
            Self::Bookmark => 3.0,
            Self::WatchLater => 2.0,
            Self::Download => 2.5,
            Self::BookmarkWarmup => 2.2,
        }
    }

    pub fn from_storage(raw: &str) -> Option<Self> {
        match raw {
            "dwell" => Some(Self::Dwell),
            "bookmark" => Some(Self::Bookmark),
            "watch_later" => Some(Self::WatchLater),
            "download" => Some(Self::Download),
            "bookmark_warmup" => Some(Self::BookmarkWarmup),
            _ => None,
        }
    }
}

/// Target granularity for explicit soft dislikes ("not interested").
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SoftDislikeTargetKind {
    Work,
    Tag,
    Author,
}

impl SoftDislikeTargetKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Work => "work",
            Self::Tag => "tag",
            Self::Author => "author",
        }
    }

    pub fn from_storage(raw: &str) -> Option<Self> {
        match raw {
            "work" => Some(Self::Work),
            "tag" => Some(Self::Tag),
            "author" => Some(Self::Author),
            _ => None,
        }
    }
}

/// Target granularity for user-removed profile suppressions.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ProfileSuppressionKind {
    Tag,
    Author,
}

impl ProfileSuppressionKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Tag => "tag",
            Self::Author => "author",
        }
    }

    pub fn from_storage(raw: &str) -> Option<Self> {
        match raw {
            "tag" => Some(Self::Tag),
            "author" => Some(Self::Author),
            _ => None,
        }
    }
}

/// Origin of a candidate work inside the In-Network + Out-of-Network mixer.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum CandidateSource {
    InNetworkFollow,
    OfficialRecommended,
    RelatedSeed,
}

impl CandidateSource {
    pub fn is_in_network(self) -> bool {
        matches!(self, Self::InNetworkFollow)
    }
}

/// Balances In-Network / close taste against Out-of-Network discovery (`OonScorer`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ExplorationTilt {
    Focused,
    Balanced,
    Explore,
}

impl ExplorationTilt {
    pub fn related_share(self) -> f64 {
        match self {
            Self::Focused => 0.50,
            Self::Balanced => 0.35,
            Self::Explore => 0.15,
        }
    }

    pub fn explore_ratio(self) -> f64 {
        match self {
            Self::Focused => 0.10,
            Self::Balanced => 0.20,
            Self::Explore => 0.35,
        }
    }

    pub fn in_network_multiplier(self) -> f64 {
        match self {
            Self::Focused => 1.15,
            Self::Balanced => 1.00,
            Self::Explore => 0.82,
        }
    }

    pub fn oon_multiplier(self) -> f64 {
        match self {
            Self::Focused => 0.88,
            Self::Balanced => 1.00,
            Self::Explore => 1.18,
        }
    }
}

/// One persisted positive signal row in `rec_signal_events`.
#[derive(Debug, Clone, PartialEq)]
pub struct RecommendationSignal {
    pub account_id: String,
    pub content_type: RecommendationContentType,
    pub work_subtype: WorkSubtype,
    pub work_id: i64,
    pub author_id: i64,
    pub author_name: String,
    pub signal_kind: RecommendationSignalKind,
    pub weight: f64,
    pub tags: Vec<String>,
    /// UTC epoch microseconds.
    pub occurred_at_micros: i64,
}

/// One persisted soft-dislike entry in `rec_soft_dislikes`.
#[derive(Debug, Clone, PartialEq)]
pub struct SoftDislikeEntry {
    pub content_type: RecommendationContentType,
    pub target_kind: SoftDislikeTargetKind,
    pub target_key: String,
    pub display_label: String,
    pub penalty: f64,
    /// UTC epoch microseconds.
    pub created_at_micros: i64,
}

/// One user-removed profile tag or author in `rec_profile_suppressions`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProfileSuppression {
    pub content_type: RecommendationContentType,
    pub target_kind: ProfileSuppressionKind,
    pub target_key: String,
    pub display_label: String,
    /// UTC epoch microseconds.
    pub created_at_micros: i64,
}

/// Persisted impression metadata used for seen decay and implicit skip rates.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ImpressionRecord {
    pub work_id: i64,
    pub show_count: i64,
    pub author_id: i64,
    pub tags: Vec<String>,
}

/// Learned tag preference surfaced to the scorer and profile management page.
#[derive(Debug, Clone, PartialEq)]
pub struct RankedTag {
    pub canonical_key: String,
    pub display_label: String,
    pub weight: f64,
}

/// Learned author preference surfaced to the scorer and profile management page.
#[derive(Debug, Clone, PartialEq)]
pub struct RankedAuthor {
    pub author_id: i64,
    pub author_name: String,
    pub weight: f64,
}

/// Per-action normalized tag and author evidence learned from user history.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct ActionHeadEvidence {
    pub tag_weights: HashMap<String, f64>,
    pub author_weights: HashMap<i64, f64>,
}

/// Multi-action probability predictions emitted by `ActionProbabilityModel`.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ActionPredictions {
    pub p_dwell: f64,
    pub p_bookmark: f64,
    pub p_download: f64,
    pub p_negative: f64,
}

/// High-scoring local work eligible to seed `/v2/illust/related`.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct SeedCandidate {
    pub work_id: i64,
    pub subtype: WorkSubtype,
    pub score: f64,
    pub author_id: i64,
}

/// Synthesized local taste profile and per-action evidence.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct TasteProfile {
    pub positive_signal_count: usize,
    pub top_tags: Vec<RankedTag>,
    pub tag_weights: HashMap<String, f64>,
    pub top_authors: Vec<RankedAuthor>,
    pub author_weights: HashMap<i64, f64>,
    pub dwell_evidence: ActionHeadEvidence,
    pub bookmark_evidence: ActionHeadEvidence,
    pub download_evidence: ActionHeadEvidence,
    pub disliked_work_ids: HashSet<i64>,
    pub disliked_tag_penalties: HashMap<String, f64>,
    pub disliked_author_penalties: HashMap<i64, f64>,
    pub illust_seeds: Vec<SeedCandidate>,
    pub manga_seeds: Vec<SeedCandidate>,
    pub tag_document_frequency: HashMap<String, usize>,
    pub observed_work_count: usize,
    pub alias_to_canonical: HashMap<String, String>,
    pub positive_work_ids: HashSet<i64>,
}

impl TasteProfile {
    pub fn is_warm(&self) -> bool {
        self.positive_signal_count >= 5
    }

    pub fn canonical_alias<'a>(&'a self, normalized_key: &'a str) -> &'a str {
        self.alias_to_canonical
            .get(normalized_key)
            .map(String::as_str)
            .unwrap_or(normalized_key)
    }
}

/// Implicit negative evidence aggregated from shown-and-ignored impressions.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct NegativeSkipEvidence {
    pub tag_skip_rates: HashMap<String, f64>,
    pub author_skip_rates: HashMap<i64, f64>,
}

/// Minimal mute filter matching Dart's `MuteFilterSnapshot`.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct MuteFilter {
    pub tags: HashSet<String>,
    pub user_ids: HashSet<i64>,
    pub work_ids: HashSet<i64>,
}

impl MuteFilter {
    pub fn is_tag_muted(&self, tag: &str) -> bool {
        self.tags.contains(tag)
    }

    pub fn is_user_muted(&self, user_id: i64) -> bool {
        self.user_ids.contains(&user_id)
    }

    pub fn is_work_muted(&self, work_id: i64) -> bool {
        self.work_ids.contains(&work_id)
    }

    pub fn hits_work(&self, work_id: i64, author_id: i64, raw_tags: &[String]) -> bool {
        self.is_work_muted(work_id)
            || self.is_user_muted(author_id)
            || raw_tags.iter().any(|tag| self.is_tag_muted(tag))
    }
}

/// Minimal candidate work projection needed for probability prediction & ranking.
#[derive(Debug, Clone, PartialEq)]
pub struct CandidateWork {
    pub work_id: i64,
    pub author_id: i64,
    pub author_is_followed: bool,
    pub tags: Vec<String>,
    pub total_bookmarks: i64,
    pub total_view: i64,
    pub create_date: Option<String>,
    pub source: CandidateSource,
    pub related_hit_count: i64,
}

/// Explainable reason tag attached to a ranked candidate.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum RecommendationReasonKind {
    InNetworkFollow,
    MatchedTags,
    LikedAuthor,
    RelatedSeed,
    ExplorePick,
    QualityFallback,
}

/// Ranked candidate entry referencing the original input pool index.
#[derive(Debug, Clone, PartialEq)]
pub struct ScoredCandidateRef {
    pub candidate_index: usize,
    pub raw_score: f64,
    pub final_score: f64,
    pub reason: RecommendationReasonKind,
    pub predictions: ActionPredictions,
    pub matched_tags: Vec<String>,
}

/// Ranked page + remaining scored candidate pool.
#[derive(Debug, Clone, PartialEq)]
pub struct RankResult {
    pub selected: Vec<ScoredCandidateRef>,
    pub remaining: Vec<ScoredCandidateRef>,
}
