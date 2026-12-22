//! A refused command: exit code 2, nothing fetched and nothing changed.

use agent_usage_core::ConfigError;
use serde::Serialize;

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct Failure {
    pub kind: &'static str,
    pub message: String,
    /// What to do about it. Text output only; JSON callers have the fields below.
    #[serde(skip)]
    pub hint: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub accounts: Option<Vec<String>>,
    #[serde(flatten)]
    pub place: Option<Box<Place>>,
}

/// Where in the config file the problem is.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Place {
    pub path: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub line: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub key: Option<String>,
}

impl Failure {
    pub fn new(kind: &'static str, message: impl Into<String>) -> Self {
        Failure {
            kind,
            message: message.into(),
            ..Default::default()
        }
    }

    pub fn usage(message: &str) -> Self {
        Self::new("usage", message)
    }

    /// The text form, without the program name.
    pub fn text(&self) -> String {
        let place = match self.place.as_deref() {
            Some(Place {
                path,
                line: Some(line),
                ..
            }) => format!("{path}, line {line}:\n"),
            Some(Place { path, .. }) => format!("{path}:\n"),
            None => String::new(),
        };
        let hint = self.hint.as_deref().unwrap_or_default();
        let stop = if hint.is_empty() || self.message.ends_with('.') {
            ""
        } else {
            "."
        };
        let gap = if hint.is_empty() || hint.starts_with('\n') {
            ""
        } else {
            " "
        };
        format!("{place}{}{stop}{gap}{hint}", self.message)
    }
}

impl From<ConfigError> for Failure {
    fn from(e: ConfigError) -> Self {
        Failure {
            kind: "config",
            message: e.message,
            hint: e.hint,
            accounts: None,
            place: Some(Box::new(Place {
                path: e.path,
                line: e.line,
                key: e.key,
            })),
        }
    }
}
