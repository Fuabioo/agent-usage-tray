use super::*;

use std::path::Path;
use std::sync::atomic::{AtomicU32, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use agent_usage_core::{Agent, Usage, UsageError, Window};
use agent_usage_providers::{claude, codex};
use chrono::Duration;
use serde_json::Value;

type Answers = Arc<Mutex<Vec<(PathBuf, Result<Usage, UsageError>)>>>;

/// A provider that answers per folder from a script and holds a login where `login` exists.
struct Scripted {
    agent: &'static Agent,
    answers: Answers,
    calls: Arc<AtomicUsize>,
}

impl Provider for Scripted {
    fn agent(&self) -> &'static Agent {
        self.agent
    }
    fn holds_login(&self, dir: &Path) -> bool {
        std::fs::read_to_string(dir.join("login")).is_ok_and(|id| id == self.agent.id)
    }
    fn signed_in(&self, dir: &Path) -> bool {
        self.holds_login(dir)
    }
    fn fetch(&self, dir: &Path) -> Result<Usage, UsageError> {
        self.calls.fetch_add(1, Ordering::SeqCst);
        let answers = self.answers.lock().unwrap();
        let answer = answers.iter().rev().find(|(d, _)| d == dir);
        answer.map_or(Err(UsageError::SignedOut), |(_, a)| a.clone())
    }
    fn sign_in_command(&self, dir: Option<&str>) -> String {
        format!("sign-in {}", dir.unwrap_or("own"))
    }
}

/// A machine of its own, removed when dropped. The clock only moves when told to.
struct Machine {
    root: PathBuf,
    now: DateTime<Utc>,
    session: Option<PathBuf>,
    answers: Answers,
    calls: Arc<AtomicUsize>,
}

impl Machine {
    fn new() -> Self {
        static N: AtomicU32 = AtomicU32::new(0);
        let n = N.fetch_add(1, Ordering::Relaxed);
        let root = std::env::temp_dir().join(format!("au-app-{}-{n}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        Machine {
            root,
            now: Utc::now(),
            session: None,
            answers: Answers::default(),
            calls: Arc::default(),
        }
    }

    /// Tracks claude, codex and personal.
    fn with_personal() -> Self {
        let machine = Self::new();
        machine.login(".claude-personal", "claude");
        machine.ok("add personal ~/.claude-personal");
        machine
    }

    fn login(&self, folder: &str, agent: &str) {
        let dir = self.root.join(folder);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("login"), agent).unwrap();
    }

    fn answer(&self, folder: &str, answer: Result<f64, UsageError>) {
        let usage = answer.map(|used_pct| Usage {
            week: Some(Window {
                used_pct,
                resets_at: Some(self.now + Duration::days(3)),
            }),
            session: None,
        });
        let dir = self.root.join(folder);
        self.answers.lock().unwrap().push((dir, usage));
    }

    fn calls(&self) -> usize {
        self.calls.load(Ordering::SeqCst)
    }

    fn run(&self, line: &str) -> Output {
        let args: Vec<String> = line.split_whitespace().map(String::from).collect();
        let provider = |agent| -> Box<dyn Provider> {
            Box::new(Scripted {
                agent,
                answers: self.answers.clone(),
                calls: self.calls.clone(),
            })
        };
        App {
            home: Home::new(&self.root),
            cwd: self.root.clone(),
            config_dir: self.root.join("config"),
            cache_dir: self.root.join("cache"),
            session_dir: self.session.clone(),
            providers: vec![provider(&claude::AGENT), provider(&codex::AGENT)],
            now: self.now,
        }
        .run(&args)
    }

    fn ok(&self, line: &str) -> String {
        let output = self.run(line);
        assert_eq!(
            (output.code, output.stderr.as_str()),
            (0, ""),
            "{line}: {}",
            output.stdout
        );
        output.stdout
    }

    /// Runs a command that must be refused without touching the config, in both forms, and returns
    /// the text and the JSON error.
    fn refused(&self, line: &str) -> (String, Value) {
        let before = self.config();
        let text = self.run(line);
        assert_eq!((text.code, text.stdout.as_str()), (2, ""), "{line}");
        let json = self.run(&format!("{line} --json"));
        assert_eq!((json.code, json.stderr.as_str()), (2, ""), "{line}");
        assert_eq!(self.config(), before, "{line} changed the config");
        let error = serde_json::from_str::<Value>(&json.stdout).unwrap()["error"].take();
        (text.stderr, error)
    }

    /// The JSON of a read, whatever its exit code.
    fn read(&self, line: &str) -> (i32, Value) {
        let output = self.run(&format!("{line} --json"));
        assert_eq!(output.stderr, "");
        (output.code, serde_json::from_str(&output.stdout).unwrap())
    }

    fn account(&self, name: &str) -> Value {
        self.read(name).1["accounts"][0].take()
    }

    fn config(&self) -> Option<String> {
        std::fs::read_to_string(self.root.join("config/config.json")).ok()
    }

    fn names(&self) -> Vec<String> {
        let config = self.read("config").1;
        let accounts = config["accounts"].as_array().unwrap();
        let name = |a: &Value| a["name"].as_str().unwrap().to_string();
        accounts.iter().map(name).collect()
    }

    fn cache(&self) -> PathBuf {
        self.root.join("cache")
    }
}

impl Drop for Machine {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.root);
    }
}

// --- reading ---

#[test]
fn exit_codes_follow_the_readings() {
    let machine = Machine::with_personal();
    machine.answer(".claude", Ok(10.0));
    // Some accounts have a reading: complete output.
    assert_eq!(machine.read("").0, 0);
    assert_eq!(machine.read("claude").0, 0);
    // The named one has none.
    assert_eq!(machine.read("personal").0, 1);
    assert_eq!(machine.run("personal").code, 1);

    // No account has one.
    let empty = Machine::new();
    assert_eq!(empty.read("").0, 1);
    assert_eq!(empty.run("").code, 1);
}

#[test]
fn a_named_read_has_the_same_envelope_with_one_entry() {
    let machine = Machine::new();
    machine.answer(".codex", Ok(10.0));
    let (_, all) = machine.read("");
    let (_, one) = machine.read("codex");
    assert_eq!(all["work_days"], 5);
    assert_eq!(all["daily_budget"], 20);
    assert_eq!(one["accounts"].as_array().unwrap().len(), 1);
    assert_eq!(one["accounts"][0], all["accounts"][1]);
    assert_eq!(one["now"], all["now"]);
}

#[test]
fn a_reading_is_reused_for_a_minute_unless_fresh() {
    let mut machine = Machine::new();
    machine.answer(".codex", Ok(10.0));
    machine.read("codex");
    machine.read("codex");
    assert_eq!(machine.calls(), 1);
    machine.read("codex --fresh");
    assert_eq!(machine.calls(), 2);
    machine.now += Duration::seconds(60);
    machine.read("codex");
    assert_eq!(machine.calls(), 3);
}

#[test]
fn a_reused_reading_keeps_its_own_time() {
    let mut machine = Machine::new();
    machine.answer(".codex", Ok(10.0));
    let first = machine.account("codex")["read_at"].take();
    machine.now += Duration::seconds(30);
    let again = machine.account("codex");
    assert_eq!(again["health"], "live");
    assert_eq!(again["read_at"], first);
}

#[test]
fn a_failed_refresh_shows_the_last_numbers_as_cached() {
    let mut machine = Machine::new();
    machine.answer(".codex", Ok(10.0));
    machine.read("codex");
    machine.now += Duration::hours(2);
    machine.answer(".codex", Err(UsageError::Network("down".into())));
    let (code, report) = machine.read("codex");
    let entry = &report["accounts"][0];
    assert_eq!(code, 0);
    assert_eq!(entry["verdict"], "cached");
    assert_eq!(entry["health"], "cached");
    assert_eq!(entry["week"]["used_pct"], 10);
    assert_eq!(entry["problem"]["kind"], "network");
    assert!(entry.get("today").is_none() && entry.get("burn").is_none());
}

#[test]
fn a_rate_limit_holds_even_for_a_fresh_read() {
    let machine = Machine::new();
    machine.answer(".codex", Err(UsageError::RateLimited(0)));
    assert_eq!(machine.account("codex")["problem"]["kind"], "rate_limited");
    machine.answer(".codex", Ok(10.0));
    assert_eq!(machine.read("codex --fresh").0, 1);
    assert_eq!(machine.calls(), 1);
    // Tracking it again does not get around the wait.
    machine.ok("remove codex");
    machine.ok("add codex");
    machine.read("codex --fresh");
    assert_eq!(machine.calls(), 1);
}

#[test]
fn a_signed_out_account_shows_no_numbers_and_forgets_the_old_ones() {
    let mut machine = Machine::with_personal();
    machine.answer(".claude", Ok(77.0));
    machine.answer(".claude-personal", Ok(10.0));
    machine.read("");
    machine.now += Duration::hours(1);
    machine.answer(".claude-personal", Err(UsageError::SignedOut));
    let entry = machine.account("personal");
    assert_eq!(entry["verdict"], "error");
    assert_eq!(entry["health"], "missing");
    assert_eq!(
        entry["summary"],
        "Signed out. Sign in: sign-in ~/.claude-personal"
    );
    assert!(entry.get("week").is_none());

    // The next login in that folder may be someone else's.
    machine.answer(".claude-personal", Err(UsageError::Network("down".into())));
    assert_eq!(machine.account("personal")["verdict"], "error");
}

#[test]
fn a_name_reused_for_another_folder_never_shows_the_old_numbers() {
    let machine = Machine::with_personal();
    machine.answer(".claude-personal", Ok(42.0));
    machine.read("personal");
    machine.ok("rename personal old");
    machine.login(".claude-other", "claude");
    machine.ok("add personal ~/.claude-other");
    machine.answer(".claude-other", Err(UsageError::Network("down".into())));
    assert!(machine.account("personal").get("week").is_none());
    assert_eq!(machine.account("old")["week"]["used_pct"], 42);
}

#[test]
fn a_reading_copied_from_another_login_is_ignored() {
    let machine = Machine::with_personal();
    machine.answer(".claude", Ok(77.0));
    machine.read("claude");
    machine.answer(".claude-personal", Err(UsageError::Network("down".into())));
    let home = Home::new(&machine.root);
    let personal = Account::new(
        "personal",
        &claude::AGENT,
        machine.root.join(".claude-personal"),
        &home,
    );
    let source = std::fs::read_dir(machine.cache())
        .unwrap()
        .map(|e| e.unwrap().path())
        .find(|p| !p.to_string_lossy().contains(".history"))
        .unwrap();
    let target = Store::new(&machine.cache(), &personal).backoff_path();
    let target = target.to_string_lossy().replace(".backoff", "");
    std::fs::copy(source, target).unwrap();
    assert_eq!(machine.account("personal")["verdict"], "error");
}

#[test]
fn a_reading_from_before_a_reset_is_not_live() {
    let mut machine = Machine::new();
    machine.answer(".codex", Ok(90.0));
    machine.now += Duration::days(3) - Duration::seconds(10);
    machine.read("codex");
    machine.now += Duration::seconds(20);
    machine.answer(".codex", Err(UsageError::Network("down".into())));
    assert_eq!(machine.account("codex")["verdict"], "cached");
}

#[test]
fn only_the_sessions_own_account_is_current() {
    let mut machine = Machine::with_personal();
    machine.answer(".claude", Ok(1.0));
    let current = |machine: &Machine| -> Vec<bool> {
        let report = machine.read("").1;
        let accounts = report["accounts"].as_array().unwrap();
        accounts
            .iter()
            .map(|a| a.get("current").is_some())
            .collect()
    };
    assert_eq!(current(&machine), [false, false, false]);
    machine.session = Some(machine.root.join(".claude"));
    assert_eq!(current(&machine), [true, false, false]);
    machine.session = Some(machine.root.join(".claude-personal"));
    assert_eq!(current(&machine), [false, false, true]);
    machine.session = Some(machine.root.join(".claude-untracked"));
    assert_eq!(current(&machine), [false, false, false]);
    // A folder that a Codex account reads never marks it.
    machine.session = Some(machine.root.join(".codex"));
    assert_eq!(current(&machine), [false, false, false]);
}

#[test]
fn an_unknown_name_suggests_and_lists_accounts() {
    let machine = Machine::with_personal();
    let (text, json) = machine.refused("persnal");
    assert_eq!(
        text,
        "agent-usage: no account named \"persnal\". Did you mean \"personal\"?
Accounts: claude, codex, personal
Add one: agent-usage add <name> <dir>\n"
    );
    assert_eq!(
        json,
        json!({
            "kind": "unknown_account",
            "message": "no account named \"persnal\"",
            "accounts": ["claude", "codex", "personal"]
        })
    );
    let (text, _) = machine.refused("zzzzzz");
    assert!(text.starts_with("agent-usage: no account named \"zzzzzz\".\nAccounts:"));
    assert_eq!(machine.calls(), 0);
}

// --- accounts ---

#[test]
fn add_tracks_a_login_and_reads_its_agent_from_the_folder() {
    let machine = Machine::new();
    machine.login(".claude-personal", "claude");
    machine.login("work/codex", "codex");
    assert_eq!(
        machine.ok("add personal ~/.claude-personal"),
        "Added personal (Claude Code, ~/.claude-personal).\n"
    );
    machine.ok("add work work/codex --label Office");
    let config = machine.read("config").1;
    assert_eq!(
        config["accounts"][2],
        json!({"name": "personal", "agent": "claude", "dir": "~/.claude-personal", "label": "Personal"})
    );
    assert_eq!(
        config["accounts"][3],
        json!({"name": "work", "agent": "codex", "dir": "~/work/codex", "label": "Office"})
    );
}

#[test]
fn refused_adds() {
    let machine = Machine::with_personal();
    machine.login(".claude-x", "claude");
    std::fs::create_dir_all(machine.root.join("notes")).unwrap();
    for (line, kind, message) in [
        (
            "add work ~/.claude",
            "already_tracked",
            "~/.claude is already tracked as \"claude\".",
        ),
        (
            "add personal ~/.claude-personal/",
            "already_tracked",
            "~/.claude-personal is already tracked as \"personal\".",
        ),
        (
            "add personal ~/.claude-x",
            "name_taken",
            "\"personal\" is already the name of ~/.claude-personal.",
        ),
        (
            "add rename ~/.claude-x",
            "reserved_name",
            "\"rename\" is a command. Pick another name.",
        ),
        (
            "add all ~/.claude-x",
            "reserved_name",
            "\"all\" is reserved. Pick another name.",
        ),
        (
            "add work",
            "usage",
            "add needs a folder: agent-usage add work <dir>",
        ),
        (
            "add work ~/notes",
            "no_login",
            "no Claude Code or Codex login in ~/notes.",
        ),
        (
            "add work ~/nowhere",
            "no_login",
            "no Claude Code or Codex login in ~/nowhere.",
        ),
    ] {
        let (text, json) = machine.refused(line);
        assert_eq!(text, format!("agent-usage: {message}\n"));
        assert_eq!(json, json!({"kind": kind, "message": message}));
    }
    assert_eq!(
        machine.refused("add Work ~/.claude-x").1["kind"],
        "invalid_name"
    );
}

#[cfg(unix)]
#[test]
fn a_symlink_to_a_tracked_folder_is_the_same_login() {
    let machine = Machine::with_personal();
    let link = machine.root.join("link");
    std::os::unix::fs::symlink(machine.root.join(".claude-personal"), link).unwrap();
    assert_eq!(
        machine.refused("add work ~/link").1["kind"],
        "already_tracked"
    );
}

#[test]
fn rename_keeps_the_cache_and_the_history() {
    let mut machine = Machine::with_personal();
    for used in [10.0, 13.0, 16.0, 19.0] {
        machine.answer(".claude-personal", Ok(used));
        machine.read("personal");
        machine.now += Duration::hours(1);
    }
    machine.now -= Duration::hours(1);
    let before = machine.account("personal");
    assert_eq!(before["burn"]["pct_per_day"], 72);

    assert_eq!(
        machine.ok("rename personal home"),
        "Renamed personal to home. Cache and history kept.\n"
    );
    let calls = machine.calls();
    let after = machine.account("home");
    assert_eq!(machine.calls(), calls, "the cached reading is reused");
    assert_eq!(after["burn"], before["burn"]);
    assert_eq!(after["near"], before["near"]);
    assert_eq!(after["label"], "Home");
    assert_eq!(machine.names(), ["claude", "codex", "home"]);
}

#[test]
fn rename_changes_the_label_alone_or_with_the_name() {
    let machine = Machine::with_personal();
    let label = |machine: &Machine| machine.read("config").1["accounts"][2]["label"].take();
    machine.ok("rename personal personal --label=Mine");
    assert_eq!(label(&machine), "Mine");
    machine.ok("rename personal home");
    assert_eq!(label(&machine), "Mine");
    machine.ok("rename home home --label=");
    assert_eq!(label(&machine), "Home");
}

#[test]
fn refused_renames_and_removes() {
    let machine = Machine::with_personal();
    for (line, kind) in [
        ("rename personal claude", "name_taken"),
        ("rename personal add", "reserved_name"),
        ("rename personal 1x", "invalid_name"),
        ("rename nobody else", "unknown_account"),
        ("remove nobody", "unknown_account"),
    ] {
        assert_eq!(machine.refused(line).1["kind"], kind, "{line}");
    }
    assert_eq!(
        machine.refused("rename personal claude").0,
        "agent-usage: \"claude\" is already the name of ~/.claude.\n"
    );
}

#[test]
fn remove_forgets_the_numbers_and_says_how_to_undo() {
    let machine = Machine::with_personal();
    machine.answer(".claude-personal", Ok(42.0));
    machine.read("personal");
    assert_eq!(
        machine.ok("remove personal"),
        "Removed personal. Add it back with: agent-usage add personal ~/.claude-personal\n"
    );
    assert_eq!(std::fs::read_dir(machine.cache()).unwrap().count(), 0);
    assert_eq!(
        machine.ok("remove codex"),
        "Removed codex. Add it back with: agent-usage add codex\n"
    );
    machine.ok("add codex");
    machine.ok("remove codex");
    machine.ok("remove claude");
    assert_eq!(machine.names(), Vec::<String>::new());
    assert_eq!(machine.read("").0, 0);
    assert!(machine.ok("").starts_with("No accounts tracked."));
}

#[test]
fn a_change_answers_json_with_the_new_config() {
    let machine = Machine::with_personal();
    let after = machine.read("remove codex").1;
    assert_eq!(after, machine.read("config").1);
    assert_eq!(after["accounts"].as_array().unwrap().len(), 2);
}

// --- discovery ---

#[test]
fn add_alone_lists_untracked_logins() {
    let machine = Machine::new();
    machine.login(".claude", "claude");
    machine.login(".claude-personal", "claude");
    std::fs::create_dir_all(machine.root.join(".claude-empty")).unwrap();
    assert_eq!(
        machine.ok("add"),
        "Found here, not tracked yet:
  claude  ~/.claude-personal  signed in
Track it: agent-usage add personal ~/.claude-personal\n"
    );
    assert_eq!(
        machine.read("add").1,
        json!({"found": [{
            "agent": "claude", "dir": "~/.claude-personal", "name": "personal", "signed_in": true
        }]})
    );
    machine.ok("add personal ~/.claude-personal");
    assert_eq!(machine.read("add").1, json!({"found": []}));
    assert_eq!(machine.calls(), 0);
}

#[test]
fn suggested_names_are_valid_and_free() {
    let free = |_: &str| false;
    assert_eq!(suggest_name("claude", "", free), "claude");
    assert_eq!(suggest_name("claude", "-personal", free), "personal");
    assert_eq!(suggest_name("claude", "_My.Work", free), "my-work");
    assert_eq!(suggest_name("claude", "-2", free), "claude-2");
    assert_eq!(suggest_name("claude", "-all", free), "claude-all");
    let taken = |n: &str| ["work", "claude-work"].contains(&n);
    assert_eq!(suggest_name("claude", "-work", taken), "claude-work-2");
}

// --- config ---

#[test]
fn config_shows_the_file_and_the_settings() {
    let machine = Machine::with_personal();
    assert_eq!(
        machine.ok("config work_days 4"),
        "work_days = 4 (25% of the week a day)\n"
    );
    assert_eq!(
        machine.ok("config"),
        "file       ~/config/config.json
work_days  4 (25% of the week a day)
order      claude, codex, personal
accounts   claude    claude  ~/.claude
           codex     codex   ~/.codex
           personal  claude  ~/.claude-personal  \"Personal\"\n"
    );
    let json = machine.read("config").1;
    assert_eq!(json["path"], "~/config/config.json");
    assert_eq!(json["work_days"], 4);
    assert_eq!(json["daily_budget"], 25);
}

#[test]
fn order_lists_every_account_once_or_changes_nothing() {
    let machine = Machine::with_personal();
    assert_eq!(
        machine.ok("config order personal,claude,codex"),
        "order = personal, claude, codex\n"
    );
    assert_eq!(machine.names(), ["personal", "claude", "codex"]);
    assert_eq!(
        machine.refused("config order claude,codex").0,
        "agent-usage: order must list every account. Missing: personal.\n"
    );
    machine.refused("config order claude,codex,personal,claude");
    machine.refused("config order claude,codex,nobody");
}

#[test]
fn refused_settings() {
    let machine = Machine::with_personal();
    for value in ["0", "8", "-1", "4.5", "many"] {
        machine.refused(&format!("config work_days {value}"));
    }
    machine.refused("config daily_budget 15");
}

#[test]
fn a_broken_config_stops_everything_before_any_request() {
    let machine = Machine::new();
    std::fs::create_dir_all(machine.root.join("config")).unwrap();
    let body = "{\n  \"version\": 2,\n  \"work_dayz\": 4\n}\n";
    std::fs::write(machine.root.join("config/config.json"), body).unwrap();
    let (text, json) = machine.refused("");
    assert_eq!(
        text,
        "agent-usage: ~/config/config.json, line 3:
unknown key \"work_dayz\". Known keys: version, work_days, accounts.\n"
    );
    assert_eq!(
        json,
        json!({
            "kind": "config",
            "message": "unknown key \"work_dayz\"",
            "path": "~/config/config.json",
            "line": 3,
            "key": "work_dayz"
        })
    );
    machine.refused("add codex");
    machine.refused("config work_days 4");
    assert_eq!(machine.calls(), 0);
    // Neither needs the config.
    machine.ok("--version");
    machine.ok("--help");
}

// --- upgrade from version 1 ---

#[test]
fn the_upgrade_reports_on_stderr_and_carries_the_history_over() {
    let machine = Machine::new();
    let config = machine.root.join("config");
    std::fs::create_dir_all(&config).unwrap();
    std::fs::write(
        config.join("config.json"),
        r#"{"work_days": 5, "daily_budget": 15.0, "hyper_api_key": "sk-secret"}"#,
    )
    .unwrap();
    let hours_ago = |h| (machine.now - Duration::hours(h)).to_rfc3339();
    let history = |from: f64| {
        json!({"samples": [
            {"at": hours_ago(4), "used_pct": from},
            {"at": hours_ago(1), "used_pct": from + 4.0}
        ]})
        .to_string()
    };
    let cache = machine.cache();
    std::fs::create_dir_all(&cache).unwrap();
    std::fs::write(cache.join("codex.history.json"), history(10.0)).unwrap();
    std::fs::write(cache.join("claude-personal.history.json"), history(20.0)).unwrap();
    machine.answer(".codex", Ok(14.0));
    machine.answer(".claude-personal", Ok(24.0));

    let first = machine.run("--json");
    assert_eq!(first.code, 0);
    let report: Value = serde_json::from_str(&first.stdout).unwrap();
    assert_eq!(report["accounts"][1]["near"]["used_pct"], 4);
    assert!(first.stderr.starts_with("agent-usage: config upgraded"));
    assert!(first.stderr.contains("daily_budget 15 dropped"));
    assert!(!first.stderr.contains("sk-secret"));

    // Once only, and the app's old account keeps its history when it is added.
    machine.login(".claude-personal", "claude");
    machine.ok("add personal ~/.claude-personal");
    assert_eq!(machine.account("personal")["near"]["used_pct"], 4);
}

#[test]
fn an_old_history_is_not_given_to_another_folder() {
    let machine = Machine::new();
    let at = |h| (machine.now - Duration::hours(h)).to_rfc3339();
    let history = json!({"samples": [
        {"at": at(4), "used_pct": 1.0}, {"at": at(1), "used_pct": 20.0}
    ]});
    std::fs::create_dir_all(machine.cache()).unwrap();
    std::fs::write(
        machine.cache().join("claude-personal.history.json"),
        history.to_string(),
    )
    .unwrap();
    machine.login(".claude-other", "claude");
    machine.ok("add personal ~/.claude-other");
    machine.answer(".claude-other", Ok(24.0));
    let entry = machine.account("personal");
    assert!(entry.get("burn").is_none() && entry.get("near").is_none());
}

// --- version ---

#[test]
fn version_names_the_commit() {
    let machine = Machine::new();
    assert_eq!(
        machine.ok("--version"),
        format!("agent-usage {VERSION} ({COMMIT})\n")
    );
    let (_, json) = machine.read("--version");
    assert_eq!(json, json!({"version": VERSION, "commit": COMMIT}));
}
