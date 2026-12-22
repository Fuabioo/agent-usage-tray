//! The normalized usage model shared by every agent.

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

/// What an agent reports. Either window may be absent: some plans have no session limit.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Usage {
    /// The multi-day limit that is paced over work days.
    pub week: Option<Window>,
    /// The short rolling limit.
    pub session: Option<Window>,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Window {
    /// Percent used, 0 to 100 and beyond.
    pub used_pct: f64,
    /// When the window resets, if the agent says so.
    pub resets_at: Option<DateTime<Utc>>,
}

impl Usage {
    /// Whether either window reset after `read_at`, which makes its percentage obsolete.
    pub fn reset_since(&self, read_at: DateTime<Utc>, now: DateTime<Utc>) -> bool {
        [self.week, self.session]
            .into_iter()
            .flatten()
            .filter_map(|w| w.resets_at)
            .any(|reset| reset > read_at && reset <= now)
    }
}
