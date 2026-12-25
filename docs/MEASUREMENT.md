# Measurement: scanning, counting, pricing, forecasting

Where the numbers come from and what they are allowed to mean.

**Read this before** touching the transcript scanner, the cost
arithmetic, the pricing feed, or anything that talks about the future.

How these numbers are drawn is in [CHARTS.md](CHARTS.md); how they reach
a face is in [ARCHITECTURE.md](ARCHITECTURE.md).

## The transcript scan

- The activity heatmap reads Claude Code's local transcripts
  (`~/.claude/projects/**/*.jsonl`) via `TranscriptScanner` — strictly
  read-only, dedup by requestId, mtime/size cache in this app's own App
  Support dir — merged (`ActivityMerge`) with prompt timestamps from
  `~/.claude/history.jsonl` via `PromptHistoryScanner` (epoch-ms, no token
  counts, survives Claude Code's `cleanupPeriodDays` sweep): days with
  prompts but no surviving transcripts render faint as "no token data".
  Never write inside an agent home, never go near `.credentials.json` from
  the scanners, nothing leaves the machine — with ONE user-authorized
  exception (2026-08-14): the Settings → General transcript-retention
  control writes exactly `cleanupPeriodDays` in that home's `settings.json`
  through `ClaudeCodeSettings` (read-modify-write preserving every other
  key, atomic, refuses to touch a file whose content doesn't parse; per
  home since v0.96.0, the focused one from Settings). Nothing else ever
  writes there. The same scan also attributes
  tokens per model (`TokenTally`: in/out/cache-write incl. the 1h-TTL
  split/cache-read): per day forever (`DailyActivity.models`, feeding the
  per-period summary via `HeatmapLayout.modelTotals`) and per minute for a
  trailing 56 DAYS (`TokenSlot` timeline, `TranscriptScanner
  .timelineRetention`, matched to UsageHistory's sample retention since
  v0.91.0 so every window the popover can page back to has its model
  curves; 8 days before that). The cache trims slots to the bound every
  pass and stamps each entry with the cutoff it trimmed to (`FileEntry
  .slotsFrom`); a hit whose stamp sits after today's cutoff with calls in
  between re-parses ONCE despite matching mtime/size (`slotsTrimmed`) — a
  finished transcript never changes, so nothing else could ever backfill
  a longer retention. Growing the retention again is a one-constant change
  plus a one-time corpus re-parse in the daemon, NOT a cacheVersion bump
  (and its stampede). Feeds the per-meter window breakdowns via
  `WindowTokens`.

## Compressed transcripts

- COMPRESSED TRANSCRIPTS (2026-11-21): Codex archives rollouts older than a
  week as `.jsonl.zst` ([HARNESSES.md](HARNESSES.md) → Codex), and macOS
  ships no zstd — the Compression framework has zlib, LZMA, LZFSE, LZ4 and
  Brotli. Zero dependencies rules out libzstd and shelling out to a
  Homebrew binary, so UsageCore carries its own read-only DECODER
  (`Sources/UsageCore/Compression/`, RFC 8878): frames, skippable frames,
  several frames per file, raw/RLE/compressed blocks, raw/RLE/Huffman
  (1 and 4 streams, treeless) literals, predefined/RLE/FSE/repeat sequence
  tables, repeat offsets, the XXH64 content checksum. NOT dictionaries — a
  frame naming one is refused. `LineReader` sits on top and yields lines
  exactly as `Data.split(separator: 0x0A)` did, for plain files too.
  IT RUNS IN THE DAEMON, over files this app didn't write: malformed,
  truncated or hostile input ends in a `ZstdError` — never a trap, a hang
  or an unbounded allocation. Every read is range-checked first; every loop
  is bounded by input bytes, a sequence count or the block's output budget.
  LIMITS: window ≤ 2^27 = 128 MiB (the reference decoder's own default, so
  any valid frame `zstd -d` takes without `--memory` decodes — two
  malformed shapes its fast paths tolerate are refused, as the RFC says: a
  Huffman stream with bits left over, a match past the window; the buffer
  is reserved at window + slack once, and only what a frame fills becomes
  resident), ≤ 1 GiB out per file (8× the largest
  plain rollout seen, 120 MB — bounds a decompression bomb's CPU), a line
  ≤ 64 MiB (~5× the longest real one, 13.6 MB; a longer line is skipped
  unbuffered). MEMORY: it streams a block (≤ 128 KiB) at a time and keeps
  only the window plus a slack; the compressed file is read in 256 KiB
  chunks, plain files in 1 MiB ones — neither is ever held whole any more.
  EVERY FILE READ DRAINS ITS OWN AUTORELEASE POOL: `FileHandle` chunks are
  autoreleased, and a thread with no pool of its own kept them all — 365 MB
  peak decoding the 801-file backlog, 24 MB pooled. Peak memory of a cold
  Codex scan fell from 490 MB to 110 MB, mostly from no longer reading
  120 MB rollouts whole.
  FAILURE: a stream that fails part-way counts for NOTHING, never half a
  file. Bad bytes are cached as `undecodable: <ZstdDecoder.revision>` —
  bump the revision with any change that could accept bytes an older one
  refused, or a compressed rollout (which never changes) stays skipped
  forever; and bump `cacheVersion` with any fix that changes the OUTPUT of
  a frame the decoder already accepted, since only `undecodable` records
  are retried (Codex writes no content checksum to catch it). A read
  failure (vanished, permissions, I/O) caches nothing: the next scan
  retries, and a record already held stands until then. The session detail
  view's reads stop when its task is cancelled; a scan's never do.
  CACHE: reading compressed rollouts needed no `cacheVersion` bump (it was
  2 then). `undecodable` is additive and optional, no record a plain file
  produces changed, and a `.jsonl.zst` path is simply new to the cache —
  while a bump re-parses the whole corpus (the cold-cache stampede above).
  An older build reading the new cache ignores the key and drops `.zst`
  paths. The one-time cost is parsing the compressed backlog on the first
  scan. KNOWN, AND OLDER THAN THIS: a client-mode app scans read-only over
  the daemon's cache, so while the app and the daemon are different builds
  whose caches disagree, the app re-parses what the daemon's cache lacks on
  every 60 s scan — with an older daemon, now the compressed backlog too.
  VERIFIED (2026-11-21, reporting Mac): all 801 real `.jsonl.zst`
  (348 MB → 1,631 MB) decode SHA-256-identical to `zstd -dc`, at
  ~200–240 MB/s in a release build; 207 differential inputs (text, binary,
  noise, tiny alphabets, runs, empty, block-boundary sizes × levels −1…−22,
  `--fast`, `--long`, small windows, raw literals, multithreaded, piped,
  concatenated) match `zstd -dc`. The review round added ~240K mutated
  streams (21K under AddressSanitizer) with no trap, hang or bad access,
  1,000 random encoder parameter sets, and a 17.5K-mutant differential
  against `zstd -d` in which this decoder never accepted what the reference
  refused once two refusals were added (a tree without a weight-1 pair,
  four Huffman streams under 6 literals). Cold scan 13.3 s (16.8 s before, over
  half the data), warm 0.40 s (0.23), cache 4.6 MB (2.8). Fixtures are
  synthetic (`mise run fixtures-zstd`), and a coverage test fails if any
  decoding path goes unexercised — an unhit path wants a fixture, never a
  dropped assertion.

## How a call is counted

- HOW A CALL IS COUNTED (2026-08-17, v0.85.0): measured against ccusage
  20.0.20 over the real 2,239-transcript corpus, our cost ran 7.4% LOW.
  The pricing arithmetic was never the problem — same rates, same 1h-TTL
  split, reproducing their per-day cost to the cent given the same tokens
  — all three causes were ingestion, in `parseFile`. These are the rules
  now; do not "simplify" any of them back.
  (1) A STREAMED CALL COUNTS ONCE, AT ITS FINISHED SIZE. Claude Code
  writes one call as SEVERAL lines sharing a request id, each restating
  usage known so far (output_tokens climbing 4,4,4,4,739). Keeping the
  FIRST lost 18.8M output tokens, 31% of the corpus's output. The winner
  is the LARGEST record — sidechain rank decided BEFORE size — which is
  why aggregation now waits for the end of the file instead of running
  inline: days, slots, activeMinutes and the session's reach all take the
  winner's own record and its own timestamp (a group straddling local
  midnight buckets where it FINISHED). Rows still open at the group's
  first line, and still accumulate every line's tool_use blocks — those
  genuinely differ per line, the usage does not.
  (2) `usage.iterations[]` IS PARSED. An `advisor_message` entry is a
  separate API call to a separate model, ADDITIVE to the turn that
  spawned it (proof: corpus input was 4.0M against 75.3M of advisor
  input). Each counts as its own call under the parent's dedup key
  suffixed `:advisor:<i>`, so the sibling lines that each restate the
  whole array collapse. A `message` iteration is the turn restating
  ITSELF — counting it would double the turn. This moves `messages` →
  `SessionSummary.apiCalls` → the `api-calls` field: a session's call
  count now includes its advisor calls.
  (3) ONE CALL BELONGS TO ONE FILE, corpus-wide. A subagent transcript
  opens with the parent turn that spawned it and a resumed session copies
  its history forward, so 352 of 58,861 request ids appear in more than
  one file; per-file dedup billed them twice. `FileEntry` now carries the
  COMPLETE list of calls it holds (`encodeCalls`: 24 hex per call — an
  FNV-1a hash of the dedup key plus a rank packing token total and
  sidechain flag) plus the fingerprint of the exclusion set its
  aggregates were built under. Never narrow that list by exclusion —
  ownership must stay recomputable from cached entries alone, which is
  what lets a file that owns everything fingerprint to 0 and never
  reparse. FNV-1a, never `Hasher`: these are persisted and compared
  across processes. `sessionDetail` dedups WITHIN the session group only
  (main claims its calls, then each part reads excluding what is already
  claimed) — deliberately not the global rule, since it parses fresh and
  has no corpus to consult. That covers the 297 main↔subagent groups;
  the residual is the ~55 sibling-session groups, where a call owned by
  another session's file is excluded from this session's CARD but still
  drawn in its DETAIL view.
  Cache version 6 — every figure persisted under v5 undercounts.
  A COLD CACHE CAN STAMPEDE — hit during this rollout, and the mechanism
  is confirmed, not guessed. A cold scan of this corpus is ~41s (warm:
  0.2s). An empty digest means an empty sessions shortlist, so every
  `usage-cli session <id> <field>` MISSES and escalates through
  `DeepQuerySessions.swift`'s `TranscriptScanner(...).scan(persistCache:
  false)` — a FULL corpus scan that banks nothing. The statusline runs
  exactly that per render, so the misses pile up and starve the daemon
  whose scan would have ended them. (The v0.84.0 "~140ms miss" figure is
  a WARM miss; cold it is the whole 41s.) This fires on a cacheVersion
  bump AND on first install — any empty-digest window. Warm the cache
  with ONE lease-holding scan, then start usaged; `--no-scan` is the
  per-caller guard for anything polling on a timer. Since issue #24
  (docs/CLI.md) a miss against any digest no longer scans at all — it asks
  the engine, which answers nothing until its own scan lands — so a
  status line can't start this stampede; a non-holder's corpus scan is
  also one per account (`TranscriptScanLock`, exit 27 for the rest).
  The engine's own scan cadence: at most one a minute, and a transcript
  write inside that minute is owed ONE catch-up when it ends
  (`ActivityScanThrottle`) — the throttle used to drop it, and a turn's
  last write could sit unscanned until anything else in the tree changed
  (observed: five minutes). The call list also
  grew the cache 2.1MB -> 3.6MB.
  KNOWN, DELIBERATE 0.087% ABOVE ccusage: 1,510 lines state a
  `cache_creation_input_tokens` larger than their own 5m+1h breakdown; we
  bill the vendor's total, they bill the breakdown and drop the rest.
  NOT implemented and inert today: long-context (>200K) tiered rates —
  `ModelRates` has no `*_above_200k` and `PricingFeedClient.decode` drops
  those keys, so if the feed ever carries them for a model in use we
  under-bill silently. Same for a `speed: "fast"` multiplier (every
  entry in this corpus is `"standard"`).

## Codex's calls (2026-11-30)

- A `token_count` event is a model call when its `last_token_usage` is not
  empty AND the event isn't a RESTATEMENT. Codex also writes the event with
  no call behind it: the same usage again, seconds to minutes later, usually
  over a fresh limits snapshot. Adding every event up counted those twice.
- THE RULE (`CodexCallCounter`, the one place, shared by the scan and the
  session detail): an event is dropped only when it repeats the previous
  call's usage AND its running total (`total_token_usage`). A call always
  moves the total, so the total is the proof; equal usage alone is not, since
  two calls can cost the same. Everything short of proof COUNTS: no total, an
  unreadable one, or one whose input or output is below the event's own. An
  unreadable total is absent, never a reason to drop the line (it is decoded
  with `try?`: a dropped line would read as no usage, silently).
- Only the COUNT skips a restatement. The limits reader still takes it: its
  percents are the newest there are. A restatement doesn't extend the session
  or mark active time either — nothing ran.
- GROUND TRUTH: the running total is Codex's own sum, so a rollout's counted
  calls must add up to its last total (less what its first event inherited).
  Measured on the maintainer's Mac over 1,570 rollouts, 2025-10 → 2026-11:
  314 of 70,287 counted events were restatements, in 149 sessions — 63.3M of
  10.95B tokens, 0.6% overall but up to 47% of one session. With the rule all
  1,528 sessions with usage equal Codex's own total exactly; before it, 149
  didn't. `cacheVersion` 2 → 3, because a compressed rollout never changes
  and nothing else would re-read it: one cold scan (14 s there, unchanged).
- KNOWN, NOT COVERED: a subagent forked with its parent's context can open
  its rollout by restating the parent's last event. It is the file's first
  row, so there is nothing before it to compare with (22 rows, 1.9M tokens,
  0.02%, all CLI 0.167.0).

## Antigravity's calls (2026-11-21)

- A row of a conversation's `transcript.jsonl` is one model call when it
  states a `model` and both `input_tokens` and `output_tokens`; there is
  no streaming restatement to collapse (one row per finished step).
  `input_tokens` is the UNCACHED slice and `cache_read_tokens` the cached
  one — disjoint, like Claude's; `output_tokens` already includes
  thinking. Cache creation is 0 (none is reported). Checked call for call
  against the CLI's own conversation store during the investigation, and
  92/92 calls and 17.06M tokens against a `jq` pass on the person's Mac.
- A forked conversation copies its parent's rows into its own file, so
  calls are claimed by VALUE (timestamp, model, the three counts),
  visiting files in path order: a call an EARLIER file counted is skipped,
  so the same call in two files counts once, in whichever sorts first.
  Nothing is deduplicated within one file. Prompts are skipped only in a
  file that shares a call with an earlier one (a fork): their stamps are
  whole seconds, and three `agy -p` runs started in the same second are
  three prompts.
- A row whose counts are negative or beyond 10^12 is no call (garbage, and
  summing it could overflow).
- Days are local days of each call's own UTC timestamp, through the
  injected calendar; the minute timeline keeps the scanner's 56 days.

## Kept history (2026-12-24)

Claude Code deletes transcripts (30 days by default), and Codex rollouts
and Antigravity conversations can be archived or deleted. The scanners used
to rebuild their cache from the files they found, so every total, cost and
heatmap day shrank with them. Now what a transcript counted stays.

- WHERE. `token-history.json` beside `activity-cache.json`, one record per
  transcript that is GONE, written when one goes or comes back — not per
  scan. Never in the cache alone: the cache is disposable. The rule lives in
  `KeptTokenHistory`, the files in `KeptTokenHistoryStore`; what is kept, in
  privacy terms, in [PRIVACY.md](PRIVACY.md).
- KEYED BY THE TRANSCRIPT'S OWN NAME, never its path: the session file (or
  `<session>/subagents/…`) below its project folder, the rollout id, the
  conversation id. A moved, renamed or compressed one meets its record again.
- ONE RULE (`Record.missing(from:)`), applied where the totals are summed: a
  live transcript with at least as many calls replaces its record; one with
  fewer (an older backup, also one put back over a live file) leaves the
  record adding only the difference, per day, minute and model; with no live
  transcript the record adds everything. So a record kept by mistake is
  harmless, and one whose transcript is back in full is dropped.
- SHARED CALLS. A gone transcript keeps the calls it counted, and a record
  names those another transcript also holds (`counted`; `elsewhere` is the
  ones it held and another counted). A copy in a fork or a resumed session
  therefore stays uncounted after the original is deleted, and still does
  when only one of the two is restored. Only shared calls are named, never
  all of them, which is what keeps a record at about a hundred bytes: ten
  thousand deleted transcripts are about a megabyte.
- GONE means the system says that very path doesn't exist, under a root that
  can be listed after the walk (`TranscriptPresence`). A missing or unreadable
  root, an unreadable folder or a walk cut short is no deletion: everything
  stands as last scanned, and with no root nothing is saved (minute rows
  still expire). A root missing for 30 days (by the cache's mtime) was
  removed, and its transcripts count as gone — else their titles would stay
  in the cache for good.
- AN UNREADABLE FILE IS NOT AN EMPTY ONE. Claude's `parseFile` answers nil,
  and what was known stands; it used to be cached empty under today's stamp.
- THE MINUTES (`token-history-minutes.json`) keep past limit windows whole
  for exactly as long as the timeline reaches: `timelineRetention`, one
  constant. Every save drops expired rows, and with nothing else to save
  they are dropped at most once per UTC day. Losing that file costs windows
  their curves, never a total.
- EXPIRY NEEDS A TICK, because a scan otherwise only follows a write. An
  engine's every refresh tick asks `ActivityScanThrottle.isNewDay` before the
  backoff and the gate, so an account that is unfocused, signed out, backing
  off or local gets one scan a day without a write. A DORMANT account has no
  engine, and goes dormant long before 56 days: the host's reprobe drops its
  expired rows (`MeteringHost.expireDormantHistories`). Both go by the UTC
  day the store goes by; rolling 24-hour waits on each side would add up to
  two days. So a row is off the disk by day 57 plus one tick (an hour, or two
  at the slowest pace or in a backoff) while a host runs and the Mac is
  awake. An account turned off, or of a harness with no folder on disk when
  the host started (`HarnessPresence`), is not metered: nothing there changes.
- A `cacheVersion` BUMP MUST STILL READ THE OLD SHAPE for transcripts that
  are gone, or whatever was deleted between the last scan of the old build
  and the first of the new one is lost. Codex reads v2 for this: v2 counts
  restated usage twice, so such a record is marked and any live copy
  replaces it.
- NOT COVERED: anything deleted before this shipped; a transcript written and
  deleted between two scans, or deleted in the same gap in which the cache is
  lost; one restored, forked and deleted again with no scan in between (the
  fork's copies count again — preventing it would take every call's hash);
  one moved by hand between two metered homes, which counts in both as a
  copy always has.
- "Cost by project" can add one optional field per record (a transcript
  belongs to one project) with a version bump; what may identify a project
  after its transcript is deleted is a privacy decision for that change.

## Cost estimates

- Cost estimates: `PricingTable` (per-token `ModelRates`, exact-id then
  date-stripped lookup) from `PricingService` — disk-cached LiteLLM feed
  refreshed when >24h old (attempted at most hourly, piggybacked on usage
  refreshes), `PricingTable.bundled` as the offline floor. Estimates are
  list-price counterfactuals; subscription plans don't bill per token.
- Across agents (the Activity section's merged scope, 2026-11-21): each
  model is priced by ITS OWN harness's table (`ConsumptionMerge.pricing`
  keys rates by `agent␟account␟model`), so the total is a sum of per-vendor
  estimates. An unpriced model is left out of every sum and counted ("N
  unpriced"); a node with nothing priced reads "—", never $0. Tokens sum
  as each vendor counts them — every agent's tokenizer is its own — so a
  cross-agent token total is scale, not an exact common unit; an agent
  whose traces carry no tokens (`reportsTokens == false`) is named, not
  summed. Details in [CHARTS.md](CHARTS.md#the-consumption-scope).

## Predictions

- NO FORECAST FOR AN ACCOUNT THAT CAN'T BE USED (2026-12-03): no sign-in
  or a refused plan (`UsageError.blocksAccount`) drops every prediction and
  overshoot, in the engine, at publish and in the store — the reporter's
  refused account still read "runs out in 6h 25m · ~$3,434 extra" for
  usage that could not happen.
- Predictions are one engine (`PredictionEngine` in UsageCore — the
  consolidation of the old BurnRate/BurnEstimate pair): the recent rate is
  a least-squares slope over persisted percent samples (`UsageHistory` in
  App Support), fit to the monotonic tail after the last drop (limit
  resets never produce bogus negative rates; the fit — not an endpoint
  secant — keeps one integer-quantized step from spiking it), measured
  over 45 min for the session meter and 4 h for weeklies. DAMPED BLEND
  (2026-08-15, v0.24.0): for windows ≥1 day the projection is NOT linear —
  the recent rate's excess over a baseline decays with `burstDecayHours`
  (τ = 1 h, closed form τ(1−e^(−h/τ))), so a hot session charges the
  forecast about one hour of itself while the baseline carries the rest of
  the horizon; the session meter deliberately stays pure-linear
  (`minimumWindowForBaseline` — at 5 h scale the burst IS the signal and
  damping would under-warn). The baseline is the learned `WeeklyProfile`
  once ≥14 days of history exist (42 buckets = 7 weekdays × 4-hour blocks,
  local time, Sunday-absolute indexing; consumption between sample pairs
  attributed uniformly across spanned blocks; pairs skipped on percent
  drop, moved reset, or gaps >48 h; bucket rates shrunk by `priorHours` = 8
  of pseudo-observation toward a STRUCTURED estimate — that weekday's mean
  rate × that block-of-day's mean rate ÷ the global mean (v0.99.3,
  user-reported: the flat global-mean prior put ~20% of a Sun–Thu user's
  modeled week into Fri/Sat and 00–08h blocks that had never spent a
  point, and flattened the busy blocks, which read a normal Tuesday as
  1.28× hot) — a day or hour never used forecasts zero by construction;
  scaled at predict time by a pace factor (actual+5)/(expected+5) clamped
  0.5–2 that DECAYS toward 1 with `paceDecayHours` = 24 (same closed form
  as the burst: a hot Tuesday steepens Wednesday's forecast, not next
  Monday's; the flat multiplier compressed the whole week's rhythm into the
  days before the crossing)), else the
  window's own average pace (percent ÷ elapsed, needs ≥30 min). LOCKOUTS
  (v0.100.0, user-directed): a meter whose `limitWindow` is STRICTLY
  shorter defines a hard zero on every wider meter — spent now → [now,
  its reset]; forecast to cross → [its crossing, its reset]; equal windows
  never lock out (the scoped weekly leaves other models free), nil windows
  neither issue nor receive — and inside a lockout the wider meter gains
  nothing (rhythm and burst alike), so its curve draws a flat plateau with
  a point at each boundary. `PredictionEngine.lockouts(on:from:
  predictions:now:)` is the pure rule; `predictAll` predicts shortest
  window first so each wider meter reads the fresh narrower forecasts,
  and it is the engine's ONE call — never predict a meter alone in the
  engine again. OVERSHOOT (v0.100.0, user-directed "how much extra usage
  will I need"): `UsagePrediction.projectedUnclamped` keeps the raw
  projection at reset (what the window would reach if its own limit did
  not bind; narrower lockouts still respected) beside the clamped
  `projectedAtReset`; `ForecastOvershoot.estimate` (Prediction/) turns the
  points over 100 into tokens through the popover's own conversion
  (`ModelCurves.windowPercentPerToken` over the window's gains, read off the
  window's OWN samples — `WindowSamples.percents`, picked by reset stamp, so
  the boundary poll still reporting the previous window's percent never
  enters this one's gains) and into
  dollars through the window's priced rows only (Anthropic bills extra
  usage at API list rates, which is what the app prices at) — tokens and
  cost are nil, never 0/$0, without token data or a priced model. Phrased
  ONCE in `UsageFormatting.overshootCaption` ("~$38 extra (≈11% over)",
  percent alone when unpriced) and appended by `forecastCaption(overshoot:)`
  to the reset line; the engine keeps `forecastOvershoots` beside
  `predictions`, the digest carries `MeterForecast.projectedUnclamped` +
  `.overshoot` (additive), `UsageStore.forecastOvershoots` is the app
  seam for both modes. Faces: panel caption, popover readout right of the
  crossing + stats line, Settings → Usage "Projected at reset", CLI
  `forecast.projected-raw|overshoot|overshoot-tokens|overshoot-cost`.
  Never drawn past 100 on a chart (the headroom is 15%; an overshoot can
  be 50%). Each
  `UsagePrediction` carries rate, baseline rate, pace factor, `basis`
  (recentOnly/windowAverage/weeklyProfile), projected-at-reset, exhaustion
  date (bisected on the curved trajectory), verdict + `rawVerdict`
  (two-refresh hysteresis: the displayed verdict flips only when two
  consecutive raw readings agree — `previous` prediction feeds forward
  through UsageStore), continuous `severity` (0 at the 85% projection,
  ramping to 1 at the limit), caption text, and a chartable curve (48
  samples, bends from burst slope to baseline slope, clamped at 100 with a
  knee). Profiles + predictions rebuild per refresh OFF-MAIN
  (`recomputePredictions` detached task). `UsageHistory` retains 56 days:
  the recent 7 at full poll resolution, older thinned to one sample per
  15 min (first-per-bucket, stable as samples age across the boundary).
  Every surface that talks about the future reads the one engine; never
  re-derive projections ad hoc. Verdicts: red = crossing before reset,
  yellow = projected ≥85% at reset, green otherwise. PRESENTATION (2026-08-14):
  on-track forecasts are silent — no caption; a predicted crossing
  appends "runs out in 1h 05m" / "runs out Sat 14:00"
  (`UsageFormatting.exhaustText`, sharing resetText's `eventPhrase`
  tiers) to the reset line. Risk rides color, not text: meter bars and
  menu bar segment numbers blend yellow→red by `severity` (accent/white
  while clean; percent-threshold palette only when no prediction
  exists — no hard warning/critical cliff). The blend lives in ONE
  file-scope `riskColor(severity:)` (Panel/RiskColor.swift) — bars,
  captions, the chart's dashed trajectory and its Y-axis projection
  label all call it. The Current-span chart labels the
  projected finish percent on the Y axis in that ramp color
  (only while finishing within limits; a standard mark it would eclipse
  is dropped, `axisLabelClearance` 12 domain units ≈ one label height);
  percent-mode Y labels carry a % sign.
- NO FORECAST FROM AN OLD READING (2026-11-22, user-reported: a Codex
  reading three days old forecast "runs out in 23h 19m · ≈64% over" for an
  account that had since changed plan — [HARNESSES.md](HARNESSES.md) →
  Codex). `ReadingAge` (core, Api/) judges the AGE of a snapshot, by its
  `fetchedAt`: horizon = min(the shortest `limitWindow` the reading carries,
  `ReadingAge.cap` = 6 h), OLD strictly past it (a `fetchedAt` in the future
  — the clock set back — is never called old). WHY: (1) a reading older
  than its shortest window has outlived the window it measured; (2) the
  weekly forecast's measured half, the recent-rate fit, reaches back 4 h
  (`rateWindow`) — past it the forecast is the learned rhythm projected
  from a point the account has left; 6 h is that fit plus the slowest poll
  spacing of a HEALTHY engine (the 1 h decayed-cadence ceiling, plus slack),
  and the cap — like every window the shipped providers report, 5 h and
  up — is pinned above the 2 h slowest pace and backoff ceiling, so a
  slow-paced account never reads old between two good polls (a window
  shorter than the poll spacing would, honestly: it has outlived its
  window by the next poll). It errs short
  on purpose: a false "old" is a grey cell on an agent idle for hours; a
  false "current" is the report. `predictAll(…, readingAt:)` returns `[:]`
  for an old reading (nil = no age known = the forecast as before); the
  engine passes `snapshot.fetchedAt` and clears what a `.cached` state
  past the horizon still held (it only recomputes on `.live`); the digest
  builder re-applies the rule at every publish and `UsageStore` at every
  read, so no face — nor a client reading an older daemon — prints one.
  Samples keep being appended at poll time (a known gap: the popover's line
  runs flat across the reading's age). The spent countdown (`S↺`) is a
  measurement and stays on an old cell (`UsageFormatting
  .menuBarCountdowns(…, cached:old:)` — a locked-out account writes no new
  reading, so its reading ages through the very lockout it counts down);
  a cache-served or errored cell still counts down nothing.
- PROMOTIONS AND THE FORECAST (2026-12-24). While a vendor's offer runs
  ("Up to 2x"), the same work moves the meters by less. What the app does:
  `WeeklyProfile.build(excluding:)` drops every pair of samples touching an
  offer's days, as spending AND as watched time, so the learned week never
  remembers an offer. The dates come from the account's own `promotions.json`
  (`PromotionDates`), kept 56 days past the end like the samples, and
  deliberately not from the notices, which can be dismissed or pruned. An
  offer pulled early stops being skipped where a recent cache first misses it
  ([HARNESSES.md](HARNESSES.md), Running promotions).
  THE SHARE (2026-12-25, `OfferPace`). While an offer runs, an hour of ordinary
  work moves a meter by a SHARE of what it usually does. The label's number is
  only the most the offer can explain ("up to 2x" is a share of 1/2 at least);
  how much of it is real is measured, for each meter on its own:

      by the meter = (points gained in the offer + 5) ÷ (points the learned week expected + 5)
      by tokens    = (points gained in the offer + 5) ÷ (points its tokens usually cost + 5)
      share        = the larger of the two, kept within 1 ÷ multiplier … 1

  - WHY MEASURED: an offer may skip a limit, and people work more because of
    it. Believing the label told someone working twice as much, whose meter
    moves as always, that they had 13 points more to spend than they had.
  - WHY TOKENS TOO: a quiet holiday moves the meter as little as an offer does.
    Tokens tell them apart: few tokens, or cheap ones. They are weighed at list
    price, over the models the meter counts, against the 28 days before the
    offer. The larger share wins, because a false calm is the worse mistake.
  - The 5 points are the doubt the pace factor starts with too: a new offer
    begins near share 1 and earns its way down. A day without a gain is time
    away and counts for neither side. Points gained are the RISES, so a reset
    the vendor hands out inside a window loses nothing.
  - WHERE IT APPLIES: the learned rhythm ahead, the pace factor's expectation,
    and the recent rate, restated across the offer's start or end. Hours outside
    the offer always count in full, so a window that crosses the end is right on
    both sides of it, and a run-out lands after the end when it belongs there.
  - WHEN IT DOESN'T: no offer, a label without a plain number, a week not yet
    learned, no tokens, or none with a price. The forecast is then the very same
    as without an offer (`ForecastBaselineTests` holds it to 8 decimals).
    Unknown is never taken for zero. At a launch the meters can come before the
    tokens: the first tokens to land make the forecast again, and the one made
    without them doesn't count for the verdict's two in a row.
  - WHAT HOLDS (`OfferPaceTests`; checked on thousands of random people too): in
    a window that ends inside the offer the forecast is not above the one
    without the share, nor below the one that believes the label, to a hundredth
    of a point. In one that crosses the end it lies between them, give or take
    half a point (2 at worst, 4 where two offers meet in one window).
  The number comes off the label in the provider's own file
  (`ClaudePromotions.multiplier`); the engine only ever sees the number.
  WHAT IS STILL OFF, measured on simulated people:
  - THE FIRST DAY OR TWO. There is little to measure yet, so for someone who
    keeps their habits the forecast can still be too high: 3 points on average
    over the first three days of a 2x offer (13 without the share), 11 at worst
    (35). After that it is right to within a point on average, 4 at worst (10
    and 31 without).
  - SOMEONE WHO RUNS OUT EVERY WEEK still gets a forecast that is a little low
    (Hours at 100%, below): 3 points on average during an offer, after its
    first three days, and 6 in the week after it.
  - AN END NOTICED LATE. An offer pulled early is only known to be over once a
    recent cache misses it. Until then the hours after it still count as cheap:
    a false calm, 11 points on average if it takes a day.
  - TOKENS FROM ANOTHER MACHINE on the same account move the meter but aren't
    seen here. More of them during the offer than before it reads as dear
    tokens, so the forecast stays nearer the one without the share; fewer reads
    as cheap ones, and then the meter alone decides.
  - "~$ extra" can read up to twice too high in the window that crosses the
    end; the rate is measured per window, so nothing keeps it. By the same
    rule, History curves of older weeks draw at about half height during it.
  - An app installed during an offer starts its 14 days when the offer ends.
  - An offer this app never saw is learned like any other days.
- A RESET INSIDE A WEEK (2026-12-25, `WipedUse`). A vendor can zero a meter
  while its window runs on. The forecast used to see only what the meter showed
  since, against everything the whole window should have used, and read the week
  as a quiet one. Now it counts the whole window: what the meter shows plus what
  the reset wiped. Hours the limit was full before the reset are left out of
  what was expected. Both baselines do this, the learned week's pace factor and
  a new install's window average.
  - WHAT COUNTS AS ONE is `ResetCliffs`' rule, the one the charts and the reset
    notice use: the reading falls to 0 and the reset time doesn't move. The
    forecast adds two doubts of its own: a fall of less than 5 points is
    ignored, and so is a 0 whose old level is back within the hour. A window that
    begins early has a reset time of its own and wiped nothing of this one.
  - Not "only since the reset": that throws away what the week had already
    shown, and simulated new installs and busy weeks came out worse.
  - WHAT IT BUYS, on simulated people whose weeks and days vary, over the first
    day after the reset, in points (average / worst; a minus is too low):

    | | before | now |
    |---|---|---|
    | usual week, reset after 2.7 days | -6 / 30 | -2 / 26 |
    | a week 1.6 times as busy | -30 / 75 | -22 / 64 |
    | ran out in a week twice as busy, reset 2 hours later | -22 / 69 | -11 / 56 |
    | new install, 3 days of history | -37 / 78 | -2 / 55 |
    | new install in a week 1.6 times as busy | -59 / 123 | -2 / 87 |
    | a week half as busy | 14 / 30 | 15 / 31 |

  - THE PRICE: a new install knows only days, so a busy start is taken for the
    whole week. In the busy week above it warned falsely in 25 of 68 checks on
    the first day after the reset, where it never did before. A false calm is
    the worse mistake.
  - WHAT IS STILL OFF: a reset first seen when the meter is already above 0 (the
    Mac slept) looks like a correction, so the forecast stays low. A single
    wrong 0 still makes the recent rate jump: the forecast of a steady 75%
    week read 140% half an hour later and 87% after two hours.
  - `ForecastUntouchedTests` holds everyone who never reaches 100% and had no
    such reset to the forecast they had before, to 8 decimals.
- HOURS AT 100% ARE UNKNOWN (2026-12-25, `WeeklyProfile.build`). Once a limit is
  full nothing can be used, whatever the person wanted. Learned as quiet hours
  they made the week of someone who runs out look like exactly 100%, and the
  forecast then missed about half of the simulated run-outs below. Now a step
  that starts at 100% teaches no rate. It still counts towards the 14 days the
  learned week needs: leaving it out there too made new installs worse.
  - A weekday or time of day seen ONLY at 100% counts as an average one. One not
    seen for another reason, a Mac that is off at weekends, stays at zero.
  - THAT AVERAGE IS A GUESS, and the app never shows a guess as something it
    measured. The profile names them (`guessedDays`, `guessedBlocks`). With one
    in it, Settings > Usage says "more than 100% of the weekly limit" for the
    typical week when the hours really seen pass 100 without it, and "at least
    72%" when they don't. The busiest and the quietest day are picked among the
    days seen, without a share of the week. The rhythm draws an empty outline
    ("Unknown · your limit was always full then") and the typical-week line
    leaves a gap ([CHARTS.md](CHARTS.md), "A guess is never drawn"). "~$ extra"
    and "Projected at reset" leave guessed hours out
    (`UsagePrediction.guessedPoints`), and a forecast that passes 100 on a guess
    alone names no amount.
  - THE WARNING AND THE RUN-OUT TIME DO USE IT, and so do a limit's dashed
    forecast curve and `forecast.projected-raw`. A steady simulated
    person who would use 116% and is full before every weekend is really 16
    points over. The extra amount said 2 before, would say 51 with the guess, and
    says 8: too low, but none of it is made up.
  - THIS RESTS ON SIMULATION ALONE. Simulated people whose weeks and days vary,
    weekdays only, from half a day into the window on; error in points
    (average / worst):

    | would use | error before | now | run-outs missed before | now | false run-outs before | now |
    |---|---|---|---|---|---|---|
    | 90% | -2 / 35 | 0 / 33 | 41 of 74 | 35 | 12 of 303 | 24 |
    | 105% | -8 / 45 | -2 / 40 | 109 of 190 | 45 | 2 of 157 | 15 |
    | 116% | -14 / 55 | -4 / 45 | 118 of 216 | 39 | 7 of 112 | 19 |
    | 150% | -42 / 96 | -10 / 63 | 119 of 233 | 4 | 0 of 36 | 19 |
    | 250% | -131 / 229 | -35 / 131 | 79 of 150 | 0 | - | - |

  - THE PRICE: more false warnings, above all for someone who cuts down. A
    person who used to need 116% and then works half as much got a false
    warning colour in 100 of 546 checks over the next three weeks, 33 before.
    At three quarters of the work 28 of 137 run-outs were missed, 78 before. A
    false calm is the worse mistake.
  - ALSO ON SCREEN for someone above 100%: "Typical week" in Settings can say
    more than 100% of the weekly limit, and "~$ extra" grows.
  - "TYPICAL WEEK" MOVES FOR EVERYONE, and that is no fault. It adds up the learned
    hours (`typicalWeek`) instead of taking the average hour 168 times, which
    leaned towards the busy hours. Simulated people below 100% read up to 3
    points less than before. With a Mac that is off part of the week the old
    figure was far too high: someone using 60% with the Mac off at weekends read
    77, and reads 55 now. No forecast uses this figure.
  - WHAT IS STILL OFF: slowing down on purpose close to the limit doesn't show
    on the meter. A per-model weekly limit standing still because the all-models
    one is full is still learned as quiet. Someone who is full before EVERY
    weekend is expected to work through it like any other day: in the first
    quieter week that leaves them room, the forecast can warn falsely until it
    has seen a weekend.
