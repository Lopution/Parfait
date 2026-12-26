//! X-inspired candidate scoring pipeline:
//! `ActionProbabilityModel -> WeightedScorer -> OonScorer -> AuthorDiversityScorer`
//! plus Out-of-Network exploration slot interleaving.

use std::collections::{HashMap, HashSet};

use super::models::{
    ActionPredictions, CandidateSource, CandidateWork, ExplorationTilt, MuteFilter,
    NegativeSkipEvidence, RankResult, RecommendationReasonKind, ScoredCandidateRef, TasteProfile,
};
use super::probability::predict_action_probabilities_with_df;
use super::tags::{normalize_tag_key, TagFoldTable};

pub const W_DWELL: f64 = 1.0;
pub const W_BOOKMARK: f64 = 2.6;
pub const W_DOWNLOAD: f64 = 3.0;
pub const W_NEGATIVE: f64 = 4.5;

pub const AUTHOR_DIVERSITY_DECAY: f64 = 0.45;
pub const AUTHOR_DIVERSITY_FLOOR: f64 = 0.25;

/// Applies X's `OonScorer` multiplier symmetrically across positive and negative scores.
pub fn apply_oon_multiplier(score: f64, is_in_network: bool, tilt: ExplorationTilt) -> f64 {
    let mult = if is_in_network {
        tilt.in_network_multiplier()
    } else {
        tilt.oon_multiplier()
    };
    if mult == 1.0 {
        return score;
    }
    if score > 0.0 {
        score * mult
    } else {
        score / mult
    }
}

/// Applies X's `AuthorDiversityScorer` formula `((1 - floor) * decay^k + floor)`
/// for positive scores and symmetric subtractive attenuation for non-positive scores.
pub fn apply_author_diversity(score: f64, prior_count: usize) -> f64 {
    if prior_count == 0 {
        return score;
    }
    if score > 0.0 {
        let mult = (1.0 - AUTHOR_DIVERSITY_FLOOR) * AUTHOR_DIVERSITY_DECAY.powi(prior_count as i32)
            + AUTHOR_DIVERSITY_FLOOR;
        return score * mult;
    }
    score - 0.8 * prior_count as f64
}

struct ScoredWork {
    candidate_index: usize,
    work_id: i64,
    author_id: i64,
    source: CandidateSource,
    predictions: ActionPredictions,
    raw_score: f64,
    tag_evidence: f64,
    explore_prior: f64,
    is_recent_viewed_or_impressed: bool,
    is_top_profile_author: bool,
    is_penalized: bool,
    reason: RecommendationReasonKind,
    matched_tags: Vec<String>,
}

/// Ranks `candidates` and selects up to `page_size` items plus the remaining
/// scored candidate pool sorted by pre-diversity `raw_score`.
#[allow(clippy::too_many_arguments)]
pub fn rank_candidates(
    candidates: &[CandidateWork],
    profile: &TasteProfile,
    tilt: ExplorationTilt,
    now_micros: i64,
    page_size: usize,
    recent_viewed_ids: &HashSet<i64>,
    recent_impression_counts: &HashMap<i64, i64>,
    skip_evidence: &NegativeSkipEvidence,
    followed_author_ids: &HashSet<i64>,
    blur_mutes: Option<&MuteFilter>,
    tag_fold: Option<&TagFoldTable>,
) -> RankResult {
    if candidates.is_empty() || page_size == 0 {
        return RankResult {
            selected: Vec::new(),
            remaining: Vec::new(),
        };
    }

    // Combined corpus DF (profile history + current pool) without cloning
    // `profile.tag_document_frequency`.
    let corpus_size = profile.observed_work_count + candidates.len();
    let mut candidate_canonical_tags: Vec<Vec<String>> = Vec::with_capacity(candidates.len());

    for candidate in candidates {
        let mut tags: Vec<String> = Vec::with_capacity(candidate.tags.len());
        for raw_tag in &candidate.tags {
            let raw = raw_tag.trim();
            if raw.is_empty() {
                continue;
            }
            let folded = match tag_fold {
                Some(fold) => fold.fold_key(raw),
                None => normalize_tag_key(raw),
            };
            let key = profile.canonical_alias(&folded);
            if !tags.iter().any(|existing| existing == key) {
                tags.push(key.to_owned());
            }
        }
        candidate_canonical_tags.push(tags);
    }

    let mut pool_df: HashMap<&str, usize> = HashMap::new();
    for tags in &candidate_canonical_tags {
        for tag in tags {
            *pool_df.entry(tag.as_str()).or_insert(0) += 1;
        }
    }

    let mut scored: Vec<ScoredWork> = Vec::with_capacity(candidates.len());
    for (idx, candidate) in candidates.iter().enumerate() {
        if profile.disliked_work_ids.contains(&candidate.work_id) {
            continue;
        }
        let tags = &candidate_canonical_tags[idx];

        // Stage 1: Multi-head ActionProbabilityModel.
        let pred = predict_action_probabilities_with_df(
            candidate,
            tags,
            profile,
            skip_evidence,
            followed_author_ids,
            |key| {
                profile
                    .tag_document_frequency
                    .get(key)
                    .copied()
                    .unwrap_or(0)
                    + pool_df.get(key).copied().unwrap_or(0)
            },
            corpus_size,
            now_micros,
        );
        let p = pred.predictions;

        // Stage 2: WeightedScorer.
        let is_recent_viewed = recent_viewed_ids.contains(&candidate.work_id);
        let show_count = recent_impression_counts
            .get(&candidate.work_id)
            .copied()
            .unwrap_or(0);
        let seen_penalty = (if is_recent_viewed { 2.5 } else { 0.0 })
            + (if show_count > 0 {
                0.8 * show_count.min(3) as f64
            } else {
                0.0
            });
        let blur_muted = blur_mutes
            .is_some_and(|m| m.hits_work(candidate.work_id, candidate.author_id, &candidate.tags));
        let blur_mute_penalty = if blur_muted { 3.0 } else { 0.0 };

        let weighted_score =
            W_DWELL * p.p_dwell + W_BOOKMARK * p.p_bookmark + W_DOWNLOAD * p.p_download
                - W_NEGATIVE * p.p_negative
                - seen_penalty
                - blur_mute_penalty;

        // Stage 3: OonScorer.
        let oon_score =
            apply_oon_multiplier(weighted_score, candidate.source.is_in_network(), tilt);

        let reason = reason_for(candidate.source, pred.tag_evidence, pred.author_evidence);

        scored.push(ScoredWork {
            candidate_index: idx,
            work_id: candidate.work_id,
            author_id: candidate.author_id,
            source: candidate.source,
            predictions: p,
            raw_score: oon_score,
            tag_evidence: pred.tag_evidence,
            explore_prior: p.p_bookmark + 0.5 * p.p_dwell,
            is_recent_viewed_or_impressed: is_recent_viewed || show_count > 0,
            is_top_profile_author: profile.author_weights.contains_key(&candidate.author_id),
            is_penalized: blur_muted || p.p_negative >= 0.15,
            reason,
            matched_tags: pred.matched_tags,
        });
    }

    if scored.is_empty() {
        return RankResult {
            selected: Vec::new(),
            remaining: Vec::new(),
        };
    }

    let target_count = page_size.min(scored.len());
    let explore_count = if profile.is_warm() {
        ((target_count as f64 * tilt.explore_ratio()).round() as usize).clamp(0, target_count / 2)
    } else {
        0
    };

    let mut explore_indices: Vec<usize> = scored
        .iter()
        .enumerate()
        .filter_map(|(i, item)| {
            if item.source == CandidateSource::OfficialRecommended
                && !item.is_top_profile_author
                && item.tag_evidence < 0.25
                && !item.is_recent_viewed_or_impressed
                && !item.is_penalized
            {
                Some(i)
            } else {
                None
            }
        })
        .collect();
    explore_indices.sort_by(|&a, &b| scored[b].explore_prior.total_cmp(&scored[a].explore_prior));

    let mut explore_picked_work_ids = HashSet::new();
    let mut explore_authors = HashSet::new();
    let mut explore_picks = Vec::with_capacity(explore_count);
    for idx in explore_indices {
        if explore_picks.len() >= explore_count {
            break;
        }
        let item = &scored[idx];
        if !explore_authors.insert(item.author_id) {
            continue;
        }
        explore_picked_work_ids.insert(item.work_id);
        explore_picks.push(ScoredCandidateRef {
            candidate_index: item.candidate_index,
            raw_score: item.raw_score,
            final_score: item.explore_prior,
            reason: RecommendationReasonKind::ExplorePick,
            predictions: item.predictions,
            matched_tags: Vec::new(),
        });
    }

    // Stage 4: AuthorDiversityScorer + TopKSelector.
    let personalized_target = target_count - explore_picks.len();
    let mut available: Vec<ScoredWork> = scored
        .into_iter()
        .filter(|item| !explore_picked_work_ids.contains(&item.work_id))
        .collect();
    let mut author_counts: HashMap<i64, usize> = HashMap::new();
    let mut personalized_picks = Vec::with_capacity(personalized_target);

    while personalized_picks.len() < personalized_target && !available.is_empty() {
        let mut best_index = 0;
        let mut best_effective = f64::NEG_INFINITY;
        for (i, item) in available.iter().enumerate() {
            let k_author = author_counts.get(&item.author_id).copied().unwrap_or(0);
            let eff = apply_author_diversity(item.raw_score, k_author);
            if eff > best_effective
                || (eff == best_effective
                    && item.candidate_index < available[best_index].candidate_index)
            {
                best_effective = eff;
                best_index = i;
            }
        }
        let picked = available.swap_remove(best_index);
        *author_counts.entry(picked.author_id).or_insert(0) += 1;
        personalized_picks.push(ScoredCandidateRef {
            candidate_index: picked.candidate_index,
            raw_score: picked.raw_score,
            final_score: best_effective,
            reason: picked.reason,
            predictions: picked.predictions,
            matched_tags: picked.matched_tags,
        });
    }

    let selected = interleave(personalized_picks, explore_picks);

    available.sort_by(|a, b| {
        b.raw_score
            .total_cmp(&a.raw_score)
            .then_with(|| a.candidate_index.cmp(&b.candidate_index))
    });
    let remaining = available
        .into_iter()
        .map(|item| ScoredCandidateRef {
            candidate_index: item.candidate_index,
            raw_score: item.raw_score,
            final_score: item.raw_score,
            reason: item.reason,
            predictions: item.predictions,
            matched_tags: item.matched_tags,
        })
        .collect();

    RankResult {
        selected,
        remaining,
    }
}

fn reason_for(
    source: CandidateSource,
    tag_evidence: f64,
    author_evidence: f64,
) -> RecommendationReasonKind {
    if source.is_in_network() {
        return RecommendationReasonKind::InNetworkFollow;
    }
    if source == CandidateSource::RelatedSeed {
        return RecommendationReasonKind::RelatedSeed;
    }
    if author_evidence >= 0.45 && author_evidence >= tag_evidence {
        return RecommendationReasonKind::LikedAuthor;
    }
    if tag_evidence >= 0.25 {
        return RecommendationReasonKind::MatchedTags;
    }
    RecommendationReasonKind::QualityFallback
}

fn interleave(
    primary: Vec<ScoredCandidateRef>,
    explore: Vec<ScoredCandidateRef>,
) -> Vec<ScoredCandidateRef> {
    if explore.is_empty() {
        return primary;
    }
    if primary.is_empty() {
        return explore;
    }
    let total = primary.len() + explore.len();
    let stride = (total / explore.len()).max(2);
    let mut result = Vec::with_capacity(total);
    let mut p_iter = primary.into_iter().peekable();
    let mut e_iter = explore.into_iter().peekable();
    for slot in 0..total {
        let wants_explore =
            e_iter.peek().is_some() && ((slot + 1) % stride == 0 || p_iter.peek().is_none());
        if wants_explore {
            if let Some(e) = e_iter.next() {
                result.push(e);
            }
        } else if let Some(p) = p_iter.next() {
            result.push(p);
        }
    }
    result
}
