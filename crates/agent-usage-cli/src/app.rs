//! The commands. Everything the process knows about its surroundings is in [`App`], so a test can
//! run the whole program without touching the user's files, Keychain or network.

use std::path::PathBuf;

use agent_usage_core::config::{check_label, check_name, BadName, COMMANDS};
use agent_usage_core::folder::{normalize, quote, same_folder};
use agent_usage_core::{Account, Config, ConfigFile, Home, Provider, Verdict, WorkDays};
use chrono::{DateTime, Local, Utc};
use serde::Serialize;
use serde_json::json;

use crate::args::{self, Command};
use crate::entry::{Entry, Num, Stamp, Subject};
use crate::failure::Failure;
use crate::phrase::Clock;
use crate::refresh::{refresh, Reading};
use crate::store::Store;
use crate::text;

const VERSION: &str = env!("CARGO_PKG_VERSION");
const COMMIT: &str = env!("AGENT_USAGE_COMMIT");

pub struct App {
    pub home: Home,
    pub cwd: PathBuf,
    pub config_dir: PathBuf,
    pub cache_dir: PathBuf,
    /// The config folder of the Claude Code session this runs in, if any.
    pub session_dir: Option<PathBuf>,
    pub providers: Vec<Box<dyn Provider>>,
    pub now: DateTime<Utc>,
}

#[derive(Debug, Default, PartialEq, Eq)]
pub struct Output {
    pub stdout: String,
    pub stderr: String,
    pub code: i32,
}

impl Output {
    fn ok(stdout: String) -> Self {
        Output {
            stdout,
            ..Default::default()
        }
    }

    fn json<T: Serialize>(value: &T) -> Self {
        match serde_json::to_string_pretty(value) {
            Ok(body) => Self::ok(body + "\n"),
            Err(e) => Self::failed(&Failure::new("internal", e.to_string()), false),
        }
    }

    fn failed(failure: &Failure, json: bool) -> Self {
        let mut output = if json {
            Self::json(&json!({ "error": failure }))
        } else {
            Output {
                stderr: format!("agent-usage: {}\n", failure.text()),
                ..Default::default()
            }
        };
        output.code = 2;
        output
    }

    pub fn no_home(json: bool) -> Self {
        Self::failed(&Failure::new("environment", "HOME is not set."), json)
    }
}

/// `agent-usage --json`.
#[derive(Serialize)]
struct Report {
    now: Stamp,
    work_days: u8,
    daily_budget: Num,
    accounts: Vec<Entry>,
}

/// `agent-usage config --json`, also the answer to every command that changes the config.
#[derive(Serialize)]
struct ConfigReport {
    path: String,
    work_days: u8,
    daily_budget: Num,
    accounts: Vec<AccountReport>,
}

#[derive(Serialize)]
struct AccountReport {
    name: String,
    agent: &'static str,
    dir: String,
    label: String,
}

/// A login on this machine that no account tracks.
#[derive(Serialize)]
struct Found {
    agent: &'static str,
    dir: String,
    name: String,
    signed_in: bool,
}

impl App {
    pub fn run(&self, args: &[String]) -> Output {
        let json = args::wants_json(args);
        let file = ConfigFile::new(
            &self.config_dir,
            self.home.clone(),
            self.providers.iter().map(|p| p.agent()).collect(),
        );
        let mut output = args::parse(args)
            .and_then(|command| self.dispatch(command, &file, json))
            .unwrap_or_else(|failure| Output::failed(&failure, json));
        if let Some(notice) = file.take_notice() {
            output.stderr = format!("agent-usage: {notice}\n{}", output.stderr);
        }
        output
    }

    fn dispatch(&self, command: Command, file: &ConfigFile, json: bool) -> Result<Output, Failure> {
        match command {
            Command::Help => Ok(Output::ok(include_str!("help.txt").into())),
            Command::AddHelp => Ok(Output::ok(include_str!("help_add.txt").into())),
            Command::Version if json => Ok(Output::json(
                &json!({ "version": VERSION, "commit": COMMIT }),
            )),
            Command::Version => Ok(Output::ok(format!("agent-usage {VERSION} ({COMMIT})\n"))),
            Command::Show { name, fresh } => self.show(&file.load()?, name.as_deref(), fresh, json),
            Command::Discover => Ok(self.discover(&file.load()?, json)),
            Command::Add { name, dir, label } => {
                let done = file.update(|config| {
                    let account = self.new_account(config, &name, dir.as_deref(), label)?;
                    let folder = self.home.shorten(&account.dir);
                    let done = format!("Added {name} ({}, {folder}).", account.agent.label);
                    if !account.own_dir {
                        self.adopt_history(&account);
                    }
                    config.accounts.push(account);
                    Ok::<_, Failure>(done)
                })?;
                self.changed(file, json, done)
            }
            Command::Remove { name } => {
                let removed = file.update(|config| {
                    let index = position(config, &name)?;
                    Ok::<_, Failure>(config.accounts.remove(index))
                })?;
                Store::new(&self.cache_dir, &removed).forget();
                let undo = self.add_command(&removed);
                let done = format!("Removed {name}. Add it back with: {undo}");
                self.changed(file, json, done)
            }
            Command::Rename { old, new, label } => {
                let done = file.update(|config| self.rename(config, &old, &new, label))?;
                self.changed(file, json, done)
            }
            Command::ShowConfig if json => Ok(self.config_report(file, &file.load()?)),
            Command::ShowConfig => Ok(self.config_text(file, &file.load()?)),
            Command::SetConfig { key, value } => {
                let done = file.update(|config| set(config, &key, &value))?;
                self.changed(file, json, done)
            }
        }
    }

    /// The answer to a command that changed the config: a sentence, or the whole new config.
    fn changed(&self, file: &ConfigFile, json: bool, done: String) -> Result<Output, Failure> {
        if json {
            Ok(self.config_report(file, &file.load()?))
        } else {
            Ok(Output::ok(done + "\n"))
        }
    }

    // --- reading usage ---

    fn show(
        &self,
        config: &Config,
        name: Option<&str>,
        fresh: bool,
        json: bool,
    ) -> Result<Output, Failure> {
        let accounts: Vec<&Account> = match name {
            Some(name) => vec![&config.accounts[position(config, name)?]],
            None => config.accounts.iter().collect(),
        };
        let clock = Clock {
            now: self.now,
            tz: &Local,
        };
        let entries: Vec<Entry> = accounts
            .iter()
            .zip(self.read(&accounts, fresh))
            .map(|(account, reading)| {
                let subject = Subject {
                    account,
                    provider: self.provider(account),
                    shell_dir: (!account.own_dir).then(|| self.home.shell_word(&account.dir)),
                    current: self.is_current(account),
                };
                Entry::new(&subject, reading, config.work_days, &clock)
            })
            .collect();

        let failed = !entries.is_empty() && entries.iter().all(|e| e.verdict == Verdict::Error);
        let mut output = if json {
            Output::json(&Report {
                now: Stamp(self.now),
                work_days: config.work_days.get(),
                daily_budget: Num(config.work_days.daily_budget()),
                accounts: entries,
            })
        } else {
            Output::ok(match (name, &entries[..]) {
                (Some(_), [entry]) => text::single(entry, config.work_days, &clock),
                (_, []) => {
                    "No accounts tracked. Add one: agent-usage add <name> <dir>\n".to_string()
                }
                _ => text::table(&entries, config.work_days, &clock),
            })
        };
        output.code = i32::from(failed);
        Ok(output)
    }

    /// Read every account at once, so one slow source delays the answer only by itself.
    fn read(&self, accounts: &[&Account], fresh: bool) -> Vec<Reading> {
        std::thread::scope(|scope| {
            let runs: Vec<_> = accounts
                .iter()
                .map(|account| {
                    let provider = self.provider(account);
                    scope
                        .spawn(move || refresh(account, provider, &self.cache_dir, fresh, self.now))
                })
                .collect();
            runs.into_iter()
                .map(|run| {
                    run.join()
                        .unwrap_or_else(|panic| std::panic::resume_unwind(panic))
                })
                .collect()
        })
    }

    fn provider(&self, account: &Account) -> &dyn Provider {
        self.providers
            .iter()
            .find(|p| p.agent() == account.agent)
            .expect("an account's agent comes from the providers")
            .as_ref()
    }

    /// Whether the calling session runs on `account`. Only a Claude Code session says which folder
    /// it uses, so no other agent is ever marked.
    fn is_current(&self, account: &Account) -> bool {
        account.agent.id == "claude"
            && self
                .session_dir
                .as_ref()
                .is_some_and(|dir| same_folder(dir, &account.dir))
    }

    // --- accounts ---

    fn new_account(
        &self,
        config: &Config,
        name: &str,
        dir: Option<&str>,
        label: Option<String>,
    ) -> Result<Account, Failure> {
        check_new_name(name)?;
        let by_name = self.providers.iter().find(|p| p.agent().id == name);
        let dir = match (dir, by_name) {
            (Some(raw), _) => self.folder(raw)?,
            (None, Some(provider)) => self.own_dir(provider.as_ref()),
            (None, None) => {
                return Err(Failure::usage(&format!(
                    "add needs a folder: agent-usage add {name} <dir>"
                )))
            }
        };
        let folder = self.home.shorten(&dir);
        if let Some(twin) = config.tracking(&dir) {
            return Err(Failure::new(
                "already_tracked",
                format!("{folder} is already tracked as \"{}\".", twin.name),
            ));
        }
        self.check_free(config, name)?;

        // The agent's own folder needs no login yet: its row says how to sign in.
        let own = by_name.filter(|p| dir == self.own_dir(p.as_ref()));
        let agent = match own {
            Some(provider) => provider.agent(),
            None => {
                let holders: Vec<_> = self
                    .providers
                    .iter()
                    .filter(|p| p.holds_login(&dir))
                    .collect();
                match holders[..] {
                    [one] => one.agent(),
                    [] => {
                        return Err(Failure::new(
                            "no_login",
                            format!("no Claude Code or Codex login in {folder}."),
                        ))
                    }
                    _ => {
                        return Err(Failure::new(
                            "no_login",
                            format!("{folder} holds more than one agent's login."),
                        ))
                    }
                }
            }
        };

        let mut account = Account::new(name, agent, dir, &self.home);
        account.custom_label = match label {
            Some(label) => parse_label(&label)?,
            // The agent's own folder would otherwise show the agent's name, not the one given.
            None if account.own_dir && name != agent.id => {
                Some(agent_usage_core::config::capitalize(name))
            }
            None => None,
        };
        Ok(account)
    }

    fn folder(&self, raw: &str) -> Result<PathBuf, Failure> {
        if raw.trim().is_empty() {
            return Err(Failure::usage("the folder is empty."));
        }
        Ok(self
            .home
            .expand(raw)
            .unwrap_or_else(|| normalize(&self.cwd.join(raw))))
    }

    fn own_dir(&self, provider: &dyn Provider) -> PathBuf {
        self.home.path().join(provider.agent().own_dir)
    }

    fn check_free(&self, config: &Config, name: &str) -> Result<(), Failure> {
        match config.account(name) {
            Some(taken) => Err(Failure::new(
                "name_taken",
                format!(
                    "\"{name}\" is already the name of {}.",
                    self.home.shorten(&taken.dir)
                ),
            )),
            None => Ok(()),
        }
    }

    fn rename(
        &self,
        config: &mut Config,
        old: &str,
        new: &str,
        label: Option<String>,
    ) -> Result<String, Failure> {
        let index = position(config, old)?;
        if new != old {
            check_new_name(new)?;
            self.check_free(config, new)?;
        }
        let relabeled = label.is_some();
        let account = &mut config.accounts[index];
        account.name = new.to_string();
        if let Some(label) = label {
            account.custom_label = parse_label(&label)?;
        }
        Ok(match (new != old, relabeled) {
            (true, _) => format!("Renamed {old} to {new}. Cache and history kept."),
            (false, true) => format!("{new} is now shown as \"{}\".", account.label()),
            (false, false) => format!("{new} is unchanged."),
        })
    }

    /// Take over the history the app kept for this login when accounts lived in its preferences,
    /// under an id made of the agent and the name. Only when the folder carries that id too: the
    /// files do not say which login they are from, and a name can be given to any folder.
    fn adopt_history(&self, account: &Account) {
        let prefix = format!("{}-", account.agent.id);
        let old_id = if account.name.starts_with(&prefix) {
            account.name.clone()
        } else {
            prefix + &account.name
        };
        let folder = account.dir.file_name().and_then(|name| name.to_str());
        if folder.and_then(|name| name.strip_prefix('.')) == Some(old_id.as_str()) {
            Store::new(&self.cache_dir, account).adopt(&old_id);
        }
    }

    fn add_command(&self, account: &Account) -> String {
        let mut command = format!("agent-usage add {}", account.name);
        if !(account.own_dir && account.name == account.agent.id) {
            command += &format!(" {}", self.home.shell_word(&account.dir));
        }
        if let Some(label) = &account.custom_label {
            command += &format!(" --label {}", quote(label));
        }
        command
    }

    // --- discovery ---

    /// Agent folders in the home directory that no account tracks. Reads no usage.
    fn discover(&self, config: &Config, json: bool) -> Output {
        let mut names: Vec<String> = std::fs::read_dir(self.home.path())
            .into_iter()
            .flatten()
            .filter_map(|e| e.ok()?.file_name().into_string().ok())
            .collect();
        names.sort();

        let mut found: Vec<(Account, bool)> = Vec::new();
        for provider in &self.providers {
            let agent = provider.agent();
            for folder in names.iter().filter(|n| n.starts_with(agent.own_dir)) {
                let dir = self.home.path().join(folder);
                let own = folder == agent.own_dir;
                if !dir.is_dir()
                    || config.tracking(&dir).is_some()
                    || found.iter().any(|(a, _)| same_folder(&a.dir, &dir))
                    || !(own || provider.holds_login(&dir))
                {
                    continue;
                }
                let suffix = &folder[agent.own_dir.len()..];
                let taken = |name: &str| {
                    config.account(name).is_some() || found.iter().any(|(a, _)| a.name == name)
                };
                let name = suggest_name(agent.id, suffix, taken);
                let signed_in = provider.signed_in(&dir);
                found.push((Account::new(&name, agent, dir, &self.home), signed_in));
            }
        }

        if json {
            let found: Vec<Found> = found
                .iter()
                .map(|(account, signed_in)| Found {
                    agent: account.agent.id,
                    dir: self.home.shorten(&account.dir),
                    name: account.name.clone(),
                    signed_in: *signed_in,
                })
                .collect();
            return Output::json(&json!({ "found": found }));
        }

        let Some((first, _)) = found.first() else {
            return Output::ok(
                "No other logins found. Looked for ~/.claude* and ~/.codex*.\n\
                 Track one from elsewhere: agent-usage add <name> <dir>\n"
                    .into(),
            );
        };
        let shorten = |a: &Account| self.home.shorten(&a.dir);
        let width = found.iter().map(|(a, _)| shorten(a).len()).max();
        let mut out = String::from("Found here, not tracked yet:\n");
        for (account, signed_in) in &found {
            out += &format!(
                "  {:<6}  {:<width$}  {}\n",
                account.agent.id,
                shorten(account),
                if *signed_in {
                    "signed in"
                } else {
                    "signed out"
                },
                width = width.unwrap_or(0),
            );
        }
        let which = if found.len() == 1 { "it" } else { "one" };
        out += &format!("Track {which}: {}\n", self.add_command(first));
        Output::ok(out)
    }

    // --- config ---

    fn config_report(&self, file: &ConfigFile, config: &Config) -> Output {
        Output::json(&ConfigReport {
            path: self.home.shorten(file.path()),
            work_days: config.work_days.get(),
            daily_budget: Num(config.work_days.daily_budget()),
            accounts: config
                .accounts
                .iter()
                .map(|a| AccountReport {
                    name: a.name.clone(),
                    agent: a.agent.id,
                    dir: self.home.shorten(&a.dir),
                    label: a.label(),
                })
                .collect(),
        })
    }

    fn config_text(&self, file: &ConfigFile, config: &Config) -> Output {
        let missing = if file.path().exists() {
            ""
        } else {
            " (not created yet, these are the defaults)"
        };
        let mut out = format!(
            "file       {}{missing}\nwork_days  {}\norder      {}\n",
            self.home.shorten(file.path()),
            split(config.work_days),
            config.names().join(", "),
        );
        let width = |f: fn(&Account) -> usize| config.accounts.iter().map(f).max().unwrap_or(0);
        let (names, agents) = (width(|a| a.name.len()), width(|a| a.agent.id.len()));
        for (i, a) in config.accounts.iter().enumerate() {
            let label = a.label();
            let label = if label == a.agent.label {
                String::new()
            } else {
                format!("  \"{label}\"")
            };
            out += &format!(
                "{:<9}  {:<names$}  {:<agents$}  {}{label}\n",
                if i == 0 { "accounts" } else { "" },
                a.name,
                a.agent.id,
                self.home.shorten(&a.dir),
            );
        }
        Output::ok(out)
    }
}

/// `4 (25% of the week a day)`.
fn split(days: WorkDays) -> String {
    format!(
        "{} ({}% of the week a day)",
        days.get(),
        days.daily_budget().round()
    )
}

fn set(config: &mut Config, key: &str, value: &str) -> Result<String, Failure> {
    match key {
        "work_days" => {
            let days = value.parse().ok().and_then(WorkDays::new);
            config.work_days =
                days.ok_or_else(|| Failure::new("invalid_value", "work_days must be 1 to 7."))?;
            Ok(format!("work_days = {}", split(config.work_days)))
        }
        "order" => {
            let names: Vec<&str> = value.split(',').map(str::trim).collect();
            let mut ordered: Vec<Account> = Vec::new();
            for name in names {
                let account = &config.accounts[position(config, name)?];
                if ordered.iter().any(|a| a.name == name) {
                    return Err(Failure::new(
                        "invalid_value",
                        format!("order lists \"{name}\" twice."),
                    ));
                }
                ordered.push(account.clone());
            }
            let missing: Vec<String> = config
                .names()
                .into_iter()
                .filter(|n| ordered.iter().all(|a| a.name != *n))
                .collect();
            if !missing.is_empty() {
                return Err(Failure::new(
                    "invalid_value",
                    format!(
                        "order must list every account. Missing: {}.",
                        missing.join(", ")
                    ),
                ));
            }
            config.accounts = ordered;
            Ok(format!("order = {}", config.names().join(", ")))
        }
        other => Err(Failure::usage(&format!(
            "unknown setting \"{}\". Settings: work_days, order.",
            other.escape_debug()
        ))),
    }
}

fn parse_label(label: &str) -> Result<Option<String>, Failure> {
    check_label(label).map_err(|e| Failure::new("invalid_value", e))
}

fn check_new_name(name: &str) -> Result<(), Failure> {
    check_name(name).map_err(|bad| {
        let kind = match bad {
            BadName::Reserved => "reserved_name",
            BadName::Invalid => "invalid_name",
        };
        Failure::new(kind, bad.message(name))
    })
}

/// Where `name` is in the config, or the full "no such account" answer.
fn position(config: &Config, name: &str) -> Result<usize, Failure> {
    if let Some(index) = config.accounts.iter().position(|a| a.name == name) {
        return Ok(index);
    }
    let names = config.names();
    let known = names.iter().map(String::as_str).chain(COMMANDS);
    let near = known
        .map(|word| (distance(name, word), word))
        .filter(|(d, word)| *d <= 2 && *d < word.chars().count())
        .min_by_key(|(d, _)| *d);
    let suggestion = near.map_or(String::new(), |(_, word)| {
        format!("Did you mean \"{word}\"?")
    });
    Err(Failure {
        hint: Some(format!(
            "{suggestion}\nAccounts: {}\nAdd one: agent-usage add <name> <dir>",
            if names.is_empty() {
                "none".to_string()
            } else {
                names.join(", ")
            }
        )),
        accounts: Some(names),
        ..Failure::new(
            "unknown_account",
            format!("no account named \"{}\"", name.escape_debug()),
        )
    })
}

/// Edits between two words (Levenshtein).
fn distance(a: &str, b: &str) -> usize {
    let b: Vec<char> = b.chars().collect();
    let mut row: Vec<usize> = (0..=b.len()).collect();
    for (i, ca) in a.chars().enumerate() {
        let mut diagonal = row[0];
        row[0] = i + 1;
        for (j, cb) in b.iter().enumerate() {
            let replace = diagonal + usize::from(ca != *cb);
            diagonal = row[j + 1];
            row[j + 1] = replace.min(row[j] + 1).min(diagonal + 1);
        }
    }
    row[b.len()]
}

/// A free, valid account name for a found folder: `-personal` becomes `personal`, and the agent's
/// own folder takes the agent's id.
fn suggest_name(agent: &str, suffix: &str, taken: impl Fn(&str) -> bool) -> String {
    let slug: String = suffix
        .to_ascii_lowercase()
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() { c } else { '-' })
        .collect();
    let slug = slug.trim_matches('-');
    let long = if slug.is_empty() {
        agent.to_string()
    } else {
        format!("{agent}-{slug}")
    };
    let numbered = (2..).map(|n| format!("{long}-{n}"));
    [slug.to_string(), long.clone()]
        .into_iter()
        .chain(numbered)
        .find(|name| check_name(name).is_ok() && !taken(name))
        .unwrap_or(long)
}

#[cfg(test)]
#[path = "app_tests.rs"]
mod tests;
