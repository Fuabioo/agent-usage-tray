//! Agent-agnostic usage core: no network and no credential reading.
//!
//! - [`provider`]: the [`Provider`] trait every agent implements.
//! - [`schema`]: the [`Usage`] every agent reports into.
//! - [`config`]: the tracked accounts and settings, and the file that holds them.
//! - [`pace`], [`history`] and [`verdict`]: what a reading means today.
//!
//! Concrete providers live in `agent-usage-providers`.

pub mod budget;
pub mod config;
pub mod error;
pub mod folder;
pub mod history;
pub mod pace;
pub mod provider;
pub mod schema;
pub mod time;
pub mod verdict;

pub use budget::WorkDays;
pub use config::{Account, Config, ConfigError, ConfigFile};
pub use error::UsageError;
pub use folder::Home;
pub use history::{Burst, History, Sample, Trend};
pub use pace::PaceColor;
pub use provider::{Agent, Provider};
pub use schema::{Usage, Window};
pub use verdict::{assess, Assessment, Near, NearKind, Today, Verdict};
