//! What is remembered between runs: the last reading, the usage history and the rate-limit backoff
//! of each account, in `$XDG_CACHE_HOME/agent-usage` or `~/.cache/agent-usage`.
//!
//! Files are named after the agent and its folder, not the account name, so a rename keeps them and
//! a name that is reused for another folder starts empty. A reading also records which login it is
//! for and is ignored under any other.
//!
//! All of it is best-effort. A missing, unreadable or foreign file counts as absent.

use std::fs;
use std::path::{Path, PathBuf};

use agent_usage_core::config::write_atomic;
use agent_usage_core::{Account, History, Usage};
use agent_usage_providers::sha256_hex;
use chrono::{DateTime, Utc};
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Reading {
    agent: String,
    dir: PathBuf,
    pub read_at: DateTime<Utc>,
    pub usage: Usage,
}

/// One account's files.
pub struct Store {
    cache_dir: PathBuf,
    key: String,
    agent: &'static str,
    dir: PathBuf,
}

impl Store {
    pub fn new(cache_dir: &Path, account: &Account) -> Self {
        let hash = sha256_hex(account.dir.as_os_str().as_encoded_bytes());
        Store {
            cache_dir: cache_dir.to_path_buf(),
            key: format!("{}@{}", account.agent.id, &hash[..16]),
            agent: account.agent.id,
            dir: account.dir.clone(),
        }
    }

    fn file(&self, key: &str, suffix: &str) -> PathBuf {
        self.cache_dir.join(format!("{key}{suffix}.json"))
    }

    fn reading_path(&self) -> PathBuf {
        self.file(&self.key, "")
    }

    fn history_path(&self) -> PathBuf {
        self.file(&self.key, ".history")
    }

    pub fn backoff_path(&self) -> PathBuf {
        self.file(&self.key, ".backoff")
    }

    /// The last reading of this login. One dated in the future is ignored: its age is unknown.
    pub fn reading(&self, now: DateTime<Utc>) -> Option<Reading> {
        read_json::<Reading>(&self.reading_path())
            .filter(|r| r.agent == self.agent && r.dir == self.dir && r.read_at <= now)
    }

    pub fn keep_reading(&self, read_at: DateTime<Utc>, usage: &Usage) {
        let reading = Reading {
            agent: self.agent.to_string(),
            dir: self.dir.clone(),
            read_at,
            usage: usage.clone(),
        };
        write_json(&self.reading_path(), &reading);
    }

    pub fn drop_reading(&self) {
        let _ = fs::remove_file(self.reading_path());
    }

    pub fn history(&self) -> History {
        read_json(&self.history_path()).unwrap_or_default()
    }

    pub fn keep_history(&self, history: &History) {
        write_json(&self.history_path(), history);
    }

    /// Forget the numbers. The backoff stays, so removing and adding an account cannot get around
    /// a rate limit.
    pub fn forget(&self) {
        self.drop_reading();
        let _ = fs::remove_file(self.history_path());
    }

    /// Take over the history and backoff files that earlier versions named `old_id`, unless this
    /// login already has its own. The old reading is left out: its file does not say which login
    /// it came from.
    pub fn adopt(&self, old_id: &str) {
        for suffix in [".history", ".backoff"] {
            let (old, new) = (self.file(old_id, suffix), self.file(&self.key, suffix));
            if !new.exists() {
                let _ = fs::rename(old, new);
            }
        }
    }
}

fn read_json<T: DeserializeOwned>(path: &Path) -> Option<T> {
    serde_json::from_str(&fs::read_to_string(path).ok()?).ok()
}

pub fn write_json<T: Serialize>(path: &Path, value: &T) {
    if let Some(dir) = path.parent() {
        let _ = fs::create_dir_all(dir);
    }
    if let Ok(body) = serde_json::to_vec(value) {
        let _ = write_atomic(path, &body);
    }
}
