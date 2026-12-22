//! Numbers and times as short English, shared by the text output and the JSON `summary`.

use std::fmt::Display;

use agent_usage_core::time::format_duration;
use agent_usage_core::{Assessment, NearKind, PaceColor, Today, Usage, UsageError, WorkDays};
use chrono::{DateTime, Duration, TimeZone, Utc};

/// The moment of the run and the timezone times are written in.
pub struct Clock<'a, Tz: TimeZone> {
    pub now: DateTime<Utc>,
    pub tz: &'a Tz,
}

impl<Tz: TimeZone> Clock<'_, Tz>
where
    Tz::Offset: Display,
{
    fn is_today(&self, at: DateTime<Utc>) -> bool {
        at.with_timezone(self.tz).date_naive() == self.now.with_timezone(self.tz).date_naive()
    }

    fn format(&self, at: DateTime<Utc>, pattern: &str) -> String {
        at.with_timezone(self.tz).format(pattern).to_string()
    }

    /// `1:15 am`, with the day when it is not today.
    pub fn short(&self, at: DateTime<Utc>) -> String {
        if self.is_today(at) {
            self.format(at, "%-I:%M %P")
        } else {
            self.format(at, "%a %-d %b %-I:%M %P")
        }
    }

    /// A projected time, which is only good to the day: `Tue`, or the hour when it is today.
    pub fn about(&self, at: DateTime<Utc>) -> String {
        self.format(at, if self.is_today(at) { "%-I %P" } else { "%a" })
    }

    /// `Thu 24 Dec 8:00 pm, in 3d 2h`.
    pub fn reset(&self, at: DateTime<Utc>) -> String {
        let when = self.format(at, "%a %-d %b %-I:%M %P");
        if at <= self.now {
            format!("{when}, already passed")
        } else {
            format!("{when}, in {}", format_duration(at - self.now))
        }
    }
}

/// A used percentage as a whole number. Reaches 100 only when the limit is really used up.
pub fn used(pct: f64) -> i64 {
    if pct < 100.0 {
        pct.round().min(99.0) as i64
    } else {
        pct.round() as i64
    }
}

/// A distance from the pace line, never rounded away to nothing.
pub fn distance(pct: f64) -> String {
    let pct = pct.abs();
    if pct > 0.0 && pct < 0.5 {
        "<1%".into()
    } else {
        format!("{}%", pct.round())
    }
}

pub fn rate(pct_per_day: f64) -> String {
    format!("{}%", pct_per_day.round())
}

pub fn headroom(today: Option<&Today>, work_days: WorkDays) -> String {
    let Some(left) = today.map(|t| t.left_pct) else {
        return "No weekly limit reported".into();
    };
    if left > 0.0 {
        let days = left / work_days.daily_budget();
        format!(
            "{} of the week under today's pace, about {days:.1} days of budget",
            distance(left)
        )
    } else if left < 0.0 {
        format!("{} of the week past today's pace", distance(left))
    } else {
        "Nothing left of today's budget".into()
    }
}

/// Which limit is used up and until when.
pub fn used_up<Tz: TimeZone>(usage: &Usage, clock: &Clock<Tz>) -> String
where
    Tz::Offset: Display,
{
    let full = |w: &agent_usage_core::Window| w.used_pct >= 100.0;
    let (what, window) = match usage.week.filter(full) {
        Some(week) => ("Week", Some(week)),
        None => ("Session", usage.session),
    };
    match window.and_then(|w| w.resets_at) {
        Some(at) if what == "Session" => format!(
            "{what} used up, resets {}, in {}",
            clock.short(at),
            format_duration(at - clock.now)
        ),
        Some(at) => format!("{what} used up, resets {}", clock.reset(at)),
        None => format!("{what} used up, reset time unknown"),
    }
}

/// The near-term window, when it is red and so a reason for the verdict.
pub fn near_note<Tz: TimeZone>(judged: &Assessment, clock: &Clock<Tz>) -> Option<String>
where
    Tz::Offset: Display,
{
    let near = judged.near.filter(|n| n.pace == PaceColor::Red)?;
    let pct = used(near.used_pct);
    Some(match (near.kind, near.resets_at) {
        (NearKind::Last5h, _) => format!("{pct}% of the week used in the last 5h"),
        (NearKind::Session, Some(at)) => {
            format!("session {pct}% used, resets {}", clock.short(at))
        }
        (NearKind::Session, None) => format!("session {pct}% used"),
    })
}

/// When a source that asked for `secs` of quiet is asked again, at most a day away.
pub fn retry_at(secs: u64, now: DateTime<Utc>) -> DateTime<Utc> {
    now + Duration::seconds(i64::try_from(secs).unwrap_or(0).min(86_400))
}

/// Why there is no live reading, to follow a colon.
pub fn cause<Tz: TimeZone>(cause: &UsageError, clock: &Clock<Tz>) -> String
where
    Tz::Offset: Display,
{
    match cause {
        UsageError::RateLimited(secs) => {
            format!(
                "rate limited, next try {}",
                clock.short(retry_at(*secs, clock.now))
            )
        }
        UsageError::Network(_) => "network error".into(),
        UsageError::Parse(_) => "unexpected answer".into(),
        other => {
            let text = other.to_string();
            let mut chars = text.chars();
            chars.next().map_or(String::new(), |first| {
                first.to_lowercase().chain(chars).collect()
            })
        }
    }
}

/// `text` with a capital first letter.
pub fn sentence(text: &str) -> String {
    agent_usage_core::config::capitalize(text)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rounding_never_claims_an_unreached_limit() {
        assert_eq!(used(99.7), 99);
        assert_eq!(used(100.0), 100);
        assert_eq!(used(41.6), 42);
        assert_eq!(distance(0.2), "<1%");
        assert_eq!(distance(-4.8), "5%");
        assert_eq!(distance(0.0), "0%");
    }

    #[test]
    fn times_name_the_day_only_when_it_is_not_today() {
        let now = Utc.with_ymd_and_hms(2026, 12, 21, 17, 10, 0).unwrap();
        let clock = Clock { now, tz: &Utc };
        assert_eq!(clock.short(now), "5:10 pm");
        assert_eq!(clock.short(now - Duration::days(1)), "Sun 20 Dec 5:10 pm");
        assert_eq!(clock.about(now + Duration::hours(2)), "7 pm");
        assert_eq!(clock.about(now + Duration::hours(20)), "Tue");
        assert_eq!(
            clock.reset(now - Duration::hours(1)),
            "Mon 21 Dec 4:10 pm, already passed"
        );
    }
}
