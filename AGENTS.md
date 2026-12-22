# AGENTS.md

## Project overview

`agent-usage-tray` shows how much of each coding agent's quota is left. A Rust CLI (`agent-usage`) reads the
usage, judges it and prints text or JSON. `Agent Usage.app`, a macOS menu bar app, ships that CLI inside its
bundle and draws its JSON. A Linux COSMIC applet is planned, so the CLI and the config must not depend on
macOS.

```
crates/
  agent-usage-core/       Pure logic: Provider trait, usage schema, pace, verdicts, history, config file
  agent-usage-providers/  Claude Code and Codex, credential and Keychain helpers, blocking HTTP
  agent-usage-cli/        The `agent-usage` binary: commands, cache, backoff, text and JSON output
macos/
  AgentUsageMenuBar/      The menu bar app (Swift, AppKit + SwiftUI) and its tests
  build-app.sh            Builds the CLI and the app into `Agent Usage.app`
scripts/brew-release.sh   Publishes the app as a Homebrew cask
design/                   The signed-off design (`agent-usage-ds.html`, built from `sections/`)
docs/ADR/                 Design decisions
```

## Build and test

```sh
cargo fmt && cargo clippy --all-targets && cargo test
macos/build-app.sh            # macos/build/Agent Usage.app
macos/build-app.sh --debug
swift test --package-path macos/AgentUsageMenuBar
```

- No CI, no Makefile, no `rust-toolchain.toml`. The crates need Rust 1.89 (`File::lock`).
- Command Line Tools ship no `SwiftUIMacros` plugin, which the macOS 27 SDK needs for `@State`.
  `build-app.sh` falls back to the newest pre-27 SDK. For `swift test`, set `SDKROOT` to one yourself, e.g.
  `SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk`.
- **Never run a development build against your real config or cache.** The first run upgrades an old
  config in place. Set `HOME`, `XDG_CONFIG_HOME` and `XDG_CACHE_HOME` to temporary folders.
- The app under development can use another CLI through `$AGENT_USAGE_BIN`.
- `AGENT_USAGE_SNAPSHOTS=<folder> swift test …` writes the UI snapshots there as PNGs.

## Crates

```
agent-usage-core        serde, serde_json, chrono, thiserror (no network, no GUI)
       ↑
agent-usage-providers   + ureq (blocking HTTP), ring (SHA-256)
       ↑
agent-usage-cli         no dependencies of its own beyond serde and chrono; arguments are parsed by hand
```

The Swift app has no third-party packages and does not link the Rust crates.

## Accounts

An **account** is an agent plus a config folder, with a short name (`core/src/config.rs`).

- **The folder is the identity, the name is a label.** Cache, history and backoff files are named
  `<agent>@<hash of the folder>`, so a rename keeps them and a reused name starts empty. The app files
  readings the same way (`TrackedAccount.id`).
- **A provider answers for the folder it is handed, or not at all.** A folder without credentials of its
  own is `SignedOut`. Never fall back to another folder or to the default login: that shows one account's
  numbers under another's name.
- After an auth failure the cached reading is deleted, because the next login in that folder may be
  someone else's.

### Credentials

- Claude: `<dir>/.credentials.json`, then on macOS the Keychain service Claude Code derives from the folder:
  `Claude Code-credentials` for `~/.claude`, otherwise that plus `-` and the first 4 bytes, in hex, of
  SHA-256 over the absolute path. `providers/src/claude.rs` pins a known value in a test.
- Codex: `<dir>/auth.json`.
- The CLI reads the stored access token and does not refresh it. A stale one is `Unauthorized` until the
  agent itself refreshes it. Tokens are never printed or put in an error message.

### Config file

`$XDG_CONFIG_HOME/agent-usage/config.json`, else `~/.config/agent-usage/config.json`: `version`, `work_days`
and `accounts` in display order.

- **The CLI is the only writer.** The app changes it by running `add`, `remove`, `rename` and `config`.
- A change is read, modify and atomic rename under `config.lock`. Go through `ConfigFile::update`.
- A missing file means the defaults (claude and codex, 5 work days). A broken one, unknown keys included,
  is an error that names the line and key, exit code 2, before any request goes out.
- A file without `version` is version 1. It is copied to `config.v1.bak.json`, upgraded in place, and
  every dropped key is reported on stderr. A secret's value is never printed.
- The daily budget is always `100 / work_days`.

## How a read works

1. `cli/src/app.rs` loads the config and reads every account at once, one thread each.
2. `cli/src/refresh.rs` returns `Live`, `Cached` or `None`: a reading under 60 seconds old is reused
   (`--fresh` skips that), otherwise the provider is asked. Transient errors (`UsageError::is_transient`)
   fall back to the last reading.
3. `core/src/verdict.rs` judges live readings only. `cli/src/entry.rs` builds the JSON entry, and
   `cli/src/text.rs` renders the same entry as text.

`App` holds everything the process knows about its surroundings, so `app_tests.rs` runs whole commands with
fake providers and temporary folders.

### Output contract

The JSON is the contract; the text is for people and may change. The shape is documented in the README and
pinned by tests in `cli/src/entry.rs`; the Swift side is `Model.swift`. Change them together.

- `verdict`: `ok`, `tight`, `over`, `out`, `cached`, `error`. `health`: `live`, `cached`, `expired`,
  `missing`. `pace`: `surplus`, `green`, `yellow`, `red`.
- **A cached entry has no `today`, no `burn` and no `pace`.** Its verdict and projection would be about a
  moment that has passed. `read_at` is when the numbers were obtained, never when they were printed.
- An unknown value is absent. Do not read a missing `near` or `burn` as zero.
- Exit codes: 0 complete (cached rows included), 1 the named account or every account has no reading (the
  document is still complete), 2 refused. With `--json` a refusal is `{"error": {…}}` on stdout. Notices
  go to stderr.

### Verdict and pace

- Headroom is `work_day * daily_budget - used`. Surplus at two days' budget or more, green above half a day,
  yellow above a quarter, else red.
- The first match wins: `out` (week or session at 100%), `over` (headroom at or below 0), `tight` (at or
  below half a day, or a red near-term reading), `ok`.
- Near term is the session window when the login has one (green to 50%, yellow to 80%), else the share of
  the week used in the last 5 hours (yellow at half a day's budget, red at a full day's). **A login without
  a session window is normal, not an error.**
- Work days are counted in local time. The cycle is cut into 24-hour periods from the reset, and each belongs
  to the calendar day 12 hours into it. Weekends are skipped up to 5 work days.

### History

`core/src/history.rs` derives the burn rate (last 24 h, needs 2 h) and the 5-hour burst (needs 30 min) from
past weekly readings.

- Only live fetches are recorded. Recording a reused reading would flatten the rate.
- A drop of more than 1 point, or a reset time that moved by over an hour, means a new week or another
  login in the same folder, so the series restarts. Samples expire after 8 days.
- When the first sample is older than the window, its value counts but the divisor is the window length.

### Rate limits

A 429 starts a backoff of 5 minutes, doubling per consecutive 429 to at most 1 hour (`cli/src/backoff.rs`). During it no request goes out, `--fresh` included. Removing and adding an account
does not clear it.

## Adding an agent

1. Add a module in `crates/agent-usage-providers/src/` implementing `Provider`, and list it in `all()`.
2. Add `<id>.svg` to `macos/AgentUsageMenuBar/Resources/agents/`, run `macos/render-logos.sh` and commit the
   PDF. Without one the app draws an SF Symbol.
3. The app's own wording for agents (`AccountIdentity.agentLabel`) and the "no login" messages name the
   agents too.

## macOS app

- `ProcessCLI` runs the `agent-usage` beside the app's executable. It never searches `PATH`: another build
  must not answer unnoticed.
- `UsageStore` polls every 5 minutes and on wake. A poll counts only if the account list is the same before
  and after it. It decides which numbers may appear under which name; views do not.
- **The app does not compute verdicts or pace.** It may only lower its trust: a reading older than 15 minutes
  is shown as stale. "Stale" is the app's word for the CLI's `cached`.
- App-only preferences are in `UserDefaults`: menu bar mode (`all`, `off-pace`, `icons`), accounts hidden
  from the bar, notices. The bundle id `dev.fuabioo.AgentUsageMenuBar` keys them; do not change it.
- `LegacyImport` moves accounts, work days and visibility from the 0.1 preferences, once, through the CLI.
- Settings has three panes: General, Accounts, Menu bar. `CommandLink` only touches the link the app itself
  made at `~/.local/bin/agent-usage`.
- Colors come from `Theme.swift`, which mirrors `design/tokens.css`. Color means pace and nothing else.

### Menu bar drawing

- The item is one bitmap in the 22 pt band the system gives every item, also on a notched display.
- Each account has one number at 12 pt, the same as in its popover row: percent of the week left today, or
  `−5%` when over pace. A stale account has a clock instead, because an old reading has no figure for today.
- **Setting the button's image fires its `effectiveAppearance` observation again.** Redraw only when the
  content or the button's own appearance changed (`StatusItemController.drawn`). Redrawing on every event is
  a loop that pegs a core.
- `objectWillChange` and `@Published` fire before the change lands. Receive on the main run loop before
  reading the value.

## Pitfalls

1. **Codex windows are classified by length, not by slot.** The slot that once held a 5-hour limit holds the
   weekly quota on some plans. `limit_window_seconds` of a day or more is the week.
2. **Nothing may present cached numbers as live**, and nothing may show numbers it cannot tie to a login.
   When in doubt, show none.
3. The Keychain is read only on macOS. Elsewhere only the credentials file is.
4. Names that are commands (`add`, `remove`, `rename`, `config`, `help`) or reserved (`all`, `list`) cannot
   name an account, since a bare word on the command line is an account.

## Conventions

- Comments describe the code as it stands, not the change that produced it.
- Rust tests are inline `#[cfg(test)]` modules, except the CLI's `app_tests.rs`. One test:
  `cargo test -p agent-usage-core -- verdict::tests::budget_boundaries`
- Swift reads the CLI's `snake_case` keys through `.convertFromSnakeCase`.

## Releasing

Bump `[workspace.package] version`, push to `main`, run `scripts/brew-release.sh` (Apple Silicon only). It
builds the app with the home directory remapped out of embedded paths, attaches the zip to a `vX.Y.Z` release
here (a draft until the tap is ready), writes `Casks/agent-usage.rb` on `Fuabioo/homebrew-tap` and removes the old formula. It refuses a dirty
tree, a HEAD that is not on `origin/main` and a version already released. `--dry-run` publishes nothing and
leaves the result in `macos/build/release`. No cask has been released yet.

The app is ad-hoc signed and not notarized, so the cask clears the quarantine flag on it.

## Design decisions

- [ADR-001](docs/ADR/001-agent-agnostic-architecture.md): workspace split and the `Provider` trait.
- [ADR-002](docs/ADR/002-pace-and-work-day-model.md): headroom-based pace, local work days.
- [ADR-003](docs/ADR/003-caching-and-resilience.md): caching raw usage, falling back on transient errors.
- [ADR-004](docs/ADR/004-macos-frontend.md): AppKit status item, vector logos, consuming JSON.
- [ADR-005](docs/ADR/005-one-app-and-shared-accounts.md): one bundle, accounts in the config, verdicts, no
  credit pools.
