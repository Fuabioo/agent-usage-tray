//! The single error type every provider returns.
//!
//! Variants describe a class of failure without agent-specific detail, so the CLI renders one
//! error contract for every agent. Messages must never carry credential contents.

/// Errors a provider may surface while resolving credentials or fetching usage.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum UsageError {
    #[error("Network error: {0}")]
    Network(String),

    #[error("Unexpected answer: {0}")]
    Parse(String),

    /// The folder has no login of its own.
    #[error("Signed out")]
    SignedOut,

    /// The source refused the folder's token.
    #[error("Login expired")]
    Unauthorized,

    /// The source is limiting requests; carries the seconds to wait.
    #[error("Rate limited for {0}s")]
    RateLimited(u64),

    #[error("The server answered {0}")]
    UnexpectedStatus(u16),

    /// Credentials may exist but could not be read, e.g. a locked Keychain.
    #[error("Cannot read the login: {0}")]
    Credentials(String),

    /// The source answered but reported no usage.
    #[error("{0}")]
    NoData(String),
}

impl UsageError {
    /// Stable machine-readable name for the JSON contract.
    pub fn kind(&self) -> &'static str {
        match self {
            UsageError::Network(_) => "network",
            UsageError::Parse(_) => "parse",
            UsageError::SignedOut => "signed_out",
            UsageError::Unauthorized => "unauthorized",
            UsageError::RateLimited(_) => "rate_limited",
            UsageError::UnexpectedStatus(_) => "unexpected_status",
            UsageError::Credentials(_) => "credentials",
            UsageError::NoData(_) => "no_data",
        }
    }

    /// Whether the last good reading may stand in, labeled as cached. False when the login itself
    /// is in doubt: the folder may since belong to someone else.
    pub fn is_transient(&self) -> bool {
        match self {
            UsageError::Network(_)
            | UsageError::Parse(_)
            | UsageError::RateLimited(_)
            | UsageError::UnexpectedStatus(_)
            | UsageError::NoData(_) => true,
            UsageError::SignedOut | UsageError::Unauthorized | UsageError::Credentials(_) => false,
        }
    }
}
