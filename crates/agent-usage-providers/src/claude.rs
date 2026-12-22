//! Claude Code provider.
//!
//! Reads the OAuth token Claude Code stores for a config folder and calls the Anthropic OAuth usage
//! API, which reports a `seven_day` and a `five_hour` window.
//!
//! The token is in the folder's `.credentials.json`, or on macOS in the login Keychain under a
//! service name derived from the folder (see [`keychain_service`]). Nothing else is consulted, so
//! a signed-out folder can never answer with another login's numbers.

use std::path::{Path, PathBuf};

use agent_usage_core::{Agent, Home, Provider, Usage, UsageError, Window};
use serde::Deserialize;
use serde_json::Value;

use crate::{creds, http, sha256_hex};

const API_URL: &str = "https://api.anthropic.com/api/oauth/usage";
const CREDS_FILE: &str = ".credentials.json";
const KEYCHAIN_SERVICE: &str = "Claude Code-credentials";

pub static AGENT: Agent = Agent {
    id: "claude",
    label: "Claude Code",
    own_dir: ".claude",
};

/// The usage response (only the fields we use). Either window may be `null`: some plans have no
/// five-hour limit.
#[derive(Debug, Deserialize)]
struct UsageResponse {
    seven_day: Option<UsageWindow>,
    five_hour: Option<UsageWindow>,
}

#[derive(Debug, Deserialize)]
struct UsageWindow {
    utilization: f64,
    /// `null` when no reset is scheduled, e.g. the five-hour window while no session is active.
    resets_at: Option<chrono::DateTime<chrono::Utc>>,
}

/// Looks up a Keychain service. `Ok(None)` means there is no such entry.
pub type Keychain = fn(&str) -> Result<Option<String>, UsageError>;

pub struct Claude {
    home: PathBuf,
    keychain: Keychain,
}

impl Claude {
    pub fn new(home: &Home, keychain: Keychain) -> Self {
        Claude {
            home: home.path().to_path_buf(),
            keychain,
        }
    }

    fn token(&self, dir: &Path) -> Result<String, UsageError> {
        let from_file = creds::read_json(&dir.join(CREDS_FILE)).map(|c| c.and_then(access_token));
        if let Ok(Some(token)) = from_file {
            return Ok(token);
        }
        if let Some(blob) = (self.keychain)(&keychain_service(&self.home, dir))? {
            // An entry is the same JSON as the file, or a bare token.
            let token = if blob.starts_with('{') {
                creds::parse_json(&blob, "the Keychain entry").map(access_token)?
            } else {
                Some(blob).filter(|b| !b.is_empty())
            };
            if let Some(token) = token {
                return Ok(token);
            }
        }
        // A file that exists but cannot be read is a different problem from no login.
        from_file?;
        Err(UsageError::SignedOut)
    }
}

impl Provider for Claude {
    fn agent(&self) -> &'static Agent {
        &AGENT
    }

    fn holds_login(&self, dir: &Path) -> bool {
        // The home directory has a `.claude.json` too, written for the agent's own folder.
        dir != self.home
            && dir.is_dir()
            && (dir.join(CREDS_FILE).is_file()
                || dir.join(".claude.json").is_file()
                || self.signed_in(dir))
    }

    fn signed_in(&self, dir: &Path) -> bool {
        self.token(dir).is_ok()
    }

    fn fetch(&self, dir: &Path) -> Result<Usage, UsageError> {
        let bearer = format!("Bearer {}", self.token(dir)?);
        let body = http::get(
            API_URL,
            &[
                ("Authorization", bearer.as_str()),
                ("anthropic-beta", "oauth-2025-04-20"),
                ("Accept", "application/json"),
            ],
        )?;
        parse_usage(&body)
    }

    fn sign_in_command(&self, dir: Option<&str>) -> String {
        match dir {
            Some(dir) => format!("CLAUDE_CONFIG_DIR={dir} claude auth login"),
            None => "claude auth login".into(),
        }
    }
}

/// The Keychain service Claude Code uses for `dir`: a bare name for `~/.claude`, otherwise that
/// name plus the first 4 bytes of SHA-256 over the absolute path.
fn keychain_service(home: &Path, dir: &Path) -> String {
    if dir == home.join(AGENT.own_dir) {
        return KEYCHAIN_SERVICE.to_string();
    }
    let hash = sha256_hex(dir.as_os_str().as_encoded_bytes());
    format!("{KEYCHAIN_SERVICE}-{}", &hash[..8])
}

/// The token in Claude's `{"claudeAiOauth":{"accessToken":"..."}}` shape.
fn access_token(creds: Value) -> Option<String> {
    let token = creds.get("claudeAiOauth")?.get("accessToken")?.as_str()?;
    (!token.is_empty()).then(|| token.to_string())
}

fn parse_usage(body: &str) -> Result<Usage, UsageError> {
    let parsed: UsageResponse =
        serde_json::from_str(body).map_err(|e| UsageError::Parse(e.to_string()))?;
    let window = |w: UsageWindow| Window {
        used_pct: w.utilization,
        resets_at: w.resets_at,
    };
    let usage = Usage {
        week: parsed.seven_day.map(window),
        session: parsed.five_hour.map(window),
    };
    if usage == Usage::default() {
        return Err(UsageError::NoData(
            "Claude reported no usage windows".to_string(),
        ));
    }
    Ok(usage)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::TempDir;

    fn no_entry(_: &str) -> Result<Option<String>, UsageError> {
        Ok(None)
    }

    /// Holds only the default account's entry.
    fn default_entry_only(service: &str) -> Result<Option<String>, UsageError> {
        let blob = r#"{"claudeAiOauth":{"accessToken":"default-token"}}"#;
        Ok((service == KEYCHAIN_SERVICE).then(|| blob.to_string()))
    }

    fn locked(_: &str) -> Result<Option<String>, UsageError> {
        Err(UsageError::Credentials("the Keychain is locked".into()))
    }

    fn claude(home: &TempDir, keychain: Keychain) -> Claude {
        Claude::new(&Home::new(home.path()), keychain)
    }

    #[test]
    fn the_keychain_service_is_derived_from_the_folder() {
        let home = Path::new("/Users/me");
        assert_eq!(
            keychain_service(home, Path::new("/Users/me/.claude-personal")),
            "Claude Code-credentials-ec5d0230"
        );
        assert_eq!(
            keychain_service(home, Path::new("/Users/me/.claude")),
            "Claude Code-credentials"
        );
    }

    #[test]
    fn a_missing_entry_is_signed_out_and_never_the_default_login() {
        let home = TempDir::new();
        let provider = claude(&home, default_entry_only);
        let own = home.path().join(".claude");
        let other = home.path().join(".claude-personal");
        assert_eq!(provider.token(&own).unwrap(), "default-token");
        assert_eq!(provider.token(&other), Err(UsageError::SignedOut));
        assert!(!provider.signed_in(&other));
    }

    #[test]
    fn the_folders_file_comes_before_the_keychain() {
        let home = TempDir::new();
        home.write(
            ".claude/.credentials.json",
            r#"{"claudeAiOauth":{"accessToken":"file-token"}}"#,
        );
        let provider = claude(&home, default_entry_only);
        let token = provider.token(&home.path().join(".claude")).unwrap();
        assert_eq!(token, "file-token");
    }

    #[test]
    fn an_entry_without_a_token_is_signed_out() {
        let home = TempDir::new();
        let blank = |_: &str| Ok(Some(r#"{"mcpOAuth":{}}"#.to_string()));
        let provider = claude(&home, blank);
        assert_eq!(
            provider.token(&home.path().join(".claude")),
            Err(UsageError::SignedOut)
        );
    }

    #[test]
    fn unreadable_credentials_are_not_the_same_as_signed_out() {
        let home = TempDir::new();
        let own = home.path().join(".claude");
        let kind = |p: Claude| p.token(&own).unwrap_err().kind();
        assert_eq!(kind(claude(&home, locked)), "credentials");

        home.write(".claude/.credentials.json", "{sk-secret");
        let err = claude(&home, no_entry).token(&own).unwrap_err();
        assert_eq!(err.kind(), "credentials");
        assert!(!err.to_string().contains("secret"));
    }

    #[test]
    fn a_login_folder_is_recognized_by_what_claude_code_writes_there() {
        let home = TempDir::new();
        home.write(".claude.json", "{}");
        home.write("signed-out/.claude.json", "{}");
        home.write("notes/settings.json", "{}");
        let provider = claude(&home, no_entry);
        assert!(provider.holds_login(&home.path().join("signed-out")));
        assert!(!provider.holds_login(&home.path().join("notes")));
        assert!(!provider.holds_login(&home.path().join("nowhere")));
        assert!(!provider.holds_login(home.path()));
    }

    #[test]
    fn parses_both_windows() {
        let usage = parse_usage(
            r#"{"five_hour":{"utilization":12.0,"resets_at":"2026-10-15T20:00:00Z"},
                "seven_day":{"utilization":40.0,"resets_at":"2026-10-20T02:00:00Z"},
                "extra_usage":null}"#,
        )
        .unwrap();
        assert_eq!(usage.week.unwrap().used_pct, 40.0);
        assert_eq!(
            usage.session.unwrap().resets_at.unwrap().to_rfc3339(),
            "2026-10-15T20:00:00+00:00"
        );
    }

    #[test]
    fn an_idle_session_has_no_reset() {
        let usage = parse_usage(
            r#"{"five_hour":{"utilization":0.0,"resets_at":null},"seven_day":{"utilization":5.0}}"#,
        )
        .unwrap();
        assert_eq!(usage.session.unwrap().resets_at, None);
        assert_eq!(usage.week.unwrap().resets_at, None);
    }

    #[test]
    fn a_null_session_is_a_plan_without_one() {
        let body = r#"{"five_hour":null,"seven_day":{"utilization":40.0,"resets_at":null}}"#;
        let usage = parse_usage(body).unwrap();
        assert!(usage.session.is_none() && usage.week.is_some());
    }

    #[test]
    fn an_answer_without_windows_is_no_data() {
        for body in [r#"{"five_hour":null,"seven_day":null}"#, "{}"] {
            assert!(matches!(parse_usage(body), Err(UsageError::NoData(_))));
        }
    }
}
