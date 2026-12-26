# agent-usage (usage-cli)

`agent-usage` is the command; `usage-cli`, its name through 0.103.0, is the
same binary under its old name, and the one these notes use. Everything
below works under both, and each prints the name it was called by.

With nothing after it, in a terminal, it opens the dashboard (`agent-usage tui
…` passes arguments on to `usage-tui`); anywhere else it prints the usage text
and exits 19. The debug fetch that the bare command was through 0.103.0 is
`usage-cli fetch` (`mise run cli`): the only mode that reads a credential or
makes a request, so it never runs by accident.

The scriptable face. Everything here is answered from the digest or, for
the deep verbs, from artifacts on disk — never from the network, never
from a credential.

**Read this before** adding a noun, a field or a flag.

Exit codes are API: 0 ok (an absent VALUE is still 0), 11 non-claude
provider, 13 no digest, 14 a program that should be installed beside this one
isn't (the dashboard, or the engine for `daemon install`), 19 bad query, 20 selector matched nothing, 21
stale under `--max-age` or `--max-data-age`, 22 `health --check` while an
incident is open, 23 `notices --check` while anything is pending, and
`headroom`'s answers: 24 at or over the cap, 25 a forecast fails
`--forecast`, 26 nothing to judge, and 27 another transcript scan of the
same account is already running, or the engine took a `session` question
and was too busy to answer in time (nothing was scanned either way), and
28 the selected account's first transcript scan hasn't finished — every
reading of its activity (`activity`, `cost`, `models`, `model`, `sessions`
and `session` without `--all`, `account`'s token fields, `get activity.*`)
answers nothing rather than zero. 29: `resets on` or `resets off` couldn't be saved.
`--all-agents` keeps its own rules
(a `partial` note, exit 20 while no member is counted); on a one-account
Mac its view IS that account's, so 28 applies there too.

## The query surface (v0.81.0)

- CLI QUERY SURFACE (2026-08-17 v0.81.0): `usage-cli <noun> [selector]
  [field] [flags]` — Digests/DigestQuery{,Format,Nouns}.swift (UsageCore,
  pure; the CLI target does file IO + exit only). 13 digest-backed nouns
  (status limits limit budget spend activity cost models model sessions
  session prompt get) answered from live-state.json ONLY; three registers
  (human / --raw bare+TSV / --json via LiveState.encoder()); absent ≠
  zero ON STDOUT ('—' / empty / null, never $0); exit codes are API:
  0 ok (an absent VALUE is still 0), 13 no digest, 19 bad query,
  20 selector matched nothing, 21 stale under --max-age. Range math runs
  in the digest's OWN activity.timeZone — pinned by a Pacific/Kiritimati
  (UTC+14) fixture so a Calendar.current regression fails on ANY host.
  `get` walks the RAW JSON bytes, never the typed structs, so a field
  added to the digest tomorrow resolves today; meters[<sel>] shares
  limit's selector. Singular no-field summaries honor the registers like
  the plurals (entity object / its one list row; non-entity --raw guides
  to a field, exit 19). ROUTING: CLI modes are argv[1] ONLY — a flag
  VALUE spelled "state" must never hijack — and everything else past
  argv[0] goes to DigestQuery, so an unknown noun exits 19 and NEVER
  falls through to the credentialed fetch (which answers only to its own
  name, `fetch`, since 2026-12-24). That routing gate lives in the
  executable target where no unit test reaches — re-verify live after
  touching main(). Numbers: every
  float on stdout routes through JSONEncoder — NSNumber.stringValue and
  JSONSerialization are NOT shortest-round-trip on Darwin (0.069 →
  "0.06900000000000001").

## M2 deep verbs (v0.83.0)

- USAGE-CLI M2 DEEP VERBS (2026-08-17, v0.83.0): four nouns that read
  PAST the digest — `windows <meter> [hit-rate]` (window-ledger.json,
  newest-first; hit-rate = reachedLimit share, absent over zero windows),
  `history <meter>` (history.json label-keyed samples; TSV t⇥percent in
  BOTH text registers), `prices`/`price <model> [field]` (pricing cache;
  $/MTok = rate×1e6; answers with NO digest via the bundled floor) — plus
  scan-backed `sessions --all` (the SAME shortlist columns, `end` among
  them since 0.84.0; human leads with it) and `session …` deep fields
  (kind/tool-calls/subagents/compactions/agent-version/models — `end`
  left this group in 0.84.0), reachable via a shortlist miss OR
  `session <id> --all`, the escape hatch that scans past a shortlist HIT
  (without it the ≤8 most-recent sessions could never answer a deep
  field); a deep name on a shortlist hit is exit 19 "isn't in the
  shortlist", worded APART from "has no field" on purpose. Dispatcher: DeepQuery.run
  (Digests/DeepQuery.swift); sessions/session route via
  DeepQuerySessionsCLI with the scan injected as a closure
  (buildIndex = persistCache:false, §10). Exit 11 = non-claude provider,
  ahead of every verb body. GRAMMAR: one shared parser with PER-NOUN
  APPLICABILITY — `DigestQuery.rejectInapplicableFlags` returns an M2
  flag on a non-owner noun to exit 19 "unknown flag" exactly as pre-M2
  (the M1 suite does NOT pin this itself; DeepQueryFlagsTests does — keep
  it in mind when touching the shared flag sets). `--last` is
  integer-count-or-duration (disjoint grammars, `DeepQuery.parseLast`) on
  windows/history alike; `--since` is duration-or-yyyy-MM-dd
  (`resolveSinceCutoff`, digest-calendar midnight) on
  windows/history/sessions alike; `--background`/`--no-background`
  REQUIRE `--all` (the shortlist doesn't know kind — refuse, never hand
  back excluded rows). Deep verbs tolerate a nil digest (meter selectors
  degrade to exact ledger/sample matching; worst/next need a digest).
  windows human = the SAME five columns as raw (end start last peak hit;
  a real `false` reads "miss" — the em-dash stays ABSENT-only). Built by
  a 14-agent sonnet+opus workflow (wf_a6974ae9-76f); its verify barrier's
  10 findings were closed by hand before release.

## Consumer ergonomics (v0.84.0)

- CLI CONSUMER ERGONOMICS (2026-08-17, v0.84.0): six fixes from an
  outside consumer's review of the shipped query surface — read it as
  the standing contract for anything new here.
  (1) SessionCard.end SHIPS IN THE DIGEST (`Date?`, appended last in
  `sessionColumns`): the shortlist already sorted by it and then threw it
  away, so every liveness check either scanned transcripts per sample or
  invented a proxy. Optional ONLY for backward tolerance — a
  non-optional makes a 0.83-written live-state.json fail to decode
  WHOLESALE, blanking every noun until usaged republishes. Same rule for
  `LiveState.sessionsCap`, stamped by the WRITER like `schemaVersion`:
  `status sessions-cap` reports what truncated THAT list, and stays
  absent for an older digest — never this build's own constant.
  (2) `--no-scan` forbids the shortlist-miss escalation (a ~10ms read
  silently becoming a ~140ms transcript walk); it contradicts `--all`
  (19), and with no digest at all is 13, not 20. `session <id> source`
  says which path answered (digest|scan).
  (3) `--fields a,b,c` on `DigestQuery.multiFieldNouns` (status limit
  budget spend credit activity model session + M2's price) — one TSV row in the
  text registers, `--header` names the columns, `--json` an object in the
  REQUESTED order (the one deliberate departure from sortedKeys). A
  positional field AND `--fields` is 19; a failing cell fails the whole
  row (never a partial one). Registered per-noun in `flagOwners`, so
  `sessions --fields` is still "unknown flag" — and `windows` is
  catalogued but EXCLUDED (one field has nothing to combine with, and an
  accepted-but-inert flag is the defect class M2's verify barrier caught
  twice).
  (4) `--relative` on a SECONDS field prints `UsageFormatting.duration`,
  mirroring the pre-phrased-caption rule for dates (`--json` unaffected,
  negatives keep their sign); the `session` human summary line carries
  its active duration. Money and tokens were already pre-formatted;
  durations were the inconsistency.
  (5) `DigestQueryFormat.sanitizeCell` at the tsv()/table() JOIN: a cell
  can never contain the separator. Titles were safe only by luck
  (`SessionMeta.scrub` collapses \s+); project/branch never pass through
  it and a macOS directory name may legally hold a tab.
  (6) Field errors ENUMERATE, M2 verbs included (price, windows):
  `DigestQuery.fieldCatalog` (name → scalar|table, in
  Digests/DigestQueryFields.swift) backs both the "— fields: …" list and
  `--fields` validation, so a table-shaped name is refused BY NAME rather
  than by sniffing output. The catalog can drift from the switches, so
  every noun's names are WALKED: DigestQueryFieldsTests for the digest
  nouns (and it asserts the catalog has no key without a walk), price's
  in DeepQueryPricesTests, windows' in DeepQueryWindowsTests — the two
  M2 verbs need injected fixtures the digest suite has no seam for.
  Sessions nouns now live in Digests/DigestQuerySessions.swift
  (DigestQueryNouns.swift had passed the ~600-line split rule).

## transcript (v0.95.0)

- USAGE-CLI TRANSCRIPT (2026-09-06, v0.95.0): `usage-cli transcript <path>
  [field] [--fields …] [--raw|--json] [--unix] [--relative]` prices ONE
  Claude Code transcript named by path — the main file plus the
  `<id>/subagents/**` parts beside it — fresh through
  `TranscriptScanner.sessionSummary(at:)` (sessionDetail's first half,
  factored into `parseSession(at:id:collectRows:)` so the ownership rule
  stays one code path) and `DeepQuerySessions.entry(_:pricing:)` (the pass
  `index` runs per scanned session). WHY: the daemon indexes exactly one
  `projects` tree (~/.claude), so a session Claude Code writes under
  another config dir (any `CLAUDE_CONFIG_DIR` other than the default)
  has no shortlist row and no scan to fall back to — `session <id>` misses
  it forever, and `usage-cli account` names the OTHER account. This verb is
  the door that prices such a session with the app's own parser and rates;
  a Claude Code status line script is the intended caller — for any
  transcript outside ~/.claude/projects, backgrounded and cached. Field vocabulary =
  `session`'s in full (every deep field is live — never "add --all";
  `source` reads "transcript"); `--all`/`--no-scan`/`--background` are
  unknown flags here (19); a path that is no transcript, or holds no call
  and no prompt, is a no-match (20); a non-claude provider is 11 ahead of
  the body. Routed by `DeepQuerySessionsCLI.nouns`
  (sessions/session/transcript) — NOT in `DigestQuery.nouns`, a digest
  can't answer it; the catalog entry shares `session`'s (`sessionFields`),
  walked by DeepQueryTranscriptTests (`coveredElsewhere`). §10: a read of
  the one local file named on the command line and its subagent siblings;
  nothing cached, nothing sent. NOT done here: making the daemon index
  other config dirs — the account timeline (v0.89.0) is time-based, and
  two dirs active at once would need root-based attribution first.

## export-statusline (2026-11-21, removed the same day)

- `usage-cli export-statusline` existed only in unreleased builds: an
  agent's status-line command that kept Antigravity's limits. It is gone
  with the spec §10 amendment that replaced it (2026-11-21, second):
  Antigravity's limits now come from the engine host asking the CLI itself
  (`docs/HARNESSES.md`, the quota probe), with nothing to set up. No
  usage-cli verb ever runs an agent's tool.

## headroom and the data-age guard

- HEADROOM (2026-10-03, issue #8): `usage-cli headroom [<meter>] --cap
  <percent> [--forecast yellow|red] [--max-data-age <dur>] [--provider
  <id>] [--account <sel>] [--raw|--json] [--fields …]` answers the one
  question a caller deciding whether it may spend on a harness needs: is
  there room under a cap THE CALLER chose, and can the number be trusted?
  The motivating caller is an agent-to-agent delegation layer that runs it
  from `/` with only PATH and HOME set, so it answers from the digest
  alone, like every noun here — and nothing stores a cap or names a
  vendor. Query logic: Digests/DigestQueryHeadroom.swift (core, pure).
  THE EXIT CODE IS THE ANSWER, in every register: 0 room · 24 at or over
  the cap · 25 under it, but a forecast fails `--forecast` · 26 nothing
  to judge · 21 older than `--max-data-age`/`--max-age` allows — and every
  register prints the answer for EVERY verdict (`--json` one object, every
  key present, null when absent), so a refused caller can log why. ORDER:
  bad query (19: `--cap` missing or not a whole number 0–100, `--forecast`
  not yellow|red, a bad duration, two positionals, an empty `--provider`)
  → account selection (the shared selector's 19/20) → the freshness guards
  (21, before any number is judged — a stale verdict judges no meter, so
  its `percent` is null) → nothing to judge (26) → the selector (`limit`'s
  grammar: 20 no match, 19 ambiguous) → the meters.
  FAIL CLOSED, case by case. (1) With no selector EVERY meter is judged and
  the worst verdict wins — over the cap, then a failing forecast, then an
  unreported percent, then room — and inside one verdict the least
  headroom (a tie on percent → the riskier forecast → digest order). An
  unreported percent is 26, never room; a known refusal outranks it. (2)
  `--forecast` refuses on ANY judged meter, not only the one nearest the
  cap: a weekly limit on course to run out binds while the session sits
  nearer it, and the run reports the meter that failed (the issue named
  the binding meter's forecast; refusing on any is the fail-closed
  reading). A meter with NO forecast passes the gate — it projects
  nothing, right after a reset there are too few samples to fit a rate,
  refusing then would block the freshest window, and the cap still binds
  — while a verdict outside green|yellow|red fails it. (3) A rolled window
  (`resetsAt < now`) judges as 0% with no reset and no forecast: the
  engine's own aging rule ([HARNESSES.md](HARNESSES.md) → Codex), applied
  at the moment of asking, so a spent window's red forecast never refuses
  the fresh one. (4) `--provider` for a harness nobody meters here is 26.
  The shared selector lets such an id fall through to the focus so that a
  verb's own gate speaks for it; this is headroom's, and the focused
  harness's numbers NEVER stand in. The harness compared is the one the
  view's engine MEASURED (`engine.providerID`), which a pre-profile writer
  states where the selector can only assume.
  Fields, through `--fields` only (the one positional is the meter
  selector, so the catalog walk lives in DigestQueryHeadroomTests, not
  DigestQueryFieldsTests): verdict (ok · over-cap · forecast · stale ·
  no-data), cap, percent, headroom (cap − percent, negative when over),
  label, tag, resets-at, resets-in, forecast.verdict, forecast.projected,
  forecast.exhausts-at, fetched-at, data-age, plan, plan-type, provider,
  account. `--raw` is one TSV row (`headroomColumns`; `--header` names
  it). A `--fields` row carries the verdict's code too — `multiFieldOutput`
  stamps 0, and headroom re-stamps it.
- DATA-AGE GUARD (2026-10-03, issue #8): `--max-age` judges
  `engine.generatedAt`, when the engine last PUBLISHED. A local provider's
  meters come from the newest snapshot in its files, so its digest is
  republished every few minutes around numbers that can be days old, and
  `--max-age` passed on exactly what it exists to refuse (observed: a Codex
  `fetchedAt` 14.5 h behind `generatedAt`, `stale: false`, exit 0).
  `--max-data-age <dur>` judges `now − engine.fetchedAt` of the SELECTED
  view: exit 21 with silent stdout (headroom's object excepted), the same
  duration grammar. An absent `fetchedAt` fails it (absent ≠ fresh); so
  does one more than `clockTolerance` (60 s) AHEAD of now — both stamps
  come off this Mac's clock, so that gap is the clock having been set back,
  and an age read across it would pass any guard. Both durations parse
  before either is judged; `--max-age` itself is unchanged and still judged
  first. Registered per noun (`dataAgeNouns`: status limits limit headroom
  spend credit prompt get — the nouns whose answer IS the measurement); anywhere
  else it is an unknown flag (19), never accepted and inert.

- `credit [left|limit|used|ends|currency]` (2026-12-24): the account's
  promotional credit, "$75.00 of $100 left · ends Jan 9"; `ends --relative`
  prints the writer's phrase. None, or one that is over, prints nothing
  (`null` under `--json`) and exits 0. Its own noun because `spend` answers
  for PAID credits, and a script reading `spend left` must not start getting
  another kind of money. Takes `--account`, `--fields` and `--max-data-age`,
  and wears the "as of" and "stale" suffixes, as `spend` does.
- `resets [count]` (2026-12-25): the limit resets the account has saved, one kind a
  line: "2 saved Fable resets · until Feb 14, 10:30". On from the start, but nothing is
  asked before the notice was shown; until then the line is "saved resets not asked yet: read the notice first".
  This command never asks by itself, it prints what the engine found. "None" and "don't
  know" are different answers. A
  clear none prints "no saved resets" and `count` prints 0. When the list can't be
  checked the line says since when and why, with what was last known on the next,
  and `count` and `--raw` print nothing (`null` under `--json`). Before the first
  answer they do the same, and the line is "saved resets: checking…", "saved resets:
  next check 20:55" or "saved resets: not checked yet". Turned off, or with nobody
  signed in, all of it prints nothing. `count` leaves out what can't be used yet or for now. `--json`
  is the digest's whole `engine.savedResets`, `--raw` is kind, count, end and
  availability as TSV (`--header`, `--unix`). Takes `--account`. Always exit 0.
- `resets off [--account <name|id>]` and `resets on [--account <name|id>]` (2026-12-25).
  `off` without a name is every account, and it names them; it covers an earlier sign-in
  of the same folder that is still on, needs neither a person nor the engine, and works
  before anything was asked. `on` is for one account (19 with several and no name), prints
  the risk and asks `Turn it on? [y/N]`; without a person at a terminal it refuses (19).
  0 done, also if it was so already or the answer was no · 20 no such account · 26 nobody is signed in · 29 it
  couldn't be saved. The setting is written by the command itself, the engine is only told.
  With the app closed, `off` can't take back the reminders macOS already has: they come
  until the app is opened.
- THE NOTICE ABOUT SAVED RESETS GOES TO STDERR, AND ONLY WHEN A PERSON READS IT
  (`CommandAudience`): below the answer to a query that ended with 0, until the engine has
  taken note of it, which is once. With stdin, stdout and stderr all
  a terminal and in its foreground, not in an agent's shell, and not while no engine runs
  that could take note. For every agent that isn't hidden, whichever is in focus. Never with `--json`,
  `--raw`, `--check` or another flag that makes it output for a program, and never from
  `prompt`, `transcript`, `headroom` or `get`. Stdout stays the same byte for byte.
- `promotions` (2026-12-24): the vendor's offers running for the account, one a
  line: "Up to 2x usage · ends Jan 4, 13:00". None prints nothing and exits 0.
  A list like `limits`, so no fields: `--json` is an array (`[]` for none),
  `--raw` is label, start and end as TSV (`--header`, `--unix`). An offer known
  only by the vendor's sentence prints that sentence's headline without an end,
  and its label is empty. The whole sentence is only in `--json`, here and under
  `notices`: `words.headline`, `words.text` (absent when the headline is all of
  it) and `words.source`, whose words they are (2026-12-25). Takes
  `--account`. A pending promotion notice counts for `notices --check` (23)
  like any other; `notices indicator` stays false for it,
  unless its sentence speaks of a reset ("Claude announced a reset",
  2026-12-25).
- PAYMENT DUE (2026-12-03): `error.code` may read `paymentLapsed` (the
  account's plan was refused; HARNESSES.md "Account standing"). The
  zero-argument credentialed fetch exits 11 for it, beside 4 for a
  lapsed sign-in. Query nouns print the writer's text; no exit code of
  theirs changed.
- A WAIT IS NOT AN ERROR (2026-11-22): `status`'s human line labels the
  engine's error `ERROR: <text>`, except one that is only a wait
  (`UsageError.isRetrying` — today `agentTimedOut`, an agent's own tool
  slow on a busy Mac, retried on its own), which reads `RETRYING: <text>`.
  The `error`, `error.code` and `error.hint` fields and every exit code
  are unchanged.
- OLD READINGS (2026-11-22, `ReadingAge`): while the selected section's
  reading is old the writer publishes `engine.asOf`/`asOfCaption`, and the
  CLI prints the writer's words, never re-deriving them: `status` and
  `limit <sel>` lines end " · as of Wed 20:13" (before any " · stale"),
  each `limits` row's caption carries it, `prompt` appends it dimmed (like
  " stale") and its `--json` gains `asOf`, `accounts`' human `updated`
  column reads it in place of "N ago". Fields: `status as-of`, `limit <sel>
  as-of` (a date; empty/null while current; `--relative` prints the
  caption). `spend` carries it too — the spend line rides the limits fetch
  (`snapshot.spendLine`). Cost and activity lines never do: that data is
  the transcript scan. NO EXIT CODE CHANGES MEANING: `stale`, `status
  --check`, `--max-age` and `--max-data-age` all keep theirs. HEADROOM
  STAYS FAIL-CLOSED (review, 2026-11-22): an old reading carries no
  forecast, and a meter with no forecast passes the `--forecast` gate — so
  `headroom --forecast` over an OLD reading answers `stale` (21, reason
  "the reading is as of …, too old to forecast from") instead of judging
  meters; the call that used to refuse (25) on the old reading's red
  forecast still refuses. Without `--forecast` only the cap is judged, as
  ever — pass `--max-data-age` when the numbers themselves must be fresh.

## session lookups ask the engine (issue #24)

- SESSION LOOKUPS ASK THE ENGINE (2026-10-23, issue #24; SUPERSEDES the
  v0.83.0 "shortlist miss falls through to the scan" rule and narrows
  v0.84.0's `--no-scan`). WHY: one Claude Code status line per open
  session, each asking `session <id>` every 10 s, and the shortlist holds
  eight. Every session past the eighth missed on every tick and escalated
  to a whole-corpus scan, inline and unlocked: 18 scans in flight, load
  ~221 on 12 cores (2026-10-23), after 25–30 of them at load 360–520 on
  10-03. A session open but idle never returns to the shortlist (its last
  record never moves, while Claude Code still rewrites its file in place,
  untimestamped), so for it a miss was permanent, and each scan re-parsed
  every transcript changed since the host's last cache write — N callers ×
  N live files.
  ORDER for `session <selector>` (`DigestQuery.runSession`): (1) the
  shortlist, unless `--all`; (2) the ENGINE, over the control socket
  (`ControlCommand.session(profile:id:)`, the selected account's
  `ProfileKey` + the id prefix): its index is every session its last scan
  holds, priced and carded exactly as the shortlist is, deep fields
  included — so `--no-scan` allows it (asking parses nothing) and `--all`
  is answered by it. Its answer is FINAL: a session it doesn't hold is
  exit 20 "…or the engine's index", never a scan. `source` reads
  `engine`. (3) Only when no engine answered: `--no-scan` stops (20, or 13
  with no digest); a miss against ANY digest is exit 20 "no engine
  answered — add --all to scan the transcripts"; the whole-corpus scan
  runs only for `--all`, or with no digest at all (the v0.83.0 no-daemon
  door, kept). Silence is a nil answer, never "no such session": no
  listener, a host too old for the verb ("unreadable command"), an account
  with no running engine (refused, NEVER answered by the focused one), an
  engine whose first scan hasn't landed. The client gives up after 1 s.
  `--digest <file>` asks no engine (no engine wrote that file).
  ONE SCAN PER ACCOUNT: every out-of-process corpus scan (`sessions --all`,
  the fallback above) takes `TranscriptScanLock`, a non-blocking `flock`
  on the account's EXISTING storage folder (no new file — §10 enumerates
  the arbitration artifacts). A second scan gives up at once with exit 27
  rather than queueing: a waiting lock grows without bound once callers
  arrive faster than scans finish. Sharing one scan's result would need
  the CLI to write, which the single-writer rule forbids.
  Prices: a miss the engine answers costs what a shortlist hit costs
  (~0.2 B instructions, the digest decode); the scan it replaces was 11.2 B
  for a 3 MB idle session the same morning, ~3.3 B fixed plus every live
  file re-parsed. Tests: `DeepQuerySessionsTests` ("session asks the
  engine", `SessionAnswer.lookup`), the routing tests whose scan closure
  fails if a miss calls it, `MeteringHostTests` (an id past the eight
  answers; another account's engine never answers),
  `ControlCommandWireTests` (verb shape, payload, 32 concurrent connects),
  `TranscriptScanLockTests`.
  A BUSY ENGINE IS NOT A MISS (2026-11-21): when the socket took the
  question but no answer came back inside the 1 s (`ControlExchange.
  noAnswer` — a host alive and starved under load, docs/DAEMON.md "Under
  load"), or the engine is still on its first scan (`indexing: true`), the
  lookup exits 27 "the engine is busy … nothing scanned; try again" — even
  with `--all`. Before, late read as silence and `--all`
  fell back to the whole-corpus scan: once per status line per tick, the
  very load that made the host late. Only `notListening` (no host) and a
  host's own "nothing for that account" count as silence now.
  CALLER RULE (the recipes, #15): a status line asks `session <id>
  --no-scan` and treats a miss as "no number yet". `--all` on a timer is
  no longer a storm (the engine answers it; with no engine, one scan per
  account runs and the rest exit 27), but it buys nothing a status line
  needs.

## --all-agents (2026-11-21)

- `usage-cli activity|cost|models|model … --all-agents` answers for every
  account "all" counts (`ConsumptionMembership`: enrolled, enabled,
  awake, harness shown — the panel's rule) from the digest's `allAgents`
  section, projected onto the top level (`LiveState.viewingAllAgents`),
  so each noun runs its own code (`Digests/DigestQueryAllAgents.swift`).
  Registered in `flagOwners` for those four nouns only — on any other it
  is exit 19 "unknown flag". With `--account` or `--provider` it is 19
  (it counts every account and can't also name one); the provider's home
  variable selects nothing under it. `--max-age` still judges the file.
- NO SECTION: the membership rule over the digest's own
  `profiles`/`harnesses` decides why. One account — its own section
  answers, being the whole total; none (every account disabled, asleep or
  hidden) — exit 20; two or more — the writer predates the section:
  exit 20.
- NO TOTAL YET (a section whose members are all still scanning, so it
  carries no `models`/`activity`): exit 20, empty stdout, the note names
  who is being scanned — never a total of zero.
- Rows that span agents carry `agent`: a JSON key, the LAST `--raw`
  column (a script reading the first four by position is unaffected), the
  first human column (the harness's short name). An id two agents share
  (`unknown`) is ambiguous (19) and `agent:id` names one; `model … agent`
  is a field (null on a per-account row, which names no agent).
  `aggregateModels` keys by agent + id, ties ordered agent then id as the
  section's own rows are (a per-account row: id alone, as before).
- PARTIAL (a member still scanning, at least one counted): raw and JSON
  stdout never change; a stderr note in every register names who is left
  out, and a human summary line ends "· partial" — `cost`'s amount
  included, as "· stale" already rides it; never a field value or a
  table. Exit 0.
- HOURS: the total keeps 8 days of hourly buckets (a size cap); past them
  `activity <range> hours --all-agents` is 20, "the all-agents total keeps
  hours for the last 8 days". (An account's own past its retention now
  says "beyond the timeline's retention" — the "~8-day" figure it printed
  was stale since v0.91.0's 56 days.)
- Every invocation that answered before answers the same, output and exit
  codes; the one newly answering call is `model <sel> agent` (it was 19,
  an unknown field).

## Daemon verbs

Not digest queries — these drive the launch agent, and are the stable
faces for it: `usage-cli daemon install|uninstall|start|stop|status`, or
`mise run daemon -- <verb>`. `usaged install|ensure|uninstall` makes the
binary its own installer (the plist points at whichever copy ran the
verb). `usage-cli state` prints the digest verbatim. The policy these
verbs enforce — automatic install, the sticky `daemonAutoInstall`
opt-out — is in [DAEMON.md](DAEMON.md).
