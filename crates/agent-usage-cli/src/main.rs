//! `agent-usage`: how much of each coding agent's quota is left.
//!
//! See `help.txt` for the command surface. Text is the default output; `--json` prints exactly one
//! document on stdout, errors included, so a frontend can always parse the result. Only `--help` is
//! text either way.

mod app;
mod args;
mod backoff;
mod entry;
mod failure;
mod phrase;
mod refresh;
mod store;
mod text;

use std::io::Write;
use std::path::PathBuf;

use agent_usage_core::Home;

use app::App;

fn main() {
    let args: Vec<String> = std::env::args_os()
        .skip(1)
        .map(|a| a.to_string_lossy().into_owned())
        .collect();
    let output = match from_environment() {
        Some(app) => app.run(&args),
        None => app::Output::no_home(args::wants_json(&args)),
    };
    // A closed pipe, as with `| head`, is the reader's choice and not a failure.
    let _ = std::io::stderr().write_all(output.stderr.as_bytes());
    let _ = std::io::stdout().write_all(output.stdout.as_bytes());
    std::process::exit(output.code);
}

/// The app wired to this machine, or `None` without a home directory.
fn from_environment() -> Option<App> {
    let var = |name: &str| std::env::var_os(name).filter(|v| !v.is_empty());
    let home = Home::new(PathBuf::from(var("HOME")?));
    let base = |name: &str, fallback: &str| {
        // The XDG specification says to ignore a relative path.
        let dir = var(name).map(PathBuf::from).filter(|p| p.is_absolute());
        dir.unwrap_or_else(|| home.path().join(fallback))
            .join("agent-usage")
    };
    let session_dir = var("CLAUDECODE").and_then(|_| match var("CLAUDE_CONFIG_DIR") {
        Some(dir) => home.expand(dir.to_str()?),
        None => home.expand("~/.claude"),
    });
    Some(App {
        config_dir: base("XDG_CONFIG_HOME", ".config"),
        cache_dir: base("XDG_CACHE_HOME", ".cache"),
        cwd: std::env::current_dir().unwrap_or_default(),
        session_dir,
        providers: agent_usage_providers::all(&home),
        now: chrono::Utc::now(),
        home,
    })
}
