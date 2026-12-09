//! EWMA per-network Pixiv image route scoreboard (`NET-04`).
//!
//! Pure deterministic state machine: callers supply timestamps (`now_ms`) so
//! tests can drive virtual clocks without sleeps.

use std::collections::{BTreeMap, HashMap};

pub const HALF_LIFE_MS: i64 = 10 * 60 * 1000;
pub const MAX_WEIGHT: f64 = 6.0;
pub const FAILURE_COST: f64 = 12.0;
pub const SWITCH_RATIO: f64 = 0.85;
pub const EXPLORE_AFTER_MS: i64 = 10 * 60 * 1000;
pub const EXPLORE_LEASE_MS: i64 = 30 * 1000;

const PRIOR_WEIGHT: f64 = 0.5;
const FIRST_PRIOR: f64 = 2.0;
const PRIOR_STEP: f64 = 0.2;

/// One finished image transfer's verdict on the route candidate it took.
#[derive(Debug, Clone, PartialEq)]
pub struct ImageRouteSample {
    pub candidate: String,
    pub cost: f64,
    pub failed: bool,
    pub at_ms: i64,
}

impl ImageRouteSample {
    /// Normalises a completed body's transfer time to a 100 KiB image (`NET-04`).
    pub fn load(
        candidate: impl Into<String>,
        headers_us: i64,
        total_us: i64,
        bytes: i64,
        at_ms: i64,
    ) -> Self {
        let headers_s = headers_us as f64 / 1_000_000.0;
        let body_s = (total_us - headers_us) as f64 / 1_000_000.0;
        let denom = bytes.max(16 * 1024) as f64;
        let body = body_s * (100.0 * 1024.0) / denom;
        let cost = (headers_s + body).clamp(0.2, 30.0);
        Self {
            candidate: candidate.into(),
            cost,
            failed: false,
            at_ms,
        }
    }

    pub fn failure(candidate: impl Into<String>, at_ms: i64) -> Self {
        Self {
            candidate: candidate.into(),
            cost: FAILURE_COST,
            failed: true,
            at_ms,
        }
    }
}

/// Persisted/snapshotted score for one route candidate on a network identity.
#[derive(Debug, Clone, PartialEq)]
pub struct ImageRouteScore {
    pub cost: f64,
    pub weight: f64,
    pub failure_share: f64,
    pub at_ms: i64,
    pub serves_ranges: bool,
}

#[derive(Debug, Clone)]
struct Tally {
    weight: f64,
    weighted_cost: f64,
    weighted_failures: f64,
    decayed_at_ms: Option<i64>,
    last_sample_ms: Option<i64>,
    prior: Option<f64>,
    place: Option<f64>,
    serves_ranges: bool,
}

impl Default for Tally {
    fn default() -> Self {
        Self {
            weight: 0.0,
            weighted_cost: 0.0,
            weighted_failures: 0.0,
            decayed_at_ms: None,
            last_sample_ms: None,
            prior: None,
            place: None,
            serves_ranges: true,
        }
    }
}

impl Tally {
    fn decay_to(&mut self, now_ms: i64) {
        let since = self.decayed_at_ms;
        self.decayed_at_ms = Some(now_ms);
        if let Some(prev) = since {
            if now_ms > prev {
                self.scale(decay(now_ms - prev));
            }
        }
    }

    fn scale(&mut self, factor: f64) {
        self.weight *= factor;
        self.weighted_cost *= factor;
        self.weighted_failures *= factor;
    }

    fn weight_at(&mut self, now_ms: i64) -> f64 {
        self.decay_to(now_ms);
        self.weight
    }

    fn cost(&mut self, prior: f64, now_ms: i64) -> f64 {
        self.decay_to(now_ms);
        (self.weighted_cost + PRIOR_WEIGHT * prior) / (self.weight + PRIOR_WEIGHT)
    }

    fn failure_share_at(&mut self, now_ms: i64) -> f64 {
        self.decay_to(now_ms);
        if self.weight == 0.0 {
            0.0
        } else {
            self.weighted_failures / self.weight
        }
    }
}

/// Learns which route loads Pixiv's images best on one network (`NET-04`).
#[derive(Debug, Default)]
pub struct ImageRouteScores {
    tallies: HashMap<String, Tally>,
    chosen: Option<String>,
    exploring: Option<String>,
    exploring_since_ms: Option<i64>,
}

impl ImageRouteScores {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn chosen(&self) -> Option<&str> {
        self.chosen.as_deref()
    }

    /// Orders `candidates` by expected cost with 15% switch hysteresis and
    /// optional single-slot background exploration.
    pub fn order(&mut self, candidates: &[String], background: bool, now_ms: i64) -> Vec<String> {
        if candidates.is_empty() {
            return Vec::new();
        }
        let mut costs = HashMap::with_capacity(candidates.len());
        for (place, candidate) in candidates.iter().enumerate() {
            let cost = self.cost_of(candidate, place, now_ms);
            costs.insert(candidate.as_str(), cost);
        }

        let mut ranked_indices: Vec<usize> = (0..candidates.len()).collect();
        ranked_indices.sort_by(|&a, &b| {
            let ca = costs[candidates[a].as_str()];
            let cb = costs[candidates[b].as_str()];
            ca.total_cmp(&cb).then_with(|| a.cmp(&b))
        });
        let mut ranked: Vec<String> = ranked_indices
            .into_iter()
            .map(|i| candidates[i].clone())
            .collect();

        if let Some(current) = self.chosen.clone() {
            if let Some(&current_cost) = costs.get(current.as_str()) {
                let best_cost = costs[ranked[0].as_str()];
                if best_cost > current_cost * SWITCH_RATIO {
                    if let Some(pos) = ranked.iter().position(|c| c == &current) {
                        ranked.remove(pos);
                        ranked.insert(0, current);
                    }
                }
            }
        }
        self.chosen = Some(ranked[0].clone());

        if background {
            if let Some(explore) = self.pick_explore_candidate(&ranked[1..], now_ms) {
                self.exploring = Some(explore.clone());
                self.exploring_since_ms = Some(now_ms);
                if let Some(pos) = ranked.iter().position(|c| c == &explore) {
                    ranked.remove(pos);
                    ranked.insert(0, explore);
                }
            }
        }
        ranked
    }

    pub fn record(&mut self, sample: &ImageRouteSample, now_ms: i64) {
        let tally = self.tallies.entry(sample.candidate.clone()).or_default();
        tally.decay_to(now_ms);
        tally.weight += 1.0;
        tally.weighted_cost += sample.cost;
        if sample.failed {
            tally.weighted_failures += 1.0;
        }
        tally.last_sample_ms = Some(sample.at_ms);
        if tally.weight > MAX_WEIGHT {
            tally.scale(MAX_WEIGHT / tally.weight);
        }
        self.release(&sample.candidate);
    }

    pub fn release(&mut self, candidate: &str) {
        if self.exploring.as_deref() == Some(candidate) {
            self.exploring = None;
        }
    }

    pub fn note_ranges(&mut self, candidate: &str, served: bool) {
        self.tallies
            .entry(candidate.to_owned())
            .or_default()
            .serves_ranges = served;
    }

    pub fn serves_ranges(&self, candidate: &str) -> bool {
        self.tallies
            .get(candidate)
            .map(|t| t.serves_ranges)
            .unwrap_or(true)
    }

    pub fn snapshot(&mut self, now_ms: i64) -> BTreeMap<String, ImageRouteScore> {
        let mut out = BTreeMap::new();
        for (candidate, tally) in &mut self.tallies {
            if tally.last_sample_ms.is_some() || !tally.serves_ranges {
                let prior = tally.prior.or(tally.place).unwrap_or(FIRST_PRIOR);
                let cost = tally.cost(prior, now_ms);
                let weight = tally.weight_at(now_ms);
                let failure_share = tally.failure_share_at(now_ms);
                out.insert(
                    candidate.clone(),
                    ImageRouteScore {
                        cost,
                        weight,
                        failure_share,
                        at_ms: tally.last_sample_ms.unwrap_or(now_ms),
                        serves_ranges: tally.serves_ranges,
                    },
                );
            }
        }
        out
    }

    pub fn seed(&mut self, scores: &[(String, ImageRouteScore)], now_ms: i64) {
        for (candidate, score) in scores {
            let tally = self.tallies.entry(candidate.clone()).or_default();
            tally.decay_to(now_ms);
            let age_ms = (now_ms - score.at_ms).max(0);
            let weight = score.weight * decay(age_ms);
            tally.weight += weight;
            tally.weighted_cost += score.cost * weight;
            tally.weighted_failures += score.failure_share * weight;
            if tally.prior.is_none() && score.weight > 0.0 {
                tally.prior = Some(score.cost);
            }
            tally.serves_ranges = tally.serves_ranges && score.serves_ranges;
            if tally.last_sample_ms.is_none_or(|last| score.at_ms > last) {
                tally.last_sample_ms = Some(score.at_ms);
            }
            if tally.weight > MAX_WEIGHT {
                tally.scale(MAX_WEIGHT / tally.weight);
            }
        }
    }

    fn cost_of(&mut self, candidate: &str, place: usize, now_ms: i64) -> f64 {
        let fallback = FIRST_PRIOR + PRIOR_STEP * (place as f64);
        let Some(tally) = self.tallies.get_mut(candidate) else {
            return fallback;
        };
        tally.place = Some(fallback);
        let prior = tally.prior.unwrap_or(fallback);
        tally.cost(prior, now_ms)
    }

    fn pick_explore_candidate(&mut self, others: &[String], now_ms: i64) -> Option<String> {
        if self.exploring.is_some() {
            if let Some(since) = self.exploring_since_ms {
                if now_ms - since < EXPLORE_LEASE_MS {
                    return None;
                }
            }
        }
        self.exploring = None;
        let mut stalest: Option<&str> = None;
        let mut stalest_at_ms: Option<i64> = None;
        for candidate in others {
            let last = self.tallies.get(candidate).and_then(|t| t.last_sample_ms);
            let Some(last_ms) = last else {
                return Some(candidate.clone());
            };
            if now_ms - last_ms < EXPLORE_AFTER_MS {
                continue;
            }
            if stalest_at_ms.is_none_or(|prev| last_ms < prev) {
                stalest = Some(candidate.as_str());
                stalest_at_ms = Some(last_ms);
            }
        }
        stalest.map(str::to_owned)
    }
}

fn decay(age_ms: i64) -> f64 {
    0.5_f64.powf(age_ms as f64 / HALF_LIFE_MS as f64)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn s(v: &str) -> String {
        v.to_owned()
    }

    #[test]
    fn hysteresis_requires_15_percent_lower_cost_to_switch() {
        let now = 1_793_664_000_000_i64;
        for (cost, expected) in [(0.9, "a"), (0.84, "b")] {
            let mut board = ImageRouteScores::new();
            board.seed(
                &[
                    (
                        s("a"),
                        ImageRouteScore {
                            cost: 1.0,
                            weight: MAX_WEIGHT,
                            failure_share: 0.0,
                            at_ms: now,
                            serves_ranges: true,
                        },
                    ),
                    (
                        s("b"),
                        ImageRouteScore {
                            cost,
                            weight: MAX_WEIGHT,
                            failure_share: 0.0,
                            at_ms: now,
                            serves_ranges: true,
                        },
                    ),
                ],
                now,
            );
            board.order(&[s("a")], false, now);
            let ordered = board.order(&[s("a"), s("b")], false, now);
            assert_eq!(ordered[0], expected, "cost={cost}");
        }
    }

    #[test]
    fn background_explores_one_stale_candidate_at_a_time_with_lease() {
        let candidates = vec![s("f1"), s("f2"), s("seed"), s("origin")];
        let mut now = 1_793_664_000_000_i64;
        let mut board = ImageRouteScores::new();

        let slow = |board: &mut ImageRouteScores, c: &str, now: i64| {
            board.record(
                &ImageRouteSample::load(c, 300_000, 3_000_000, 100 * 1024, now),
                now,
            );
        };

        assert_eq!(board.order(&candidates, false, now), candidates);
        assert_eq!(board.order(&candidates, true, now)[0], "f2");
        assert_eq!(board.order(&candidates, true, now)[0], "f1");
        assert_eq!(board.order(&candidates, false, now)[0], "f1");

        slow(&mut board, "f2", now);
        assert_eq!(board.order(&candidates, true, now)[0], "seed");

        now += EXPLORE_LEASE_MS;
        assert_eq!(board.order(&candidates, true, now)[0], "seed");

        slow(&mut board, "seed", now);
        slow(&mut board, "origin", now);
        slow(&mut board, "f1", now);
        assert_eq!(board.order(&candidates, true, now)[0], "f1");

        now += EXPLORE_AFTER_MS;
        assert_eq!(board.order(&candidates, true, now)[0], "f2");
    }

    #[test]
    fn snapshot_seeds_next_visit_after_full_day_decay() {
        let candidates = vec![s("f1"), s("f2"), s("seed"), s("origin")];
        let mut now = 1_793_664_000_000_i64;
        let mut board = ImageRouteScores::new();
        for i in 0..30 {
            let bg = i % 3 == 2;
            let picked = board.order(&candidates, bg, now)[0].clone();
            if picked == "f1" || picked == "f2" {
                board.record(&ImageRouteSample::failure(&picked, now), now);
            } else {
                board.record(
                    &ImageRouteSample::load(&picked, 300_000, 700_000, 100 * 1024, now),
                    now,
                );
            }
            now += 10_000;
        }
        board.note_ranges("seed", false);
        let snap: Vec<(String, ImageRouteScore)> = board.snapshot(now).into_iter().collect();
        let chosen = board.chosen().unwrap().to_owned();

        let later = now + 24 * 60 * 60 * 1000;
        let mut next = ImageRouteScores::new();
        next.seed(&snap, later);
        assert_eq!(next.order(&candidates, false, later)[0], chosen);
        assert!(!next.serves_ranges("seed"));
        assert!(next.serves_ranges("origin"));
    }
}
