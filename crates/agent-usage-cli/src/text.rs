//! What a person reads. Not a stable contract; scripts use `--json`.

use std::fmt::Display;

use agent_usage_core::{Verdict, WorkDays};
use chrono::TimeZone;

use crate::entry::{Entry, NearOut};
use crate::phrase::{self, Clock};

const HEADERS: [&str; 6] = ["", "VERDICT", "TODAY", "DAY", "WEEK", "NEAR TERM"];
/// Narrowest each column gets, so the common case keeps one shape from run to run.
const MIN_WIDTHS: [usize; 6] = [0, 7, 8, 3, 8, 12];

/// Lines longer than this move the sign-in command to a line of its own.
const WRAP: usize = 80;

/// Every account, one row each.
pub fn table<Tz: TimeZone>(entries: &[Entry], work_days: WorkDays, clock: &Clock<Tz>) -> String
where
    Tz::Offset: Display,
{
    let any_current = entries.iter().any(|e| e.current);
    let rows: Vec<[String; 6]> = entries
        .iter()
        .map(|e| cells(e, work_days, any_current))
        .collect();
    let mut widths = MIN_WIDTHS;
    for (i, width) in widths.iter_mut().enumerate() {
        let cells = rows.iter().map(|r| r[i].len());
        *width = cells.chain([HEADERS[i].len(), *width]).max().unwrap_or(0);
    }

    let mut out = line(&HEADERS.map(String::from), &widths, "RESETS");
    for (entry, row) in entries.iter().zip(&rows) {
        let reset = entry.week.as_ref().and_then(|w| w.resets_at);
        let resets = reset.map_or(String::new(), |at| clock.reset(at.0));
        out += &line(row, &widths, &resets);
        for note in &entry.notes {
            out += &format!("{:indent$}{note}\n", "", indent = widths[0] + 2);
        }
    }

    out += &format!(
        "\nTODAY is in points of the week. {}, {} points a day.\n",
        count(work_days),
        work_days.daily_budget().round()
    );
    if any_current {
        out += "* is the account this session runs on.\n";
    }
    out
}

fn line(cells: &[String; 6], widths: &[usize; 6], last: &str) -> String {
    let mut out = String::new();
    for (cell, width) in cells.iter().zip(widths) {
        out += &format!("{cell:<width$}  ");
    }
    out += last;
    format!("{}\n", out.trim_end())
}

fn cells(entry: &Entry, work_days: WorkDays, any_current: bool) -> [String; 6] {
    let none = || "-".to_string();
    let mark = match (any_current, entry.current) {
        (false, _) => "",
        (true, true) => "* ",
        (true, false) => "  ",
    };
    let (today, day) = match &entry.today {
        Some(t) => {
            let side = if t.left_pct.0 < 0.0 { "over" } else { "left" };
            (
                format!("{} {side}", phrase::distance(t.left_pct.0)),
                format!("{}/{}", t.day, work_days.get()),
            )
        }
        None => (none(), none()),
    };
    let week = entry.week.as_ref();
    let near = entry.near.as_ref();
    [
        format!("{mark}{}", entry.name),
        entry.verdict.tag().to_string(),
        today,
        day,
        week.map_or_else(none, |w| format!("{}% used", phrase::used(w.used_pct.0))),
        near.map_or_else(none, |n| {
            format!("{} {:>2}%", near_label(n), phrase::used(n.used_pct.0))
        }),
    ]
}

fn near_label(near: &NearOut) -> &'static str {
    match near.kind {
        "session" => "session",
        _ => "last 5h",
    }
}

fn count(work_days: WorkDays) -> String {
    match work_days.get() {
        1 => "1 work day".into(),
        n => format!("{n} work days"),
    }
}

/// One account in full.
pub fn single<Tz: TimeZone>(entry: &Entry, work_days: WorkDays, clock: &Clock<Tz>) -> String
where
    Tz::Offset: Display,
{
    let mark = if entry.current { "* " } else { "" };
    let mut first = format!(
        "{mark}{}  {}  {}\n",
        entry.name,
        entry.verdict.tag(),
        entry.headline
    );
    if entry.verdict == Verdict::Error && first.len() > WRAP {
        first = first.replacen(" Sign in: ", " Sign in:\n  ", 1);
    }

    let mut out = first;
    let mut row = |label: &str, value: String| out += &format!("  {label:<7}  {value}\n");
    if let Some(today) = &entry.today {
        let daily = work_days.daily_budget().round();
        row(
            "day",
            format!(
                "{} of {}, {daily}% of the week a day",
                today.day,
                work_days.get()
            ),
        );
    }
    if let Some(week) = &entry.week {
        row("week", format!("{}% used", phrase::used(week.used_pct.0)));
    }
    if let Some(near) = &entry.near {
        let reset = near.resets_at.filter(|at| *at > clock.now);
        let reset = reset.map_or(String::new(), |at| format!(", resets {}", clock.short(at)));
        row(
            near_label(near),
            format!("{}% used{reset}", phrase::used(near.used_pct.0)),
        );
    }
    if let Some(burn) = &entry.burn {
        let rate = phrase::rate(burn.pct_per_day.0);
        let end = entry.projection();
        let end = end.map_or(String::new(), |(_, at)| {
            format!(", out about {}", clock.about(at))
        });
        row("rate", format!("{rate} a day{end}"));
    }
    if let Some(reset) = entry.week.as_ref().and_then(|w| w.resets_at) {
        row("resets", clock.reset(reset.0));
    }
    if let (Verdict::Cached, Some(problem)) = (entry.verdict, &entry.problem) {
        row("problem", problem.message.clone());
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::entry::tests::{claude_ok, codex_over, entry, personal_cached};
    use crate::refresh::Reading;
    use agent_usage_core::UsageError;
    use chrono::{FixedOffset, Utc};

    fn four_days() -> WorkDays {
        WorkDays::new(4).unwrap()
    }

    fn render<T>(f: impl FnOnce(&Clock<FixedOffset>) -> T) -> T {
        f(&Clock {
            now: Utc.with_ymd_and_hms(2026, 12, 21, 23, 10, 0).unwrap(),
            tz: &FixedOffset::west_opt(6 * 3600).unwrap(),
        })
    }

    #[test]
    fn the_table_shows_every_account() {
        let entries = [
            entry("claude", false, claude_ok()),
            entry("codex", false, codex_over()),
            entry("personal", false, personal_cached()),
        ];
        assert_eq!(
            render(|clock| table(&entries, four_days(), clock)),
            "          VERDICT  TODAY     DAY  WEEK      NEAR TERM     RESETS
claude    ok       33% left  2/4  17% used  last 5h  6%   Thu 24 Dec 8:00 pm, in 3d 2h
codex     over     5% over   2/4  55% used  last 5h 11%   Sat 26 Dec 12:05 pm, in 4d 18h
          Out about Tue at this rate, 53% a day.
personal  cached   -         -    22% used  session 20%   Fri 25 Dec 10:59 am, in 3d 17h
          Read 1:15 am. Could not refresh: rate limited, next try 5:25 pm.

TODAY is in points of the week. 4 work days, 25 points a day.
"
        );
    }

    #[test]
    fn the_sessions_own_row_is_marked() {
        let entries = [
            entry("claude", true, claude_ok()),
            entry("codex", false, Reading::None(UsageError::SignedOut)),
        ];
        let text = render(|clock| table(&entries, four_days(), clock));
        let lines: Vec<&str> = text.lines().collect();
        assert!(lines[1].starts_with("* claude  ok "), "{text}");
        assert!(lines[2].starts_with("  codex   error "), "{text}");
        assert_eq!(lines[3].trim(), "Signed out. Sign in: codex login");
        assert!(text.ends_with("* is the account this session runs on.\n"));
    }

    #[test]
    fn one_account_in_full() {
        let codex = entry("codex", false, codex_over());
        assert_eq!(
            render(|clock| single(&codex, four_days(), clock)),
            "codex  over  5% of the week past today's pace
  day      2 of 4, 25% of the week a day
  week     55% used
  last 5h  11% used
  rate     53% a day, out about Tue
  resets   Sat 26 Dec 12:05 pm, in 4d 18h
"
        );
    }

    #[test]
    fn a_cached_account_shows_no_pace() {
        let text = render(|clock| {
            let personal = entry("personal", false, personal_cached());
            single(&personal, four_days(), clock)
        });
        assert!(text.starts_with("personal  cached  Last read 1:15 am. Could not refresh\n"));
        assert!(!text.contains("day "), "{text}");
        assert!(text.contains("Rate limited, next try 5:25 pm"));
    }

    #[test]
    fn a_long_sign_in_command_gets_its_own_line() {
        let out = |name, cause| {
            let entry = entry(name, false, Reading::None(cause));
            render(|clock| single(&entry, four_days(), clock))
        };
        assert_eq!(
            out("personal", UsageError::SignedOut),
            "personal  error  Signed out. Sign in:\n  CLAUDE_CONFIG_DIR=~/.claude-personal claude auth login\n"
        );
        assert_eq!(
            out("codex", UsageError::Unauthorized),
            "codex  error  Signed out, login expired. Sign in: codex login\n"
        );
    }
}
