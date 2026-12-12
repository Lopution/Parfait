//! Per-account HTTP 429 read cooldown tracking (`NET-09`).

use std::collections::HashMap;

/// Default read cooldown after a 429 without a valid `Retry-After` header.
pub const DEFAULT_RATE_LIMIT_COOLDOWN_MS: i64 = 10_000;

/// Upper bound on server-supplied `Retry-After` waits.
pub const MAX_RATE_LIMIT_COOLDOWN_MS: i64 = 120_000;

/// Parses an integer-seconds `Retry-After` header into milliseconds.
pub fn parse_retry_after_ms(header_value: &str) -> Option<i64> {
    let seconds = header_value.trim().parse::<i64>().ok()?;
    seconds.checked_mul(1000)
}

/// Scoped per-account read cooldown tracker (`NET-09`): reads wait out the
/// cooldown while writes proceed uninterrupted.
#[derive(Debug, Default)]
pub struct RateLimitCooldowns {
    resume_at_ms_by_account: HashMap<String, i64>,
}

impl RateLimitCooldowns {
    pub fn new() -> Self {
        Self::default()
    }

    /// Remaining cooldown in milliseconds for `account_id`, or `None` if reads may proceed.
    pub fn remaining_read_cooldown_ms(&mut self, account_id: &str, now_ms: i64) -> Option<i64> {
        let resume_at = *self.resume_at_ms_by_account.get(account_id)?;
        let remaining = resume_at - now_ms;
        if remaining > 0 {
            Some(remaining)
        } else {
            self.resume_at_ms_by_account.remove(account_id);
            None
        }
    }

    /// Records a 429 response for `account_id`, extending its read cooldown if needed.
    pub fn record_429(&mut self, account_id: &str, retry_after_ms: Option<i64>, now_ms: i64) {
        self.resume_at_ms_by_account
            .retain(|_, &mut until| until > now_ms);
        let wait_ms = match retry_after_ms {
            None => DEFAULT_RATE_LIMIT_COOLDOWN_MS,
            Some(v) if v > MAX_RATE_LIMIT_COOLDOWN_MS => MAX_RATE_LIMIT_COOLDOWN_MS,
            Some(v) => v,
        };
        if wait_ms <= 0 {
            return;
        }
        let resume_at = now_ms.saturating_add(wait_ms);
        let entry = self
            .resume_at_ms_by_account
            .entry(account_id.to_owned())
            .or_insert(resume_at);
        if resume_at > *entry {
            *entry = resume_at;
        }
    }

    /// Clears any active 429 read cooldown for `account_id` (e.g. on account removal).
    pub fn clear_account(&mut self, account_id: &str) {
        self.resume_at_ms_by_account.remove(account_id);
    }

    /// Clears all per-account 429 read cooldowns.
    pub fn clear_all(&mut self) {
        self.resume_at_ms_by_account.clear();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cooldowns_scope_per_account_clamp_and_expire() {
        let mut tracker = RateLimitCooldowns::new();
        let t0 = 1_000_000;
        tracker.record_429("acc-a", None, t0);
        assert_eq!(
            tracker.remaining_read_cooldown_ms("acc-a", t0 + 1_000),
            Some(9_000)
        );
        assert_eq!(
            tracker.remaining_read_cooldown_ms("acc-b", t0 + 1_000),
            None
        );
        assert_eq!(
            tracker.remaining_read_cooldown_ms("acc-a", t0 + 10_000),
            None
        );

        // Huge Retry-After clamps at 120s.
        tracker.record_429("acc-a", parse_retry_after_ms("9999"), t0);
        assert_eq!(
            tracker.remaining_read_cooldown_ms("acc-a", t0),
            Some(MAX_RATE_LIMIT_COOLDOWN_MS)
        );

        // Zero/negative wait installs no cooldown.
        tracker.record_429("acc-c", Some(0), t0);
        assert_eq!(tracker.remaining_read_cooldown_ms("acc-c", t0), None);

        // Clearing one account removes only that account's cooldown; clear_all empties all.
        tracker.record_429("acc-a", Some(15_000), t0);
        tracker.record_429("acc-b", Some(15_000), t0);
        tracker.clear_account("acc-a");
        assert_eq!(tracker.remaining_read_cooldown_ms("acc-a", t0), None);
        assert_eq!(
            tracker.remaining_read_cooldown_ms("acc-b", t0),
            Some(15_000)
        );
        tracker.clear_all();
        assert_eq!(tracker.remaining_read_cooldown_ms("acc-b", t0), None);
    }
}
