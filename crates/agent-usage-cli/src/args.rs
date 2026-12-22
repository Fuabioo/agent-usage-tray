//! The command line, parsed by hand: five commands, three flags, and a pointed answer for every
//! flag that no longer exists.

use agent_usage_core::config::COMMANDS;

use crate::failure::Failure;

#[derive(Debug, PartialEq, Eq)]
pub enum Command {
    Help,
    AddHelp,
    Version,
    /// Every account, or the named one.
    Show {
        name: Option<String>,
        fresh: bool,
    },
    /// List logins that are not tracked.
    Discover,
    Add {
        name: String,
        dir: Option<String>,
        label: Option<String>,
    },
    Remove {
        name: String,
    },
    Rename {
        old: String,
        new: String,
        label: Option<String>,
    },
    ShowConfig,
    SetConfig {
        key: String,
        value: String,
    },
}

/// Whether the output must be JSON. Separate from [`parse`] so a command line that does not parse
/// is still answered in the form it asked for.
pub fn wants_json(args: &[String]) -> bool {
    args.iter().any(|a| a == "--json")
}

pub fn parse(args: &[String]) -> Result<Command, Failure> {
    let mut words: Vec<&str> = Vec::new();
    let (mut help, mut version, mut fresh, mut label) = (false, false, false, None);

    let mut rest = args.iter().map(String::as_str);
    while let Some(arg) = rest.next() {
        match arg {
            "--json" => {}
            "--fresh" => fresh = true,
            "-h" | "--help" => help = true,
            "-V" | "--version" => version = true,
            "--label" => {
                let value = rest.next().filter(|v| !v.starts_with("--"));
                label = Some(value.ok_or_else(|| Failure::usage("--label needs a text."))?);
            }
            _ => match arg.strip_prefix("--label=") {
                Some(value) => label = Some(value),
                None if arg.starts_with('-') => return Err(unknown_flag(arg)),
                None => words.push(arg),
            },
        }
    }

    let verb = words.first().copied();
    if help || verb == Some("help") {
        let about_add = words.contains(&"add");
        return Ok(if about_add {
            Command::AddHelp
        } else {
            Command::Help
        });
    }
    if version {
        return Ok(Command::Version);
    }

    let reads = verb.is_none_or(|v| !COMMANDS.contains(&v));
    if fresh && !reads {
        return Err(Failure::usage("--fresh only applies when reading usage."));
    }
    if label.is_some() && !matches!(words[..], ["add", _, ..] | ["rename", ..]) {
        return Err(Failure::usage("--label only applies to add and rename."));
    }
    let label = label.map(str::to_string);

    let own = |s: &str| s.to_string();
    Ok(match words[..] {
        [] => Command::Show { name: None, fresh },
        ["add"] => Command::Discover,
        ["add", name] => Command::Add {
            name: own(name),
            dir: None,
            label,
        },
        ["add", name, dir] => Command::Add {
            name: own(name),
            dir: Some(own(dir)),
            label,
        },
        ["remove", name] => Command::Remove { name: own(name) },
        ["rename", old, new] => Command::Rename {
            old: own(old),
            new: own(new),
            label,
        },
        ["config"] => Command::ShowConfig,
        ["config", key, value] => Command::SetConfig {
            key: own(key),
            value: own(value),
        },
        ["add", ..] => return Err(Failure::usage("add takes: agent-usage add <name> <dir>")),
        ["remove", ..] => return Err(Failure::usage("remove takes: agent-usage remove <name>")),
        ["rename", ..] => {
            return Err(Failure::usage(
                "rename takes: agent-usage rename <old> <new>",
            ))
        }
        ["config", ..] => {
            return Err(Failure::usage(
                "config takes: agent-usage config <key> <value>",
            ))
        }
        [word @ ("all" | "list"), ..] => {
            return Err(Failure::usage(&format!(
                "\"{word}\" is gone. Run agent-usage with no name."
            )))
        }
        [name] => Command::Show {
            name: Some(own(name)),
            fresh,
        },
        [_, extra, ..] => {
            return Err(Failure::usage(&format!(
                "unexpected \"{}\". See agent-usage --help",
                extra.escape_debug()
            )))
        }
    })
}

fn unknown_flag(arg: &str) -> Failure {
    let flag = arg.split('=').next().unwrap_or(arg);
    let instead = match flag {
        "--status" => "Text is the default.",
        "--config-dir" | "--id" | "--creds-path" | "--keychain-service" | "--keychain-account"
        | "--no-keychain" => "Use: agent-usage add <name> <dir>",
        "--work-days" | "--save" => "Use: agent-usage config work_days <1-7>",
        "--daily-budget" => "The daily budget is 100 / work_days.",
        "--cache-ttl" | "--no-cache" => "Use: --fresh",
        "--timeout" => "It is always 30 s.",
        "--reset-time" | "--total-credits" | "--hyper-api-key" => "Hyper is no longer supported.",
        _ => {
            return Failure::usage(&format!(
                "unknown option \"{}\". See agent-usage --help",
                flag.escape_debug()
            ))
        }
    };
    Failure::usage(&format!("{flag} is gone. {instead}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(line: &str) -> Result<Command, String> {
        let args: Vec<String> = line.split_whitespace().map(String::from).collect();
        super::parse(&args).map_err(|f| f.message)
    }

    fn show(name: Option<&str>, fresh: bool) -> Result<Command, String> {
        let name = name.map(String::from);
        Ok(Command::Show { name, fresh })
    }

    #[test]
    fn reads_take_an_optional_name() {
        assert_eq!(parse(""), show(None, false));
        assert_eq!(parse("--json --fresh"), show(None, true));
        assert_eq!(parse("personal --fresh"), show(Some("personal"), true));
    }

    #[test]
    fn labels_belong_to_add_and_rename() {
        for line in ["add w ~/x --label Work", "add --label=Work w ~/x"] {
            let Ok(Command::Add { label, .. }) = parse(line) else {
                panic!("{line}");
            };
            assert_eq!(label.as_deref(), Some("Work"));
        }
        assert!(parse("rename a b --label X").is_ok());
        assert!(parse("--label X").is_err());
        assert!(parse("add --label X").is_err());
        assert!(parse("add w ~/x --label --json").is_err());
    }

    #[test]
    fn help_is_answered_wherever_it_appears() {
        assert_eq!(parse("-h"), Ok(Command::Help));
        assert_eq!(parse("help"), Ok(Command::Help));
        assert_eq!(parse("remove --help"), Ok(Command::Help));
        assert_eq!(parse("add --help"), Ok(Command::AddHelp));
    }

    #[test]
    fn wrong_shapes_are_refused() {
        for line in [
            "add a b c",
            "remove",
            "remove a b",
            "rename a",
            "config work_days",
            "claude codex",
            "add --fresh",
            "--nope",
            "-x",
        ] {
            assert!(parse(line).is_err(), "{line}");
        }
    }

    #[test]
    fn words_and_flags_that_are_gone_say_what_replaced_them() {
        let message = |line| parse(line).unwrap_err();
        assert_eq!(
            message("all"),
            "\"all\" is gone. Run agent-usage with no name."
        );
        assert_eq!(
            message("claude --config-dir ~/.claude-personal"),
            "--config-dir is gone. Use: agent-usage add <name> <dir>"
        );
        assert_eq!(
            message("--cache-ttl=0"),
            "--cache-ttl is gone. Use: --fresh"
        );
        assert_eq!(
            message("claude --status"),
            "--status is gone. Text is the default."
        );
    }
}
