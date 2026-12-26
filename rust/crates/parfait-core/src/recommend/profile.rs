//! Taste profile synthesis: time decay, per-action prediction heads,
//! synonym alias folding, and diverse-author subtype seed selection.

use std::collections::{HashMap, HashSet};

use super::models::{
    ActionHeadEvidence, MuteFilter, ProfileSuppression, ProfileSuppressionKind, RankedAuthor,
    RankedTag, RecommendationSignal, RecommendationSignalKind, SeedCandidate, SoftDislikeEntry,
    SoftDislikeTargetKind, TasteProfile, WorkSubtype,
};
use super::tags::{
    build_tag_alias_map_indexed, is_generic_stop_tag, normalize_tag_key,
    tag_specificity_multiplier, TagFoldTable,
};

pub const SIGNAL_HALF_LIFE_DAYS: f64 = 21.0;
pub const SEED_HALF_LIFE_DAYS: f64 = 14.0;
pub const SOFT_DISLIKE_HALF_LIFE_DAYS: f64 = 30.0;
pub const WORK_DISLIKE_TTL_DAYS: i64 = 90;
pub const MAX_PROFILE_TAGS: usize = 80;
pub const MAX_PROFILE_AUTHORS: usize = 60;
pub const MAX_SEEDS_PER_SUBTYPE: usize = 20;
pub const MICROSECONDS_PER_DAY: i64 = 86_400_000_000;

/// Base signal weight for a foreground dwell duration in milliseconds.
/// Visits under 2 s return `0.0`.
pub fn dwell_weight_for_duration_ms(duration_ms: i64) -> f64 {
    let seconds = duration_ms as f64 / 1000.0;
    if seconds < 2.0 {
        return 0.0;
    }
    if seconds < 8.0 {
        return 0.4;
    }
    if seconds < 25.0 {
        return 1.0;
    }
    (1.0 + 0.5 * (seconds / 25.0 + 1.0).ln()).min(1.8)
}

/// Exponential half-life time decay clamped for non-negative elapsed microseconds.
pub fn recency_decay_micros(age_micros: i64, half_life_days: f64) -> f64 {
    let days = (age_micros as f64 / MICROSECONDS_PER_DAY as f64).max(0.0);
    2.0_f64.powf(-days / half_life_days)
}

/// Orders `seeds` by decayed score while spreading picks across distinct authors.
pub fn select_diverse_author_seeds(
    seeds: &[SeedCandidate],
    max_seeds: usize,
) -> Vec<SeedCandidate> {
    if max_seeds == 0 {
        return Vec::new();
    }
    if seeds.len() <= 1 {
        return seeds.iter().copied().take(max_seeds).collect();
    }
    let mut sorted: Vec<SeedCandidate> = seeds.to_vec();
    sorted.sort_by(|a, b| {
        b.score
            .total_cmp(&a.score)
            .then_with(|| a.work_id.cmp(&b.work_id))
    });

    let mut selected = Vec::with_capacity(max_seeds.min(sorted.len()));
    let mut seen_authors = HashSet::new();
    let mut deferred = Vec::new();

    for seed in sorted {
        if selected.len() >= max_seeds {
            break;
        }
        if seed.author_id > 0 && !seen_authors.insert(seed.author_id) {
            deferred.push(seed);
            continue;
        }
        selected.push(seed);
    }
    for seed in deferred {
        if selected.len() >= max_seeds {
            break;
        }
        selected.push(seed);
    }
    selected
}

/// Synthesizes a `TasteProfile` from persisted signals, soft dislikes, and
/// explicit user suppressions.
pub fn build_taste_profile(
    signals: &[RecommendationSignal],
    soft_dislikes: &[SoftDislikeEntry],
    suppressions: &[ProfileSuppression],
    now_micros: i64,
    tag_fold: Option<&TagFoldTable>,
    mutes: Option<&MuteFilter>,
) -> TasteProfile {
    let mut suppressed_tags = HashSet::new();
    let mut suppressed_authors = HashSet::new();
    for item in suppressions {
        match item.target_kind {
            ProfileSuppressionKind::Tag => {
                let key = match tag_fold {
                    Some(fold) => fold.fold_key(&item.target_key),
                    None => normalize_tag_key(&item.target_key),
                };
                if !suppressed_tags.contains(key.as_ref()) {
                    suppressed_tags.insert(key.into_owned());
                }
            }
            ProfileSuppressionKind::Author => {
                if let Ok(id) = item.target_key.parse::<i64>() {
                    if id > 0 {
                        suppressed_authors.insert(id);
                    }
                }
            }
        }
    }

    // Parse active soft dislikes.
    let mut disliked_work_ids = HashSet::new();
    let mut disliked_tag_penalties: HashMap<String, f64> = HashMap::new();
    let mut disliked_author_penalties: HashMap<i64, f64> = HashMap::new();
    for item in soft_dislikes {
        let age_micros = now_micros.saturating_sub(item.created_at_micros);
        match item.target_kind {
            SoftDislikeTargetKind::Work => {
                // Match Dart Duration.inDays (truncating integer division).
                if age_micros / MICROSECONDS_PER_DAY <= WORK_DISLIKE_TTL_DAYS {
                    if let Ok(id) = item.target_key.parse::<i64>() {
                        if id > 0 {
                            disliked_work_ids.insert(id);
                        }
                    }
                }
            }
            SoftDislikeTargetKind::Tag => {
                let key = match tag_fold {
                    Some(fold) => fold.fold_key(&item.target_key),
                    None => normalize_tag_key(&item.target_key),
                };
                let decayed =
                    item.penalty * recency_decay_micros(age_micros, SOFT_DISLIKE_HALF_LIFE_DAYS);
                if decayed > 0.05 {
                    if let Some(existing) = disliked_tag_penalties.get_mut(key.as_ref()) {
                        *existing += decayed;
                    } else {
                        disliked_tag_penalties.insert(key.into_owned(), decayed);
                    }
                }
            }
            SoftDislikeTargetKind::Author => {
                if let Ok(id) = item.target_key.parse::<i64>() {
                    if id > 0 {
                        let decayed = item.penalty
                            * recency_decay_micros(age_micros, SOFT_DISLIKE_HALF_LIFE_DAYS);
                        if decayed > 0.05 {
                            *disliked_author_penalties.entry(id).or_insert(0.0) += decayed;
                        }
                    }
                }
            }
        }
    }

    // Single-pass tag folding + interning: tracks per-work document frequency,
    // first-seen display labels, and deduplicated per-signal tag IDs using a
    // single reused `seen` set across all signals.
    let mut tag_to_id: HashMap<String, usize> = HashMap::new();
    let mut id_to_tag: Vec<String> = Vec::new();
    let mut display_labels_by_id: Vec<String> = Vec::new();
    let mut work_tags: HashMap<i64, HashSet<usize>> = HashMap::new();
    let mut flat_signal_tag_ids: Vec<usize> = Vec::new();
    let mut signal_ranges: Vec<(usize, std::ops::Range<usize>)> = Vec::with_capacity(signals.len());
    let mut seen_tags_in_signal: HashSet<usize> = HashSet::new();

    for (signal_idx, signal) in signals.iter().enumerate() {
        if signal.weight <= 0.0 {
            continue;
        }
        seen_tags_in_signal.clear();
        let set = work_tags.entry(signal.work_id).or_default();
        let start = flat_signal_tag_ids.len();
        for raw in &signal.tags {
            let trimmed = raw.trim();
            if trimmed.is_empty() {
                continue;
            }
            let key = match tag_fold {
                Some(fold) => fold.fold_key(trimmed),
                None => normalize_tag_key(trimmed),
            };
            let id = if let Some(&existing_id) = tag_to_id.get(key.as_ref()) {
                existing_id
            } else {
                let id = id_to_tag.len();
                let owned = key.into_owned();
                let display = tag_fold
                    .map(|fold| fold.display_for(&owned, trimmed))
                    .unwrap_or_else(|| trimmed.to_owned());
                tag_to_id.insert(owned.clone(), id);
                id_to_tag.push(owned);
                display_labels_by_id.push(display);
                id
            };
            set.insert(id);
            if seen_tags_in_signal.insert(id) {
                flat_signal_tag_ids.push(id);
            }
        }
        signal_ranges.push((signal_idx, start..flat_signal_tag_ids.len()));
    }

    let num_tags = id_to_tag.len();
    let mut df_by_id = vec![0usize; num_tags];
    for tags in work_tags.values() {
        for &tag_id in tags {
            df_by_id[tag_id] += 1;
        }
    }
    let observed_work_count = work_tags.len();

    let mut tag_allowed = Vec::with_capacity(num_tags);
    let mut tag_specificity = Vec::with_capacity(num_tags);
    for (id, tag) in id_to_tag.iter().enumerate() {
        let allowed = !suppressed_tags.contains(tag) && !mutes.is_some_and(|m| m.is_tag_muted(tag));
        tag_allowed.push(allowed);
        let spec = if allowed {
            tag_specificity_multiplier(tag, df_by_id[id], observed_work_count)
        } else {
            0.0
        };
        tag_specificity.push(spec);
    }

    // Aggregate decayed weights overall and per prediction head.
    let mut raw_tag_scores = vec![0.0_f64; num_tags];
    let mut raw_author_scores: HashMap<i64, f64> = HashMap::new();
    let mut raw_dwell_tags = vec![0.0_f64; num_tags];
    let mut raw_dwell_authors: HashMap<i64, f64> = HashMap::new();
    let mut raw_bookmark_tags = vec![0.0_f64; num_tags];
    let mut raw_bookmark_authors: HashMap<i64, f64> = HashMap::new();
    let mut raw_download_tags = vec![0.0_f64; num_tags];
    let mut raw_download_authors: HashMap<i64, f64> = HashMap::new();
    let mut author_names: HashMap<i64, String> = HashMap::new();
    let mut work_seed_scores: HashMap<i64, f64> = HashMap::new();
    let mut work_subtypes: HashMap<i64, WorkSubtype> = HashMap::new();
    let mut work_authors: HashMap<i64, i64> = HashMap::new();

    let positive_signal_count = signal_ranges.len();
    for (signal_idx, tag_range) in signal_ranges {
        let signal = &signals[signal_idx];
        let age_micros = now_micros.saturating_sub(signal.occurred_at_micros);
        let decay = recency_decay_micros(age_micros, SIGNAL_HALF_LIFE_DAYS);
        let decayed = signal.weight * decay;
        if decayed <= 0.001 {
            continue;
        }

        let dwell_weight = if signal.signal_kind == RecommendationSignalKind::Dwell {
            decayed
        } else {
            1.0 * decay
        };
        let bookmark_weight = match signal.signal_kind {
            RecommendationSignalKind::Bookmark | RecommendationSignalKind::BookmarkWarmup => {
                decayed
            }
            _ => 0.0,
        };
        let download_weight = match signal.signal_kind {
            RecommendationSignalKind::Download => decayed,
            RecommendationSignalKind::WatchLater => 0.5 * decayed,
            _ => 0.0,
        };

        for &tag_id in &flat_signal_tag_ids[tag_range] {
            if !tag_allowed[tag_id] {
                continue;
            }
            let specificity = tag_specificity[tag_id];
            let contribution = decayed * specificity;
            if contribution > 0.001 {
                raw_tag_scores[tag_id] += contribution;
            }
            let dwell_contrib = dwell_weight * specificity;
            if dwell_contrib > 0.001 {
                raw_dwell_tags[tag_id] += dwell_contrib;
            }
            if bookmark_weight > 0.0 {
                let bookmark_contrib = bookmark_weight * specificity;
                if bookmark_contrib > 0.001 {
                    raw_bookmark_tags[tag_id] += bookmark_contrib;
                }
            }
            if download_weight > 0.0 {
                let download_contrib = download_weight * specificity;
                if download_contrib > 0.001 {
                    raw_download_tags[tag_id] += download_contrib;
                }
            }
        }

        if signal.author_id > 0
            && !suppressed_authors.contains(&signal.author_id)
            && !mutes.is_some_and(|m| m.is_user_muted(signal.author_id))
        {
            *raw_author_scores.entry(signal.author_id).or_insert(0.0) += decayed;
            *raw_dwell_authors.entry(signal.author_id).or_insert(0.0) += dwell_weight;
            if bookmark_weight > 0.0 {
                *raw_bookmark_authors.entry(signal.author_id).or_insert(0.0) += bookmark_weight;
            }
            if download_weight > 0.0 {
                *raw_download_authors.entry(signal.author_id).or_insert(0.0) += download_weight;
            }
            if !signal.author_name.is_empty() {
                author_names.insert(signal.author_id, signal.author_name.clone());
            }
        }

        let seed_contribution =
            signal.weight * recency_decay_micros(age_micros, SEED_HALF_LIFE_DAYS);
        *work_seed_scores.entry(signal.work_id).or_insert(0.0) += seed_contribution;
        match work_subtypes.get(&signal.work_id).copied() {
            None | Some(WorkSubtype::Unknown) => {
                work_subtypes.insert(signal.work_id, signal.work_subtype);
            }
            _ => {}
        }
        if signal.author_id > 0 {
            work_authors.insert(signal.work_id, signal.author_id);
        }
    }

    // Discover co-occurrence synonym aliases and fold raw tag scores.
    let alias_to_canonical =
        build_tag_alias_map_indexed(&work_tags, &id_to_tag, &df_by_id, &raw_tag_scores);
    let canonical_tag_scores = fold_canonical_tags_indexed(
        &raw_tag_scores,
        &id_to_tag,
        &alias_to_canonical,
        &suppressed_tags,
        mutes,
    );
    let dwell_evidence = normalize_head(
        &fold_canonical_tags_indexed(
            &raw_dwell_tags,
            &id_to_tag,
            &alias_to_canonical,
            &suppressed_tags,
            mutes,
        ),
        &raw_dwell_authors,
    );
    let bookmark_evidence = normalize_head(
        &fold_canonical_tags_indexed(
            &raw_bookmark_tags,
            &id_to_tag,
            &alias_to_canonical,
            &suppressed_tags,
            mutes,
        ),
        &raw_bookmark_authors,
    );
    let download_evidence = normalize_head(
        &fold_canonical_tags_indexed(
            &raw_download_tags,
            &id_to_tag,
            &alias_to_canonical,
            &suppressed_tags,
            mutes,
        ),
        &raw_download_authors,
    );

    // Normalize top tags to (0, 1].
    let mut sorted_tags: Vec<(String, f64)> = canonical_tag_scores.into_iter().collect();
    sorted_tags.sort_by(|a, b| b.1.total_cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
    sorted_tags.truncate(MAX_PROFILE_TAGS);
    let max_tag_score = sorted_tags.first().map(|(_, v)| *v).unwrap_or(1.0);
    let mut top_tags = Vec::new();
    let mut tag_weights = HashMap::with_capacity(sorted_tags.len());
    for (key, score) in sorted_tags {
        let norm = (score / max_tag_score).clamp(0.0, 1.0);
        tag_weights.insert(key.clone(), norm);
        if !is_generic_stop_tag(&key) {
            let display_label = tag_to_id
                .get(&key)
                .map(|&id| display_labels_by_id[id].clone())
                .unwrap_or_else(|| key.clone());
            top_tags.push(RankedTag {
                canonical_key: key,
                display_label,
                weight: norm,
            });
        }
    }

    let df_map: HashMap<String, usize> = id_to_tag
        .into_iter()
        .zip(df_by_id)
        .collect();

    // Normalize top authors to (0, 1].
    let mut sorted_authors: Vec<(i64, f64)> = raw_author_scores.into_iter().collect();
    sorted_authors.sort_by(|a, b| b.1.total_cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
    sorted_authors.truncate(MAX_PROFILE_AUTHORS);
    let max_author_score = sorted_authors.first().map(|(_, v)| *v).unwrap_or(1.0);
    let mut top_authors = Vec::with_capacity(sorted_authors.len());
    let mut author_weights = HashMap::with_capacity(sorted_authors.len());
    for (author_id, score) in sorted_authors {
        let norm = (score / max_author_score).clamp(0.0, 1.0);
        author_weights.insert(author_id, norm);
        let author_name = author_names
            .get(&author_id)
            .cloned()
            .unwrap_or_else(|| format!("#{author_id}"));
        top_authors.push(RankedAuthor {
            author_id,
            author_name,
            weight: norm,
        });
    }

    // Select distinct-author seeds per subtype.
    let mut illust_seeds_raw = Vec::new();
    let mut manga_seeds_raw = Vec::new();
    for (&work_id, &score) in &work_seed_scores {
        if disliked_work_ids.contains(&work_id) {
            continue;
        }
        if mutes.is_some_and(|m| m.is_work_muted(work_id)) {
            continue;
        }
        let author_id = work_authors.get(&work_id).copied().unwrap_or(0);
        if author_id > 0
            && (suppressed_authors.contains(&author_id)
                || disliked_author_penalties.contains_key(&author_id)
                || mutes.is_some_and(|m| m.is_user_muted(author_id)))
        {
            continue;
        }
        let subtype = work_subtypes
            .get(&work_id)
            .copied()
            .unwrap_or(WorkSubtype::Unknown);
        let seed = SeedCandidate {
            work_id,
            subtype,
            score,
            author_id,
        };
        match subtype {
            WorkSubtype::Illust => illust_seeds_raw.push(seed),
            WorkSubtype::Manga => manga_seeds_raw.push(seed),
            WorkSubtype::Unknown => {}
        }
    }

    TasteProfile {
        positive_signal_count,
        top_tags,
        tag_weights,
        top_authors,
        author_weights,
        dwell_evidence,
        bookmark_evidence,
        download_evidence,
        disliked_work_ids,
        disliked_tag_penalties,
        disliked_author_penalties,
        illust_seeds: select_diverse_author_seeds(&illust_seeds_raw, MAX_SEEDS_PER_SUBTYPE),
        manga_seeds: select_diverse_author_seeds(&manga_seeds_raw, MAX_SEEDS_PER_SUBTYPE),
        tag_document_frequency: df_map,
        observed_work_count,
        alias_to_canonical,
        positive_work_ids: work_tags.into_keys().collect(),
    }
}

fn fold_canonical_tags_indexed(
    raw_scores: &[f64],
    id_to_tag: &[String],
    alias_to_canonical: &HashMap<String, String>,
    suppressed_tags: &HashSet<String>,
    mutes: Option<&MuteFilter>,
) -> HashMap<String, f64> {
    let mut folded: HashMap<String, f64> = HashMap::new();
    for (id, &score) in raw_scores.iter().enumerate() {
        if score == 0.0 {
            continue;
        }
        let key = &id_to_tag[id];
        let root = alias_to_canonical.get(key).unwrap_or(key);
        if suppressed_tags.contains(root) {
            continue;
        }
        if mutes.is_some_and(|m| m.is_tag_muted(root)) {
            continue;
        }
        if let Some(existing) = folded.get_mut(root.as_str()) {
            *existing += score;
        } else {
            folded.insert(root.clone(), score);
        }
    }
    folded
}

fn normalize_head(
    raw_tags: &HashMap<String, f64>,
    raw_authors: &HashMap<i64, f64>,
) -> ActionHeadEvidence {
    let mut sorted_tags: Vec<(&String, f64)> = raw_tags.iter().map(|(k, &v)| (k, v)).collect();
    sorted_tags.sort_by(|a, b| b.1.total_cmp(&a.1).then_with(|| a.0.cmp(b.0)));
    sorted_tags.truncate(MAX_PROFILE_TAGS);
    let max_tag = sorted_tags.first().map(|(_, v)| *v).unwrap_or(1.0);
    let tag_weights = sorted_tags
        .into_iter()
        .map(|(k, v)| (k.clone(), (v / max_tag).clamp(0.0, 1.0)))
        .collect();

    let mut sorted_authors: Vec<(i64, f64)> = raw_authors.iter().map(|(&k, &v)| (k, v)).collect();
    sorted_authors.sort_by(|a, b| b.1.total_cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
    sorted_authors.truncate(MAX_PROFILE_AUTHORS);
    let max_author = sorted_authors.first().map(|(_, v)| *v).unwrap_or(1.0);
    let author_weights = sorted_authors
        .into_iter()
        .map(|(k, v)| (k, (v / max_author).clamp(0.0, 1.0)))
        .collect();

    ActionHeadEvidence {
        tag_weights,
        author_weights,
    }
}
