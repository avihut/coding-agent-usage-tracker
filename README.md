# Agent Usage

[![CI](https://github.com/avihut/agent-usage/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/avihut/agent-usage/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/tag/avihut/agent-usage?label=release&sort=semver)](https://github.com/avihut/agent-usage/releases)
![macOS 15+](https://img.shields.io/badge/macOS-15%2B-blue)
![Swift 6](https://img.shields.io/badge/Swift-6-orange)
[![License: MIT](https://img.shields.io/github/license/avihut/agent-usage)](LICENSE)

How much of your coding agents' plan limits you have used, and when you will
run out — in the macOS menu bar, in a terminal dashboard, and from a script.
It meters Claude Code's session, weekly and per-model limits (the numbers in
the Claude app's Settings → Usage), with Codex and Antigravity CLI beside it
(Gemini CLI too, now deprecated).

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: light)" srcset="docs/media/menubar-light.png">
    <img src="docs/media/menubar-dark.png" width="400"
         alt="The menu bar item — Claude Code's three limits as digits, Codex's weekly limit as a ring — and the panel it opens: every limit with its reset time, a week of activity by model, and cost at API list prices">
  </picture>
</p>

- **Menu bar** — every limit at a glance, coloured by how likely you are to
  hit it, each agent drawn the way you choose (digits, bars, rings, a dot); a
  panel with reset times, run-out forecasts, a usage heatmap and a per-model
  token and cost breakdown. Several accounts, one meter each.
- **`agent-usage`** — the same dashboard in a terminal pane, down to a one-line
  strip, plus `agent-usage tui --status` for the tmux status bar.
- **`agent-usage limits`**, `cost`, `sessions`… — every number as text or JSON,
  for status lines and scripts.

![The terminal dashboard: limits, today's activity, per-model cost and the usage heatmap](docs/media/tui.gif)

![The command line: limits, models, sessions and a status-line segment](docs/media/cli.gif)

Everything pictured is synthetic data (`mise run media` re-makes it all).

## Install

macOS 15 or later. Sign in to Claude Code first: Agent Usage finds that sign-in
on its own and never asks for a password or a Keychain approval.

**In the terminal** — the dashboard, the commands and the background engine:

```sh
brew install avihut/tap/agent-usage
agent-usage
```

If Homebrew can't find it, the release that brings it isn't out yet: build the
menu bar app, below, which brings the engine, then use `mise run tui` for the
dashboard and `AgentUsage.app/Contents/MacOS/usage-cli limits` for the commands.

The first run sets up the engine, a launch agent that keeps the numbers
current. `brew upgrade` updates everything. To remove it, run
`agent-usage daemon uninstall`, then `brew uninstall agent-usage` (skip the
first if you have the menu bar app: it would switch off the app's engine too).

**In the menu bar** — the app has no download yet; your own Mac builds and signs
it. That takes Xcode (Swift 6) and [mise](https://mise.jdx.dev), and no Apple
developer account:

```sh
git clone https://github.com/avihut/agent-usage.git
cd agent-usage
mise trust && mise run setup   # pinned tools, the TUI's crates, the git hooks
mise run app                   # build, sign and launch the menu bar app
```

To update, `git pull` and `mise run app` again — the app tells you when a new
version is tagged. [Signing](docs/WORKFLOW.md#signing) covers the free
certificate that makes rebuilds quieter.

## Privacy

**One thing is on from the start and has a risk.** Once an hour, Agent Usage
asks Anthropic which limit resets are saved for your account, and presents
itself as Claude Code. Anthropic's rules don't allow that, and it could limit or
close the account. Nothing is asked before the panel, the dashboard or a command
has shown you this. To turn it off: `agent-usage resets off`, or Settings →
Accounts. [The risks](docs/PRIVACY.md#saved-resets-the-one-request-under-another-name)

Unofficial and independent — not affiliated with, endorsed by or supported by
Anthropic, OpenAI or Google. It reads your usage with your own local Claude
Code sign-in (access token only; never stored, never logged) from an
undocumented endpoint that may change without notice. It talks to four hosts
and no others, carries no analytics and no telemetry, and meters Codex,
Antigravity and Gemini CLI from their local files (Antigravity's plan limits
come from asking its own CLI, which uses its own sign-in —
[what that does](docs/PRIVACY.md#antigravity-cli-local-transcripts-and-its-own-cli-for-the-limits)).
Every destination, every file read
and the reasoning behind each is in [docs/PRIVACY.md](docs/PRIVACY.md); the
app lists the same inventory live under Settings → General → About.

## More

[CLI reference](docs/CLI.md) · [Terminal dashboard](docs/TUI.md) ·
[Background engine](docs/DAEMON.md) · [Accounts and harnesses](docs/HARNESSES.md) ·
[Architecture](docs/ARCHITECTURE.md) · [Contributing](CONTRIBUTING.md) ·
[Security](SECURITY.md) · [MIT license](LICENSE)
