//! The contract every agent implements.
//!
//! An account is one agent plus one config folder, so everything a [`Provider`] does is relative
//! to a folder it is handed. A provider must answer for that folder only: when the folder has no
//! login of its own the answer is [`UsageError::SignedOut`], never another folder's numbers.

use std::path::Path;

use crate::error::UsageError;
use crate::schema::Usage;

/// The fixed facts about an agent.
#[derive(Debug, PartialEq, Eq)]
pub struct Agent {
    /// Stable lowercase id, as written in the config file (e.g. `claude`).
    pub id: &'static str,
    /// Display name (e.g. "Claude Code").
    pub label: &'static str,
    /// Name of the agent's own config folder in the home directory (e.g. `.claude`).
    pub own_dir: &'static str,
}

/// A usage source for one agent.
pub trait Provider: Send + Sync {
    fn agent(&self) -> &'static Agent;

    /// Whether `dir` is a config folder of this agent, signed in or not.
    fn holds_login(&self, dir: &Path) -> bool;

    /// Whether `dir` has credentials of its own. Makes no request, so an expired login counts.
    fn signed_in(&self, dir: &Path) -> bool;

    /// Read current usage for the login in `dir`.
    fn fetch(&self, dir: &Path) -> Result<Usage, UsageError>;

    /// The shell command that signs in. `dir` is the folder as shell text, or `None` for the
    /// agent's own folder.
    fn sign_in_command(&self, dir: Option<&str>) -> String;
}
