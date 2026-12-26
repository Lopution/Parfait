//! Tag normalization, boilerplate Pixiv stop-tag dampening, IDF specificity,
//! translated-tag folding, and co-occurrence synonym alias discovery.

use std::borrow::Cow;
use std::collections::{HashMap, HashSet, VecDeque};

use super::models::WorkSubtype;

/// Multi-locale generic Pixiv tags dampened during profiling and scoring.
const GENERIC_STOP_TAGS: &[&str] = &[
    "original",
    "オリジナル",
    "原创",
    "原創",
    "оригинал",
    "女の子",
    "girl",
    "girls",
    "女孩子",
    "女孩",
    "девушка",
    "插画",
    "插畫",
    "イラスト",
    "illust",
    "illustration",
    "漫画",
    "漫畫",
    "manga",
    "4コマ",
    "四格漫画",
    "四格漫畫",
    "落書き",
    "涂鸦",
    "塗鴉",
    "練習",
    "练习",
    "練習絵",
    "r-18",
    "r-18g",
    "r18",
    "r18g",
    "aiイラスト",
    "ai生成",
    "ai插画",
    "ai插畫",
    "ai",
    "pixiv",
    "anime",
    "动漫",
    "動漫",
    "二次元",
    "イラストレーション",
    "絵",
    "美少女",
    "少女",
    "女性",
    "可愛い",
    "かわいい",
    "cute",
    "kawaii",
    "らくがき",
    "doodle",
    "sketch",
    "wip",
    "digital",
    "art",
    "artwork",
    "fanart",
    "ファンアート",
    "マンガ",
    "コミック",
];

const USERS_BOOKMARK_SUFFIX: &str = "users入り";

/// Normalizes a Pixiv tag for case-insensitive matching without allocating when
/// the trimmed input is already lowercase.
pub fn normalize_tag_key(raw: &str) -> Cow<'_, str> {
    let trimmed = raw.trim();
    let needs_lower = if trimmed.is_ascii() {
        trimmed.bytes().any(|b| b.is_ascii_uppercase())
    } else {
        trimmed.chars().any(|c| {
            if c.is_ascii() {
                c.is_ascii_uppercase()
            } else {
                let mut lower = c.to_lowercase();
                lower.next() != Some(c) || lower.next().is_some()
            }
        })
    };
    if needs_lower {
        Cow::Owned(trimmed.to_lowercase())
    } else {
        Cow::Borrowed(trimmed)
    }
}

/// Whether `normalized_key` is a boilerplate Pixiv tag (`_genericStopTags` or
/// `^\d+users入り$`) that should be strongly dampened during profiling/scoring.
pub fn is_generic_stop_tag(normalized_key: &str) -> bool {
    if GENERIC_STOP_TAGS.contains(&normalized_key) {
        return true;
    }
    if let Some(prefix) = normalized_key.strip_suffix(USERS_BOOKMARK_SUFFIX) {
        return !prefix.is_empty() && prefix.bytes().all(|b| b.is_ascii_digit());
    }
    false
}

/// Multiplier applied to `normalized_key` given corpus document frequency `df`
/// across `corpus_size` observed works.
pub fn tag_specificity_multiplier(normalized_key: &str, df: usize, corpus_size: usize) -> f64 {
    let stop_factor = if is_generic_stop_tag(normalized_key) {
        0.08
    } else {
        1.0
    };
    if corpus_size < 20 || df == 0 {
        return stop_factor;
    }
    let corpus = corpus_size as f64;
    let numerator = (1.0 + corpus / (1.0 + df as f64)).ln();
    let denominator = (1.0 + corpus / 2.0).ln();
    if denominator <= 0.0 {
        return stop_factor;
    }
    let idf = (numerator / denominator).clamp(0.15, 1.0);
    stop_factor * idf
}

/// In-memory lookup folding translated Pixiv tag names back to their canonical
/// original tag name with bounded FIFO eviction (`4096` entries).
#[derive(Debug, Clone, Default)]
pub struct TagFoldTable {
    translated_to_canonical: HashMap<String, String>,
    translated_order: VecDeque<String>,
    canonical_display: HashMap<String, String>,
    canonical_order: VecDeque<String>,
}

impl TagFoldTable {
    pub const MAX_ENTRIES: usize = 4096;

    pub fn new() -> Self {
        Self::default()
    }

    pub fn from_entries(
        translated_to_canonical: Vec<(String, String)>,
        canonical_display: Vec<(String, String)>,
    ) -> Self {
        let mut table = Self::new();
        for (k, v) in translated_to_canonical {
            table.insert_translated(k, v);
        }
        for (k, v) in canonical_display {
            table.insert_display(k, v);
        }
        table
    }

    /// Learns canonical/translated pairs from live entity tags `(name, translated_name)`.
    pub fn observe_tags<'a, I>(&mut self, tags: I)
    where
        I: IntoIterator<Item = (&'a str, Option<&'a str>)>,
    {
        for (raw_name, raw_translated) in tags {
            let raw = raw_name.trim();
            if raw.is_empty() {
                continue;
            }
            let canonical = normalize_tag_key(raw);
            if !self.canonical_display.contains_key(canonical.as_ref()) {
                self.insert_display(canonical.as_ref().to_owned(), raw.to_owned());
            }
            if let Some(translated_raw) = raw_translated {
                let translated = translated_raw.trim();
                if !translated.is_empty() {
                    let translated_key = normalize_tag_key(translated);
                    if translated_key != canonical {
                        self.insert_translated(translated_key.into_owned(), canonical.into_owned());
                    }
                }
            }
        }
    }

    pub fn fold_key<'a>(&'a self, raw_tag: &'a str) -> Cow<'a, str> {
        let normalized = normalize_tag_key(raw_tag);
        if let Some(canonical) = self.translated_to_canonical.get(normalized.as_ref()) {
            Cow::Borrowed(canonical.as_str())
        } else {
            normalized
        }
    }

    pub fn display_for(&self, canonical_key: &str, fallback: &str) -> String {
        self.canonical_display
            .get(canonical_key)
            .cloned()
            .unwrap_or_else(|| fallback.to_owned())
    }

    pub fn clear(&mut self) {
        self.translated_to_canonical.clear();
        self.translated_order.clear();
        self.canonical_display.clear();
        self.canonical_order.clear();
    }

    fn insert_display(&mut self, key: String, value: String) {
        if self.canonical_display.contains_key(&key) {
            return;
        }
        if self.canonical_display.len() >= Self::MAX_ENTRIES {
            if let Some(oldest) = self.canonical_order.pop_front() {
                self.canonical_display.remove(&oldest);
            }
        }
        self.canonical_order.push_back(key.clone());
        self.canonical_display.insert(key, value);
    }

    fn insert_translated(&mut self, key: String, value: String) {
        if let Some(existing) = self.translated_to_canonical.get_mut(&key) {
            *existing = value;
            return;
        }
        if self.translated_to_canonical.len() >= Self::MAX_ENTRIES {
            if let Some(oldest) = self.translated_order.pop_front() {
                self.translated_to_canonical.remove(&oldest);
            }
        }
        self.translated_order.push_back(key.clone());
        self.translated_to_canonical.insert(key, value);
    }
}

/// Selects up to `max_count` non-generic canonical tags for soft-dislike penalties.
pub fn extract_rare_work_tags(
    tags: &[String],
    tag_fold: Option<&TagFoldTable>,
    max_count: usize,
) -> Vec<(String, String)> {
    if max_count == 0 {
        return Vec::new();
    }
    let mut seen = HashSet::new();
    let mut result = Vec::with_capacity(max_count.min(tags.len()));
    for raw_tag in tags {
        let raw = raw_tag.trim();
        if raw.is_empty() {
            continue;
        }
        let key = match tag_fold {
            Some(fold) => fold.fold_key(raw),
            None => normalize_tag_key(raw),
        };
        if is_generic_stop_tag(&key) || seen.contains(key.as_ref()) {
            continue;
        }
        let owned_key = key.into_owned();
        let display = match tag_fold {
            Some(fold) => fold.display_for(&owned_key, raw),
            None => raw.to_owned(),
        };
        seen.insert(owned_key.clone());
        result.push((owned_key, display));
        if result.len() >= max_count {
            break;
        }
    }
    result
}

/// Deduplicates and joins tags with `\n` for SQLite `tags_text` storage.
pub fn encode_recommendation_tags(tags: &[String]) -> Option<String> {
    let mut cleaned = Vec::new();
    let mut seen: HashSet<Cow<'_, str>> = HashSet::new();
    for raw in tags {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            continue;
        }
        if seen.insert(normalize_tag_key(trimmed)) {
            cleaned.push(trimmed);
        }
    }
    if cleaned.is_empty() {
        None
    } else {
        Some(cleaned.join("\n"))
    }
}

/// Splits newline-delimited `tags_text` back into trimmed non-empty tags.
pub fn split_recommendation_tags(raw: Option<&str>) -> Vec<String> {
    let Some(text) = raw else {
        return Vec::new();
    };
    if text.is_empty() {
        return Vec::new();
    }
    text.split('\n')
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .map(str::to_owned)
        .collect()
}

/// Infers `WorkSubtype::Manga` from legacy history tags when live entity is absent.
pub fn infer_subtype_from_tags(tags: &[String]) -> WorkSubtype {
    for tag in tags {
        let norm = normalize_tag_key(tag);
        if matches!(norm.as_ref(), "漫画" | "漫畫" | "manga" | "4コマ") {
            return WorkSubtype::Manga;
        }
    }
    WorkSubtype::Unknown
}

/// Builds an exact co-occurrence synonym fold map (e.g. `bluearchive` ->
/// `ブルーアーカイブ`) from observed work tag sets.
pub fn build_tag_alias_map(
    work_tags: &HashMap<i64, HashSet<String>>,
    df_map: &HashMap<String, usize>,
    raw_tag_scores: &HashMap<String, f64>,
) -> HashMap<String, String> {
    if work_tags.len() < 2 {
        return HashMap::new();
    }

    let mut candidates: Vec<&str> = df_map
        .iter()
        .filter_map(|(tag, &df)| {
            if df >= 2 && !is_generic_stop_tag(tag) {
                Some(tag.as_str())
            } else {
                None
            }
        })
        .collect();
    candidates.sort_by(|a, b| {
        let df_a = df_map.get(*a).copied().unwrap_or(0);
        let df_b = df_map.get(*b).copied().unwrap_or(0);
        df_b.cmp(&df_a)
            .then_with(|| {
                let sa = raw_tag_scores.get(*a).copied().unwrap_or(0.0);
                let sb = raw_tag_scores.get(*b).copied().unwrap_or(0.0);
                sb.total_cmp(&sa)
            })
            .then_with(|| a.cmp(b))
    });

    candidates.truncate(100);
    if candidates.len() < 2 {
        return HashMap::new();
    }
    let top_set: HashSet<&str> = candidates.iter().copied().collect();

    let mut tag_works: HashMap<&str, HashSet<i64>> = HashMap::new();
    for (&work_id, tags) in work_tags {
        for tag in tags {
            if top_set.contains(tag.as_str()) {
                tag_works.entry(tag.as_str()).or_default().insert(work_id);
            }
        }
    }

    let mut alias_to_root: HashMap<String, String> = HashMap::new();
    for i in 0..candidates.len() {
        let root = candidates[i];
        if alias_to_root.contains_key(root) {
            continue;
        }
        let Some(root_works) = tag_works.get(root) else {
            continue;
        };
        if root_works.len() < 2 {
            continue;
        }
        for &other in &candidates[(i + 1)..] {
            if alias_to_root.contains_key(other) {
                continue;
            }
            let Some(other_works) = tag_works.get(other) else {
                continue;
            };
            if other_works.len() < 2 {
                continue;
            }
            let cooccur = other_works
                .iter()
                .filter(|w| root_works.contains(w))
                .count();
            if cooccur < 2 {
                continue;
            }
            let containment = cooccur as f64 / other_works.len() as f64;
            let reverse_overlap = cooccur as f64 / root_works.len() as f64;
            if containment >= 0.75 && reverse_overlap >= 0.45 {
                alias_to_root.insert(other.to_owned(), root.to_owned());
            }
        }
    }
    alias_to_root
}

/// Indexed variant of [`build_tag_alias_map`] avoiding per-work `String` clones
/// during taste-profile synthesis.
pub(crate) fn build_tag_alias_map_indexed(
    work_tags: &HashMap<i64, HashSet<usize>>,
    id_to_tag: &[String],
    df_by_id: &[usize],
    raw_tag_scores: &[f64],
) -> HashMap<String, String> {
    if work_tags.len() < 2 {
        return HashMap::new();
    }

    let mut candidates: Vec<usize> = (0..id_to_tag.len())
        .filter(|&id| df_by_id[id] >= 2 && !is_generic_stop_tag(&id_to_tag[id]))
        .collect();
    candidates.sort_by(|&a, &b| {
        df_by_id[b]
            .cmp(&df_by_id[a])
            .then_with(|| raw_tag_scores[b].total_cmp(&raw_tag_scores[a]))
            .then_with(|| id_to_tag[a].cmp(&id_to_tag[b]))
    });

    candidates.truncate(100);
    if candidates.len() < 2 {
        return HashMap::new();
    }
    let mut is_top = vec![false; id_to_tag.len()];
    for &id in &candidates {
        is_top[id] = true;
    }

    let mut tag_works: HashMap<usize, HashSet<i64>> = HashMap::with_capacity(candidates.len());
    for (&work_id, tags) in work_tags {
        for &tag_id in tags {
            if is_top[tag_id] {
                tag_works.entry(tag_id).or_default().insert(work_id);
            }
        }
    }

    let mut aliased = vec![false; id_to_tag.len()];
    let mut alias_to_root: HashMap<String, String> = HashMap::new();
    for i in 0..candidates.len() {
        let root = candidates[i];
        if aliased[root] {
            continue;
        }
        let Some(root_works) = tag_works.get(&root) else {
            continue;
        };
        if root_works.len() < 2 {
            continue;
        }
        for &other in &candidates[(i + 1)..] {
            if aliased[other] {
                continue;
            }
            let Some(other_works) = tag_works.get(&other) else {
                continue;
            };
            if other_works.len() < 2 {
                continue;
            }
            let cooccur = other_works
                .iter()
                .filter(|w| root_works.contains(w))
                .count();
            if cooccur < 2 {
                continue;
            }
            let containment = cooccur as f64 / other_works.len() as f64;
            let reverse_overlap = cooccur as f64 / root_works.len() as f64;
            if containment >= 0.75 && reverse_overlap >= 0.45 {
                aliased[other] = true;
                alias_to_root.insert(id_to_tag[other].clone(), id_to_tag[root].clone());
            }
        }
    }
    alias_to_root
}
