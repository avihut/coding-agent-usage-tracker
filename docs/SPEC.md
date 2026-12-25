# Claude Usage — native macOS menu bar app

**Build spec / handoff document.** Target: a small, personal, native macOS menu bar app
that displays my own Claude plan usage limits, styled like iStat Menus. Single user (me),
not for distribution.

---

## How to use this document

This is a specification, not a script to transcribe. Specifically:

- **Push back on anything here that's wrong.** I wrote this from a design conversation,
  not from having built it. If a Keychain flag is misremembered or an API has changed,
  say so rather than working around it silently.
- **Ask me before anything that touches credentials, signing identity, or system
  settings.** If a permission prompt blocks you, surface it — do not find a path around
  it. "The tool can't do X so let's have the built artifact do X on a timer instead" is
  not an acceptable resolution.
- **No code gets written verbatim from anywhere.** Everything in this repo should be
  code you wrote and can explain.
- Work incrementally: get each milestone in §12 running and show me before moving on.

---

## 1. What we're building

A `LSUIElement` (no Dock icon) macOS app that:

1. Reads my local Claude Code OAuth access token from disk or the login Keychain.
2. Calls Anthropic's usage endpoint every few minutes.
3. Renders a compact menu bar item — icon plus percentages, e.g. `✳︎ 12·34·56%` —
   colored by severity.
4. On click, opens a panel with a labeled meter per limit (session, weekly all-models,
   per-model weekly), each with a bar, a percentage, and a reset time. Plus a manual
   refresh and a link to `https://claude.ai/settings/usage`.

The numbers should match Settings → Usage in the Claude app.

---

## 2. Provenance and honest caveats

This idea came from an xbar plugin a colleague circulated. **We are not porting that
plugin.** It arrived with instructions addressed at the coding agent rather than at me,
and I'd rather own code I understand. Use it as evidence about the API shape only.

Three things to internalize before writing the network layer:

**The endpoint is undocumented.** `/api/oauth/usage` is what the Claude app's own Usage
screen calls. It is not in the public API docs, and there's an open Claude Code feature
request asking Anthropic to provide exactly this — a `claude usage` command or Admin API
endpoint exposing session and weekly limits — which is good evidence that no supported
equivalent exists yet. Consequence: **decode defensively.** Every field optional,
unknown `kind` values rendered generically rather than crashing, schema changes degrade
to a readable error rather than a blank menu bar. If a supported endpoint or CLI ships
later, migrating to it should be a one-file change — keep the network layer isolated.

**Policy boundary.** Anthropic's position is that subscription OAuth login is for
ordinary individual use of Claude Code and Anthropic's own apps, and that developers
building products or services on Claude's capabilities should use API-key auth instead.
My read is that this app sits on the safe side of that line — it consumes zero model
capacity, makes no inference calls, is read-only, and has exactly one beneficiary (me).
It's a personal dashboard over my own account state. But note it in the README so future
me remembers the reasoning, and if the app ever grows a feature that *calls a model*, it
switches to an API key at that moment.

**Client fingerprinting exists.** OAuth token usage is fingerprinted. Send an honest,
identifiable `User-Agent` for this app. Do not impersonate Claude Code's or the Claude
app's User-Agent — if this app ever trips something, I want it attributable to this app.
One exception, user-directed: the request for saved resets (section 10, amendment
2026-12-25). It is on from the start, after a notice (same section).

---

## 3. Before writing code — verify and report back

Run these and tell me the results. Several downstream decisions depend on them.

```bash
# Which credential path applies on this machine?
ls -la ~/.claude/.credentials.json

# If the file is absent, confirm the Keychain item exists (this will prompt — that's fine,
# it's me at the keyboard):
security find-generic-password -s "Claude Code-credentials" 2>&1 | head -20

# Toolchain
sw_vers && xcodebuild -version
security find-identity -v -p codesigning
```

If `~/.claude/.credentials.json` exists, the entire Keychain section below becomes a
fallback path and the signing problem largely evaporates. Check this first.

---

## 4. Architecture

Small enough to stay flat. Suggested modules:

| Module | Responsibility |
|---|---|
| `CredentialSource` | Protocol; `FileCredentialSource` + `KeychainCredentialSource`, tried in order |
| `UsageClient` | One `URLSession` call, typed errors, no retry policy of its own |
| `UsageModels` | `Codable` structs for the response |
| `MeterBuilder` | Response → ordered `[Meter]` view models (label, pct, reset, severity) |
| `UsageStore` | `@Observable` state: current meters, last-updated, error, cached-fallback flag |
| `Scheduler` | Timer + wake/network-change triggers |
| `StatusItemRenderer` | Draws the `NSImage` for the bar |
| `UsagePanel` | SwiftUI dropdown |

Keep `UsageClient` free of UI and `StatusItemRenderer` free of networking so both are
independently testable.

---

## 5. Credentials

**Order:** try `~/.claude/.credentials.json` first, fall back to Keychain. Extract
`claudeAiOauth.accessToken`; tolerate the JSON being the OAuth object itself rather than
wrapped.

Keychain query — note what's deliberately absent:

```swift
let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "Claude Code-credentials",
    kSecReturnData as String: true,
    kSecMatchLimit as String: kSecMatchLimitOne,
]
var item: CFTypeRef?
let status = SecItemCopyMatching(query as CFDictionary, &item)
```

**Do not set `kSecUseDataProtectionKeychain: true`.** That targets the iOS-style
data-protection keychain, which needs an entitlement and access group we don't have, and
won't find this item. Omitting it uses the file-based login keychain — the same store
`security find-generic-password` reads.

Four rules, in descending order of how much time they'll cost if ignored:

1. **Do not enable App Sandbox.** A sandboxed app can only reach its own keychain access
   group; reading another app's credentials is structurally impossible, not merely
   prompted. This forecloses Mac App Store distribution, which is irrelevant here.
2. **Sign with a stable identity.** The Keychain ACL that "Always Allow" writes is keyed
   to a designated requirement derived from the code signature. Xcode's default ad-hoc
   signing derives identity from the binary hash, so *every rebuild is a new app* and
   re-prompts. No paid Apple Developer account needed: create a self-signed
   code-signing certificate in Keychain Access and set it as the manual signing identity.
   Verify with `codesign -dvvv` that the identity is stable across two consecutive builds.
3. **Re-read the token every refresh cycle. Never cache it in memory.** The access token
   is short-lived; Claude Code refreshes it and writes the new value back. Re-reading
   picks up the fresh token automatically. Caching means the app works for an hour and
   then 401s forever.
4. **Read-only, access token only.** Never read, use, or rewrite the refresh token.
   Never write to the Keychain item. Rewriting it is the one way this app could break
   Claude Code's login, and there is no feature that justifies the risk.

The token must never be logged, written to disk, included in error messages, or placed
in a URL. It exists in memory for the duration of one request.

---

## 6. API client

```
GET https://api.anthropic.com/api/oauth/usage
Authorization: Bearer <accessToken>
anthropic-beta: oauth-2025-04-20
Content-Type: application/json
User-Agent: <this app's own identifier>/<version>
```

Timeout 15s. Map errors to a typed enum, not strings:

| Condition | State | UI |
|---|---|---|
| 401, or a 403 that isn't a plan refusal | `.signInExpired` | "Sign-in expired — open Claude Code" |
| 403 refusing the plan (`oauth_not_allowed_for_organization`, 2026-12-03) | `.paymentLapsed` | "Payment due — Claude Code can't use this plan", on that account (HARNESSES.md "Account standing") |
| Other HTTP | `.http(code)` | Show the code |
| Transport failure | `.network` | Retry **once** after ~2s, then fall back |
| Decode failure | `.schema` | "Unexpected API response" — do not crash |

On any failure, fall back to the last successful response cached at
`~/Library/Caches/<bundle-id>/usage.json`, render it greyed with a "cached HH:mm" note.
**Cache the response body only — never the token.**

Retry exactly once, only for transport errors. A 401 will not fix itself on retry, and
this thing runs unattended — no retry storms against an undocumented endpoint.

---

## 7. Response shape

Canonical source of truth is the `limits` array. Legacy top-level `five_hour` /
`seven_day_*` buckets with a `utilization` field may appear on some accounts — implement
as a fallback only if §3 shows this account returns them. Don't build the fallback
speculatively.

Representative payload (use as a test fixture):

```json
{
  "limits": [
    {"kind": "session", "group": "session", "percent": 12, "severity": "normal",
     "resets_at": "2030-01-01T12:00:00Z", "scope": null, "is_active": false},
    {"kind": "weekly_all", "group": "weekly", "percent": 34, "severity": "normal",
     "resets_at": "2030-01-04T12:00:00Z", "scope": null, "is_active": false},
    {"kind": "weekly_scoped", "group": "weekly", "percent": 56, "severity": "normal",
     "resets_at": "2030-01-04T12:00:00Z",
     "scope": {"model": {"id": null, "display_name": "Fable"}, "surface": null},
     "is_active": true}
  ],
  "spend": {"used": {"amount_minor": 0, "currency": "USD", "exponent": 2},
            "limit": {"amount_minor": 5000, "currency": "USD", "exponent": 2},
            "enabled": true}
}
```

Notes:
- `percent` is 0–100; clamp anyway.
- `severity` other than `"normal"` forces warning color regardless of percentage.
- `scope.model.display_name` builds the label: `Weekly · Fable`.
- `resets_at` is ISO-8601 with `Z`. `ISO8601DateFormatter` with
  `.withFractionalSeconds` needs a second formatter without it as a fallback — the field
  is inconsistent about fractional seconds.
- `spend` is optional; render a credits line only when present.

Label and ordering: `session` → "Session (5h)" (rank 0), `weekly_all` →
"Weekly · all models" (rank 1), anything scoped → "Weekly · {display_name}" (rank 2).
Sort by rank. Unknown kinds get a title-cased fallback label at rank 2.

---

## 8. Menu bar rendering

Bar item shows: icon, then rank-0 and rank-1 percentages, then the **maximum** of the
scoped percentages, joined by `·`. So `✳︎ 12·34·56%`.

- `NSStatusItem` with `.variableLength`, custom-drawn `NSImage` via
  `NSImage(size:flipped:drawingHandler:)`.
- Height from `NSStatusBar.system.thickness`, never hardcoded 22.
- `isTemplate = false` because we need color for thresholds — which means handling
  light/dark ourselves by observing `effectiveAppearance`.
- Thresholds: ≥70% orange, ≥90% red, cached-fallback grey. Make these constants.
- Monospaced digits (`NSFont.monospacedDigitSystemFont`) so the width doesn't jitter
  every refresh.

Panel: `MenuBarExtra` with `.menuBarExtraStyle(.window)` (macOS 13+) is a reasonable
hybrid — SwiftUI panel, custom `NSImage` label. One row per meter: label, bar, `%`,
reset time ("resets in 3h 20m" under 24h, "resets Sat 14:00" beyond). Footer: last
updated, Refresh, and the settings link.

---

## 9. Lifecycle

- `LSUIElement = true` in Info.plist.
- Launch at login via `SMAppService.mainApp.register()`, exposed as a toggle.
- Refresh timer with generous `tolerance` (this is a background poller; let macOS
  coalesce it). Default 5 minutes, configurable.
- **Refresh on `NSWorkspace.shared.notificationCenter` `didWakeNotification`.** Without
  this, the numbers are stale every time I open the lid — this is the single thing that
  makes these widgets feel broken.
- Also refresh when network reachability returns, if cheap to add.
- Never poll faster than 60s even on manual refresh; debounce the Refresh button.

---

## 10. Hard constraints

Non-negotiable; flag rather than work around:

- No writes to the Keychain, ever. No reads or use of the refresh token — for
  ANY provider's credential store. These bind the app. BY PROXY (amendment
  2026-11-21, second, below): the Antigravity CLI the quota probe spawns
  manages its own sign-in as it does whenever it starts — it may refresh
  it and write it back to its own Keychain item — while the app reads,
  writes and passes no credential of its.
- No consent-prompt regressions (amendment 2026-08-25, user-directed): under
  no circumstances may a feature require the user to enter system
  credentials — Keychain consent, admin authorization, TCC dialogs — for the
  app's REGULAR operation. The v0.82.1 promptless credential path
  (`/usr/bin/security find-generic-password -w`, the item's own client) is
  the standing mechanism and must never be replaced with a native read. A
  very specific dedicated feature MAY warrant an exception, but only with
  its own amendment here reasoning out why no promptless path exists.
- Network destinations, exhaustively: `api.anthropic.com` (the Claude
  provider's usage endpoint) and `raw.githubusercontent.com` (the LiteLLM
  pricing feed — plain GET, no credentials attached; amendment 2026-08-13).
  No analytics, no crash reporting, no telemetry.
- Adding a provider = a new `UsageProvider` implementation plus an amendment
  here naming its hosts and any local trees it reads. The settings privacy
  card renders exactly every METERED provider's hosts plus the pricing
  feed's (each metered provider's, since v0.101.0 — before that, the one
  active provider's).
- Codex provider (amendment 2026-08-15): reads `~/.codex/sessions` strictly
  read-only — the rollout JSONLs where Codex itself records per-turn token
  usage and the server's rate-limit snapshots, plain or in the `.jsonl.zst`
  form Codex compresses week-old ones into (2026-11-21: the same files,
  decompressed in memory by the app's own decoder; no new path, nothing
  written). `~/.codex/auth.json` is never
  read, no credentials are used, and the provider adds zero network
  destinations. Harness auto-detection stats session-file mtimes under the
  same tree, read-only. Sessions (v0.31.0): each rollout file lists as one
  session in the sessions browser under the same materialization contract —
  the scrubbed first-prompt preview (as the session title), cwd, CLI
  version, and activity stretches persist only in the app's own scoped
  cache; full message text never persists.
- Gemini provider (amendment 2026-08-15): reads `~/.gemini/tmp` strictly
  read-only — the prompt log (`logs.json`, decoding only timestamps and
  entry types; message text is never materialized) and chat session
  headers. `oauth_creds.json` and `google_accounts.json` are never read;
  zero network destinations. Its one meter is a LOCAL prompt count against
  a user-assumed daily cap — Google serves no readable usage numbers.
- Sessions browser (amendment 2026-08-15, v0.30.0): `~/.claude/projects`
  is read strictly read-only (codifying a read the app has performed since
  v0.2.0, predating this amendment convention) — and, since v0.96.0, the
  same `projects/` tree inside every metered home under the
  additional-agent-homes amendment below. The session index
  MATERIALIZES new categories from those transcripts: session titles
  (Claude Code's own `aiTitle` records), a first-prompt preview (≤120
  characters, scrubbed of ANSI/data blobs — when no aiTitle exists, the
  persisted title IS that preview), working directory, git branch,
  `entrypoint` (interactive vs background classification), Claude Code's
  version stamp, and activity stretch intervals. All of it persists ONLY in
  the app's own provider-scoped `activity-cache.json`; the detail page's
  message rows and their prompt previews are parsed on demand and live
  in-memory only. Full message text is never persisted anywhere, and
  nothing leaves the machine. `usage-cli sessions` reads that cache without
  ever writing it — the app remains the cache's sole writer.
- Status feed (amendment 2026-08-19, v0.86.0): the engine may GET the active
  provider's PUBLIC status page — for Claude, `status.claude.com` (an Atlassian
  Statuspage; `status.anthropic.com` 301-redirects there, so the final host is
  contacted directly). Exactly one endpoint, `/api/v2/summary.json`, on a
  cadence that idles at 5 minutes and tightens to 60s only while an incident
  is open. Plain anonymous GET with `If-None-Match` revalidation on an
  ephemeral, cookie-less session, under this app's own `User-Agent`: no
  credentials, no cookies, no query parameters, nothing identifying the user —
  a poll tells the page nothing about the
  user that reaching the page at all would not. Nothing from the feed is
  written to disk; the normalized card rides in the digest like every other
  rendered fact. (Extended 2026-09-05, v0.93.0: the SAME host's
  `/api/v2/incidents.json` — the page's public incident history — is read
  once at engine start and once per wake, under the same anonymous terms, so
  an outage that opened and closed while the Mac slept can be recorded as a
  notification. No new destination; incidents the ledger already holds are
  never altered by it.)

  Status hosts are declared per provider via `UsageProvider.statusFeed` and
  rendered on the settings privacy card on their own line — deliberately NOT
  folded into `networkDestinations`, because that list's emptiness is what
  makes a provider "local" (no budget gauge, refresh = rescan), and a status
  page must never flip that classification. Codex and Gemini declare no feed
  and remain zero-network; each future one is its own amendment naming its
  host.
- Self-update feed (amendment 2026-08-23, v0.87.0, user-directed — "primary
  distribution is through GitHub"): the engine may GET this APP's own newest
  release record from `api.github.com` — exactly one endpoint,
  `/repos/avihut/agent-usage/releases/latest`, every six
  hours. Plain anonymous conditional GET on an ephemeral, cookie-less
  session, honest User-Agent (GitHub requires one), nothing identifying
  beyond the public repo path. The normalized card rides in the digest;
  nothing from the feed is written to disk.

  The release ASSET download — `github.com` /
  `objects.githubusercontent.com` (the CDN its download redirects to) — is
  never automatic: it happens only on an explicit user click, in the app,
  followed by codesign verification, a version match against the clicked
  release, and an in-place bundle swap with rollback.

  Distribution channels (amendment 2026-08-23, v0.88.0, user-directed —
  "think of it as distribution streams"): how an install learns about and
  applies updates is owned by its auto-detected distribution channel
  (`Distribution`). Today's one channel is GitHub, in two flavors. A
  standalone release install (typically /Applications) gets the full
  one-click pipeline above. A bundle built inside a git checkout
  (`mise run app`) polls the SAME anonymous feed — knowing it's behind is
  half the point — but only INFORMS: pull-and-rebuild guidance, never the
  bundle swap, because a working tree's build product is not the app's to
  overwrite. The source flavor may run git, but strictly LOCAL and
  READ-ONLY (`rev-parse` against the checkout the bundle lives in — branch,
  commit, is-the-tag-pulled); never fetch/pull/ls-remote, since networked
  git would spend the user's own credentials against hosts outside this
  section's destinations. Future channels are each their own amendment: a
  direct-download build would name its own feed host; a store build
  declares no feed and the entire update surface goes dark, because the
  store owns updates there. This is an APP-scoped destination, not a
  provider one — it is not in any provider's `networkDestinations`, does
  not affect `isLocalProvider`, and appears on the privacy card on its own
  line whenever a channel polls the feed.

  The app is distributed (amendment 2026-12-20, user-directed — the app and
  the command line tools, "they both need to be distributable"; supersedes
  the 2026-09-20 source-only decision). A release may carry the app as
  `AgentUsage-<version>.dmg`, signed with a Developer ID, hardened, entitled
  to nothing and notarized. A copy installed by hand takes the one-click
  pipeline above; a copy Homebrew placed is a third GitHub flavor that only
  informs, because Homebrew owns that bundle; a checkout build is unchanged.
  No destination is added: the feed and the asset hosts are the ones above.
  The signing key and the notary login exist only in the maintainer's
  keychain. No workflow signs the app or may be given the means to. The app
  run from its disk image or a translocated path registers nothing.
- Account presence (amendment 2026-08-25, v0.89.0, user-directed — "an
  account presence timeline that can be used for account usage
  attribution"): the engine may read the active provider's agent's OWN
  identity record, strictly read-only — for Claude, the key
  `oauthAccount` (and, since the promotions amendment below, two more) of `.claude.json`, the file `/login` itself rewrites
  (`~/.claude.json` for the default home; since v0.96.0 each metered home's
  own copy, under the additional-agent-homes amendment below).
  Observations coalesce into epochs in the app's own provider-scoped
  `account-presence.json`; the digest carries the attribution: inside an
  epoch exact, unobserved gaps owned only when both edges agree, ambiguous
  otherwise and forever, and everything before the first observation
  permanently unattributed — history is never backfilled by assumption.

  The identity is LOCAL ONLY: never attached to any request, never hashed
  into anything transported, never written outside the app's own scope.
  This read adds zero network destinations. It is emphatically NOT the
  Keychain: the credentials item carries no identity, and reading it any
  new way risks re-opening the consent-prompt story v0.82.1 closed — an
  identity source must never touch a credential store. Declared per
  provider via `UsageProvider.accountIdentity` (Codex/Gemini declare
  none; their agents' credential files remain never-read per their own
  amendments above); rendered on the settings privacy card on its own
  line. Each future provider's identity source is its own amendment
  naming its file.
- Running promotions (amendment 2026-12-24, user-directed — "we also need to
  monitor benefits like Claude's current 2x usage throughout christmas"): the
  same read of the same `.claude.json`, at the same moments, may also decode
  `cachedFeatureFlags` and `cachedFeatureFlagsAt`, where Claude Code caches
  the offers it shows. An offer's entry has a code name that changes, so
  every cached flag is looked through for the SHAPE of an offer (two dates
  and a label or, since 2026-12-25, two dates and a sentence) and everything
  else is dropped in memory. Kept: a short label,
  the two dates and, since 2026-12-25, the number that label states ("Up to
  2x" is 2), for the forecast alone. The sentence Claude Code keeps with an
  offer may be kept and shown word for word, as plain text without links, at
  most 400 characters, marked as Anthropic's words. The app reads no date,
  amount or promise out of it. The account-tied id is still never decoded.
  (That sentence: amendment 2026-12-25, user-directed; until then the text
  was neither shown nor kept.) Of that sentence the app reads one thing
  (amendment 2026-12-25, user-directed: "so I'll never miss it"): only whether
  it speaks of a reset, so that the announcement is told loudly. No date,
  amount, kind or count is read out of it, and no line, notice or reminder of
  the app's own gives a last day for an announced reset. Read-only, no new destination,
  no other file read, no timer of its own, nothing sent anywhere. The privacy card
  names it on its own line.
- Notifications (amendment 2026-12-25, user-directed): the app may ask macOS
  for permission to send notifications. This is a system prompt, so it is an
  exception to the 2026-08-25 rule, for this one feature. macOS offers no way
  to show a banner without it; the silent, provisional kind is not used,
  because it would take a permission nobody gave. The prompt may appear ONLY
  as the direct result of the person's click in the Alerts card in Settings:
  never at launch, after an update, or from the daemon, the CLI, the TUI, a
  test or a demo. Alerts are off by default. A refusal, or a permission
  removed later, is stated in Settings and changes nothing else; the app
  never asks again by itself.

  An alert tells that the vendor announced a limit reset, in the vendor's own
  sentence. It names the agent and the account's nickname or folder word, and
  never an email, an account id, a token, a path or an amount of money that the
  sentence itself doesn't name. The app never uses a reset, and a click on an
  alert only opens the provider's own usage page, or this app's panel (the last
  alert below). Alerts add no network
  destination, no file read of an agent's, no entitlement and no polling. The
  app writes one file of its own, `alerts.json`: which announcement was told to
  which account and when, as codes and without the sentence, and since when it
  is gone.

  Saved resets (same amendment, extended 2026-12-25, user-directed: "so I'll never
  miss it"): for an account whose saved resets the app asks for, an alert
  also says that a reset can be used and, 3 days, 1 day and 3 hours before its end,
  that it ends. It needs "Send alerts", macOS's permission and saved resets that
  weren't turned off, and no text may promise it with less. It names the kind, the count,
  the end, what the
  reset does or why it can't be used yet, and when the list was last checked, and
  nothing more about the account than above. Once the app has seen a reset it hands
  the reminders to macOS ahead of time: macOS itself keeps their text until they are
  due and shows them with the app closed. A reset that arrives while the app is
  closed is told, and gets its reminders, when the app is opened again.
  `alerts.json` then also holds, for each reset, what an alert says of it, a code
  for its owner, the count that was told, when, when it was first seen and the list
  last checked, and which reminders were handed over and shown. "Show saved resets" off,
  or deleting the account's data, deletes that account's part of the file, all but
  the code named below. The app takes waiting reminders back, while it runs, on a clear answer without the reset, another owner's list,
  either switch off, macOS's refusal, and hiding the agent or no longer metering the
  account. By nothing else: not knowing never does it.

  One alert more, once for each sign-in: that saved resets are on, that this has a
  risk, and that nothing is asked until the notice was seen. It isn't the notice
  and counts as nothing; a click on it opens the panel at that account. It needs
  "Send alerts" and macOS's permission too. `alerts.json` then holds the codes of
  the sign-ins it came for, and keeps them, so that it never comes twice.
- Saved resets, asked for as Claude Code (amendment 2026-12-25, user-directed:
  "let's go ahead with posing as Claude Code"): Anthropic lists an account's
  saved limit resets only to Claude Code. For this ONE request, `GET
  /api/oauth/usage?cedar_ember=1&skip_spend=1`, the app therefore sends Claude
  Code's `User-Agent`. Anthropic's usage policy doesn't allow misrepresenting
  the client, and the account could be limited or closed for it. This gives up,
  for this request, what section 2 asks for: "if this app ever trips something,
  I want it attributable to this app". Anthropic can't tell this request from
  Claude Code's own. The person decided this after reading that risk ("so I'll
  never miss it"). Asked under the app's own name, Anthropic answers without
  the list. A wider risk: this code is public, so Anthropic could also block
  the app's ordinary request, for everyone who uses it.

  The limits: off until a person turns it on for an account, with those words
  beside the switch, and off again for anybody else who signs in there (replaced
  the same day by the next amendment). Right
  after that account's ordinary request, one after the other, and only if that
  one went well: two requests in a row, at most once an hour for each account
  that is on. The ordinary request's 180 s floor stays as it is, and so does
  the ordinary rhythm, except while an account waits for its first answer: then
  the next ordinary request comes as soon as the floor, a running backoff and
  the hour allow. A refusal stops it for a day at the least, and so does an
  ordinary 429 within the hour after it; a refusal of this request never slows
  the limits. The version it names is the highest one that ran in a terminal
  here, in that account's folder, in the last 7 days, never a made-up one:
  without one, no request.
  Access token only, read fresh. The answer is decoded by a list of allowed
  fields: what is kept is the kind, the count, the dates and whether a reset can
  be used now, never the answer itself, and every id is dropped before it
  leaves the function that reads it. The app never uses a reset and has no code
  that could. Whatever isn't a clear list reads as "can't check", never as
  "none". Every other request keeps the app's own name, always. No new
  destination. `.swiftlint.yml` and `scripts/guard.sh` hold the name to
  `ClaudeSavedResets.swift`.
- Saved resets are asked for from the start (second amendment 2026-12-25,
  user-directed, replaces "off until a person turns it on" of the one above). The
  person decided it twice, after hearing the risk for other people's accounts and
  the other way, a card that asks once. For every Claude account the app meters,
  now or later, the request described above is on until somebody turns it off for
  that sign-in.

  In return, NO REQUEST UNDER CLAUDE CODE'S NAME LEAVES FOR A SIGN-IN BEFORE A
  PERSON WAS SHOWN THE NOTICE ABOUT IT, and none for 10 minutes after. Shown means:
  whole in the open panel for two seconds with somebody there, whole in the dashboard
  for two seconds with a key pressed after them, or printed by a command to a person's
  terminal. A file, a dot, an alert, a pipe or a terminal with a known agent's variables
  in it shows nobody anything. If that mark is missing or can't
  be read, nobody was shown. The one exception is a sign-in whose switch a person
  turned on by hand, with the risk beside it.

  An agent that types into a person's own terminal can't be told from that person. So
  the notice stays after it counts as shown, in the panel and in the dashboard (in a
  small window as one line), until its own OK or "off"; dismissing all notices leaves it.

  "Off" is kept for each sign-in and outlives updates. It wins over everything, up to
  the moment before the request is sent, and takes back one that is out. An account for which Anthropic gives no list
  is asked once a day. Everything else in the amendment above stays. The wider risk
  grows with this: many more of these requests will reach Anthropic, and it could
  block the app's ordinary request for everyone.
- Additional agent homes (amendment 2026-09-06, v0.96.0, user-directed —
  "meter my personal account beside the work one"): Claude Code keeps one
  config home per `CLAUDE_CONFIG_DIR`, and this Mac runs two at once. The
  app may therefore meter SEVERAL homes of the same provider side by side.
  Each home is a profile ("Account" in the UI) identified by the first 8
  hex of SHA-256 over its path — Claude Code's own rule, which is also how
  it names that home's Keychain item.

  Discovery is passive and uncredentialed. The app lists `~/.claude*`
  DIRECTORIES that look like homes (a `projects/` tree, a `history.jsonl`,
  or their own `.claude.json`) and reads from each exactly the one identity
  key the account-presence amendment already governs — enough to name the
  offer, and to keep a dismissed offer silent until that home is signed in
  as somebody else (the dismissal persists that accountUuid/organizationUuid
  pair, nothing else). For a home that is merely discovered, NOTHING
  credentialed is read: no `.credentials.json`, no Keychain probe, no
  request on its behalf. That begins only when the user enables the home in
  Settings.

  An ENABLED home is then read under exactly the rules `~/.claude` already
  has, home-scoped: its `projects/` transcripts and its `history.jsonl`
  strictly read-only under the Sessions-browser amendment, its
  `<home>/.claude.json` identity key under the account-presence amendment,
  and its `.credentials.json` else the Keychain item
  `Claude Code-credentials-<sha256(path)[0..<8]>` through the same
  promptless `/usr/bin/security` path — access token only, never cached,
  never logged, never in any error surface. The transcript-retention
  control (`cleanupPeriodDays` in that home's `settings.json`, read-modify-
  write preserving every other key) is per home now, and remains the ONLY
  write this app makes anywhere inside any agent tree.

  ZERO new network destinations. Each enabled home polls the usage endpoint
  on its own schedule with its own token, every poll through the same 180s
  floor and the same 429 backoff; the pricing feed, the status feed and the
  release feed stay one poll per provider, never one per home. Nothing
  about one home is attached to another's request, and no request says how
  many homes exist.

  A home the user has not enabled is never metered. An enabled home whose
  own tree has not changed in 30 days goes dormant — its engine stops, and
  nothing is polled or read for it until a write appears there again. Focus
  (which home the menu bar leads with) follows the volume of session files
  over the trailing fortnight, tie-broken by the newest write and
  overridable by a pin: a display choice over data already collected, never
  a reason to read more.

  Storage stays inside this app's own scope, one directory per home
  (`<bundle>/<provider>/<profile>/`, scope v3; the pricing cache and the
  notice ledger stay provider-level above them). One engine per home, but
  still exactly ONE process holding `engine.lock`, ONE control socket, ONE
  `live-state.json` — which carries every profile's section with the
  focused one projected onto its top level, and the same single-writer rule
  below governs all of them. Home paths appear in the digest and the UI
  tilde-abbreviated only; the full-path ban is untouched.
- Several harnesses at once (amendment 2026-09-20, v0.101.0, user-directed —
  "how I actually want multi harness support to look is like multi-account
  support looks at the moment […] they are presented alongside each other
  with an option to focus on a different one each time, and they are polled
  and tracked simultaneously"): the app may meter EVERY harness it finds on
  this Mac at the same time, rather than choosing one. There is no active
  provider; a harness the person is not interested in is HIDDEN, which stops
  it being displayed and nothing else.

  This adds ZERO network destinations. Each harness reads exactly what its
  own amendment above already grants it — Claude its OAuth endpoint and its
  homes, Codex and Gemini their local trees and no credentials at all — and
  metering them together grants nothing new to any of them. Presence is
  decided by `stat` on the watch directories a provider already declares:
  the app constructs a provider's local source to ask where it would read,
  and never runs it for a harness it does not meter.

  Fewer requests, not more: the LiteLLM feed is ONE mixed-vendor document
  that every harness slices differently, so its raw bytes are cached once at
  the bundle root and a day's refresh is one GET however many harnesses are
  metered (`PricingFeedCache`) — still the same single destination, still no
  credential and no account data attached. The release feed is polled by the
  host, once, as before.

  The privacy card lists EVERY metered harness's hosts and paths, one block
  per harness, not the focused one's alone — what the app reads is now the
  union, and the card that names it has to be too. A harness's own status
  feed stays its own (`UsageProvider.statusFeed`), so a local-only harness
  gains no host by sitting beside a networked one.

  Storage is unchanged: `<bundle>/<provider>/<profile>/` as before. Accounts
  are named on the wire by a flat key (the bare profile id for the bundled
  provider, provider-qualified otherwise) because several harnesses' standard
  accounts are all called `default`; that key never names a directory.
- Antigravity CLI provider (amendment 2026-11-21, user-directed — "Since
  Antigravity is a successor to Gemini CLI I think we can safely mark it
  deprecated and focus on Antigravity"; the status-line route chosen over
  every credentialed one; the plan-limits route superseded the same day,
  below). Zero network destinations, no credential.
  - Reads, strictly read-only: the file NAMES in
    `~/.gemini/antigravity-cli/conversations/` (a conversation database is
    NEVER opened — a WAL database opened without its `-shm` creates one, a
    write inside the agent home), and for each listed id the step log
    `brain/<id>/.system_generated/logs/transcript.jsonl`, decoding only
    timestamps, step types and sources, model ids and token counts. Message
    text, thinking, tool calls and their output are never materialized.
    `brain/` is never walked. The CLI's credential and state files
    (`oauth_creds.json`, `google_accounts.json`, `jetski_state.pbtxt`) and
    every file of the Antigravity app are never opened.
  - Plan limits by the vendor's own CLI (amendment 2026-11-21, second,
    user-directed — "There shouldn't even be a path that requires extra
    work from the user to start metering antigravity"; supersedes the
    status-line export, which is retired with its single-writer carve-out;
    measurements in `docs/plans/antigravity-zero-setup.md`). The engine
    host — usaged, or the app while it hosts; never a client, `usage-cli`,
    a test or a snapshot, whose hosts are given no runner (the one
    exception: an opt-in live test, `ANTIGRAVITY_LIVE_QUOTA=1`, run by hand
    to check the real CLI) — spawns the CLI's
    documented print mode, exactly
    `<agy> -p /quota --output-format json --log-file /dev/null`, with the
    environment `HOME USER LOGNAME TMPDIR`, `PATH=/usr/bin:/bin:/usr/sbin:/sbin`
    and the documented `AGY_CLI_DISABLE_AUTO_UPDATE=true`, cwd `/`, stdin
    `/dev/null`, no inherited descriptors, no QoS clamp (the default
    priority, like the agents — corrected 2026-11-22 from "utility QoS",
    which starved a 0.1 s-of-CPU run past its kill with every core busy;
    `docs/plans/antigravity-probe-under-load.md`), its own process group. `<agy>` is the first of `~/.local/bin/agy`,
    `/opt/homebrew/bin/agy`, `/usr/local/bin/agy` that resolves outside any
    `.app` bundle and whose `--version` ends on a version line (checked
    once per file identity; only a check that times out is retried, and it
    counts against the floor like any attempt; `--version` writes
    nothing). Nothing else of the CLI is ever run: no agent turn, no other
    subcommand — and should a run ever READ as an agent turn (turns,
    tokens or a conversation reported) or carry no command result, that
    binary is never asked again until the file changes.
    - How often: at most once per 10 minutes (persisted from the last
      ATTEMPT before its first spawn — and again right before the limits
      run, so two `/quota` runs are never closer even after a slow version
      check — and re-read before every decision, so a restart, a handover
      or a manual refresh can't beat it), only when a
      conversation was written since the last reading began (the first
      reading: within the last 7 days), one at a time, killed with its
      process group at 120 s — the version check too (and whatever it
      leaves in that group killed when it exits), backing off to 2 hours
      after failures — a manual refresh skips the backoff, never the
      floor. A TIMEOUT is not such a failure: it is shown and counts as the
      attempt, but neither adds to nor clears the backoff — after timeouts
      alone the next attempt waits only the floor; a real failure's backoff
      still stands. (Corrected 2026-11-22, measured: the kill was 30 s, and
      10 s for the version check, and every timeout backed off like a
      refusal; the limits had not arrived when this was reported — most
      likely under the pre-#42 Background host, whose priority 4 every child
      inherits — and with every core busy today's host also crossed the
      10 s kill. The floor is unchanged.) A Mac that doesn't use
      Antigravity runs nothing.
    - What the VENDOR'S process writes inside its own home, measured (the
      superset of every run): mtime stamps on `cache/onboarding.json`,
      `conversation_summaries.db` and `crashes/` (and so on the folders
      holding them); with another session of the CLI open, SQLite's own
      companions of that database, `conversation_summaries.db-wal` and
      `-shm`, which stay while that session holds it (measured 2026-11-22);
      and — were the CLI to
      ignore its documented log path and update switch — a log in `log/`,
      the `cli.log` link, an `implicit/*.pb`, and the update check's
      `last_check.timestamp` / `updater/` (possibly an update). It may
      refresh its own sign-in and write it back where it keeps it (its
      Keychain item, which it reads through `/usr/bin/security`, or its own
      file fallback). This is the second write inside an agent home this
      section allows, and it is BY PROXY: the app itself writes nothing
      there.
    - What goes over the network, and who sends it: the vendor's process,
      to Google's Cloud Code backend (`daily-cloudcode-pa.googleapis.com`,
      measured: ten TLS connections to Google addresses on 443), under its
      own sign-in — the same requests any start of the CLI makes, and no
      quota spent. That is not a destination of this app: the provider's
      `networkDestinations` stays empty, it stays a local provider, and the
      privacy card renders the run on its own lines
      (`UsageProvider.quotaCommand`).
    - What the app keeps: each bucket's id, remaining fraction and absolute
      reset, in `<bundle>/antigravity/default/quota-probe.json` (mode 0600,
      written by the `engine.lock` holder like every other file there),
      beside each candidate's path, size, date and verdict, the last
      attempt's time and failure counters; the reading also lands in the
      engine's usage cache like any provider's response.
      The payload's text, names and descriptions are dropped before anything
      touches the disk; stdout and stderr are never logged. The app never
      reads a token, a cookie, an OAuth file or the Keychain for it, never
      calls Google, and never touches the language server.
    - Meters: every pool the reading reports — the Gemini session and
      weekly, the Claude + GPT pool, and Gemini 4 Argon's separate weekly.
  - Focus (vendor-neutral): a harness whose accounts have all read their
    usage and hold no limit is not ranked for focus unless pinned; when
    every eligible harness is like that, the ranking runs over all of them.
- Gemini CLI deprecated (amendment 2026-11-21, same direction): its plan
  sign-in stopped working in mid-2026. It stays metered under its own
  amendment above, for API-key use, and its provider declares a
  deprecation note that Settings and `usage-cli harnesses` show beside it.
- The token is never logged, persisted, or included in an error surface.
- No sandbox entitlement, and no request for entitlements we don't need.
- Don't install or register anything (login items, launch agents) without asking me
  first in the session. Amendment 2026-08-16 (user-directed): the
  `io.github.avihut.usaged` launch agent below is the one standing exception —
  the UI entry points install it automatically when absent, under the
  sticky opt-out described there.
- Engine host + consumer interfaces (amendment 2026-08-16, v0.66.0;
  design in docs/DAEMON.md):
  - The app family may materialize exactly ONE engine-state artifact above
    the per-provider scopes: `live-state.json` at the scoped Application
    Support root (render-ready meters, forecasts, captions, activity
    rollups, resolved colors). Local-only; never transported; no
    credentials, full filesystem paths, or prompt text. Still exactly one
    file with several profiles metered (v0.96.0): each carries its own
    section under the same terms, the focused one is projected onto the
    top level so every existing consumer keeps reading it unchanged, and a
    home's path appears only tilde-abbreviated.
    Re-amendment 2026-08-17 (user-directed, v0.80.0; supersedes the
    original clause's blanket ban on "session titles"): the digest may
    also carry a SESSIONS section — per session, its title, start,
    duration, cost, token tally, prompt and call counts, model ids, and
    a project label with git branch — so a TUI-class client can render
    the sessions shortlist the app already shows. Scope of the relaxation,
    exhaustively:
    - Titles are the ones the session index already materializes under the
      Sessions-browser amendment above: Claude Code's own `aiTitle`, or,
      absent one, the ≤120-character first-prompt preview already scrubbed
      of ANSI and data blobs. NOTHING new is derived from transcripts for
      this, and full message text remains unpersisted anywhere.
    - The project label is a DIRECTORY BASENAME only. The full-path ban
      above is untouched and governs here: no parent path, no home
      directory, no absolute path in any field.
    - Everything else in this section still binds: local-only, never
      transported, mode/scoping unchanged. The moment any transport is
      proposed for this artifact (CloudKit or otherwise) this relaxation
      does NOT travel with it — a transported digest needs its own
      sign-off under SYNC.md, and titles are exactly the field that
      review must re-examine first.
  - One unix-domain control socket (`control.sock`, mode 0600, same root)
    accepting only the enumerated `ControlCommand` verbs; every mutating
    command passes the same TriggerGate/backoff discipline as in-app
    actions. One socket for the whole host, however many profiles it
    meters: the verbs that name one (`focusProfile`, `refreshProfile`,
    `setProfileEnabled`, `profilesChanged`) carry its id, and the rest
    address the focused profile or fan out to all of them. Plus two tiny host-arbitration artifacts beside it:
    `engine.lock` (flock) and `daemon.alive` (liveness marker).
  - Exactly one launch agent, `io.github.avihut.usaged`, running the same engine
    code under every rule in this section (read-only trees, the two
    network destinations, Keychain conduct, the 180s floor).
    Re-amendment 2026-08-16 (user-directed, v0.70.0; supersedes
    "installed only by the user typing install"): installation is
    automatic — the menu bar app converges the agent at every launch
    (install when absent, repoint when the app moved, restart a
    stale-version daemon — since 2026-11-21 a stale BUILD, and the TUI's
    `ensure` never acts on a host that holds the lease; docs/DAEMON.md
    "Under load"), and the TUI spawns `usaged ensure` when it finds no
    engine publishing. The user's control is the sticky opt-out
    `daemonAutoInstall`: `usage-cli daemon uninstall` and the Settings
    toggle both remove the agent AND set it false, which every
    auto-install path honors; `daemon install` or toggling back on
    re-arms it. Uninstall always removes the agent completely.
    Amendment 2026-12-24 (user-directed: the command line tools ship as a
    Homebrew package): the agent may run the package's engine instead of
    the app's, still under the one label and every rule here, and it is
    set up the same way — by `agent-usage daemon install`, or by the
    dashboard finding no engine, under the same opt-out. A consequence of
    packaging it, proposed with it rather than asked for: that engine
    restarts when another build is installed, and takes its own launch
    agent away when the package is gone (docs/DAEMON.md, "The command line
    package").
  - Single-writer rule: whichever process holds `engine.lock` is the only
    writer of usage caches, history, ledgers, and the digest. Every other
    process — usage-cli, the TUI, the app in client mode — reads only
    (transcript scans by non-holders never persist their parse caches).
    Unchanged by v0.96.0's several homes: N profiles, ONE lease, ONE
    writer — the lease covers every profile's scoped directory, so a
    non-holder reading one home's history persists nothing for any of them.
- App must produce *some* readable state in every failure mode. An empty or crashed
  menu bar item is a bug.

---

## 11. Testing

Fixtures for: nominal, all-meters-high, `severity` non-normal, missing `spend`, unknown
`kind`, malformed JSON, empty `limits`.

Unit test `MeterBuilder` and `UsageClient` error mapping against those.

**Then exercise the real credential path end-to-end before calling it done.** Fixtures
prove the renderer works; they prove nothing about whether the app can actually read the
token, which is the part most likely to be broken and the part that matters. A build
that passes only against mocks has tested the easy half.

---

## 12. Milestones

Stop and show me at each:

1. CLI target that reads the token and prints the raw JSON. (Proves the hard part.)
2. Typed models + `MeterBuilder`, unit tested against fixtures.
3. Menu bar item rendering from a fixture, no network.
4. Wire live client + cache + error states.
5. Panel UI.
6. Timer, wake handling, launch-at-login toggle.
7. Stable signing verified across rebuilds; "Always Allow" clicked once and it stays.

## 13. Done when

- [ ] Numbers match Settings → Usage in the Claude app.
- [ ] Survives sleep/wake with fresh numbers within a minute.
- [ ] Survives token expiry and recovers once Claude Code refreshes, no restart.
- [ ] Rebuild does not re-trigger the Keychain prompt.
- [ ] Killing network shows greyed cached numbers, not a blank or crashed item.
- [ ] `docs/PRIVACY.md` documents the undocumented-endpoint risk and the policy reasoning in §2
      (the README carries the summary and the link).
