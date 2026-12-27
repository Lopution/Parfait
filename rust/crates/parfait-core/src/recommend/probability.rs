//! On-device multi-head action probability model (`P(dwell)`, `P(bookmark)`,
//! `P(download)`, `P(negative)`), implicit negative skip evidence, and
//! zero-dependency ISO-8601 timestamp parsing for 60-day recency decay.

use std::collections::{HashMap, HashSet};

use super::models::{
    ActionHeadEvidence, ActionPredictions, CandidateSource, CandidateWork, ImpressionRecord,
    NegativeSkipEvidence, TasteProfile,
};
use super::profile::MICROSECONDS_PER_DAY;
use super::tags::{
    is_generic_stop_tag, normalize_tag_key, tag_specificity_multiplier, TagFoldTable,
};

/// Output of `predict_action_probabilities` for one candidate work.
#[derive(Debug, Clone, PartialEq)]
pub struct PredictionOutput {
    pub predictions: ActionPredictions,
    pub matched_tags: Vec<String>,
    pub tag_evidence: f64,
    pub author_evidence: f64,
}

/// Aggregates implicit negative skip rates from shown-and-ignored impressions.
pub fn build_negative_skip_evidence(
    impressions: &[ImpressionRecord],
    engaged_work_ids: &HashSet<i64>,
    profile: &TasteProfile,
    tag_fold: Option<&TagFoldTable>,
) -> NegativeSkipEvidence {
    if impressions.is_empty() {
        return NegativeSkipEvidence::default();
    }
    let mut skipped_tag_works: HashMap<String, HashSet<i64>> = HashMap::new();
    let mut skipped_author_works: HashMap<i64, HashSet<i64>> = HashMap::new();

    for record in impressions {
        if engaged_work_ids.contains(&record.work_id) {
            continue;
        }
        if record.author_id > 0 {
            skipped_author_works
                .entry(record.author_id)
                .or_default()
                .insert(record.work_id);
        }
        for raw in &record.tags {
            let trimmed = raw.trim();
            if trimmed.is_empty() {
                continue;
            }
            let folded = match tag_fold {
                Some(fold) => fold.fold_key(trimmed),
                None => normalize_tag_key(trimmed),
            };
            let canonical = profile.canonical_alias(&folded);
            if is_generic_stop_tag(canonical) {
                continue;
            }
            if let Some(works) = skipped_tag_works.get_mut(canonical) {
                works.insert(record.work_id);
            } else {
                let mut works = HashSet::new();
                works.insert(record.work_id);
                skipped_tag_works.insert(canonical.to_owned(), works);
            }
        }
    }

    let mut tag_skip_rates = HashMap::new();
    for (tag, works) in skipped_tag_works {
        if works.len() < 4 {
            continue;
        }
        let len = works.len() as f64;
        let raw = ((len - 3.0) / (len + 2.0)).clamp(0.0, 0.7);
        let affinity = profile.tag_weights.get(&tag).copied().unwrap_or(0.0);
        tag_skip_rates.insert(tag, raw * (1.0 - 0.5 * affinity));
    }

    let mut author_skip_rates = HashMap::new();
    for (author_id, works) in skipped_author_works {
        if works.len() < 3 {
            continue;
        }
        let len = works.len() as f64;
        let raw = ((len - 2.0) / (len + 2.0)).clamp(0.0, 0.7);
        let affinity = profile
            .author_weights
            .get(&author_id)
            .copied()
            .unwrap_or(0.0);
        author_skip_rates.insert(author_id, raw * (1.0 - 0.5 * affinity));
    }

    NegativeSkipEvidence {
        tag_skip_rates,
        author_skip_rates,
    }
}

/// Predicts per-action engagement probabilities `(p_dwell, p_bookmark,
/// p_download, p_negative)` via logistic log-odds shifts from the candidate's
/// smoothed engagement base rate.
#[allow(clippy::too_many_arguments)]
pub fn predict_action_probabilities(
    candidate: &CandidateWork,
    canonical_tags: &[String],
    profile: &TasteProfile,
    skip_evidence: &NegativeSkipEvidence,
    followed_author_ids: &HashSet<i64>,
    df_map: &HashMap<String, usize>,
    corpus_size: usize,
    now_micros: i64,
) -> PredictionOutput {
    predict_action_probabilities_with_df(
        candidate,
        canonical_tags,
        profile,
        skip_evidence,
        followed_author_ids,
        |key| df_map.get(key).copied().unwrap_or(0),
        corpus_size,
        now_micros,
    )
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn predict_action_probabilities_with_df(
    candidate: &CandidateWork,
    canonical_tags: &[String],
    profile: &TasteProfile,
    skip_evidence: &NegativeSkipEvidence,
    followed_author_ids: &HashSet<i64>,
    df_lookup: impl Fn(&str) -> usize,
    corpus_size: usize,
    now_micros: i64,
) -> PredictionOutput {
    let author_id = candidate.author_id;
    let is_followed = candidate.source.is_in_network()
        || followed_author_ids.contains(&author_id)
        || candidate.author_is_followed;

    let base_rate = smoothed_engagement_base(candidate, now_micros);

    let dwell_tag_weights = if profile.dwell_evidence.tag_weights.is_empty() {
        &profile.tag_weights
    } else {
        &profile.dwell_evidence.tag_weights
    };
    let bookmark_tag_weights = if profile.bookmark_evidence.tag_weights.is_empty() {
        &profile.tag_weights
    } else {
        &profile.bookmark_evidence.tag_weights
    };
    let download_tag_weights = if profile.download_evidence.tag_weights.is_empty() {
        &profile.tag_weights
    } else {
        &profile.download_evidence.tag_weights
    };

    let (dwell_tag_score, dwell_matched) =
        top_tag_affinity(canonical_tags, dwell_tag_weights, &df_lookup, corpus_size);
    let (bookmark_tag_score, bookmark_matched) = top_tag_affinity(
        canonical_tags,
        bookmark_tag_weights,
        &df_lookup,
        corpus_size,
    );
    let (download_tag_score, _) = top_tag_affinity(
        canonical_tags,
        download_tag_weights,
        &df_lookup,
        corpus_size,
    );

    let dislike_author = profile
        .disliked_author_penalties
        .get(&author_id)
        .copied()
        .unwrap_or(0.0);
    let follow_prior: f64 = if is_followed && dislike_author == 0.0 {
        0.20
    } else {
        0.0
    };
    let base_author = profile
        .author_weights
        .get(&author_id)
        .copied()
        .unwrap_or(0.0);

    let dwell_author = follow_prior.max(head_author_evidence(
        &profile.dwell_evidence,
        author_id,
        base_author,
        1.0,
    ));
    let bookmark_author = (follow_prior * 0.8).max(head_author_evidence(
        &profile.bookmark_evidence,
        author_id,
        base_author,
        0.8,
    ));
    let download_author =
        head_author_evidence(&profile.download_evidence, author_id, base_author, 0.6);

    let related_hits = if candidate.related_hit_count > 0 {
        candidate.related_hit_count
    } else if candidate.source == CandidateSource::RelatedSeed {
        1
    } else {
        0
    };
    let cf_shift = if profile.is_warm() && related_hits > 0 {
        0.55 * (1.0 + related_hits as f64).ln()
    } else {
        0.0
    };

    let p_dwell = sigmoid(
        logit(0.12 + 0.30 * base_rate)
            + 1.9 * dwell_tag_score
            + 1.4 * dwell_author
            + 0.9 * cf_shift,
    );
    let p_bookmark = sigmoid(
        logit(0.05 + 0.25 * base_rate)
            + 2.2 * bookmark_tag_score
            + 1.8 * bookmark_author
            + 1.1 * cf_shift,
    );
    let p_download = sigmoid(
        logit(0.02 + 0.12 * base_rate)
            + 2.0 * download_tag_score
            + 1.9 * download_author
            + 0.6 * cf_shift,
    );

    let mut explicit_tag_neg = 0.0;
    let mut implicit_tag_neg: f64 = 0.0;
    for key in canonical_tags {
        if let Some(&dislike) = profile.disliked_tag_penalties.get(key) {
            if dislike > 0.0 {
                explicit_tag_neg += dislike;
            }
        }
        if let Some(&skip) = skip_evidence.tag_skip_rates.get(key) {
            if skip > implicit_tag_neg {
                implicit_tag_neg = skip;
            }
        }
    }
    let implicit_author_neg = skip_evidence
        .author_skip_rates
        .get(&author_id)
        .copied()
        .unwrap_or(0.0);
    let neg_evidence =
        2.2 * (explicit_tag_neg + dislike_author) + 1.1 * (implicit_tag_neg + implicit_author_neg);
    let p_negative = sigmoid(logit(0.03) + neg_evidence);

    let matched_tags = if bookmark_matched.is_empty() {
        dwell_matched
    } else {
        bookmark_matched
    };

    PredictionOutput {
        predictions: ActionPredictions {
            p_dwell,
            p_bookmark,
            p_download,
            p_negative,
        },
        matched_tags,
        tag_evidence: dwell_tag_score.max(bookmark_tag_score),
        author_evidence: dwell_author.max(bookmark_author),
    }
}

fn head_author_evidence(
    head: &ActionHeadEvidence,
    author_id: i64,
    fallback_author_weight: f64,
    cold_fallback_scale: f64,
) -> f64 {
    if head.author_weights.is_empty() {
        return fallback_author_weight * cold_fallback_scale;
    }
    head.author_weights
        .get(&author_id)
        .copied()
        .unwrap_or(fallback_author_weight * 0.25)
}

fn top_tag_affinity(
    canonical_tags: &[String],
    weights: &HashMap<String, f64>,
    df_lookup: &impl Fn(&str) -> usize,
    corpus_size: usize,
) -> (f64, Vec<String>) {
    if canonical_tags.is_empty() || weights.is_empty() {
        return (0.0, Vec::new());
    }
    let mut hits: Vec<(&str, f64)> = Vec::new();
    for key in canonical_tags {
        let Some(&w) = weights.get(key) else {
            continue;
        };
        if w <= 0.0 {
            continue;
        }
        let specificity = tag_specificity_multiplier(key, df_lookup(key), corpus_size);
        hits.push((key.as_str(), w * specificity));
    }
    if hits.is_empty() {
        return (0.0, Vec::new());
    }
    hits.sort_by(|a, b| b.1.total_cmp(&a.1).then_with(|| a.0.cmp(b.0)));
    hits.truncate(3);
    let sum: f64 = hits.iter().map(|(_, v)| *v).sum();
    let avg = sum / hits.len() as f64;
    let matched = hits.into_iter().map(|(k, _)| k.to_owned()).collect();
    (avg, matched)
}

fn smoothed_engagement_base(candidate: &CandidateWork, now_micros: i64) -> f64 {
    let bookmarks = candidate.total_bookmarks.max(0) as f64;
    let views = candidate.total_view.max(1) as f64;
    let smoothed_rate = (bookmarks + 10.0) / (views + 200.0);
    let rate_term = (smoothed_rate / 0.15).clamp(0.0, 1.0);
    let pop_term = ((1.0 + bookmarks).ln() / (1.0 + 5000.0_f64).ln()).min(1.0);
    let recency = recency_factor(candidate.create_date.as_deref(), now_micros);
    (0.60 * rate_term + 0.25 * pop_term + 0.15 * recency).clamp(0.0, 1.0)
}

fn recency_factor(raw_create_date: Option<&str>, now_micros: i64) -> f64 {
    let Some(raw) = raw_create_date else {
        return 0.5;
    };
    if raw.is_empty() {
        return 0.5;
    }
    let Some(parsed_micros) = parse_iso8601_utc_micros(raw) else {
        return 0.5;
    };
    let age_days =
        (now_micros.saturating_sub(parsed_micros) as f64 / MICROSECONDS_PER_DAY as f64).max(0.0);
    2.0_f64.powf(-age_days / 60.0)
}

fn logit(p: f64) -> f64 {
    let clamped = p.clamp(1e-4, 1.0 - 1e-4);
    (clamped / (1.0 - clamped)).ln()
}

fn sigmoid(x: f64) -> f64 {
    1.0 / (1.0 + (-x).exp())
}

/// Pure-Rust ISO-8601 / RFC3339 parser matching Dart's `DateTime.tryParse`
/// for Pixiv `create_date` strings (e.g. `2026-12-01T10:00:00+09:00`,
/// `2026-12-01T10:00:00Z`, `2026-12-01 10:00:00.123456`, `2026-12-01`).
///
/// Timestamps without a timezone suffix are interpreted as UTC (safe and
/// deterministic; Pixiv API always emits `+09:00` or `Z`).
pub fn parse_iso8601_utc_micros(raw: &str) -> Option<i64> {
    let s = raw.trim();
    if !s.is_ascii() {
        return None;
    }
    let bytes = s.as_bytes();
    if bytes.len() < 10 {
        return None;
    }
    if bytes[4] != b'-' || bytes[7] != b'-' {
        return None;
    }
    let year = parse_u32(&s[0..4])? as i64;
    let month = parse_u32(&s[5..7])?;
    let day = parse_u32(&s[8..10])?;
    if !(1..=12).contains(&month) || !(1..=days_in_month(year, month)).contains(&day) {
        return None;
    }

    let mut hour: u32 = 0;
    let mut minute: u32 = 0;
    let mut second: u32 = 0;
    let mut micros: u32 = 0;
    let mut tz_offset_secs: i64 = 0;

    let mut pos = 10;
    if pos < bytes.len() {
        let sep = bytes[pos];
        if sep != b'T' && sep != b't' && sep != b' ' {
            return None;
        }
        pos += 1;
        if pos + 5 > bytes.len() || bytes[pos + 2] != b':' {
            return None;
        }
        hour = parse_u32(&s[pos..pos + 2])?;
        minute = parse_u32(&s[pos + 3..pos + 5])?;
        pos += 5;
        if pos < bytes.len() && bytes[pos] == b':' {
            pos += 1;
            if pos + 2 > bytes.len() {
                return None;
            }
            second = parse_u32(&s[pos..pos + 2])?;
            pos += 2;
        }
        if hour > 23 || minute > 59 || second > 59 {
            return None;
        }
        if pos < bytes.len() && (bytes[pos] == b'.' || bytes[pos] == b',') {
            pos += 1;
            let frac_start = pos;
            while pos < bytes.len() && bytes[pos].is_ascii_digit() {
                pos += 1;
            }
            if pos == frac_start {
                return None;
            }
            let frac = &s[frac_start..pos];
            let mut val: u32 = 0;
            let mut scale: u32 = 100_000;
            for b in frac.bytes().take(6) {
                val += (b - b'0') as u32 * scale;
                scale /= 10;
            }
            micros = val;
        }
        if pos < bytes.len() {
            match bytes[pos] {
                b'Z' | b'z' => {
                    pos += 1;
                }
                b'+' | b'-' => {
                    let sign: i64 = if bytes[pos] == b'+' { 1 } else { -1 };
                    pos += 1;
                    let rem = &s[pos..];
                    let (tz_h, tz_m) = if rem.len() == 5 && rem.as_bytes()[2] == b':' {
                        (parse_u32(&rem[0..2])?, parse_u32(&rem[3..5])?)
                    } else if rem.len() == 4 {
                        (parse_u32(&rem[0..2])?, parse_u32(&rem[2..4])?)
                    } else if rem.len() == 2 {
                        (parse_u32(&rem[0..2])?, 0)
                    } else {
                        return None;
                    };
                    if tz_h > 23 || tz_m > 59 {
                        return None;
                    }
                    tz_offset_secs = sign * (tz_h as i64 * 3600 + tz_m as i64 * 60);
                    pos = bytes.len();
                }
                _ => return None,
            }
        }
        if pos != bytes.len() {
            return None;
        }
    }

    let days = days_from_civil(year, month, day);
    let secs = days
        .checked_mul(86_400)?
        .checked_add(hour as i64 * 3600 + minute as i64 * 60 + second as i64)?
        .checked_sub(tz_offset_secs)?;
    secs.checked_mul(1_000_000)?.checked_add(micros as i64)
}

fn parse_u32(s: &str) -> Option<u32> {
    if s.is_empty() || !s.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    s.parse::<u32>().ok()
}

fn is_leap_year(year: i64) -> bool {
    (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
}

fn days_in_month(year: i64, month: u32) -> u32 {
    match month {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        2 => {
            if is_leap_year(year) {
                29
            } else {
                28
            }
        }
        _ => 0,
    }
}

/// Howard Hinnant's civil-to-days algorithm (days since 1970-01-01).
fn days_from_civil(year: i64, month: u32, day: u32) -> i64 {
    let y = year - if month <= 2 { 1 } else { 0 };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = (y - era * 400) as u64;
    let m = month as u64;
    let d = day as u64;
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe as i64 - 719_468
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_iso8601_rejects_multibyte_utf8_at_every_sliced_offset_without_panicking() {
        // Explicit cases that previously sliced mid-codepoint (bytes 0..4, 5..7,
        // 8..10, hour/minute/second pos..pos+2, fractional, and tz offset len 2/4/5).
        let explicit_cases = [
            "２０26-01-01",
            "20é-01-01",
            "2026-é-01",
            "2026-あ-01",
            "2026-01-é",
            "2026-01-日",
            "2026-01-0é",
            "2026-01-01Té:00",
            "2026-01-01T1é:00",
            "2026-01-01T時:00",
            "2026-01-01T12:é",
            "2026-01-01T12:0é",
            "2026-01-01T12:分",
            "2026-01-01T12:34:é",
            "2026-01-01T12:34:5é",
            "2026-01-01T12:34:秒",
            "2026-01-01T12:34:56.1éZ",
            "2026-01-01T12:34:56+é",
            "2026-01-01T12:34:56-あ",
            "2026-01-01T12:34:56+0é0",
            "2026-01-01T12:34:56+09é",
            "2026-01-01T12:34:56+é00",
            "2026-01-01T12:34:56+é:00",
            "2026-01-01T12:34:56+09:é",
            "2026-01-01T12:34:56+09:0é",
        ];
        for raw in explicit_cases {
            assert_eq!(
                parse_iso8601_utc_micros(raw),
                None,
                "expected None for non-ASCII input {raw:?}"
            );
        }

        // Sweep every single byte position in valid full and compact-offset
        // timestamps with 2-byte, 3-byte, and 4-byte UTF-8 sequences.
        let templates = [
            "2026-12-01",
            "2026-12-01T10:20:30Z",
            "2026-12-01T10:20:30.123456+09:00",
            "2026-12-01T10:20:30+0900",
            "2026-12-01T10:20:30-05",
        ];
        let replacements = ["é", "日", "🦀"];
        for template in templates {
            assert!(parse_iso8601_utc_micros(template).is_some());
            for pos in 0..template.len() {
                for rep in replacements {
                    let mut replaced = String::new();
                    replaced.push_str(&template[..pos]);
                    replaced.push_str(rep);
                    replaced.push_str(&template[pos + 1..]);
                    assert_eq!(
                        parse_iso8601_utc_micros(&replaced),
                        None,
                        "expected None for replaced {replaced:?}"
                    );

                    let mut inserted = String::new();
                    inserted.push_str(&template[..pos]);
                    inserted.push_str(rep);
                    inserted.push_str(&template[pos..]);
                    assert_eq!(
                        parse_iso8601_utc_micros(&inserted),
                        None,
                        "expected None for inserted {inserted:?}"
                    );
                }
            }
        }
    }
}
