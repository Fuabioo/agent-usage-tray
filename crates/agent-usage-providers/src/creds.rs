//! Reading stored credentials. Errors say what went wrong, never what was read.

use std::io::ErrorKind;
use std::path::Path;

use agent_usage_core::UsageError;
use serde_json::Value;

/// A JSON credentials file, or `None` when it does not exist.
pub fn read_json(path: &Path) -> Result<Option<Value>, UsageError> {
    let name = path.file_name().unwrap_or_default().to_string_lossy();
    match std::fs::read_to_string(path) {
        Ok(text) => parse_json(&text, &name).map(Some),
        Err(e) if matches!(e.kind(), ErrorKind::NotFound | ErrorKind::NotADirectory) => Ok(None),
        Err(e) => Err(UsageError::Credentials(format!("{name}: {e}"))),
    }
}

pub fn parse_json(text: &str, what: &str) -> Result<Value, UsageError> {
    serde_json::from_str(text)
        .map_err(|_| UsageError::Credentials(format!("{what} is not valid JSON")))
}

/// Read a login Keychain entry through the `security` tool, which Claude Code also uses to write
/// it, so no access prompt appears. `None` when there is no such entry.
#[cfg(target_os = "macos")]
pub fn read_keychain(service: &str) -> Result<Option<String>, UsageError> {
    /// `errSecItemNotFound`, as `security` reports it.
    const NOT_FOUND: i32 = 44;

    let output = std::process::Command::new("/usr/bin/security")
        .args(["find-generic-password", "-s", service, "-w"])
        .output()
        .map_err(|e| UsageError::Credentials(format!("could not run security: {e}")))?;
    if output.status.code() == Some(NOT_FOUND) {
        return Ok(None);
    }
    if !output.status.success() {
        let reason = String::from_utf8_lossy(&output.stderr);
        return Err(UsageError::Credentials(format!(
            "the Keychain did not answer: {}",
            reason.trim()
        )));
    }
    let blob = String::from_utf8_lossy(&output.stdout);
    Ok(Some(blob.trim().to_string()))
}

/// Only macOS has a Keychain; elsewhere the credentials file is the only place.
#[cfg(not(target_os = "macos"))]
pub fn read_keychain(_service: &str) -> Result<Option<String>, UsageError> {
    Ok(None)
}
