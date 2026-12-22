//! Codex provider — live usage from the Codex/ChatGPT backend.
//!
//! Codex authenticates via ChatGPT and exposes a **read-only usage endpoint** (the same one the
//! open-source CLI's `BackendClient::get_rate_limits` / background memories check use):
//!
//! ```text
//! GET https://chatgpt.com/backend-api/wham/usage
//!   Authorization: Bearer <access_token from ~/.codex/auth.json>
//!   ChatGPT-Account-Id: <account_id>
//! ```
//!
//! The response carries up to two windows under `rate_limit`, each with `used_percent`,
//! `limit_window_seconds` and `reset_at`. This is live and current — unlike the session rollout
//! logs (which only update when Codex runs and go stale), so it stays accurate even while you're
//! actively using Codex. Confirmed against the live API.
//!
//! **The window slots are not stable.** `primary_window` once held a rolling 5-hour limit with the
//! weekly one in `secondary_window`; plans that bill a single weekly quota now report *that* as
//! `primary_window` and leave `secondary_window` null. So each window's role is derived from its
//! `limit_window_seconds` (see [`window_kind`]) rather than from the slot it arrived in — the slot
//! is only a fallback for the case where the API omits the length.

use std::path::Path;

use agent_usage_core::{Agent, Provider, Usage, UsageError, Window};
use serde::Deserialize;
use serde_json::Value;

use crate::{creds, http};

const USAGE_URL: &str = "https://chatgpt.com/backend-api/wham/usage";
const AUTH_FILE: &str = "auth.json";
const DAY_SECS: i64 = 86_400;
/// 1 January 2100, past any reset a source could mean.
const LATEST_RESET: i64 = 4_102_444_800;

pub static AGENT: Agent = Agent {
    id: "codex",
    label: "Codex",
    own_dir: ".codex",
};

// --- usage response (only the fields we read) ---
#[derive(Deserialize)]
struct UsageResponse {
    rate_limit: Option<RateLimit>,
}
#[derive(Deserialize)]
struct RateLimit {
    primary_window: Option<RlWindow>,
    secondary_window: Option<RlWindow>,
}
#[derive(Deserialize)]
struct RlWindow {
    used_percent: f64,
    limit_window_seconds: Option<i64>,
    reset_at: Option<i64>,
}

pub struct Codex;

impl Provider for Codex {
    fn agent(&self) -> &'static Agent {
        &AGENT
    }

    fn holds_login(&self, dir: &Path) -> bool {
        // Other tools also keep an `auth.json`, so its shape decides. A signed-out folder has none.
        let has_auth = creds::read_json(&dir.join(AUTH_FILE))
            .is_ok_and(|a| a.is_some_and(|a| a.get("tokens").is_some()));
        has_auth || (dir.join("config.toml").is_file() && dir.join("sessions").is_dir())
    }

    fn signed_in(&self, dir: &Path) -> bool {
        read_auth(dir).is_ok()
    }

    fn fetch(&self, dir: &Path) -> Result<Usage, UsageError> {
        let (token, account_id) = read_auth(dir)?;

        let bearer = format!("Bearer {token}");
        let mut headers: Vec<http::Header<'_>> = vec![
            ("Authorization", bearer.as_str()),
            ("User-Agent", "codex-cli"),
            ("Accept", "application/json"),
        ];
        if let Some(acc) = account_id.as_deref() {
            headers.push(("ChatGPT-Account-Id", acc));
        }
        parse_usage(&http::get(USAGE_URL, &headers)?)
    }

    fn sign_in_command(&self, dir: Option<&str>) -> String {
        match dir {
            Some(dir) => format!("CODEX_HOME={dir} codex login"),
            None => "codex login".into(),
        }
    }
}

fn parse_usage(body: &str) -> Result<Usage, UsageError> {
    let parsed: UsageResponse =
        serde_json::from_str(body).map_err(|e| UsageError::Parse(e.to_string()))?;
    let limit = parsed.rate_limit.unwrap_or(RateLimit {
        primary_window: None,
        secondary_window: None,
    });

    let mut usage = Usage::default();
    // The slot is only the fallback role; the window's length decides.
    for (slot, slot_is_week) in [
        (limit.primary_window, false),
        (limit.secondary_window, true),
    ] {
        let Some(slot) = slot else { continue };
        let window = Window {
            used_pct: slot.used_percent,
            resets_at: slot
                .reset_at
                // Dates no window can have would overflow the arithmetic done on them.
                .filter(|secs| (0..LATEST_RESET).contains(secs))
                .and_then(|secs| chrono::DateTime::from_timestamp(secs, 0)),
        };
        let role = if is_week(slot.limit_window_seconds, slot_is_week) {
            &mut usage.week
        } else {
            &mut usage.session
        };
        // Two windows in one role: the fuller one is the one that will stop the user.
        if role.is_none_or(|w| w.used_pct < window.used_pct) {
            *role = Some(window);
        }
    }

    if usage == Usage::default() {
        return Err(UsageError::NoData(
            "Codex reported no usage windows".to_string(),
        ));
    }
    Ok(usage)
}

/// Whether a window is the multi-day limit, taken from its **length** rather than the slot it
/// arrived in. Anything a day or longer has to be paced across the cycle; anything shorter is a
/// short rolling window. `slot_is_week` applies only when the API omits the length.
///
/// A weekly limit misread as a session is judged by fixed thresholds instead of pace, so a week's
/// budget spent on its first day still reads green.
fn is_week(secs: Option<i64>, slot_is_week: bool) -> bool {
    match secs {
        Some(s) if s > 0 => s >= DAY_SECS,
        _ => slot_is_week,
    }
}

/// The ChatGPT access token and account id from the folder's `auth.json`.
fn read_auth(dir: &Path) -> Result<(String, Option<String>), UsageError> {
    let auth = creds::read_json(&dir.join(AUTH_FILE))?.ok_or(UsageError::SignedOut)?;
    let field = |key: &str| -> Option<String> {
        let text = auth.get("tokens")?.get(key).and_then(Value::as_str)?;
        (!text.is_empty()).then(|| text.to_string())
    };
    let token = field("access_token").ok_or(UsageError::SignedOut)?;
    Ok((token, field("account_id")))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::TempDir;

    #[test]
    fn a_windows_role_comes_from_its_length_not_its_slot() {
        assert!(is_week(Some(604_800), false));
        assert!(is_week(Some(86_400), false));
        assert!(!is_week(Some(18_000), true));
        assert!(is_week(None, true));
        assert!(!is_week(None, false));
    }

    #[test]
    fn parses_both_windows() {
        let usage = parse_usage(
            r#"{
            "plan_type": "team",
            "rate_limit": {
                "primary_window":   {"used_percent": 78, "limit_window_seconds": 18000, "reset_at": 1781327156},
                "secondary_window": {"used_percent": 22, "limit_window_seconds": 604800, "reset_at": 1781803709}
            }
        }"#,
        )
        .unwrap();
        assert_eq!(usage.session.unwrap().used_pct, 78.0);
        assert_eq!(usage.week.unwrap().used_pct, 22.0);
        assert!(usage.week.unwrap().resets_at.is_some());
    }

    /// Plans that bill one weekly limit report it in the primary slot.
    #[test]
    fn a_weekly_limit_in_the_primary_slot_is_still_the_week() {
        let usage = parse_usage(
            r#"{"rate_limit": {
                "primary_window": {"used_percent": 31, "limit_window_seconds": 604800, "reset_at": 1785768607},
                "secondary_window": null
            }}"#,
        )
        .unwrap();
        assert_eq!(usage.week.unwrap().used_pct, 31.0);
        assert_eq!(usage.session, None);
    }

    #[test]
    fn an_answer_without_windows_is_no_data() {
        for body in ["{}", r#"{"rate_limit": {}}"#] {
            assert!(matches!(parse_usage(body), Err(UsageError::NoData(_))));
        }
    }

    #[test]
    fn a_folder_without_a_token_is_signed_out() {
        let dir = TempDir::new();
        assert_eq!(Codex.fetch(dir.path()), Err(UsageError::SignedOut));
        dir.write(AUTH_FILE, r#"{"tokens": {"account_id": "abc"}}"#);
        assert_eq!(Codex.fetch(dir.path()), Err(UsageError::SignedOut));
        assert!(!Codex.signed_in(dir.path()));
        assert!(Codex.holds_login(dir.path()));
    }

    #[test]
    fn a_broken_login_file_is_reported_without_its_contents() {
        let dir = TempDir::new();
        dir.write(AUTH_FILE, r#"{"tokens": sk-secret"#);
        let err = Codex.fetch(dir.path()).unwrap_err();
        assert_eq!(err.kind(), "credentials");
        assert!(!err.to_string().contains("secret"));
    }

    #[test]
    fn another_tools_auth_file_is_not_a_login() {
        let dir = TempDir::new();
        dir.write(AUTH_FILE, r#"{"github-oauth": {}}"#);
        assert!(!Codex.holds_login(dir.path()));
    }

    #[test]
    fn a_reset_time_no_window_can_have_is_unknown() {
        for reset_at in [-8_334_601_228_800i64, 8_210_266_876_799] {
            let body = format!(
                r#"{{"rate_limit": {{"primary_window": {{"used_percent": 31,
                    "limit_window_seconds": 604800, "reset_at": {reset_at}}}}}}}"#
            );
            let week = parse_usage(&body).unwrap().week.unwrap();
            assert_eq!(week.resets_at, None);
        }
    }
}
