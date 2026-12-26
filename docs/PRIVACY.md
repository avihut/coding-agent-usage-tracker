# Privacy, credentials and policy

What this app reads, where it connects, and why each of those is allowed.
This is the standing record of the spec §10 amendments
([SPEC.md](SPEC.md) §10 is the rule set itself); the app's privacy
inventory (Settings → General → About) renders the same facts live, from
the providers' own declarations.

In short:

| The app… | With |
| --- | --- |
| calls `api.anthropic.com/api/oauth/usage` | your local Claude Code OAuth **access** token — read-only, re-read every cycle, never stored or logged |
| asks for your saved resets, on from the start, after it has shown you a notice | your access token, **under Claude Code's name**, at most once an hour. It could cost the account ([below](#saved-resets-the-one-request-under-another-name)) |
| fetches API list prices from `raw.githubusercontent.com` | nothing — a plain anonymous GET |
| reads `status.claude.com` | nothing — an anonymous conditional GET |
| checks `api.github.com` for this repo's newest release | nothing — an anonymous conditional GET |
| reads local files | each agent's own transcripts and session files, plus, in `.claude.json`, who is signed in and which promotions are running; read-only |
| sends macOS notifications | nothing leaves the Mac; off until you turn it on, and only then does macOS ask |
| writes inside an agent home | exactly one key, `cleanupPeriodDays` in that home's `settings.json`, and only when you move the transcript-retention control in Settings; the Antigravity CLI it runs for limits stamps its own files there itself |
| runs Antigravity's own CLI for its plan limits | `agy -p /quota` (its documented print mode) at most every 10 minutes while you use it; the CLI asks Google with its own sign-in, and only the limits are kept |

No other network destination, no analytics, no telemetry. Codex and
Gemini CLI are metered from local files alone; Antigravity CLI from its
local files plus its own CLI's quota report (below). The sections below are each
decision in full, in the maintainer's voice, in the order they were made.

## Why this is OK (policy note)

This app authenticates with my local Claude Code OAuth access token and calls
`https://api.anthropic.com/api/oauth/usage` — the same undocumented endpoint the
Claude app's own Usage screen uses. Reasoning for why this sits on the safe side
of Anthropic's subscription-auth policy:

- It consumes zero model capacity and makes no inference calls.
- It is strictly read-only over my own account's usage state.
- It has exactly one beneficiary: me, on my own machine.
- It sends its own honest `User-Agent` (`coding-agent-usage-tracker/<version>`),
  with one exception, on until you turn it off: [saved
  resets](#saved-resets-the-one-request-under-another-name). The reasoning here
  does not cover that request.

If this app ever grows a feature that calls a model, it switches to API-key auth
at that moment.

### Second network destination: the pricing feed

Cost estimates need current API list prices and Anthropic publishes no pricing
API, so the app fetches LiteLLM's community-maintained
`model_prices_and_context_window.json` from `raw.githubusercontent.com` — a
plain unauthenticated GET carrying only the app's own User-Agent, at most once
per day (attempted at most hourly while stale), filtered down to Anthropic
models and cached in App Support. This deliberately amends spec §10's
"api.anthropic.com only" rule (user-directed, 2026-08-13); nothing about the
account, the token, or local usage is ever sent there. If the fetch fails, a
pricing table bundled at build time keeps estimates rendering, marked as such.
Estimates are list-price counterfactuals ("what would this have cost on the
API") — subscription plans don't bill per token.

### Third network destination: the status page

The app shows whether Claude itself is up, so it reads Anthropic's own public
status page — `status.claude.com` (an Atlassian Statuspage;
`status.anthropic.com` redirects there). One endpoint,
`/api/v2/summary.json`, roughly 2 KB, as a plain anonymous GET on a
cookie-less session with an `If-None-Match` header and the app's own name
(`User-Agent`) and nothing else: no sign-in, no account data, no query
parameters. It is the same page anyone can
open in a browser, and the request says no more about me than opening it
would.

Polling idles at five minutes and tightens to one minute only while an
incident is open, so the all-clear arrives promptly without ever asking more
often than the page's own ten-second CDN cache could answer. Nothing fetched
is written to disk. This amends spec §10 (2026-08-19); a status host is
declared per provider and shown on the settings privacy card, and providers
that declare none stay entirely offline.

Since v0.93.0 the same host answers one more question, at start-up and on
wake only: `/api/v2/incidents.json`, the page's public incident history, read
the same anonymous way (no ETag needed — at most once per ten minutes). It
exists so an outage that opened AND closed while the Mac slept still shows up
as a dismissable "Outage overnight" notification the next morning; the
summary feed only remembers the last hour. Same host, same terms, no new
destination.

### Fourth network destination: this app's own releases

The app, or the engine it carries, checks this repository's newest GitHub
release every six hours —
one anonymous conditional GET of
`api.github.com/repos/avihut/agent-usage/releases/latest` on a
cookie-less session, nothing identifying beyond the public repo path. When a
newer version exists, a small accent arrow appears beside the version label
in the panel footer, and Settings → General says how to get it: one click, a
`brew upgrade`, or `git pull` and a rebuild, whichever way this copy was
installed. Settings → General governs the check: check now, automatic
checks off, or skip a version.

The command line package never makes this request (2026-12-24): Homebrew
installed it and `brew upgrade` updates it, so its engine has no feed to read.
Installing and upgrading are Homebrew's own requests, to GitHub, on your
command.

A release can carry the app as a disk image (2026-12-20). A copy you
downloaded by hand then fetches the next one when you click, never on its own
(from `github.com`, redirecting to GitHub's asset CDN), checks that it is
intact, signed by whoever signed the copy you have, and the version you
clicked, and swaps it in place. A copy Homebrew installed downloads nothing:
`brew upgrade` is Homebrew's own request. The app knows it is one from
Homebrew's record of it, a link under `/opt/homebrew/Caskroom/agent-usage-app`
(`/usr/local` on Intel), and reads nothing else of Homebrew's. A build sitting
inside a git checkout swaps nothing either (distribution channels,
2026-08-23). This amends spec §10 (2026-08-23).

Opening a downloaded app, macOS itself may ask Apple whether it was notarized
or its certificate revoked. That is the system's request, made for every app.

### One local identity read: which account is signed in

Claude Code's transcripts carry no account identity, so switching accounts
would silently blend two budgets into one history. The app therefore reads
the key `oauthAccount` of `.claude.json` — the file `/login` itself
maintains, `~/.claude.json` for the default home and its own copy inside
every other metered home — strictly read-only, and keeps a small local
ledger of which account was signed in when. The same key also gives the
plan's current name (`planDisplayName`, which Claude Code fetches with your
profile), so the panel calls the plan what Anthropic calls it. Usage is attributed against that timeline
honestly: exactly inside observed stretches, only by agreement across
unobserved gaps, and never at all for history from before the ledger
existed — ambiguity is shown as ambiguity, not guessed away. The identity
never leaves the machine: it is not attached to any request, and this read
adds no network destination. It is also deliberately NOT the Keychain — no
new credential reads, so no consent prompts, ever. This amends spec §10
(2026-08-25).

`usage-cli transcript <path>` (2026-09-06, v0.95.0) reads exactly the
transcript named on its command line plus the `<id>/subagents/**` files
beside it — the same read-only parse the scanner runs over
`~/.claude/projects` — so a session Claude Code wrote under another
`CLAUDE_CONFIG_DIR` (which the daemon never indexes) can be priced too, by
the same parser and the same rates. Nothing is cached and nothing leaves
the machine; this extends the transcript-read amendment to a user-named
path, not to any new tree the app walks on its own.

### The same file again: running promotions

Anthropic sometimes runs an offer on a plan, such as "Up to 2x" usage over
the holidays. The usage response doesn't mention it, but Claude Code caches it
for the account in the same `.claude.json`, under `cachedFeatureFlags` (with
the time it did so in `cachedFeatureFlagsAt`). So the read that tells the app
who is signed in now also looks there.

- **What is looked at.** All of the cached flags, because an offer's entry has
  a code name that changes with every offer. An entry with a start, an end and
  a short label or a sentence is taken for an offer; everything else is dropped
  in memory at once.
- **What is kept.** The label ("Up to 2x") and the two dates, in the digest and
  in the notices list, and the dates in `promotions.json` in the app's
  own Application Support folder, so forecasts can skip those days. Since
  2026-12-25 `promotions.json` also keeps the offer's number (2 for "Up to 2x"),
  taken from the label the app already reads, so forecasts can allow for it.
  Also since 2026-12-25: the sentence Claude Code keeps with an offer, word for
  word, as plain text without links, at most 400 characters and marked as
  Anthropic's words. It is in the digest while the offer runs. In the notices
  list (`notices.json`, same folder) it goes with the first new notice that
  comes a month or more after the offer's end. Beside a sentence about a reset
  that list and the digest have a short code made from the sentence and the
  sign-in, so that one you dismissed isn't told again.
- **What is never read.** The offer also carries an id tied to your account.
  The app has no field for it, so it can't be stored, shown or logged. And the
  app takes no date, amount or promise out of the sentence: it is there for you
  to read. It only checks whether the sentence says "reset", so that it can tell
  you about that one more clearly, and nothing else in it. The other texts Claude Code keeps, such as its banners and letters,
  are neither shown nor kept.
- **What it costs.** No other file read, no request, nothing written to the
  agent's folder, and nothing sent anywhere.

This amends spec §10 (2026-12-24, and 2026-12-25 for the sentence; both
user-directed).

## Alerts: one question from macOS, only when you ask for it

When Anthropic announces a limit reset, the app can tell you through macOS and
not only in its panel. For an account whose saved resets it asks for (below), it
tells you when a reset is there to use, and reminds you 3
days, 1 day and 3 hours before one ends, or the evening before where that would be
at night. A reminder needs **Send alerts**, macOS's permission, and saved resets not
turned off, and the app must
have seen the reset: one that arrives while the app is closed is told, and its
reminders set, the next time you open it. Nothing is told for an agent you hide
(Settings → General → Harnesses).

Alerts are off until you turn on **Send alerts** in Settings → General. Only a click
of yours there makes macOS ask whether the app may send notifications. Say no, and
everything else works as before; the app doesn't ask again by itself.

- **What an alert says.** The agent, your nickname for the account (or the word
  in its folder's name) where you have several, and then either the
  announcement's own sentence with the line the panel has under it, or the kind
  of the saved reset, how many there are, when they end, what they do or why they
  can't be used yet, and sometimes when the list was last checked. Once for each
  sign-in, that saved resets are on and have a risk, until you have seen the notice
  about it; a click on that one opens the panel.
- **What it never says.** Your email, an account id or the token; the
  announcement's sentence is passed on as Anthropic wrote it. Others may see your
  screen: these texts can stand on the lock screen, as macOS's own setting for
  previews says.
- **What macOS keeps.** Once the app has seen a reset, it hands its reminders to
  macOS ahead of time, so that they come with the app closed. Until then macOS
  keeps their text itself, and afterwards in Notification Center. The app, while it
  runs, takes back both when the reset is gone from the list or you turn "Show saved
  resets" off. Turn "Send alerts" off and it takes back those still waiting; what
  already stands in Notification Center stays until you clear it.
- **What is kept.** One file, `alerts.json`, in the app's own Application
  Support folder. For announcements: which one was told to which account, as
  codes, when, and since when it is gone. For saved resets: its kind, what it does and
  whether it can be used, a code for whose it is, **when it ends, how many there are
  and how many you were told of**, when that was, when
  the app first saw it and last checked the list, and which reminders were handed over
  and shown. For the notice about saved resets: the codes of the sign-ins an alert
  came for. So a restart doesn't repeat anything. The file is kept while alerts are
  off too. Turn "Show saved resets" off, or delete the account's data, and that
  account's part is deleted, by the app, while it runs. Only the code that says the
  notice had its alert stays, so that it doesn't come a second time.
- **What it costs.** No request, nothing more read from an agent's files, no
  entitlement. A click on a reset's alert opens the provider's usage page in your
  browser. The app can't use a reset.

This amends spec §10 (2026-12-25, user-directed).

## Saved resets: the one request under another name

Claude can hold limit resets for you to use later, and one you don't use in time
is gone. Anthropic gives the list of them only to Claude Code. Asked under this
app's own name, it answers without the list. So the app asks as Claude Code. This is
**on** from the start. The app asks nothing for a sign-in until a person was shown the
notice about it, and for 10 minutes after that: in the panel, in the dashboard, or
under the output of a command in a terminal. An alert doesn't count, nor does output
that goes to a file or another program, nor a terminal in which the app recognizes a
coding agent. Each Claude account has a switch, "Show saved resets", in
Settings → Accounts.

An agent that types into your own terminal looks like you to the app, so the notice can
count as shown without you having seen it; it then stays in the panel and in the
dashboard, in a small window as one line, until somebody presses OK or turns saved
resets off. If you hid Claude Code in the app, neither of them shows it.

**What it does.** Once an hour, right after the account's ordinary request, the
app sends a second one to the same address (`api.anthropic.com`), with your
access token, and presents itself as Claude Code. The version it names is the
highest one that ran in a terminal on this Mac, in that account's folder, in the
last 7 days; the app knows it from the transcripts it already reads. It never makes one
up: if there is none, it doesn't ask. While you wait for the first answer, the
ordinary request comes as soon as its 180-second floor and a running backoff allow,
not at the end of a quiet stretch.

**The risks.**

- Anthropic's rules don't allow a client to present itself as another one.
  Anthropic could limit or close your account for it. It can't tell this request
  from Claude Code's own.
- This code is public. So Anthropic could also block the app's ordinary request,
  for everyone who uses the app. This is on for everybody, so Anthropic will see far
  more of these requests than before, and that makes it likelier.

**What is kept.** The kind of each reset, how many are left, when they start and
end, whether they can be used now, and when that was checked: in
`saved-resets.json` in the app's own Application Support folder, and in the
digest. The answer itself is never stored, and the ids in it are dropped as it
is read. `resets-request.json`, beside it, holds when the app last asked and, after a
refusal, until when it waits. In
both files the account is a short code, not its name. The list of somebody who isn't
signed in here any more is deleted after 30 days. The switch is kept in the
app's settings as a short code, with when it was turned off or from when on it is
asked. An entry from before this version has the sign-in's own id, until you next use
the switch. `notices.json` holds the notice that this is on, with the short code and
when it was shown. While the app asks, it also holds a notice for each
reset (its kind, how many, when it ends, what it does, whether it can be used, and
the short code), and the notice about an announced reset says whether the list had
one. `alerts.json` and, with alerts on, macOS hold what
[Alerts](#alerts-one-question-from-macos-only-when-you-ask-for-it) says.

**What it never does.** It never uses a reset, and has no code that could. If
Anthropic refuses, gives no list for the account, or answers twice in a row with
something the app can't read, it doesn't ask again for a day.
If somebody else signs in to the same folder, nothing is asked for them until the
notice was shown for their sign-in too; reminders already set for the first sign-in
still come.

**How to stop it.** Press "Turn Off" in the notice, turn the switch off, or run
`agent-usage resets off`, which also works before anything was asked. "Off" stays off
through updates. Each Mac has its own switch. A request that is just out is taken
back, and nothing of an answer is kept. The list and its notices are deleted at once,
or when the app or its background engine runs next. The app takes the reminders back
too, while it runs: turned off with the app closed, those macOS already has still come
until you open it. The time of
the last request stays, so that switching off and on can't ask more often. Where
you signed out, or somebody else is signed in, the button beside the switch does the
same.

This amends spec §10 (twice on 2026-12-25, user-directed).

## Several agent homes: no new destination

This adds **no network destination**. Each enabled home polls the same
usage endpoint with its own token, through the same 180-second floor and
the same backoff; the pricing feed, the status page and the release feed
stay one poll per provider, not one per home — and since v0.101.0 the rate
feed is one poll for ALL providers, shared. Discovery is passive: the
app lists `~/.claude*` directories that look like homes, reads the one
identity key it already reads to name the offer, and reads nothing
credentialed — no `.credentials.json`, no Keychain — until you enable that
home in Settings → General → Accounts. Dismiss an offer and it stays quiet
until that home is signed in as somebody else. Each enabled home's
Keychain item is `Claude Code-credentials-<first 8 hex of SHA-256 over the
home's path>` — Claude Code's own naming rule — read through the same
promptless `security` path, so a second account is still no consent
dialog. Spec §10 amended 2026-09-06.

## Every harness at once: no new destination

This adds **no network destination**. Each harness reads exactly what it
always read: Claude its usage endpoint and its own homes, Codex and Gemini
their local session files and no credentials at all. Metering them together
grants none of them anything new, and whether a harness exists is decided by
`stat` on the directories it already declares. It is in fact one request
FEWER per day: the LiteLLM rate feed is a single mixed-vendor document that
every harness slices differently, so its bytes are now fetched once and
shared rather than once per harness. The privacy card lists every metered
harness's hosts and files, one block each — what the app reads is the union,
so the card that names it is too.

## Antigravity CLI: local transcripts, and its own CLI for the limits

(2026-11-21, user-directed.) Antigravity CLI succeeds Gemini CLI for
Google's plans. Its tokens come from its own files, with no network
destination and no credential; its plan limits come from asking the CLI
itself.

**What it reads, read-only.** The file NAMES in
`~/.gemini/antigravity-cli/conversations/` — never a conversation
database's contents: opening a SQLite database that is in WAL mode creates
files beside it, and that would be a write inside the agent home. For each
listed conversation it reads the step log the CLI writes beside it,
`brain/<id>/.system_generated/logs/transcript.jsonl`, and decodes only
timestamps, step types, model ids and token counts — never message text,
thinking, tool calls or their output. It never walks `brain/` (which holds
worktrees), and never opens the CLI's credential or state files, or
anything belonging to the Antigravity app.

**Where the plan limits come from.** Antigravity keeps its quota on Google's
servers; nothing on disk holds it. The CLI has a documented, scriptable way
to print it — `agy -p /quota --output-format json` — which runs "without
starting an agent turn, spending quota, or leaving a conversation behind".
So there is nothing to set up ("There shouldn't even be a path that
requires extra work from the user to start metering antigravity" —
2026-11-21), and the app runs exactly that, under these terms:

- **What runs.** `agy -p /quota --output-format json --log-file /dev/null`,
  with `AGY_CLI_DISABLE_AUTO_UPDATE=true` (Google's documented switch; the
  Homebrew cask sets the same one) so the run neither logs nor checks for an
  update, from `/`, in a minimal environment. `agy` is the CLI's own install
  (`~/.local/bin`, or Homebrew's `bin`), confirmed by its `--version` — never
  the desktop app's editor launcher of the same name. Should a run ever come
  back as an agent turn rather than the limits report (a future CLI
  treating `/quota` as a prompt), that install is never asked again until
  it changes — at most one turn per update, never one per run.
- **How often.** At most once every ten minutes, only when Antigravity has
  written a conversation since the last reading, one at a time, stopped
  after two minutes if it hangs (with anything it started), and backing off
  to two hours when it fails — your clicking refresh skips that backoff,
  never the ten minutes. A run that merely didn't finish in time (a busy
  Mac) is shown as "slow to answer", but it doesn't add to that backoff:
  after such runs alone it's tried again at the next ten-minute mark,
  never sooner (an earlier real failure's wait still stands). It runs at
  the same priority as your agents: below that, on a Mac whose every core
  is busy, the version check — a fraction of a second normally — took
  longer than the 10 seconds it was given (corrected 2026-11-22; it was
  stopped after 30 seconds, 10 for the version check, and every timeout
  backed off). It runs only
  in the process that runs the meters (the background daemon, or the app
  when no daemon is running). A Mac that doesn't use Antigravity never runs
  it. Each run takes about two seconds and half a second of CPU — about
  three seconds with every core busy.
- **What it costs your plan.** Nothing: measured readings were identical
  before and after, and the run reports zero turns and zero tokens.
- **The network.** The CLI, not this app, contacts Google's Cloud Code
  backend (`daily-cloudcode-pa.googleapis.com`) with its own sign-in —
  the same requests any start of the CLI makes. This app opens no
  connection to Google; its four destinations stay four.
- **Its sign-in.** The CLI reads its own sign-in from your login Keychain
  through Apple's `security` tool, which never prompts, and may refresh it
  and write it back, as it does whenever you run it. This app never sees,
  reads or stores any of it.
- **What the CLI writes inside its own folder.** Each run stamps the
  modification time of `cache/onboarding.json`, `conversation_summaries.db`
  and `crashes/` under `~/.gemini/antigravity-cli`, and so of the folders
  holding them (measured; no sizes change). If you have an Antigravity
  session open at the time, that database's SQLite companion files
  (`-wal`, `-shm`) can appear beside it and stay while your session holds
  it — the CLI's own database at work. Without the two switches above it would also write a log, an
  `implicit/` file and its update check's markers — the switches turn those
  off. This is the one place an agent home is written to on this app's
  initiative, and it is the vendor's own process doing it: the app itself
  still writes nothing there.
- **What the app keeps.** Each bucket's id, remaining fraction and reset
  time, in `quota-probe.json` in its own Application Support folder (mode
  0600), beside where it found the CLI (path, size, date, whether it
  answered as the CLI) and when it last asked and how often that failed;
  the limits also sit in its usage cache like any reading. The rest of the
  output — its text, names and descriptions — is dropped before anything
  is written, and nothing the CLI prints is logged.

Every pool the reading reports gets its meters: the Gemini session and
weekly limits, the Claude + GPT pool, and Gemini 4 Argon's separate weekly.
If the CLI isn't installed, Antigravity still meters tokens, models and
activity, and simply shows no limits; if it can't be read (not signed in,
timed out, unreadable), the last limits stay on screen, greyed, with the
reason. Spec §10 amended twice on 2026-11-21: the transcripts, and this run,
which replaced the hand-installed status-line export the first amendment
had.

**Gemini CLI is deprecated.** Its plan sign-in stopped working in mid-2026,
so for most people it writes nothing any more. It is still metered for
anyone running it on an API key, and labelled as deprecated in Settings and
`usage-cli harnesses`. Spec §10 amended 2026-11-21.

## What stays after a transcript is deleted

(2026-12-24; amends spec §10.) Agents delete their old transcripts — Claude
Code after 30 days by default — and the totals, costs and heatmap used to
shrink with them. They no longer do. For each transcript that is gone, the
app keeps numbers:

- **For good, per day and model:** the count of messages and prompts, and the
  tokens of each kind (input, output, cache reads and writes).
- **For 56 days, per minute and model:** the tokens of each kind,
  which past limit windows are drawn from. A minute stops counting when it
  is 56 days old. Once a day, while the app or its daemon runs, such minutes
  are deleted from the disk, for every account it meters, in use or not. So
  they are gone about a day later at most, or when the app next runs.
- **Hashes, for good:** one of the transcript's own file name, and one of
  each call it shared with another transcript (a resumed or forked session
  copies its history). They hold no text. Without the first, a transcript
  restored from a backup would count twice; without the second, a copied
  call would.

**Not kept:** the title, any prompt text, the folder, the branch. They leave
with the transcript, and its session leaves the Sessions list. If the whole
transcripts folder is missing — an unmounted disk looks the same as a
deletion — the app's cache stays as it was for 30 days before those go.

**An account it no longer meters** (turned off, removed without its data, or
with no transcripts folder when the app started) is not touched at all: its
minutes, and what the cache last held, stay until it is metered again or its
data is deleted.

**Where.** On this Mac only, never sent anywhere: in the account's folder
under `~/Library/Application Support/io.github.avihut.AgentUsage/<agent>/<account>/`,
readable by you alone. `token-history.json` holds the days and the hashes,
`token-history.previous.json` the copy before it (never any minutes), and
`token-history-minutes.json` the minutes. A damaged file is set aside as
`token-history.damaged.json` (no minutes either) and deleted after 56 days.

**How to delete it.** Delete every file there whose name begins with
`token-history`. The app starts again from the transcripts that still exist.
Removing an account you added, together with its data, deletes them too.

What was deleted before this shipped is gone; the app doesn't guess it back.

## Known risk: undocumented endpoint

`/api/oauth/usage` is not in the public API docs and may change shape or go away
without notice. Consequences for the code: every response field is optional,
unknown limit kinds render generically, and schema changes degrade to a readable
error state — never a crash or a blank menu bar item. The network layer is
isolated so a migration to a supported endpoint, if one ships, is a one-file
change.

## Credential rules (non-negotiable)

- Read the home's own `.credentials.json` first, fall back to its login
  Keychain item — `Claude Code-credentials` for `~/.claude`, suffixed with
  the first 8 hex of SHA-256 over the home's path for any other (Claude
  Code's own rule) — read via `/usr/bin/security find-generic-password`,
  the same Apple tool Claude Code writes it with, so the read never trips the
  Keychain consent dialog (Claude Code rewrites the item on every token refresh,
  which resets any per-app "Always Allow" a native read had earned).
- Access token only. The refresh token is never read or used.
- Never write to the Keychain. Never cache the token in memory or on disk —
  re-read every refresh cycle so Claude Code's own token refresh is picked up.
- The token is never logged, persisted, put in a URL, or included in any error.
- No feature may require entering system credentials (Keychain consent, admin
  authorization) for the app's regular operation — the promptless read above
  is the standing mechanism. Any narrowly-scoped exception needs its own
  documented spec §10 amendment reasoning out why no promptless path exists.
