<!--
  All graphics below are self-hosted animated SVGs in docs/assets/ — no third-party
  services (no shields.io). GitHub strips inline CSS/JS from README HTML, but NOT the
  bytes of an image file it serves, so the SMIL <animate> inside these committed .svg
  files renders and animates when embedded with <img>.
-->
<div align="center">

<img alt="agent-usage-tray — every coding agent's usage budget, at a glance" src="docs/assets/hero.svg" width="100%" />

<img alt="Menu bar with what three accounts have left today. The popover says: keep going on Claude Code, 33% left today; Codex is 5% over and out by Tuesday at this rate; Personal is stale. A terminal running agent-usage codex gives the same answer." src="docs/assets/dashboard.svg" width="720" />

<img alt="rust 2021 · version v0.2.0 · agents 2 built-in · frontend menu bar · contract one json · license MIT" src="docs/assets/badges.svg" />

<br/><br/>

<sub><b>Claude Code&nbsp;·&nbsp;Codex&nbsp;·&nbsp;as many logins as you have.</b><br/>One <b>macOS menu bar app</b> with the <b>CLI</b> inside. A <b>Linux COSMIC</b> applet is planned.</sub>

</div>

---

Every coding agent meters you differently: a rolling session here, a percentage of a weekly quota there.
This asks all of them the same question: **can I keep going, or am I going to run out?**

> [!WARNING]
> **Super alpha.** A personal project under active development. Expect rough edges and breaking changes,
> with no stability, security or support guarantees. The app is ad-hoc signed, not notarized.

## ✨ What you get

<table>
<tr>
  <td align="center" width="25%">🎯<br/><b>Pace, not percentages</b><br/><sub>Judged by <i>today&#8217;s headroom</i>: 58% used can be fine on Friday and bad on Tuesday</sub></td>
  <td align="center" width="25%">🚦<br/><b>A one-word verdict</b><br/><sub><code>ok</code>, <code>tight</code>, <code>over</code> or <code>out</code>, for you and for the agents you run</sub></td>
  <td align="center" width="25%">👥<br/><b>Every login</b><br/><sub>Accounts live in one config file, shared by the app and the CLI</sub></td>
  <td align="center" width="25%">🔥<br/><b>Burn rate</b><br/><sub>&#8220;Out ~Tue at this rate&#8221;, before it happens</sub></td>
</tr>
</table>

## 📦 Install

> [!NOTE]
> **For now, build from source.** The Homebrew cask is ready but not published yet, and
> `brew install fuabioo/tap/agent-usage` still gives you the old 0.1.0 CLI, which this page does not
> describe.

Needs macOS 13 or later, [Rust](https://rustup.rs) 1.89 or later and the Xcode Command Line Tools
(`xcode-select --install`):

```sh
git clone https://github.com/Fuabioo/agent-usage-tray.git
cd agent-usage-tray
macos/build-app.sh /Applications      # builds "Agent Usage.app" there
open "/Applications/Agent Usage.app"
```

It reads your existing Claude Code and Codex logins, so there is nothing to configure. For the terminal
command, open **Settings → General** and click **Install**: it links `~/.local/bin/agent-usage` to the CLI
inside the app.

Only want the CLI, or on Linux? `cargo install --path crates/agent-usage-cli`

<details>
<summary><b>With Homebrew</b>, once the first cask is released (Apple Silicon)</summary>

<br/>

```sh
brew tap fuabioo/tap && brew trust --cask fuabioo/tap/agent-usage
brew install --cask fuabioo/tap/agent-usage
```

The cask installs the app and links `agent-usage` into it. Because the app is not notarized, the cask
removes the macOS quarantine flag from the app it installs, and from nothing else.

</details>

<details>
<summary><b>Coming from 0.1</b>: remove the old copies first</summary>

<br/>

The first run upgrades your config file, and a 0.1 binary cannot read the new one.

1. In the old app, turn off **Launch at Login**, then quit it.
2. Delete `AgentUsageMenuBar.app`, run `brew uninstall --formula agent-usage`, and remove any copy made
   with `cargo install`.
3. Install and open the new app. It imports the extra logins and work days the old one kept.

The upgrade keeps the original as `config.v1.bak.json` and reports every setting it dropped. If that file
held a Charm Hyper API key, revoke the key and delete the copy: Hyper is no longer supported.

</details>

## 🚀 CLI

```console
$ agent-usage
          VERDICT  TODAY     DAY  WEEK      NEAR TERM     RESETS
claude    ok       33% left  2/4  17% used  last 5h  6%   Thu 24 Dec 8:00 pm, in 3d 2h
codex     over     5% over   2/4  55% used  last 5h 11%   Sat 26 Dec 12:05 pm, in 4d 18h
          Out about Tue at this rate, 53% a day.
personal  cached   -         -    22% used  session 20%   Fri 25 Dec 10:59 am, in 3d 17h
          Read 1:15 am. Could not refresh: rate limited, next try 5:25 pm.

TODAY is in points of the week. 4 work days, 25 points a day.
```

| Verdict  | Meaning                                                             |
| -------- | ------------------------------------------------------------------- |
| `ok`     | Inside today's budget                                               |
| `tight`  | Half a day of budget left or less, or burning fast                  |
| `over`   | Nothing left of today's budget                                      |
| `out`    | Week or session used up until it resets                             |
| `cached` | No live reading; the last known numbers are shown                   |
| `error`  | No reading at all, with the reason or the command that signs you in |

`agent-usage codex` shows one account, `--json` prints JSON and `--fresh` skips the 60-second cache.
Inside a Claude Code session, `*` marks the account that session runs on. `agent-usage --help` has the
rest, exit codes included.

### A second login

```sh
agent-usage add                              # list the logins found here
agent-usage add personal ~/.claude-personal  # track one
```

It then shows up in the app too. `rename` keeps its history, and `remove` only stops tracking it: the
login itself is never touched.

### Settings

`agent-usage config` shows the settings; `config work_days 4` and `config order claude,personal,codex`
change them. They live in `~/.config/agent-usage/config.json` (`$XDG_CONFIG_HOME` is honored):

```json
{
  "version": 2,
  "work_days": 4,
  "accounts": [
    { "name": "claude", "agent": "claude" },
    { "name": "codex", "agent": "codex" },
    { "name": "personal", "agent": "claude", "dir": "~/.claude-personal" }
  ]
}
```

A file with an unknown key or a syntax error is refused, naming the line, rather than half applied.

<details>
<summary><b>The JSON contract</b>, which every frontend reads</summary>

<br/>

`agent-usage --json`, here with one account:

```jsonc
{
  "now": "2026-12-21T23:10:00Z",
  "work_days": 4,
  "daily_budget": 25,                 // points of the week per work day
  "accounts": [
    {
      "name": "codex", "agent": "codex", "label": "Codex",
      // "current": true               only on the account the calling Claude Code session runs on
      "verdict": "over",
      "summary": "5% of the week past today's pace, out about Tue at 53% a day",
      "health": "live",               // live, cached, expired or missing
      "read_at": "2026-12-21T23:09:00Z",
      "today": { "left_pct": -5, "pace": "red", "day": 2 },
      "week": { "used_pct": 55, "resets_at": "2026-12-26T18:05:00Z" },
      "near": { "kind": "last_5h", "used_pct": 11, "pace": "green" },    // or "session"
      "burn": { "pct_per_day": 53, "out_at": "2026-12-22T19:33:00Z" }    // out_at: only if before the reset
      // "problem": { "kind", "message", "retry_at"? }   why there is no live reading
      // "sign_in": "codex login"      the command to run when the login is missing or refused
    }
  ]
}
```

What is not known is left out, never guessed. A cached entry has no `today`, no `burn` and no `pace`. A
refused command prints `{"error": {"kind", "message", …}}` on stdout and exits 2.

</details>

## 🍎 Menu bar app

- **Menu bar**: what each account has left today, the same number as in the popover; `−5%` means over
  today's pace. Color is pace, and a small clock marks a stale account. Three modes: *Every account*,
  *Off pace only* (numbers only on accounts low on pace or over it) and *Icons only*.
- **Popover**: one headline, such as "Keep going on Claude Code", then a row per account with today's
  headroom, the week as a bar split into work days, and the reset. Click a row for its details.
- **Settings**: *General* (work days, start at login, command line link), *Accounts* (add, rename, reorder,
  stop tracking, show in the menu bar) and *Menu bar* (the mode, with a preview).

<table>
<tr>
  <td width="34%"><img alt="Popover with Codex opened: 5% over today, out by Tuesday at this rate" src="docs/images/popover.webp" /></td>
  <td width="33%"><img alt="Accounts pane: three logins, with Personal selected" src="docs/images/settings-accounts.webp" /></td>
  <td width="33%"><img alt="Menu bar pane: a preview above the three modes" src="docs/images/settings-menu-bar.webp" /></td>
</tr>
</table>

<sub>Rendered from the app with sample data.</sub>

## 🎨 How pace works

The week is split evenly over your work days, so with 5 of them each day opens 20% of the week. **Today's
headroom** is what the days so far allow, minus what you used:

| Color      | Headroom left today             | With 5 work days |
| ---------- | ------------------------------- | ---------------- |
| 🩵 Surplus | Two days' budget or more        | 40% or more      |
| 🟢 Green   | More than half a day            | over 10%         |
| 🟡 Yellow  | More than a quarter of a day    | over 5%          |
| 🔴 Red     | A quarter of a day or less, or over | 5% or less   |

Days are counted in your local timezone, whatever hour the week resets
([ADR-002](docs/ADR/002-pace-and-work-day-model.md)).

**The near-term reading** catches a long sitting that eats the week. It is the agent's session limit when it
has one: green to 50%, yellow to 80%, then red. For logins without one, it is the share of the week used in
the last 5 hours, sampled from past readings: yellow at half a day's budget, red at a full day's.

**The burn rate** is measured over the last 24 hours. It needs about 2 hours of readings and the 5-hour one
about 30 minutes, so both are absent at first.

**When a source does not answer**, the last reading is shown as `cached` (*Stale* in the app), never as live. After a rate limit
the source is left alone for 5 minutes, doubling up to an hour
([ADR-003](docs/ADR/003-caching-and-resilience.md)).

## 🧩 How it fits together

```mermaid
flowchart LR
    subgraph P["🔌 agent-usage-providers"]
        Claude["claude<br/>Anthropic OAuth usage API"]
        Codex["codex<br/>ChatGPT usage API"]
    end

    Core["📦 agent-usage-core<br/>pace · verdicts · history · config"]
    Config[("config.json<br/>accounts · work days")]

    subgraph App["🍎 Agent Usage.app"]
        CLI["⌨️ agent-usage CLI"]
        Bar["menu bar · popover · settings"]
    end

    Cosmic["🐧 COSMIC applet<br/>planned"]

    Claude --> Core
    Codex --> Core
    Core --> CLI
    Config <--> CLI
    CLI -- JSON --> Bar
    CLI -.-> Cosmic
```

The app never reads a login or writes the config itself; it runs the CLI beside it. **Adding an agent** is
one module implementing `Provider` plus one line in the registry.

| Component             | State                         |
| --------------------- | ----------------------------- |
| `agent-usage` CLI     | ✅ Claude Code and Codex, live |
| macOS menu bar app    | ✅ built from source           |
| Homebrew cask         | ⏳ first release pending       |
| Linux COSMIC applet   | ⏳ planned                     |

Design decisions: [architecture](docs/ADR/001-agent-agnostic-architecture.md) ·
[pace](docs/ADR/002-pace-and-work-day-model.md) · [caching](docs/ADR/003-caching-and-resilience.md) ·
[macOS app](docs/ADR/004-macos-frontend.md) ·
[one app, shared accounts](docs/ADR/005-one-app-and-shared-accounts.md)

## 🔨 Build & test

```sh
cargo test
macos/build-app.sh --debug     # macos/build/Agent Usage.app
```

[AGENTS.md](AGENTS.md) has the Swift tests, conventions and pitfalls.

To release, bump `version` in the root `Cargo.toml`, push to `main` and run `scripts/brew-release.sh`. It
builds the app, attaches it to a `vX.Y.Z` release here and updates the cask in
[`fuabioo/tap`](https://github.com/Fuabioo/homebrew-tap). `--dry-run` stops before publishing.

## 📄 License

[MIT](LICENSE) © 2026 Fabio Mora

This is the successor to
[`claude-code-usage-indicator`](https://github.com/Fuabioo/claude-code-usage-indicator).

---

<div align="center">
<sub>Built by <a href="https://github.com/Fuabioo">Fuabioo</a> · <a href="docs/ADR/">design rationale in docs/ADR</a></sub>
<br/><br/>
<img alt="" src="docs/assets/footer.svg" width="100%" />
</div>
