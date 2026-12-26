# Notices and service status

One generic notice system; a provider outage is a KIND of notice, not a
special case. Service status is the feed that produces the loudest of
them.

**Read this before** adding a notice kind, changing what the menu bar
indicator means, touching the status poller's cadence, or sending a macOS
alert.

## Service status (v0.86.0)

- The engine polls the active provider's public status page and publishes a
  normalized `LiveState.serviceStatus` card; every face renders that card and
  polls nothing. `UsageCore/Status/` holds the three pieces: `StatuspageFeed`
  (one endpoint, `/api/v2/summary.json`, conditional GET), `StatusCadence`
  (pure state machine), `StatusPoller` (timer, ETag, resolved-memory).
- Cadence, measured not guessed — CloudFront serves the feed with
  `max-age=10`, so nothing below that can return new bytes: **300s healthy /
  60s while an incident is open / 120s for ten minutes after it resolves /
  60→900s doubling when the feed itself fails**, ±10% jitter. Out-of-band
  pokes (wake, panel open on a card older than 90s, `refreshStatus` over the
  control socket) all pass through the same 10s floor.
- **Absent is not healthy.** A nil card means "nothing tracks status here",
  and every surface must render nothing rather than a green dot. Likewise a
  fetch failure never becomes an incident: three consecutive misses reach the
  grey `unknown` indicator, which is quiet, and `health ok` goes ABSENT
  rather than true.
- Loudness (decision D2): any unresolved incident — minor included — badges
  the menu bar glyph and shows the banners. Maintenance stays quiet: blue
  footer dot and a popover row, never a badge.
- Surfaces: footer dot + hover-pinned popover (`ServiceStatusViews.swift`),
  the provider glyph on an incident-colored capsule
  (`StatusItemRenderer.glyphBadge`), a panel banner above the meters, the
  same banner atop the menu-bar hover popover, and the TUI's four-rung
  ladder (`ui.rs status_rungs`: footer cell → footer text → banner row →
  banner + message; `layout.rs plan_with_status` yields the banner rather
  than the meters). A chart that fills the pane hides that ladder, so its top line
  has the one word "outage" while the ladder tells one, in the color it has there
  (`ui.rs outage_word`); a post without an impact, which the footer names too, is
  no outage.
- WIDTH (v0.99.2, user-reported: a 400-character incident update stretched
  the hover card across the screen): a popover sized by its content
  (`.preferredContentSize`, SwiftUI `.popover`) takes each Text's IDEAL
  width — its whole string on one line; `lineLimit` caps lines, not that.
  The banner sets no width of its own, each host bounds it (panel column;
  hover card: `MeterHistoryView.chartWidth`). Inside `MeterHistoryView`
  every variable one-line text (stats line, readout, account label) is
  pinned to `chartWidth` — only the breakdown grid may widen the card, its
  names never truncate (Sonnet 4.5's row is 307pt), so never pin the card
  itself. `--snapshot` writes `hover.png` at natural size while an incident
  is open (live, or `--fake-status major`): its width must be the card's.
- `usage-cli health` is the scriptable face — `--check` exits **22** while
  something is open. Named `health` because `status` already answers about
  the engine.
- Verify the UI with `--fake-status <none|minor|major|critical|maintenance|
  unknown|resolved>`: a real outage can't be scheduled, and the hatch carries
  the real 2026-08-18 incident's copy.


## Notifications (v0.93.0)

- ONE generic notice system; outages are a KIND of notice, not a special
  case (user-directed 2026-09-05). Core lives in UsageCore/Notices/:
  `Notice` (the ledger's value in FACTS — kind stored as a String for
  forward-compat, `ongoing`/`seenAt`/`dismissedAt`/`seenWhileOngoing`),
  `NoticeLedger` (`notices.json` beside history.json, single writer =
  the engine, dismissed rows aged out after 30d, cap 200),
  `NoticeDetector` (pure: `grants` reads vendor mid-window resets off
  EVERY meter's samples via the VendorGrants rule and voices ONE notice per
  instant by the meter that stood highest; `apply(card:)` runs the outage
  lifecycle off the status card — open incidents become ongoing notices,
  leaving the open list closes them, an `unknown` indicator closes NOTHING
  because losing the feed is not the incident ending; `backfill(history:)`
  records incidents resolved since a cutoff that the ledger never saw).
  IDs: `reset|<minute epoch>` (two hosts name the same event),
  `outage|<incident id>`.
- Two lifecycles. ONGOING = bound to a live condition, persistent, NOT
  dismissable (the engine refuses over the socket: ok=false "not
  dismissable"). Closing an ongoing notice makes it its own EPILOGUE in
  place: `ongoing=false`, `endedAt` set, `seenWhileOngoing` remembers
  whether any face rendered it, `seenAt` reset so the epilogue is fresh
  news. SEEN ≠ DISMISSED: seen = a face rendered it while pending (panel
  open, hover popover shown, drawn in a TUI somebody is at); dismissed = the
  person's ×. The indicator keys off dismissal; epilogue COPY keys off seen ("Outage ended
  · lasted 2 hr" vs "Outage overnight"/"Outage while away" with the whole
  span — overnight = any part inside 22:00–08:00 local).
- ALL COPY IS DECIDED ONCE in `NoticePhrasing` (Digests/NoticeCard.swift)
  and rides the digest as `LiveState.notices: NoticesCard?` (additive;
  nil = pre-0.93 writer, empty items = nothing pending, nil ≠ empty).
  `NoticeCard` carries title/detail/when pre-phrased, `dismissable`,
  `seen`, `ownsMenuBarSurface`, `meterLabel`. Faces print verbatim; the
  ONE exception is the ongoing row's running clock ("Ongoing · N min"),
  which ticks locally like the incident banner's. Pinned by
  NoticePhrasingTests (Auckland-offset fixture) and the golden.
- MENU BAR RULE (`NoticesCard.indicator`, decided by the WRITER so app and
  TUI can't disagree): a pending notice with no surface of its own lights
  a white 6pt dot at the glyph's top-right (`StatusItemRenderer` `.indicator`
  run — zero width, knocked out of the glyph/capsule by a clear ring, no
  count: the panel counts). An ACTIVE OUTAGE already owns the glyph capsule
  (`ownsMenuBarSurface`), so alone it lights nothing; outage + anything else
  pending shows both. The TUI header carries the same dot after the glyph,
  the strip and `--status` line spend one cell on it (`●N`).
- PANEL: `NoticesSection`/`NoticeRow` (Panel/NoticeViews.swift) above the
  meters, absent when nothing is pending; rail color by kind (`NoticeStyle
  .tint`: reset = provider accent, ongoing outage = its severity, ended =
  grey); × on hover for dismissable rows, "Dismiss all" only once ≥2 can
  go; dismissal ANIMATES (row transition + `.animation(value: ids)` keyed
  on the row set so a client-mode dismissal landing with the next digest
  animates too). THE × IS HOVER-GATED THROUGH `HoverProbe`
  (Components/, an NSTrackingArea `.activeAlways` + `.mouseMoved` probe
  with hitTest nil), NOT `.onHover` (v0.93.4, user-reported): a click on
  the row presents the meter popover, after which SwiftUI's hover never
  re-enters that row until the panel reopens. Any hover-gated control on a
  row whose click presents a popover needs the same probe. The ongoing
  outage's row IS the incident banner with a
  lifecycle — the banner yields to it (`incidentShownAsNotice`) so the
  panel never says the same thing twice. Opening the panel marks every
  pending notice seen; the hover popover marks only what it shows (the
  banner's outage).
- CLICK-THROUGH IS THE PROVIDER'S CALL (user-directed 2026-09-05):
  `UsageProvider.noticeDestination(for:)` → `NoticeDestination.web(URL)`
  (an official record — the incident's Statuspage shortlink, else the
  status page) or `.meterHistory(meterLabel:at:)` (no official record
  exists: the meter card, opened LIT at the moment). Default policy in
  Notices/NoticeDestination.swift; `ClaudeProvider` implements it
  explicitly and documents that Anthropic publishes NO feed of limit
  resets (the 2026-09-04 reset never appeared on the status page) — should
  one appear, point `.reset` at it THERE and nowhere else. The panel
  resolves the meter by label, falling back to rank 1; `MeterHistoryView
  (highlightReset:)` pins the moment: if the remembered span/frame already
  contains it nothing moves, else a TRANSIENT `spanOverride`/`frameOverride`
  turns to History at the tightest frame reaching it (the person's saved
  choices untouched); `WindowPlot.midWindowResets(highlighted:)` draws a
  soft accent halo behind the rule (and the rule itself if the samples
  never measured a cliff there — the notice said it happened), the readout
  spells "Limit reset · ~Fri 23:06 · from 30%"; the pointer taking the
  chart ends the pin.
- PROMOTIONS (2026-12-24, user-directed: quiet, no badge): two kinds,
  `promotion` ("Up to 2x usage · Claude", "Runs until Jan 4, 13:00.") and
  `promotionEnding`, a day before the end or in the last quarter of an offer
  shorter than four days; first seen that late, an offer without a sentence
  gets only that one.
  THE VENDOR'S SENTENCE (`NoticeCard.words`, 2026-12-25, user-directed; how it
  is made plain: [HARNESSES.md](HARNESSES.md)). Where an offer has one, its
  headline is the title of the `promotion` row, `detail` says whose words they
  are, and the panel shows the text in quotes. NO DATE OF OURS stands in that
  row: the headline can name a reset, whose last day isn't the offer's.
  `promotionEnding` is about the amount alone, so it never carries the sentence.
  TOLD AGAIN ONCE: a row recorded without a sentence (by an app from before
  2026-12-25, say) comes back, dismissed or not, when one arrives, because
  nobody has seen what it says. After that a dismissal holds, also when the
  sentence is edited. (An older version that takes over the file for a while
  drops the sentence, and then it is told once more.) The arrow on the offer's
  line opens it at any time ([UI.md](UI.md)). An offer known only by its
  sentence has the end in its id
  (`promotion|<profile>|<start>|<end minute>`), so it can't hide behind one that
  began the same minute; given another end, it is told again.
  ANNOUNCED RESETS ARE LOUD (2026-12-25, user-directed: "so I'll never miss
  it"). Where the sentence speaks of a reset (`Notice.announcesReset`, one yes or
  no), the `promotion` row isn't quiet, so it lights the dot, and its title is
  ours: "Claude announced a reset". The panel then shows the headline too, the
  sentence, whose words they are, and last, so that it isn't taken for theirs,
  `NoticeCard.note`: "This app can't see whether you still have it." No date, amount, kind or count of ours. `promotionEnding` stays quiet.
  IT STAYS UNTIL A PERSON WAVES IT AWAY, AND THEN STAYS AWAY, per sentence and
  sign-in: the row keeps which one it tells (`resetKey`) and which ones were
  dismissed before (`dismissedResets`). So another sentence about a reset raises
  it again and a dismissed one that comes back doesn't, also under an offer given
  another start; a second sign-in in the same home is told its own; and an offer
  that begins after the other's end is told even in the same words. SEEN DECIDES
  NOTHING here, because on screen isn't read: a row the app took
  off itself has no `seenAt` (`Notice.isWavedAway`), and told again it comes
  back. The dot is every loud notice's: it goes out with the dismissal or the
  offer's end, not with the look. The TUI lists this row with the resets, ahead of
  everything else, since its section is capped at four, with the headline in
  quotes beside the title. The digest has the key too (`NoticeCard.resetKey`), so whatever else tells an announced
  reset follows this row and needs no rule of its own ([DAEMON.md](DAEMON.md)).
  IDs: `promotion|<profile>|<start minute>`, so an extended offer isn't
  announced twice, and `promotionEnding|<profile>|<start>|<end minute>`, so an
  extension gets its own. The vendor's id is never read. With several
  accounts the detail names whose it is. The words are true on day one and
  halfway, because the app may see an offer late.
  Both carry `expiresAt`: they leave by themselves (`NoticePhrasing.card`), and
  the ledger keeps the row until a month AFTER that, outside the cap, or the
  offer would announce itself again. `NoticeDetector.apply(promotions:)` takes
  back a row whose offer is gone, so say `isRecent: false` for a record too old
  to be trusted: "don't know" is not "none" (someone away for a week would
  otherwise lose the notice and get it again). Such a record may do one thing,
  tell an announced reset whose offer still runs by its dates: the app may have
  been closed when it was written. An offer that comes back after
  that isn't announced twice either. QUIET is `NoticeCard.quiet`
  (additive), and the dot has ONE rule, `NoticeCard.lightsMenuBarDot`. Not
  `ownsMenuBarSurface`: the TUI doesn't list rows that carry that. A click
  opens the provider's own `links.usageSettings`, never a link from the offer.
- SAVED RESETS ARE ON (2026-12-25, `savedResetsOn`, `NoticeDetector.apply(savedResetsOf:)`):
  one row for each SIGN-IN that wasn't turned off and that nobody was shown it for, however
  many folders it has. Nothing is asked for that sign-in before (§10). The words are
  the provider's (`SavedResetsWords.onTitle`, `onText`); the faces show the text whole or
  not at all, once, with every account it is about (`LiveState.savedResetsNotices`):
  those of every agent that isn't hidden, whichever is in focus, and in the order the
  digest lists the accounts. With several accounts each one is NAMED, one without a name
  of its own by its folder: a nameless one would count as shown and never be mentioned.
  UNTIL IT WAS SHOWN nobody can mark it as seen or dismiss it: "seen" is what
  every face says of every row. After that it is quiet, and goes with its own OK, with
  "off", or when somebody else signs in to the folder. "DISMISS ALL" LEAVES IT, in every
  face: that button belongs to a list it isn't in, and an agent that typed into a
  person's terminal can have made it count as shown.
  WHO COUNTS AS SHOWN (in doubt nobody). The panel: every edge visible for two seconds
  without a break, and a hand on this Mac in the last minute, a click that opened it or a
  mouse that moved (`NoticeShowing`, `PanelPresence`), because a panel can stay open on an
  empty desk. "OK" can be pressed only once that is so, "Turn Off" always. The dashboard:
  drawn whole, and any key at least two seconds later; `x` is refused before. A
  command: printed under its own output, on stderr, when all three streams are a
  terminal in the foreground (`CommandAudience`). Neither terminal face counts in an
  agent's shell (`UsageProvider.agentShellVariables`, `AgentShell`: known agents, by the
  variables they set); the digest hands the
  dashboard those names in `agentVariables`. An alert, a dot, `notices`, a picture or a
  demo shows nobody anything.
  IT ALWAYS FITS, or it could never be answered: the panel splits one with more than six
  accounts into parts with the whole text each, scrolls to the top when it opens with one
  that is still to be shown, and the dashboard cuts long names.
- AN ANNOUNCED RESET BESIDE THE ACCOUNT'S OWN LIST (2026-12-25, only where the app asks
  for saved resets, `NoticeDetector.compare(announcedWith:)`): which reset was
  announced can't be told, so nothing tries to. The list tells every reset it holds,
  once (next point), so a clear answer from after the announcement makes its row
  QUIET, whatever is in the list. Did the list bring something new since a day before
  the announcement (`SavedResetsLedger.Answer.newAt`), the row is `listed`, quiet for
  good, and points to the list; once the list is empty again it says so (`noLonger`).
  With nothing new it says so and points to those the list has (`nothingNew`: one of
  them may be the announced one), and with an empty list "Claude's list for this
  account shows none: used, or never given." (`notListed`). The row keeps its
  `resetKey`, because quiet isn't gone. AFTER THE ANNOUNCEMENT means after the row's
  `resetKey` last changed (`Notice.resetSince`), not after the row began: the vendor
  can put new words in a running offer. AN OLD "NOTHING NEW" STANDS until it is two days old and
  asking has failed for two hours without a break (`SavedResetsLedger.isStuck`). Two
  days, because a single refusal already stops asking for one. Age
  alone isn't enough: after a weekend with the Mac off, a reset used by Friday would
  be news on Monday, a minute before the app has asked again. While the first answer
  is on its way the row is quiet, only from its first moment, and until asking has
  failed for two hours, or for a day while nothing failed: a Mac that slept hasn't
  asked yet. What was told loudly isn't taken back for an answer that may never come.
  No clear answer leaves everything as with the switch off. The detector and the
  comparison run in ONE `mutate`, so no face sees the state in between.
- THE ACCOUNT'S OWN SAVED RESETS (2026-12-25, only for a sign-in the app asks for;
  `NoticeDetector.apply(savedResets:)`): ONE row for each reset, `resetAvailable`
  ("Weekly reset available") and, in its place, `resetEnding` 3 days, 1 day and 3
  hours before the end. Loud, dismissable, and written by the engine, so they are
  there with macOS alerts off and with the app closed. Dismissed, "available" stays
  away; "ends soon" comes back at its next step.
  WHICH ONE IT IS: kind, name and end (`HeldReset`, `ResetMatch`), never the count or
  whether it can be used now. The end is compared through `ResetStamp` and kept as
  first seen. A reset of kind `unknown` is also the same as one with its end and no
  better match, because a model's reset is `unknown` whenever the limits don't show
  exactly one model. One matching function serves the rows, the alerts and `newAt`.
  Fewer is no news, one more is; and where a told one went, the next that can be used
  is news too (`HeldReset.stillTold`). Held back (`notNow`) or not started (`notYet`): no
  "available", but "ends soon", with what can't be done; beside usable ones of the
  same name only those are spoken of.
  ONLY A CLEAR ANSWER takes a row away, or the person's own switch, or another
  owner's list. `cantCheck`, `waiting` (which also stands for an old "none") and
  somebody else's sign-in take nothing. The clock moves the rows on at every tick of
  the engine (`UsageEngine.refresh`), whether or not it may poll.
  WHOSE: with several accounts `ProfileFacts.privateName`, like the alert, and never
  the email the other rows show.
- STORE/CLIENT: `UsageStore.notices` (+ `markNoticesSeen`/`dismissNotice`
  /`dismissAllNotices`) forwards to the engine when hosting and over the
  socket when a client (`ControlCommand.markNoticesSeen(ids:)`,
  `.dismissNotice(id:)`, `.dismissAllNotices`; DigestClient mirrors the
  card and never edits it optimistically — the next heartbeat carries the
  result). Wake-time BACKFILL: `StatusPoller.pollHistoryNow()` reads the
  status host's `incidents.json` at start and wake only (600s floor), same
  host, spec §10 extended — not a new destination.
- TUI: `NoticesCard` mirrored in tui/src/digest.rs (must decode the
  golden). ONE ANSWER, `notices::pending` (tui/src/notices.rs): Swift's
  `pendingNotices()`, each notice with its agent. The section, the header's
  count and dot, the top line of a chart that fills the pane, the strip's dot and
  `--status` all ask it. The digest's top
  level is the FOCUSED agent's card alone: read directly, it showed nothing of a
  Claude reset while Codex was in front (2026-12-25). Where several agents are
  shown, a row's rail has its agent's color and its title starts with the
  agent's name; with one, the rows are as they were.
  `layout::plan_with_status(area, status_rows, notice_rows, …)`
  seats the section between banner and meters and yields it BEFORE the
  banner when the meters would pay, a row at a time and then whole; the focused
  agent's ongoing outage stays the banner's, another agent's has a row.
  A RESET IS NEVER DROPPED WITHOUT A WORD: whatever is about a reset comes
  first (`Pending::listed`), the one that ends soonest at the top as far as the
  digest says when (in the notice's id), and what doesn't fit is counted on the
  last row ("+3 more · agent-usage notices"). The header's count is always the
  whole number (an offline engine's header has only the dot). In a narrow column
  the time goes before the title is cut. A CHART THAT FILLS THE PANE (a limit's or a
  day's) replaces the header, so its top line has the same dot and count
  (`notice_dot`, `notice_count`), the count whole at the right end and the title cut
  for it; until 2026-12-25 a pane left on a chart said nothing of a new reset. The
  word for the focused agent's outage stands before the count ("outage · 2
  notices"). It shows no notice, so it marks none as seen, the outage neither, and
  neither `x` nor `X` dismisses one.
  Hits `Hit::Notice(id)` (focus target) + `Hit::NoticeDismiss(id)` on the ×
  cell; keys `n` (cursor to the section, from a chart that fills the pane too:
  `App::to_first_notice`, because only the next frame has the rows), `x` (dismiss
  focused), `X`: dismisses
  the rows on screen, by id, and says how many are still pending. Never
  `dismissAllNotices`, which also takes what this pane had no room for.
  Notices on screen are marked seen once per run over the socket, but only when
  somebody then presses a key or uses the mouse in the pane: one left open for
  days would call every outage watched that nobody saw. THE ONE ABOUT SAVED
  RESETS IS NO ROW (`Pending::listed` leaves it out): it has its own place, `o` and
  `x` (above), so `X` and the ordinary "seen" never reach it. AS LONG AS IT SAYS "x OK",
  `x` IS OK AND TAKES NO ROW, wherever the pointer or the cursor rests (2026-12-26):
  whoever read it and pressed `x` would lose a reset that ends soon, unseen.
  A click on a row's own × still takes that row. After `x` or `o` the rows move up under
  a pointer that rests, so `x` takes one again only once the pointer or the cursor has
  moved with the notice gone (`App::x_needs_aim`). Until it was shown it
  lights the dot, and a dot alone says nothing, so the count has it too
  (`Pending::count`), beside a chart in an offline engine's header too. A chart never
  has the notice itself, alone in the pane or beside the dashboard: no key counts there.
  Until it is answered `n` goes back to it, but once it was shown the rows beside a chart
  go first. The cursor stays off the rows then; the next `n` goes to them, and the footer
  says whose `x` is. The pane is drawn twice, and the two seconds start when the second
  frame is written.
- CLI: `usage-cli notices` (table kind/when/title/state/id; `--raw` swaps
  the phrase for the ISO instant; fields `count`/`indicator`/`items`;
  `--json` the card; `--check` exits 23 while anything is pending; absent
  card = silence + 0) and `usage-cli notices dismiss <id>|--all`, which writes
  through the engine's socket (20 when refused, 13
  with no engine). Registered in `nouns`, `fieldCatalog`, the fields-walk's
  `nounPrefix`.
- OUTAGE FLOOR (v0.94.0, user-directed): every provider incident within
  the sample retention draws as a nub on a SECOND floor under the session
  strip in BOTH limit-window charts (`WindowPlot.outageNubs`/`outageColor`/
  `outageCurtain`/`outageReadout` — the one vocabulary; MeterHistoryView
  band −14…−9 and the chart grows 7pt while the frame holds one, so the
  plot is never squeezed; AuditWindowChart rule at −14 with floor −18 —
  its height is the caller's, tied to the ring/bars, so there the plot
  compresses). Two floors because the severity colors (yellow/orange/red)
  would be read as session/exhausted nubs on the session floor, and because
  "was I working while it was down" is a vertical read. The floor is ABSENT
  when nothing overlaps the frame; an ongoing incident is held open to now;
  maintenance never appears. Severity color ongoing or ended (the chart's
  job is history — greying is the notice row's idiom, not the chart's).
  Hover: curtains + duration in the headroom band + "Outage · major · 01:10
  – 03:20 · 2 hr 10 min · Claude Code" readout (TRUE bounds, not the
  clipped nub's); the grid does not re-tally (not the person's spend);
  click → `UsageProvider.outageDestination(url:)`, the SAME rule the notice
  row's `.outage` arm uses (pointer .link). DATA: `LiveState.outages:
  [OutageSpan]?` (additive; nil = writer records none, [] = none in 56d),
  derived by the engine from the notice ledger's WHOLE record
  (`OutageTimeline.spans`, dismissed rows included) — so `NoticeLedger`
  keeps outage rows for `keepOutagesFor` (56d, = sample/timeline retention)
  instead of the dismissed-row month, and the wake-time backfill takes
  `factsSince` (56d): incidents resolved inside the 48h news window become
  pending epilogues, older ones land ALREADY DISMISSED so a fresh ledger
  never floods the panel while the floor still gets its history.
  `AuditWindowModel.outages` carries the overlapping spans unclipped.
  Client mode mirrors the digest field; `store.outages` is the one app
  seam; `--fake-notices` installs the same incidents as spans (plus a
  minor one three days back for a past page). TUI mirrors the field
  (`digest.rs OutageSpan`, golden-decoded) but does not draw the floor yet.
  Deferred, user-agreed: per-incident relevance dimming (components vs the
  models this Mac ran) as a ClaudeProvider-level rule.
- VERIFY: `--fake-notices <morning|live>` installs a synthetic card
  (dismissals edit it in place); `--snapshot <dir>` renders the
  Notifications section, the weekly meter card (lit at the first reset
  notice) and a trailing 5-day audit chart of the weekly meter headlessly
  to PNG and quits. KNOWN: `meter.png` comes out as a yellow ⊘ placeholder
  over the picker and the plot — ImageRenderer's stand-in for the
  AppKit-backed pieces the card hosts (confirmed pre-existing 2026-09-06 by
  rendering with the outage floor stripped); `audit.png` is the chart
  surface that actually verifies (it carries the outage floor too) — the harness's eyes when the live
  popover can't be caught (the outside-click monitor closes the panel on
  ANY real click, and a user at the machine is always clicking; ImageRenderer
  leaves a ScrollView's content blank, so the panel can't be snapshotted
  whole). The daemon's real ledger detected the 2026-09-04 reset and
  backfilled the Sep 3 outage on first run.

## macOS alerts (2026-12-25)

- WHAT, two things that are gone for good once their day has passed, and what stands
  before them. An ANNOUNCED
  reset: the panel's notice again, outside the app, with the same title, the
  vendor's sentence in quotes, and the notice's own last line (`note`). And, for an
  account whose saved resets the app asks for, its OWN resets: "available" once, then
  "ends soon" 3 days, 1 day and 3 hours before the end.
  And, once for each sign-in, that saved resets are ON AND NOBODY WAS SHOWN THE NOTICE
  (`UnshownNoticeAlerts`): one alert for all of an agent's accounts at the time, not
  between 22:00 and 08:00, gone when the last of them was shown or turned off. A click on
  it opens the panel at the account (`Alert.account`), not the usage page. It counts as
  nothing.
- WHO DOES WHAT. For announcements the digest's pending notices are the input
  (`NoticesCard.announcements(to:)`, the one place that knows how they are
  marked) and `ResetAlerts` is the pure rule. For an account's own resets it is
  `engine.savedResets`, not the notices, and `SavedResetAlerts` is the rule; the
  times (`ResetReminders`) and the words (`ResetWords`) are the panel's too. `AlertDesk` keeps the switch and
  `alerts.json`; `AlertSender`, in the app, is the only code that talks to macOS
  (lint rule `notification_center`). The engine, the daemon, the CLI and the TUI
  send nothing. A demo, a `--snapshot` run and a bare binary get a desk without a
  sender (`ProviderRegistry.makeAlertDesk`).
- THE PROMPT comes from `AlertDesk.setOn(true)` alone, which only the card calls
  (§10, notifications amendment).
- ONCE per account and key, also after a restart. The key is the sentence and the
  sign-in, not the notice's id. It is forgotten once the announcement has been
  gone for a day, counted from the first digest without it (a closed app counts
  too): the same words after that are a later offer, and told. So are the same
  words of an offer that began after the last one was told. A shorter gap never
  tells twice. An announcement made while the app was closed is told when it
  opens, if its notice is still pending then. A digest past the heartbeat cutoff
  is not looked at: it can list an offer that is over.
- GONE FROM THE PANEL, GONE FROM NOTIFICATION CENTER: dismissed, or withdrawn by
  the vendor, or quiet because of the account's own list. A digest
  that says nothing about notices takes nothing back. An
  alert that was taken back and whose notice returns goes back into Notification
  Center without a banner (`Alert.isQuiet`).
- QUIET IS NOT GONE. A quiet announcement (`Announcement.isQuiet`) is no news and
  leaves Notification Center, but it still counts as listed. Were it forgotten,
  a reset the person has used would be told again as soon as the old answer no
  longer stands, as after a day without a connection. One that was never
  told, because it was held back or not listed, is told once it is loud.
- TELLING TWICE BEATS NOT TELLING: a lost `alerts.json` tells again, a refused or
  failed alert isn't marked as told, and one that runs already is told when
  alerts are turned on. Allowed with every place to show it switched off counts
  as refused. A call macOS never answers is given up after ten minutes.
- An account is named by `ProfileFacts.privateName`, never the label, which can
  be an email, and only where the agent has several.
- A REMINDER NEEDS "Send alerts", macOS's yes, and no "off" for the sign-in. No text may
  promise one with less (`AlertsPhrasing`), nor while the notice wasn't shown
  (`ResetWatch.State.unshown`), nor for an account whose
  list can't be read (`ResetWatch.State.unread`), nor say "no reminder" there: what macOS
  holds already still comes. A list is good for a day, but the card stops promising once
  asking has failed for two hours (`failingSince`, `SavedResetsLedger.isStuck`): an idle
  account whose sign-in ran out would miss a new reset for that day.
- THREE REMINDERS WAIT AT macOS (`AlertDelivery.schedule`), so they come with the app
  closed. ONLY FOR A RESET THE APP HAS SEEN: one that arrives while the app is closed is
  in the daemon's list and notices, and macOS has nothing of it until the app is opened,
  which it doesn't do by itself at login. Each digest compares what macOS holds with what it should hold and replaces
  what differs. Due between 22:00 and 08:00, a reminder comes at 21:00 the evening
  before. Less than 12 hours after "available" it is dropped, except the last one. A
  reset without an end has none.
- ITS NAME is `reset|<account>|saved|<code>|<end, in minutes>|<new, 72h, 24h or 3h>`.
  The code is a hash of owner, kind and name. The step is in it and not the time, so
  a reminder that moves with the time zone replaces itself.
- WHAT CANCELS: a clear answer without the reset, another owner's list, "Show saved
  resets" off (then `alerts.json` forgets it too), alerts off or refused, a hidden
  account. NOTHING ELSE: a digest with `cantCheck`, `waiting`, `off` by somebody else's
  sign-in or no field at all leaves every reminder, and `alerts.json` keeps each reset
  as last answered, so they can be handed over again meanwhile. Only news needs a list
  that speaks. One that comes more than a day
  after the last clear answer says when that was. An answer older than the last one
  seen is ignored: it is a stopped engine's digest.
- WHEN ITS TIME HAS PASSED the newest one due counts as come if it is in Notification
  Center, or if macOS holds it no more and the app was open then (it was cleared
  away). Otherwise it is sent: still waiting after a minute, never handed over, or
  gone while the app was closed or the Mac asleep (`noteSleep`). The last can be one too
  many. That a restart or sleep swallows a reminder is not proved; the trial program
  tries it.
- ANNOUNCED AND AVAILABLE, NOT BOTH: a quiet announcement has no alert, and the list
  tells the reset. If the announcement was told first, because the list couldn't be
  read for two hours, the first clear answer decides: exactly one new reset takes its
  place without a banner, more than one each have theirs (one of them may be told
  twice). Turning "Show saved resets" off doesn't make a quieted one loud with a
  banner, unless the list hadn't answered for it yet (`Announcement.isAsking`).
- × IN THE PANEL takes back an announcement's alert, not a saved reset's: its next
  reminder still comes.
- VERIFY: never by running the app. The rules are tested in core (`ResetAlertTests`,
  `SavedResetAlertsTests`, `UnshownNoticeAlertsTests`, `ResetRemindersTests`);
  what only macOS can show is tried by a person with `mise run alerts-trial`.
