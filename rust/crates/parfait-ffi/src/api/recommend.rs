//! FRB FFI surface for `parfait-core::recommend`.
//!
//! Exposes both synchronous helpers (`#[frb(sync)]`, used by pure Dart entry
//! points and `InlineDataWorker` tests) and blocking-pool async entry points
//! (`tokio::task::spawn_blocking`) so large profile/ranking batches stay off
//! the Flutter UI thread without spawning uninitialized Dart worker isolates.

use std::collections::{HashMap, HashSet};
use std::fmt;

use flutter_rust_bridge::frb;
use parfait_core::recommend::{
    apply_author_diversity, apply_oon_multiplier, build_negative_skip_evidence,
    build_tag_alias_map, build_taste_profile, dwell_weight_for_duration_ms, extract_rare_work_tags,
    is_generic_stop_tag, predict_action_probabilities, rank_candidates, recency_decay_micros,
    select_diverse_author_seeds, tag_specificity_multiplier, ActionHeadEvidence, ActionPredictions,
    CandidateSource, CandidateWork, ExplorationTilt, ImpressionRecord, MuteFilter,
    NegativeSkipEvidence, ProfileSuppression, ProfileSuppressionKind, RankResult, RankedAuthor,
    RankedTag, RecommendationContentType, RecommendationReasonKind, RecommendationSignal,
    RecommendationSignalKind, ScoredCandidateRef, SeedCandidate, SoftDislikeEntry,
    SoftDislikeTargetKind, TagFoldTable, TasteProfile, WorkSubtype,
};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecommendFfiError {
    pub message: String,
}

impl fmt::Display for RecommendFfiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for RecommendFfiError {}

fn join_error(op: &str, err: tokio::task::JoinError) -> RecommendFfiError {
    RecommendFfiError {
        message: format!("{op} worker failed: {err}"),
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RecContentTypeDto {
    Illust,
    Novel,
}

impl From<RecContentTypeDto> for RecommendationContentType {
    fn from(v: RecContentTypeDto) -> Self {
        match v {
            RecContentTypeDto::Illust => Self::Illust,
            RecContentTypeDto::Novel => Self::Novel,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RecWorkSubtypeDto {
    Illust,
    Manga,
    Unknown,
}

impl From<RecWorkSubtypeDto> for WorkSubtype {
    fn from(v: RecWorkSubtypeDto) -> Self {
        match v {
            RecWorkSubtypeDto::Illust => Self::Illust,
            RecWorkSubtypeDto::Manga => Self::Manga,
            RecWorkSubtypeDto::Unknown => Self::Unknown,
        }
    }
}

impl From<WorkSubtype> for RecWorkSubtypeDto {
    fn from(v: WorkSubtype) -> Self {
        match v {
            WorkSubtype::Illust => Self::Illust,
            WorkSubtype::Manga => Self::Manga,
            WorkSubtype::Unknown => Self::Unknown,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RecSignalKindDto {
    Dwell,
    Bookmark,
    WatchLater,
    Download,
    BookmarkWarmup,
}

impl From<RecSignalKindDto> for RecommendationSignalKind {
    fn from(v: RecSignalKindDto) -> Self {
        match v {
            RecSignalKindDto::Dwell => Self::Dwell,
            RecSignalKindDto::Bookmark => Self::Bookmark,
            RecSignalKindDto::WatchLater => Self::WatchLater,
            RecSignalKindDto::Download => Self::Download,
            RecSignalKindDto::BookmarkWarmup => Self::BookmarkWarmup,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RecSoftDislikeKindDto {
    Work,
    Tag,
    Author,
}

impl From<RecSoftDislikeKindDto> for SoftDislikeTargetKind {
    fn from(v: RecSoftDislikeKindDto) -> Self {
        match v {
            RecSoftDislikeKindDto::Work => Self::Work,
            RecSoftDislikeKindDto::Tag => Self::Tag,
            RecSoftDislikeKindDto::Author => Self::Author,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RecSuppressionKindDto {
    Tag,
    Author,
}

impl From<RecSuppressionKindDto> for ProfileSuppressionKind {
    fn from(v: RecSuppressionKindDto) -> Self {
        match v {
            RecSuppressionKindDto::Tag => Self::Tag,
            RecSuppressionKindDto::Author => Self::Author,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RecCandidateSourceDto {
    InNetworkFollow,
    OfficialRecommended,
    RelatedSeed,
}

impl From<RecCandidateSourceDto> for CandidateSource {
    fn from(v: RecCandidateSourceDto) -> Self {
        match v {
            RecCandidateSourceDto::InNetworkFollow => Self::InNetworkFollow,
            RecCandidateSourceDto::OfficialRecommended => Self::OfficialRecommended,
            RecCandidateSourceDto::RelatedSeed => Self::RelatedSeed,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RecExplorationTiltDto {
    Focused,
    Balanced,
    Explore,
}

impl From<RecExplorationTiltDto> for ExplorationTilt {
    fn from(v: RecExplorationTiltDto) -> Self {
        match v {
            RecExplorationTiltDto::Focused => Self::Focused,
            RecExplorationTiltDto::Balanced => Self::Balanced,
            RecExplorationTiltDto::Explore => Self::Explore,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RecReasonKindDto {
    InNetworkFollow,
    MatchedTags,
    LikedAuthor,
    RelatedSeed,
    ExplorePick,
    QualityFallback,
}

impl From<RecommendationReasonKind> for RecReasonKindDto {
    fn from(v: RecommendationReasonKind) -> Self {
        match v {
            RecommendationReasonKind::InNetworkFollow => Self::InNetworkFollow,
            RecommendationReasonKind::MatchedTags => Self::MatchedTags,
            RecommendationReasonKind::LikedAuthor => Self::LikedAuthor,
            RecommendationReasonKind::RelatedSeed => Self::RelatedSeed,
            RecommendationReasonKind::ExplorePick => Self::ExplorePick,
            RecommendationReasonKind::QualityFallback => Self::QualityFallback,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecTagFoldDto {
    pub translated_to_canonical: HashMap<String, String>,
    pub canonical_display: HashMap<String, String>,
}

impl From<RecTagFoldDto> for TagFoldTable {
    fn from(dto: RecTagFoldDto) -> Self {
        TagFoldTable::from_entries(
            dto.translated_to_canonical.into_iter().collect(),
            dto.canonical_display.into_iter().collect(),
        )
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecMuteFilterDto {
    pub tags: Vec<String>,
    pub user_ids: Vec<i64>,
    pub work_ids: Vec<i64>,
}

impl From<RecMuteFilterDto> for MuteFilter {
    fn from(dto: RecMuteFilterDto) -> Self {
        Self {
            tags: dto.tags.into_iter().collect(),
            user_ids: dto.user_ids.into_iter().collect(),
            work_ids: dto.work_ids.into_iter().collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecTagDisplayDto {
    pub canonical_key: String,
    pub display_label: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecSignalDto {
    pub account_id: String,
    pub content_type: RecContentTypeDto,
    pub work_subtype: RecWorkSubtypeDto,
    pub work_id: i64,
    pub author_id: i64,
    pub author_name: String,
    pub signal_kind: RecSignalKindDto,
    pub weight: f64,
    pub tags: Vec<String>,
    pub occurred_at_micros: i64,
}

impl From<RecSignalDto> for RecommendationSignal {
    fn from(dto: RecSignalDto) -> Self {
        Self {
            account_id: dto.account_id,
            content_type: dto.content_type.into(),
            work_subtype: dto.work_subtype.into(),
            work_id: dto.work_id,
            author_id: dto.author_id,
            author_name: dto.author_name,
            signal_kind: dto.signal_kind.into(),
            weight: dto.weight,
            tags: dto.tags,
            occurred_at_micros: dto.occurred_at_micros,
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecSoftDislikeDto {
    pub content_type: RecContentTypeDto,
    pub target_kind: RecSoftDislikeKindDto,
    pub target_key: String,
    pub display_label: String,
    pub penalty: f64,
    pub created_at_micros: i64,
}

impl From<RecSoftDislikeDto> for SoftDislikeEntry {
    fn from(dto: RecSoftDislikeDto) -> Self {
        Self {
            content_type: dto.content_type.into(),
            target_kind: dto.target_kind.into(),
            target_key: dto.target_key,
            display_label: dto.display_label,
            penalty: dto.penalty,
            created_at_micros: dto.created_at_micros,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecSuppressionDto {
    pub content_type: RecContentTypeDto,
    pub target_kind: RecSuppressionKindDto,
    pub target_key: String,
    pub display_label: String,
    pub created_at_micros: i64,
}

impl From<RecSuppressionDto> for ProfileSuppression {
    fn from(dto: RecSuppressionDto) -> Self {
        Self {
            content_type: dto.content_type.into(),
            target_kind: dto.target_kind.into(),
            target_key: dto.target_key,
            display_label: dto.display_label,
            created_at_micros: dto.created_at_micros,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecImpressionDto {
    pub work_id: i64,
    pub show_count: i64,
    pub author_id: i64,
    pub tags: Vec<String>,
}

impl From<RecImpressionDto> for ImpressionRecord {
    fn from(dto: RecImpressionDto) -> Self {
        Self {
            work_id: dto.work_id,
            show_count: dto.show_count,
            author_id: dto.author_id,
            tags: dto.tags,
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecRankedTagDto {
    pub canonical_key: String,
    pub display_label: String,
    pub weight: f64,
}

impl From<RankedTag> for RecRankedTagDto {
    fn from(v: RankedTag) -> Self {
        Self {
            canonical_key: v.canonical_key,
            display_label: v.display_label,
            weight: v.weight,
        }
    }
}

impl From<RecRankedTagDto> for RankedTag {
    fn from(v: RecRankedTagDto) -> Self {
        Self {
            canonical_key: v.canonical_key,
            display_label: v.display_label,
            weight: v.weight,
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecRankedAuthorDto {
    pub author_id: i64,
    pub author_name: String,
    pub weight: f64,
}

impl From<RankedAuthor> for RecRankedAuthorDto {
    fn from(v: RankedAuthor) -> Self {
        Self {
            author_id: v.author_id,
            author_name: v.author_name,
            weight: v.weight,
        }
    }
}

impl From<RecRankedAuthorDto> for RankedAuthor {
    fn from(v: RecRankedAuthorDto) -> Self {
        Self {
            author_id: v.author_id,
            author_name: v.author_name,
            weight: v.weight,
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecActionHeadEvidenceDto {
    pub tag_weights: HashMap<String, f64>,
    pub author_weights: HashMap<i64, f64>,
}

impl From<ActionHeadEvidence> for RecActionHeadEvidenceDto {
    fn from(v: ActionHeadEvidence) -> Self {
        Self {
            tag_weights: v.tag_weights,
            author_weights: v.author_weights,
        }
    }
}

impl From<RecActionHeadEvidenceDto> for ActionHeadEvidence {
    fn from(v: RecActionHeadEvidenceDto) -> Self {
        Self {
            tag_weights: v.tag_weights,
            author_weights: v.author_weights,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct RecActionPredictionsDto {
    pub p_dwell: f64,
    pub p_bookmark: f64,
    pub p_download: f64,
    pub p_negative: f64,
}

impl From<ActionPredictions> for RecActionPredictionsDto {
    fn from(v: ActionPredictions) -> Self {
        Self {
            p_dwell: v.p_dwell,
            p_bookmark: v.p_bookmark,
            p_download: v.p_download,
            p_negative: v.p_negative,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct RecSeedCandidateDto {
    pub work_id: i64,
    pub subtype: RecWorkSubtypeDto,
    pub score: f64,
    pub author_id: i64,
}

impl From<SeedCandidate> for RecSeedCandidateDto {
    fn from(v: SeedCandidate) -> Self {
        Self {
            work_id: v.work_id,
            subtype: v.subtype.into(),
            score: v.score,
            author_id: v.author_id,
        }
    }
}

impl From<RecSeedCandidateDto> for SeedCandidate {
    fn from(v: RecSeedCandidateDto) -> Self {
        Self {
            work_id: v.work_id,
            subtype: v.subtype.into(),
            score: v.score,
            author_id: v.author_id,
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecTasteProfileDto {
    pub positive_signal_count: i64,
    pub top_tags: Vec<RecRankedTagDto>,
    pub tag_weights: HashMap<String, f64>,
    pub top_authors: Vec<RecRankedAuthorDto>,
    pub author_weights: HashMap<i64, f64>,
    pub dwell_evidence: RecActionHeadEvidenceDto,
    pub bookmark_evidence: RecActionHeadEvidenceDto,
    pub download_evidence: RecActionHeadEvidenceDto,
    pub disliked_work_ids: Vec<i64>,
    pub disliked_tag_penalties: HashMap<String, f64>,
    pub disliked_author_penalties: HashMap<i64, f64>,
    pub illust_seeds: Vec<RecSeedCandidateDto>,
    pub manga_seeds: Vec<RecSeedCandidateDto>,
    pub tag_document_frequency: HashMap<String, i64>,
    pub observed_work_count: i64,
    pub alias_to_canonical: HashMap<String, String>,
    pub positive_work_ids: Vec<i64>,
}

impl From<TasteProfile> for RecTasteProfileDto {
    fn from(p: TasteProfile) -> Self {
        let mut disliked_work_ids: Vec<i64> = p.disliked_work_ids.into_iter().collect();
        disliked_work_ids.sort_unstable();
        let mut positive_work_ids: Vec<i64> = p.positive_work_ids.into_iter().collect();
        positive_work_ids.sort_unstable();
        Self {
            positive_signal_count: p.positive_signal_count as i64,
            top_tags: p.top_tags.into_iter().map(Into::into).collect(),
            tag_weights: p.tag_weights,
            top_authors: p.top_authors.into_iter().map(Into::into).collect(),
            author_weights: p.author_weights,
            dwell_evidence: p.dwell_evidence.into(),
            bookmark_evidence: p.bookmark_evidence.into(),
            download_evidence: p.download_evidence.into(),
            disliked_work_ids,
            disliked_tag_penalties: p.disliked_tag_penalties,
            disliked_author_penalties: p.disliked_author_penalties,
            illust_seeds: p.illust_seeds.into_iter().map(Into::into).collect(),
            manga_seeds: p.manga_seeds.into_iter().map(Into::into).collect(),
            tag_document_frequency: p
                .tag_document_frequency
                .into_iter()
                .map(|(k, v)| (k, v as i64))
                .collect(),
            observed_work_count: p.observed_work_count as i64,
            alias_to_canonical: p.alias_to_canonical,
            positive_work_ids,
        }
    }
}

impl From<RecTasteProfileDto> for TasteProfile {
    fn from(dto: RecTasteProfileDto) -> Self {
        Self {
            positive_signal_count: non_negative_usize(dto.positive_signal_count),
            top_tags: dto.top_tags.into_iter().map(Into::into).collect(),
            tag_weights: dto.tag_weights,
            top_authors: dto.top_authors.into_iter().map(Into::into).collect(),
            author_weights: dto.author_weights,
            dwell_evidence: dto.dwell_evidence.into(),
            bookmark_evidence: dto.bookmark_evidence.into(),
            download_evidence: dto.download_evidence.into(),
            disliked_work_ids: dto.disliked_work_ids.into_iter().collect(),
            disliked_tag_penalties: dto.disliked_tag_penalties,
            disliked_author_penalties: dto.disliked_author_penalties,
            illust_seeds: dto.illust_seeds.into_iter().map(Into::into).collect(),
            manga_seeds: dto.manga_seeds.into_iter().map(Into::into).collect(),
            tag_document_frequency: dto
                .tag_document_frequency
                .into_iter()
                .map(|(k, v)| (k, non_negative_usize(v)))
                .collect(),
            observed_work_count: non_negative_usize(dto.observed_work_count),
            alias_to_canonical: dto.alias_to_canonical,
            positive_work_ids: dto.positive_work_ids.into_iter().collect(),
        }
    }
}

#[inline]
fn non_negative_usize(v: i64) -> usize {
    usize::try_from(v.max(0)).unwrap_or(usize::MAX)
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecNegativeSkipEvidenceDto {
    pub tag_skip_rates: HashMap<String, f64>,
    pub author_skip_rates: HashMap<i64, f64>,
}

impl From<NegativeSkipEvidence> for RecNegativeSkipEvidenceDto {
    fn from(v: NegativeSkipEvidence) -> Self {
        Self {
            tag_skip_rates: v.tag_skip_rates,
            author_skip_rates: v.author_skip_rates,
        }
    }
}

impl From<RecNegativeSkipEvidenceDto> for NegativeSkipEvidence {
    fn from(v: RecNegativeSkipEvidenceDto) -> Self {
        Self {
            tag_skip_rates: v.tag_skip_rates,
            author_skip_rates: v.author_skip_rates,
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecCandidateWorkDto {
    pub work_id: i64,
    pub author_id: i64,
    pub author_is_followed: bool,
    pub tags: Vec<String>,
    pub total_bookmarks: i64,
    pub total_view: i64,
    pub create_date: Option<String>,
    pub source: RecCandidateSourceDto,
    pub related_hit_count: i64,
}

impl From<RecCandidateWorkDto> for CandidateWork {
    fn from(dto: RecCandidateWorkDto) -> Self {
        Self {
            work_id: dto.work_id,
            author_id: dto.author_id,
            author_is_followed: dto.author_is_followed,
            tags: dto.tags,
            total_bookmarks: dto.total_bookmarks,
            total_view: dto.total_view,
            create_date: dto.create_date,
            source: dto.source.into(),
            related_hit_count: dto.related_hit_count,
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecBuildProfileInputDto {
    pub signals: Vec<RecSignalDto>,
    pub soft_dislikes: Vec<RecSoftDislikeDto>,
    pub suppressions: Vec<RecSuppressionDto>,
    pub now_micros: i64,
    pub tag_fold: Option<RecTagFoldDto>,
    pub mutes: Option<RecMuteFilterDto>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecBuildProfileAndSkipInputDto {
    pub signals: Vec<RecSignalDto>,
    pub soft_dislikes: Vec<RecSoftDislikeDto>,
    pub suppressions: Vec<RecSuppressionDto>,
    pub impressions: Vec<RecImpressionDto>,
    pub recent_viewed_ids: Vec<i64>,
    pub now_micros: i64,
    pub tag_fold: Option<RecTagFoldDto>,
    pub mutes: Option<RecMuteFilterDto>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecProfileAndSkipOutputDto {
    pub profile: RecTasteProfileDto,
    pub skip_evidence: RecNegativeSkipEvidenceDto,
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecBuildSkipInputDto {
    pub impressions: Vec<RecImpressionDto>,
    pub engaged_work_ids: Vec<i64>,
    pub profile: RecTasteProfileDto,
    pub tag_fold: Option<RecTagFoldDto>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecPredictInputDto {
    pub candidate: RecCandidateWorkDto,
    pub canonical_tags: Vec<String>,
    pub profile: RecTasteProfileDto,
    pub skip_evidence: RecNegativeSkipEvidenceDto,
    pub followed_author_ids: Vec<i64>,
    pub df_map: HashMap<String, i64>,
    pub corpus_size: i64,
    pub now_micros: i64,
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecPredictOutputDto {
    pub predictions: RecActionPredictionsDto,
    pub matched_tags: Vec<String>,
    pub tag_evidence: f64,
    pub author_evidence: f64,
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecRankInputDto {
    pub candidates: Vec<RecCandidateWorkDto>,
    pub profile: RecTasteProfileDto,
    pub tilt: RecExplorationTiltDto,
    pub now_micros: i64,
    pub page_size: i64,
    pub recent_viewed_ids: Vec<i64>,
    pub recent_impression_counts: HashMap<i64, i64>,
    pub skip_evidence: RecNegativeSkipEvidenceDto,
    pub followed_author_ids: Vec<i64>,
    pub blur_mutes: Option<RecMuteFilterDto>,
    pub tag_fold: Option<RecTagFoldDto>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecScoredCandidateRefDto {
    pub candidate_index: i64,
    pub raw_score: f64,
    pub final_score: f64,
    pub reason: RecReasonKindDto,
    pub predictions: RecActionPredictionsDto,
    pub matched_tags: Vec<String>,
}

impl From<ScoredCandidateRef> for RecScoredCandidateRefDto {
    fn from(v: ScoredCandidateRef) -> Self {
        Self {
            candidate_index: v.candidate_index as i64,
            raw_score: v.raw_score,
            final_score: v.final_score,
            reason: v.reason.into(),
            predictions: v.predictions.into(),
            matched_tags: v.matched_tags,
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecRankOutputDto {
    pub selected: Vec<RecScoredCandidateRefDto>,
    pub remaining: Vec<RecScoredCandidateRefDto>,
}

impl From<RankResult> for RecRankOutputDto {
    fn from(r: RankResult) -> Self {
        Self {
            selected: r.selected.into_iter().map(Into::into).collect(),
            remaining: r.remaining.into_iter().map(Into::into).collect(),
        }
    }
}

#[frb(sync)]
pub fn recommend_dwell_weight_for_duration_ms(duration_ms: i64) -> f64 {
    dwell_weight_for_duration_ms(duration_ms)
}

#[frb(sync)]
pub fn recommend_recency_decay_micros(age_micros: i64, half_life_days: f64) -> f64 {
    recency_decay_micros(age_micros, half_life_days)
}

#[frb(sync)]
pub fn recommend_is_generic_stop_tag(normalized_key: String) -> bool {
    is_generic_stop_tag(&normalized_key)
}

#[frb(sync)]
pub fn recommend_tag_specificity_multiplier(
    normalized_key: String,
    df: i64,
    corpus_size: i64,
) -> f64 {
    tag_specificity_multiplier(
        &normalized_key,
        non_negative_usize(df),
        non_negative_usize(corpus_size),
    )
}

#[frb(sync)]
pub fn recommend_extract_rare_work_tags(
    raw_tags: Vec<String>,
    tag_fold: Option<RecTagFoldDto>,
    max_count: i64,
) -> Vec<RecTagDisplayDto> {
    let fold = tag_fold.map(TagFoldTable::from);
    extract_rare_work_tags(&raw_tags, fold.as_ref(), non_negative_usize(max_count))
        .into_iter()
        .map(|(canonical_key, display_label)| RecTagDisplayDto {
            canonical_key,
            display_label,
        })
        .collect()
}

#[frb(sync)]
pub fn recommend_build_tag_alias_map(
    work_tags: HashMap<i64, Vec<String>>,
    df_map: HashMap<String, i64>,
    raw_tag_scores: HashMap<String, f64>,
) -> HashMap<String, String> {
    let work_tag_sets: HashMap<i64, HashSet<String>> = work_tags
        .into_iter()
        .map(|(k, v)| (k, v.into_iter().collect()))
        .collect();
    let df_usize: HashMap<String, usize> = df_map
        .into_iter()
        .map(|(k, v)| (k, non_negative_usize(v)))
        .collect();
    build_tag_alias_map(&work_tag_sets, &df_usize, &raw_tag_scores)
}

#[frb(sync)]
pub fn recommend_select_diverse_author_seeds(
    seeds: Vec<RecSeedCandidateDto>,
    max_seeds: i64,
) -> Vec<RecSeedCandidateDto> {
    let core_seeds: Vec<SeedCandidate> = seeds.into_iter().map(Into::into).collect();
    select_diverse_author_seeds(&core_seeds, non_negative_usize(max_seeds))
        .into_iter()
        .map(Into::into)
        .collect()
}

#[frb(sync)]
pub fn recommend_build_taste_profile(input: RecBuildProfileInputDto) -> RecTasteProfileDto {
    let signals: Vec<RecommendationSignal> = input.signals.into_iter().map(Into::into).collect();
    let dislikes: Vec<SoftDislikeEntry> = input.soft_dislikes.into_iter().map(Into::into).collect();
    let suppressions: Vec<ProfileSuppression> =
        input.suppressions.into_iter().map(Into::into).collect();
    let fold = input.tag_fold.map(TagFoldTable::from);
    let mutes = input.mutes.map(MuteFilter::from);
    build_taste_profile(
        &signals,
        &dislikes,
        &suppressions,
        input.now_micros,
        fold.as_ref(),
        mutes.as_ref(),
    )
    .into()
}

pub async fn recommend_build_taste_profile_async(
    input: RecBuildProfileInputDto,
) -> Result<RecTasteProfileDto, RecommendFfiError> {
    tokio::task::spawn_blocking(move || recommend_build_taste_profile(input))
        .await
        .map_err(|err| join_error("recommend_build_taste_profile_async", err))
}

#[frb(sync)]
pub fn recommend_build_profile_and_skip(
    input: RecBuildProfileAndSkipInputDto,
) -> RecProfileAndSkipOutputDto {
    let signals: Vec<RecommendationSignal> = input.signals.into_iter().map(Into::into).collect();
    let dislikes: Vec<SoftDislikeEntry> = input.soft_dislikes.into_iter().map(Into::into).collect();
    let suppressions: Vec<ProfileSuppression> =
        input.suppressions.into_iter().map(Into::into).collect();
    let impressions: Vec<ImpressionRecord> =
        input.impressions.into_iter().map(Into::into).collect();
    let fold = input.tag_fold.map(TagFoldTable::from);
    let mutes = input.mutes.map(MuteFilter::from);

    let profile = build_taste_profile(
        &signals,
        &dislikes,
        &suppressions,
        input.now_micros,
        fold.as_ref(),
        mutes.as_ref(),
    );
    let mut engaged: HashSet<i64> = profile.positive_work_ids.clone();
    engaged.extend(input.recent_viewed_ids);
    let skip = build_negative_skip_evidence(&impressions, &engaged, &profile, fold.as_ref());

    RecProfileAndSkipOutputDto {
        profile: profile.into(),
        skip_evidence: skip.into(),
    }
}

pub async fn recommend_build_profile_and_skip_async(
    input: RecBuildProfileAndSkipInputDto,
) -> Result<RecProfileAndSkipOutputDto, RecommendFfiError> {
    tokio::task::spawn_blocking(move || recommend_build_profile_and_skip(input))
        .await
        .map_err(|err| join_error("recommend_build_profile_and_skip_async", err))
}

#[frb(sync)]
pub fn recommend_build_skip_evidence(input: RecBuildSkipInputDto) -> RecNegativeSkipEvidenceDto {
    let impressions: Vec<ImpressionRecord> =
        input.impressions.into_iter().map(Into::into).collect();
    let engaged: HashSet<i64> = input.engaged_work_ids.into_iter().collect();
    let profile: TasteProfile = input.profile.into();
    let fold = input.tag_fold.map(TagFoldTable::from);
    build_negative_skip_evidence(&impressions, &engaged, &profile, fold.as_ref()).into()
}

pub async fn recommend_build_skip_evidence_async(
    input: RecBuildSkipInputDto,
) -> Result<RecNegativeSkipEvidenceDto, RecommendFfiError> {
    tokio::task::spawn_blocking(move || recommend_build_skip_evidence(input))
        .await
        .map_err(|err| join_error("recommend_build_skip_evidence_async", err))
}

#[frb(sync)]
pub fn recommend_predict_action_probabilities(input: RecPredictInputDto) -> RecPredictOutputDto {
    let candidate: CandidateWork = input.candidate.into();
    let profile: TasteProfile = input.profile.into();
    let skip: NegativeSkipEvidence = input.skip_evidence.into();
    let followed: HashSet<i64> = input.followed_author_ids.into_iter().collect();
    let df_map: HashMap<String, usize> = input
        .df_map
        .into_iter()
        .map(|(k, v)| (k, non_negative_usize(v)))
        .collect();
    let out = predict_action_probabilities(
        &candidate,
        &input.canonical_tags,
        &profile,
        &skip,
        &followed,
        &df_map,
        non_negative_usize(input.corpus_size),
        input.now_micros,
    );
    RecPredictOutputDto {
        predictions: out.predictions.into(),
        matched_tags: out.matched_tags,
        tag_evidence: out.tag_evidence,
        author_evidence: out.author_evidence,
    }
}

#[frb(sync)]
pub fn recommend_apply_oon_multiplier(
    score: f64,
    is_in_network: bool,
    tilt: RecExplorationTiltDto,
) -> f64 {
    apply_oon_multiplier(score, is_in_network, tilt.into())
}

#[frb(sync)]
pub fn recommend_apply_author_diversity(score: f64, prior_count: i64) -> f64 {
    apply_author_diversity(score, non_negative_usize(prior_count))
}

#[frb(sync)]
pub fn recommend_rank_candidates(input: RecRankInputDto) -> RecRankOutputDto {
    let candidates: Vec<CandidateWork> = input.candidates.into_iter().map(Into::into).collect();
    let profile: TasteProfile = input.profile.into();
    let recent_viewed: HashSet<i64> = input.recent_viewed_ids.into_iter().collect();
    let skip: NegativeSkipEvidence = input.skip_evidence.into();
    let followed: HashSet<i64> = input.followed_author_ids.into_iter().collect();
    let blur_mutes = input.blur_mutes.map(MuteFilter::from);
    let fold = input.tag_fold.map(TagFoldTable::from);
    rank_candidates(
        &candidates,
        &profile,
        input.tilt.into(),
        input.now_micros,
        non_negative_usize(input.page_size),
        &recent_viewed,
        &input.recent_impression_counts,
        &skip,
        &followed,
        blur_mutes.as_ref(),
        fold.as_ref(),
    )
    .into()
}

pub async fn recommend_rank_candidates_async(
    input: RecRankInputDto,
) -> Result<RecRankOutputDto, RecommendFfiError> {
    tokio::task::spawn_blocking(move || recommend_rank_candidates(input))
        .await
        .map_err(|err| join_error("recommend_rank_candidates_async", err))
}
