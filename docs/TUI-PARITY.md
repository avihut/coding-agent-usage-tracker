# TUI ↔ menu bar parity program

Status: **PROGRAM COMPLETE** — waves 1–4 shipped (v0.73.0 / v0.74.0 /
v0.76.0 / v0.80.0, 2026-08-16 → 2026-08-17).
This file is the source of truth for the program AND the context handoff
for a fresh session: everything needed to execute lives here. Read it
top to bottom before touching code.

## How to run this program

House rhythm per version (unchanged): implement → `mise run test`
(362 Swift + 17 Rust green at v0.72.0) → sed bump
`Sources/UsageCore/AppIdentity.swift` + `Support/Info.plist` (2 hits) +
`tui/Cargo.toml` → `cargo build --release` in `tui/` (refreshes
Cargo.lock; **mise test builds only the test profile — a stale release
binary behind fresh edits burned a debug cycle once**) → `mise run app`
(bundle + sign + relaunch; the relaunch's `LaunchAgentInstaller.ensure`
sees the daemon publishing the old version and `kickstart -k`s it —
the daemon self-upgrades, verify with
`.build/debug/usage-cli daemon status`) → commit ending
"Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>" → annotated
tag → `git push && git push --tags` → update auto-memory.

Two decisions the USER made at program start (2026-08-16):

- **D1 — system accent (item 8): DECIDED YES** — adopted, shipped in
  v0.73.0 (`EngineStatus.systemAccent`, app converts live
  `controlAccentColor` in dark appearance; usaged maps the
  `AppleAccentColor` global via `SystemAccentPalette`'s pinned table).
- **D2 — sessions in the digest (item 25): DECIDED (a)** — user-directed
  §10 re-amendment allowing session titles in the local-only digest.
  The amendment itself lands at wave-4 start, dated, BEFORE item 25
  builds (docs/SPEC.md §10).

### Wave → version map

| Wave | Version | Items |
|---|---|---|
| 1 | v0.73.0 | 1–9, 26–30 (layout truth, color parity, state parity) — **SHIPPED** |
| 2 | v0.74.0 | 10–15, 21–24 (activity bar chart + picker, models table) — **SHIPPED** |
| 3 | v0.76.0 | 16–19, 31 (meter-surface keys, forecast note, pace picks) — **SHIPPED** |
| 4 | v0.80.0 | 20, 25 (digest extensions + the §10 amendment) — **SHIPPED** |

v0.75.0 sits between waves 2 and 3: a user-reported bug (a limit at 100%
still reading "runs out soon", its crossing never recorded) fixed
engine-side in PredictionEngine + UsageFormatting.forecastCaption, so
both faces inherited it. Wave 3 and 4 shifted one version later.

v0.76.2–v0.79.0 sit between waves 3 and 4, all app-side and all
user-reported on 2026-08-16, taken first at the user's direction: the day
drill's audit chart had drifted from the meter popover it claims to speak
for (reset dashes in the system accent, no reset hover, no nub hover, no
model curves), and nothing remembered a window that sat at 100% until its
reset. v0.77.0 answers the root cause the user named twice — the two
charts were separate implementations — by extracting Charts/WindowPlot.
Wave 4 shifted three versions later.

THE PROGRAM IS COMPLETE. Wave 4 shipped as v0.80.0: the §10
re-amendment was written first (2026-08-17, user-directed — the digest may
carry sessions WITH titles; the project label is a directory BASENAME and
the full-path ban is untouched; the relaxation explicitly does not travel
to any transported digest). Item 20 publishes LiveMeter.modelSeries built
by the same core ModelCurves the app's popover draws, thinned to curveCap
(they multiply by model count) and coloured from the ledger (every
digest model colour is the DARK-appearance variant, CHARTS.md "Model
color legibility" — the TUI never derives one); the TUI draws
them behind the percent trace with a breakdown legend whose row is
RESERVED from the chart, since the readout already owns the last row.
Item 25 publishes LiveState.sessions with the basename rule enforced in
the builder, and the TUI seats the shortlist LAST in layout priority so it
can never displace the meters or the activity chart.

Verify each wave headlessly (protocol below) before shipping it.

## The fix list (nothing may be silently dropped)

Tags: [S/M/L] effort · [✓] digest has the data · [+d] additive digest
field needed · [§10] user ruling needed.

### Layout & global appearance
1. [S][✓] `heat_grid` (tui/src/ui.rs:582) manufactures `weeks_visible`
   weeks unconditionally — a tall pane renders ~60 empty dot-weeks
   before the data. Cap the grid (and the heatmap section height in
   layout.rs) at the data's real week span; reclaimed rows stay blank.
2. [M][✓] Wide-portrait tier: at cols ≥ ~84 use two columns even when
   the 2.1 aspect rule says Portrait (meters/today/models left,
   full-height capped heatmap right). Today a 95×110 pane blackens its
   right half.
3. [S][✓] TODAY section reserves more rows than it paints (~3–4 dead
   rows before MODELS beyond the intended 1-row gap). Find and fix in
   `today()` (ui.rs:491) / `wants()` (layout.rs).
4. [S][✓] Meter bars are fixed-width; scale into available row width
   like the app's full-width tracks.
5. [S][✓] Empty track `░` reads as dot spray in many fonts; use a
   quieter dim solid track.
6. [S][✓] Big percent figures: neutral/bold like the app — state color
   stays on the bar and the runs-out caption.
7. [S][✓] TODAY hourly spark: raise the per-cell width cap
   (`(width/24).clamp(1,3)` in today()) so wide panes fill.

### Color language
8. [S][+d] **(D1)** Digest gains the host Mac's system accent sRGB:
   app host reads `NSColor.controlAccentColor` (convert in sRGB
   space); usaged (no AppKit) maps the global `AppleAccentColor`
   integer via a small table (resolve exact sRGB values at build time
   by printing NSColor constants from a scratch `swift run`; fallback
   when unset = macOS multicolor default → use blue). Additive field on
   EngineStatus, e.g. `systemAccent: RGBColor?`. TUI: normal-severity
   meter fills + selected-control tinting use it; absent → provider
   accent (old digests keep rendering).
9. [S][✓] Bar fill follows the digest's per-meter `severity` ladder
   (normal=accent per item 8, warning=warning color, critical=red).
   Today the TUI only swaps color on `risk`.

### Activity section
Items 10–15 and 21–24 SHIPPED in v0.74.0. Notes worth keeping: the
bars keep full height under a model hover and dim the other bands
(the app's own split — the CALENDAR forms rescale to the model
instead, `HeatmapView.color(for:)` vs `segmentOpacity`); 30D is built
from its 30-day window padded to whole weeks with blanks, never from
a count of week rows (the old grid swept in 5 extra days); monochrome
gives each stack band its own density glyph.

10. [L][✓] **7D stacked-bar chart** — the app's signature view: per-day
    bars stacked by model in ledger colors, per-day totals above,
    weekday+date labels, today bold, ‹ paging. Buildable entirely from
    `activity.model_days` (35d of full per-model tallies). Default
    activity form for roomy panes.
11. [M][✓] **USER-CONFIRMED**: 7D / 30D / All picker — key `v` cycles
    bars(7D) ↔ calendar(30D) ↔ all-time grid, mirroring the app's
    pills (app persists the choice via @AppStorage "activityPeriod";
    TUI may keep it session-local).
12. [S][✓] Tokens ↔ Cost re-valuing — key `c` (planned in the original
    T2 spec, never shipped). Applies to bars, heat intensity, day
    drill. days/model_days carry `cost` (nil = unpriced, never 0).
13. [S][✓] Summary line for the active period: "1B tokens · 6 active
    days" (compute: sum + count days with tokens>0 in scope).
14. [S][✓] Model hover/focus filters the NEW bar chart too (heatmap
    filter shipped v0.72; same `hover_hit` plumbing).
15. [M][✓] **USER-CONFIRMED (redefined)**: the TUI day drill gets a
    chart of the drilled day in the app's NON-RING drill presentation.
    Before building: READ the app's day-drill view in
    `Sources/AgentUsage/Panel/HeatmapView.swift` and mirror its
    non-donut arrangement (per-model composition + the day's usage
    breakdown as the app draws it, terminal-idiomized). Data: the
    day's models from `model_days` (≤35d, labeled degrade beyond,
    already handled in surfaces.rs render_day) + `hour_days` (≤8d,
    totals only).
16. [S][+d] Forecast-maturity note ("Personalized forecast activates in
    7 days — learning your weekly rhythm") — additive digest flag for
    weekly-profile state (e.g. `profileMature: Bool?` or days
    remaining) published by the engine. **SHIPPED v0.76.0**:
    `EngineStatus.forecastProfile` (isReady / historySpanSeconds /
    remainingSeconds / pre-phrased caption), phrased once in
    `UsageFormatting.typicalWeekCaption` — HeatmapView and the pane
    now print the same sentence. Someone never seen below 100% has
    nothing to count down to: the caption says that instead
    (2026-12-25), the other fields stay. A machine with NO profile yet
    publishes the full countdown rather than nil (nil means "engine
    predates the field"). The pane wraps it under the 7D bars, ≤2
    lines, and goes silent once ready.

### Meter detail surface
17. [M][✓] Span picker `s` — Sliding/Window (from the unshipped T2
    line). Digest series is window-scoped; sliding = trailing tail of
    the same series. Mirror the app's popover semantics
    (`Panel/MeterHistoryView.swift`). **SHIPPED v0.76.0** in
    `tui/src/meter.rs`; Window needs a live future reset, else the
    key says why (the app hides its picker in that case).
18. [S][✓] Zoom `z` (same unshipped plan line; see MeterHistoryView
    for what zoom means there — the SlidingFrame dropdown).
    **SHIPPED v0.76.0**, corrected v0.76.1: `z` zooms IN one rung per
    press (wrapping back out at the tightest), and from the Window
    span drops to Sliding first — so every press changes the view and
    the FIRST press is always the useful one. Ladder deviation is
    deliberate — see #33.
19. [S][✓] Hatch/dim the unreachable region beyond the projected
    exhaust crossing (app hatches; TUI has only the red mark —
    forecast.exhaustAt is in the digest). **SHIPPED v0.76.0**: a
    diagonal stripe dataset pushed FIRST (ratatui layers datasets, so
    first = behind the marks, as the app draws it behind its curves),
    dim red, sparser under NO_COLOR. A crossing already in the past
    hatches over measured time — that is what it MEANS ("from here
    you were out"), not a bug to fix.
20. [L][+d] Per-model cumulative curves + breakdown legend under the
    meter chart (the app popover's centerpiece; the deferred "v2"
    item). Needs an additive digest extension: per-model window series
    per meter. Design the schema addition first (additive-only,
    golden-fixture discipline).

### Models / cost section
21. [M][✓] MODELS follows the activity period (today it's today-only
    and missed 2 of 4 models vs the app's 7D table). Build rows from
    `model_days` for the active period.
22. [M][✓] Token split columns when width affords: input / cached /
    output / est. cost (Tally carries input, output, cacheCreation,
    cacheRead; app shows cache re-reads apart from fresh input).
23. [S][✓] Period cost rollup line: "≈ $1,308 at API list prices".
24. [S][✓] Money/"—" formatting parity with the app everywhere
    (unpriced → "—", never $0).

### Sessions
25. [L][+d][§10] **(D2)** Sessions shortlist section in the TUI
    dashboard (the deferred v1.5 item): recent sessions with cost,
    start · duration, model dots, tokens, prompts, calls — plus title
    or project·branch per the D2 ruling. Requires: additive digest
    section (engine publishes from its session index), Rust mirrors,
    layout slot, golden regen. If D2=(a), amend docs/SPEC.md §10 with
    a dated user-directed line first.

### Header / footer behavior
26. [S][✓] "idle ×N" cadence indicator from `paceMultiplier` when >1.
27. [S][✓] Backoff countdown mm:ss from `backoffUntil` (app shows the
    retry countdown; TUI has only the state dot).
28. [S][✓] Render the digest's typed error text (ErrorStatus code +
    message) as readable header copy, like the app's error states.
    `agentTimedOut` (a busy Mac's quota-probe timeout, 2026-11-22) is a
    wait, not a fault, on every face: dim in the TUI (warning colour for
    the rest), grey in the panel even without a snapshot, and `RETRYING:`
    rather than `ERROR:` in `usage-cli status` (`UsageError.isRetrying`).
29. [S][✓] Render SpendStatus (extra-usage spend line) — digest
    carries it, TUI ignores it. The panel's promotional credit row
    (2026-12-24) is the line under it (`ui/extras.rs`), and a running
    promotion the one after that. Saved resets (2026-12-25) are the lines
    before them all.
30. [S][✓] Color the header's `API n/Nh` from `apiBudgetFraction`
    (orange approaching, red at ceiling — app's refresh-button
    grammar).
31. [S][✓] Quick pace presets — key `p` cycles 3/5/15m via the
    socket's `setInterval` (works against app-hosted and daemon —
    both run the socket). **SHIPPED v0.76.0**: `socket::set_interval`,
    `state::next_pace` picks the next preset ABOVE the pace in force
    (a slider-set in-between value never snaps backwards to 3m). The
    engine persists it exactly as the ⋯ menu's picks do.
34. [S][✓] Account focus — the panel strip and the menu bar's click on
    a mark, as keys (user-requested 2026-10-05). `a` pins the next
    account, `A` is Auto (a shown harness with no meters keeps its
    header mark with a dash, as the bar's `A–` — 2026-11-21); another
    harness's header cell is a
    `Hit::Account` (click/enter), registered only when painted whole and
    only for an account the engine will focus. It moves the ENGINE's pin
    (`focusProfile` over the socket), shared with the menu bar — never a
    pane-local view, which would mean porting `viewing(profile:)` into
    Rust. Rules worth keeping:
    - Candidates = `HarnessFocusRule`'s pin test (`state::
      focus_candidates`): enabled ∧ ¬dormant ∧ harness shown. The engine
      answers `ok` for any ENROLLED account and silently ignores a pin
      it won't honour, so the reply never confirms a pin — the digest's
      `focusedProfile` does (8s grace, then "focus stayed on X").
    - ONE request in flight (`FocusRequest`): presses meanwhile move the
      target, and the reply sends the latest. A starved engine never
      gets a burst of connections it would answer into sockets already
      closed by the 3s client timeout (the SIGPIPE path of 2026-10-04).
    - `socket::ask` tells `NotListening` (ends the switch) from
      `NoAnswer` (the engine may still apply it: wait on the digest,
      say it's slow).
    - Any focus change — key, menu bar, activity — returns the pane to
      the dashboard: surfaces, scrub, cursor and page index the OLD
      account's data.
    - Engine: `setPin` republishes when the pin changes even if focus
      doesn't, or the digest's `pinnedProfile` (the `pinned` marker)
      lagged until the next unrelated publish.
35. [S][✓] Deprecated-harness note (2026-11-21) — `HarnessState
    .deprecation_note` is decoded (`#[serde(default)]`) but not drawn: the
    TUI has no harness roster view, where the app shows it (Settings →
    Harnesses) and `usage-cli harnesses` prints it. Draw it there if one
    lands. The meterless focus rule needs nothing here — the TUI's pin
    test is unchanged, and the digest's `focusedProfile` already obeys it.
36. [M][✓][+d] All agents (2026-11-21, follow-up to #37: "doesn't the
    unified appearance appear in the TUI interface as well?") — the
    app's Activity scope. The digest's `allAgents` section (DAEMON.md)
    carries the total; `u` switches All agents ↔ the focused account,
    default All agents, held for the run (the pane writes nothing) and
    kept across a focus switch. Under All agents MODELS, ACTIVITY and
    the day drill read `allAgents.activity` through ONE accessor
    (`App::reading`); TODAY reads the same section itself, to say "no
    total yet" while no member is counted (absent, never zeros). MODELS
    becomes the agent ▸ model outline (`tui/src/outline.rs`, titled
    `ALL AGENTS · 7D` or `AGENTS · 7D` where labels need the room), bars
    stack per agent+model in the digest's agent tones, and — when several
    AGENTS share them, as the app's `spansAgents` — the heatmap, the
    TODAY spark and unattributed bar fills go neutral. The header is
    always the focused account's limits. No section (one account in
    "all", or an older writer) = no `u` in the footer, and the pane reads
    as before. Differences, deliberate: no family fold on All (no room);
    SESSIONS stays the focused account's list, titled with its account
    (the app merges the strip; the digest carries no merged shortlist
    yet); and an account mid-first-scan reads `scanning` here but counts
    (as nothing) in the app's panel, which has no scanning state yet
    (follow-up).
37. [S][✓][+d] Old readings (2026-11-22, the app's `ReadingAge`): the
    digest's `engine.asOf` + `asOfCaption` (DAEMON.md). `Freshness::Old`
    (after offline, backoff and stale — a cached reading's own "as of"
    says more) greys the limits like Stale; the header status reads
    "○ as of Wed 20:13 · next in …", the plan "Pro Lite plan · as of …",
    and LIMITS carries the caption on its TITLE — the app puts it on every
    meter row, but the column is fixed-width and a per-row suffix clipped
    (deliberate). The Stale branch prints the caption too when present,
    instead of a bare clock that read a three-day-old cache as today.
    `--status` builds its blocks from cells: an OLD cell (`as_of`) has
    unpainted, marker-free digits (a level from days ago is no alarm) and
    its own caption right after its last digit, so a block of several
    accounts says whose stamp it is. A backoff or a busy host over an old
    reading still greys the limits, and the strip still says its age. No
    forecast is drawn because the digest carries none.

38. [S][✓] A lapsed sign-in or plan (2026-12-03, the app's
    `UsageError.accountLabel` / `blocksAccount`): `digest::account_label`
    maps the codes to the app's words ("Payment due", "Sign-in expired",
    "Signed out"), `digest::blocks_account` says which make the account
    unusable. LIMITS reads "LIMITS · Payment due" — critical red when
    blocked, warning orange for a stale token — and a blocked account's
    bars keep their last level in that red instead of the stale grey; the
    status line prints the writer's typed text as before. Another
    harness's header cell for a blocked account wears the critical red,
    and `--status` draws its segments spent (`SegmentStatus::blocked`)
    with the label where an old reading's stamp rides. No forecast is
    drawn because the digest carries none.
35. [S][✓] Busy ≠ offline, scanning ≠ zero (2026-11-21, with the app's
    panel): `Freshness::Busy` past the cutoff with the lease held — header
    "engine busy — updating… · last update Nm ago", strip `busy`, meters
    not greyed, no `ensure` nudge; `activityStatus` scanning → "scanning…"
    in TODAY/MODELS/SESSIONS, cached → "as of HH:MM" in their titles. The
    rule is shared with Swift through `Fixtures/liveness-cases.json`.

### Intentionally different (do NOT "fix")
32. Push/pop animation, pointer cursors, hover popovers — GUI idioms;
    surfaces/instant swaps are the terminal equivalents.
33. The zoom ladder (v0.76.0/.1). The app's frames are 5h/12h/24h/wk/
    7d/30d because it holds 56 days of samples; the digest publishes
    ONE window per meter, so the pane's Sliding span can only ever be
    a sub-range of that window. The ladder is therefore bounded at
    BOTH ends by the digest: capped by the meter's window (wider would
    render emptiness — a 5h session meter stops at 5h) and floored at
    3× the MEDIAN gap between that meter's own published points
    (v0.76.1), since 120 points thinned across a 7-day window land far
    enough apart that a 1h rung would open on an empty plot and read
    as broken. Median, not mean: one multi-hour outage skews the mean
    and would strip usable rungs. On this machine the weekly meters
    (median gap ~34 min) offer 2h upward, the session meter (~3 min)
    the whole ladder. Hence 1h/2h exist at all, below where the app's
    ladder starts. The calendar-anchored `wk` frame has no counterpart
    at all: it is anchored to the week, the series to the window, so
    it could only mislabel a partial slice.

## Context a fresh session needs (do not rediscover)

### Repo + versions
- daft contained layout; worktree `<repo>/main`
  (NOT a plain git repo root — `.git` is bare at the project root).
- Current: v0.72.0 shipped, tagged, pushed. Daemon (usaged) runs live
  on this machine, self-upgrades on every `mise run app` via
  LaunchAgentInstaller.ensure's version-kickstart. Auto-install is in
  force (§10 re-amended 2026-08-16); sticky opt-out `daemonAutoInstall`.
- Tests at v0.76.0: 365 Swift (`swift test`) + 28 Rust
  (`cd tui && cargo test`); `mise run test` runs both. NOTE: clippy
  and fmt are NOT gated by `mise run test` and the crate carries
  pre-existing drift in state.rs/status.rs/ui.rs/main.rs/activity.rs —
  don't sweep it into a feature commit.

### Digest (the only data source the TUI may use)
- Schema: `Sources/UsageCore/Digests/LiveState.swift` (+ builder),
  published by `Engine/StatePublisher.swift` at every landing point to
  `~/Library/Application Support/io.github.avihut.AgentUsage/live-state.json`.
- FROZEN, additive-only. Golden fixture
  `Tests/UsageCoreTests/Fixtures/digest/live-state-v1.json` is decoded
  by BOTH LiveStateTests (Swift) and tui/src/digest.rs serde tests.
  Regen: `UPDATE_GOLDENS=1 swift test --filter LiveState`. Rust
  mirrors ignore unknown fields → old TUIs tolerate new fields; new
  TUI must treat every new field as Option (absent ≠ zero — nil is
  NEVER rendered as 0).
- Available now: meters[] (tag/label/percent/severity/risk RGB/resets/
  captions/forecast{curve ≤48, series ≤120 window-scoped, stretches,
  projectedAtReset, exhaustAt}), engine (plan facts, host, pid,
  generatedAt/fetchedAt/nextPollAt, backoffUntil, stale, error
  {code,message}, spend, apiBudget{used,ceiling,fraction},
  activeIntervalSeconds, paceMultiplier, accent RGB, glyph,
  isLocalProvider), models[] (TODAY-scoped: id/displayName/color
  RGB/tally 4-way/cost?), activity (todayHours 24×{tokens,cost} —
  TOTALS ONLY, no per-model hourly; days ~366d totals; model_days ~35d
  of {dayKey, models[] with full tallies}; hour_days ~8d; timeZone),
  menuBar segments.
- NOT available (hence [+d] items): per-model window series per meter
  (20), sessions (25),
  per-model HOURLY buckets (why today-spark stacking is impossible —
  do not attempt).

### TUI code map (tui/, ratatui 0.30.2, rust 1.95 mise-pinned)
- main.rs: event loop (1s tick, 500ms digest stat, 100ms poll), keys
  (q, esc-chain: help→cursor→scrub→surface→quit, enter/space
  activates `hover_hit`, r=socket refresh threaded via reply channel,
  1-4 meters, tab, [ ] page, arrows, **v period, c dimension**),
  `focus_move` (keyboard cursor), `find_usaged`/`ensure_engine`
  (auto-install nudge, once, when EngineOffline). v0.76.0 added
  **s span / z zoom** (meter surface only — on the dashboard they
  say "open a meter first") and **p pace** (3/5/15m over the socket).
  **a / A** account focus (item 34; replies ride the typed `Echo`
  channel), **u** All agents ↔ the focused account (item 36).
  `parse_args`: an explicit `--digest` dials no socket (unless
  `--socket` too) and never ensures; `--status` decides nothing before
  every option is read. `draw` is the loop's one redraw. FREE KEYS
  still: m, d.
- activity.rs (v0.74.0): the period math — `span`, `day_value`,
  `model_totals`, `active_days`, `total_value`, `segments`,
  `model_horizon_truncates`. Pure, tested; every activity surface
  reads it so table, chart and summary can't disagree.
- ui/consumption.rs (item 36): the TODAY and MODELS renderers — a
  child module of ui, sharing its helpers (`models`, `agent_row`,
  `model_row_at`, `models_title`, `cost_rollup*`, `today_title`).
- outline.rs (item 36): MODELS as rows — `flat` (one account) or
  `build` (the agent ▸ model outline over the period's totals: agent
  rows sum their models, scanning/noTokens agents keep a noted row,
  `models` in row order = the bars' stacking order) and `seat` (agents
  first, then the heaviest models; agents only when cramped). Pure,
  tested. Row identity across agents is `activity::row_key` (agent +
  id); every outline row has an `id` (`Hit::ModelRow` holds it, never a
  position); hovering a row filters by its key SET.
- meter.rs (v0.76.0): the meter surface's span math — `Span`
  (Sliding/Window), the `FRAMES` ladder + `ladder`/`default_rung`
  (window-capped), `window_available`, `view()` (start/end/label +
  the CONTIGUOUS slice of series points on screen) and `hatch()`.
  Pure, tested; the chart, stretch track, readout AND the ←→ scrub
  bound all read `view().points`, so the cursor can never land on a
  sample the span isn't drawing (the desync this module exists to
  prevent). Per-meter span+rung live in `App.meter_span` for the run,
  by label — the pane persists nothing. `MeterName`: which limit an
  open chart is of, by label, never by place or id.
- state.rs: App (digest, freshness via broker heartbeat rule, surface
  Dashboard/Meter(MeterName)/Day(String), heat_page, scrub, pointer,
  hover_hit = EFFECTIVE hot element (mouse vs keyboard focus by
  keyboard_mode = last device), focus_hit, HitMap {at, rect_of,
  spatial_next — doubled-coord centers, along + 3×across score}),
  Look{no_color, ascii} OnceLock.
- ui.rs: render() resolves hover/focus against the PREVIOUS frame's
  hit map, then clears; halo = `highlight_band` (BOLD + fg lifted
  ~45% toward white via `brighten`; default-fg cells bold-only;
  NO_COLOR keeps REVERSED); dashboard sections; heatmap (portrait
  weeks-as-rows / landscape weekday-letter strip, `heat_grid` at :582
  = the item-1 bug, model-filter via hover_hit ModelRow → heat_tokens
  from model_days in ledger color, title "ACTIVITY · <name>", readout
  ≈35d note); `today()` at :491; `style()` = the NO_COLOR choke point
  (NEVER blanket-sed a call pattern into a helper's own body — the
  v0.69 self-recursion spin); Glyphs alphabet (UTF-8/ASCII).
- layout.rs: Shape strip(<10r|<40c)/landscape(cols≥2.1×rows)/portrait
  + wide-portrait (≥84 cols, v0.73.0); plan() = pick(gapped, tight) —
  1-row inter-section gap only when it costs no section
  (landed-count). **plan() now takes each section's TRUE row count**
  (meters incl. credits line, models incl. rollup, activity per its
  form), computed by `Dash::build` in ui.rs — the layout guesses
  nothing and reserves no row that goes unpainted.
- surfaces.rs: render_meter (braille Chart, forecast dots, now marker,
  axis labels: x local-time marks gated ≥44c×≥9r, y top=112.5 with
  12.5-step label slots — ratatui spreads labels EVENLY over bounds,
  keep labels honest), stretch track, render_day (hourly ≤8d +
  models ≤35d with labeled degrade), neighbor_day, split_viable
  (landscape ≥84 cols side-by-side, else push with back). `back_line`:
  the pushed chart's top line, with the notices' dot and count and the
  word for an outage; `Title` is cut for them, in whole parts.
  `render_gone`: the chart of a limit the digest no longer has.
- socket.rs: NDJSON one-shot; `refresh` + `set_interval` (wire shape
  `{"setInterval":{"seconds":300}}`, reply {ok,message} — verified
  against the live daemon); `focus_profile` (`{"focusProfile":{"id":k}}`,
  `{"focusProfile":{}}` = Auto) through `ask`, whose `Silence` says
  whether anything was listening.
- status.rs: --status tmux line.

### App-side reference code (READ these to copy presentation)
- `Sources/AgentUsage/Panel/HeatmapView.swift` — 7D stacked bars,
  30D calendar, All grid, the period picker (@AppStorage
  "activityPeriod", default .week), Tokens/Cost toggle, and THE DAY
  DRILL (item 15's model — mirror its non-ring presentation).
- `Panel/MeterHistoryView.swift` — popover chart: span picker
  semantics (Sliding/Window), zoom, hatched unreachable region,
  per-model cumulative curves (item 20's model), per-interval
  readouts, breakdown-legend interplay.
- `Panel/UsagePanelView.swift` — panel assembly, shortlistRow hover
  grammar (6% primary fill; sessions window copied it in v0.72).
- `Panel/MeterRow.swift`, `Panel/RiskColor.swift`,
  `Formatting/RiskRamp.swift` (pinned yellow→red ramp),
  `Activity/ModelColorLedger.swift` + ModelColorMath (ledger colors —
  the digest's RGB already comes from here; TUI must NOT re-derive).
- `Sessions/SessionRow.swift` + `SessionsView.swift` (item 25 card
  content), `Store/UsageStore.swift` (host/client modes),
  `Sources/usaged/main.swift` (daemon; defaults: embedded → .standard,
  bare → suite — the v0.70 crash lesson).

### Engine-side touch points for [+d] items
- Extend LiveState structs + LiveStateBuilder.build(...) signature +
  the engine's publish call sites (UsageEngine publishState) + Rust
  mirrors + BOTH golden suites in one change per field. Bump nothing
  in the schema version (additive), regen goldens, run both suites.
- Item 8 host plumbing: UsageEngine has `host: .app|.daemon`; the
  ACCENT must come from the host process (app: AppKit; usaged:
  defaults global read). Simplest: a `systemAccent: RGBColor?`
  parameter injected at engine init (app passes converted
  controlAccentColor; usaged passes table-mapped AppleAccentColor),
  re-read on thresholdsChanged/settingsChanged for live accent
  switches (nice-to-have; launch-read is acceptable).
- Item 25 (if D2=a): amend docs/SPEC.md §10 FIRST (dated,
  user-directed), then publish a sessions shortlist (the engine
  already owns the session index via providers' scans).

### Verification protocol (hard-won — follow exactly)
- Headless renders ONLY via tmux: `tmux new-session -d -x W -y H`
  + `capture-pane -p` (plain) / `-p -e` (attributes). Reference
  sizes: 100×27, 46×30, 72×16, 46×8; ADD a tall-narrow ~95×110 case
  for items 1/2 (the user's actual pane).
- Attribute forensics: this user's shell aliases grep→ugrep AND \[
  escaping through $("") mangles patterns — use `/usr/bin/grep` on a
  `cat -v`'d FILE, or just eyeball raw rows with `sed -n Np`. Direct
  evidence over counts (two false negatives happened).
- Mouse: raw SGR bytes via `tmux send-keys -H` (paste-buffer mangles
  them). Keyboard: plain send-keys works (arrows included).
- Non-TTY stdout = 0×0 crossterm size → file-redirect "renders" are
  blank; never verify that way.
- Rebuild `cargo build --release` BEFORE every tmux verification.
- Headless focus tracing: temporarily write into `app.notice` (renders
  in footer), remove before commit.
- The daemon publishes ~live data constantly; `--digest <path>`
  + crafted fixtures for state-specific renders (backoff, error,
  spend) — don't wait for real 429s.
- NO_COLOR + USAGE_TUI_ASCII=1 passes for every new visual (halo stays
  REVERSED in NO_COLOR deliberately).

### Standing rules that bind this program
- Digest additive-only; absent ≠ zero; cost nil ≠ $0.
- §10: no credentials/full paths/prompt text/session titles (until
  D2) in the digest; TUI computes nothing, fetches nothing, holds no
  credential; single-writer = lease holder.
- Zero-dep rule is SCOPED: Swift targets zero-dep; TUI exactly
  ratatui/serde/serde_json/time (crossterm via ratatui re-export). No
  new crates for this program.
- Never poll faster than 180s; TUI `r` goes through the gate.
- Every version: annotated tag, pushed. Memory updated per version.
- App is personal, not distributed; never run synthetic UI clicks
  while the user actively uses the app.
