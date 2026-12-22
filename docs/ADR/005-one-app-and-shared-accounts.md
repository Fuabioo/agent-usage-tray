# ADR-005: One App, Shared Accounts

| Field      | Value                                                                          |
| ---------- | ------------------------------------------------------------------------------ |
| Status     | Accepted                                                                       |
| Date       | 2026-12-21                                                                     |
| Supersedes | ADR-001 §3 (credit pools) and §5 (subcommands, JSON shape), ADR-003 (flags and cache keys), ADR-004 §1, §3 and §5 |
| Authors    | fuabioo                                                                        |

## Context

Version 0.1 had grown by accretion, and four problems shared one root:

1. **Accounts lived in the app's preferences.** The CLI did not know about a second Claude Code login,
   so reading it took a long command with a hand-copied Keychain name. Getting that name wrong silently
   reported the main login's usage.
2. **The app and the CLI were installed separately**, so they could disagree about the config and the
   numbers.
3. **The CLI had a flag for every internal knob**, and its output was numbers to interpret rather than
   an answer.
4. **Charm Hyper** needed its own model (credit pools, an inferred pool size, a configured reset) that
   no other agent used. When Hyper changed how its credits work, the numbers were wrong.

## Decision

### 1. One bundle

`Agent Usage.app` holds the menu bar app and the `agent-usage` CLI side by side in `Contents/MacOS`,
built from one tree with one version. The app runs only the CLI beside it and never searches `PATH`. A
Homebrew cask installs the app and links the command into it. Without Homebrew, Settings can make that
link at `~/.local/bin/agent-usage`.

### 2. Accounts live in one config file

An account is **an agent plus a config folder**, addressed by a short name. The list is in
`~/.config/agent-usage/config.json` (version 2), in display order, together with the work days. The CLI
is the only writer; the app makes every change by running it. Writes happen under a file lock and end in
an atomic rename. What concerns the app alone, such as the menu bar mode, stays in its preferences.

Identity is the agent and the folder, never the name:

- Cache and history files are keyed by both, so a rename keeps them and a reused name starts empty.
- The Keychain service is derived from the folder the way Claude Code derives it.
- A folder without credentials of its own is signed out. There is no fallback to another login.

### 3. The CLI is a read plus four verbs

`agent-usage [name]` reads; `add`, `remove`, `rename` and `config` change things. The flags are `--json`,
`--fresh`, `--label` on `add` and `rename`, `--help` and `--version`.

Every account gets a **verdict** (`ok`, `tight`, `over`, `out`, `cached`, `error`), computed in the core.
The verdict and a one-sentence `summary` come first in both text and JSON, so neither a person nor an
agent has to interpret percentages. A cached reading carries no pace, no projection and no figure for
today, because those would describe a moment that has passed.

### 4. Two windows, no credit pools

`Usage` is an optional `week` and an optional `session`. Charm Hyper is removed, and with it the credit
pool metric, its colors and its projection.

### 5. Version 1 is upgraded, not rejected

The first run on a version 1 file copies it to `config.v1.bak.json`, writes version 2 and reports every
dropped key on stderr. The app then imports the logins kept in its preferences, through the same `add`
command. A login that used a Keychain service other than the derived one is reported, not imported.

## Consequences

- **Positive:** both surfaces show the same accounts; a second login is one short command; the riskiest
  mistake, one login's numbers under another's name, has no flag left that can cause it.
- **Negative:** scripts written for the 0.1 commands and JSON break. A 0.1 binary cannot read a version 2
  file, so old copies have to be removed. A login with a custom Keychain service cannot be tracked.
- **Accepted:** the app is ad-hoc signed and not notarized, so the cask clears the quarantine flag on
  the app it installs.

## Alternatives considered

- **Keep accounts in the app and mirror them to the CLI**: rejected, two stores drift.
- **Keep a formula for the CLI beside a cask for the app**: rejected, that is the version drift this
  removes. An app inside the Cellar would also change path on every upgrade.
- **Let the app fall back to an `agent-usage` on `PATH`**: rejected, a different build could answer
  unnoticed.
- **Keep the credit pool model for a future agent**: rejected, it was shaped by one provider. A new
  shape can be designed when an agent needs it.
