//! One account's answer: the JSON contract, plus the phrases the text output shares with it.

use agent_usage_core::{
    assess, Account, Near, NearKind, Provider, Today, UsageError, Verdict, Window, WorkDays,
};
use chrono::{DateTime, SecondsFormat, TimeZone, Utc};
use serde::{Serialize, Serializer};

use crate::phrase::{self, Clock};
use crate::refresh::Reading;

/// The JSON object for one account. Field names are a contract with the app.
#[derive(Debug, Serialize)]
pub struct Entry {
    pub name: String,
    pub agent: &'static str,
    pub label: String,
    /// Set on the account the calling Claude Code session runs on, absent everywhere else.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub current: bool,
    #[serde(serialize_with = "verdict_tag")]
    pub verdict: Verdict,
    pub summary: String,
    pub health: Health,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub read_at: Option<Stamp>,
    /// Live readings only: the pace of a cached one is unknown.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub today: Option<TodayOut>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub week: Option<WeekOut>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub near: Option<NearOut>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub burn: Option<Burn>,
    /// Why there is no live reading, when the cause is known and is not a missing login.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub problem: Option<Problem>,
    /// The shell command that signs this account in, when its login is missing or refused.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub sign_in: Option<String>,

    /// The summary without the projection, for the single-account view.
    #[serde(skip)]
    pub headline: String,
    /// Lines under the account's row in the table.
    #[serde(skip)]
    pub notes: Vec<String>,
}

/// Where the reading came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Health {
    Live,
    Cached,
    /// The login was refused.
    Expired,
    /// There is no reading and none to fall back on.
    Missing,
}

#[derive(Debug, Serialize)]
pub struct TodayOut {
    pub left_pct: Num,
    pub pace: &'static str,
    pub day: u8,
}

#[derive(Debug, Serialize)]
pub struct WeekOut {
    pub used_pct: Num,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub resets_at: Option<Stamp>,
}

#[derive(Debug, Serialize)]
pub struct NearOut {
    pub kind: &'static str,
    pub used_pct: Num,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pace: Option<&'static str>,
    #[serde(skip)]
    pub resets_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Serialize)]
pub struct Burn {
    pub pct_per_day: Num,
    /// When the week runs out at this rate. Present only when that is before it resets.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub out_at: Option<Stamp>,
}

#[derive(Debug, Serialize)]
pub struct Problem {
    pub kind: &'static str,
    pub message: String,
    /// When the source is asked again after a rate limit.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub retry_at: Option<Stamp>,
}

/// A percentage, serialized to two decimals and as an integer when whole.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Num(pub f64);

impl Serialize for Num {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let rounded = (self.0 * 100.0).round() / 100.0;
        if rounded.fract() == 0.0 {
            serializer.serialize_i64(rounded as i64)
        } else {
            serializer.serialize_f64(rounded)
        }
    }
}

/// A time, serialized in UTC to the second.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Stamp(pub DateTime<Utc>);

impl Serialize for Stamp {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(&self.0.to_rfc3339_opts(SecondsFormat::Secs, true))
    }
}

fn verdict_tag<S: Serializer>(verdict: &Verdict, serializer: S) -> Result<S::Ok, S::Error> {
    serializer.serialize_str(verdict.tag())
}

impl From<Window> for WeekOut {
    fn from(w: Window) -> Self {
        WeekOut {
            used_pct: Num(w.used_pct),
            resets_at: w.resets_at.map(Stamp),
        }
    }
}

impl From<Today> for TodayOut {
    fn from(t: Today) -> Self {
        TodayOut {
            left_pct: Num(t.left_pct),
            pace: t.pace.tag(),
            day: t.day,
        }
    }
}

impl From<Near> for NearOut {
    fn from(n: Near) -> Self {
        NearOut {
            kind: match n.kind {
                NearKind::Session => "session",
                NearKind::Last5h => "last_5h",
            },
            used_pct: Num(n.used_pct),
            pace: Some(n.pace.tag()),
            resets_at: n.resets_at,
        }
    }
}

/// What an entry needs besides the reading.
pub struct Subject<'a> {
    pub account: &'a Account,
    pub provider: &'a dyn Provider,
    /// The account's folder as a shell word, `None` for the agent's own.
    pub shell_dir: Option<String>,
    pub current: bool,
}

impl Entry {
    pub fn new<Tz: TimeZone>(
        subject: &Subject,
        reading: Reading,
        work_days: WorkDays,
        clock: &Clock<Tz>,
    ) -> Self
    where
        Tz::Offset: std::fmt::Display,
    {
        let account = subject.account;
        let mut entry = Entry {
            name: account.name.clone(),
            agent: account.agent.id,
            label: account.label(),
            current: subject.current,
            verdict: Verdict::Error,
            summary: String::new(),
            health: Health::Missing,
            read_at: None,
            today: None,
            week: None,
            near: None,
            burn: None,
            problem: None,
            sign_in: None,
            headline: String::new(),
            notes: Vec::new(),
        };

        match reading {
            Reading::Live {
                usage,
                read_at,
                trend,
            } => {
                let judged = assess(&usage, trend.as_ref(), work_days, clock.now, clock.tz);
                let used_up = judged.verdict == Verdict::Out;
                entry.verdict = judged.verdict;
                entry.health = Health::Live;
                entry.read_at = Some(Stamp(read_at));
                entry.burn = trend.and_then(|t| {
                    let out_at = t
                        .exhausts_at
                        .filter(|_| t.exhausts_before_reset && !used_up);
                    Some(Burn {
                        pct_per_day: Num(t.burn_per_day?),
                        out_at: out_at.map(Stamp),
                    })
                });

                let near_note = phrase::near_note(&judged, clock);
                if used_up {
                    entry.headline = phrase::used_up(&usage, clock);
                    entry.notes.push(format!("{}.", entry.headline));
                } else {
                    entry.headline = phrase::headroom(judged.today.as_ref(), work_days);
                    if let Some(note) = near_note {
                        entry.headline = format!("{}, {note}", entry.headline);
                        entry.notes.push(format!("{}.", phrase::sentence(&note)));
                    }
                }
                entry.summary = entry.headline.clone();
                if let Some((rate, out_at)) = entry.projection() {
                    let when = clock.about(out_at);
                    let rate = phrase::rate(rate);
                    entry.summary += &format!(", out about {when} at {rate} a day");
                    entry
                        .notes
                        .push(format!("Out about {when} at this rate, {rate} a day."));
                }
                entry.today = judged.today.map(Into::into);
                entry.near = judged.near.map(Into::into);
                entry.week = usage.week.map(Into::into);
            }

            Reading::Cached {
                usage,
                read_at,
                cause,
            } => {
                let when = clock.short(read_at);
                entry.verdict = Verdict::Cached;
                entry.health = Health::Cached;
                entry.read_at = Some(Stamp(read_at));
                let numbers = match usage.week {
                    Some(week) => format!("{}% of the week used then", phrase::used(week.used_pct)),
                    None => "no weekly limit reported then".to_string(),
                };
                entry.summary = format!("Last read {when}, {numbers}. Could not refresh");
                entry.headline = format!("Last read {when}. Could not refresh");
                entry.notes.push(format!(
                    "Read {when}. Could not refresh: {}.",
                    phrase::cause(&cause, clock)
                ));
                entry.week = usage.week.map(Into::into);
                entry.near = usage.session.map(|session| NearOut {
                    kind: "session",
                    used_pct: Num(session.used_pct),
                    pace: None,
                    resets_at: session.resets_at,
                });
                entry.problem = Some(problem(&cause, clock));
            }

            Reading::None(cause) => {
                let command = subject
                    .provider
                    .sign_in_command(subject.shell_dir.as_deref());
                entry.summary = match cause {
                    UsageError::SignedOut => format!("Signed out. Sign in: {command}"),
                    UsageError::Unauthorized => {
                        entry.health = Health::Expired;
                        format!("Signed out, login expired. Sign in: {command}")
                    }
                    _ => {
                        entry.problem = Some(problem(&cause, clock));
                        format!("No reading: {}", phrase::cause(&cause, clock))
                    }
                };
                if matches!(cause, UsageError::SignedOut | UsageError::Unauthorized) {
                    entry.sign_in = Some(command);
                }
                entry.headline = entry.summary.clone();
                entry.notes.push(entry.summary.clone());
            }
        }
        entry
    }

    /// The burn rate and when it empties the week, if that is before the reset.
    pub fn projection(&self) -> Option<(f64, DateTime<Utc>)> {
        let burn = self.burn.as_ref()?;
        Some((burn.pct_per_day.0, burn.out_at?.0))
    }
}

fn problem<Tz: TimeZone>(cause: &UsageError, clock: &Clock<Tz>) -> Problem
where
    Tz::Offset: std::fmt::Display,
{
    let (message, retry_at) = match cause {
        UsageError::RateLimited(secs) => (
            phrase::sentence(&phrase::cause(cause, clock)),
            Some(Stamp(phrase::retry_at(*secs, clock.now))),
        ),
        other => (other.to_string(), None),
    };
    Problem {
        kind: cause.kind(),
        message,
        retry_at,
    }
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use agent_usage_core::{Agent, Burst, Home, Trend, Usage};
    use chrono::{Duration, FixedOffset};
    use serde_json::{json, Value};
    use std::path::Path;

    pub struct Fake(&'static Agent);

    impl Provider for Fake {
        fn agent(&self) -> &'static Agent {
            self.0
        }
        fn holds_login(&self, _: &Path) -> bool {
            true
        }
        fn signed_in(&self, _: &Path) -> bool {
            true
        }
        fn fetch(&self, _: &Path) -> Result<Usage, UsageError> {
            Err(UsageError::SignedOut)
        }
        fn sign_in_command(&self, dir: Option<&str>) -> String {
            match dir {
                Some(dir) => format!("CLAUDE_CONFIG_DIR={dir} claude auth login"),
                None => "codex login".into(),
            }
        }
    }

    fn utc(day: u32, hour: u32, minute: u32) -> DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 12, day, hour, minute, 0)
            .unwrap()
    }

    pub fn window(used_pct: f64, resets_at: DateTime<Utc>) -> Option<Window> {
        Some(Window {
            used_pct,
            resets_at: Some(resets_at),
        })
    }

    pub fn trend(recent: f64, burn: Option<(f64, DateTime<Utc>)>) -> Option<Trend> {
        Some(Trend {
            burn_per_day: burn.map(|b| b.0),
            measured_over: None,
            exhausts_at: burn.map(|b| b.1),
            exhausts_before_reset: burn.is_some(),
            recent: Some(Burst {
                used_pct: recent,
                span: Duration::hours(5),
            }),
        })
    }

    /// Monday 21 December, 5:10 pm at UTC-6, with 4 work days.
    pub fn entry(name: &str, current: bool, reading: Reading) -> Entry {
        let home = Home::new("/home/me");
        let claude = &agent_usage_providers::claude::AGENT;
        let (agent, own) = match name {
            "codex" => (&agent_usage_providers::codex::AGENT, true),
            _ => (claude, name == "claude"),
        };
        let account = if own {
            Account::own(name, agent, &home)
        } else {
            let dir = home.path().join(format!(".claude-{name}"));
            Account::new(name, agent, dir, &home)
        };
        let subject = Subject {
            account: &account,
            provider: &Fake(agent),
            shell_dir: (!own).then(|| home.shell_word(&account.dir)),
            current,
        };
        let clock = Clock {
            now: utc(21, 23, 10),
            tz: &FixedOffset::west_opt(6 * 3600).unwrap(),
        };
        Entry::new(&subject, reading, WorkDays::new(4).unwrap(), &clock)
    }

    pub fn claude_ok() -> Reading {
        Reading::Live {
            usage: Usage {
                week: window(17.0, utc(25, 2, 0)),
                session: None,
            },
            read_at: utc(21, 23, 9),
            trend: trend(6.0, None),
        }
    }

    pub fn codex_over() -> Reading {
        Reading::Live {
            usage: Usage {
                week: window(55.0, utc(26, 18, 5)),
                session: None,
            },
            read_at: utc(21, 23, 9),
            trend: trend(11.0, Some((53.0, utc(22, 19, 33)))),
        }
    }

    pub fn personal_cached() -> Reading {
        Reading::Cached {
            usage: Usage {
                week: window(22.0, utc(25, 16, 59)),
                session: window(20.0, utc(21, 12, 0)),
            },
            read_at: utc(21, 7, 15),
            cause: UsageError::RateLimited(900),
        }
    }

    fn json(entry: &Entry) -> Value {
        serde_json::to_value(entry).unwrap()
    }

    #[test]
    fn a_live_entry_matches_the_contract() {
        assert_eq!(
            json(&entry("claude", true, claude_ok())),
            json!({
                "name": "claude", "agent": "claude", "label": "Claude Code", "current": true,
                "verdict": "ok",
                "summary": "33% of the week under today's pace, about 1.3 days of budget",
                "health": "live", "read_at": "2026-12-21T23:09:00Z",
                "today": {"left_pct": 33, "pace": "green", "day": 2},
                "week": {"used_pct": 17, "resets_at": "2026-12-25T02:00:00Z"},
                "near": {"kind": "last_5h", "used_pct": 6, "pace": "green"}
            })
        );
        assert_eq!(
            json(&entry("codex", false, codex_over())),
            json!({
                "name": "codex", "agent": "codex", "label": "Codex",
                "verdict": "over",
                "summary": "5% of the week past today's pace, out about Tue at 53% a day",
                "health": "live", "read_at": "2026-12-21T23:09:00Z",
                "today": {"left_pct": -5, "pace": "red", "day": 2},
                "week": {"used_pct": 55, "resets_at": "2026-12-26T18:05:00Z"},
                "near": {"kind": "last_5h", "used_pct": 11, "pace": "green"},
                "burn": {"pct_per_day": 53, "out_at": "2026-12-22T19:33:00Z"}
            })
        );
    }

    #[test]
    fn a_cached_entry_carries_numbers_but_no_pace() {
        assert_eq!(
            json(&entry("personal", false, personal_cached())),
            json!({
                "name": "personal", "agent": "claude", "label": "Personal",
                "verdict": "cached",
                "summary": "Last read 1:15 am, 22% of the week used then. Could not refresh",
                "health": "cached", "read_at": "2026-12-21T07:15:00Z",
                "week": {"used_pct": 22, "resets_at": "2026-12-25T16:59:00Z"},
                "near": {"kind": "session", "used_pct": 20},
                "problem": {
                    "kind": "rate_limited",
                    "message": "Rate limited, next try 5:25 pm",
                    "retry_at": "2026-12-21T23:25:00Z"
                }
            })
        );
    }

    #[test]
    fn a_signed_out_entry_has_no_numbers_and_says_how_to_sign_in() {
        assert_eq!(
            json(&entry(
                "personal",
                false,
                Reading::None(UsageError::SignedOut)
            )),
            json!({
                "name": "personal", "agent": "claude", "label": "Personal",
                "verdict": "error",
                "summary": "Signed out. Sign in: CLAUDE_CONFIG_DIR=~/.claude-personal claude auth login",
                "health": "missing",
                "sign_in": "CLAUDE_CONFIG_DIR=~/.claude-personal claude auth login"
            })
        );
        let expired = json(&entry(
            "codex",
            false,
            Reading::None(UsageError::Unauthorized),
        ));
        assert_eq!(expired["health"], "expired");
        assert_eq!(expired["sign_in"], "codex login");
        assert_eq!(
            expired["summary"],
            "Signed out, login expired. Sign in: codex login"
        );
    }

    #[test]
    fn a_failure_with_nothing_cached_names_its_cause() {
        let cause = UsageError::Network("timed out".into());
        let got = json(&entry("codex", false, Reading::None(cause)));
        assert_eq!(got["verdict"], "error");
        assert_eq!(got["health"], "missing");
        assert_eq!(got["problem"]["kind"], "network");
        assert_eq!(got["summary"], "No reading: network error");
    }

    #[test]
    fn a_used_up_window_says_when_it_resets_and_projects_nothing() {
        let reading = |week, session| Reading::Live {
            usage: Usage {
                week: window(week, utc(26, 18, 5)),
                session: window(session, utc(22, 1, 10)),
            },
            read_at: utc(21, 23, 9),
            trend: trend(0.0, Some((53.0, utc(22, 0, 0)))),
        };
        let session_out = entry("claude", false, reading(10.0, 100.0));
        assert_eq!(session_out.verdict, Verdict::Out);
        assert_eq!(
            session_out.summary,
            "Session used up, resets 7:10 pm, in 2h"
        );
        assert!(session_out.projection().is_none());
        assert_eq!(
            entry("claude", false, reading(100.0, 5.0)).summary,
            "Week used up, resets Sat 26 Dec 12:05 pm, in 4d 18h"
        );
    }

    #[test]
    fn a_red_near_term_window_is_named_as_the_reason() {
        let reading = Reading::Live {
            usage: Usage {
                week: window(17.0, utc(25, 2, 0)),
                session: None,
            },
            read_at: utc(21, 23, 9),
            trend: trend(26.0, None),
        };
        let got = entry("claude", false, reading);
        assert_eq!(got.verdict, Verdict::Tight);
        assert!(got.summary.ends_with("26% of the week used in the last 5h"));
    }

    #[test]
    fn whole_numbers_are_integers_and_others_keep_two_decimals() {
        let text = |n| serde_json::to_string(&Num(n)).unwrap();
        assert_eq!(text(25.0), "25");
        assert_eq!(text(100.0 / 7.0), "14.29");
        assert_eq!(text(-0.001), "0");
    }
}
