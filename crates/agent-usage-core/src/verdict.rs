//! The one-word answer to "may I keep going on this account?".

use chrono::{DateTime, TimeZone, Utc};

use crate::budget::WorkDays;
use crate::history::Trend;
use crate::pace::{self, PaceColor};
use crate::schema::Usage;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    /// Inside today's budget.
    Ok,
    /// Up to half a day of budget left, or a red near-term window.
    Tight,
    /// Nothing left of today's budget.
    Over,
    /// Week or session used up until it resets.
    Out,
    /// No live reading; the last known numbers are shown.
    Cached,
    /// No reading at all.
    Error,
}

impl Verdict {
    pub fn tag(self) -> &'static str {
        match self {
            Verdict::Ok => "ok",
            Verdict::Tight => "tight",
            Verdict::Over => "over",
            Verdict::Out => "out",
            Verdict::Cached => "cached",
            Verdict::Error => "error",
        }
    }
}

/// Where the week stands against today's pace.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Today {
    /// Percent of the week still inside today's budget; negative when past it.
    pub left_pct: f64,
    /// Which work day of the cycle this is, from 1.
    pub day: u8,
    pub pace: PaceColor,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NearKind {
    /// The agent's own short rolling limit.
    Session,
    /// Percent of the week used in the last five hours, sampled for agents with no session limit.
    Last5h,
}

/// The near-term window: how hard the account is being used right now.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Near {
    pub kind: NearKind,
    pub used_pct: f64,
    pub resets_at: Option<DateTime<Utc>>,
    pub pace: PaceColor,
}

/// What a live reading means.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Assessment {
    pub verdict: Verdict,
    pub today: Option<Today>,
    pub near: Option<Near>,
}

/// Judge a live reading. A cached one must not come here: its pace is unknown.
pub fn assess<Tz: TimeZone>(
    usage: &Usage,
    trend: Option<&Trend>,
    work_days: WorkDays,
    now: DateTime<Utc>,
    tz: &Tz,
) -> Assessment {
    let daily = work_days.daily_budget();

    let today = usage.week.map(|week| {
        // With no reset time the day is unknown, so only the first day's budget is granted.
        let day = week
            .resets_at
            .map_or(1, |reset| pace::work_day(reset, now, work_days, tz));
        let left_pct = f64::from(day) * daily - week.used_pct;
        Today {
            left_pct,
            day,
            pace: pace::headroom_color(left_pct, daily),
        }
    });

    let near = match (usage.session, trend.and_then(|t| t.recent)) {
        (Some(session), _) => Some(Near {
            kind: NearKind::Session,
            used_pct: session.used_pct,
            resets_at: session.resets_at,
            pace: pace::session_color(session.used_pct),
        }),
        (None, Some(burst)) => Some(Near {
            kind: NearKind::Last5h,
            used_pct: burst.used_pct,
            resets_at: None,
            pace: pace::burst_color(burst.used_pct, daily),
        }),
        (None, None) => None,
    };

    let used_up = [usage.week, usage.session]
        .into_iter()
        .flatten()
        .any(|w| w.used_pct >= 100.0);
    let left = today.map(|t| t.left_pct);

    let verdict = if used_up {
        Verdict::Out
    } else if left.is_some_and(|l| l <= 0.0) {
        Verdict::Over
    } else if left.is_some_and(|l| l <= 0.5 * daily)
        || near.is_some_and(|n| n.pace == PaceColor::Red)
    {
        Verdict::Tight
    } else {
        Verdict::Ok
    };

    Assessment {
        verdict,
        today,
        near,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::history::Burst;
    use crate::schema::Window;
    use chrono::Duration;

    /// Monday 21 December 2026, 5:10 pm at UTC-6.
    fn now() -> DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 12, 21, 23, 10, 0).unwrap()
    }

    fn week(used_pct: f64) -> Option<Window> {
        // Day 2 of 4, so 50 points are open today.
        let resets_at = Utc.with_ymd_and_hms(2026, 12, 26, 18, 5, 0).unwrap();
        Some(Window {
            used_pct,
            resets_at: Some(resets_at),
        })
    }

    fn session(used_pct: f64) -> Option<Window> {
        Some(Window {
            used_pct,
            resets_at: Some(now() + Duration::hours(2)),
        })
    }

    fn burst(used_pct: f64) -> Trend {
        Trend {
            burn_per_day: None,
            measured_over: None,
            exhausts_at: None,
            exhausts_before_reset: false,
            recent: Some(Burst {
                used_pct,
                span: Duration::hours(5),
            }),
        }
    }

    fn judge(week: Option<Window>, session: Option<Window>, trend: Option<Trend>) -> Assessment {
        assess(
            &Usage { week, session },
            trend.as_ref(),
            WorkDays::new(4).unwrap(),
            now(),
            &chrono::FixedOffset::west_opt(6 * 3600).unwrap(),
        )
    }

    fn week_verdict(used_pct: f64) -> Verdict {
        judge(week(used_pct), None, None).verdict
    }

    #[test]
    fn today_is_what_the_elapsed_work_days_allow_minus_what_is_used() {
        let today = judge(week(55.0), None, None).today.unwrap();
        assert_eq!((today.day, today.left_pct), (2, -5.0));
        assert_eq!(today.pace, PaceColor::Red);
    }

    #[test]
    fn budget_boundaries() {
        assert_eq!(week_verdict(37.4), Verdict::Ok);
        // Exactly half a day's budget left is already tight.
        assert_eq!(week_verdict(37.5), Verdict::Tight);
        // A quarter of a day left is a red pace, but budget remains.
        assert_eq!(week_verdict(45.0), Verdict::Tight);
        assert_eq!(week_verdict(49.9), Verdict::Tight);
        assert_eq!(week_verdict(50.0), Verdict::Over);
        assert_eq!(week_verdict(99.9), Verdict::Over);
        assert_eq!(week_verdict(100.0), Verdict::Out);
        assert_eq!(week_verdict(120.0), Verdict::Out);
    }

    #[test]
    fn session_boundaries() {
        let verdict = |used| judge(week(0.0), session(used), None).verdict;
        assert_eq!(verdict(80.0), Verdict::Ok);
        assert_eq!(verdict(80.1), Verdict::Tight);
        assert_eq!(verdict(99.9), Verdict::Tight);
        assert_eq!(verdict(100.0), Verdict::Out);
    }

    #[test]
    fn a_days_budget_in_five_hours_is_tight() {
        let verdict = |used| judge(week(20.0), None, Some(burst(used))).verdict;
        assert_eq!(verdict(24.9), Verdict::Ok);
        assert_eq!(verdict(25.0), Verdict::Tight);
    }

    #[test]
    fn the_first_match_wins() {
        // Over on the week outranks a red session; a used-up session outranks being over.
        assert_eq!(
            judge(week(60.0), session(90.0), None).verdict,
            Verdict::Over
        );
        assert_eq!(
            judge(week(60.0), session(100.0), None).verdict,
            Verdict::Out
        );
    }

    #[test]
    fn a_session_limit_takes_the_place_of_the_sampled_burst() {
        let near = judge(week(0.0), session(10.0), Some(burst(90.0)))
            .near
            .unwrap();
        assert_eq!((near.kind, near.used_pct), (NearKind::Session, 10.0));
    }

    #[test]
    fn a_missing_session_is_normal() {
        let got = judge(week(10.0), None, None);
        assert_eq!((got.verdict, got.near), (Verdict::Ok, None));
    }

    #[test]
    fn an_unknown_reset_grants_only_one_day() {
        let used = |used_pct| {
            let week = Window {
                used_pct,
                resets_at: None,
            };
            judge(Some(week), None, None).verdict
        };
        assert_eq!(used(0.0), Verdict::Ok);
        assert_eq!(used(30.0), Verdict::Over);
    }
}
