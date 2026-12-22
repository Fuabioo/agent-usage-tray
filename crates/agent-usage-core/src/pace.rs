//! Pace: how a reading compares with where it should be by now.
//!
//! The week is judged by **today's headroom**, the budget opened so far minus what is used. Short
//! windows are too brief to budget by day and use fixed thresholds.

use chrono::{DateTime, Datelike, TimeZone, Utc, Weekday};

use crate::budget::WorkDays;

const CYCLE_LENGTH: i64 = 7;

/// Surplus = a day or more banked, Green = on track, Yellow = close to the line, Red = at or over.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PaceColor {
    Surplus,
    Green,
    Yellow,
    Red,
}

impl PaceColor {
    /// Lowercase tag for the JSON contract.
    pub fn tag(self) -> &'static str {
        match self {
            PaceColor::Surplus => "surplus",
            PaceColor::Green => "green",
            PaceColor::Yellow => "yellow",
            PaceColor::Red => "red",
        }
    }
}

/// Color for `left`, the percent of the week still inside today's budget. Thresholds are fractions
/// of one day's budget, so they scale with the work days:
///
/// - **Surplus**: two days' budget or more, i.e. a full day banked.
/// - **Green**: more than half a day.
/// - **Yellow**: more than a quarter of a day.
/// - **Red**: a quarter of a day or less, or already over.
pub fn headroom_color(left: f64, daily_budget: f64) -> PaceColor {
    if left >= 2.0 * daily_budget {
        PaceColor::Surplus
    } else if left > 0.5 * daily_budget {
        PaceColor::Green
    } else if left > 0.25 * daily_budget {
        PaceColor::Yellow
    } else {
        PaceColor::Red
    }
}

/// Color for a short rolling window: up to 50 Green, up to 80 Yellow, else Red.
pub fn session_color(used_pct: f64) -> PaceColor {
    if used_pct <= 50.0 {
        PaceColor::Green
    } else if used_pct <= 80.0 {
        PaceColor::Yellow
    } else {
        PaceColor::Red
    }
}

/// Color for the burst: how much of the week went in the last few hours (see [`crate::history`]).
///
/// Measured against one day's budget rather than what is left, so it warns on speed. A whole day's
/// budget in one burst is Red however much of the week remains.
pub fn burst_color(burst_pct: f64, daily_budget: f64) -> PaceColor {
    if burst_pct >= daily_budget {
        PaceColor::Red
    } else if burst_pct >= 0.5 * daily_budget {
        PaceColor::Yellow
    } else {
        PaceColor::Green
    }
}

/// Which work day of the cycle `now` falls on, from 1, counted in the timezone `tz`.
///
/// The cycle starts at `resets_at - 7 days` and is divided into reset-aligned 24h periods. Each
/// period is attributed to the calendar day its working hours fall on, approximated by the date 12h
/// into the period, so an evening reset maps a period to the *next* day's work and a morning reset
/// to the same day. For up to 5 work days only Mon-Fri periods count; above that every period
/// counts. The current (partial) period is included. Clamped to `[1, work_days]`.
///
/// Example: a reset Monday 8 pm means the cycle's first period (Mon 8 pm to Tue 8 pm) is
/// *Tuesday's* work day, and the next Monday (its 9-5 is before the next 8 pm reset) is the
/// cycle's 5th work day, so Friday reads as day 4 of 5, not 5.
pub fn work_day<Tz: TimeZone>(
    resets_at: DateTime<Utc>,
    now: DateTime<Utc>,
    work_days: WorkDays,
    tz: &Tz,
) -> u8 {
    let work_days = work_days.get();
    let cycle_start = resets_at - chrono::Duration::days(CYCLE_LENGTH);
    if now <= cycle_start {
        return 1;
    }

    let total_periods = ((now - cycle_start).num_days() + 1).clamp(1, CYCLE_LENGTH);

    let mut count: u8 = 0;
    for i in 0..total_periods {
        // The calendar day a reset-period's working hours fall on (period start + 12h).
        let day = (cycle_start + chrono::Duration::days(i) + chrono::Duration::hours(12))
            .with_timezone(tz)
            .date_naive();
        let weekend = matches!(day.weekday(), Weekday::Sat | Weekday::Sun);
        if work_days > 5 || !weekend {
            count = count.saturating_add(1);
        }
    }

    count.clamp(1, work_days)
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::{FixedOffset, TimeZone};

    fn utc(y: i32, m: u32, d: u32, h: u32, min: u32) -> DateTime<Utc> {
        Utc.with_ymd_and_hms(y, m, d, h, min, 0).unwrap()
    }

    fn wpc(
        used: f64,
        daily: f64,
        days: u8,
        resets: DateTime<Utc>,
        now: DateTime<Utc>,
    ) -> PaceColor {
        headroom_color(f64::from(wde(resets, now, days)) * daily - used, daily)
    }
    fn wde(resets: DateTime<Utc>, now: DateTime<Utc>, days: u8) -> u8 {
        work_day(resets, now, WorkDays::new(days.into()).unwrap(), &Utc)
    }

    #[test]
    fn day1_zero_is_green() {
        let now = utc(2024, 3, 7, 12, 0);
        let resets = utc(2024, 3, 14, 9, 0);
        assert_eq!(wpc(0.0, 20.0, 5, resets, now), PaceColor::Green);
    }

    #[test]
    fn day1_over_ceiling_is_red() {
        let now = utc(2024, 3, 7, 12, 0);
        let resets = utc(2024, 3, 14, 9, 0);
        assert_eq!(wpc(22.0, 20.0, 5, resets, now), PaceColor::Red);
    }

    // Cycle: resets Thu Mar 14 09:00, started Thu Mar 7. Tue Mar 12 = work day 4 (Thu, Fri,
    // Mon, Tue), so ceiling = 4 * 20 = 80.
    #[test]
    fn day4_a_full_day_under_pace_is_green() {
        let now = utc(2024, 3, 12, 12, 0); // work day 4
        let resets = utc(2024, 3, 14, 9, 0);
        // 60% used = exactly day-3's ceiling; a whole day's budget (20%) still available.
        assert_eq!(
            wpc(60.0, 20.0, 5, resets, now),
            PaceColor::Green,
            "a full day under pace must be green, not a warning"
        );
        // Still green with more than half a day's budget left (remaining 15 > 0.5*20).
        assert_eq!(wpc(65.0, 20.0, 5, resets, now), PaceColor::Green);
    }

    #[test]
    fn way_under_pace_is_surplus() {
        let now = utc(2024, 3, 12, 12, 0); // work day 4, ceiling 80
        let resets = utc(2024, 3, 14, 9, 0);
        // 5% used at day 4 -> remaining 75 (≥ 2 days banked) -> surplus.
        assert_eq!(wpc(5.0, 20.0, 5, resets, now), PaceColor::Surplus);
        // Exactly one full day ahead (remaining 40 = 2*daily) -> surplus.
        assert_eq!(wpc(40.0, 20.0, 5, resets, now), PaceColor::Surplus);
        // Just under one day ahead (remaining 39) -> green, not surplus.
        assert_eq!(wpc(41.0, 20.0, 5, resets, now), PaceColor::Green);
    }

    #[test]
    fn day4_color_bands() {
        let now = utc(2024, 3, 12, 12, 0); // work day 4, ceiling 80
        let resets = utc(2024, 3, 14, 9, 0);
        // remaining 8 (between a quarter and half a day) -> yellow.
        assert_eq!(wpc(72.0, 20.0, 5, resets, now), PaceColor::Yellow);
        // remaining 5 (a quarter day's budget or less, "5% left") -> red.
        assert_eq!(wpc(75.0, 20.0, 5, resets, now), PaceColor::Red);
        // At/over the ceiling -> red.
        assert_eq!(wpc(80.0, 20.0, 5, resets, now), PaceColor::Red);
        assert_eq!(wpc(85.0, 20.0, 5, resets, now), PaceColor::Red);
    }

    #[test]
    fn session_thresholds() {
        assert_eq!(session_color(50.0), PaceColor::Green);
        assert_eq!(session_color(51.0), PaceColor::Yellow);
        assert_eq!(session_color(80.0), PaceColor::Yellow);
        assert_eq!(session_color(81.0), PaceColor::Red);
    }

    #[test]
    fn burst_thresholds_scale_with_the_daily_budget() {
        // A whole work day's budget inside one burst window -> red.
        assert_eq!(burst_color(20.0, 20.0), PaceColor::Red);
        assert_eq!(burst_color(25.0, 20.0), PaceColor::Red);
        // Half a day's budget -> yellow.
        assert_eq!(burst_color(10.0, 20.0), PaceColor::Yellow);
        assert_eq!(burst_color(9.9, 20.0), PaceColor::Green);
        // A 7-work-day split (14.3%/day) warns proportionally earlier.
        assert_eq!(burst_color(10.0, 14.3), PaceColor::Yellow);
        assert_eq!(burst_color(15.0, 14.3), PaceColor::Red);
    }

    #[test]
    fn weekday_counting() {
        // Mon after a Thu-reset cycle: Thu+Fri+Sat+Sun+Mon -> 3 weekdays.
        let now = utc(2024, 3, 11, 12, 0);
        let resets = utc(2024, 3, 14, 9, 0);
        assert_eq!(wde(resets, now, 5), 3);
    }

    #[test]
    fn weekend_uses_last_work_day_ceiling() {
        let now = utc(2024, 3, 10, 12, 0); // Sunday
        let resets = utc(2024, 3, 14, 9, 0);
        assert_eq!(wde(resets, now, 5), 2);
    }

    #[test]
    fn work_days_7_counts_all_calendar_days() {
        let now = utc(2024, 3, 11, 12, 0);
        let resets = utc(2024, 3, 14, 9, 0);
        assert_eq!(wde(resets, now, 7), 5);
    }

    /// A reset Monday 8pm: the cycle's work days are Tue, Wed, Thu, Fri, and the *next* Monday
    /// (its 9–5 is before the next 8pm reset). The Monday-daytime work at the cycle start belongs
    /// to the previous cycle. So Friday is day 4, and the following Monday is day 5.
    #[test]
    fn friday_with_monday_8pm_reset_is_day_4() {
        let cst = FixedOffset::west_opt(6 * 3600).unwrap();
        // Reset Mon Jun 15 2026 8pm CST (= Jun 16 02:00 UTC); cycle started Mon Jun 8 8pm CST.
        let resets = utc(2026, 6, 16, 2, 0);
        let day = |now| work_day(resets, now, WorkDays::default(), &cst);
        // Fri Jun 12, 4pm CST -> Tue, Wed, Thu, Fri elapsed.
        assert_eq!(day(utc(2026, 6, 12, 22, 0)), 4);
        // Next Mon Jun 15, noon CST (before the 8pm reset) -> the 5th work day.
        assert_eq!(day(utc(2026, 6, 15, 18, 0)), 5);
        // Sat/Sun don't advance it (still 4).
        assert_eq!(day(utc(2026, 6, 13, 22, 0)), 4);
        assert_eq!(day(utc(2026, 6, 14, 22, 0)), 4);
    }
}
