# agent-usage redesign: shared brief

Deliverable: one self-contained `design/agent-usage-ds.html` the owner signs off before any code changes.

## Goal

1. The Quotas section of `~/CLAUDE.md` shrinks to a couple of obvious lines, because the tool got simpler.
2. The UI has an intentional layout. Today it grew by accretion.
3. One app: the CLI ships inside the `.app`, and `agent-usage` on PATH links to it (how `rex` does it).
4. The CLI surface is as small as possible.
5. Settings is a properly designed window.

## Settled decisions (do not reopen; flag a blocker if one is impossible)

- **Charm Hyper is removed entirely**, with everything that exists only for it: `--reset-time`,
  `--total-credits`, `--hyper-api-key`, `HYPER_*`, credit display, credit pools in the UI. No mock shows it.
- **Accounts are first-class and live in one config file**, `~/.config/agent-usage/config.json`, read and
  written by both app and CLI. Today extra accounts live only in the app's UserDefaults; that is the root
  cause of the long command in CLAUDE.md.
- An account is addressed by a short name: `agent-usage personal`. Bare `agent-usage` shows every account.
- `--keychain-service` goes away: the service is `Claude Code-credentials` for `~/.claude`, otherwise that plus
  `-` and the first 4 bytes (hex) of SHA-256 over the absolute config dir. Swift already derives it in
  `Settings.swift` (`resolvedKeychainService`).
- Old flags may break (alpha project), but **an existing config must keep working**: the parser denies unknown
  keys, and real configs contain `reset_time`, `total_credits`, `hyper_api_key`. UserDefaults accounts need
  importing too. Design that migration.
- Fail closed: never show one account's numbers under another's name; never present cached data as live.

## Facts

- Agents: Claude Code (several logins possible) and Codex. More may come through the `Provider` trait.
- The main Claude account has **no 5h session window**; a missing session is normal, not an error. The sampled
  "last 5h" burst takes its place.
- Color means **pace** (headroom left today), not percent used: surplus, green, yellow, red.
- The menu bar item shows the weekly reading with the near-term one tucked diagonally below it.
- Linux COSMIC applet is planned, so CLI and config cannot depend on macOS.
- Screenshots of today's UI: `docs/images/*.webp`. Code: `crates/`, `macos/AgentUsageMenuBar/Sources/`.

## Mock data (use exactly this everywhere)

Now: Mon 21 Dec, 5:10 pm. 4 work days, 25% per day.

| Account | Name | Weekly used | Near-term | Today | Day | Resets | State |
|---|---|---|---|---|---|---|---|
| Claude Code | `claude` | 42% | last 5h: 6% used | 33% left, green | 3/4 | Thu 24 Dec 8:00 pm, in 3d 2h | live |
| Codex | `codex` | 55% | last 5h: 11% used | 5% over, red | 2/4 | Sat 26 Dec 12:05 pm, in 4d 18h | out ~Tue at this rate, 53%/day |
| Personal | `personal` | 22% | session: 20% used | 53% left, surplus | 3/4 | Fri 25 Dec 10:59 am, in 3d 17h | cached 1:15 am |

## Writing sections

- Write only the files you own. Fragment body only: no `<html>`, no outer `<section>`; the page wraps it in
  `<section id="sec-<id>">`.
- Every CSS selector starts with `#sec-<id>`. At most one script, an IIFE scoped to that section.
- Tokens only, from `design/tokens.css`. No literal colors, radii or font sizes. Missing token: say so in the hand-back.
- Self-contained: no network, no web fonts. Agent glyphs: inline the SVGs in `Resources/agents/`.
- Open with one `<p class="key">` takeaway. Visuals before prose. Paragraphs of two lines at most.
- Plain, concise English, sentence case, no emoji. Real keyboard focus, labels, and contrast of 4.5:1 for text.
- Mark a choice only the owner can make with `<div class="gate">`: your pick first, then the alternative.
- Check your section headless in light and dark before handing back.
- Design only. Do not change app code, CLI code, README or `~/CLAUDE.md`. Do not commit.
- Never copy keys, tokens or emails from local config into a file.
