//! One account's reading: from the last minute, from the source, or the last good one.

use std::path::Path;

use agent_usage_core::{Account, Provider, Trend, Usage, UsageError};
use chrono::{DateTime, Duration, Utc};

use crate::backoff;
use crate::store::Store;

/// How long a reading is reused instead of asking the source again.
const REUSE_SECS: i64 = 60;

#[derive(Debug, Clone, PartialEq)]
pub enum Reading {
    /// Read within the last minute.
    Live {
        usage: Usage,
        read_at: DateTime<Utc>,
        trend: Option<Trend>,
    },
    /// The source did not answer; these are the last known numbers.
    Cached {
        usage: Usage,
        read_at: DateTime<Utc>,
        cause: UsageError,
    },
    /// No numbers at all.
    None(UsageError),
}

/// Read `account`. `fresh` skips the one-minute reuse; a rate-limit backoff still applies.
pub fn refresh(
    account: &Account,
    provider: &dyn Provider,
    cache_dir: &Path,
    fresh: bool,
    now: DateTime<Utc>,
) -> Reading {
    let store = Store::new(cache_dir, account);
    if account.own_dir {
        store.adopt(account.agent.id);
    }
    let last = store.reading(now);

    if let Some(last) = last.clone().filter(|_| !fresh) {
        let recent = now - last.read_at < Duration::seconds(REUSE_SECS);
        if recent && !last.usage.reset_since(last.read_at, now) {
            // The same reading again adds nothing to the history, and would flatten the burn rate.
            let trend = trend(&store, &last.usage, None, now);
            return Reading::Live {
                usage: last.usage,
                read_at: last.read_at,
                trend,
            };
        }
    }

    match backoff::guarded(&store.backoff_path(), now, || provider.fetch(&account.dir)) {
        Ok(usage) => {
            store.keep_reading(now, &usage);
            let trend = trend(&store, &usage, Some(now), now);
            Reading::Live {
                usage,
                read_at: now,
                trend,
            }
        }
        Err(cause) if cause.is_transient() => match last {
            Some(last) => Reading::Cached {
                usage: last.usage,
                read_at: last.read_at,
                cause,
            },
            None => Reading::None(cause),
        },
        Err(cause) => {
            if matches!(cause, UsageError::SignedOut | UsageError::Unauthorized) {
                // The next login in this folder may be someone else's.
                store.drop_reading();
            }
            Reading::None(cause)
        }
    }
}

/// What the history says about the week, after appending this reading when it is new.
fn trend(
    store: &Store,
    usage: &Usage,
    record_at: Option<DateTime<Utc>>,
    now: DateTime<Utc>,
) -> Option<Trend> {
    let week = usage.week?;
    let mut history = store.history();
    if let Some(at) = record_at {
        history.record(at, week.used_pct, week.resets_at);
        store.keep_history(&history);
    }
    history.trend(now, week.used_pct, week.resets_at)
}
