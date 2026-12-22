//! The config file: tracked accounts and the work days.
//!
//! `$XDG_CONFIG_HOME/agent-usage/config.json`, else `~/.config/agent-usage/config.json`. This crate
//! is its only writer; the app goes through the CLI.
//!
//! - A missing file means the defaults. A broken one is an error naming the line and key: falling
//!   back to defaults would turn a typo into wrong numbers with no symptom.
//! - Every change happens under a file lock, as read, modify, then an atomic rename.
//! - A file without a `version` is in the version 1 format and is upgraded in place on first load,
//!   after a copy of it is kept (see [`ConfigFile::load`]).

use std::cell::RefCell;
use std::fmt;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};

use serde::de::{DeserializeSeed, Error as _, MapAccess, SeqAccess, Visitor};
use serde::{Deserializer, Serialize};
use serde_json::Value;

use crate::budget::WorkDays;
use crate::folder::{same_folder, Home};
use crate::provider::Agent;

const VERSION: u64 = 2;

/// Words that are commands, now or by habit, and so can never name an account.
pub const COMMANDS: [&str; 5] = ["add", "remove", "rename", "config", "help"];
const RESERVED: [&str; 2] = ["all", "list"];

/// Version 1 keys with no version 2 equivalent.
const RETIRED_BUDGET: &str = "daily_budget";
const RETIRED_HYPER: [&str; 3] = ["reset_time", "total_credits", "hyper_api_key"];
const RETIRED_SECRET: &str = "hyper_api_key";

/// One tracked login: an agent and the config folder it reads.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Account {
    /// What the user types. Unique.
    pub name: String,
    pub agent: &'static Agent,
    /// Absolute path of the config folder.
    pub dir: PathBuf,
    /// Set only when it differs from the default; read it through [`Account::label`].
    pub custom_label: Option<String>,
    /// Whether `dir` is the agent's own folder in the home directory.
    pub own_dir: bool,
}

impl Account {
    pub fn new(name: &str, agent: &'static Agent, dir: PathBuf, home: &Home) -> Self {
        Account {
            name: name.to_string(),
            agent,
            own_dir: dir == home.path().join(agent.own_dir),
            dir,
            custom_label: None,
        }
    }

    /// The account on the agent's own folder.
    pub fn own(name: &str, agent: &'static Agent, home: &Home) -> Self {
        Self::new(name, agent, home.path().join(agent.own_dir), home)
    }

    /// The display name: the custom label, else the agent's for its own folder, else the name
    /// capitalized.
    pub fn label(&self) -> String {
        match &self.custom_label {
            Some(label) => label.clone(),
            None if self.own_dir => self.agent.label.to_string(),
            None => capitalize(&self.name),
        }
    }
}

pub fn capitalize(name: &str) -> String {
    let mut chars = name.chars();
    match chars.next() {
        Some(first) => first.to_uppercase().chain(chars).collect(),
        None => String::new(),
    }
}

/// Why a word cannot name an account.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BadName {
    Reserved,
    Invalid,
}

pub fn check_name(name: &str) -> Result<(), BadName> {
    if COMMANDS.contains(&name) || RESERVED.contains(&name) {
        return Err(BadName::Reserved);
    }
    let allowed = |c: char| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-';
    if name.starts_with(|c: char| c.is_ascii_lowercase()) && name.chars().all(allowed) {
        Ok(())
    } else {
        Err(BadName::Invalid)
    }
}

impl BadName {
    pub fn message(self, name: &str) -> String {
        match self {
            BadName::Reserved if COMMANDS.contains(&name) => {
                format!("\"{name}\" is a command. Pick another name.")
            }
            BadName::Reserved => format!("\"{name}\" is reserved. Pick another name."),
            BadName::Invalid => format!(
                "\"{}\" is not a valid name. Use a-z, 0-9 and dashes, starting with a letter.",
                name.escape_debug()
            ),
        }
    }
}

/// `label` trimmed, `None` when empty, an error when it would break a line of output.
pub fn check_label(label: &str) -> Result<Option<String>, &'static str> {
    let label = label.trim();
    if label.chars().any(char::is_control) {
        return Err("a label must be one line of text.");
    }
    Ok((!label.is_empty()).then(|| label.to_string()))
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Config {
    pub work_days: WorkDays,
    /// In display order.
    pub accounts: Vec<Account>,
}

impl Config {
    pub fn account(&self, name: &str) -> Option<&Account> {
        self.accounts.iter().find(|a| a.name == name)
    }

    /// The account that reads `dir`, compared as a folder rather than as text.
    pub fn tracking(&self, dir: &Path) -> Option<&Account> {
        self.accounts.iter().find(|a| same_folder(&a.dir, dir))
    }

    pub fn names(&self) -> Vec<String> {
        self.accounts.iter().map(|a| a.name.clone()).collect()
    }
}

/// A config file that cannot be used. Nothing is read or written past one.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ConfigError {
    pub message: String,
    /// How to fix it, when there is more to say.
    pub hint: Option<String>,
    /// The file, with the home directory as `~`.
    pub path: String,
    pub line: Option<usize>,
    pub key: Option<String>,
}

/// The config file on disk.
pub struct ConfigFile {
    path: PathBuf,
    home: Home,
    /// Every known agent. An absent `accounts` key means the own folder of each.
    agents: Vec<&'static Agent>,
    /// What the version 1 upgrade did, until [`ConfigFile::take_notice`].
    notice: RefCell<Option<String>>,
}

impl ConfigFile {
    pub fn new(dir: &Path, home: Home, agents: Vec<&'static Agent>) -> Self {
        ConfigFile {
            path: dir.join("config.json"),
            home,
            agents,
            notice: RefCell::new(None),
        }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    /// The report of an upgrade this instance performed, once.
    pub fn take_notice(&self) -> Option<String> {
        self.notice.borrow_mut().take()
    }

    /// Read the file, upgrading a version 1 file first.
    pub fn load(&self) -> Result<Config, ConfigError> {
        match self.read()? {
            None => Ok(self.defaults()),
            Some(raw) if is_version_1(&raw) => {
                let _lock = self.lock()?;
                self.load_locked()
            }
            Some(raw) => Ok(self.parse(&raw, false)?.config),
        }
    }

    /// Change the config under the write lock. Nothing is written when `change` fails or changes
    /// nothing.
    pub fn update<T, E: From<ConfigError>>(
        &self,
        change: impl FnOnce(&mut Config) -> Result<T, E>,
    ) -> Result<T, E> {
        let _lock = self.lock()?;
        let before = self.load_locked()?;
        let mut config = before.clone();
        let result = change(&mut config)?;
        if config != before {
            self.write(&config)?;
        }
        Ok(result)
    }

    fn load_locked(&self) -> Result<Config, ConfigError> {
        match self.read()? {
            None => Ok(self.defaults()),
            // Read again under the lock: another process may have finished the upgrade.
            Some(raw) if is_version_1(&raw) => self.upgrade(&raw),
            Some(raw) => Ok(self.parse(&raw, false)?.config),
        }
    }

    fn defaults(&self) -> Config {
        Config {
            work_days: WorkDays::default(),
            accounts: self
                .agents
                .iter()
                .map(|agent| Account::own(agent.id, agent, &self.home))
                .collect(),
        }
    }

    fn upgrade(&self, raw: &str) -> Result<Config, ConfigError> {
        let parsed = self.parse(raw, true)?;
        let backup = self
            .back_up(raw)
            .map_err(|e| self.error(format!("could not keep a copy before upgrading: {e}")))?;
        self.write(&parsed.config)?;
        // Behind a symlink the copy is beside the real file, so its name alone would not find it.
        let backup = match fs::read_link(&self.path) {
            Ok(_) => self.home.shorten(&self.real_path().with_file_name(backup)),
            Err(_) => backup,
        };
        *self.notice.borrow_mut() = Some(notice(&parsed, &backup));
        Ok(parsed.config)
    }

    /// Keep `raw` next to the config, readable by its owner only, and return the file name. An
    /// existing copy is reused when identical and otherwise left alone in favor of a new name.
    fn back_up(&self, raw: &str) -> io::Result<String> {
        let dir = self.real_path();
        for n in 1..100 {
            let name = match n {
                1 => "config.v1.bak.json".to_string(),
                n => format!("config.v1.bak.{n}.json"),
            };
            let path = dir.with_file_name(&name);
            match create_private(&path) {
                Ok(mut file) => {
                    file.write_all(raw.as_bytes())?;
                    file.sync_all()?;
                    return Ok(name);
                }
                Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {
                    if fs::read(&path).is_ok_and(|old| old == raw.as_bytes()) {
                        restrict(&path)?;
                        return Ok(name);
                    }
                }
                Err(e) => return Err(e),
            }
        }
        Err(io::Error::other("too many copies already"))
    }

    fn read(&self) -> Result<Option<String>, ConfigError> {
        match fs::read_to_string(&self.path) {
            Ok(raw) => Ok(Some(raw)),
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(e) => Err(self.error(format!("could not read the file: {e}"))),
        }
    }

    /// Where the bytes live. The config may be a symlink into a dotfiles folder, and a rename onto
    /// the link itself would replace it with a plain file, also when its target does not exist yet.
    fn real_path(&self) -> PathBuf {
        fs::canonicalize(&self.path)
            .or_else(|_| fs::read_link(&self.path).map(|to| self.path.with_file_name(to)))
            .unwrap_or_else(|_| self.path.clone())
    }

    fn lock(&self) -> Result<File, ConfigError> {
        let open = || {
            if let Some(dir) = self.path.parent() {
                fs::create_dir_all(dir)?;
            }
            let file = OpenOptions::new()
                .create(true)
                .append(true)
                .open(self.path.with_file_name("config.lock"))?;
            file.lock()?;
            Ok(file)
        };
        open().map_err(|e: io::Error| self.error(format!("could not lock the file: {e}")))
    }

    fn write(&self, config: &Config) -> Result<(), ConfigError> {
        let accounts = config.accounts.iter().map(|a| AccountOut {
            name: &a.name,
            agent: a.agent.id,
            dir: (!a.own_dir).then(|| self.home.shorten(&a.dir)),
            label: a.custom_label.as_deref(),
        });
        let out = ConfigOut {
            version: VERSION,
            work_days: config.work_days.get(),
            accounts: accounts.collect(),
        };
        let mut body = serde_json::to_string_pretty(&out)
            .map_err(|e| self.error(format!("could not write the file: {e}")))?;
        body.push('\n');
        write_atomic(&self.real_path(), body.as_bytes())
            .map_err(|e| self.error(format!("could not write the file: {e}")))
    }

    fn error(&self, message: String) -> ConfigError {
        ConfigError {
            message,
            hint: None,
            path: self.home.shorten(&self.path),
            line: None,
            key: None,
        }
    }

    fn parse(&self, raw: &str, version_1: bool) -> Result<Parsed, ConfigError> {
        let raw = if version_1 && raw.trim().is_empty() {
            "{}"
        } else {
            raw
        };
        let trace = Trace::default();
        let mut json = serde_json::Deserializer::from_str(raw);
        let result = FileSeed {
            file: self,
            trace: &trace,
            version_1,
        }
        .deserialize(&mut json)
        .and_then(|parsed| json.end().map(|()| parsed));

        result.map_err(|e| {
            let suffix = format!(" at line {} column {}", e.line(), e.column());
            let text = e.to_string();
            ConfigError {
                message: text.strip_suffix(&suffix).unwrap_or(&text).to_string(),
                hint: trace.hint.take(),
                line: (e.line() > 0).then(|| e.line()),
                // A syntax error is about the text, not about the last key that parsed.
                key: trace.key.take().filter(|_| e.is_data()),
                ..self.error(String::new())
            }
        })
    }
}

fn is_version_1(raw: &str) -> bool {
    raw.trim().is_empty()
        || matches!(serde_json::from_str(raw), Ok(Value::Object(map)) if !map.contains_key("version"))
}

/// What the upgrade tells the user. Names every dropped key; never prints a secret's value.
fn notice(parsed: &Parsed, backup: &str) -> String {
    let mut out = String::from("config upgraded to version 2.\n");
    let days = parsed.config.work_days;
    if let Some(from) = &parsed.clamped_work_days {
        out += &format!(
            "  work_days {from} is outside 1 to 7. It is now {days}.\n",
            days = days.get()
        );
    }
    if let Some(budget) = &parsed.daily_budget {
        let budget = budget
            .as_f64()
            .map_or(budget.to_string(), |n| n.to_string());
        out += &format!(
            "  daily_budget {budget} dropped. Pace is now {}% a day\n    (100 / {} work days), as the app already showed.\n",
            days.daily_budget().round(),
            days.get(),
        );
    }
    let hyper = &parsed.dropped_hyper;
    if !hyper.is_empty() {
        out += &format!(
            "  {} dropped:\n    Hyper is no longer supported.\n",
            hyper.join(", ")
        );
    }
    if hyper.contains(&RETIRED_SECRET) {
        out += &format!(
            "The original, with the Hyper key, is in\n{backup}. Delete it once the key is revoked."
        );
    } else {
        out += &format!("The original is in {backup}.");
    }
    out
}

struct Parsed {
    config: Config,
    daily_budget: Option<Value>,
    dropped_hyper: Vec<&'static str>,
    clamped_work_days: Option<Value>,
}

#[derive(Serialize)]
struct ConfigOut<'a> {
    version: u64,
    work_days: u8,
    accounts: Vec<AccountOut<'a>>,
}

#[derive(Serialize)]
struct AccountOut<'a> {
    name: &'a str,
    agent: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    dir: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    label: Option<&'a str>,
}

/// The key being read, and a hint, for the error that may follow. serde errors carry a line but
/// not a key.
#[derive(Default)]
struct Trace {
    key: RefCell<Option<String>>,
    hint: RefCell<Option<String>>,
}

impl Trace {
    fn next_key<'de, A: MapAccess<'de>>(
        &self,
        map: &mut A,
        seen: &mut Vec<String>,
    ) -> Result<Option<String>, A::Error> {
        let Some(key) = map.next_key::<String>()? else {
            return Ok(None);
        };
        *self.key.borrow_mut() = Some(key.clone());
        if seen.contains(&key) {
            return Err(A::Error::custom(format!("\"{key}\" is set twice")));
        }
        seen.push(key.clone());
        Ok(Some(key))
    }

    fn unknown<E: serde::de::Error>(&self, what: &str, key: &str, known: &str) -> E {
        *self.hint.borrow_mut() = Some(format!("Known {what}s: {known}."));
        E::custom(format!("unknown {what} \"{key}\""))
    }

    fn missing<E: serde::de::Error>(&self, key: &str) -> E {
        *self.key.borrow_mut() = Some(key.to_string());
        E::custom(format!("an account has no \"{key}\""))
    }
}

struct FileSeed<'a> {
    file: &'a ConfigFile,
    trace: &'a Trace,
    version_1: bool,
}

impl<'de> DeserializeSeed<'de> for FileSeed<'_> {
    type Value = Parsed;

    fn deserialize<D: Deserializer<'de>>(self, deserializer: D) -> Result<Parsed, D::Error> {
        deserializer.deserialize_map(self)
    }
}

impl<'de> Visitor<'de> for FileSeed<'_> {
    type Value = Parsed;

    fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str("a JSON object")
    }

    fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<Parsed, A::Error> {
        let mut parsed = Parsed {
            config: self.file.defaults(),
            daily_budget: None,
            dropped_hyper: Vec::new(),
            clamped_work_days: None,
        };
        let mut seen = Vec::new();
        while let Some(key) = self.trace.next_key(&mut map, &mut seen)? {
            match key.as_str() {
                "version" => {
                    let version: Value = map.next_value()?;
                    if version.as_u64() != Some(VERSION) {
                        return Err(A::Error::custom(format!(
                            "version {version} is not supported, only {VERSION}"
                        )));
                    }
                }
                "work_days" => {
                    let value: Value = map.next_value()?;
                    parsed.config.work_days = match value.as_u64().and_then(WorkDays::new) {
                        Some(days) => days,
                        None if self.version_1 && value.is_null() => WorkDays::default(),
                        None if self.version_1 && value.is_u64() => {
                            let nearest = value.as_u64().unwrap_or(0).clamp(1, 7);
                            parsed.clamped_work_days = Some(value);
                            WorkDays::new(nearest).unwrap_or_default()
                        }
                        None => return Err(A::Error::custom("work_days must be 1 to 7")),
                    };
                }
                "accounts" if !self.version_1 => {
                    parsed.config.accounts = map.next_value_seed(AccountsSeed {
                        file: self.file,
                        trace: self.trace,
                    })?;
                }
                "accounts" => {
                    return Err(A::Error::custom("\"accounts\" needs \"version\": 2"));
                }
                RETIRED_BUDGET if self.version_1 => {
                    parsed.daily_budget = Some(map.next_value::<Value>()?).filter(|v| !v.is_null());
                }
                other => {
                    let hyper = RETIRED_HYPER.into_iter().find(|k| *k == other);
                    let Some(hyper) = hyper.filter(|_| self.version_1) else {
                        let known = "version, work_days, accounts";
                        return Err(self.trace.unknown("key", other, known));
                    };
                    if !map.next_value::<Value>()?.is_null() {
                        parsed.dropped_hyper.push(hyper);
                    }
                }
            }
        }
        // Report in a fixed order, whatever the file's.
        parsed
            .dropped_hyper
            .sort_by_key(|k| RETIRED_HYPER.iter().position(|r| r == k));
        Ok(parsed)
    }
}

struct AccountsSeed<'a> {
    file: &'a ConfigFile,
    trace: &'a Trace,
}

impl<'de> DeserializeSeed<'de> for AccountsSeed<'_> {
    type Value = Vec<Account>;

    fn deserialize<D: Deserializer<'de>>(self, deserializer: D) -> Result<Self::Value, D::Error> {
        deserializer.deserialize_seq(self)
    }
}

impl<'de> Visitor<'de> for AccountsSeed<'_> {
    type Value = Vec<Account>;

    fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str("a list of accounts")
    }

    fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Self::Value, A::Error> {
        let mut accounts = Vec::new();
        while let Some(account) = seq.next_element_seed(AccountSeed {
            file: self.file,
            trace: self.trace,
            earlier: &accounts,
        })? {
            accounts.push(account);
        }
        Ok(accounts)
    }
}

struct AccountSeed<'a> {
    file: &'a ConfigFile,
    trace: &'a Trace,
    earlier: &'a [Account],
}

impl<'de> DeserializeSeed<'de> for AccountSeed<'_> {
    type Value = Account;

    fn deserialize<D: Deserializer<'de>>(self, deserializer: D) -> Result<Account, D::Error> {
        deserializer.deserialize_map(self)
    }
}

impl<'de> Visitor<'de> for AccountSeed<'_> {
    type Value = Account;

    fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str("an account object")
    }

    fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<Account, A::Error> {
        let home = &self.file.home;
        let (mut name, mut agent, mut dir, mut label) = (None, None, None, None);
        let mut seen = Vec::new();
        while let Some(key) = self.trace.next_key(&mut map, &mut seen)? {
            match key.as_str() {
                "name" => {
                    let value: String = map.next_value()?;
                    check_name(&value).map_err(|e| A::Error::custom(e.message(&value)))?;
                    if self.earlier.iter().any(|a| a.name == value) {
                        return Err(A::Error::custom(format!("two accounts named \"{value}\"")));
                    }
                    name = Some(value);
                }
                "agent" => {
                    let value: String = map.next_value()?;
                    let agents = &self.file.agents;
                    let Some(found) = agents.iter().copied().find(|a| a.id == value) else {
                        let known: Vec<_> = agents.iter().map(|a| a.id).collect();
                        return Err(self.trace.unknown("agent", &value, &known.join(", ")));
                    };
                    agent = Some(found);
                }
                "dir" => {
                    let value: String = map.next_value()?;
                    let Some(path) = home.expand(&value) else {
                        return Err(A::Error::custom("dir must start with / or ~/"));
                    };
                    dir = Some(path);
                }
                "label" => {
                    let value: String = map.next_value()?;
                    label = check_label(&value).map_err(A::Error::custom)?;
                }
                other => {
                    let known = "name, agent, dir, label";
                    return Err(self.trace.unknown("key", other, known));
                }
            }
        }

        let name = name.ok_or_else(|| self.trace.missing("name"))?;
        let agent = agent.ok_or_else(|| self.trace.missing("agent"))?;
        let mut account = match dir {
            Some(dir) => Account::new(&name, agent, dir, home),
            None => Account::own(&name, agent, home),
        };
        account.custom_label = label;
        if let Some(twin) = self
            .earlier
            .iter()
            .find(|a| same_folder(&a.dir, &account.dir))
        {
            return Err(A::Error::custom(format!(
                "\"{}\" and \"{name}\" track the same folder",
                twin.name
            )));
        }
        Ok(account)
    }
}

/// Replace `path` with `contents`, readable by its owner only. Readers see the old file or the new
/// one, never a part of either.
pub fn write_atomic(path: &Path, contents: &[u8]) -> io::Result<()> {
    static COUNTER: AtomicU32 = AtomicU32::new(0);
    let unique = COUNTER.fetch_add(1, Ordering::Relaxed);
    let name = path.file_name().unwrap_or_default().to_string_lossy();
    let tmp = path.with_file_name(format!(".{name}.{}.{unique}.tmp", std::process::id()));

    // A crashed process with the same id may have left one behind.
    let _ = fs::remove_file(&tmp);
    let result = create_private(&tmp).and_then(|mut file| {
        file.write_all(contents)?;
        file.sync_all()?;
        fs::rename(&tmp, path)
    });
    if result.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    result
}

/// Create a file that must not exist yet, owner-only from its first moment.
fn create_private(path: &Path) -> io::Result<File> {
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    options.open(path)
}

#[cfg(unix)]
fn restrict(path: &Path) -> io::Result<()> {
    use std::os::unix::fs::PermissionsExt;
    fs::set_permissions(path, fs::Permissions::from_mode(0o600))
}

#[cfg(not(unix))]
fn restrict(_path: &Path) -> io::Result<()> {
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    static CLAUDE: Agent = Agent {
        id: "claude",
        label: "Claude Code",
        own_dir: ".claude",
    };
    static CODEX: Agent = Agent {
        id: "codex",
        label: "Codex",
        own_dir: ".codex",
    };

    /// The keys and values a version 1 file from the field holds.
    const VERSION_1: &str = r#"{
  "work_days": 5,
  "daily_budget": 15.0,
  "reset_time": "Sun 18:00 local",
  "total_credits": 1527,
  "hyper_api_key": "sk-secret"
}
"#;

    /// A config folder of its own, removed when dropped.
    struct Sandbox(PathBuf);

    impl Sandbox {
        fn new() -> Self {
            static N: AtomicU32 = AtomicU32::new(0);
            let n = N.fetch_add(1, Ordering::Relaxed);
            let dir = std::env::temp_dir().join(format!("au-config-{}-{n}", std::process::id()));
            let _ = fs::remove_dir_all(&dir);
            fs::create_dir_all(&dir).unwrap();
            Sandbox(fs::canonicalize(dir).unwrap())
        }

        fn with(contents: &str) -> Self {
            let sandbox = Self::new();
            fs::write(sandbox.0.join("config.json"), contents).unwrap();
            sandbox
        }

        fn file(&self) -> ConfigFile {
            ConfigFile::new(&self.0, Home::new(&self.0), vec![&CLAUDE, &CODEX])
        }

        fn read(&self, name: &str) -> String {
            fs::read_to_string(self.0.join(name)).unwrap()
        }

        fn names(&self) -> Vec<String> {
            let mut names: Vec<String> = fs::read_dir(&self.0)
                .unwrap()
                .map(|e| e.unwrap().file_name().into_string().unwrap())
                .collect();
            names.sort();
            names
        }
    }

    impl Drop for Sandbox {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn load_error(contents: &str) -> ConfigError {
        Sandbox::with(contents).file().load().unwrap_err()
    }

    #[cfg(unix)]
    fn mode(path: &Path) -> u32 {
        use std::os::unix::fs::PermissionsExt;
        fs::metadata(path).unwrap().permissions().mode() & 0o777
    }

    #[test]
    fn a_missing_file_means_the_defaults_and_is_not_created() {
        let sandbox = Sandbox::new();
        let config = sandbox.file().load().unwrap();
        assert_eq!(config.names(), ["claude", "codex"]);
        assert_eq!(config.work_days.get(), 5);
        assert!(sandbox.names().is_empty());
    }

    #[test]
    fn a_full_file_round_trips() {
        let body = r#"{
  "version": 2,
  "work_days": 4,
  "accounts": [
    {
      "name": "claude",
      "agent": "claude"
    },
    {
      "name": "personal",
      "agent": "claude",
      "dir": "~/.claude-personal",
      "label": "Mine"
    }
  ]
}
"#;
        let sandbox = Sandbox::with(body);
        let file = sandbox.file();
        let config = file.load().unwrap();
        assert_eq!(config.accounts[0].label(), "Claude Code");
        assert_eq!(config.accounts[1].label(), "Mine");
        assert_eq!(config.accounts[1].dir, sandbox.0.join(".claude-personal"));
        file.write(&config).unwrap();
        assert_eq!(sandbox.read("config.json"), body);
    }

    #[test]
    fn absent_accounts_mean_every_agent_and_an_empty_list_means_none() {
        let accounts = |raw| Sandbox::with(raw).file().load().unwrap().names();
        assert_eq!(accounts(r#"{"version": 2}"#), ["claude", "codex"]);
        assert!(accounts(r#"{"version": 2, "accounts": []}"#).is_empty());
    }

    #[test]
    fn an_unknown_key_is_reported_with_its_line() {
        let err = load_error("{\n  \"version\": 2,\n  \"work_dayz\": 4\n}\n");
        assert_eq!(err.message, "unknown key \"work_dayz\"");
        assert_eq!(
            err.hint.as_deref(),
            Some("Known keys: version, work_days, accounts.")
        );
        assert_eq!((err.line, err.key.as_deref()), (Some(3), Some("work_dayz")));
        assert_eq!(err.path, "~/config.json");
    }

    #[test]
    fn a_retired_key_is_accepted_only_in_a_version_1_file() {
        let err = load_error(r#"{"version": 2, "hyper_api_key": "sk-secret"}"#);
        assert_eq!(err.key.as_deref(), Some("hyper_api_key"));
        assert!(!format!("{err:?}").contains("sk-secret"));
    }

    #[test]
    fn a_broken_account_is_reported_by_line_and_key() {
        let account = |body: &str| {
            load_error(&format!(
                "{{\"version\": 2, \"accounts\": [\n{{\"name\": \"claude\", \"agent\": \"claude\"}},\n{body}\n]}}"
            ))
        };
        for (body, key, message) in [
            (
                r#"{"name": "add", "agent": "codex"}"#,
                "name",
                "is a command",
            ),
            (
                r#"{"name": "all", "agent": "codex"}"#,
                "name",
                "is reserved",
            ),
            (
                r#"{"name": "Work", "agent": "codex"}"#,
                "name",
                "not a valid name",
            ),
            (
                r#"{"name": "claude", "agent": "codex"}"#,
                "name",
                "two accounts",
            ),
            (
                r#"{"name": "x", "agent": "hyper"}"#,
                "agent",
                "unknown agent",
            ),
            (
                r#"{"name": "x", "agent": "codex", "dir": "rel"}"#,
                "dir",
                "must start with",
            ),
            (r#"{"name": "x"}"#, "agent", "no \"agent\""),
            (
                r#"{"name": "x", "agent": "claude", "dir": "~/.claude/"}"#,
                "dir",
                "same folder",
            ),
        ] {
            let err = account(body);
            assert_eq!(
                (err.line, err.key.as_deref()),
                (Some(3), Some(key)),
                "{body}"
            );
            assert!(err.message.contains(message), "{body}: {}", err.message);
        }
    }

    #[test]
    fn other_broken_files_are_errors_and_stay_untouched() {
        for raw in [
            "{",
            "[]",
            "{} x",
            r#"{"version": 3}"#,
            r#"{"version": "2"}"#,
            r#"{"version": 2, "work_days": 0}"#,
            r#"{"version": 2, "work_days": 8}"#,
            r#"{"version": 2, "work_days": 4, "work_days": 5}"#,
            r#"{"work_dayz": 5}"#,
            r#"{"accounts": []}"#,
        ] {
            let sandbox = Sandbox::with(raw);
            assert!(sandbox.file().load().is_err(), "{raw}");
            assert_eq!(sandbox.read("config.json"), raw);
            assert!(!sandbox.0.join("config.v1.bak.json").exists());
        }
    }

    #[test]
    fn a_syntax_error_names_a_line_but_no_key() {
        let err = load_error("{\n  \"version\": 2,\n  \"work_days\": \n}");
        assert_eq!((err.line, err.key), (Some(4), None));
    }

    #[test]
    fn the_upgrade_keeps_a_private_copy_and_reports_every_dropped_key() {
        let sandbox = Sandbox::with(VERSION_1);
        let file = sandbox.file();
        let config = file.load().unwrap();
        assert_eq!(config.names(), ["claude", "codex"]);
        assert_eq!(
            file.take_notice().unwrap(),
            "config upgraded to version 2.
  daily_budget 15 dropped. Pace is now 20% a day
    (100 / 5 work days), as the app already showed.
  reset_time, total_credits, hyper_api_key dropped:
    Hyper is no longer supported.
The original, with the Hyper key, is in
config.v1.bak.json. Delete it once the key is revoked."
        );
        assert_eq!(sandbox.read("config.v1.bak.json"), VERSION_1);
        assert!(!sandbox.read("config.json").contains("sk-secret"));
        assert!(sandbox.read("config.json").contains("\"version\": 2"));
        #[cfg(unix)]
        for name in ["config.json", "config.v1.bak.json"] {
            assert_eq!(mode(&sandbox.0.join(name)), 0o600, "{name}");
        }
    }

    #[test]
    fn the_upgrade_runs_once() {
        let sandbox = Sandbox::with(VERSION_1);
        sandbox.file().load().unwrap();
        let upgraded = sandbox.read("config.json");

        let again = sandbox.file();
        again.load().unwrap();
        assert_eq!(again.take_notice(), None);
        assert_eq!(sandbox.read("config.json"), upgraded);
        assert_eq!(
            sandbox.names(),
            ["config.json", "config.lock", "config.v1.bak.json"]
        );
    }

    #[test]
    fn concurrent_upgrades_make_one_copy_and_one_report() {
        let sandbox = Sandbox::with(VERSION_1);
        let notices: Vec<_> = std::thread::scope(|scope| {
            let runs: Vec<_> = (0..8)
                .map(|_| {
                    scope.spawn(|| {
                        let file = sandbox.file();
                        file.load().unwrap();
                        file.take_notice()
                    })
                })
                .collect();
            runs.into_iter().filter_map(|r| r.join().unwrap()).collect()
        });
        assert_eq!(notices.len(), 1);
        assert_eq!(sandbox.read("config.v1.bak.json"), VERSION_1);
        assert_eq!(
            sandbox.names(),
            ["config.json", "config.lock", "config.v1.bak.json"]
        );
    }

    #[test]
    fn an_existing_copy_is_never_overwritten() {
        let sandbox = Sandbox::with(VERSION_1);
        fs::write(sandbox.0.join("config.v1.bak.json"), "older").unwrap();
        let file = sandbox.file();
        file.load().unwrap();
        assert_eq!(sandbox.read("config.v1.bak.json"), "older");
        assert_eq!(sandbox.read("config.v1.bak.2.json"), VERSION_1);
        assert!(file.take_notice().unwrap().contains("config.v1.bak.2.json"));
    }

    #[cfg(unix)]
    #[test]
    fn a_failed_copy_stops_the_upgrade() {
        use std::os::unix::fs::PermissionsExt;
        let sandbox = Sandbox::with(VERSION_1);
        // The lock exists, so only creating the copy can fail.
        fs::write(sandbox.0.join("config.lock"), "").unwrap();
        fs::set_permissions(&sandbox.0, fs::Permissions::from_mode(0o500)).unwrap();
        let result = sandbox.file().load();
        fs::set_permissions(&sandbox.0, fs::Permissions::from_mode(0o700)).unwrap();
        assert!(result
            .unwrap_err()
            .message
            .contains("could not keep a copy"));
        assert_eq!(sandbox.read("config.json"), VERSION_1);
    }

    #[test]
    fn an_out_of_range_split_from_version_1_is_kept_in_range_and_reported() {
        let sandbox = Sandbox::with(r#"{"work_days": 9, "daily_budget": null}"#);
        let file = sandbox.file();
        assert_eq!(file.load().unwrap().work_days.get(), 7);
        let notice = file.take_notice().unwrap();
        assert!(notice.contains("work_days 9"), "{notice}");
        assert!(!notice.contains("daily_budget"), "{notice}");
        assert!(notice.ends_with("The original is in config.v1.bak.json."));
    }

    #[test]
    fn concurrent_changes_are_all_kept() {
        let sandbox = Sandbox::new();
        std::thread::scope(|scope| {
            for n in 0..12 {
                let sandbox = &sandbox;
                scope.spawn(move || {
                    let dir = sandbox.0.join(format!("d{n}"));
                    let home = Home::new(&sandbox.0);
                    sandbox
                        .file()
                        .update(|config| {
                            let account = Account::new(&format!("a{n}"), &CLAUDE, dir, &home);
                            config.accounts.push(account);
                            Ok::<_, ConfigError>(())
                        })
                        .unwrap();
                });
            }
        });
        assert_eq!(sandbox.file().load().unwrap().accounts.len(), 14);
        assert_eq!(sandbox.names(), ["config.json", "config.lock"]);
    }

    #[test]
    fn a_failed_change_writes_nothing() {
        let sandbox = Sandbox::new();
        let result = sandbox.file().update(|config| {
            config.accounts.clear();
            Err::<(), _>(ConfigError {
                message: "no".into(),
                hint: None,
                path: String::new(),
                line: None,
                key: None,
            })
        });
        assert!(result.is_err());
        assert_eq!(sandbox.names(), ["config.lock"]);
    }

    #[cfg(unix)]
    #[test]
    fn a_symlinked_config_stays_a_symlink() {
        let sandbox = Sandbox::new();
        let dotfiles = Sandbox::with(r#"{"version": 2}"#);
        let link = sandbox.0.join("config.json");
        std::os::unix::fs::symlink(dotfiles.0.join("config.json"), &link).unwrap();
        sandbox
            .file()
            .update(|config| {
                config.accounts.pop();
                Ok::<_, ConfigError>(())
            })
            .unwrap();
        assert!(fs::symlink_metadata(&link).unwrap().is_symlink());
        assert!(!dotfiles.read("config.json").contains("codex"));
    }

    #[cfg(unix)]
    #[test]
    fn a_config_linked_to_a_missing_file_is_written_through_the_link() {
        let (sandbox, dotfiles) = (Sandbox::new(), Sandbox::new());
        let link = sandbox.0.join("config.json");
        std::os::unix::fs::symlink(dotfiles.0.join("config.json"), &link).unwrap();
        sandbox
            .file()
            .update(|config| {
                config.accounts.pop();
                Ok::<_, ConfigError>(())
            })
            .unwrap();
        assert!(fs::symlink_metadata(&link).unwrap().is_symlink());
        assert_eq!(dotfiles.names(), ["config.json"]);
    }

    #[cfg(unix)]
    #[test]
    fn a_copy_kept_behind_a_symlink_is_reported_with_its_folder() {
        let (sandbox, dotfiles) = (Sandbox::new(), Sandbox::with(VERSION_1));
        let link = sandbox.0.join("config.json");
        std::os::unix::fs::symlink(dotfiles.0.join("config.json"), link).unwrap();
        let file = sandbox.file();
        file.load().unwrap();
        let folder = dotfiles.0.file_name().unwrap().to_str().unwrap();
        let notice = file.take_notice().unwrap();
        assert!(notice.contains(&format!("{folder}/config.v1.bak.json")));
    }
}
